--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0

pragma SPARK_Mode (On);

package body Hdf5_Spot.Dense_Write is

   Undefined : constant Unsigned_64 := Unsigned_64'Last;

   --  Saturating powers of two: callers compare the result against
   --  Max_Block_Bytes/Max_Node_Bytes and reject an overflow.
   Powers_Of_Two : constant array (0 .. 7) of Natural :=
     (512, 1_024, 2_048, 4_096, 8_192, 16_384, 32_768, 65_536);

   function Next_Pow2 (Need : Natural) return Natural is
   begin
      for K in Powers_Of_Two'Range loop
         if Powers_Of_Two (K) >= Need then
            return Powers_Of_Two (K);
         end if;
      end loop;
      return 65_536;
   end Next_Pow2;

   function Heap_Block_Bytes
     (Off_W : Natural; Object_Bytes : Natural) return Natural
   is
      HB : constant Natural := Direct_Header_Bytes (Off_W);
   begin
      if Object_Bytes > Max_Block_Bytes - HB then
         return Max_Block_Bytes;
      end if;
      return Next_Pow2 (HB + Object_Bytes);
   end Heap_Block_Bytes;

   function Node_Bytes
     (Count : Natural; Rec_Bytes : Natural) return Natural
   is
      Need : constant Natural := 6 + Count * Rec_Bytes + 4;
   begin
      if Need > Max_Node_Bytes then
         return Max_Node_Bytes;
      end if;
      return Next_Pow2 (Need);
   end Node_Bytes;

   --  Little-endian field of Width bytes (1 .. 8). Put_Offset_LE only
   --  accepts 2/4/8-byte widths; a 40-bit heap offset needs five.
   procedure Put_Var
     (Buf   : in out Byte_Buffer;
      Pos   : Natural;
      V     : Unsigned_64;
      Width : Natural)
   with Pre => Width in 1 .. 8
     and then Pos >= Buf'First
     and then Pos <= Buf'Last
     and then Width <= Buf'Last - Pos + 1
   is
      X : Unsigned_64 := V;
   begin
      for I in 0 .. Width - 1 loop
         pragma Loop_Invariant (Pos + I <= Pos + Width - 1);
         Buf (Buffer_Index (Pos + I)) :=
           Unsigned_8 (X and 16#FF#);
         X := Shift_Right (X, 8);
      end loop;
   end Put_Var;

   procedure Sort_By_Hash (R : in out Record_Array) is
   begin
      if R'Length <= 1 then
         return;
      end if;
      for I in R'First + 1 .. R'Last loop
         pragma Loop_Invariant (I in R'First + 1 .. R'Last);
         declare
            J : Natural := I;
            T : Record_Info;
         begin
            while J > R'First loop
               pragma Loop_Variant (Decreases => J);
               pragma Loop_Invariant (J in R'First .. I);
               if R (J).Hash >= R (J - 1).Hash then
                  exit;
               end if;
               T := R (J - 1);
               R (J - 1) := R (J);
               R (J) := T;
               J := J - 1;
            end loop;
         end;
      end loop;
   end Sort_By_Hash;

   procedure Encode_Heap_Header
     (Buf        : in out Byte_Buffer;
      Pos        : Natural;
      Id_Len     : Natural;
      Max_Bits   : Natural;
      Block_Size : Natural;
      N_Objects  : Natural;
      Free_Bytes : Natural;
      Root_Addr  : File_Offset;
      Error      : out Error_Kind)
   is
      Last : constant Natural := Pos + Heap_Header_Bytes - 1;
   begin
      Error := Bad_Layout;
      if Pos < Buf'First or else Last > Buf'Last then
         Error := No_Space;
         return;
      end if;
      if Id_Len /= 1 + Id_Offset_Width (Max_Bits) + 2 then
         return;
      end if;
      if Block_Size < Direct_Header_Bytes (Id_Offset_Width (Max_Bits))
        or else Block_Size > Max_Block_Bytes
      then
         return;
      end if;
      if (Unsigned_32 (Block_Size) and Unsigned_32 (Block_Size - 1)) /= 0
        or else N_Objects > Max_Objects
        or else Free_Bytes
          > Block_Size - Direct_Header_Bytes (Id_Offset_Width (Max_Bits))
      then
         return;
      end if;

      for B in 0 .. Heap_Header_Bytes - 1 loop
         pragma Loop_Invariant (Pos + B <= Last);
         Buf (Buffer_Index (Pos + B)) := 0;
      end loop;

      Buf (Buffer_Index (Pos)) := 16#46#;      --  F
      Buf (Buffer_Index (Pos + 1)) := 16#52#;  --  R
      Buf (Buffer_Index (Pos + 2)) := 16#48#;  --  H
      Buf (Buffer_Index (Pos + 3)) := 16#50#;  --  P
      Buf (Buffer_Index (Pos + 4)) := 0;
      Put_U16_LE (Buf, Buffer_Index (Pos + 5), Unsigned_16 (Id_Len));
      Put_U16_LE (Buf, Buffer_Index (Pos + 7), 0);
      Buf (Buffer_Index (Pos + 9)) := 16#02#;
      Put_U32_LE (Buf, Buffer_Index (Pos + 10), 4_096);
      Put_Offset_LE (Buf, Buffer_Index (Pos + 14), 0, 8);
      Put_Offset_LE (Buf, Buffer_Index (Pos + 22), Undefined, 8);
      Put_Offset_LE
        (Buf, Buffer_Index (Pos + 30), Unsigned_64 (Free_Bytes), 8);
      Put_Offset_LE (Buf, Buffer_Index (Pos + 38), Undefined, 8);
      Put_Offset_LE
        (Buf, Buffer_Index (Pos + 46), Unsigned_64 (Block_Size), 8);
      Put_Offset_LE
        (Buf, Buffer_Index (Pos + 54), Unsigned_64 (Block_Size), 8);
      Put_Offset_LE (Buf, Buffer_Index (Pos + 62), 0, 8);
      Put_Offset_LE
        (Buf, Buffer_Index (Pos + 70), Unsigned_64 (N_Objects), 8);
      Put_U16_LE (Buf, Buffer_Index (Pos + 110), 4);
      Put_Offset_LE
        (Buf, Buffer_Index (Pos + 112), Unsigned_64 (Block_Size), 8);
      Put_Offset_LE
        (Buf, Buffer_Index (Pos + 120), 65_536, 8);
      Put_U16_LE (Buf, Buffer_Index (Pos + 128), Unsigned_16 (Max_Bits));
      Put_U16_LE (Buf, Buffer_Index (Pos + 130), 1);
      Put_Offset_LE
        (Buf, Buffer_Index (Pos + 132), Unsigned_64 (Root_Addr), 8);
      Put_U16_LE (Buf, Buffer_Index (Pos + 140), 0);

      declare
         Sum : constant Unsigned_32 :=
           Jenkins_Lookup3 (Buf (Buffer_Index (Pos)
             .. Buffer_Index (Pos + 141)));
      begin
         Put_U32_LE (Buf, Buffer_Index (Pos + 142), Sum);
      end;
      Error := None;
   end Encode_Heap_Header;

   procedure Encode_Direct_Header
     (Buf       : in out Byte_Buffer;
      Pos       : Natural;
      Heap_Addr : File_Offset;
      Off_W     : Natural;
      Error     : out Error_Kind)
   is
      HB   : constant Natural := Direct_Header_Bytes (Off_W);
      Last : constant Natural := Pos + HB - 1;
   begin
      Error := Bad_Layout;
      if Pos < Buf'First or else Last > Buf'Last then
         Error := No_Space;
         return;
      end if;
      for B in 0 .. HB - 1 loop
         pragma Loop_Invariant (Pos + B <= Last);
         Buf (Buffer_Index (Pos + B)) := 0;
      end loop;
      Buf (Buffer_Index (Pos)) := 16#46#;      --  F
      Buf (Buffer_Index (Pos + 1)) := 16#48#;  --  H
      Buf (Buffer_Index (Pos + 2)) := 16#44#;  --  D
      Buf (Buffer_Index (Pos + 3)) := 16#42#;  --  B
      Buf (Buffer_Index (Pos + 4)) := 0;
      Put_Offset_LE
        (Buf, Buffer_Index (Pos + 5), Unsigned_64 (Heap_Addr), 8);
      Put_Var (Buf, Pos + 13, 0, Off_W);
      Error := None;
   end Encode_Direct_Header;

   procedure Seal_Direct_Block
     (Buf        : in out Byte_Buffer;
      Pos        : Natural;
      Block_Size : Natural;
      Off_W      : Natural;
      Error      : out Error_Kind)
   is
      Ck_At : constant Natural := Pos + 5 + 8 + Off_W;
   begin
      Error := Bad_Layout;
      if Pos < Buf'First
        or else Pos + Block_Size - 1 > Buf'Last
        or else Ck_At + 3 > Buf'Last
      then
         Error := No_Space;
         return;
      end if;
      if Block_Size < Direct_Header_Bytes (Off_W) then
         return;
      end if;
      for B in 0 .. 3 loop
         Buf (Buffer_Index (Ck_At + B)) := 0;
      end loop;
      declare
         Sum : constant Unsigned_32 :=
           Jenkins_Lookup3 (Buf (Buffer_Index (Pos)
             .. Buffer_Index (Pos + Block_Size - 1)));
      begin
         Put_U32_LE (Buf, Buffer_Index (Ck_At), Sum);
      end;
      Error := None;
   end Seal_Direct_Block;

   procedure Encode_Btree_Header
     (Buf       : in out Byte_Buffer;
      Pos       : Natural;
      Btype     : Unsigned_8;
      Node_Size : Natural;
      Rec_Bytes : Natural;
      Root      : File_Offset;
      Total     : Natural;
      Error     : out Error_Kind)
   is
      Last : constant Natural := Pos + Btree_Header_Bytes - 1;
   begin
      Error := Bad_Layout;
      if Pos < Buf'First or else Last > Buf'Last then
         Error := No_Space;
         return;
      end if;
      if Btype = Btree_Type_Link and then Rec_Bytes /= Link_Rec_Bytes then
         return;
      end if;
      if Btype = Btree_Type_Attr and then Rec_Bytes /= Attr_Rec_Bytes then
         return;
      end if;
      if Node_Size < 512 or else Node_Size > Max_Node_Bytes then
         return;
      end if;
      if (Unsigned_32 (Node_Size) and Unsigned_32 (Node_Size - 1)) /= 0 then
         return;
      end if;
      if Total > Max_Objects then
         return;
      end if;

      for B in 0 .. Btree_Header_Bytes - 1 loop
         pragma Loop_Invariant (Pos + B <= Last);
         Buf (Buffer_Index (Pos + B)) := 0;
      end loop;
      Buf (Buffer_Index (Pos)) := 16#42#;      --  B
      Buf (Buffer_Index (Pos + 1)) := 16#54#;  --  T
      Buf (Buffer_Index (Pos + 2)) := 16#48#;  --  H
      Buf (Buffer_Index (Pos + 3)) := 16#44#;  --  D
      Buf (Buffer_Index (Pos + 4)) := 0;
      Buf (Buffer_Index (Pos + 5)) := Btype;
      Put_U32_LE
        (Buf, Buffer_Index (Pos + 6), Unsigned_32 (Node_Size));
      Put_U16_LE
        (Buf, Buffer_Index (Pos + 10), Unsigned_16 (Rec_Bytes));
      Put_U16_LE (Buf, Buffer_Index (Pos + 12), 0);
      Buf (Buffer_Index (Pos + 14)) := 100;
      Buf (Buffer_Index (Pos + 15)) := 40;
      Put_Offset_LE
        (Buf, Buffer_Index (Pos + 16), Unsigned_64 (Root), 8);
      Put_U16_LE
        (Buf, Buffer_Index (Pos + 24), Unsigned_16 (Total));
      Put_Offset_LE
        (Buf, Buffer_Index (Pos + 26), Unsigned_64 (Total), 8);

      declare
         Sum : constant Unsigned_32 :=
           Jenkins_Lookup3 (Buf (Buffer_Index (Pos)
             .. Buffer_Index (Pos + 33)));
      begin
         Put_U32_LE (Buf, Buffer_Index (Pos + 34), Sum);
      end;
      Error := None;
   end Encode_Btree_Header;

   procedure Encode_Node
     (Buf       : in out Byte_Buffer;
      Pos       : Natural;
      Btype     : Unsigned_8;
      Node_Size : Natural;
      Recs      : Record_Array;
      Count     : Natural;
      Error     : out Error_Kind)
   is
      Rec       : constant Natural :=
        (if Btype = Btree_Type_Link then Link_Rec_Bytes else Attr_Rec_Bytes);
      Used      : Natural;
      R         : Record_Array (1 .. Count) :=
        [others => (Hash => 0, Off => 0, Len => 0)];
   begin
      Error := Bad_Layout;
      if Pos < Buf'First or else Pos + Node_Size - 1 > Buf'Last then
         Error := No_Space;
         return;
      end if;
      if Count not in 1 .. Recs'Length or else Count > Max_Objects then
         return;
      end if;
      if Node_Size not in 512 .. Max_Node_Bytes then
         return;
      end if;
      if (Unsigned_32 (Node_Size) and Unsigned_32 (Node_Size - 1)) /= 0 then
         return;
      end if;
      if 6 + Count * Rec + 4 > Node_Size then
         return;
      end if;
      for I in 1 .. Count loop
         pragma Loop_Invariant (I <= Count);
         R (I) := Recs (I);
      end loop;
      Sort_By_Hash (R);

      for B in 0 .. Node_Size - 1 loop
         pragma Loop_Invariant (Pos + B <= Pos + Node_Size - 1);
         Buf (Buffer_Index (Pos + B)) := 0;
      end loop;
      Buf (Buffer_Index (Pos)) := 16#42#;      --  B
      Buf (Buffer_Index (Pos + 1)) := 16#54#;  --  T
      Buf (Buffer_Index (Pos + 2)) := 16#4C#;  --  L
      Buf (Buffer_Index (Pos + 3)) := 16#46#;  --  F
      Buf (Buffer_Index (Pos + 4)) := 0;
      Buf (Buffer_Index (Pos + 5)) := Btype;

      for I in 1 .. Count loop
         pragma Loop_Invariant (I <= Count);
         declare
            P : constant Natural := Pos + 6 + (I - 1) * Rec;
         begin
            if Btype = Btree_Type_Link then
               Put_U32_LE
                 (Buf, Buffer_Index (P), R (I).Hash);
               Buf (Buffer_Index (P + 4)) := 0;
               Put_Var (Buf, P + 5, Unsigned_64 (R (I).Off), Link_Off_W);
               Put_U16_LE
                 (Buf, Buffer_Index (P + 5 + Link_Off_W),
                  Unsigned_16 (R (I).Len));
            else
               Buf (Buffer_Index (P)) := 0;
               Put_Var (Buf, P + 1, Unsigned_64 (R (I).Off), Attr_Off_W);
               Put_U16_LE
                 (Buf, Buffer_Index (P + 1 + Attr_Off_W),
                  Unsigned_16 (R (I).Len));
               Buf (Buffer_Index (P + 8)) := 0;
               Put_U32_LE (Buf, Buffer_Index (P + 9), 16#FFFF#);
               Put_U32_LE (Buf, Buffer_Index (P + 13), R (I).Hash);
            end if;
         end;
      end loop;

      Used := 6 + Count * Rec;
      declare
         Sum : constant Unsigned_32 :=
           Jenkins_Lookup3 (Buf (Buffer_Index (Pos)
             .. Buffer_Index (Pos + Used - 1)));
      begin
         Put_U32_LE (Buf, Buffer_Index (Pos + Used), Sum);
      end;
      Error := None;
   end Encode_Node;

end Hdf5_Spot.Dense_Write;
