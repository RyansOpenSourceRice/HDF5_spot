--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0

with AUnit.Test_Caller;
with AUnit.Assertions; use AUnit.Assertions;
with Interfaces; use Interfaces;
with Hdf5_Spot; use Hdf5_Spot;
with Hdf5_Spot.Attributes; use Hdf5_Spot.Attributes;

package body Attribute_Cases is

   package Runner is new AUnit.Test_Caller (Case_T);

   procedure Put_LE16 (Buf : in out Byte_Buffer; Pos : Buffer_Index;
                       V : Unsigned_16)
   is
   begin
      Buf (Pos) := Unsigned_8 (V and 16#FF#);
      Buf (Pos + 1) := Unsigned_8 (Shift_Right (V, 8) and 16#FF#);
   end Put_LE16;

   procedure Put_LE32 (Buf : in out Byte_Buffer; Pos : Buffer_Index;
                       V : Unsigned_32)
   is
   begin
      Put_LE16 (Buf, Pos, Unsigned_16 (V and 16#FFFF#));
      Put_LE16 (Buf, Pos + 2, Unsigned_16 (Shift_Right (V, 16) and 16#FFFF#));
   end Put_LE32;

   --  Emit one single-attribute v1 object header image into Hdr
   --  (4096 bytes, zeroed inside): prefix, one 0x000C message, and
   --  the value bytes. TS is always a 12-byte datatype description,
   --  SS an 8-byte scalar dataspace (or 16 for rank 1 with one
   --  length-sized dim), Data the raw value bytes.
   procedure Emit
     (Hdr      : out Byte_Buffer;
      Ver      : Unsigned_8;
      Flags    : Unsigned_8;
      V3       : Boolean;
      Name_Str : String;
      D_Class  : Unsigned_8;
      D_Order  : Unsigned_8;
      D_Size   : Natural;
      Rank     : Natural;
      Dim_0    : Unsigned_64;
      Data     : Byte_Buffer)
   is
      NS    : constant Natural := Name_Str'Length + 1;
      TS    : constant Natural := 12;
      SS    : constant Natural := 8 + (if Rank = 0 then 0 else 8);
      Fixed : constant Natural := (if V3 then 9 else 8);
      NF    : constant Natural :=
        (if Ver = 1 then ((NS + 7) / 8) * 8 else NS);
      TF    : constant Natural := (if Ver = 1 then 16 else TS);
      SF    : constant Natural :=
        (if Ver = 1 then ((SS + 7) / 8) * 8 else SS);
      Area  : constant Natural := Fixed + NF + TF + SF + Data'Length;
      P     : Natural;
   begin
      Hdr := [others => 0];
      Hdr (1) := 1;
      Put_LE16 (Hdr, 3, 1);
      Put_LE32 (Hdr, 9, Unsigned_32 (8 + Area));
      Put_LE16 (Hdr, 17, Msg_Attribute);
      Put_LE16 (Hdr, 19, Unsigned_16 (Area));
      Hdr (25) := Ver;
      Hdr (26) := Flags;
      Put_LE16 (Hdr, 27, Unsigned_16 (NS));
      Put_LE16 (Hdr, 29, Unsigned_16 (TS));
      Put_LE16 (Hdr, 31, Unsigned_16 (SS));
      P := 33;
      if V3 then
         Hdr (33) := 1;
         P := 34;
      end if;
      for I in 1 .. Name_Str'Length loop
         Hdr (Buffer_Index (P + I - 1)) :=
           Unsigned_8 (Character'Pos (Name_Str (I)));
      end loop;
      Hdr (Buffer_Index (P + Name_Str'Length)) := 0;
      P := P + NF;
      Hdr (Buffer_Index (P)) := 16#10# or D_Class;
      Hdr (Buffer_Index (P + 1)) := D_Order;
      Put_LE32 (Hdr, Buffer_Index (P + 4), Unsigned_32 (D_Size));
      P := P + TF;
      Hdr (Buffer_Index (P)) := 1;
      Hdr (Buffer_Index (P + 1)) := Unsigned_8 (Rank);
      if Rank = 1 then
         for B in 0 .. 7 loop
            Hdr (Buffer_Index (P + 8 + B)) :=
              Unsigned_8 (Shift_Right (Dim_0, 8 * B) and 16#FF#);
         end loop;
      end if;
      P := P + SF;
      for I in 1 .. Data'Length loop
         Hdr (Buffer_Index (P + I - 1)) := Data (Data'First + (I - 1));
      end loop;
   end Emit;

   procedure Test_V1_Int (T : in out Case_T) is
      pragma Unreferenced (T);
      Hdr   : Byte_Buffer (1 .. 4096);
      Names : Attr_Name_Array;
      Count : Natural;
      Want  : constant Byte_Buffer (1 .. 8) :=
        [16#72#, 16#6F#, 16#6F#, 16#74#,
         16#5F#, 16#69#, 16#6E#, 16#74#];
      Data  : constant Byte_Buffer (1 .. 8) :=
        [16#2A#, 0, 0, 0, 0, 0, 0, 0];
      Class : Unsigned_8;
      Size  : Positive;
      Pos   : Buffer_Index;
      Len   : Natural;
      Error : Error_Kind;
   begin
      Emit (Hdr, 1, 0, False, "root_int", 0, 0, 8, 0, 0, Data);
      List_Names (Hdr, Hdr'First, 8, 8, Names, Count, Error);
      Assert (Error = None, "v1 list ok, got " & Error'Image);
      Assert (Count = 1, "one attribute");
      Assert (Names (1).Len = 8, "name length 8");
      for I in 1 .. 8 loop
         Assert (Names (1).Text (I) = Want (I),
           "name byte" & Integer'Image (I));
      end loop;
      Find_Value
        (Hdr, Hdr'First, 8, 8, Want, Class, Size, Pos, Len, Error);
      Assert (Error = None, "v1 find ok, got " & Error'Image);
      Assert (Class = Class_Fixed_Point, "fixed point");
      Assert (Size = 8 and then Len = 8, "eight bytes");
      Assert (Hdr (Pos) = 16#2A#, "value 42");
      Assert (Hdr (Pos + 7) = 0, "value high byte 0");
   end Test_V1_Int;

   procedure Test_V1_Float (T : in out Case_T) is
      pragma Unreferenced (T);
      Hdr   : Byte_Buffer (1 .. 4096);
      Names : Attr_Name_Array;
      Count : Natural;
      Want  : constant Byte_Buffer (1 .. 3) :=
        [16#66#, 16#70#, 16#33#];
      Data  : constant Byte_Buffer (1 .. 8) :=
        [0, 0, 0, 0, 0, 0, 16#0C#, 16#40#];
      Class : Unsigned_8;
      Size  : Positive;
      Pos   : Buffer_Index;
      Len   : Natural;
      Error : Error_Kind;
   begin
      Emit (Hdr, 1, 0, False, "fp3", 1, 0, 8, 0, 0, Data);
      List_Names (Hdr, Hdr'First, 8, 8, Names, Count, Error);
      Assert (Error = None, "v1 float list ok, got " & Error'Image);
      Assert (Count = 1 and then Names (1).Len = 3, "fp3 listed");
      Find_Value
        (Hdr, Hdr'First, 8, 8, Want, Class, Size, Pos, Len, Error);
      Assert (Error = None, "v1 float find ok, got " & Error'Image);
      Assert (Class = Class_Floating and then Size = 8, "float64");
      Assert (Len = 8 and then Hdr (Pos + 7) = 16#40#,
        "3.5 exponent byte");
   end Test_V1_Float;

   procedure Test_V2_Unpadded (T : in out Case_T) is
      pragma Unreferenced (T);
      Hdr   : Byte_Buffer (1 .. 4096);
      Names : Attr_Name_Array;
      Count : Natural;
      Want  : constant Byte_Buffer (1 .. 1) := [1 => 16#6B#];
      Data  : constant Byte_Buffer (1 .. 8) := [1, 0, 0, 0, 0, 0, 0, 0];
      Class : Unsigned_8;
      Size  : Positive;
      Pos   : Buffer_Index;
      Len   : Natural;
      Error : Error_Kind;
   begin
      Emit (Hdr, 2, 0, False, "k", 1, 0, 8, 0, 0, Data);
      List_Names (Hdr, Hdr'First, 8, 8, Names, Count, Error);
      Assert (Error = None, "v2 list ok, got " & Error'Image);
      Assert (Count = 1 and then Names (1).Len = 1, "k listed");
      Assert (Names (1).Text (1) = 16#6B#, "k byte");
      Find_Value
        (Hdr, Hdr'First, 8, 8, Want, Class, Size, Pos, Len, Error);
      Assert (Error = None, "v2 find ok, got " & Error'Image);
      Assert (Class = Class_Floating and then Size = 8, "float64");
      Assert (Len = 8 and then Hdr (Pos) = 1, "data byte kept");
   end Test_V2_Unpadded;

   procedure Test_V3_Charset (T : in out Case_T) is
      pragma Unreferenced (T);
      Hdr   : Byte_Buffer (1 .. 4096);
      Names : Attr_Name_Array;
      Count : Natural;
      Want  : constant Byte_Buffer (1 .. 2) := [16#75#, 16#33#];
      Data  : constant Byte_Buffer (1 .. 4) := [7, 0, 0, 0];
      Class : Unsigned_8;
      Size  : Positive;
      Pos   : Buffer_Index;
      Len   : Natural;
      Error : Error_Kind;
   begin
      Emit (Hdr, 3, 0, True, "u3", 0, 0, 4, 0, 0, Data);
      List_Names (Hdr, Hdr'First, 8, 8, Names, Count, Error);
      Assert (Error = None, "v3 list ok, got " & Error'Image);
      Assert (Count = 1 and then Names (1).Len = 2, "u3 listed");
      Find_Value
        (Hdr, Hdr'First, 8, 8, Want, Class, Size, Pos, Len, Error);
      Assert (Error = None, "v3 find ok, got " & Error'Image);
      Assert (Class = Class_Fixed_Point and then Size = 4, "int32");
      Assert (Len = 4 and then Hdr (Pos) = 7, "value 7");
   end Test_V3_Charset;

   procedure Test_String_Refused (T : in out Case_T) is
      pragma Unreferenced (T);
      Hdr   : Byte_Buffer (1 .. 4096);
      Names : Attr_Name_Array;
      Count : Natural;
      Want  : constant Byte_Buffer (1 .. 1) := [1 => 16#73#];
      Data  : constant Byte_Buffer (1 .. 8) := [others => 0];
      Class : Unsigned_8;
      Size  : Positive;
      Pos   : Buffer_Index;
      Len   : Natural;
      Error : Error_Kind;
   begin
      Emit (Hdr, 1, 0, False, "s", 3, 0, 8, 0, 0, Data);
      List_Names (Hdr, Hdr'First, 8, 8, Names, Count, Error);
      Assert (Error = None, "string name lists, got " & Error'Image);
      Assert (Count = 1, "string attr listed");
      Find_Value
        (Hdr, Hdr'First, 8, 8, Want, Class, Size, Pos, Len, Error);
      Assert (Error = Unsupported, "string value refused");
   end Test_String_Refused;

   procedure Test_Array_Refused (T : in out Case_T) is
      pragma Unreferenced (T);
      Hdr   : Byte_Buffer (1 .. 4096);
      Names : Attr_Name_Array;
      Count : Natural;
      Want  : constant Byte_Buffer (1 .. 1) := [1 => 16#76#];
      Data  : constant Byte_Buffer (1 .. 8) := [others => 0];
      Class : Unsigned_8;
      Size  : Positive;
      Pos   : Buffer_Index;
      Len   : Natural;
      Error : Error_Kind;
   begin
      Emit (Hdr, 1, 0, False, "v", 0, 0, 4, 1, 3, Data);
      List_Names (Hdr, Hdr'First, 8, 8, Names, Count, Error);
      Assert (Error = None, "array name lists, got " & Error'Image);
      Assert (Count = 1, "array attr listed");
      Find_Value
        (Hdr, Hdr'First, 8, 8, Want, Class, Size, Pos, Len, Error);
      Assert (Error = Unsupported, "array value refused");
   end Test_Array_Refused;

   procedure Test_Big_Endian_Refused (T : in out Case_T) is
      pragma Unreferenced (T);
      Hdr   : Byte_Buffer (1 .. 4096);
      Names : Attr_Name_Array;
      Count : Natural;
      Want  : constant Byte_Buffer (1 .. 1) := [1 => 16#62#];
      Data  : constant Byte_Buffer (1 .. 8) := [others => 0];
      Class : Unsigned_8;
      Size  : Positive;
      Pos   : Buffer_Index;
      Len   : Natural;
      Error : Error_Kind;
   begin
      Emit (Hdr, 1, 0, False, "b", 0, 1, 4, 0, 0, Data);
      List_Names (Hdr, Hdr'First, 8, 8, Names, Count, Error);
      Assert (Error = None, "be name lists, got " & Error'Image);
      Assert (Count = 1, "be attr listed");
      Find_Value
        (Hdr, Hdr'First, 8, 8, Want, Class, Size, Pos, Len, Error);
      Assert (Error = Unsupported, "big-endian refused");
   end Test_Big_Endian_Refused;

   procedure Test_Shared_Listed (T : in out Case_T) is
      pragma Unreferenced (T);
      Hdr   : Byte_Buffer (1 .. 4096);
      Names : Attr_Name_Array;
      Count : Natural;
      Want  : constant Byte_Buffer (1 .. 1) := [1 => 16#71#];
      Data  : constant Byte_Buffer (1 .. 8) := [others => 0];
      Class : Unsigned_8;
      Size  : Positive;
      Pos   : Buffer_Index;
      Len   : Natural;
      Error : Error_Kind;
   begin
      Emit (Hdr, 2, 1, False, "q", 0, 0, 8, 0, 0, Data);
      List_Names (Hdr, Hdr'First, 8, 8, Names, Count, Error);
      Assert (Error = None, "shared name lists cleanly");
      Assert (Count = 1, "shared attr listed");
      Find_Value
        (Hdr, Hdr'First, 8, 8, Want, Class, Size, Pos, Len, Error);
      Assert (Error = Unsupported, "unresolved shared value refused");
   end Test_Shared_Listed;

   procedure Test_Bad_Version (T : in out Case_T) is
      pragma Unreferenced (T);
      Hdr   : Byte_Buffer (1 .. 4096);
      Names : Attr_Name_Array;
      Count : Natural;
      Want  : constant Byte_Buffer (1 .. 1) := [1 => 16#78#];
      Data  : constant Byte_Buffer (1 .. 8) := [others => 0];
      Class : Unsigned_8;
      Size  : Positive;
      Pos   : Buffer_Index;
      Len   : Natural;
      Error : Error_Kind;
   begin
      Emit (Hdr, 1, 0, False, "x", 0, 0, 8, 0, 0, Data);
      Hdr (25) := 4;
      List_Names (Hdr, Hdr'First, 8, 8, Names, Count, Error);
      Assert (Error = None, "bad version skipped");
      Assert (Count = 0, "nothing listed");
      Find_Value
        (Hdr, Hdr'First, 8, 8, Want, Class, Size, Pos, Len, Error);
      Assert (Error = Not_Found, "bad version misses");
   end Test_Bad_Version;

   procedure Test_Missing_Nul (T : in out Case_T) is
      pragma Unreferenced (T);
      Hdr   : Byte_Buffer (1 .. 4096);
      Names : Attr_Name_Array;
      Count : Natural;
      Want  : constant Byte_Buffer (1 .. 2) := [16#61#, 16#62#];
      Data  : constant Byte_Buffer (1 .. 8) := [others => 0];
      Class : Unsigned_8;
      Size  : Positive;
      Pos   : Buffer_Index;
      Len   : Natural;
      Error : Error_Kind;
   begin
      Emit (Hdr, 1, 0, False, "ab", 0, 0, 8, 0, 0, Data);
      --  v1 name field sits at bytes 33..40; clobber the terminator
      --  sitting at 35 so none falls inside the 3-byte size field.
      Hdr (35) := 16#63#;
      List_Names (Hdr, Hdr'First, 8, 8, Names, Count, Error);
      Assert (Error = None, "unterminated skipped");
      Assert (Count = 0, "nothing listed");
      Find_Value
        (Hdr, Hdr'First, 8, 8, Want, Class, Size, Pos, Len, Error);
      Assert (Error = Not_Found, "unterminated misses");
   end Test_Missing_Nul;

   procedure Test_Over_Cap_Name (T : in out Case_T) is
      pragma Unreferenced (T);
      Hdr   : Byte_Buffer (1 .. 4096);
      Names : Attr_Name_Array;
      Count : Natural;
      Big   : String (1 .. 299) := [others => 'a'];
      Data  : constant Byte_Buffer (1 .. 8) := [others => 0];
      Error : Error_Kind;
   begin
      Emit (Hdr, 1, 0, False, Big, 0, 0, 8, 0, 0, Data);
      List_Names (Hdr, Hdr'First, 8, 8, Names, Count, Error);
      Assert (Error = None, "over-cap skipped");
      Assert (Count = 0, "nothing listed");
   end Test_Over_Cap_Name;

   procedure Test_Not_Found (T : in out Case_T) is
      pragma Unreferenced (T);
      Hdr   : Byte_Buffer (1 .. 4096);
      Names : Attr_Name_Array;
      Count : Natural;
      Want  : constant Byte_Buffer (1 .. 5) :=
        [16#6E#, 16#6F#, 16#70#, 16#65#, 16#21#];
      Data  : constant Byte_Buffer (1 .. 8) := [1, 0, 0, 0, 0, 0, 0, 0];
      Class : Unsigned_8;
      Size  : Positive;
      Pos   : Buffer_Index;
      Len   : Natural;
      Error : Error_Kind;
   begin
      Emit (Hdr, 1, 0, False, "a", 0, 0, 8, 0, 0, Data);
      List_Names (Hdr, Hdr'First, 8, 8, Names, Count, Error);
      Assert (Error = None and then Count = 1, "one attr present");
      Find_Value
        (Hdr, Hdr'First, 8, 8, Want, Class, Size, Pos, Len, Error);
      Assert (Error = Not_Found, "unknown name misses");
   end Test_Not_Found;

   --  Body-level cases: Add_Test keeps an Unchecked_Access, so
   --  function-local cases would dangle after Suite returns.

   V1_Int_Case   : aliased Runner.Test_Case;
   V1_Float_Case : aliased Runner.Test_Case;
   V2_Case       : aliased Runner.Test_Case;
   V3_Case       : aliased Runner.Test_Case;
   Str_Case      : aliased Runner.Test_Case;
   Arr_Case      : aliased Runner.Test_Case;
   BE_Case       : aliased Runner.Test_Case;
   Shared_Case   : aliased Runner.Test_Case;
   Ver_Case      : aliased Runner.Test_Case;
   Nul_Case      : aliased Runner.Test_Case;
   Cap_Case      : aliased Runner.Test_Case;
   Missing_Case  : aliased Runner.Test_Case;

   function Suite return Access_Test_Suite is
      S : constant Access_Test_Suite := New_Suite;
   begin
      Runner.Create (V1_Int_Case, "v1 int", Test_V1_Int'Access);
      Runner.Create (V1_Float_Case, "v1 float", Test_V1_Float'Access);
      Runner.Create (V2_Case, "v2 unpadded", Test_V2_Unpadded'Access);
      Runner.Create (V3_Case, "v3 charset", Test_V3_Charset'Access);
      Runner.Create (Str_Case, "string refused", Test_String_Refused'Access);
      Runner.Create (Arr_Case, "array refused", Test_Array_Refused'Access);
      Runner.Create (BE_Case, "big-endian refused",
        Test_Big_Endian_Refused'Access);
      Runner.Create (Shared_Case, "shared listed",
        Test_Shared_Listed'Access);
      Runner.Create (Ver_Case, "bad version", Test_Bad_Version'Access);
      Runner.Create (Nul_Case, "missing nul", Test_Missing_Nul'Access);
      Runner.Create (Cap_Case, "over-cap name", Test_Over_Cap_Name'Access);
      Runner.Create (Missing_Case, "not found", Test_Not_Found'Access);
      S.Add_Test (V1_Int_Case'Access);
      S.Add_Test (V1_Float_Case'Access);
      S.Add_Test (V2_Case'Access);
      S.Add_Test (V3_Case'Access);
      S.Add_Test (Str_Case'Access);
      S.Add_Test (Arr_Case'Access);
      S.Add_Test (BE_Case'Access);
      S.Add_Test (Shared_Case'Access);
      S.Add_Test (Ver_Case'Access);
      S.Add_Test (Nul_Case'Access);
      S.Add_Test (Cap_Case'Access);
      S.Add_Test (Missing_Case'Access);
      return S;
   end Suite;

end Attribute_Cases;
