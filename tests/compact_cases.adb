--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0

with AUnit.Test_Caller;
with AUnit.Assertions; use AUnit.Assertions;
with Interfaces; use Interfaces;
with Hdf5_Spot; use Hdf5_Spot;
with Hdf5_Spot.Dataset; use Hdf5_Spot.Dataset;
with Hdf5_Spot.Attributes; use Hdf5_Spot.Attributes;

package body Compact_Cases is

   package Runner is new AUnit.Test_Caller (Case_T);

   procedure Put_LE16
     (Buf : in out Byte_Buffer; Pos : Buffer_Index; V : Unsigned_16)
   is
   begin
      Buf (Pos) := Unsigned_8 (V and 16#FF#);
      Buf (Pos + 1) := Unsigned_8 (Shift_Right (V, 8));
   end Put_LE16;

   procedure Put_LE64
     (Buf : in out Byte_Buffer; Pos : Buffer_Index; V : Unsigned_64)
   is
      Q : Buffer_Index := Pos;
   begin
      for I in 0 .. 7 loop
         Buf (Q) := Unsigned_8 (Shift_Right (V, 8 * I) and 16#FF#);
         exit when I = 7;
         Q := Q + 1;
      end loop;
   end Put_LE64;

   --  One v1 header with rank-1 int32[4] and a compact layout. The
   --  layout message stores Size bytes; Data_Len is separate so a
   --  mismatch case can be built.
   procedure Emit
     (Buf        : out Byte_Buffer;
      Total      : out Natural;
      Layout_Ver : Unsigned_8;
      Stored_Len : Natural)
   is
      Msg_Len : constant Natural := 4 + Stored_Len;
      Adv     : constant Natural := 8 + Msg_Len
        + ((-(Integer (Msg_Len))) mod 8);
      Hdr_Area : constant Natural := 24 + 24 + Adv;
      Data_At : constant Natural := 77;
   begin
      Buf := [others => 0];
      Buf (1) := 1;
      Put_LE16 (Buf, 3, 3);
      Put_LE16 (Buf, 17, Msg_Dataspace);
      Put_LE16 (Buf, 19, 16);
      Buf (25) := 1;
      Buf (26) := 1;
      Put_LE64 (Buf, 33, 4);

      Put_LE16 (Buf, 41, Msg_Datatype);
      Put_LE16 (Buf, 43, 12);
      Buf (49) := 16#10#;
      Buf (50) := 8;
      Buf (53) := 4;
      Buf (59) := 16#20#;

      Put_LE16 (Buf, 65, Msg_Data_Layout);
      Put_LE16 (Buf, 67, Unsigned_16 (Msg_Len));
      Buf (73) := Layout_Ver;
      Buf (74) := Layout_Compact;
      Put_LE16 (Buf, 75, Unsigned_16 (Stored_Len));
      if Stored_Len > 0 then
         for I in 0 .. Stored_Len - 1 loop
            Buf (Buffer_Index (Data_At + I)) := Unsigned_8 (I mod 256);
         end loop;
      end if;
      Total := 16 + Hdr_Area;
      declare
         Hdr_Size : constant Natural := Hdr_Area;
      begin
         Buf (9) := Unsigned_8 (Hdr_Size mod 256);
         Buf (10) := Unsigned_8 ((Hdr_Size / 256) mod 256);
         Buf (11) := Unsigned_8 ((Hdr_Size / 65_536) mod 256);
         Buf (12) := Unsigned_8 ((Hdr_Size / 16_777_216) mod 256);
      end;
   end Emit;

   procedure Test_Compact_V3 (T : in out Case_T) is
      pragma Unreferenced (T);
      Hdr   : Byte_Buffer (1 .. 256);
      Total : Natural;
      View  : Dataset_View;
      E     : Error_Kind;
   begin
      Emit (Hdr, Total, 3, 16);
      Locate (Hdr (1 .. Total), 1, 8, 8, View, E);
      Assert (E = None, "v3 compact parses, got " & E'Image);
      Assert (View.Is_Compact, "marked compact");
      Assert (not View.Is_Chunked, "not chunked");
      Assert (View.Data_Size = 16, "byte count");
      Assert (View.Total_Elems = 4, "element count");
      Assert (View.Compact_Offset = 76, "inline offset");
      Assert (Hdr (1 + View.Compact_Offset) = 0, "first inline byte");
      Assert (Hdr (1 + View.Compact_Offset + 15) = 15, "last inline byte");
   end Test_Compact_V3;

   procedure Test_Compact_V4 (T : in out Case_T) is
      pragma Unreferenced (T);
      Hdr   : Byte_Buffer (1 .. 256);
      Total : Natural;
      View  : Dataset_View;
      E     : Error_Kind;
   begin
      Emit (Hdr, Total, 4, 16);
      Locate (Hdr (1 .. Total), 1, 8, 8, View, E);
      Assert (E = None, "v4 compact parses, got " & E'Image);
      Assert (View.Is_Compact, "marked compact");
      Assert (View.Data_Size = 16, "byte count");
   end Test_Compact_V4;

   procedure Test_Compact_Size_Mismatch (T : in out Case_T) is
      pragma Unreferenced (T);
      Hdr   : Byte_Buffer (1 .. 256);
      Total : Natural;
      View  : Dataset_View;
      E     : Error_Kind;
   begin
      Emit (Hdr, Total, 3, 12);
      Locate (Hdr (1 .. Total), 1, 8, 8, View, E);
      Assert (E = Unsupported, "short compact refused, got " & E'Image);
   end Test_Compact_Size_Mismatch;

   procedure Test_Compact_Truncated (T : in out Case_T) is
      pragma Unreferenced (T);
      Hdr   : Byte_Buffer (1 .. 256);
      Total : Natural;
      View  : Dataset_View;
      E     : Error_Kind;
   begin
      Emit (Hdr, Total, 3, 16);
      Locate (Hdr (1 .. Total - 8), 1, 8, 8, View, E);
      Assert (E = Truncated, "cut compact refused, got " & E'Image);
   end Test_Compact_Truncated;

   procedure Test_Shared_Attribute_Rewrite (T : in out Case_T) is
      pragma Unreferenced (T);
      Buf    : Byte_Buffer (1 .. 128) := [others => 0];
      Out_B  : Byte_Buffer (1 .. 512) := [others => 0];
      TOff   : Natural;
      TSize  : Natural;
      SOff   : Natural;
      SSize  : Natural;
      TSh    : Boolean;
      SSh    : Boolean;
      Type_B : Byte_Buffer (1 .. 12) :=
        [16#10#, 8, 0, 0, 4, 0, 0, 0, 0, 0, 16#20#, 0];
      Space_B : Byte_Buffer (1 .. 8) :=
        [1, 0, 0, 0, 0, 0, 0, 0];
      Out_Len : Natural;
      Class  : Unsigned_8;
      Elem   : Positive;
      D_Pos  : Buffer_Index;
      D_Len  : Natural;
      E      : Error_Kind;
   begin
      --  v3 attribute body, flags 0x01 (shared datatype).
      Buf (1) := 3;
      Buf (2) := 1;
      Put_LE16 (Buf, 3, 4);
      Put_LE16 (Buf, 5, 10);
      Put_LE16 (Buf, 7, 8);
      Buf (10) := Character'Pos ('s');
      Buf (11) := Character'Pos ('h');
      Buf (14) := 2;
      Buf (15) := 2;
      Put_LE64 (Buf, 16, 16#1234#);
      for I in 0 .. 7 loop
         Buf (Buffer_Index (24 + I)) := Space_B (Buffer_Index (1 + I));
      end loop;
      Buf (32) := 16#2A#;

      Shared_Fields
        (Buf, 1, 35, TOff, TSize, SOff, SSize, TSh, SSh, E);
      Assert (E = None, "shared fields parse");
      Assert (TSh, "type shared");
      Assert (not SSh, "space inline");
      Assert (TOff = 13 and then TSize = 10, "type field offsets");

      Rewrite_Inline
        (Buf, 1, 35, Type_B, Space_B, Out_B, Out_Len, E);
      Assert (E = None, "rewrite succeeds, got " & E'Image);

      Attr_Value_At
        (Out_B (1 .. Out_Len), 1, Out_Len, Class, Elem, D_Pos, D_Len, E);
      Assert (E = None, "rewritten value parses, got " & E'Image);
      Assert (Class = 0, "fixed point");
      Assert (Elem = 4, "element size");
      Assert (D_Len = 4, "data length");
      Assert (Out_B (D_Pos) = 16#2A#, "data byte preserved");
   end Test_Shared_Attribute_Rewrite;

   function Suite return Access_Test_Suite is
      S : constant Access_Test_Suite := New_Suite;
   begin
      S.Add_Test (Runner.Create ("compact v3", Test_Compact_V3'Access));
      S.Add_Test (Runner.Create ("compact v4", Test_Compact_V4'Access));
      S.Add_Test (Runner.Create ("compact size mismatch", Test_Compact_Size_Mismatch'Access));
      S.Add_Test (Runner.Create ("compact truncated", Test_Compact_Truncated'Access));
      S.Add_Test (Runner.Create ("shared attribute rewrite", Test_Shared_Attribute_Rewrite'Access));
      return S;
   end Suite;

end Compact_Cases;
