--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0

pragma SPARK_Mode (On);

package body Hdf5_Spot.Attributes is

   --  Header-image cap is the caller's buffer length (see
   --  Hdf5_Spot.Max_Header_Image for the convenience default).
   --  Object header blocks above this are Unsupported (same cap as
   --  the Groups reader, so every walk fits its chunk).

   function Undefined_Offset (S_Off : Natural) return Unsigned_64 is
     (case S_Off is
         when 2 => 16#FFFF#,
         when 4 => 16#FFFF_FFFF#,
         when others => Unsigned_64'Last)
   with Inline;

   --  Attribute Info message 0x0015: a defined fractal-heap address
   --  means the attributes are stored densely (fractal heap + v2
   --  B-tree). That layout is Unsupported; returning it here keeps a
   --  dense object from looking as if it had no attributes.
   procedure Check_Attribute_Info
     (Buf     : Byte_Buffer;
      P       : Buffer_Index;
      S_Off   : Natural;
      M_Size  : Natural;
      Error   : out Error_Kind)
   with
     Pre => S_Off in 2 | 4 | 8
       and then M_Size in 2 .. Max_Attr_Msg
       and then P >= Buf'First
       and then P + 8 + Buffer_Index (M_Size) <= Buf'Last + 1
       and then Buf'Last <= Buffer_Index'Last - 16_384
   is
      Flags : Unsigned_8;
      Need  : Natural;
      Heap_At : Buffer_Index;
   begin
      Error := Bad_Layout;
      if M_Size < 2 then
         return;
      end if;
      if Buf (P + 8) /= 0 then
         Error := Bad_Version;
         return;
      end if;
      Flags := Buf (P + 9);
      Need := 2 + (if (Flags and 16#01#) /= 0 then 2 else 0) + S_Off;
      if M_Size < Need then
         return;
      end if;
      Heap_At := P + 8 + 2
        + (if (Flags and 16#01#) /= 0 then 2 else 0);
      if Get_Offset_LE (Buf, Heap_At, S_Off)
        /= Undefined_Offset (S_Off)
      then
         Error := Unsupported;
         return;
      end if;
      Error := None;
   end Check_Attribute_Info;

   function Pad8 (N : Natural) return Natural is
     ((N + 7) / 8 * 8)
   with
     Pre => N <= Max_Attr_Msg,
     Post => Pad8'Result >= N
       and then Pad8'Result <= Max_Attr_Msg + 7;

   --  Shared field layout for one attribute message body: version and
   --  padding rule, size fields, then the relative offsets of the
   --  name, datatype description, dataspace description, and data.
   --  Offsets are relative to Body_Pos; every offset plus its field
   --  stays inside Body_Size on a None return.
   procedure Locate_Fields
     (Buf        : Byte_Buffer;
      Body_Pos   : Buffer_Index;
      Body_Size  : Natural;
      Name_Off   : out Natural;
      Name_Size  : out Natural;
      Name_Len   : out Natural;
      Type_Off   : out Natural;
      Type_Size  : out Natural;
      Space_Off  : out Natural;
      Space_Size : out Natural;
      Data_Off   : out Natural;
      Type_Shared  : out Boolean;
      Space_Shared : out Boolean;
      Error      : out Error_Kind)
   with
     Pre => Body_Pos >= Buf'First
       and then Body_Pos + 7 <= Buf'Last
       and then Body_Size <= Max_Attr_Msg
       and then Body_Pos + Body_Size <= Buf'Last + 1
       and then Buf'Last <= Buffer_Index'Last - 16_384,
     Post => (if Error = None then
                Name_Off + Name_Size <= Body_Size
                and then Type_Off + Type_Size <= Body_Size
                and then Space_Off + Space_Size <= Body_Size
                and then Data_Off <= Body_Size
                and then Name_Len < Name_Size
                and then Name_Size in 1 .. Max_Attr_Name + 1
                and then Type_Size in 1 .. Max_Dtype_Size
                and then Space_Size in 1 .. Max_Dspace_Size)
   is
      Version : Unsigned_8;
      Flags   : Unsigned_8;
      Padded  : Boolean;
      Fixed   : Natural;
      NS      : Natural;
      TS      : Natural;
      SS      : Natural;
      NF      : Natural;
      TF      : Natural;
      SF      : Natural;
      Len     : Natural;
   begin
      Name_Off := 0; Name_Size := 0; Name_Len := 0;
      Type_Off := 0; Type_Size := 0;
      Space_Off := 0; Space_Size := 0;
      Data_Off := 0;
      Type_Shared := False;
      Space_Shared := False;
      Error := Bad_Layout;

      if Body_Size < 8 then
         return;
      end if;
      Version := Buf (Body_Pos);
      if Version = 1 then
         Padded := True;
      elsif Version = 2 or else Version = 3 then
         Padded := False;
      else
         Error := Unsupported;
         return;
      end if;

      --  Version 3 adds one Name Character Set Encoding byte after
      --  the three size fields; there are no reserved bytes.
      Fixed := (if Version = 3 then 9 else 8);
      if Body_Size < Fixed then
         return;
      end if;

      if Version /= 1 then
         Flags := Buf (Body_Pos + 1);
         if (Flags and 16#FC#) /= 0 then
            --  Bits 2..7 are reserved. Bits 0 and 1 mark a shared
            --  datatype/dataspace: the field is a shared-message
            --  reference, resolved before Attr_Value_At.
            Error := Unsupported;
            return;
         end if;
         Type_Shared := (Flags and 16#01#) /= 0;
         Space_Shared := (Flags and 16#02#) /= 0;
      end if;

      NS := Natural (Get_U16_LE (Buf, Body_Pos + 2));
      TS := Natural (Get_U16_LE (Buf, Body_Pos + 4));
      SS := Natural (Get_U16_LE (Buf, Body_Pos + 6));
      if NS = 0 or else NS > Max_Attr_Name + 1 then
         Error := Unsupported;
         return;
      end if;
      if TS = 0 or else SS = 0 then
         return;
      end if;
      if TS > Max_Dtype_Size or else SS > Max_Dspace_Size then
         Error := Unsupported;
         return;
      end if;

      --  Subtraction-first: each remainder is non-negative because
      --  the previous field fit.
      NF := (if Padded then Pad8 (NS) else NS);
      TF := (if Padded then Pad8 (TS) else TS);
      SF := (if Padded then Pad8 (SS) else SS);
      if NF > Body_Size
        or else TF > Body_Size - NF
        or else SF > Body_Size - (NF + TF)
        or else Fixed > Body_Size - (NF + TF + SF)
      then
         return;
      end if;

      --  The name must contain a NUL inside its size field;
      --  interior NULs only shorten it.
      Len := NS;
      for I in 0 .. NS - 1 loop
         pragma Loop_Invariant (Len = NS);
         if Buf (Body_Pos + Buffer_Index (Fixed + I)) = 0 then
            Len := I;
            exit;
         end if;
      end loop;
      if Len = NS then
         return;
      end if;

      Name_Off := Fixed;
      Name_Size := NS;
      Name_Len := Len;
      Type_Off := Fixed + NF;
      Type_Size := TS;
      Space_Off := Fixed + NF + TF;
      Space_Size := SS;
      Data_Off := Fixed + NF + TF + SF;
      Error := None;
   end Locate_Fields;

   procedure Attr_Name_At
     (Buf       : Byte_Buffer;
      Body_Pos  : Buffer_Index;
      Body_Size : Natural;
      Name      : out Attr_Name;
      Error     : out Error_Kind)
   is
      Name_Off   : Natural;
      Name_Size  : Natural;
      Name_Len   : Natural;
      Type_Off   : Natural;
      Type_Size  : Natural;
      Space_Off  : Natural;
      Space_Size : Natural;
      Data_Off   : Natural;
      Type_Shared  : Boolean;
      Space_Shared : Boolean;
      E          : Error_Kind;
   begin
      Name := (Len => 0, Text => [others => 0]);
      Error := Bad_Layout;

      Locate_Fields
        (Buf, Body_Pos, Body_Size,
         Name_Off, Name_Size, Name_Len,
         Type_Off, Type_Size, Space_Off, Space_Size, Data_Off,
         Type_Shared, Space_Shared, E);
      if E /= None then
         Error := E;
         return;
      end if;

      --  Re-validation: honest defense that also discharges the
      --  copy bounds below (Locate_Fields guarantees these, the
      --  prover reasons cheaper from locals).
      if Name_Off < 8
        or else Name_Size = 0
        or else Name_Size > Max_Attr_Name + 1
        or else Name_Len >= Name_Size
        or else Type_Size = 0
        or else Type_Size > Max_Dtype_Size
        or else Space_Size = 0
        or else Space_Size > Max_Dspace_Size
        or else Type_Off + Type_Size > Body_Size
        or else Space_Off + Space_Size > Body_Size
        or else Data_Off > Body_Size
        or else Name_Off + Name_Len > Body_Size
      then
         return;
      end if;
      for I in 1 .. Name_Len loop
         pragma Loop_Invariant (I <= Name_Len);
         Name.Text (Buffer_Index (I)) :=
           Buf (Body_Pos + Buffer_Index (Name_Off + (I - 1)));
      end loop;
      Name.Len := Name_Len;
      Error := None;
   end Attr_Name_At;

   procedure Attr_Value_At
     (Buf        : Byte_Buffer;
      Body_Pos   : Buffer_Index;
      Body_Size  : Natural;
      Class_Code : out Unsigned_8;
      Elem_Size  : out Positive;
      Data_Pos   : out Buffer_Index;
      Data_Len   : out Natural;
      Error      : out Error_Kind)
   is
      Name_Off   : Natural;
      Name_Size  : Natural;
      Name_Len   : Natural;
      Type_Off   : Natural;
      Type_Size  : Natural;
      Space_Off  : Natural;
      Space_Size : Natural;
      Data_Off   : Natural;
      Type_Shared  : Boolean;
      Space_Shared : Boolean;
      E          : Error_Kind;
      Raw        : Unsigned_32;
      Size       : Natural;
   begin
      Class_Code := 16#FF#;
      Elem_Size := 1;
      Data_Pos := Buf'First;
      Data_Len := 0;
      Error := Bad_Layout;

      Locate_Fields
        (Buf, Body_Pos, Body_Size,
         Name_Off, Name_Size, Name_Len,
         Type_Off, Type_Size, Space_Off, Space_Size, Data_Off,
         Type_Shared, Space_Shared, E);
      if E /= None then
         Error := E;
         return;
      end if;

      --  Re-validation first: the name fields are already known
      --  good, which also keeps every offset below in range.
      if Name_Off < 8
        or else Name_Size = 0
        or else Name_Size > Max_Attr_Name + 1
        or else Name_Len >= Name_Size
        or else Type_Off < 8
        or else Space_Off < 8
        or else Data_Off < 8
      then
         return;
      end if;

      Error := Unsupported;
      if Type_Shared or else Space_Shared then
         --  Shared references are resolved into an inline body before
         --  this parser runs; an unresolved reference is never read.
         return;
      end if;

      --  Datatype description: same body shape as the datatype
      --  message (class/version, byte order, size). Fixed-point and
      --  floating-point, little-endian, 1/2/4/8 bytes only.
      if Type_Size < 8 or else Type_Off + 8 > Body_Size then
         Error := Bad_Layout;
         return;
      end if;
      if (Buf (Body_Pos + Buffer_Index (Type_Off)) and 16#0F#)
        /= Class_Fixed_Point
        and then (Buf (Body_Pos + Buffer_Index (Type_Off)) and 16#0F#)
          /= Class_Floating
      then
         return;
      end if;
      if (Buf (Body_Pos + Buffer_Index (Type_Off + 1)) and 16#01#) /= 0 then
         return;
      end if;
      Raw := Get_U32_LE (Buf, Body_Pos + Buffer_Index (Type_Off + 4));
      Size := (if Raw in 1 | 2 | 4 | 8 then Natural (Raw) else 0);
      if Size = 0 then
         return;
      end if;

      --  Dataspace description, scalar only: version 1 (8-byte
      --  header) or version 2 (4-byte header, type byte 0),
      --  rank 0, no maxima, no permutation. Anything else (arrays,
      --  shared references) is a later milestone.
      if Space_Size < 4 or else Space_Off + 4 > Body_Size then
         Error := Bad_Layout;
         return;
      end if;
      declare
         Ver : constant Unsigned_8 :=
           Buf (Body_Pos + Buffer_Index (Space_Off));
      begin
         if Ver = 1 then
            if Space_Size < 8 or else Space_Off + 8 > Body_Size then
               Error := Bad_Layout;
               return;
            end if;
         elsif Ver = 2 then
            if Buf (Body_Pos + Buffer_Index (Space_Off + 3)) /= 0 then
               return;
            end if;
         else
            return;
         end if;
      end;
      if Buf (Body_Pos + Buffer_Index (Space_Off + 1)) /= 0
        or else Buf (Body_Pos + Buffer_Index (Space_Off + 2)) /= 0
      then
         return;
      end if;

      if Size > Max_Attr_Data or else Data_Off + Size > Body_Size then
         Error := Bad_Layout;
         return;
      end if;

      Class_Code :=
        Buf (Body_Pos + Buffer_Index (Type_Off)) and 16#0F#;
      Elem_Size := Size;
      Data_Pos := Body_Pos + Buffer_Index (Data_Off);
      Data_Len := Size;
      Error := None;
   end Attr_Value_At;

   procedure Shared_Fields
     (Buf          : Byte_Buffer;
      Body_Pos     : Buffer_Index;
      Body_Size    : Natural;
      Type_Off     : out Natural;
      Type_Size    : out Natural;
      Space_Off    : out Natural;
      Space_Size   : out Natural;
      Type_Shared  : out Boolean;
      Space_Shared : out Boolean;
      Error        : out Error_Kind)
   is
      Name_Off   : Natural;
      Name_Size  : Natural;
      Name_Len   : Natural;
      Data_Off   : Natural;
      E          : Error_Kind;
   begin
      Type_Off := 0;
      Type_Size := 0;
      Space_Off := 0;
      Space_Size := 0;
      Type_Shared := False;
      Space_Shared := False;

      Locate_Fields
        (Buf, Body_Pos, Body_Size,
         Name_Off, Name_Size, Name_Len,
         Type_Off, Type_Size, Space_Off, Space_Size, Data_Off,
         Type_Shared, Space_Shared, E);
      Error := E;
   end Shared_Fields;

   procedure Rewrite_Inline
     (Buf        : Byte_Buffer;
      Body_Pos   : Buffer_Index;
      Body_Size  : Natural;
      Type_Body  : Byte_Buffer;
      Space_Body : Byte_Buffer;
      Out_Buf    : out Byte_Buffer;
      Out_Len    : out Natural;
      Error      : out Error_Kind)
   is
      Name_Off   : Natural;
      Name_Size  : Natural;
      Name_Len   : Natural;
      Type_Off   : Natural;
      Type_Size  : Natural;
      Space_Off  : Natural;
      Space_Size : Natural;
      Data_Off   : Natural;
      Type_Sh    : Boolean;
      Space_Sh   : Boolean;
      E          : Error_Kind;
      Data_Len   : Natural;
      Type_Len   : constant Natural := Type_Body'Length;
      Space_Len  : constant Natural := Space_Body'Length;
      New_Len    : Natural;
      Tmp        : Byte_Buffer (1 .. 512) := [others => 0];
      O          : Buffer_Index;
   begin
      Out_Len := 0;
      Out_Buf := [others => 0];
      Error := Bad_Layout;

      Locate_Fields
        (Buf, Body_Pos, Body_Size,
         Name_Off, Name_Size, Name_Len,
         Type_Off, Type_Size, Space_Off, Space_Size, Data_Off,
         Type_Sh, Space_Sh, E);
      if E /= None then
         Error := E;
         return;
      end if;

      if Name_Size = 0
        or else Name_Size > Max_Attr_Name + 1
        or else Name_Off < 8
        or else Data_Off < 8
        or else Data_Off > Body_Size
      then
         return;
      end if;
      Data_Len := Body_Size - Data_Off;
      if Data_Len > Max_Attr_Data then
         Error := Unsupported;
         return;
      end if;

      New_Len := 9 + Name_Size + Type_Len + Space_Len + Data_Len;
      if New_Len > Tmp'Length or else New_Len > Out_Buf'Length then
         Error := Unsupported;
         return;
      end if;

      --  Version 3 header: version, flags, name size, datatype size,
      --  dataspace size, character set.
      Tmp (1) := 3;
      Tmp (2) := 0;
      Tmp (3) := Unsigned_8 (Unsigned_16 (Name_Size) and 16#FF#);
      Tmp (4) := Unsigned_8 (Shift_Right (Unsigned_16 (Name_Size), 8));
      Tmp (5) := Unsigned_8 (Unsigned_16 (Type_Len) and 16#FF#);
      Tmp (6) := Unsigned_8 (Shift_Right (Unsigned_16 (Type_Len), 8));
      Tmp (7) := Unsigned_8 (Unsigned_16 (Space_Len) and 16#FF#);
      Tmp (8) := Unsigned_8 (Shift_Right (Unsigned_16 (Space_Len), 8));
      Tmp (9) := 0;

      for I in 1 .. Name_Size loop
         pragma Loop_Invariant (9 + Buffer_Index (I) <= 512);
         Tmp (9 + Buffer_Index (I)) :=
           Buf (Body_Pos + Buffer_Index (Name_Off + (I - 1)));
      end loop;
      for I in 1 .. Type_Len loop
         pragma Loop_Invariant (9 + Buffer_Index (Name_Size)
                                  + Buffer_Index (I) <= 512);
         Tmp (9 + Buffer_Index (Name_Size) + Buffer_Index (I)) :=
           Type_Body (Type_Body'First + (I - 1));
      end loop;
      for I in 1 .. Space_Len loop
         pragma Loop_Invariant (9 + Buffer_Index (Name_Size)
                                  + Buffer_Index (Type_Len)
                                  + Buffer_Index (I) <= 512);
         Tmp (9 + Buffer_Index (Name_Size) + Buffer_Index (Type_Len)
                + Buffer_Index (I)) :=
           Space_Body (Space_Body'First + (I - 1));
      end loop;
      for I in 1 .. Data_Len loop
         pragma Loop_Invariant (9 + Buffer_Index (Name_Size)
                                  + Buffer_Index (Type_Len)
                                  + Buffer_Index (Space_Len)
                                  + Buffer_Index (I) <= 512);
         Tmp (9 + Buffer_Index (Name_Size) + Buffer_Index (Type_Len)
                + Buffer_Index (Space_Len) + Buffer_Index (I)) :=
           Buf (Body_Pos + Buffer_Index (Data_Off + (I - 1)));
      end loop;

      O := Out_Buf'First;
      for I in 1 .. New_Len loop
         pragma Loop_Invariant
           (O + Buffer_Index (New_Len) - 1 <= Out_Buf'Last);
         Out_Buf (O + Buffer_Index (I) - 1) := Tmp (I);
      end loop;
      Out_Len := New_Len;
      Error := None;
   end Rewrite_Inline;

   procedure List_Names
     (Buf     : Byte_Buffer;
      Hdr_Pos : Buffer_Index;
      S_Off   : Natural;
      S_Len   : Natural;
      Names   : out Attr_Name_Array;
      Count   : out Natural;
      Error   : out Error_Kind)
   is
      pragma Unreferenced (S_Len);
      Msg_Count : Unsigned_16;
      Hdr_Size  : Unsigned_32;
      Total     : Natural;
      Hdr_End   : Buffer_Index;
      P         : Buffer_Index;
      M_Type    : Unsigned_16;
      M_Size    : Unsigned_16;
      Tmp       : Attr_Name;
      E         : Error_Kind;
   begin
      for N in Names'Range loop
         Names (N) := (Len => 0, Text => [others => 0]);
      end loop;
      Count := 0;
      Error := Bad_Version;

      if Buf (Hdr_Pos) /= 1 then
         return;
      end if;
      Msg_Count := Get_U16_LE (Buf, Hdr_Pos + 2);
      Hdr_Size := Get_U32_LE (Buf, Hdr_Pos + 8);

      Error := Unsupported;
      if Msg_Count = 0 or else Msg_Count > 64 then
         return;
      end if;
      if Hdr_Size > Unsigned_32 (Buf'Length - 16) then
         return;
      end if;
      Total := 16 + Natural (Hdr_Size);
      if Total > Natural (Buf'Last) - Natural (Hdr_Pos) + 1 then
         Error := Truncated;
         return;
      end if;
      Hdr_End := Hdr_Pos + Buffer_Index (Total);

      P := Hdr_Pos + 16;
      for M in 1 .. 64 loop
         pragma Loop_Invariant (P >= Hdr_Pos + 16);
         pragma Loop_Invariant (P <= Hdr_End + 7);
         pragma Loop_Invariant (Count <= Max_Attrs);
         exit when M > Natural (Msg_Count);
         --  Eight bytes for the message header, inside the
         --  declared message area; the sums stay small because
         --  P never leaves Hdr_End by more than one advance.
         if P + 8 > Hdr_End then
            Error := Truncated;
            return;
         end if;
         M_Type := Get_U16_LE (Buf, P);
         M_Size := Get_U16_LE (Buf, P + 2);

         if M_Type = Msg_Continuation then
            Error := Unsupported;
            return;
         end if;
         if Natural (M_Size) > Max_Attr_Msg then
            Error := Unsupported;
            return;
         end if;
         if P + 8 + Natural (M_Size) > Hdr_End then
            Error := Truncated;
            return;
         end if;

         if M_Type = Msg_Attribute_Info then
            if M_Size < 2 then
               Error := Bad_Layout;
               return;
            end if;
            declare
               IE : Error_Kind;
            begin
               Check_Attribute_Info
                 (Buf, P, S_Off, Natural (M_Size), IE);
               if IE /= None then
                  Error := IE;
                  return;
               end if;
            end;
         end if;

         if M_Type = Msg_Attribute and then M_Size >= 8 then
            if Count = Max_Attrs then
               Error := Unsupported;
               return;
            end if;
            Attr_Name_At
              (Buf, P + 8, Natural (M_Size), Tmp, E);
            if E = None then
               Count := Count + 1;
               Names (Count) := Tmp;
            end if;
         end if;

         declare
            Adv : constant Integer :=
              8 + Integer (M_Size) + ((-(Integer (M_Size))) mod 8);
         begin
            P := P + Buffer_Index (Adv);
         end;
      end loop;

      Error := None;
   end List_Names;

   procedure Find_Value
     (Buf        : Byte_Buffer;
      Hdr_Pos    : Buffer_Index;
      S_Off      : Natural;
      S_Len      : Natural;
      Want       : Byte_Buffer;
      Class_Code : out Unsigned_8;
      Elem_Size  : out Positive;
      Data_Pos   : out Buffer_Index;
      Data_Len   : out Natural;
      Error      : out Error_Kind)
   is
      pragma Unreferenced (S_Len);
      Msg_Count : Unsigned_16;
      Hdr_Size  : Unsigned_32;
      Total     : Natural;
      Hdr_End   : Buffer_Index;
      P         : Buffer_Index;
      M_Type    : Unsigned_16;
      M_Size    : Unsigned_16;
      Tmp       : Attr_Name;
      E         : Error_Kind;
      Match     : Boolean;
   begin
      Class_Code := 16#FF#;
      Elem_Size := 1;
      Data_Pos := Buf'First;
      Data_Len := 0;
      Error := Bad_Version;

      if Want'Length = 0 then
         Error := Not_Found;
         return;
      end if;
      if Buf (Hdr_Pos) /= 1 then
         return;
      end if;
      Msg_Count := Get_U16_LE (Buf, Hdr_Pos + 2);
      Hdr_Size := Get_U32_LE (Buf, Hdr_Pos + 8);

      Error := Unsupported;
      if Msg_Count = 0 or else Msg_Count > 64 then
         return;
      end if;
      if Hdr_Size > Unsigned_32 (Buf'Length - 16) then
         return;
      end if;
      Total := 16 + Natural (Hdr_Size);
      if Total > Natural (Buf'Last) - Natural (Hdr_Pos) + 1 then
         Error := Truncated;
         return;
      end if;
      Hdr_End := Hdr_Pos + Buffer_Index (Total);

      P := Hdr_Pos + 16;
      for M in 1 .. 64 loop
         pragma Loop_Invariant (P >= Hdr_Pos + 16);
         pragma Loop_Invariant (P <= Hdr_End + 7);
         exit when M > Natural (Msg_Count);
         if P + 8 > Hdr_End then
            Error := Truncated;
            return;
         end if;
         M_Type := Get_U16_LE (Buf, P);
         M_Size := Get_U16_LE (Buf, P + 2);

         if M_Type = Msg_Continuation then
            Error := Unsupported;
            return;
         end if;
         if Natural (M_Size) > Max_Attr_Msg then
            Error := Unsupported;
            return;
         end if;
         if P + 8 + Natural (M_Size) > Hdr_End then
            Error := Truncated;
            return;
         end if;

         if M_Type = Msg_Attribute_Info then
            if M_Size < 2 then
               Error := Bad_Layout;
               return;
            end if;
            declare
               IE : Error_Kind;
            begin
               Check_Attribute_Info
                 (Buf, P, S_Off, Natural (M_Size), IE);
               if IE /= None then
                  Error := IE;
                  return;
               end if;
            end;
         end if;

         if M_Type = Msg_Attribute and then M_Size >= 8 then
            Attr_Name_At
              (Buf, P + 8, Natural (M_Size), Tmp, E);
            if E = None and then Tmp.Len = Want'Length then
               Match := True;
               for I in 1 .. Tmp.Len loop
                  pragma Loop_Invariant (I <= Tmp.Len);
                  if Tmp.Text (Buffer_Index (I))
                    /= Want (Want'First + (I - 1))
                  then
                     Match := False;
                     exit;
                  end if;
               end loop;
               if Match then
                  Attr_Value_At
                    (Buf, P + 8, Natural (M_Size),
                     Class_Code, Elem_Size, Data_Pos, Data_Len, E);
                  Error := E;
                  return;
               end if;
            end if;
         end if;

         declare
            Adv : constant Integer :=
              8 + Integer (M_Size) + ((-(Integer (M_Size))) mod 8);
         begin
            P := P + Buffer_Index (Adv);
         end;
      end loop;

      Error := Not_Found;
   end Find_Value;

   procedure Dense_Info
     (Buf      : Byte_Buffer;
      Hdr_Pos  : Buffer_Index;
      S_Off    : Natural;
      S_Len    : Natural;
      Has_Info : out Boolean;
      Dense    : out Boolean;
      Heap     : out Unsigned_64;
      Btree    : out Unsigned_64;
      Error    : out Error_Kind)
   is
      pragma Unreferenced (S_Len);
      Msg_Count : Unsigned_16;
      Hdr_Size  : Unsigned_32;
      Total     : Natural;
      Hdr_End   : Buffer_Index;
      P         : Buffer_Index;
      M_Type    : Unsigned_16;
      M_Size    : Unsigned_16;
      F         : Unsigned_8;
      Base      : Natural;
      Undefined : constant Unsigned_64 := Undefined_Offset (S_Off);
   begin
      Has_Info := False;
      Dense := False;
      Heap := Undefined;
      Btree := Undefined;
      Error := Bad_Version;

      if Buf (Hdr_Pos) /= 1 then
         return;
      end if;
      Msg_Count := Get_U16_LE (Buf, Hdr_Pos + 2);
      Hdr_Size := Get_U32_LE (Buf, Hdr_Pos + 8);
      Error := Unsupported;
      if Msg_Count = 0 or else Msg_Count > 64 then
         return;
      end if;
      if Hdr_Size > Unsigned_32 (Buf'Length - 16) then
         return;
      end if;
      Total := 16 + Natural (Hdr_Size);
      if Total > Natural (Buf'Last) - Natural (Hdr_Pos) + 1 then
         Error := Truncated;
         return;
      end if;
      Hdr_End := Hdr_Pos + Buffer_Index (Total);

      P := Hdr_Pos + 16;
      for M in 1 .. 64 loop
         pragma Loop_Invariant (P >= Hdr_Pos + 16);
         pragma Loop_Invariant (P <= Hdr_End + 7);
         exit when M > Natural (Msg_Count);
         if P + 8 > Hdr_End then
            Error := Truncated;
            return;
         end if;
         M_Type := Get_U16_LE (Buf, P);
         M_Size := Get_U16_LE (Buf, P + 2);
         if M_Type = Msg_Continuation then
            Error := Unsupported;
            return;
         end if;
         if Natural (M_Size) > Max_Attr_Msg then
            Error := Unsupported;
            return;
         end if;
         if P + 8 + Natural (M_Size) > Hdr_End then
            Error := Truncated;
            return;
         end if;

         if M_Type = Msg_Attribute_Info then
            if M_Size < 2 then
               Error := Bad_Layout;
               return;
            end if;
            if Buf (P + 8) /= 0 then
               Error := Bad_Version;
               return;
            end if;
            F := Buf (P + 9);
            Base := Natural (P + 8) + 2;
            if (F and 16#01#) /= 0 then
               Base := Base + 2;
            end if;
            declare
               Need : constant Natural :=
                 2 + (if (F and 16#01#) /= 0 then 2 else 0)
                 + 2 * S_Off
                 + (if (F and 16#02#) /= 0 then S_Off else 0);
            begin
               if Natural (M_Size) < Need then
                  Error := Bad_Layout;
                  return;
               end if;
            end;
            Heap := Get_Offset_LE (Buf, Buffer_Index (Base), S_Off);
            Btree := Get_Offset_LE
              (Buf, Buffer_Index (Base + S_Off), S_Off);
            Has_Info := True;
            if Heap = Undefined and then Btree = Undefined then
               Dense := False;
               Error := None;
               return;
            elsif Heap = Undefined or else Btree = Undefined then
               Error := Bad_Layout;
               return;
            else
               Dense := True;
               Error := None;
               return;
            end if;
         end if;

         declare
            Adv : constant Integer :=
              8 + Integer (M_Size) + ((-(Integer (M_Size))) mod 8);
         begin
            P := P + Buffer_Index (Adv);
         end;
      end loop;

      Error := None;
   end Dense_Info;


end Hdf5_Spot.Attributes;
