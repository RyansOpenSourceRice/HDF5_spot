--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0

pragma SPARK_Mode (On);

with Hdf5_Spot.Dense_Write;

package body Hdf5_Spot.Writer is

   function Pad8 (N : Natural) return Natural is
     ((N + 7) / 8 * 8)
   with
     Pre => N <= 4096,
     Post => Pad8'Result >= N and then Pad8'Result <= N + 7;

   --  Message header (type, size, zero flags) then the body bytes
   --  from Image (1-based, Body_Len, already padded to a multiple
   --  of 8 by the caller) with zero padding. Advances Last past
   --  the aligned message. Stored sizes include padding.
   procedure Emit_Message
     (Buf      : in out Byte_Buffer;
      Last     : in out Natural;
      M_Type   : Unsigned_16;
      Image    : Byte_Buffer;
      Body_Len : Natural;
      Error    : out Error_Kind)
   is
      Start : Natural;
      Need  : Natural;
   begin
      Error := No_Space;
      if Body_Len > Image'Length
        or else Body_Len > 4096
        or else Body_Len mod 8 /= 0
      then
         return;
      end if;
      Need := 8 + Body_Len;
      if Need > Buf'Length or else Last > Buf'Last - Need then
         return;
      end if;
      if Last + 1 < Buf'First then
         Error := Bad_Offset;
         return;
      end if;
      Start := Last + 1;
      for I in 4 .. Need - 1 loop
         Buf (Buffer_Index (Start + I)) := 0;
      end loop;
      Put_U16_LE (Buf, Buffer_Index (Start), M_Type);
      Put_U16_LE (Buf, Buffer_Index (Start + 2), Unsigned_16 (Body_Len));
      for I in 1 .. Body_Len loop
         Buf (Buffer_Index (Start + 8 + (I - 1))) :=
           Image (Image'First + (I - 1));
      end loop;
      Last := Start + Need - 1;
      Error := None;
   end Emit_Message;

   procedure Plan_Dataset_File
     (Name_Len : Natural;
      Rank     : Natural;
      Dims     : Dim_Array;
      D_Class  : Unsigned_8;
      D_Flags  : Unsigned_8;
      D_Size   : Natural;
      Data_Len : Unsigned_64;
      Layout   : out File_Layout;
      Error    : out Error_Kind)
   is
      Total   : Unsigned_64 := 1;
      DL      : Unsigned_64;
      SegN    : Natural;
      HdrN    : Natural;
      Ds_Body : Natural;
      Dt_Body : Natural;
   begin
      Layout :=
        (Root_Addr => 0, Btree_Addr => 0, Snod_Addr => 0,
         Heap_Addr => 0, Heap_Seg => 0, Heap_Seg_Len => 0,
         Dset_Addr => 0, Data_Addr => 0, Data_Size => 0,
         Eof_At => 0, Meta_End => 0);
      Error := Bad_Layout;

      if Name_Len = 0 or else Name_Len > 256 then
         return;
      end if;
      if Rank not in 1 .. Max_Dims then
         return;
      end if;
      for D in 1 .. Max_Dims loop
         exit when D > Rank;
         if Dims (D) = 0 then
            return;
         end if;
      end loop;

      Error := Unsupported;
      if D_Class /= Class_Fixed_Point
        and then D_Class /= Class_Floating
      then
         return;
      end if;
      if D_Class = Class_Floating then
         if D_Size /= 4 and then D_Size /= 8 then
            return;
         end if;
         if D_Flags /= Order_Float_LE then
            return;
         end if;
      else
         if D_Size not in 1 | 2 | 4 | 8 then
            return;
         end if;
         if D_Flags /= Order_Signed_LE
           and then D_Flags /= Order_Unsigned_LE
         then
            return;
         end if;
      end if;

      for D in 1 .. Max_Dims loop
         exit when D > Rank;
         if Dims (D) = 0 then
            return;
         end if;
         if Total > Unsigned_64'Last / Dims (D) then
            return;
         end if;
         Total := Total * Dims (D);
      end loop;
      if Total > Unsigned_64'Last / Unsigned_64 (D_Size) then
         return;
      end if;
      DL := Total * Unsigned_64 (D_Size);

      Error := Bad_Layout;
      if DL /= Data_Len then
         return;
      end if;

      --  Fixed part sizes (every component a multiple of 8, so all
      --  addresses stay aligned with no padding between blocks).
      SegN := 8 + Pad8 (Name_Len + 1) + 16;
      Ds_Body := 8 + Rank * 8;
      Dt_Body := (if D_Class = Class_Floating then 24 else 16);
      HdrN := 16 + (8 + Ds_Body) + (8 + Dt_Body) + (8 + 24);
      Layout :=
        (Root_Addr   => 48,
         Btree_Addr  => 88,
         Snod_Addr   => File_Offset (88 + Btree_1_Size),
         Heap_Addr   => File_Offset (88 + Btree_1_Size + Snod_1_Size),
         Heap_Seg    => File_Offset
           (88 + Btree_1_Size + Snod_1_Size + 32),
         Heap_Seg_Len => SegN,
         Dset_Addr   => File_Offset
           (88 + Btree_1_Size + Snod_1_Size + 32)
           + File_Offset (SegN),
         Data_Addr   => File_Offset
           (88 + Btree_1_Size + Snod_1_Size + 32)
           + File_Offset (SegN)
           + File_Offset (HdrN),
         Data_Size   => DL,
         Eof_At      => 0,
         Meta_End    => 0);
      if Layout.Data_Addr > Unsigned_64'Last - DL then
         Error := Bad_Offset;
         Layout.Data_Addr := 0;
         return;
      end if;
      Layout.Eof_At := Layout.Data_Addr + DL;
      Layout.Meta_End := Layout.Data_Addr;
      Error := None;
   end Plan_Dataset_File;

   procedure Encode_Superblock
     (Buf     : in out Byte_Buffer;
      Last    : in out Natural;
      Eof_At  : File_Offset;
      Root_At : File_Offset;
      Error   : out Error_Kind)
   is
      Start : Natural;
      Sum   : Unsigned_32;
   begin
      Error := No_Space;
      if 48 > Buf'Length or else Last > Buf'Last - 48 then
         return;
      end if;
      if Last + 1 < Buf'First then
         Error := Bad_Offset;
         return;
      end if;
      Start := Last + 1;
      for I in 0 .. 47 loop
         Buf (Buffer_Index (Start + I)) := 0;
      end loop;
      for I in 1 .. Signature_Size loop
         Buf (Buffer_Index (Start + I - 1)) := Signature (I);
      end loop;
      Buf (Buffer_Index (Start + 8)) := Write_Version;
      Buf (Buffer_Index (Start + 9)) := 8;
      Buf (Buffer_Index (Start + 10)) := 8;
      --  Base address (12..19) stays zero; extension (20..27) stays
      --  undefined (all ones) below.
      for I in 20 .. 27 loop
         Buf (Buffer_Index (Start + I)) := 16#FF#;
      end loop;
      Put_U64_LE (Buf, Buffer_Index (Start + 28), Eof_At);
      Put_U64_LE (Buf, Buffer_Index (Start + 36), Root_At);
      Sum :=
        Jenkins_Lookup3 (Buf (Buffer_Index (Start) ..
          Buffer_Index (Start + 43)));
      Put_U32_LE (Buf, Buffer_Index (Start + 44), Sum);
      Last := Start + 47;
      Error := None;
   end Encode_Superblock;

   procedure Encode_Group_Header
     (Buf        : in out Byte_Buffer;
      Last       : in out Natural;
      Btree_Addr : File_Offset;
      Heap_Addr  : File_Offset;
      Error      : out Error_Kind)
   is
      Start : Natural;
   begin
      Error := No_Space;
      if 40 > Buf'Length or else Last > Buf'Last - 40 then
         return;
      end if;
      if Last + 1 < Buf'First then
         Error := Bad_Offset;
         return;
      end if;
      Start := Last + 1;
      for I in 0 .. 39 loop
         Buf (Buffer_Index (Start + I)) := 0;
      end loop;
      Buf (Buffer_Index (Start)) := 1;
      Put_U16_LE (Buf, Buffer_Index (Start + 2), 1);
      Put_U32_LE (Buf, Buffer_Index (Start + 4), 1);
      Put_U32_LE (Buf, Buffer_Index (Start + 8), 24);
      Put_U16_LE (Buf, Buffer_Index (Start + 16), Msg_Symbol_Table);
      Put_U16_LE (Buf, Buffer_Index (Start + 18), 16);
      Put_Offset_LE
        (Buf, Buffer_Index (Start + 24), Btree_Addr, Write_Offset_Size);
      Put_Offset_LE
        (Buf, Buffer_Index (Start + 32), Heap_Addr, Write_Offset_Size);
      Last := Start + 39;
      Error := None;
   end Encode_Group_Header;

   procedure Encode_Btree_1
     (Buf       : in out Byte_Buffer;
      Last      : in out Natural;
      Snod_Addr : File_Offset;
      Name_Off  : Unsigned_64;
      Error     : out Error_Kind)
   is
      Start : Natural;
   begin
      Error := No_Space;
      if Btree_1_Size > Buf'Length or else Last > Buf'Last - Btree_1_Size then
         return;
      end if;
      if Last + 1 < Buf'First then
         Error := Bad_Offset;
         return;
      end if;
      Start := Last + 1;
      for I in 0 .. Btree_1_Size - 1 loop
         Buf (Buffer_Index (Start + I)) := 0;
      end loop;
      Buf (Buffer_Index (Start)) := 16#54#;
      Buf (Buffer_Index (Start + 1)) := 16#52#;
      Buf (Buffer_Index (Start + 2)) := 16#45#;
      Buf (Buffer_Index (Start + 3)) := 16#45#;
      Put_U16_LE (Buf, Buffer_Index (Start + 6), 1);
      Put_U64_LE (Buf, Buffer_Index (Start + 8), Unsigned_64'Last);
      Put_U64_LE (Buf, Buffer_Index (Start + 16), Unsigned_64'Last);
      Put_U64_LE (Buf, Buffer_Index (Start + 24), 0);
      Put_U64_LE (Buf, Buffer_Index (Start + 32), Snod_Addr);
      Put_U64_LE (Buf, Buffer_Index (Start + 40), Name_Off);
      Last := Start + Btree_1_Size - 1;
      Error := None;
   end Encode_Btree_1;

   procedure Encode_Snod_1
     (Buf      : in out Byte_Buffer;
      Last     : in out Natural;
      Name_Off : Unsigned_64;
      Hdr_Addr : File_Offset;
      Error    : out Error_Kind)
   is
      Start : Natural;
   begin
      Error := No_Space;
      if Snod_1_Size > Buf'Length
        or else Last > Buf'Last - Snod_1_Size
      then
         return;
      end if;
      if Last + 1 < Buf'First then
         Error := Bad_Offset;
         return;
      end if;
      Start := Last + 1;
      for I in 0 .. Snod_1_Size - 1 loop
         Buf (Buffer_Index (Start + I)) := 0;
      end loop;
      Buf (Buffer_Index (Start)) := 16#53#;
      Buf (Buffer_Index (Start + 1)) := 16#4E#;
      Buf (Buffer_Index (Start + 2)) := 16#4F#;
      Buf (Buffer_Index (Start + 3)) := 16#44#;
      Buf (Buffer_Index (Start + 4)) := 1;
      Put_U16_LE (Buf, Buffer_Index (Start + 6), 1);
      Put_Offset_LE
        (Buf, Buffer_Index (Start + 8), Name_Off, Write_Offset_Size);
      Put_Offset_LE
        (Buf, Buffer_Index (Start + 16), Hdr_Addr, Write_Offset_Size);
      Last := Start + Snod_1_Size - 1;
      Error := None;
   end Encode_Snod_1;

   procedure Encode_Heap
     (Buf      : in out Byte_Buffer;
      Last     : in out Natural;
      Name     : String;
      Seg_Addr : File_Offset;
      Error    : out Error_Kind)
   is
      Start  : Natural;
      SegN   : Natural;
      Data_N : Unsigned_64;
   begin
      Error := Bad_Layout;
      if Name'Length = 0 or else Name'Length > 256 then
         return;
      end if;
      for I in 1 .. Name'Length loop
         if Name (Name'First + (I - 1)) = Character'Val (0) then
            return;
         end if;
      end loop;

      Error := No_Space;
      SegN := 8 + Pad8 (Name'Length + 1) + 16;
      if 32 + SegN > Buf'Length or else Last > Buf'Last - (32 + SegN) then
         return;
      end if;
      if Last + 1 < Buf'First then
         Error := Bad_Offset;
         return;
      end if;
      Start := Last + 1;
      for I in 0 .. 32 + SegN - 1 loop
         Buf (Buffer_Index (Start + I)) := 0;
      end loop;
      Buf (Buffer_Index (Start)) := 16#48#;
      Buf (Buffer_Index (Start + 1)) := 16#45#;
      Buf (Buffer_Index (Start + 2)) := 16#41#;
      Buf (Buffer_Index (Start + 3)) := 16#50#;
      Data_N := Unsigned_64 (SegN);
      Put_Offset_LE
        (Buf, Buffer_Index (Start + 8), Data_N, Write_Length_Size);
      Put_Offset_LE
        (Buf, Buffer_Index (Start + 16), Unsigned_64 (SegN - 16),
         Write_Length_Size);
      Put_Offset_LE
        (Buf, Buffer_Index (Start + 24), Seg_Addr, Write_Offset_Size);
      for I in 1 .. Name'Length loop
         Buf (Buffer_Index (Start + 32 + 8 + (I - 1))) :=
           Unsigned_8 (Character'Pos (Name (Name'First + (I - 1))));
      end loop;
      --  Free block: next offset 1 (last), size covering itself.
      Put_Offset_LE
        (Buf, Buffer_Index (Start + 32 + SegN - 16), 1,
         Write_Length_Size);
      Put_Offset_LE
        (Buf, Buffer_Index (Start + 32 + SegN - 8), 16,
         Write_Length_Size);
      Last := Start + 32 + SegN - 1;
      Error := None;
   end Encode_Heap;

   procedure Encode_Dataset_Header
     (Buf       : in out Byte_Buffer;
      Last      : in out Natural;
      Rank      : Natural;
      Dims      : Dim_Array;
      D_Class   : Unsigned_8;
      D_Flags   : Unsigned_8;
      D_Size    : Natural;
      Data_Addr : File_Offset;
      Data_Size : Unsigned_64;
      Error     : out Error_Kind)
   is
      Space : Byte_Buffer (1 .. 8 + 8 * Max_Dims) := [others => 0];
      Ts    : Natural;
      Ds    : Natural;
      Total : Natural;
      E     : Error_Kind;
   begin
      Error := Bad_Layout;
      if Rank not in 1 .. Max_Dims then
         return;
      end if;
      for D in 1 .. Max_Dims loop
         exit when D > Rank;
         if Dims (D) = 0 then
            return;
         end if;
      end loop;

      Error := Unsupported;
      if D_Class /= Class_Fixed_Point
        and then D_Class /= Class_Floating
      then
         return;
      end if;
      if D_Class = Class_Floating then
         if D_Size /= 4 and then D_Size /= 8 then
            return;
         end if;
         if D_Flags /= Order_Float_LE then
            return;
         end if;
         Ts := 24;
      else
         if D_Size not in 1 | 2 | 4 | 8 then
            return;
         end if;
         if D_Flags /= Order_Signed_LE
           and then D_Flags /= Order_Unsigned_LE
         then
            return;
         end if;
         Ts := 16;
      end if;

      Ds := 8 + Rank * 8;
      Total := 16 + (8 + Ds) + (8 + Ts) + (8 + 24);
      if Total > 4096 then
         Error := Unsupported;
         return;
      end if;

      Error := No_Space;
      if Total > Buf'Length or else Last > Buf'Last - Total then
         return;
      end if;
      if Last + 1 < Buf'First then
         Error := Bad_Offset;
         return;
      end if;

      --  v1 prefix: version 1, three messages, refcount 1.
      declare
         Base : constant Natural := Last + 1;
      begin
         for I in 0 .. 15 loop
            Buf (Buffer_Index (Base + I)) := 0;
         end loop;
         Buf (Buffer_Index (Base)) := 1;
         Put_U16_LE (Buf, Buffer_Index (Base + 2), 3);
         Put_U32_LE (Buf, Buffer_Index (Base + 4), 1);
         Put_U32_LE
           (Buf, Buffer_Index (Base + 8), Unsigned_32 (Total - 16));
         Last := Base + 15;
      end;

      --  Dataspace v1 without maxima: current sizes only.
      Space (1) := 1;
      Space (2) := Unsigned_8 (Rank);
      for D in 1 .. Rank loop
         Put_Offset_LE
           (Space, Buffer_Index (9 + (D - 1) * 8),
            Dims (D), Write_Length_Size);
      end loop;
      Emit_Message (Buf, Last, Msg_Dataspace, Space (1 .. Ds), Ds, E);
      if E /= None then
         Error := E;
         return;
      end if;

      --  Datatype: class/version, order, size, properties. The image
      --  is padded to a multiple of 8; stored sizes count padding.
      declare
         Field : Byte_Buffer (1 .. 24) := [others => 0];
         Blen : constant Natural :=
           (if D_Class = Class_Floating then 24 else 16);
      begin
         Field (1) := 16#10# or D_Class;
         Field (2) := D_Flags;
         Put_U32_LE (Field, 5, Unsigned_32 (D_Size));
         if D_Class = Class_Floating then
            --  Bytes 2-3 carry precision - 1 (sign position 31/63,
            --  the HDF5 float norm; h5py/h5import emit it).
            Put_U16_LE (Field, 3, Unsigned_16 (D_Size * 8 - 1));
            Put_U16_LE (Field, 11, Unsigned_16 (D_Size * 8));
            if D_Size = 8 then
               Field (13) := 52;
               Field (14) := 11;
               Field (16) := 52;
               Put_U32_LE (Field, 17, 1023);
            else
               Field (13) := 23;
               Field (14) := 8;
               Field (16) := 23;
               Put_U32_LE (Field, 17, 127);
            end if;
         else
            Put_U16_LE (Field, 11, Unsigned_16 (D_Size * 8));
         end if;
         Emit_Message (Buf, Last, Msg_Datatype, Field, Blen, E);
         if E /= None then
            Error := E;
            return;
         end if;
      end;

      --  Contiguous layout v3: version, class, address, size.
      declare
         Field : Byte_Buffer (1 .. 24) := [others => 0];
      begin
         Field (1) := 3;
         Field (2) := Layout_Contiguous;
         Put_Offset_LE (Field, 3, Data_Addr, Write_Offset_Size);
         Put_Offset_LE (Field, 11, Data_Size, Write_Length_Size);
         Emit_Message (Buf, Last, Msg_Data_Layout, Field, 24, E);
         if E /= None then
            Error := E;
            return;
         end if;
      end;

      Error := None;
   end Encode_Dataset_Header;

   function Filter_Message_Size (F : Filter_Kind) return Natural is
     (case F is
         when Filter_None => 0,
         when Filter_Shuffle | Filter_Deflate => 40,
         when Filter_Shuffle_Deflate => 64);

   --  One version-1 filter pipeline body: ver(1) count(1) reserved(6)
   --  then id(2) name_len(2) flags(2) nvalues(2), the standard name
   --  padded to 8, and one 4-byte client value padded to 8. Matches
   --  the shape libhdf5 writes (and Dataset.Parse_Filter_Pipeline
   --  accepts): flags 1, shuffle before deflate, element size for
   --  shuffle, level for deflate.
   procedure Encode_Filter_Pipeline
     (Field : out Byte_Buffer;
      Blen  : out Natural;
      F     : Filter_Kind;
      Elem  : Natural;
      Level : Natural)
   is
      P : Natural := 9;
      N : Natural := 0;
   begin
      for I in Field'Range loop
         Field (I) := 0;
      end loop;
      Blen := 0;
      if F = Filter_None then
         return;
      end if;
      Field (1) := 1;
      if F = Filter_Shuffle or else F = Filter_Shuffle_Deflate then
         N := N + 1;
         Put_U16_LE (Field, Buffer_Index (P), 2);
         Put_U16_LE (Field, Buffer_Index (P + 2), 8);
         Put_U16_LE (Field, Buffer_Index (P + 4), 1);
         Put_U16_LE (Field, Buffer_Index (P + 6), 1);
         Field (P + 8) := Unsigned_8 (Character'Pos ('s'));
         Field (P + 9) := Unsigned_8 (Character'Pos ('h'));
         Field (P + 10) := Unsigned_8 (Character'Pos ('u'));
         Field (P + 11) := Unsigned_8 (Character'Pos ('f'));
         Field (P + 12) := Unsigned_8 (Character'Pos ('f'));
         Field (P + 13) := Unsigned_8 (Character'Pos ('l'));
         Field (P + 14) := Unsigned_8 (Character'Pos ('e'));
         Put_U32_LE (Field, Buffer_Index (P + 16), Unsigned_32 (Elem));
         P := P + 24;
      end if;
      if F = Filter_Deflate or else F = Filter_Shuffle_Deflate then
         N := N + 1;
         Put_U16_LE (Field, Buffer_Index (P), 1);
         Put_U16_LE (Field, Buffer_Index (P + 2), 8);
         Put_U16_LE (Field, Buffer_Index (P + 4), 1);
         Put_U16_LE (Field, Buffer_Index (P + 6), 1);
         Field (P + 8) := Unsigned_8 (Character'Pos ('d'));
         Field (P + 9) := Unsigned_8 (Character'Pos ('e'));
         Field (P + 10) := Unsigned_8 (Character'Pos ('f'));
         Field (P + 11) := Unsigned_8 (Character'Pos ('l'));
         Field (P + 12) := Unsigned_8 (Character'Pos ('a'));
         Field (P + 13) := Unsigned_8 (Character'Pos ('t'));
         Field (P + 14) := Unsigned_8 (Character'Pos ('e'));
         Put_U32_LE (Field, Buffer_Index (P + 16), Unsigned_32 (Level));
         P := P + 24;
      end if;
      Field (2) := Unsigned_8 (N);
      Blen := P - 1;
   end Encode_Filter_Pipeline;

   function Chunk_Btree_Size (Rank : Natural) return Natural
   is
      Key : constant Natural := 8 + (Rank + 1) * 8;
   begin
      --  24-byte node header, two_k entries of key plus child
      --  address, then the right key (no child).
      return 24 + (2 * Chunk_Btree_K) * (Key + 8) + Key;
   end Chunk_Btree_Size;

   function Chunk_Tree_Levels (Count : Natural) return Natural
   is
      Two_K : constant Natural := 2 * Chunk_Btree_K;
   begin
      --  64^0 .. 64^5: 1, 64, 4,096, 262,144, 16,777,216, and
      --  1,073,741,824. Count is capped at 100,000,000, so five
      --  levels cover every accepted tree.
      if Count <= Two_K then
         return 1;
      elsif Count <= Two_K * Two_K then
         return 2;
      elsif Count <= Two_K * Two_K * Two_K then
         return 3;
      elsif Count <= Two_K * Two_K * Two_K * Two_K then
         return 4;
      else
         return 5;
      end if;
   end Chunk_Tree_Levels;

   function Chunk_Tree_Nodes (Count : Natural) return Natural
   is
      Two_K : constant Natural := 2 * Chunk_Btree_K;
      L0    : constant Natural := (Count + Two_K - 1) / Two_K;
      L1    : constant Natural := (L0 + Two_K - 1) / Two_K;
      L2    : constant Natural := (L1 + Two_K - 1) / Two_K;
      L3    : constant Natural := (L2 + Two_K - 1) / Two_K;
      Levels : constant Natural := Chunk_Tree_Levels (Count);
   begin
      case Levels is
         when 1 => return 1;
         when 2 => return L0 + 1;
         when 3 => return L0 + L1 + 1;
         when 4 => return L0 + L1 + L2 + 1;
         when others => return L0 + L1 + L2 + L3 + 1;
      end case;
   end Chunk_Tree_Nodes;

   function Chunk_Tree_Bytes
     (Rank : Natural; Count : Natural) return Unsigned_64
   is
      Nodes : constant Unsigned_64 :=
        Unsigned_64 (Chunk_Tree_Nodes (Count));
      Node  : constant Unsigned_64 :=
        Unsigned_64 (Chunk_Btree_Size (Rank));
   begin
      pragma Assert (Chunk_Tree_Nodes (Count) >= 1);
      return Nodes * Node;
   end Chunk_Tree_Bytes;

   procedure Encode_Chunk_Node
     (Buf       : in out Byte_Buffer;
      Rank      : Natural;
      Level     : Natural;
      Entries   : Chunk_Node_Entry_Array;
      Term      : Chunk_Node_Entry;
      Term_Edge : Boolean;
      Left      : File_Offset;
      Right     : File_Offset;
      Elem_Size : Natural;
      Error     : out Error_Kind)
   is
      Two_K    : constant Natural := 2 * Chunk_Btree_K;
      Node_Sz  : constant Natural := Chunk_Btree_Size (Rank);
      Key_Sz   : constant Natural := 8 + (Rank + 1) * 8;
      Entry_Sz : constant Natural := Key_Sz + 8;
      Used     : constant Natural := Entries'Length;

      procedure Put_Key
        (Pos    : Natural;
         S      : Natural;
         Origin : Dim_Array;
         Edge   : Boolean)
      with
        Pre => Rank in 1 .. Max_Dims
          and then Buf'First = 1
          and then Pos >= 1
          and then Pos <= Node_Sz - Key_Sz + 1
          and then Node_Sz <= Buf'Last
      is
      begin
         Put_U32_LE (Buf, Buffer_Index (Pos), Unsigned_32 (S));
         Put_U32_LE (Buf, Buffer_Index (Pos + 4), 0);
         for D in 1 .. Rank loop
            pragma Loop_Invariant (D <= Rank);
            pragma Loop_Invariant (D <= Max_Dims);
            pragma Loop_Invariant
              (Pos + 8 + (D - 1) * 8 + 7 <= Node_Sz);
            Put_U64_LE
              (Buf, Buffer_Index (Pos + 8 + (D - 1) * 8), Origin (D));
         end loop;
         Put_U64_LE
           (Buf, Buffer_Index (Pos + 8 + Rank * 8),
            (if Edge then Unsigned_64 (Elem_Size) else 0));
      end Put_Key;

      Last_Pos : Natural;
      Pos : Natural;
   begin
      Error := Bad_Layout;
      if Rank not in 1 .. Max_Dims
        or else Used not in 1 .. Two_K
        or else Elem_Size not in 1 | 2 | 4 | 8
        or else Buf'Length /= Node_Sz
      then
         return;
      end if;
      pragma Assert (Buf'Last = Node_Sz);
      --  Entries plus the trailing key must fit the node exactly as
      --  Chunk_Btree_Size defines it.
      if Used > (Node_Sz - 24 - Key_Sz) / Entry_Sz then
         return;
      end if;
      pragma Assert
        (Used * Entry_Sz <= Node_Sz - 24 - Key_Sz);
      Last_Pos := 25 + Used * Entry_Sz;
      pragma Assert (Last_Pos + Key_Sz - 1 <= Node_Sz);

      for B in 1 .. Node_Sz loop
         pragma Loop_Invariant (B <= Node_Sz);
         Buf (Buffer_Index (B)) := 0;
      end loop;
      Buf (1) := 16#54#;
      Buf (2) := 16#52#;
      Buf (3) := 16#45#;
      Buf (4) := 16#45#;
      Buf (5) := 1;
      Buf (6) := Unsigned_8 (Level);
      Put_U16_LE (Buf, 7, Unsigned_16 (Used));
      Put_U64_LE (Buf, 9, Unsigned_64 (Left));
      Put_U64_LE (Buf, 17, Unsigned_64 (Right));

      Pos := 25;
      for E in 1 .. Used loop
         pragma Loop_Invariant (Pos >= 25);
         pragma Loop_Invariant (Pos <= Last_Pos);
         pragma Loop_Variant (Decreases => Used - E + 1);
         if Pos + Entry_Sz > Last_Pos then
            Error := Bad_Layout;
            return;
         end if;
         pragma Assert (Pos + Entry_Sz <= Last_Pos);
         Put_Key (Pos, Entries (E).Stored, Entries (E).Origin, False);
         pragma Assert (Pos + Entry_Sz <= Node_Sz);
         Put_U64_LE
           (Buf, Buffer_Index (Pos + Key_Sz),
            Unsigned_64 (Entries (E).Addr));
         Pos := Pos + Entry_Sz;
      end loop;
      Pos := Last_Pos;
      pragma Assert (Pos <= Node_Sz - Key_Sz + 1);
      pragma Assert (Pos <= Node_Sz - Key_Sz + 1);
      Put_Key (Pos, Term.Stored, Term.Origin, Term_Edge);
      Error := None;
   end Encode_Chunk_Node;

   procedure Decode_Chunk_Node_Keys
     (Buf       : Byte_Buffer;
      Rank      : Natural;
      Level     : out Natural;
      Used      : out Natural;
      First     : out Chunk_Node_Entry;
      Term      : out Chunk_Node_Entry;
      Term_Edge : out Boolean;
      Error     : out Error_Kind)
   is
      Node_Sz  : constant Natural := Chunk_Btree_Size (Rank);
      Key_Sz   : constant Natural := 8 + (Rank + 1) * 8;
      Entry_Sz : constant Natural := Key_Sz + 8;
      Pos      : Natural;
      Raw      : Unsigned_32;
   begin
      Error := Bad_Layout;
      Level := 0;
      Used := 0;
      First := (Origin => [others => 0], Stored => 0, Addr => 0);
      Term := (Origin => [others => 0], Stored => 0, Addr => 0);
      Term_Edge := False;
      if Rank not in 1 .. Max_Dims
        or else Buf'Length /= Node_Sz
        or else Buf (1) /= 16#54#
        or else Buf (2) /= 16#52#
        or else Buf (3) /= 16#45#
        or else Buf (4) /= 16#45#
        or else Buf (5) /= 1
      then
         return;
      end if;
      pragma Assert (Buf'Last = Node_Sz);
      Level := Natural (Buf (6));
      Used := Natural (Get_U16_LE (Buf, 7));
      if Used not in 1 .. 2 * Chunk_Btree_K then
         return;
      end if;
      if Used > (Node_Sz - 24 - Key_Sz) / Entry_Sz then
         return;
      end if;
      pragma Assert
        (Used * Entry_Sz <= Node_Sz - 24 - Key_Sz);
      Pos := 25;
      pragma Assert (Pos + Key_Sz - 1 <= Node_Sz);
      Raw := Get_U32_LE (Buf, Buffer_Index (Pos));
      if Raw > Unsigned_32 (Natural'Last) then
         return;
      end if;
      First.Stored := Natural (Raw);
      for D in 1 .. Rank loop
         pragma Loop_Invariant (D <= Rank);
         pragma Loop_Invariant
           (Pos + 8 + (D - 1) * 8 + 7 <= Node_Sz);
         First.Origin (D) :=
           Get_U64_LE (Buf, Buffer_Index (Pos + 8 + (D - 1) * 8));
      end loop;
      Pos := 25 + Used * Entry_Sz;
      pragma Assert (Pos + Key_Sz - 1 <= Node_Sz);
      Raw := Get_U32_LE (Buf, Buffer_Index (Pos));
      if Raw > Unsigned_32 (Natural'Last) then
         return;
      end if;
      Term.Stored := Natural (Raw);
      for D in 1 .. Rank loop
         pragma Loop_Invariant (D <= Rank);
         pragma Loop_Invariant
           (Pos + 8 + (D - 1) * 8 + 7 <= Node_Sz);
         Term.Origin (D) :=
           Get_U64_LE (Buf, Buffer_Index (Pos + 8 + (D - 1) * 8));
      end loop;
      Term_Edge :=
        Get_U64_LE (Buf, Buffer_Index (Pos + 8 + Rank * 8)) /= 0;
      Error := None;
   end Decode_Chunk_Node_Keys;

   --  Encode one v1 chunk B-tree block. Leaves are packed full; each
   --  internal node duplicates the first key of its children and
   --  takes its terminator from the last child. The block is laid
   --  out leaves first, then each parent level, with the root last.
   procedure Encode_Chunk_Tree
     (Buf         : in out Byte_Buffer;
      Last        : in out Natural;
      Rank        : Natural;
      Dims        : Dim_Array;
      Chunk_Dims  : Dim_Array;
      Chunk_Count : Natural;
      Stored      : Chunk_Size_Array;
      Addrs       : Chunk_Offset_Array;
      Chunk_First : Natural;
      Base        : File_Offset;
      Nodes       : Natural;
      Elem_Size   : Natural;
      Error       : out Error_Kind)
   is
      pragma SPARK_Mode (Off);
      Two_K    : constant Natural := 2 * Chunk_Btree_K;
      subtype Node_Width is Natural range 2_096 .. 5_736;
      subtype Key_Width is Natural range 16 .. 80;
      subtype Entry_Width is Natural range 24 .. 88;
      Node_Sz  : constant Node_Width := Chunk_Btree_Size (Rank);
      Key_Sz   : constant Key_Width := 8 + (Rank + 1) * 8;
      Entry_Sz : constant Entry_Width := Key_Sz + 8;
      type Key_Array is array (Positive range 1 .. 9) of Unsigned_64;
      type Node_Rec is record
         Level        : Natural;
         Used         : Natural;
         First        : Natural;
         Chunks       : Natural;
         First_Origin : Key_Array;
         First_Stored : Unsigned_32;
         End_Origin   : Key_Array;
         End_Stored   : Unsigned_32;
         End_Edge     : Boolean;
         First_Child  : Natural;
      end record;
      type Node_Array is
        array (Positive range 1 .. Max_Write_Tree_Nodes) of Node_Rec;
      NRec      : Node_Array :=
        [others => (Level => 0, Used => 0, First => 0, Chunks => 0,
                    First_Origin => [others => 0], First_Stored => 0,
                    End_Origin => [others => 0], End_Stored => 0,
                    End_Edge => False, First_Child => 0)];
      O         : Key_Array := [others => 0];
      Last_O    : Key_Array := [others => 0];
      Node      : Byte_Buffer (1 .. 5_736) := [others => 0];
      Start     : Natural;
      Cidx      : Natural;
      Idx       : Natural := 0;
      Used      : Natural;
      L0        : Natural;
      Level     : Natural := 1;
      Prev_First : Natural := 1;
      Prev_Count : Natural;
      Level_N   : Natural;
      New_First : Natural;
      J         : Natural;
      Child     : Natural;
      Last_Child : Natural;

      function Node_Addr (I : Natural) return File_Offset is
        (Base + File_Offset ((I - 1) * Node_Sz))
      with Pre => I in 1 .. Max_Write_Tree_Nodes;

      procedure Put_Key
        (Pos    : Natural;
         S      : Unsigned_32;
         Origin : Key_Array;
         Edge   : Boolean)
      with
        Pre => Pos >= 1
          and then Pos <= 5_736 - Key_Sz + 1
      is
      begin
         Put_U32_LE (Node, Buffer_Index (Pos), S);
         Put_U32_LE (Node, Buffer_Index (Pos + 4), 0);
         for D in 1 .. Rank loop
            pragma Loop_Invariant (Pos + 8 + (D - 1) * 8 + 7 <= 5_736);
            Put_U64_LE
              (Node, Buffer_Index (Pos + 8 + (D - 1) * 8), Origin (D));
         end loop;
         Put_U64_LE
           (Node, Buffer_Index (Pos + 8 + Rank * 8),
            (if Edge then Unsigned_64 (Elem_Size) else 0));
      end Put_Key;

      procedure Advance
        (P  : in out Key_Array;
         CD : Dim_Array;
         DM : Dim_Array)
      is
         D : Natural := Rank;
      begin
         loop
            pragma Loop_Invariant (D in 1 .. Rank);
            pragma Loop_Variant (Decreases => D);
            P (D) := P (D) + CD (D);
            if P (D) < DM (D) then
               return;
            end if;
            P (D) := 0;
            exit when D = 1;
            D := D - 1;
         end loop;
      end Advance;

      procedure Emit_Node
        (Start_Pos   : Natural;
         I           : Natural;
         Level_Val   : Natural;
         Used_Val    : Natural;
         Left_Addr   : File_Offset;
         Right_Addr  : File_Offset;
         Is_Leaf     : Boolean;
         Child_First : Natural;
         First_Chunk : Natural;
         Chunk_N     : Natural;
         Next_Exists : Boolean;
         Next_Stored : Unsigned_32)
      with
        Pre => Start_Pos in 1 .. Buf'Last - Node_Sz + 1
          and then I in 1 .. Nodes
          and then Used_Val in 1 .. 64
          and then First_Chunk + Chunk_N - 1 <= Chunk_Count
      is
         Pos   : Natural;
         C2    : Natural;
         St    : Unsigned_32;
         Lch   : Natural;
         Last_Child : Natural;
         First_O : Key_Array;
         First_S : Unsigned_32;
         E_Orig : Key_Array;
         E_Stor : Unsigned_32;
         E_Edge : Boolean;
      begin
         for B in 1 .. Node_Sz loop
            pragma Loop_Invariant (B <= 5_736);
            Node (Buffer_Index (B)) := 0;
         end loop;
         Node (1) := 16#54#;
         Node (2) := 16#52#;
         Node (3) := 16#45#;
         Node (4) := 16#45#;
         Node (5) := 1;
         Node (6) := Unsigned_8 (Level_Val);
         Put_U16_LE (Node, 7, Unsigned_16 (Used_Val));
         Put_U64_LE (Node, 9, Unsigned_64 (Left_Addr));
         Put_U64_LE (Node, 17, Unsigned_64 (Right_Addr));

         if Is_Leaf then
            First_O := O;
            First_S := Unsigned_32
              (Stored (Chunk_First + First_Chunk - 1));
            for E in 0 .. Used_Val - 1 loop
               pragma Loop_Invariant (O (1) <= Dims (1));
               pragma Loop_Invariant (First_Chunk + E <= Chunk_Count);
               C2 := First_Chunk + E;
               Pos := 25 + E * Entry_Sz;
               St := Unsigned_32 (Stored (Chunk_First + C2 - 1));
               Put_Key (Pos, St, O, False);
               pragma Assert (Pos + Key_Sz + 7 <= 5_736);
               Put_U64_LE
                 (Node, Buffer_Index (Pos + Key_Sz),
                  Unsigned_64 (Addrs (Chunk_First + C2 - 1)));
               Last_O := O;
               Advance (O, Chunk_Dims, Dims);
            end loop;
            if Next_Exists then
               E_Orig := O;
               E_Stor := Next_Stored;
               E_Edge := False;
            else
               E_Orig := Last_O;
               E_Stor := 0;
               E_Edge := True;
            end if;
         else
            First_O := NRec (Child_First).First_Origin;
            First_S := NRec (Child_First).First_Stored;
            for E in 0 .. Used_Val - 1 loop
               Lch := Child_First + E;
               Pos := 25 + E * Entry_Sz;
               Put_Key
                 (Pos, NRec (Lch).First_Stored,
                  NRec (Lch).First_Origin, False);
               pragma Assert (Pos + Key_Sz + 7 <= 5_736);
               Put_U64_LE
                 (Node, Buffer_Index (Pos + Key_Sz),
                  Unsigned_64 (Node_Addr (Lch)));
            end loop;
            Last_Child := Child_First + Used_Val - 1;
            E_Orig := NRec (Last_Child).End_Origin;
            E_Stor := NRec (Last_Child).End_Stored;
            E_Edge := NRec (Last_Child).End_Edge;
         end if;

         Pos := 25 + Used_Val * Entry_Sz;
         Put_Key (Pos, E_Stor, E_Orig, E_Edge);
         NRec (I) :=
           (Level => Level_Val, Used => Used_Val,
            First => First_Chunk, Chunks => Chunk_N,
            First_Origin => First_O, First_Stored => First_S,
            End_Origin => E_Orig, End_Stored => E_Stor,
            End_Edge => E_Edge,
            First_Child => (if Is_Leaf then 0 else Child_First));

         for B in 0 .. Node_Sz - 1 loop
            pragma Loop_Invariant (Start_Pos + B <= Buf'Last);
            Buf (Buffer_Index (Start_Pos + B)) :=
              Node (Buffer_Index (B + 1));
         end loop;
      end Emit_Node;

   begin
      Error := Bad_Layout;
      if Rank not in 1 .. Max_Dims then
         return;
      end if;
      if Chunk_Count not in 1 .. Max_Write_Chunks then
         return;
      end if;
      if Chunk_First not in 1 .. Max_Write_Chunks
        or else Chunk_First + Chunk_Count - 1 > Max_Write_Chunks
      then
         return;
      end if;
      if Elem_Size not in 1 | 2 | 4 | 8 then
         return;
      end if;
      if Nodes /= Chunk_Tree_Nodes (Chunk_Count) then
         return;
      end if;
      if File_Offset (Last) /= Base then
         Error := Bad_Offset;
         return;
      end if;
      if Natural (Base) > Natural'Last - Nodes * Node_Sz then
         Error := Bad_Offset;
         return;
      end if;
      if Natural (Base) + Nodes * Node_Sz > Buf'Length then
         Error := No_Space;
         return;
      end if;
      for D in 1 .. Rank loop
         if Dims (D) = 0
           or else Chunk_Dims (D) = 0
           or else Chunk_Dims (D) > Dims (D)
         then
            return;
         end if;
      end loop;

      L0 := (Chunk_Count + Two_K - 1) / Two_K;
      Cidx := 1;
      while Cidx <= Chunk_Count loop
         pragma Loop_Invariant (Cidx in 1 .. Chunk_Count + 1);
         pragma Loop_Invariant (Idx < L0);
         Used := Natural'Min (Two_K, Chunk_Count - Cidx + 1);
         Idx := Idx + 1;
         Start := Natural (Base) + (Idx - 1) * Node_Sz + 1;
         if Start > Buf'Last - Node_Sz + 1 then
            Error := No_Space;
            return;
         end if;
         Emit_Node
           (Start, Idx, 0, Used,
            (if Idx = 1 then Unsigned_64'Last else Node_Addr (Idx - 1)),
            (if Idx = L0 then Unsigned_64'Last else Node_Addr (Idx + 1)),
            True, 1, Cidx, Used,
            Cidx + Used <= Chunk_Count,
            (if Cidx + Used <= Chunk_Count then
                Unsigned_32
                  (Stored (Chunk_First + (Cidx + Used) - 1))
             else 0));
         Cidx := Cidx + Used;
      end loop;

      Prev_Count := L0;
      while Prev_Count > 1 loop
         pragma Loop_Invariant (Prev_Count in 1 .. L0);
         pragma Loop_Invariant (Level <= 3);
         pragma Loop_Variant (Decreases => Prev_Count);
         Level_N := (Prev_Count + Two_K - 1) / Two_K;
         New_First := Idx + 1;
         J := 0;
         for K in 0 .. Level_N - 1 loop
            Used := Natural'Min (Two_K, Prev_Count - J);
            Idx := Idx + 1;
            Child := Prev_First + J;
            Last_Child := Child + Used - 1;
            Start := Natural (Base) + (Idx - 1) * Node_Sz + 1;
            if Start > Buf'Last - Node_Sz + 1 then
               Error := No_Space;
               return;
            end if;
            Emit_Node
              (Start, Idx, Level, Used,
               (if Idx = New_First then Unsigned_64'Last
                else Node_Addr (Idx - 1)),
               (if Idx = New_First + Level_N - 1 then Unsigned_64'Last
                else Node_Addr (Idx + 1)),
               False, Child,
               NRec (Child).First,
               NRec (Last_Child).First + NRec (Last_Child).Chunks
                 - NRec (Child).First,
               False, 0);
            J := J + Used;
         end loop;
         Prev_First := New_First;
         Prev_Count := Level_N;
         Level := Level + 1;
      end loop;

      if Idx /= Nodes then
         Error := Bad_Layout;
         return;
      end if;
      Last := Natural (Base) + Nodes * Node_Sz;
      Error := None;
   end Encode_Chunk_Tree;

   function Attribute_Message_Size (A : Attr_In) return Natural
   is
      --  Total function: clamp the lengths the encoder validates
      --  separately, so size callers never carry proof obligations
      --  about input fields they do not use yet.
      Name_Len : constant Natural :=
        Natural'Min (A.Name_Len, Max_Write_Attr_Name - 1);
      NS   : constant Natural := Name_Len + 1;
      TS   : constant Natural :=
        (if A.D_Class = Class_Floating then 24 else 16);
      DS   : constant Natural :=
        Natural'Min (A.D_Size, Max_Write_Attr_Data);
      Blen : constant Natural := 8 + Pad8 (NS) + Pad8 (TS) + 8 + DS;
   begin
      return 8 + Pad8 (Blen);
   end Attribute_Message_Size;

   procedure Encode_Attribute_Messages
     (Buf     : in out Byte_Buffer;
      Last    : in out Natural;
      N_Attrs : Natural;
      Attrs   : Attr_In_Array;
      Idx     : Attr_Index_Array;
      Error   : out Error_Kind)
   is
      Image : Byte_Buffer (1 .. Buffer_Index (Max_Write_Attr_Msg)) :=
        [others => 0];
      E     : Error_Kind;
   begin
      Error := Bad_Layout;
      if N_Attrs > Max_Attrs_Per_Object then
         return;
      end if;
      for C in 1 .. N_Attrs loop
         if Idx (C) not in 1 .. Max_Write_Attrs then
            return;
         end if;
         declare
            A  : Attr_In renames Attrs (Idx (C));
            NS : Natural;
            TS : Natural;
            TL : Natural;
            SL : Natural;
            DL : Natural;
            BL : Natural;
         begin
            if A.Name_Len not in 1 .. Max_Write_Attr_Name - 1
              or else A.D_Size not in 1 .. Max_Write_Attr_Data
              or else A.Data_Len /= A.D_Size
            then
               return;
            end if;
            Error := Unsupported;
            if A.D_Class = Class_Floating then
               if A.D_Size not in 4 | 8
                 or else A.D_Flags /= Order_Float_LE
               then
                  return;
               end if;
            elsif A.D_Class = Class_Fixed_Point then
               if A.D_Size not in 1 | 2 | 4 | 8
                 or else (A.D_Flags /= Order_Signed_LE
                          and then A.D_Flags /= Order_Unsigned_LE)
               then
                  return;
               end if;
            else
               return;
            end if;

            for B in 1 .. A.Name_Len loop
               if A.Name (B) = 0 then
                  Error := Bad_Layout;
                  return;
               end if;
            end loop;

            NS := A.Name_Len + 1;
            TS := (if A.D_Class = Class_Floating then 24 else 16);
            DL := 8 + Pad8 (NS) + Pad8 (TS) + 8 + A.D_Size;
            BL := Pad8 (DL);
            if BL > Max_Write_Attr_Msg then
               return;
            end if;

            --  Version-1 body: fixed fields, padded name (NUL
            --  included), datatype, scalar dataspace, value.
            Image (1) := 1;
            Image (2) := 0;
            Put_U16_LE (Image, 3, Unsigned_16 (NS));
            Put_U16_LE (Image, 5, Unsigned_16 (TS));
            Put_U16_LE (Image, 7, 8);
            for B in 1 .. A.Name_Len loop
               Image (Buffer_Index (9 + (B - 1))) := A.Name (B);
            end loop;
            Image (Buffer_Index (9 + A.Name_Len)) := 0;

            TL := 9 + Pad8 (NS);
            Image (Buffer_Index (TL)) := 16#10# or A.D_Class;
            Image (Buffer_Index (TL + 1)) := A.D_Flags;
            Put_U32_LE
              (Image, Buffer_Index (TL + 4), Unsigned_32 (A.D_Size));
            if A.D_Class = Class_Floating then
               Put_U16_LE
                 (Image, Buffer_Index (TL + 2),
                  Unsigned_16 (A.D_Size * 8 - 1));
               Put_U16_LE
                 (Image, Buffer_Index (TL + 10),
                  Unsigned_16 (A.D_Size * 8));
               if A.D_Size = 8 then
                  Image (Buffer_Index (TL + 12)) := 52;
                  Image (Buffer_Index (TL + 13)) := 11;
                  Image (Buffer_Index (TL + 15)) := 52;
                  Put_U32_LE (Image, Buffer_Index (TL + 16), 1023);
               else
                  Image (Buffer_Index (TL + 12)) := 23;
                  Image (Buffer_Index (TL + 13)) := 8;
                  Image (Buffer_Index (TL + 15)) := 23;
                  Put_U32_LE (Image, Buffer_Index (TL + 16), 127);
               end if;
            else
               Put_U16_LE
                 (Image, Buffer_Index (TL + 10),
                  Unsigned_16 (A.D_Size * 8));
            end if;

            SL := TL + Pad8 (TS);
            Image (Buffer_Index (SL)) := 1;
            Image (Buffer_Index (SL + 1)) := 0;
            Image (Buffer_Index (SL + 2)) := 0;

            for B in 1 .. A.Data_Len loop
               Image (Buffer_Index (SL + 8 + (B - 1))) := A.Data (B);
            end loop;

            Emit_Message (Buf, Last, Msg_Attribute, Image, BL, E);
            if E /= None then
               Error := E;
               return;
            end if;
            Error := None;
         end;
      end loop;
      Error := None;
   end Encode_Attribute_Messages;

   procedure Encode_Group_Header_Attrs
     (Buf        : in out Byte_Buffer;
      Last       : in out Natural;
      Btree_Addr : File_Offset;
      Heap_Addr  : File_Offset;
      N_Attrs    : Natural;
      Attrs      : Attr_In_Array;
      Idx        : Attr_Index_Array;
      Error      : out Error_Kind)
   is
      Attr_Total : Natural := 0;
      Total      : Natural;
      Start      : Natural;
      E          : Error_Kind;
   begin
      Error := Unsupported;
      if N_Attrs > Max_Attrs_Per_Object then
         return;
      end if;
      for C in 1 .. N_Attrs loop
         pragma Loop_Invariant (Attr_Total <= Max_Write_Header - 40);
         if Idx (C) not in 1 .. Max_Write_Attrs then
            Error := Bad_Layout;
            return;
         end if;
         Attr_Total := Attr_Total + Attribute_Message_Size (Attrs (Idx (C)));
         if Attr_Total > Max_Write_Header - 40 then
            return;
         end if;
      end loop;
      Total := 40 + Attr_Total;
      Error := No_Space;
      if Total > Buf'Length or else Last > Buf'Last - Total then
         return;
      end if;
      if Last + 1 < Buf'First then
         Error := Bad_Offset;
         return;
      end if;
      Start := Last + 1;
      for I in 0 .. Total - 1 loop
         Buf (Buffer_Index (Start + I)) := 0;
      end loop;
      Buf (Buffer_Index (Start)) := 1;
      Put_U16_LE
        (Buf, Buffer_Index (Start + 2), Unsigned_16 (1 + N_Attrs));
      Put_U32_LE (Buf, Buffer_Index (Start + 4), 1);
      Put_U32_LE
        (Buf, Buffer_Index (Start + 8), Unsigned_32 (Total - 16));
      Put_U16_LE (Buf, Buffer_Index (Start + 16), Msg_Symbol_Table);
      Put_U16_LE (Buf, Buffer_Index (Start + 18), 16);
      Put_Offset_LE
        (Buf, Buffer_Index (Start + 24), Btree_Addr, Write_Offset_Size);
      Put_Offset_LE
        (Buf, Buffer_Index (Start + 32), Heap_Addr, Write_Offset_Size);
      Last := Start + 39;
      Encode_Attribute_Messages (Buf, Last, N_Attrs, Attrs, Idx, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if Last /= Start + Total - 1 then
         Error := Bad_Layout;
         return;
      end if;
      Error := None;
   end Encode_Group_Header_Attrs;

   procedure Encode_Dataset_Header_Attrs
     (Buf       : in out Byte_Buffer;
      Last      : in out Natural;
      Rank      : Natural;
      Dims      : Dim_Array;
      D_Class   : Unsigned_8;
      D_Flags   : Unsigned_8;
      D_Size    : Natural;
      Data_Addr : File_Offset;
      Data_Size : Unsigned_64;
      Is_Chunked  : Boolean;
      Chunk_Dims  : Dim_Array;
      Chunk_Btree : File_Offset;
      Chunk_Filter : Filter_Kind;
      Chunk_Level  : Natural;
      N_Attrs   : Natural;
      Attrs     : Attr_In_Array;
      Idx       : Attr_Index_Array;
      Error     : out Error_Kind)
   is
      Space : Byte_Buffer (1 .. 8 + 8 * Max_Dims) := [others => 0];
      Ts    : Natural;
      Ds    : Natural;
      Lens  : Natural;
      Base  : Natural;
      Attr_Total : Natural := 0;
      Total : Natural;
      E     : Error_Kind;
   begin
      Error := Bad_Layout;
      if Rank not in 1 .. Max_Dims then
         return;
      end if;
      if N_Attrs > Max_Attrs_Per_Object then
         return;
      end if;
      for D in 1 .. Max_Dims loop
         exit when D > Rank;
         if Dims (D) = 0 then
            return;
         end if;
      end loop;

      Error := Unsupported;
      if D_Class /= Class_Fixed_Point
        and then D_Class /= Class_Floating
      then
         return;
      end if;
      if D_Class = Class_Floating then
         if D_Size /= 4 and then D_Size /= 8 then
            return;
         end if;
         if D_Flags /= Order_Float_LE then
            return;
         end if;
         Ts := 24;
      else
         if D_Size not in 1 | 2 | 4 | 8 then
            return;
         end if;
         if D_Flags /= Order_Signed_LE
           and then D_Flags /= Order_Unsigned_LE
         then
            return;
         end if;
         Ts := 16;
      end if;

      if Chunk_Filter /= Filter_None then
         if not Is_Chunked or else Chunk_Level > 9 then
            Error := Bad_Layout;
            return;
         end if;
      end if;

      Ds := 8 + Rank * 8;
      --  Contiguous v3 stores 24 bytes; chunked v3 stores version,
      --  class, dimensionality, B-tree address, then one 4-byte
      --  chunk size per dimension plus the element size.
      Lens :=
        (if Is_Chunked then Pad8 (15 + 4 * Rank) else 24);
      Base := 16 + (8 + Ds) + (8 + Ts) + (8 + Lens)
        + Filter_Message_Size (Chunk_Filter);
      for C in 1 .. N_Attrs loop
         pragma Loop_Invariant (Attr_Total <= Max_Write_Header - 40);
         if Idx (C) not in 1 .. Max_Write_Attrs then
            Error := Bad_Layout;
            return;
         end if;
         Attr_Total := Attr_Total + Attribute_Message_Size (Attrs (Idx (C)));
         if Attr_Total > Max_Write_Header - Base then
            return;
         end if;
      end loop;
      Total := Base + Attr_Total;
      if Total > 4_096 then
         Error := Unsupported;
         return;
      end if;

      Error := No_Space;
      if Total > Buf'Length or else Last > Buf'Last - Total then
         return;
      end if;
      if Last + 1 < Buf'First then
         Error := Bad_Offset;
         return;
      end if;

      declare
         Start : constant Natural := Last + 1;
      begin
         for I in 0 .. 15 loop
            Buf (Buffer_Index (Start + I)) := 0;
         end loop;
         Buf (Buffer_Index (Start)) := 1;
         Put_U16_LE
           (Buf, Buffer_Index (Start + 2),
            Unsigned_16 (3 + N_Attrs
              + (if Chunk_Filter = Filter_None then 0 else 1)));
         Put_U32_LE (Buf, Buffer_Index (Start + 4), 1);
         Put_U32_LE
           (Buf, Buffer_Index (Start + 8), Unsigned_32 (Total - 16));
         Last := Start + 15;
      end;

      Space (1) := 1;
      Space (2) := Unsigned_8 (Rank);
      for D in 1 .. Rank loop
         Put_Offset_LE
           (Space, Buffer_Index (9 + (D - 1) * 8),
            Dims (D), Write_Length_Size);
      end loop;
      Emit_Message (Buf, Last, Msg_Dataspace, Space (1 .. Ds), Ds, E);
      if E /= None then
         Error := E;
         return;
      end if;

      declare
         Field : Byte_Buffer (1 .. 24) := [others => 0];
         Blen  : constant Natural :=
           (if D_Class = Class_Floating then 24 else 16);
      begin
         Field (1) := 16#10# or D_Class;
         Field (2) := D_Flags;
         Put_U32_LE (Field, 5, Unsigned_32 (D_Size));
         if D_Class = Class_Floating then
            Put_U16_LE (Field, 3, Unsigned_16 (D_Size * 8 - 1));
            Put_U16_LE (Field, 11, Unsigned_16 (D_Size * 8));
            if D_Size = 8 then
               Field (13) := 52;
               Field (14) := 11;
               Field (16) := 52;
               Put_U32_LE (Field, 17, 1023);
            else
               Field (13) := 23;
               Field (14) := 8;
               Field (16) := 23;
               Put_U32_LE (Field, 17, 127);
            end if;
         else
            Put_U16_LE (Field, 11, Unsigned_16 (D_Size * 8));
         end if;
         Emit_Message (Buf, Last, Msg_Datatype, Field, Blen, E);
         if E /= None then
            Error := E;
            return;
         end if;
      end;

      if Chunk_Filter /= Filter_None then
         declare
            Field : Byte_Buffer (1 .. 64) := [others => 0];
            Blen  : Natural := 0;
         begin
            Encode_Filter_Pipeline
              (Field, Blen, Chunk_Filter, D_Size, Chunk_Level);
            if Blen not in 32 | 56 then
               Error := Bad_Layout;
               return;
            end if;
            Emit_Message (Buf, Last, Msg_Filter_Pipeline, Field, Blen, E);
            if E /= None then
               Error := E;
               return;
            end if;
         end;
      end if;

      if Is_Chunked then
         declare
            Field : Byte_Buffer (1 .. 64) := [others => 0];
         begin
            Field (1) := 3;
            Field (2) := Layout_Chunked;
            Field (3) := Unsigned_8 (Rank + 1);
            Put_Offset_LE (Field, 4, Chunk_Btree, Write_Offset_Size);
            for D in 1 .. Rank loop
               if Chunk_Dims (D) = 0
                 or else Chunk_Dims (D) > Unsigned_64 (Unsigned_32'Last)
               then
                  Error := Bad_Layout;
                  return;
               end if;
               Put_U32_LE
                 (Field, Buffer_Index (12 + (D - 1) * 4),
                  Unsigned_32 (Chunk_Dims (D)));
            end loop;
            Put_U32_LE
              (Field, Buffer_Index (12 + Rank * 4), Unsigned_32 (D_Size));
            Emit_Message (Buf, Last, Msg_Data_Layout, Field, Lens, E);
            if E /= None then
               Error := E;
               return;
            end if;
         end;
      else
         declare
            Field : Byte_Buffer (1 .. 24) := [others => 0];
         begin
            Field (1) := 3;
            Field (2) := Layout_Contiguous;
            Put_Offset_LE (Field, 3, Data_Addr, Write_Offset_Size);
            Put_Offset_LE (Field, 11, Data_Size, Write_Length_Size);
            Emit_Message (Buf, Last, Msg_Data_Layout, Field, 24, E);
            if E /= None then
               Error := E;
               return;
            end if;
         end;
      end if;

      Encode_Attribute_Messages (Buf, Last, N_Attrs, Attrs, Idx, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Error := None;
   end Encode_Dataset_Header_Attrs;

   function Valid_Path_Bytes (T : Path_Bytes; L : Natural) return Boolean
   with
     Pre => L <= Max_Write_Path;

   function Valid_Path_Bytes (T : Path_Bytes; L : Natural) return Boolean is
      Depth : Natural := 1;
      Comp  : Natural := 0;
   begin
      if L = 0 or else L > Max_Write_Path then
         return False;
      end if;
      if T (1) = Unsigned_8 (Character'Pos ('/'))
        or else T (L) = Unsigned_8 (Character'Pos ('/'))
      then
         return False;
      end if;
      for I in 1 .. L loop
         pragma Loop_Invariant (Depth in 1 .. 8 and then Comp <= 255);
         if T (I) = 0 then
            return False;
         elsif T (I) = Unsigned_8 (Character'Pos ('/')) then
            if Comp = 0 or else Comp > 255 then
               return False;
            end if;
            Comp := 0;
            Depth := Depth + 1;
            if Depth > 8 then
               return False;
            end if;
            if I + 1 <= L
              and then T (I + 1) = Unsigned_8 (Character'Pos ('/'))
            then
               return False;
            end if;
         else
            Comp := Comp + 1;
            if Comp > 255 then
               return False;
            end if;
         end if;
      end loop;
      if Comp = 0 then
         return False;
      end if;
      return True;
   end Valid_Path_Bytes;

   function Path_Less (A : Path_Bytes; LA : Natural;
                       B : Path_Bytes; LB : Natural) return Boolean is
   begin
      for I in 1 .. Natural'Min (Natural'Min (LA, LB),
                                 Max_Write_Path)
      loop
         if A (I) < B (I) then
            return True;
         elsif A (I) > B (I) then
            return False;
         end if;
      end loop;
      return LA < LB;
   end Path_Less;

   function Path_Equal (A : Path_Bytes; LA : Natural;
                        B : Path_Bytes; LB : Natural) return Boolean is
   begin
      if LA /= LB then
         return False;
      end if;
      for I in 1 ..
        Natural'Min (LA, Max_Write_Path)
      loop
         if A (I) /= B (I) then
            return False;
         end if;
      end loop;
      return True;
   end Path_Equal;

   procedure Split_Parent (P : Path_Bytes; L : Natural;
                           PL : out Natural; LS : out Natural;
                           LL : out Natural)
   with
     Pre => L <= Max_Write_Path,
     Post => PL <= L
       and then LS in 1 .. L + 1
       and then LL <= L
       and then LS + LL - 1 <= L;

   procedure Split_Parent (P : Path_Bytes; L : Natural;
                           PL : out Natural; LS : out Natural;
                           LL : out Natural) is
      Cut : Natural := 0;
   begin
      PL := 0;
      LS := 1;
      LL := L;
      for I in 1 .. L loop
         pragma Loop_Invariant (Cut <= I);
         if P (I) = Unsigned_8 (Character'Pos ('/')) then
            Cut := I;
         end if;
      end loop;
      if Cut = 0 then
         PL := 0;
         LS := 1;
         LL := L;
      else
         PL := Cut - 1;
         LS := Cut + 1;
         LL := L - Cut;
      end if;
   end Split_Parent;

   function Last_Equal (A : Path_Bytes; LA : Natural; AS : Natural;
                        B : Path_Bytes; LB : Natural; BS : Natural)
                        return Boolean
   with
     Pre => LA <= Max_Write_Path and then LB <= Max_Write_Path
       and then AS in 1 .. Max_Write_Path
       and then BS in 1 .. Max_Write_Path;

   function Last_Equal (A : Path_Bytes; LA : Natural; AS : Natural;
                        B : Path_Bytes; LB : Natural; BS : Natural)
                        return Boolean is
      LL : Natural;
   begin
      if LA < AS or else LB < BS then
         return False;
      end if;
      LL := LA - AS + 1;
      if LL /= LB - BS + 1 then
         return False;
      end if;
      for I in 0 .. LL - 1 loop
         if A (AS + I) /= B (BS + I) then
            return False;
         end if;
      end loop;
      return True;
   end Last_Equal;

   function Last_Less (A : Path_Bytes; LA : Natural; AS : Natural;
                       B : Path_Bytes; LB : Natural; BS : Natural)
                       return Boolean
   with
     Pre => LA <= Max_Write_Path and then LB <= Max_Write_Path
       and then AS in 1 .. Max_Write_Path
       and then BS in 1 .. Max_Write_Path;

   function Last_Less (A : Path_Bytes; LA : Natural; AS : Natural;
                       B : Path_Bytes; LB : Natural; BS : Natural)
                       return Boolean is
      LLA : constant Natural := (if LA >= AS then LA - AS + 1 else 0);
      LLB : constant Natural := (if LB >= BS then LB - BS + 1 else 0);
   begin
      if LLA = 0 or else LLB = 0 then
         return LLA < LLB;
      end if;
      for I in 0 .. Natural'Min (LLA, LLB) - 1 loop
         if A (AS + I) < B (BS + I) then
            return True;
         elsif A (AS + I) > B (BS + I) then
            return False;
         end if;
      end loop;
      return LLA < LLB;
   end Last_Less;

   --  ------------------------------------------------------------------
   --  Multi-file planner phases.
   --
   --  This was one ~700-line procedure. Its Why3 formula reached 54 MiB
   --  (12 MiB even after loop bounds were made dynamic) and gnat2why
   --  died with "Fatal error: out of memory", surfaced by GNATprove as
   --  the misleading "unexpected character 'F'" GNAT bug. Splitting the
   --  phases keeps every verification context small, the same reason
   --  Finish_Locate is separate in the reader. All counts that index
   --  the tables use bounded subtypes so later phases get their index
   --  bounds from the type, not from re-proving the builder.
   --  ------------------------------------------------------------------

   subtype Path_Length is Natural range 0 .. Max_Write_Path;
   subtype Link_Count  is Natural range 0 .. Max_Group_Links;
   subtype Seg_Length  is Natural range 0 .. 4_096;
   subtype Node_Size   is Natural range 0 .. 4_096;

   type Plan_Group is record
      Len  : Path_Length;
      Text : Path_Bytes;
   end record;

   type Plan_Group_Array is
     array (1 .. Max_Write_Groups) of Plan_Group;

   type Plan_Dataset is record
      Path_Len : Path_Length;
      Path     : Path_Bytes;
      Rank     : Natural range 0 .. Max_Dims;
      Dims     : Dim_Array;
      D_Class  : Unsigned_8;
      D_Flags  : Unsigned_8;
      D_Size   : Natural;
      Data_Len : Unsigned_64;
      Chunk_Rank : Natural range 0 .. Max_Dims;
      Chunk_Dims : Dim_Array;
      Chunk_Filter : Filter_Kind;
      Chunk_Level  : Natural range 0 .. 9;
      Chunk_First  : Natural;
   end record;

   type Plan_Dataset_Array is
     array (1 .. Max_Write_Datasets) of Plan_Dataset;

   type Link_Count_Array is
     array (1 .. Max_Write_Groups) of Link_Count;
   --  One row per group: assigning a row into the state is a single
   --  array update, where a 2-D table forced one update per element
   --  and inflated the Why3 formulas.
   type Child_Row is array (1 .. Max_Group_Links) of Path_Bytes;
   type Child_Len_Row is array (1 .. Max_Group_Links) of Path_Length;
   type Child_Kind_Row is array (1 .. Max_Group_Links) of Boolean;
   type Child_Index_Row is
     array (1 .. Max_Group_Links) of Natural range 0 .. Max_Write_Groups;
   type Child_Row_Array is
     array (1 .. Max_Write_Groups) of Child_Row;
   type Child_Len_Row_Array is
     array (1 .. Max_Write_Groups) of Child_Len_Row;
   type Child_Kind_Row_Array is
     array (1 .. Max_Write_Groups) of Child_Kind_Row;
   type Child_Index_Row_Array is
     array (1 .. Max_Write_Groups) of Child_Index_Row;
   type Seg_Length_Array is
     array (1 .. Max_Write_Groups) of Seg_Length;
   type Node_Size_Array is
     array (1 .. Max_Write_Datasets) of Node_Size;
   subtype Chunk_Count is Natural range 0 .. Max_Stream_Chunks;
   subtype Chunk_Length is Natural range 0 .. Max_Read_Chunk;
   type Chunk_Count_Array is
     array (1 .. Max_Write_Datasets) of Chunk_Count;
   type Chunk_Length_Array is
     array (1 .. Max_Write_Datasets) of Chunk_Length;
   subtype Attr_Count is Natural range 0 .. Max_Attrs_Per_Object;
   type Attr_Row_Array_G is
     array (1 .. Max_Write_Groups) of Attr_Index_Array;
   type Attr_Row_Array_D is
     array (1 .. Max_Write_Datasets) of Attr_Index_Array;
   type Attr_Count_Array_G is
     array (1 .. Max_Write_Groups) of Attr_Count;
   type Attr_Count_Array_D is
     array (1 .. Max_Write_Datasets) of Attr_Count;
   type Group_Header_Array is
     array (1 .. Max_Write_Groups) of Node_Size;

   --  Dense region sizes: a managed block and a leaf node per set.
   subtype Dense_Length is Natural range 0 .. 65_536;
   type Dense_Length_Array_G is
     array (1 .. Max_Write_Groups) of Dense_Length;
   type Dense_Length_Array_D is
     array (1 .. Max_Write_Datasets) of Dense_Length;

   type Multi_Plan_State is record
      GTab   : Plan_Group_Array;
      NG     : Natural range 1 .. Max_Write_Groups;
      LBlkG  : Dense_Length_Array_G;
      LNodG  : Dense_Length_Array_G;
      ABlkG  : Dense_Length_Array_G;
      ANodG  : Dense_Length_Array_G;
      ABlkD  : Dense_Length_Array_D;
      ANodD  : Dense_Length_Array_D;
      DTab   : Plan_Dataset_Array;
      Num_D  : Natural range 0 .. Max_Write_Datasets;
      Cnt    : Link_Count_Array;
      CNam   : Child_Row_Array;
      CNamL  : Child_Len_Row_Array;
      CIsG   : Child_Kind_Row_Array;
      CIdx   : Child_Index_Row_Array;
      SegL   : Seg_Length_Array;
      HdrN   : Node_Size_Array;
      ChunkN : Chunk_Count_Array;
      ChunkB : Chunk_Length_Array;
      Store  : Chunk_Size_Array;
      GrpHdrN : Group_Header_Array;
      AGIdx  : Attr_Row_Array_G;
      AGCount : Attr_Count_Array_G;
      ADIdx  : Attr_Row_Array_D;
      ADCount : Attr_Count_Array_D;
      Layout : Multi_Layout;
   end record;

   --  Compare two attribute names for duplicate detection.
   function Same_Name (X : Attr_In; Y : Attr_In) return Boolean is
      N : constant Natural :=
        Natural'Min (X.Name_Len, Max_Write_Attr_Name);
   begin
      if X.Name_Len /= Y.Name_Len or else N = 0 then
         return False;
      end if;
      for B in 1 .. N loop
         if X.Name (B) /= Y.Name (B) then
            return False;
         end if;
      end loop;
      return True;
   end Same_Name;


   --  Validate the request: bounded counts, well-formed paths, unique
   --  names, dataset kind/size/length agreement. Nothing is built.
   procedure Validate_Multi_Inputs
     (N_Groups    : Natural;
      Group_Paths : Group_In_Array;
      N_Datasets  : Natural;
      Datasets    : Dataset_In_Array;
      Ok          : out Boolean;
      Error       : out Error_Kind;
      Max_Chunks  : Natural := Max_Write_Chunks)
   with
     Pre => N_Groups <= Max_Write_Groups
       and then N_Datasets <= Max_Write_Datasets;

   procedure Validate_Multi_Inputs
     (N_Groups    : Natural;
      Group_Paths : Group_In_Array;
      N_Datasets  : Natural;
      Datasets    : Dataset_In_Array;
      Ok          : out Boolean;
      Error       : out Error_Kind;
      Max_Chunks  : Natural := Max_Write_Chunks)
   is
   begin
      Ok := False;
      Error := Bad_Layout;

      --  Validate explicit groups.
      for I in 1 .. N_Groups loop
         if Group_Paths (I).Len = 0
           or else Group_Paths (I).Len > Max_Write_Path
         then
            return;
         end if;
         if not Valid_Path_Bytes (Group_Paths (I).Text,
                                  Group_Paths (I).Len)
         then
            return;
         end if;
      end loop;
      --  Duplicates among explicit groups are malformed.
      for I in 1 .. N_Groups loop
         for J in 1 .. N_Groups loop
            if J > I
              and then Path_Equal (Group_Paths (I).Text,
                                    Group_Paths (I).Len,
                                    Group_Paths (J).Text,
                                    Group_Paths (J).Len)
            then
               return;
            end if;
         end loop;
      end loop;

      --  Validate datasets (headers mirror the single-file planner).
      for I in 1 .. N_Datasets loop
         if Datasets (I).Path_Len = 0
           or else Datasets (I).Path_Len > Max_Write_Path
         then
            return;
         end if;
         if not Valid_Path_Bytes (Datasets (I).Path,
                                  Datasets (I).Path_Len)
         then
            return;
         end if;
         if Datasets (I).Rank not in 1 .. Max_Dims then
            return;
         end if;
         for D in 1 .. Datasets (I).Rank loop
            if Datasets (I).Dims (D) = 0 then
               return;
            end if;
         end loop;
         Error := Unsupported;
         if Datasets (I).D_Class /= Class_Fixed_Point
           and then Datasets (I).D_Class /= Class_Floating
         then
            return;
         end if;
         if Datasets (I).D_Class = Class_Floating then
            if Datasets (I).D_Size /= 4
              and then Datasets (I).D_Size /= 8
            then
               return;
            end if;
            if Datasets (I).D_Flags /= Order_Float_LE then
               return;
            end if;
         else
            if Datasets (I).D_Size not in 1 | 2 | 4 | 8 then
               return;
            end if;
            if Datasets (I).D_Flags /= Order_Signed_LE
              and then Datasets (I).D_Flags /= Order_Unsigned_LE
            then
               return;
            end if;
         end if;
         declare
            Total : Unsigned_64 := 1;
            DL    : Unsigned_64;
         begin
            for D in 1 .. Datasets (I).Rank loop
               --  Re-checked here (not just in the earlier loop) so
               --  the division below is provably safe.
               if Datasets (I).Dims (D) = 0 then
                  return;
               end if;
               if Total > Unsigned_64'Last / Datasets (I).Dims (D) then
                  return;
               end if;
               Total := Total * Datasets (I).Dims (D);
            end loop;
            if Total > Unsigned_64'Last
              / Unsigned_64 (Datasets (I).D_Size)
            then
               return;
            end if;
            DL := Total * Unsigned_64 (Datasets (I).D_Size);
            Error := Bad_Layout;
            if DL = 0 or else DL /= Datasets (I).Data_Len then
               return;
            end if;
         end;

         --  Chunked requests: property present (Chunk_Rank = Rank),
         --  each chunk dim divides its dataset dim, the grid fits
         --  one leaf, and one chunk fits the 1 MiB read cap.
         if Datasets (I).Chunk_Rank /= 0 then
            if Datasets (I).Chunk_Rank /= Datasets (I).Rank then
               return;
            end if;
            declare
               CE : Unsigned_64 := 1;
               NC : Unsigned_64 := 1;
            begin
               for D in 1 .. Datasets (I).Rank loop
                  declare
                     CD : constant Unsigned_64 :=
                       Datasets (I).Chunk_Dims (D);
                     DM : constant Unsigned_64 := Datasets (I).Dims (D);
                  begin
                     if CD = 0 or else CD > DM
                       or else DM > Unsigned_64'Last - CD + 1
                     then
                        return;
                     end if;
                     if CE > Unsigned_64'Last / CD then
                        Error := Unsupported;
                        return;
                     end if;
                     CE := CE * CD;
                     declare
                        G : constant Unsigned_64 := (DM + CD - 1) / CD;
                     begin
                        if G = 0
                          or else G > Unsigned_64 (Max_Chunks)
                        then
                           Error := Unsupported;
                           return;
                        end if;
                        if NC > Unsigned_64 (Max_Chunks) / G then
                           Error := Unsupported;
                           return;
                        end if;
                        NC := NC * G;
                     end;
                  end;
               end loop;
               if CE > Unsigned_64'Last
                 / Unsigned_64 (Datasets (I).D_Size)
               then
                  Error := Unsupported;
                  return;
               end if;
               declare
                  CB : constant Unsigned_64 :=
                    CE * Unsigned_64 (Datasets (I).D_Size);
               begin
                  if CB = 0
                    or else CB > Unsigned_64 (Max_Read_Chunk)
                  then
                     Error := Unsupported;
                     return;
                  end if;
                  if NC = 0 then
                     return;
                  end if;
               end;
            end;
         end if;
      end loop;
      Error := Bad_Layout;

      --  Duplicate dataset paths are malformed.
      for I in 1 .. N_Datasets loop
         for J in 1 .. N_Datasets loop
            if J > I
              and then Path_Equal (Datasets (I).Path,
                                    Datasets (I).Path_Len,
                                    Datasets (J).Path,
                                    Datasets (J).Path_Len)
            then
               return;
            end if;
         end loop;
      end loop;
      --  A dataset path colliding with a group path is malformed.
      for I in 1 .. N_Datasets loop
         for J in 1 .. N_Groups loop
            if Path_Equal (Datasets (I).Path,
                             Datasets (I).Path_Len,
                             Group_Paths (J).Text,
                             Group_Paths (J).Len)
            then
               return;
            end if;
         end loop;
      end loop;

      Ok := True;
      Error := None;
   end Validate_Multi_Inputs;

   --  Build the group table (root plus explicit plus implicit parents)
   --  and copy the datasets. Duplicates are already rejected.
   procedure Build_Multi_Tables
     (N_Groups    : Natural;
      Group_Paths : Group_In_Array;
      N_Datasets  : Natural;
      Datasets    : Dataset_In_Array;
      S           : in out Multi_Plan_State;
      Ok          : out Boolean;
      Error       : out Error_Kind)
   with
     Pre => N_Groups <= Max_Write_Groups
       and then N_Datasets <= Max_Write_Datasets;

   procedure Build_Multi_Tables
     (N_Groups    : Natural;
      Group_Paths : Group_In_Array;
      N_Datasets  : Natural;
      Datasets    : Dataset_In_Array;
      S           : in out Multi_Plan_State;
      Ok          : out Boolean;
      Error       : out Error_Kind)
   is
   begin
      Ok := False;
      Error := Bad_Layout;

      --  Group table: root plus explicit plus implicit parents.
      S.GTab (1) := (Len => 0, Text => [others => 0]);
      S.NG := 1;
      for I in 1 .. N_Groups loop
         --  Re-checked here so the length conversion below is
         --  justified locally; validation already rejected longer
         --  explicit paths.
         if Group_Paths (I).Len > Max_Write_Path then
            return;
         end if;
         declare
            Found : Boolean := False;
            GLen  : constant Path_Length :=
              Path_Length (Group_Paths (I).Len);
         begin
            for K in 1 .. S.NG loop
               if S.GTab (K).Len = GLen
                 and then Path_Equal (S.GTab (K).Text, S.GTab (K).Len,
                                       Group_Paths (I).Text,
                                       Group_Paths (I).Len)
               then
                  Found := True;
               end if;
            end loop;
            if not Found then
               if S.NG = Max_Write_Groups then
                  Error := Unsupported;
                  return;
               end if;
               S.NG := S.NG + 1;
               S.GTab (S.NG) := (Len => GLen,
                                 Text => Group_Paths (I).Text);
            end if;
            --  Implicit parents of this explicit group.
            declare
               L : constant Path_Length := GLen;
            begin
               for C in 1 .. L loop
                  if Group_Paths (I).Text (C)
                    = Unsigned_8 (Character'Pos ('/'))
                  then
                     declare
                        PL   : constant Path_Length := Path_Length (C - 1);
                        Have : Boolean := False;
                     begin
                        for K in 1 .. S.NG loop
                           if S.GTab (K).Len = PL then
                              declare
                                 Same : Boolean := True;
                              begin
                                 for B in 1 .. PL loop
                                    if S.GTab (K).Text (B)
                                      /= Group_Paths (I).Text (B)
                                    then
                                       Same := False;
                                    end if;
                                 end loop;
                                 if Same then
                                    Have := True;
                                 end if;
                              end;
                           end if;
                        end loop;
                        if not Have then
                           if S.NG = Max_Write_Groups then
                              Error := Unsupported;
                              return;
                           end if;
                           S.NG := S.NG + 1;
                           S.GTab (S.NG).Len := PL;
                           for B in 1 .. PL loop
                              S.GTab (S.NG).Text (B) :=
                                Group_Paths (I).Text (B);
                           end loop;
                           for B in PL + 1 .. Max_Write_Path loop
                              S.GTab (S.NG).Text (B) := 0;
                           end loop;
                        end if;
                     end;
                  end if;
               end loop;
            end;
         end;
      end loop;

      --  Implicit parents of datasets.
      for I in 1 .. N_Datasets loop
         if Datasets (I).Path_Len > Max_Write_Path
           or else Datasets (I).Rank > Max_Dims
         then
            return;
         end if;
         declare
            PL, LS, LL : Natural;
         begin
            Split_Parent (Datasets (I).Path, Datasets (I).Path_Len,
                          PL, LS, LL);
            if PL > 0 then
               declare
                  PLen : constant Path_Length := Path_Length (PL);
                  Have : Boolean := False;
               begin
                  for K in 1 .. S.NG loop
                     if S.GTab (K).Len = PLen then
                        declare
                           Same : Boolean := True;
                        begin
                           for B in 1 .. PLen loop
                              if S.GTab (K).Text (B)
                                /= Datasets (I).Path (B)
                              then
                                 Same := False;
                              end if;
                           end loop;
                           if Same then
                              Have := True;
                           end if;
                        end;
                     end if;
                  end loop;
                  if not Have then
                     if S.NG = Max_Write_Groups then
                        Error := Unsupported;
                        return;
                     end if;
                     S.NG := S.NG + 1;
                     S.GTab (S.NG).Len := PLen;
                     for B in 1 .. PLen loop
                        S.GTab (S.NG).Text (B) := Datasets (I).Path (B);
                     end loop;
                     for B in PLen + 1 .. Max_Write_Path loop
                        S.GTab (S.NG).Text (B) := 0;
                     end loop;
                  end if;
                  --  Deeper ancestors of that parent.
                  for C in 1 .. PLen loop
                     if Datasets (I).Path (C)
                       = Unsigned_8 (Character'Pos ('/'))
                     then
                        declare
                           AL    : constant Path_Length :=
                             Path_Length (C - 1);
                           Have2 : Boolean := False;
                        begin
                           for K in 1 .. S.NG loop
                              if S.GTab (K).Len = AL then
                                 declare
                                    Same : Boolean := True;
                                 begin
                                    for B in 1 .. AL loop
                                       if S.GTab (K).Text (B)
                                         /= Datasets (I).Path (B)
                                       then
                                          Same := False;
                                       end if;
                                    end loop;
                                    if Same then
                                       Have2 := True;
                                    end if;
                                 end;
                              end if;
                           end loop;
                           if not Have2 then
                              if S.NG = Max_Write_Groups then
                                 Error := Unsupported;
                                 return;
                              end if;
                              S.NG := S.NG + 1;
                              S.GTab (S.NG).Len := AL;
                              for B in 1 .. AL loop
                                 S.GTab (S.NG).Text (B) :=
                                   Datasets (I).Path (B);
                              end loop;
                              for B in AL + 1 .. Max_Write_Path loop
                                 S.GTab (S.NG).Text (B) := 0;
                              end loop;
                           end if;
                        end;
                     end if;
                  end loop;
               end;
            end if;
         end;
      end loop;

      --  Datasets: bounded copy for the planner's own table. The
      --  bounds are re-checked per entry: the earlier validation
      --  runs in a different subprogram, so its facts are not in
      --  scope here.
      S.Num_D := N_Datasets;
      for I in 1 .. S.Num_D loop
         if Datasets (I).Path_Len > Max_Write_Path
           or else Datasets (I).Rank > Max_Dims
           or else Datasets (I).Chunk_Rank > Max_Dims
           or else Datasets (I).Chunk_Level > 9
         then
            return;
         end if;
         S.DTab (I) :=
           (Path_Len => Path_Length (Datasets (I).Path_Len),
            Path     => Datasets (I).Path,
            Rank     => Datasets (I).Rank,
            Dims     => Datasets (I).Dims,
            D_Class  => Datasets (I).D_Class,
            D_Flags  => Datasets (I).D_Flags,
            D_Size   => Datasets (I).D_Size,
            Data_Len => Datasets (I).Data_Len,
            Chunk_Rank => Datasets (I).Chunk_Rank,
            Chunk_Dims => Datasets (I).Chunk_Dims,
            Chunk_Filter => Datasets (I).Chunk_Filter,
            Chunk_Level  => Datasets (I).Chunk_Level,
            Chunk_First  => 0);
      end loop;

      Ok := True;
      Error := None;
   end Build_Multi_Tables;

   --  Sort groups (root "" first) and datasets by full path.
   procedure Sort_Multi_Tables (S : in out Multi_Plan_State) is
      TmpG : Plan_Group;
      TmpD : Plan_Dataset;
   begin
      for I in 1 .. S.NG loop
         for J in 1 .. S.NG loop
            if J > I
              and then Path_Less (S.GTab (J).Text, S.GTab (J).Len,
                                    S.GTab (I).Text, S.GTab (I).Len)
            then
               TmpG := S.GTab (I);
               S.GTab (I) := S.GTab (J);
               S.GTab (J) := TmpG;
            end if;
         end loop;
      end loop;
      for I in 1 .. S.Num_D loop
         for J in 1 .. S.Num_D loop
            if J > I
              and then Path_Less (S.DTab (J).Path, S.DTab (J).Path_Len,
                                    S.DTab (I).Path, S.DTab (I).Path_Len)
            then
               TmpD := S.DTab (I);
               S.DTab (I) := S.DTab (J);
               S.DTab (J) := TmpD;
            end if;
         end loop;
      end loop;
   end Sort_Multi_Tables;

   --  Children per group (subgroups then datasets), sorted by name.
   procedure Build_Multi_Children
     (S     : in out Multi_Plan_State;
      Ok    : out Boolean;
      Error : out Error_Kind);

   procedure Build_Multi_Children
     (S     : in out Multi_Plan_State;
      Ok    : out Boolean;
      Error : out Error_Kind)
   is
   begin
      Ok := False;
      Error := Bad_Layout;
      for G in 1 .. S.NG loop
         declare
            Names : Child_Row := [others => [others => 0]];
            NL  : Child_Len_Row := [others => 0];
            KG  : Child_Kind_Row := [others => False];
            IX  : Child_Index_Row := [others => 0];
            Cnt : Link_Count := 0;
         begin
            --  Subgroups whose parent is G.
            for H in 1 .. S.NG loop
               if H /= G then
                  declare
                     PL, LS, LL : Natural;
                  begin
                     Split_Parent (S.GTab (H).Text, S.GTab (H).Len,
                                   PL, LS, LL);
                     declare
                        Parent_Len : constant Path_Length :=
                          Path_Length (PL);
                        Is_Child   : Boolean;
                     begin
                        if S.GTab (G).Len = 0 then
                           Is_Child := (Parent_Len = 0);
                        else
                           Is_Child := (Parent_Len = S.GTab (G).Len);
                           if Is_Child then
                              for B in 1 .. Parent_Len loop
                                 if S.GTab (H).Text (B)
                                   /= S.GTab (G).Text (B)
                                 then
                                    Is_Child := False;
                                 end if;
                              end loop;
                           end if;
                        end if;
                        if Is_Child then
                           if Cnt = Max_Group_Links then
                              Error := Unsupported;
                              return;
                           end if;
                           Cnt := Cnt + 1;
                           NL (Cnt) := Path_Length (LL);
                           for B in 1 .. LL loop
                              Names (Cnt) (B) :=
                                S.GTab (H).Text (LS + B - 1);
                           end loop;
                           KG (Cnt) := True;
                           IX (Cnt) := H;
                        end if;
                     end;
                  end;
               end if;
            end loop;
            --  Datasets whose parent is G.
            for D in 1 .. S.Num_D loop
               declare
                  PL, LS, LL : Natural;
               begin
                  Split_Parent (S.DTab (D).Path, S.DTab (D).Path_Len,
                                PL, LS, LL);
                  declare
                     Is_Child : Boolean;
                  begin
                     if S.GTab (G).Len = 0 then
                        Is_Child := (PL = 0);
                     else
                        Is_Child := (PL = S.GTab (G).Len);
                        if Is_Child then
                           for B in 1 .. Natural'Min (PL, Max_Write_Path) loop
                              if S.DTab (D).Path (B)
                                /= S.GTab (G).Text (B)
                              then
                                 Is_Child := False;
                              end if;
                           end loop;
                        end if;
                     end if;
                     if Is_Child then
                        if Cnt = Max_Group_Links then
                           Error := Unsupported;
                           return;
                        end if;
                        Cnt := Cnt + 1;
                        NL (Cnt) := Path_Length (LL);
                        for B in 1 .. LL loop
                           Names (Cnt) (B) :=
                             S.DTab (D).Path (LS + B - 1);
                        end loop;
                        KG (Cnt) := False;
                        IX (Cnt) := D;
                     end if;
                  end;
               end;
            end loop;
            --  Sort children by name bytes.
            for A in 1 .. Cnt loop
               for B in 1 .. Cnt loop
                  if B > A
                    and then Last_Less (Names (B), NL (B), 1,
                                         Names (A), NL (A), 1)
                  then
                     declare
                        TL : Path_Length := NL (A);
                        TB : Path_Bytes := Names (A);
                        TK : Boolean := KG (A);
                        TI : Natural := IX (A);
                     begin
                        NL (A) := NL (B);
                        Names (A) := Names (B);
                        KG (A) := KG (B);
                        IX (A) := IX (B);
                        NL (B) := TL;
                        Names (B) := TB;
                        KG (B) := TK;
                        IX (B) := TI;
                     end;
                  end if;
               end loop;
            end loop;
            --  Duplicate names within a group are malformed.
            for A in 1 .. Cnt loop
               for B in 1 .. Cnt loop
                  if B > A
                    and then NL (A) = NL (B)
                    and then Last_Equal (Names (A), NL (A), 1,
                                          Names (B), NL (B), 1)
                  then
                     Error := Bad_Layout;
                     return;
                  end if;
               end loop;
            end loop;
            S.Cnt (G) := Cnt;
            S.CNam (G) := Names;
            S.CNamL (G) := NL;
            S.CIsG (G) := KG;
            S.CIdx (G) := IX;
         end;
      end loop;
      Ok := True;
      Error := None;
   end Build_Multi_Children;

   --  Heap segment length per group and dataset header size.
   procedure Size_Multi_Objects
     (S     : in out Multi_Plan_State;
      Ok    : out Boolean;
      Error : out Error_Kind;
      Max_Chunks : Natural := Max_Write_Chunks);

   procedure Size_Multi_Objects
     (S     : in out Multi_Plan_State;
      Ok    : out Boolean;
      Error : out Error_Kind;
      Max_Chunks : Natural := Max_Write_Chunks)
   is
   begin
      Ok := False;
      Error := Bad_Layout;
      for G in 1 .. S.NG loop
         declare
            Seg : Natural := 8 + 16;
         begin
            for C in 1 .. S.Cnt (G) loop
               pragma Loop_Invariant (Seg in 24 .. 4_096);
               Seg := Seg + Pad8 (S.CNamL (G) (C) + 1);
               if Seg > 4_096 then
                  Error := Unsupported;
                  return;
               end if;
            end loop;
            S.SegL (G) := Seg;
         end;
      end loop;
      for G in 1 .. S.NG loop
         S.GrpHdrN (G) := 40;
      end loop;
      for D in 1 .. S.Num_D loop
         declare
            Ds : constant Natural := 8 + S.DTab (D).Rank * 8;
            Ts : constant Natural :=
              (if S.DTab (D).D_Class = Class_Floating then 24 else 16);
            Lens : Natural;
            Hn : Natural;
         begin
            if S.DTab (D).D_Size not in 1 | 2 | 4 | 8 then
               Error := Bad_Layout;
               return;
            end if;
            --  Filters are a chunked-dataset property; a filter on a
            --  contiguous request is a caller error, never guessed.
            if S.DTab (D).Chunk_Filter /= Filter_None
              and then S.DTab (D).Chunk_Rank = 0
            then
               Error := Bad_Layout;
               return;
            end if;
            if S.DTab (D).Chunk_Level > 9 then
               Error := Bad_Layout;
               return;
            end if;
            if S.DTab (D).Chunk_Rank = 0 then
               Lens := 24;
               S.ChunkN (D) := 0;
               S.ChunkB (D) := 0;
            else
               declare
                  CE : Unsigned_64 := 1;
                  NC : Unsigned_64 := 1;
               begin
                  for K in 1 .. S.DTab (D).Rank loop
                     declare
                        CD : constant Unsigned_64 :=
                          S.DTab (D).Chunk_Dims (K);
                        DM : constant Unsigned_64 := S.DTab (D).Dims (K);
                     begin
                        if CD = 0 or else CD > DM
                          or else DM > Unsigned_64'Last - CD + 1
                        then
                           Error := Bad_Layout;
                           return;
                        end if;
                        if CE > Unsigned_64'Last / CD then
                           Error := Unsupported;
                           return;
                        end if;
                        CE := CE * CD;
                        declare
                           G : constant Unsigned_64 :=
                             (DM + CD - 1) / CD;
                        begin
                           if G = 0
                             or else NC > Unsigned_64 (Max_Chunks) / G
                           then
                              Error := Unsupported;
                              return;
                           end if;
                           NC := NC * G;
                        end;
                     end;
                  end loop;
                  if CE > Unsigned_64'Last
                    / Unsigned_64 (S.DTab (D).D_Size)
                  then
                     Error := Unsupported;
                     return;
                  end if;
                  declare
                     CB : constant Unsigned_64 :=
                       CE * Unsigned_64 (S.DTab (D).D_Size);
                  begin
                     if CB = 0
                       or else CB > Unsigned_64 (Max_Read_Chunk)
                       or else NC not in 1 .. Unsigned_64 (Max_Chunks)
                     then
                        Error := Unsupported;
                        return;
                     end if;
                     S.ChunkN (D) := Natural (NC);
                     S.ChunkB (D) := Natural (CB);
                  end;
                  Lens := Pad8 (15 + 4 * S.DTab (D).Rank);
               end;
            end if;
            Hn := 16 + (8 + Ds) + (8 + Ts) + (8 + Lens)
              + Filter_Message_Size (S.DTab (D).Chunk_Filter);
            if Hn > 4_096 then
               Error := Unsupported;
               return;
            end if;
            S.HdrN (D) := Hn;
         end;
      end loop;
      Ok := True;
      Error := None;
   end Size_Multi_Objects;

   --  Assign every address: group headers, B-trees, SNODs, heaps,
   --  dataset headers, then back-to-back values.
   --  Resolve every requested attribute to a target object, reject
   --  duplicates and over-cap sets, and grow each object's header
   --  size by its attribute messages. Creation-time placement only;
   --  there is no free-space or append path yet.
   procedure Place_Multi_Attrs
     (S       : in out Multi_Plan_State;
      N_Attrs : Natural;
      Attrs   : Attr_In_Array;
      Ok      : out Boolean;
      Error   : out Error_Kind)
   with
     Pre => N_Attrs <= Max_Write_Attrs;

   procedure Place_Multi_Attrs
     (S       : in out Multi_Plan_State;
      N_Attrs : Natural;
      Attrs   : Attr_In_Array;
      Ok      : out Boolean;
      Error   : out Error_Kind)
   is
      GI  : Natural;
      DI  : Natural;
   begin
      Ok := False;
      Error := Bad_Layout;
      for G in 1 .. Max_Write_Groups loop
         S.AGCount (G) := 0;
         S.AGIdx (G) := [others => 0];
      end loop;
      for D in 1 .. Max_Write_Datasets loop
         S.ADCount (D) := 0;
         S.ADIdx (D) := [others => 0];
      end loop;

      for A in 1 .. N_Attrs loop
         declare
            Attr : Attr_In renames Attrs (A);
         begin
            if Attr.Name_Len not in 1 .. Max_Write_Attr_Name - 1
              or else Attr.Target_Len > Max_Write_Path
              or else Attr.Data_Len /= Attr.D_Size
              or else Attr.D_Size not in 1 .. Max_Write_Attr_Data
            then
               return;
            end if;
            for B in 1 .. Attr.Name_Len loop
               if Attr.Name (B) = 0 then
                  return;
               end if;
            end loop;
            for B in 1 .. Attr.Target_Len loop
               if Attr.Target (B) = 0 then
                  return;
               end if;
            end loop;
            Error := Unsupported;
            if Attr.D_Class = Class_Floating then
               if Attr.D_Size not in 4 | 8
                 or else Attr.D_Flags /= Order_Float_LE
               then
                  return;
               end if;
            elsif Attr.D_Class = Class_Fixed_Point then
               if Attr.D_Size not in 1 | 2 | 4 | 8
                 or else (Attr.D_Flags /= Order_Signed_LE
                          and then Attr.D_Flags /= Order_Unsigned_LE)
               then
                  return;
               end if;
            else
               return;
            end if;
            if Attribute_Message_Size (Attr) > Max_Write_Attr_Msg then
               return;
            end if;

            Error := Bad_Layout;
            GI := 0;
            DI := 0;
            if Attr.Target_Len = 0 then
               --  Root is group 1 after the name-order sort.
               GI := 1;
            else
               for K in 1 .. S.NG loop
                  if Path_Equal (S.GTab (K).Text, S.GTab (K).Len,
                                 Attr.Target, Attr.Target_Len)
                  then
                     GI := K;
                  end if;
               end loop;
               if GI = 0 then
                  for K in 1 .. S.Num_D loop
                     if Path_Equal (S.DTab (K).Path,
                                    S.DTab (K).Path_Len,
                                    Attr.Target, Attr.Target_Len)
                     then
                        DI := K;
                     end if;
                  end loop;
               end if;
               if GI = 0 and then DI = 0 then
                  return;
               end if;
            end if;

            if GI /= 0 then
               if GI not in 1 .. S.NG then
                  return;
               end if;
               for C in 1 .. S.AGCount (GI) loop
                  if S.AGIdx (GI) (C) not in 1 .. Max_Write_Attrs then
                     return;
                  end if;
                  if Same_Name (Attrs (S.AGIdx (GI) (C)), Attr) then
                     return;
                  end if;
               end loop;
               if S.AGCount (GI) = Max_Attrs_Per_Object then
                  Error := Unsupported;
                  return;
               end if;
               S.AGCount (GI) := S.AGCount (GI) + 1;
               S.AGIdx (GI) (S.AGCount (GI)) := A;
            else
               if DI not in 1 .. S.Num_D then
                  return;
               end if;
               for C in 1 .. S.ADCount (DI) loop
                  if S.ADIdx (DI) (C) not in 1 .. Max_Write_Attrs then
                     return;
                  end if;
                  if Same_Name (Attrs (S.ADIdx (DI) (C)), Attr) then
                     return;
                  end if;
               end loop;
               if S.ADCount (DI) = Max_Attrs_Per_Object then
                  Error := Unsupported;
                  return;
               end if;
               S.ADCount (DI) := S.ADCount (DI) + 1;
               S.ADIdx (DI) (S.ADCount (DI)) := A;
            end if;
         end;
      end loop;
      Ok := True;
      Error := None;
   end Place_Multi_Attrs;


   --  Final header and dense-region sizes. Attribute collection no
   --  longer grows headers incrementally: inline messages and dense
   --  ainfo messages are alternative shapes, so the size is chosen
   --  once the whole set is known.
   --  Header and dense-region sizing is split into five phases so no
   --  single verification context carries every group and dataset
   --  branch at once (the same reason the planner itself is split).
   procedure Size_Group_Headers
     (S     : in out Multi_Plan_State;
      Attrs : Attr_In_Array;
      Ok    : out Boolean;
      Error : out Error_Kind)
   is
      H    : Natural;
      Need : Natural;
   begin
      Ok := False;
      Error := Bad_Layout;
      for G in 1 .. S.NG loop
         H := 40;
         if Group_New_Style (S.Cnt (G), S.AGCount (G)) then
            H := 42;
            if S.Cnt (G) <= Snod_Links then
               for C in 1 .. S.Cnt (G) loop
                  Need := 4 + Link_Body_Size (S.CNamL (G) (C));
                  if H > Max_Write_Header
                    or else Need > Max_Write_Header - H
                  then
                     Error := Unsupported;
                     return;
                  end if;
                  H := H + Need;
               end loop;
            end if;
            if S.AGCount (G) > Max_Inline_Attrs then
               if H > Max_Write_Header - 22 then
                  Error := Unsupported;
                  return;
               end if;
               H := H + 22;
            else
               for C in 1 .. S.AGCount (G) loop
                  if S.AGIdx (G) (C) not in 1 .. Max_Write_Attrs then
                     return;
                  end if;
                  Need := 4 + Attribute_Message_Size
                    (Attrs (S.AGIdx (G) (C)));
                  if H > Max_Write_Header
                    or else Need > Max_Write_Header - H
                  then
                     Error := Unsupported;
                     return;
                  end if;
                  H := H + Need;
               end loop;
            end if;
            if H > 4_096 then
               Error := Unsupported;
               return;
            end if;
            S.GrpHdrN (G) := H;
         else
            for C in 1 .. S.AGCount (G) loop
               if S.AGIdx (G) (C) not in 1 .. Max_Write_Attrs then
                  return;
               end if;
               Need := Attribute_Message_Size (Attrs (S.AGIdx (G) (C)));
               if H > 4_096 or else Need > 4_096 - H then
                  Error := Unsupported;
                  return;
               end if;
               H := H + Need;
            end loop;
            S.GrpHdrN (G) := H;
         end if;
      end loop;
      Ok := True;
      Error := None;
   end Size_Group_Headers;

   procedure Size_Group_Link_Regions
     (S     : in out Multi_Plan_State;
      Ok    : out Boolean;
      Error : out Error_Kind)
   is
      Need  : Natural;
      Total : Natural;
   begin
      Ok := False;
      Error := Bad_Layout;
      for G in 1 .. S.NG loop
         if S.Cnt (G) > Snod_Links then
            Total := 0;
            for C in 1 .. S.Cnt (G) loop
               Need := Link_Body_Size (S.CNamL (G) (C));
               if Need > Dense_Write.Max_Block_Bytes - Total then
                  Error := Unsupported;
                  return;
               end if;
               Total := Total + Need;
            end loop;
            if Total > Dense_Write.Max_Block_Bytes
              - Dense_Write.Direct_Header_Bytes (Dense_Write.Link_Off_W)
            then
               Error := Unsupported;
               return;
            end if;
            S.LBlkG (G) := Dense_Write.Heap_Block_Bytes
              (Dense_Write.Link_Off_W, Total);
            S.LNodG (G) := Dense_Write.Node_Bytes
              (S.Cnt (G), Dense_Write.Link_Rec_Bytes);
            if S.LBlkG (G)
              < Total + Dense_Write.Direct_Header_Bytes
                (Dense_Write.Link_Off_W)
            then
               Error := Unsupported;
               return;
            end if;
         else
            S.LBlkG (G) := 0;
            S.LNodG (G) := 0;
         end if;
      end loop;
      Ok := True;
      Error := None;
   end Size_Group_Link_Regions;

   procedure Size_Group_Attr_Regions
     (S     : in out Multi_Plan_State;
      Attrs : Attr_In_Array;
      Ok    : out Boolean;
      Error : out Error_Kind)
   is
      Need  : Natural;
      Total : Natural;
   begin
      Ok := False;
      Error := Bad_Layout;
      for G in 1 .. S.NG loop
         if S.AGCount (G) > Max_Inline_Attrs then
            Total := 0;
            for C in 1 .. S.AGCount (G) loop
               if S.AGIdx (G) (C) not in 1 .. Max_Write_Attrs then
                  return;
               end if;
               if Attrs (S.AGIdx (G) (C)).Name_Len > Max_Write_Attr_Name
                 or else Attrs (S.AGIdx (G) (C)).Data_Len
                   > Max_Write_Attr_Data
                 or else Attrs (S.AGIdx (G) (C)).D_Class
                   not in Class_Fixed_Point | Class_Floating
               then
                  Error := Bad_Layout;
                  return;
               end if;
               Need := Attr_Body_Size (Attrs (S.AGIdx (G) (C)));
               if Need > Dense_Write.Max_Block_Bytes - Total then
                  Error := Unsupported;
                  return;
               end if;
               Total := Total + Need;
            end loop;
            if Total > Dense_Write.Max_Block_Bytes
              - Dense_Write.Direct_Header_Bytes (Dense_Write.Attr_Off_W)
            then
               Error := Unsupported;
               return;
            end if;
            S.ABlkG (G) := Dense_Write.Heap_Block_Bytes
              (Dense_Write.Attr_Off_W, Total);
            S.ANodG (G) := Dense_Write.Node_Bytes
              (S.AGCount (G), Dense_Write.Attr_Rec_Bytes);
            if S.ABlkG (G)
              < Total + Dense_Write.Direct_Header_Bytes
                (Dense_Write.Attr_Off_W)
            then
               Error := Unsupported;
               return;
            end if;
         else
            S.ABlkG (G) := 0;
            S.ANodG (G) := 0;
         end if;
      end loop;
      Ok := True;
      Error := None;
   end Size_Group_Attr_Regions;

   procedure Size_Dataset_Headers
     (S     : in out Multi_Plan_State;
      Attrs : Attr_In_Array;
      Ok    : out Boolean;
      Error : out Error_Kind)
   is
      H     : Natural;
      Need  : Natural;
      Ds    : Natural;
      Ts    : Natural;
      Lens  : Natural;
      F2    : Natural;
   begin
      Ok := False;
      Error := Bad_Layout;
      for D in 1 .. S.Num_D loop
         if S.DTab (D).Rank not in 1 .. Max_Dims then
            return;
         end if;
         Ds := 8 + S.DTab (D).Rank * 8;
         Ts := (if S.DTab (D).D_Class = Class_Floating then 24 else 16);
         Lens :=
           (if S.DTab (D).Chunk_Rank /= 0
            then Pad8 (15 + 4 * S.DTab (D).Rank) else 24);
         F2 :=
           (if S.DTab (D).Chunk_Filter = Filter_None then 0
            else Filter_Message_Size (S.DTab (D).Chunk_Filter) - 4);

         if Dataset_New_Style (S.ADCount (D)) then
            H := 10 + (4 + Ds) + (4 + Ts) + (4 + Lens) + F2 + 22 + 4;
         else
            H := 16 + (8 + Ds) + (8 + Ts) + (8 + Lens)
              + Filter_Message_Size (S.DTab (D).Chunk_Filter);
            for C in 1 .. S.ADCount (D) loop
               if S.ADIdx (D) (C) not in 1 .. Max_Write_Attrs then
                  return;
               end if;
               Need := Attribute_Message_Size
                 (Attrs (S.ADIdx (D) (C)));
               if H > 4_096 or else Need > 4_096 - H then
                  Error := Unsupported;
                  return;
               end if;
               H := H + Need;
            end loop;
         end if;
         if H > 4_096 then
            Error := Unsupported;
            return;
         end if;
         S.HdrN (D) := H;
      end loop;
      Ok := True;
      Error := None;
   end Size_Dataset_Headers;

   procedure Size_Dataset_Attr_Regions
     (S     : in out Multi_Plan_State;
      Attrs : Attr_In_Array;
      Ok    : out Boolean;
      Error : out Error_Kind)
   is
      Need  : Natural;
      Total : Natural;
   begin
      Ok := False;
      Error := Bad_Layout;
      for D in 1 .. S.Num_D loop
         if Dataset_New_Style (S.ADCount (D)) then
            Total := 0;
            for C in 1 .. S.ADCount (D) loop
               if S.ADIdx (D) (C) not in 1 .. Max_Write_Attrs then
                  return;
               end if;
               if Attrs (S.ADIdx (D) (C)).Name_Len > Max_Write_Attr_Name
                 or else Attrs (S.ADIdx (D) (C)).Data_Len
                   > Max_Write_Attr_Data
                 or else Attrs (S.ADIdx (D) (C)).D_Class
                   not in Class_Fixed_Point | Class_Floating
               then
                  Error := Bad_Layout;
                  return;
               end if;
               Need := Attr_Body_Size (Attrs (S.ADIdx (D) (C)));
               if Need > Dense_Write.Max_Block_Bytes - Total then
                  Error := Unsupported;
                  return;
               end if;
               Total := Total + Need;
            end loop;
            if Total > Dense_Write.Max_Block_Bytes
              - Dense_Write.Direct_Header_Bytes (Dense_Write.Attr_Off_W)
            then
               Error := Unsupported;
               return;
            end if;
            S.ABlkD (D) := Dense_Write.Heap_Block_Bytes
              (Dense_Write.Attr_Off_W, Total);
            S.ANodD (D) := Dense_Write.Node_Bytes
              (S.ADCount (D), Dense_Write.Attr_Rec_Bytes);
            if S.ABlkD (D)
              < Total + Dense_Write.Direct_Header_Bytes
                (Dense_Write.Attr_Off_W)
            then
               Error := Unsupported;
               return;
            end if;
         else
            S.ABlkD (D) := 0;
            S.ANodD (D) := 0;
         end if;
      end loop;
      Ok := True;
      Error := None;
   end Size_Dataset_Attr_Regions;

   procedure Size_Object_Headers
     (S     : in out Multi_Plan_State;
      Attrs : Attr_In_Array;
      Ok    : out Boolean;
      Error : out Error_Kind)
   is
   begin
      Size_Group_Headers (S, Attrs, Ok, Error);
      if not Ok then
         return;
      end if;
      Size_Group_Link_Regions (S, Ok, Error);
      if not Ok then
         return;
      end if;
      Size_Group_Attr_Regions (S, Attrs, Ok, Error);
      if not Ok then
         return;
      end if;
      Size_Dataset_Headers (S, Attrs, Ok, Error);
      if not Ok then
         return;
      end if;
      Size_Dataset_Attr_Regions (S, Attrs, Ok, Error);
   end Size_Object_Headers;


   --  Place one dense region (FRHP, direct block, BTHD, leaf) and
   --  record its addresses. Sizes were fixed by Size_Object_Headers.
   procedure Place_Dense_Region
     (Cur        : in out Unsigned_64;
      Region     : out Dense_Region;
      Block_Size : Natural;
      Node_Size  : Natural;
      Ok         : out Boolean)
   is
      Heap  : File_Offset;
      Block : File_Offset;
      Btree : File_Offset;
      Node  : File_Offset;
   begin
      Ok := False;
      Region :=
        (Present => False, Heap_Addr => 0, Block_Addr => 0,
         Block_Size => 0, Btree_Addr => 0, Node_Addr => 0,
         Node_Size => 0);
      if Block_Size = 0 or else Node_Size = 0 then
         return;
      end if;
      if Cur > Unsigned_64'Last - Unsigned_64 (Dense_Write.Heap_Header_Bytes)
      then
         return;
      end if;
      Heap := Cur;
      Cur := Cur + Unsigned_64 (Dense_Write.Heap_Header_Bytes);
      if Cur > Unsigned_64'Last - Unsigned_64 (Block_Size) then
         return;
      end if;
      Block := Cur;
      Cur := Cur + Unsigned_64 (Block_Size);
      if Cur > Unsigned_64'Last - Unsigned_64 (Dense_Write.Btree_Header_Bytes)
      then
         return;
      end if;
      Btree := Cur;
      Cur := Cur + Unsigned_64 (Dense_Write.Btree_Header_Bytes);
      if Cur > Unsigned_64'Last - Unsigned_64 (Node_Size) then
         return;
      end if;
      Node := Cur;
      Cur := Cur + Unsigned_64 (Node_Size);
      Region :=
        (Present    => True,
         Heap_Addr  => Heap,
         Block_Addr => Block,
         Block_Size => Block_Size,
         Btree_Addr => Btree,
         Node_Addr  => Node,
         Node_Size  => Node_Size);
      Ok := True;
   end Place_Dense_Region;

   procedure Place_Group_Header
     (S   : in out Multi_Plan_State;
      G   : Natural;
      Cur : in out Unsigned_64;
      Ok  : out Boolean)
   is
      Empty : constant Dense_Region :=
        (Present => False, Heap_Addr => 0, Block_Addr => 0,
         Block_Size => 0, Btree_Addr => 0, Node_Addr => 0,
         Node_Size => 0);
   begin
      Ok := False;
      if G not in 1 .. S.NG then
         return;
      end if;
      S.Layout.Groups (G).Header_Addr := Cur;
      if Cur > Unsigned_64'Last - Unsigned_64 (S.GrpHdrN (G)) then
         return;
      end if;
      Cur := Cur + Unsigned_64 (S.GrpHdrN (G));
      S.Layout.Groups (G).N_Links := S.Cnt (G);
      S.Layout.Groups (G).N_Attrs := S.AGCount (G);
      S.Layout.Groups (G).Attr_Idx := S.AGIdx (G);
      S.Layout.Groups (G).New_Style :=
        Group_New_Style (S.Cnt (G), S.AGCount (G));
      S.Layout.Groups (G).Link_Region := Empty;
      S.Layout.Groups (G).Attr_Region := Empty;

      if S.Layout.Groups (G).New_Style then
         S.Layout.Groups (G).Btree_Addr := 0;
         S.Layout.Groups (G).Snod_Addr := 0;
         S.Layout.Groups (G).Heap_Addr := 0;
         S.Layout.Groups (G).Heap_Seg := 0;
         S.Layout.Groups (G).Heap_Seg_Len := 0;
      else
         S.Layout.Groups (G).Btree_Addr := Cur;
         if Cur > Unsigned_64'Last - Unsigned_64 (Btree_1_Size) then
            return;
         end if;
         Cur := Cur + Unsigned_64 (Btree_1_Size);
         S.Layout.Groups (G).Snod_Addr := Cur;
         if Cur > Unsigned_64'Last - Unsigned_64 (Snod_1_Size) then
            return;
         end if;
         Cur := Cur + Unsigned_64 (Snod_1_Size);
         S.Layout.Groups (G).Heap_Addr := Cur;
         if Cur > Unsigned_64'Last - 32 then
            return;
         end if;
         Cur := Cur + 32;
         S.Layout.Groups (G).Heap_Seg := Cur;
         S.Layout.Groups (G).Heap_Seg_Len := S.SegL (G);
         if Cur > Unsigned_64'Last - Unsigned_64 (S.SegL (G)) then
            return;
         end if;
         Cur := Cur + Unsigned_64 (S.SegL (G));
      end if;

      if S.Cnt (G) > Snod_Links then
         Place_Dense_Region
           (Cur, S.Layout.Groups (G).Link_Region,
            S.LBlkG (G), S.LNodG (G), Ok);
         if not Ok then
            return;
         end if;
      end if;
      if S.AGCount (G) > Max_Inline_Attrs then
         Place_Dense_Region
           (Cur, S.Layout.Groups (G).Attr_Region,
            S.ABlkG (G), S.ANodG (G), Ok);
         if not Ok then
            return;
         end if;
      end if;
      Ok := True;
   end Place_Group_Header;

   procedure Place_Dataset_Header
     (S        : in out Multi_Plan_State;
      D        : Natural;
      Cur      : in out Unsigned_64;
      Streamed : Boolean;
      Ok       : out Boolean)
   is
      Empty : constant Dense_Region :=
        (Present => False, Heap_Addr => 0, Block_Addr => 0,
         Block_Size => 0, Btree_Addr => 0, Node_Addr => 0,
         Node_Size => 0);
   begin
      Ok := False;
      if D not in 1 .. S.Num_D then
         return;
      end if;
      S.Layout.Datasets (D).Path_Len := S.DTab (D).Path_Len;
      S.Layout.Datasets (D).Path := S.DTab (D).Path;
      S.Layout.Datasets (D).Rank := S.DTab (D).Rank;
      S.Layout.Datasets (D).Dims := S.DTab (D).Dims;
      S.Layout.Datasets (D).Header_Addr := Cur;
      S.Layout.Datasets (D).Header_Size := S.HdrN (D);
      if Cur > Unsigned_64'Last - Unsigned_64 (S.HdrN (D)) then
         return;
      end if;
      Cur := Cur + Unsigned_64 (S.HdrN (D));
      S.Layout.Datasets (D).Data_Size := S.DTab (D).Data_Len;
      S.Layout.Datasets (D).Is_Chunked := S.DTab (D).Chunk_Rank /= 0;
      S.Layout.Datasets (D).Chunk_Rank := S.DTab (D).Chunk_Rank;
      S.Layout.Datasets (D).Chunk_Dims := S.DTab (D).Chunk_Dims;
      S.Layout.Datasets (D).Chunk_Count := S.ChunkN (D);
      if Streamed then
         S.Layout.Datasets (D).Chunk_First := 0;
      else
         S.Layout.Datasets (D).Chunk_First := S.DTab (D).Chunk_First;
      end if;
      S.Layout.Datasets (D).Chunk_Bytes := S.ChunkB (D);
      S.Layout.Datasets (D).Chunk_Filter := S.DTab (D).Chunk_Filter;
      S.Layout.Datasets (D).Chunk_Level := S.DTab (D).Chunk_Level;
      S.Layout.Datasets (D).Elem_Size := S.DTab (D).D_Size;
      S.Layout.Datasets (D).Chunk_Tree_Addr := 0;
      S.Layout.Datasets (D).Chunk_Tree_Nodes := 0;
      S.Layout.Datasets (D).Chunk_Btree_Addr := 0;
      S.Layout.Datasets (D).N_Attrs := S.ADCount (D);
      S.Layout.Datasets (D).Attr_Idx := S.ADIdx (D);
      S.Layout.Datasets (D).New_Style :=
        Dataset_New_Style (S.ADCount (D));
      S.Layout.Datasets (D).Attr_Region := Empty;
      if S.Layout.Datasets (D).New_Style then
         Place_Dense_Region
           (Cur, S.Layout.Datasets (D).Attr_Region,
            S.ABlkD (D), S.ANodD (D), Ok);
         if not Ok then
            return;
         end if;
      end if;
      Ok := True;
   end Place_Dataset_Header;

   procedure Assign_Multi_Addresses
     (S     : in out Multi_Plan_State;
      Ok    : out Boolean;
      Error : out Error_Kind);

   procedure Assign_Multi_Addresses
     (S     : in out Multi_Plan_State;
      Ok    : out Boolean;
      Error : out Error_Kind)
   is
      Cur : Unsigned_64 := 48;
   begin
      Ok := False;
      Error := Bad_Layout;
      for G in 1 .. S.NG loop
         Place_Group_Header (S, G, Cur, Ok);
         if not Ok then
            Error := Bad_Offset;
            return;
         end if;
      end loop;
      for D in 1 .. S.Num_D loop
         Place_Dataset_Header (S, D, Cur, False, Ok);
         if not Ok then
            Error := Bad_Offset;
            return;
         end if;
      end loop;
      --  The placement helpers set Ok while they succeed; reset it
      --  before the chunk and payload passes, whose error returns
      --  must not leave Ok True.
      Ok := False;
      --  Chunk B-tree blocks, after every dataset header and before
      --  the payloads. Leaves come first in the block; the layout
      --  message points at the root, the last node.
      for D in 1 .. S.Num_D loop
         if S.DTab (D).Chunk_Rank /= 0 then
            if S.DTab (D).Rank not in 1 .. Max_Dims
              or else S.ChunkN (D) not in 1 .. Max_Write_Chunks
              or else S.DTab (D).Chunk_First not in 1 .. Max_Write_Chunks
              or else S.DTab (D).Chunk_First + S.ChunkN (D) - 1
                > Max_Write_Chunks
            then
               Error := Bad_Layout;
               return;
            end if;
            declare
               Nodes : constant Natural := Chunk_Tree_Nodes (S.ChunkN (D));
               Node  : constant Natural :=
                 Chunk_Btree_Size (S.DTab (D).Rank);
            begin
               if Nodes not in 1 .. Max_Write_Tree_Nodes then
                  Error := Bad_Offset;
                  return;
               end if;
               declare
                  Bytes : constant Unsigned_64 :=
                    Unsigned_64 (Nodes) * Unsigned_64 (Node);
               begin
                  if Bytes > Unsigned_64 (Max_Write_Meta)
                    or else Cur > Unsigned_64'Last - Bytes
                  then
                     Error := Bad_Offset;
                     return;
                  end if;
                  S.Layout.Datasets (D).Chunk_Tree_Addr := Cur;
                  S.Layout.Datasets (D).Chunk_Tree_Nodes := Nodes;
                  S.Layout.Datasets (D).Chunk_Btree_Addr :=
                    Cur + Unsigned_64 (Nodes - 1) * Unsigned_64 (Node);
                  Cur := Cur + Bytes;
               end;
            end;
         end if;
      end loop;
      S.Layout.Meta_End := Cur;
      if S.Layout.Meta_End > Unsigned_64 (Max_Write_Meta) then
         Error := Unsupported;
         return;
      end if;
      for D in 1 .. S.Num_D loop
         S.Layout.Datasets (D).Data_Addr := Cur;
         if S.ChunkN (D) = 0 then
            if Cur > Unsigned_64'Last - S.DTab (D).Data_Len then
               Error := Bad_Offset;
               return;
            end if;
            Cur := Cur + S.DTab (D).Data_Len;
         else
            --  Payload addresses are prefix sums of stored sizes.
            --  Unfiltered and shuffle-only chunks store the logical
            --  size; deflate may expand, so the caller supplies the
            --  measured stored sizes.
            if S.DTab (D).Chunk_First not in 1 .. Max_Write_Chunks
              or else S.DTab (D).Chunk_First + S.ChunkN (D) - 1
                > Max_Write_Chunks
            then
               Error := Bad_Layout;
               return;
            end if;
            for E in 1 .. S.ChunkN (D) loop
               pragma Loop_Invariant (E in 1 .. Max_Write_Chunks);
               pragma Loop_Invariant
                 (S.DTab (D).Chunk_First + E - 1 <= Max_Write_Chunks);
               declare
                  St  : Natural;
                  Idx : constant Natural :=
                    S.DTab (D).Chunk_First + E - 1;
               begin
                  if S.DTab (D).Chunk_Filter = Filter_Deflate
                    or else S.DTab (D).Chunk_Filter = Filter_Shuffle_Deflate
                  then
                     St := S.Store (Idx);
                  else
                     St := S.ChunkB (D);
                  end if;
                  if St = 0 or else St > Max_Stored_Chunk then
                     Error := Bad_Layout;
                     return;
                  end if;
                  S.Layout.Chunk_Stored (Idx) := St;
                  S.Layout.Chunk_Addr (Idx) := Cur;
                  if Cur > Unsigned_64'Last - Unsigned_64 (St) then
                     Error := Bad_Offset;
                     return;
                  end if;
                  Cur := Cur + Unsigned_64 (St);
               end;
            end loop;
         end if;
      end loop;
      S.Layout.Eof_At := Cur;
      S.Layout.N_Groups := S.NG;
      S.Layout.N_Datasets := S.Num_D;
      Ok := True;
      Error := None;
   end Assign_Multi_Addresses;

   --  Fill links: heap offsets then child header addresses.
   procedure Fill_Multi_Links
     (S     : in out Multi_Plan_State;
      Ok    : out Boolean;
      Error : out Error_Kind);

   procedure Fill_Multi_Links
     (S     : in out Multi_Plan_State;
      Ok    : out Boolean;
      Error : out Error_Kind)
   is
   begin
      Ok := False;
      Error := Bad_Layout;
      for G in 1 .. S.NG loop
         --  Build the link array locally, then assign it to the
         --  layout in one update. Writing each component through
         --  Layout.Groups (G).Links (C) made every assignment update
         --  a nested 8 x 8 x 256-byte map and inflated the Why3
         --  formula to 33 MiB.
         declare
            LA  : Child_Array :=
              [others => (Name_Len => 0, Name => [others => 0],
                          Heap_Off => 0, Child_Addr => 0,
                          Is_Group => False, Has_Symbol_Table => False,
                          Child_Btree => 0, Child_Heap => 0)];
            Off : Unsigned_64 := 8;
         begin
            for C in 1 .. S.Cnt (G) loop
               LA (C).Name_Len := S.CNamL (G) (C);
               LA (C).Name := S.CNam (G) (C);
               LA (C).Heap_Off := Off;
               Off := Off + Unsigned_64 (Pad8 (S.CNamL (G) (C) + 1));
               LA (C).Is_Group := S.CIsG (G) (C);
               if S.CIsG (G) (C) then
                  --  Bounds re-checked: the index was stored as a
                  --  plain count and the table is smaller than the
                  --  state subtype's limit would suggest.
                  if S.CIdx (G) (C) not in 1 .. S.NG then
                     Error := Bad_Layout;
                     return;
                  end if;
                  LA (C).Child_Addr :=
                    S.Layout.Groups (S.CIdx (G) (C)).Header_Addr;
                  LA (C).Has_Symbol_Table :=
                    not S.Layout.Groups (S.CIdx (G) (C)).New_Style;
                  if LA (C).Has_Symbol_Table then
                     LA (C).Child_Btree :=
                       S.Layout.Groups (S.CIdx (G) (C)).Btree_Addr;
                     LA (C).Child_Heap :=
                       S.Layout.Groups (S.CIdx (G) (C)).Heap_Addr;
                  else
                     LA (C).Child_Btree := 0;
                     LA (C).Child_Heap := 0;
                  end if;
               else
                  if S.CIdx (G) (C) not in 1 .. S.Num_D then
                     Error := Bad_Layout;
                     return;
                  end if;
                  LA (C).Child_Addr :=
                    S.Layout.Datasets (S.CIdx (G) (C)).Header_Addr;
                  LA (C).Child_Btree := 0;
                  LA (C).Child_Heap := 0;
               end if;
            end loop;
            S.Layout.Groups (G).Links := LA;
         end;
      end loop;
      Ok := True;
      Error := None;
   end Fill_Multi_Links;

   procedure Plan_Multi_File
     (N_Groups    : Natural;
      Group_Paths : Group_In_Array;
      N_Datasets  : Natural;
      Datasets    : Dataset_In_Array;
      N_Attrs     : Natural;
      Attrs       : Attr_In_Array;
      Stored      : Chunk_Size_Array;
      Chunk_First : Chunk_First_Array;
      Layout      : out Multi_Layout;
      Error       : out Error_Kind)
   is
      pragma SPARK_Mode (Off);
      S  : Multi_Plan_State :=
        (GTab   => [others => (Len => 0, Text => [others => 0])],
         NG     => 1,
         LBlkG  => [others => 0],
         LNodG  => [others => 0],
         ABlkG  => [others => 0],
         ANodG  => [others => 0],
         ABlkD  => [others => 0],
         ANodD  => [others => 0],
         DTab   => [others =>
                      (Path_Len => 0, Path => [others => 0], Rank => 0,
                       Dims => [others => 0], D_Class => 0, D_Flags => 0,
                       D_Size => 0, Data_Len => 0,
                       Chunk_Rank => 0, Chunk_Dims => [others => 0],
                       Chunk_Filter => Filter_None,
                       Chunk_Level => 0, Chunk_First => 0)],
         Num_D  => 0,
         Cnt    => [others => 0],
         CNam   => [others => [others => [others => 0]]],
         CNamL  => [others => [others => 0]],
         CIsG   => [others => [others => False]],
         CIdx   => [others => [others => 0]],
         SegL   => [others => 0],
         HdrN   => [others => 0],
         ChunkN => [others => 0],
         ChunkB => [others => 0],
         Store  => Stored,
         GrpHdrN => [others => 0],
         AGIdx  => [others => [others => 0]],
         AGCount => [others => 0],
         ADIdx  => [others => [others => 0]],
         ADCount => [others => 0],
         Layout =>
           (N_Groups   => 0,
            Groups     => [others =>
                             (Header_Addr => 0, Btree_Addr => 0,
                              Snod_Addr => 0, Heap_Addr => 0,
                              Heap_Seg => 0, Heap_Seg_Len => 0,
                              N_Links => 0,
                              Links => [others =>
                                          (Name_Len => 0,
                                           Name => [others => 0],
                                           Heap_Off => 0,
                                           Child_Addr => 0,
                                           Is_Group => False,
                                           Has_Symbol_Table => False,
                                           Child_Btree => 0,
                                           Child_Heap => 0)],
                              N_Attrs => 0,
                              Attr_Idx => [others => 0],
                              New_Style => False,
                              Link_Region => (Present => False,
                                              Heap_Addr => 0,
                                              Block_Addr => 0,
                                              Block_Size => 0,
                                              Btree_Addr => 0,
                                              Node_Addr => 0,
                                              Node_Size => 0),
                              Attr_Region => (Present => False,
                                              Heap_Addr => 0,
                                              Block_Addr => 0,
                                              Block_Size => 0,
                                              Btree_Addr => 0,
                                              Node_Addr => 0,
                                              Node_Size => 0))],
            N_Datasets => 0,
            Datasets   => [others =>
                             (Path_Len => 0, Path => [others => 0],
                              Header_Addr => 0, Header_Size => 0,
                              Data_Addr => 0, Data_Size => 0,
                              Rank => 0, Dims => [others => 0],
                              Is_Chunked => False, Chunk_Rank => 0,
                              Chunk_Dims => [others => 0],
                              Chunk_Count => 0, Chunk_First => 0,
                              Chunk_Bytes => 0,
                              Chunk_Filter => Filter_None,
                              Chunk_Level => 0,
                              Elem_Size => 0,
                              Chunk_Tree_Addr => 0,
                              Chunk_Tree_Nodes => 0,
                              Chunk_Btree_Addr => 0,
                              N_Attrs => 0, Attr_Idx => [others => 0],
                              New_Style => False,
                              Attr_Region => (Present => False,
                                              Heap_Addr => 0,
                                              Block_Addr => 0,
                                              Block_Size => 0,
                                              Btree_Addr => 0,
                                              Node_Addr => 0,
                                              Node_Size => 0))],
            Chunk_Stored => [others => 0],
            Chunk_Addr => [others => 0],
            Eof_At     => 0,
            Meta_End   => 0,
            Header_End => 0,
            Payload_Start => 0));
      Ok : Boolean;
   begin
      Error := Bad_Layout;
      if N_Groups > Max_Write_Groups
        or else N_Datasets > Max_Write_Datasets
        or else N_Attrs > Max_Write_Attrs
      then
         Layout := S.Layout;
         Error := Unsupported;
         return;
      end if;
      if N_Groups = 0 and then N_Datasets = 0 then
         Layout := S.Layout;
         return;
      end if;
      pragma Assert (N_Groups <= Max_Write_Groups
                       and then N_Datasets <= Max_Write_Datasets);

      Validate_Multi_Inputs
        (N_Groups, Group_Paths, N_Datasets, Datasets, Ok, Error);
      if not Ok then
         Layout := S.Layout;
         return;
      end if;

      Build_Multi_Tables
        (N_Groups, Group_Paths, N_Datasets, Datasets, S, Ok, Error);
      if not Ok then
         Layout := S.Layout;
         return;
      end if;
      for I in 1 .. S.Num_D loop
         if I > N_Datasets then
            Error := Bad_Layout;
            Layout := S.Layout;
            return;
         end if;
         S.DTab (I).Chunk_First := Chunk_First (I);
      end loop;

      Sort_Multi_Tables (S);

      Build_Multi_Children (S, Ok, Error);
      if not Ok then
         Layout := S.Layout;
         return;
      end if;

      Size_Multi_Objects (S, Ok, Error);
      if not Ok then
         Layout := S.Layout;
         return;
      end if;

      Place_Multi_Attrs (S, N_Attrs, Attrs, Ok, Error);
      if not Ok then
         Layout := S.Layout;
         return;
      end if;

      Size_Object_Headers (S, Attrs, Ok, Error);
      if not Ok then
         Layout := S.Layout;
         return;
      end if;

      Assign_Multi_Addresses (S, Ok, Error);
      if not Ok then
         Layout := S.Layout;
         return;
      end if;

      Fill_Multi_Links (S, Ok, Error);
      Layout := S.Layout;
      if not Ok then
         return;
      end if;
      Error := None;
   end Plan_Multi_File;


   --  Streamed address pass: identical group/header layout, then one
   --  reserved chunk-tree region per chunked dataset. Payload
   --  addresses are left zero because the write pass assigns them as
   --  chunks are emitted; Header_End is the buffered image, Meta_End
   --  and Payload_Start are the first payload byte.
   procedure Assign_Multi_Addresses_Streamed
     (S     : in out Multi_Plan_State;
      Ok    : out Boolean;
      Error : out Error_Kind)
   is
      Cur : Unsigned_64 := 48;
   begin
      Ok := False;
      Error := Bad_Layout;
      for G in 1 .. S.NG loop
         Place_Group_Header (S, G, Cur, Ok);
         if not Ok then
            Error := Bad_Offset;
            return;
         end if;
      end loop;
      for D in 1 .. S.Num_D loop
         Place_Dataset_Header (S, D, Cur, True, Ok);
         if not Ok then
            Error := Bad_Offset;
            return;
         end if;
      end loop;

      Ok := False;
      S.Layout.Header_End := Cur;
      if S.Layout.Header_End > Unsigned_64 (Max_Write_Meta) then
         Error := Unsupported;
         return;
      end if;

      --  Reserve every chunk tree between the headers and the
      --  payloads. The node count is derived from the chunk count,
      --  so no whole-tree buffer is needed.
      for D in 1 .. S.Num_D loop
         if S.DTab (D).Chunk_Rank /= 0 then
            if S.DTab (D).Rank not in 1 .. Max_Dims
              or else S.ChunkN (D) not in 1 .. Max_Stream_Chunks
            then
               Error := Bad_Layout;
               return;
            end if;
            declare
               Nodes : constant Natural := Chunk_Tree_Nodes (S.ChunkN (D));
               Node  : constant Natural :=
                 Chunk_Btree_Size (S.DTab (D).Rank);
            begin
               --  The largest accepted tree is 1,587,304 nodes; keeping
               --  that explicit makes the 64-bit product obligation
               --  immediate.
               if Nodes > 1_587_304 then
                  Error := Bad_Offset;
                  return;
               end if;
               declare
                  Bytes : constant Unsigned_64 :=
                    Unsigned_64 (Nodes) * Unsigned_64 (Node);
               begin
               if Cur > Unsigned_64'Last - Bytes then
                  Error := Bad_Offset;
                  return;
               end if;
               S.Layout.Datasets (D).Chunk_Tree_Addr := Cur;
               S.Layout.Datasets (D).Chunk_Tree_Nodes := Nodes;
               S.Layout.Datasets (D).Chunk_Btree_Addr :=
                 Cur + Unsigned_64 (Nodes - 1) * Unsigned_64 (Node);
               Cur := Cur + Bytes;
               end;
            end;
         end if;
      end loop;

      S.Layout.Meta_End := Cur;
      S.Layout.Payload_Start := Cur;
      S.Layout.Eof_At := 0;
      S.Layout.N_Groups := S.NG;
      S.Layout.N_Datasets := S.Num_D;
      Ok := True;
      Error := None;
   end Assign_Multi_Addresses_Streamed;

   procedure Plan_Multi_File_Streamed
     (N_Groups    : Natural;
      Group_Paths : Group_In_Array;
      N_Datasets  : Natural;
      Datasets    : Dataset_In_Array;
      N_Attrs     : Natural;
      Attrs       : Attr_In_Array;
      Layout      : out Multi_Layout;
      Error       : out Error_Kind)
   is
      pragma SPARK_Mode (Off);
      S  : Multi_Plan_State :=
        (GTab   => [others => (Len => 0, Text => [others => 0])],
         NG     => 1,
         LBlkG  => [others => 0],
         LNodG  => [others => 0],
         ABlkG  => [others => 0],
         ANodG  => [others => 0],
         ABlkD  => [others => 0],
         ANodD  => [others => 0],
         DTab   => [others =>
                      (Path_Len => 0, Path => [others => 0], Rank => 0,
                       Dims => [others => 0], D_Class => 0, D_Flags => 0,
                       D_Size => 0, Data_Len => 0,
                       Chunk_Rank => 0, Chunk_Dims => [others => 0],
                       Chunk_Filter => Filter_None,
                       Chunk_Level => 0, Chunk_First => 0)],
         Num_D  => 0,
         Cnt    => [others => 0],
         CNam   => [others => [others => [others => 0]]],
         CNamL  => [others => [others => 0]],
         CIsG   => [others => [others => False]],
         CIdx   => [others => [others => 0]],
         SegL   => [others => 0],
         HdrN   => [others => 0],
         ChunkN => [others => 0],
         ChunkB => [others => 0],
         Store  => [others => 0],
         GrpHdrN => [others => 0],
         AGIdx  => [others => [others => 0]],
         AGCount => [others => 0],
         ADIdx  => [others => [others => 0]],
         ADCount => [others => 0],
         Layout =>
           (N_Groups   => 0,
            Groups     => [others =>
                             (Header_Addr => 0, Btree_Addr => 0,
                              Snod_Addr => 0, Heap_Addr => 0,
                              Heap_Seg => 0, Heap_Seg_Len => 0,
                              N_Links => 0,
                              Links => [others =>
                                          (Name_Len => 0,
                                           Name => [others => 0],
                                           Heap_Off => 0,
                                           Child_Addr => 0,
                                           Is_Group => False,
                                           Has_Symbol_Table => False,
                                           Child_Btree => 0,
                                           Child_Heap => 0)],
                              N_Attrs => 0,
                              Attr_Idx => [others => 0],
                              New_Style => False,
                              Link_Region => (Present => False,
                                              Heap_Addr => 0,
                                              Block_Addr => 0,
                                              Block_Size => 0,
                                              Btree_Addr => 0,
                                              Node_Addr => 0,
                                              Node_Size => 0),
                              Attr_Region => (Present => False,
                                              Heap_Addr => 0,
                                              Block_Addr => 0,
                                              Block_Size => 0,
                                              Btree_Addr => 0,
                                              Node_Addr => 0,
                                              Node_Size => 0))],
            N_Datasets => 0,
            Datasets   => [others =>
                             (Path_Len => 0, Path => [others => 0],
                              Header_Addr => 0, Header_Size => 0,
                              Data_Addr => 0, Data_Size => 0,
                              Rank => 0, Dims => [others => 0],
                              Is_Chunked => False, Chunk_Rank => 0,
                              Chunk_Dims => [others => 0],
                              Chunk_Count => 0, Chunk_First => 0,
                              Chunk_Bytes => 0,
                              Chunk_Filter => Filter_None,
                              Chunk_Level => 0,
                              Elem_Size => 0,
                              Chunk_Tree_Addr => 0,
                              Chunk_Tree_Nodes => 0,
                              Chunk_Btree_Addr => 0,
                              N_Attrs => 0, Attr_Idx => [others => 0],
                              New_Style => False,
                              Attr_Region => (Present => False,
                                              Heap_Addr => 0,
                                              Block_Addr => 0,
                                              Block_Size => 0,
                                              Btree_Addr => 0,
                                              Node_Addr => 0,
                                              Node_Size => 0))],
            Chunk_Stored => [others => 0],
            Chunk_Addr => [others => 0],
            Eof_At     => 0,
            Meta_End   => 0,
            Header_End => 0,
            Payload_Start => 0));
      Ok : Boolean;
   begin
      Error := Bad_Layout;
      if N_Groups > Max_Write_Groups
        or else N_Datasets > Max_Write_Datasets
        or else N_Attrs > Max_Write_Attrs
      then
         Layout := S.Layout;
         Error := Unsupported;
         return;
      end if;
      if N_Groups = 0 and then N_Datasets = 0 then
         Layout := S.Layout;
         return;
      end if;

      Validate_Multi_Inputs
        (N_Groups, Group_Paths, N_Datasets, Datasets, Ok, Error,
         Max_Chunks => Max_Stream_Chunks);
      if not Ok then
         Layout := S.Layout;
         return;
      end if;

      Build_Multi_Tables
        (N_Groups, Group_Paths, N_Datasets, Datasets, S, Ok, Error);
      if not Ok then
         Layout := S.Layout;
         return;
      end if;

      Sort_Multi_Tables (S);

      Build_Multi_Children (S, Ok, Error);
      if not Ok then
         Layout := S.Layout;
         return;
      end if;

      Size_Multi_Objects (S, Ok, Error, Max_Chunks => Max_Stream_Chunks);
      if not Ok then
         Layout := S.Layout;
         return;
      end if;

      Place_Multi_Attrs (S, N_Attrs, Attrs, Ok, Error);
      if not Ok then
         Layout := S.Layout;
         return;
      end if;

      Size_Object_Headers (S, Attrs, Ok, Error);
      if not Ok then
         Layout := S.Layout;
         return;
      end if;

      Assign_Multi_Addresses_Streamed (S, Ok, Error);
      if not Ok then
         Layout := S.Layout;
         return;
      end if;

      Fill_Multi_Links (S, Ok, Error);
      Layout := S.Layout;
      if not Ok then
         return;
      end if;
      Error := None;
   end Plan_Multi_File_Streamed;

   procedure Encode_Snod_N
     (Buf      : in out Byte_Buffer;
      Last     : in out Natural;
      Links    : Child_Array;
      N_Links  : Natural;
      Error    : out Error_Kind)
   is
      Start : Natural;
   begin
      Error := No_Space;
      if N_Links not in 1 .. Snod_Links then
         Error := Bad_Layout;
         return;
      end if;
      if Snod_1_Size > Buf'Length
        or else Last > Buf'Last - Snod_1_Size
      then
         return;
      end if;
      if Last + 1 < Buf'First then
         Error := Bad_Offset;
         return;
      end if;
      null;
      Start := Last + 1;
      for I in 0 .. Snod_1_Size - 1 loop
         Buf (Buffer_Index (Start + I)) := 0;
      end loop;
      Buf (Buffer_Index (Start)) := 16#53#;
      Buf (Buffer_Index (Start + 1)) := 16#4E#;
      Buf (Buffer_Index (Start + 2)) := 16#4F#;
      Buf (Buffer_Index (Start + 3)) := 16#44#;
      Buf (Buffer_Index (Start + 4)) := 1;
      Put_U16_LE (Buf, Buffer_Index (Start + 6), Unsigned_16 (N_Links));
      for I in 1 .. Snod_Links loop
         exit when I > N_Links;
         Put_Offset_LE
           (Buf, Buffer_Index (Start + 8 + (I - 1) * 40),
            Links (I).Heap_Off, Write_Offset_Size);
         Put_Offset_LE
           (Buf, Buffer_Index (Start + 16 + (I - 1) * 40),
            Links (I).Child_Addr, Write_Offset_Size);
         if Links (I).Is_Group and then Links (I).Has_Symbol_Table then
            --  Entry base is Start+8+(I-1)*40: cache type at
            --  +16, B-tree at +24, heap at +32 (HDF5 group-link
            --  norm; dataset links and new-style groups stay cache
            --  type 0).
            Put_U32_LE
              (Buf, Buffer_Index (Start + 24 + (I - 1) * 40), 1);
            Put_Offset_LE
              (Buf, Buffer_Index (Start + 32 + (I - 1) * 40),
               Links (I).Child_Btree, Write_Offset_Size);
            Put_Offset_LE
              (Buf, Buffer_Index (Start + 40 + (I - 1) * 40),
               Links (I).Child_Heap, Write_Offset_Size);
         end if;
      end loop;
      Last := Start + Snod_1_Size - 1;
      Error := None;
   end Encode_Snod_N;

   procedure Encode_Heap_Multi
     (Buf      : in out Byte_Buffer;
      Last     : in out Natural;
      Links    : Child_Array;
      N_Links  : Natural;
      Seg_Addr : File_Offset;
      Seg_Len  : Natural;
      Error    : out Error_Kind)
   is
      Start  : Natural;
      Expect : Natural;
      Off    : Natural;
   begin
      Error := Bad_Layout;
      if N_Links not in 1 .. Snod_Links then
         return;
      end if;
      if Seg_Len not in 32 .. 4_096 then
         return;
      end if;
      for I in 1 .. Snod_Links loop
         exit when I > N_Links;
         if Links (I).Name_Len = 0
           or else Links (I).Name_Len > Max_Write_Path
         then
            return;
         end if;
         for B in 1 .. Links (I).Name_Len loop
            if Links (I).Name (B) = 0
              or else Links (I).Name (B)
                = Unsigned_8 (Character'Pos ('/'))
            then
               return;
            end if;
         end loop;
      end loop;
      Expect := 8 + 16;
      for I in 1 .. Snod_Links loop
         exit when I > N_Links;
         pragma Loop_Invariant (Expect in 24 .. 4_096);
         --  Re-checked here: the first validation loop ran in a
         --  separate statement sequence, so its facts are not in
         --  scope for the size arithmetic below.
         if Links (I).Name_Len not in 1 .. Max_Write_Path then
            Error := Bad_Layout;
            return;
         end if;
         Expect := Expect + Pad8 (Links (I).Name_Len + 1);
         if Expect > 4_096 then
            Error := Unsupported;
            return;
         end if;
      end loop;
      if Expect /= Seg_Len then
         return;
      end if;

      Error := No_Space;
      if 32 + Seg_Len > Buf'Length
        or else Last > Buf'Last - (32 + Seg_Len)
      then
         return;
      end if;
      if Last + 1 < Buf'First then
         Error := Bad_Offset;
         return;
      end if;
      Start := Last + 1;
      for I in 0 .. 32 + Seg_Len - 1 loop
         Buf (Buffer_Index (Start + I)) := 0;
      end loop;
      Buf (Buffer_Index (Start)) := 16#48#;
      Buf (Buffer_Index (Start + 1)) := 16#45#;
      Buf (Buffer_Index (Start + 2)) := 16#41#;
      Buf (Buffer_Index (Start + 3)) := 16#50#;
      Put_Offset_LE
        (Buf, Buffer_Index (Start + 8), Unsigned_64 (Seg_Len),
         Write_Length_Size);
      Put_Offset_LE
        (Buf, Buffer_Index (Start + 16), Unsigned_64 (Seg_Len - 16),
         Write_Length_Size);
      Put_Offset_LE
        (Buf, Buffer_Index (Start + 24), Seg_Addr, Write_Offset_Size);
      Off := 8;
      for I in 1 .. Snod_Links loop
         exit when I > N_Links;
         if Unsigned_64 (Off) /= Links (I).Heap_Off then
            Error := Bad_Layout;
            return;
         end if;
         --  Names never reach the trailing 16-byte free block, so
         --  the copy stays inside the segment and inside Buf.
         if Off > Seg_Len - 17 then
            Error := Bad_Layout;
            return;
         end if;
         if Links (I).Name_Len > Seg_Len - 16 - Off
           or else Links (I).Name_Len not in 1 .. Max_Write_Path
         then
            Error := Bad_Layout;
            return;
         end if;
         for B in 1 .. Links (I).Name_Len loop
            Buf (Buffer_Index (Start + 32 + Off + (B - 1))) :=
              Links (I).Name (B);
         end loop;
         Off := Off + Pad8 (Links (I).Name_Len + 1);
      end loop;
      Put_Offset_LE
        (Buf, Buffer_Index (Start + 32 + Seg_Len - 16), 1,
         Write_Length_Size);
      Put_Offset_LE
        (Buf, Buffer_Index (Start + 32 + Seg_Len - 8), 16,
         Write_Length_Size);
      Last := Start + 32 + Seg_Len - 1;
      Error := None;
   end Encode_Heap_Multi;

   --  ------------------------------------------------------------------
   --  Dense storage (v0.19.0): version-2 object headers, fractal heap
   --  links/attributes, and depth-0 v2 name B-trees.
   --  ------------------------------------------------------------------

   procedure Begin_Header_V2
     (Buf   : in out Byte_Buffer;
      Last  : in out Natural;
      Start : out Natural;
      Error : out Error_Kind)
   is
   begin
      Start := 0;
      Error := No_Space;
      if Last > Buf'Last - 10 then
         return;
      end if;
      if Last + 1 < Buf'First then
         Error := Bad_Offset;
         return;
      end if;
      Start := Last + 1;
      for I in 0 .. 9 loop
         Buf (Buffer_Index (Start + I)) := 0;
      end loop;
      Buf (Buffer_Index (Start)) := 16#4F#;
      Buf (Buffer_Index (Start + 1)) := 16#48#;
      Buf (Buffer_Index (Start + 2)) := 16#44#;
      Buf (Buffer_Index (Start + 3)) := 16#52#;
      Buf (Buffer_Index (Start + 4)) := 2;
      --  Chunk-0 size field is always four bytes (flags bits 0-1).
      Buf (Buffer_Index (Start + 5)) := 2;
      Last := Start + 9;
      Error := None;
   end Begin_Header_V2;

   procedure Emit_V2_Message
     (Buf      : in out Byte_Buffer;
      Last     : in out Natural;
      M_Type   : Unsigned_16;
      Image    : Byte_Buffer;
      Body_Len : Natural;
      Error    : out Error_Kind)
   is
      Start : Natural;
      Need  : Natural;
   begin
      Error := No_Space;
      if M_Type > 255
        or else Body_Len > Image'Length
        or else Body_Len > 65_535
      then
         return;
      end if;
      Need := 4 + Body_Len;
      if Last > Buf'Last - Need then
         return;
      end if;
      if Last + 1 < Buf'First then
         Error := Bad_Offset;
         return;
      end if;
      Start := Last + 1;
      Buf (Buffer_Index (Start)) := Unsigned_8 (M_Type);
      Put_U16_LE
        (Buf, Buffer_Index (Start + 1), Unsigned_16 (Body_Len));
      Buf (Buffer_Index (Start + 3)) := 0;
      for I in 1 .. Body_Len loop
         Buf (Buffer_Index (Start + 3 + I)) :=
           Image (Image'First + (I - 1));
      end loop;
      Last := Start + Need - 1;
      Error := None;
   end Emit_V2_Message;

   procedure Finish_Header_V2
     (Buf   : in out Byte_Buffer;
      Last  : in out Natural;
      Start : Natural;
      Error : out Error_Kind)
   is
      Size : Natural;
   begin
      Error := No_Space;
      if Start < Buf'First or else Last < Start + 9 then
         return;
      end if;
      Size := Last - (Start + 9);
      if Size > 65_535 or else Last > Buf'Last - 4 then
         return;
      end if;
      Put_U32_LE (Buf, Buffer_Index (Start + 6), Unsigned_32 (Size));
      declare
         Sum : constant Unsigned_32 :=
           Jenkins_Lookup3
             (Buf (Buffer_Index (Start) .. Buffer_Index (Last)));
      begin
         Put_U32_LE (Buf, Buffer_Index (Last + 1), Sum);
      end;
      Last := Last + 4;
      if Last - Start + 1 > Max_Write_Header then
         Error := Unsupported;
         return;
      end if;
      Error := None;
   end Finish_Header_V2;

   function Link_Body_Size (Name_Len : Natural) return Natural is
      W : constant Natural := (if Name_Len <= 255 then 1 else 2);
   begin
      return 2 + W + Name_Len + 8;
   end Link_Body_Size;

   function Attr_Body_Size (A : Attr_In) return Natural is
      Ts : constant Natural :=
        (if A.D_Class = Class_Floating then 24 else 16);
   begin
      return 9 + A.Name_Len + 1 + Ts + 4 + A.Data_Len;
   end Attr_Body_Size;

   procedure Encode_Link_Body
     (Image : out Byte_Buffer;
      Len   : out Natural;
      L     : Child_Link;
      Error : out Error_Kind)
   is
      pragma SPARK_Mode (Off);
      W    : constant Natural := (if L.Name_Len <= 255 then 1 else 2);
      Base : Natural;
   begin
      Image := [others => 0];
      Len := 0;
      Error := Bad_Layout;
      if L.Name_Len not in 1 .. 256 or else L.Name_Len = 0 then
         return;
      end if;
      if 2 + W + L.Name_Len + 8 > Image'Length then
         Error := No_Space;
         return;
      end if;
      for I in 1 .. 2 + W + L.Name_Len + 8 loop
         Image (Image'First + (I - 1)) := 0;
      end loop;
      Image (Image'First) := 1;
      Image (Image'First + 1) := 0;
      if W = 1 then
         Image (Image'First + 2) := Unsigned_8 (L.Name_Len);
      else
         Put_U16_LE
           (Image, Image'First + 2, Unsigned_16 (L.Name_Len));
      end if;
      for B in 1 .. L.Name_Len loop
         Image (Image'First + 2 + W + (B - 1)) := L.Name (B);
      end loop;
      Base := Image'First + 2 + W + L.Name_Len;
      Put_Offset_LE
        (Image, Buffer_Index (Base), Unsigned_64 (L.Child_Addr), 8);
      Len := 2 + W + L.Name_Len + 8;
      Error := None;
   end Encode_Link_Body;


   procedure Encode_Attr_Body
     (Image : out Byte_Buffer;
      Len   : out Natural;
      A     : Attr_In;
      Error : out Error_Kind)
   is
      pragma SPARK_Mode (Off);
      Ts : Natural;
      NS : constant Natural := A.Name_Len + 1;
      DS : constant Natural := 4;
      TL : Natural;
      SL : Natural;
      DL : Natural;
   begin
      Image := [others => 0];
      Len := 0;
      Error := Bad_Layout;
      if A.Name_Len not in 1 .. 255
        or else A.Data_Len /= A.D_Size
        or else A.D_Size not in 1 .. Max_Write_Attr_Data
      then
         return;
      end if;
      if A.D_Class = Class_Floating then
         if A.D_Size not in 4 | 8 or else A.D_Flags /= Order_Float_LE then
            return;
         end if;
         Ts := 24;
      elsif A.D_Class = Class_Fixed_Point then
         if A.D_Size not in 1 | 2 | 4 | 8
           or else (A.D_Flags /= Order_Signed_LE
                    and then A.D_Flags /= Order_Unsigned_LE)
         then
            return;
         end if;
         Ts := 16;
      else
         return;
      end if;
      for B in 1 .. A.Name_Len loop
         if A.Name (B) = 0 then
            return;
         end if;
      end loop;
      DL := 9 + NS + Ts + DS + A.D_Size;
      if DL > Max_Write_Attr_Msg or else DL > Image'Length then
         Error := No_Space;
         return;
      end if;
      for I in 1 .. DL loop
         Image (Image'First + (I - 1)) := 0;
      end loop;
      Image (Image'First) := 3;
      Image (Image'First + 1) := 0;
      Put_U16_LE (Image, Image'First + 2, Unsigned_16 (NS));
      Put_U16_LE (Image, Image'First + 4, Unsigned_16 (Ts));
      Put_U16_LE (Image, Image'First + 6, Unsigned_16 (DS));
      Image (Image'First + 8) := 0;
      for B in 1 .. A.Name_Len loop
         Image (Image'First + 8 + B) := A.Name (B);
      end loop;
      Image (Image'First + 8 + NS) := 0;
      TL := Image'First + 9 + NS;
      Image (Buffer_Index (TL)) := 16#10# or A.D_Class;
      Image (Buffer_Index (TL + 1)) := A.D_Flags;
      Put_U32_LE
        (Image, Buffer_Index (TL + 4), Unsigned_32 (A.D_Size));
      if A.D_Class = Class_Floating then
         Put_U16_LE
           (Image, Buffer_Index (TL + 2), Unsigned_16 (A.D_Size * 8 - 1));
         Put_U16_LE
           (Image, Buffer_Index (TL + 10), Unsigned_16 (A.D_Size * 8));
         if A.D_Size = 8 then
            Image (Buffer_Index (TL + 12)) := 52;
            Image (Buffer_Index (TL + 13)) := 11;
            Image (Buffer_Index (TL + 15)) := 52;
            Put_U32_LE (Image, Buffer_Index (TL + 16), 1023);
         else
            Image (Buffer_Index (TL + 12)) := 23;
            Image (Buffer_Index (TL + 13)) := 8;
            Image (Buffer_Index (TL + 15)) := 23;
            Put_U32_LE (Image, Buffer_Index (TL + 16), 127);
         end if;
      else
         Put_U16_LE
           (Image, Buffer_Index (TL + 10), Unsigned_16 (A.D_Size * 8));
      end if;
      SL := TL + Ts;
      Image (Buffer_Index (SL)) := 2;
      Image (Buffer_Index (SL + 1)) := 0;
      Image (Buffer_Index (SL + 2)) := 0;
      Image (Buffer_Index (SL + 3)) := 0;
      for B in 1 .. A.Data_Len loop
         Image (Buffer_Index (SL + DS + (B - 1))) := A.Data (B);
      end loop;
      Len := DL;
      Error := None;
   end Encode_Attr_Body;


   function Link_Block_Size
     (Links : Child_Array; N : Natural) return Natural
   is
      Total : Natural := 0;
   begin
      for I in 1 .. N loop
         if I > Max_Group_Links then
            return Dense_Write.Max_Block_Bytes;
         end if;
         if Links (I).Name_Len > Max_Write_Path then
            return Dense_Write.Max_Block_Bytes;
         end if;
         declare
            Need : constant Natural := Link_Body_Size (Links (I).Name_Len);
         begin
            if Need > Dense_Write.Max_Block_Bytes - Total then
               return Dense_Write.Max_Block_Bytes;
            end if;
            Total := Total + Need;
         end;
      end loop;
      return Dense_Write.Heap_Block_Bytes
        (Dense_Write.Link_Off_W, Total);
   end Link_Block_Size;

   function Link_Node_Size (N : Natural) return Natural is
     (Dense_Write.Node_Bytes (N, Dense_Write.Link_Rec_Bytes));

   function Attr_Block_Size
     (Attrs : Attr_In_Array; Idx : Attr_Index_Array; N : Natural)
      return Natural
   is
      Total : Natural := 0;
   begin
      for I in 1 .. N loop
         if I > Max_Attrs_Per_Object
           or else Idx (I) not in 1 .. Max_Write_Attrs
         then
            return Dense_Write.Max_Block_Bytes;
         end if;
         if Attrs (Idx (I)).Name_Len > Max_Write_Attr_Name
           or else Attrs (Idx (I)).Data_Len > Max_Write_Attr_Data
           or else Attrs (Idx (I)).D_Class
             not in Class_Fixed_Point | Class_Floating
         then
            return Dense_Write.Max_Block_Bytes;
         end if;
         declare
            Need : constant Natural :=
              Attr_Body_Size (Attrs (Idx (I)));
         begin
            if Need > Dense_Write.Max_Block_Bytes - Total then
               return Dense_Write.Max_Block_Bytes;
            end if;
            Total := Total + Need;
         end;
      end loop;
      return Dense_Write.Heap_Block_Bytes
        (Dense_Write.Attr_Off_W, Total);
   end Attr_Block_Size;

   function Attr_Node_Size (N : Natural) return Natural is
     (Dense_Write.Node_Bytes (N, Dense_Write.Attr_Rec_Bytes));

   procedure Encode_Group_Header_New
     (Buf          : in out Byte_Buffer;
      Last         : in out Natural;
      Links        : Child_Array;
      N_Links      : Natural;
      N_Attrs      : Natural;
      Attrs        : Attr_In_Array;
      Idx          : Attr_Index_Array;
      Link_Heap    : File_Offset;
      Link_Btree   : File_Offset;
      Link_Dense   : Boolean;
      Attr_Heap    : File_Offset;
      Attr_Btree   : File_Offset;
      Attr_Dense   : Boolean;
      Error        : out Error_Kind)
   is
      pragma SPARK_Mode (Off);
      Start : Natural;
      Image : Byte_Buffer (1 .. Max_Write_Attr_Msg) := [others => 0];
      Len   : Natural;
      E     : Error_Kind;
   begin
      Error := Bad_Layout;
      if N_Links > Max_Group_Links
        or else N_Attrs > Max_Attrs_Per_Object
      then
         return;
      end if;
      if N_Links > Snod_Links and then not Link_Dense then
         return;
      end if;
      if N_Attrs > Max_Inline_Attrs and then not Attr_Dense then
         return;
      end if;

      Begin_Header_V2 (Buf, Last, Start, E);
      if E /= None then
         Error := E;
         return;
      end if;

      Image (1) := 0;
      Image (2) := 0;
      Emit_V2_Message (Buf, Last, Msg_Group_Info, Image, 2, E);
      if E /= None then
         Error := E;
         return;
      end if;

      Image (1) := 0;
      Image (2) := 0;
      if Link_Dense then
         Put_Offset_LE
           (Image, 3, Unsigned_64 (Link_Heap), Write_Offset_Size);
         Put_Offset_LE
           (Image, 11, Unsigned_64 (Link_Btree), Write_Offset_Size);
      else
         Put_Offset_LE (Image, 3, Unsigned_64'Last, Write_Offset_Size);
         Put_Offset_LE (Image, 11, Unsigned_64'Last, Write_Offset_Size);
      end if;
      Emit_V2_Message (Buf, Last, Msg_Link_Info, Image, 18, E);
      if E /= None then
         Error := E;
         return;
      end if;

      if not Link_Dense then
         for C in 1 .. N_Links loop
            Encode_Link_Body (Image, Len, Links (C), E);
            if E /= None then
               Error := E;
               return;
            end if;
            Emit_V2_Message (Buf, Last, Msg_Link, Image, Len, E);
            if E /= None then
               Error := E;
               return;
            end if;
         end loop;
      end if;

      if Attr_Dense then
         Image (1) := 0;
         Image (2) := 0;
         Put_Offset_LE
           (Image, 3, Unsigned_64 (Attr_Heap), Write_Offset_Size);
         Put_Offset_LE
           (Image, 11, Unsigned_64 (Attr_Btree), Write_Offset_Size);
         Emit_V2_Message (Buf, Last, Msg_Attribute_Info, Image, 18, E);
         if E /= None then
            Error := E;
            return;
         end if;
      else
         for C in 1 .. N_Attrs loop
            if Idx (C) not in 1 .. Max_Write_Attrs then
               Error := Bad_Layout;
               return;
            end if;
            Encode_Attr_Body (Image, Len, Attrs (Idx (C)), E);
            if E /= None then
               Error := E;
               return;
            end if;
            Emit_V2_Message (Buf, Last, Msg_Attribute, Image, Len, E);
            if E /= None then
               Error := E;
               return;
            end if;
         end loop;
      end if;

      Finish_Header_V2 (Buf, Last, Start, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Error := None;
   end Encode_Group_Header_New;


   procedure Encode_Link_Region
     (Buf        : in out Byte_Buffer;
      Last       : in out Natural;
      Links      : Child_Array;
      N_Links    : Natural;
      Heap_Addr  : File_Offset;
      Block_Addr : File_Offset;
      Btree_Addr : File_Offset;
      Node_Addr  : File_Offset;
      Block_Size : Natural;
      Node_Size  : Natural;
      Error      : out Error_Kind)
   is
      pragma SPARK_Mode (Off);
      HB      : constant Natural :=
        Dense_Write.Direct_Header_Bytes (Dense_Write.Link_Off_W);
      Start   : Natural;
      Obj_Off : Natural;
      Total   : Natural := 0;
      Recs    : Dense_Write.Record_Array (1 .. N_Links) :=
        [others => (Hash => 0, Off => 0, Len => 0)];
      Image   : Byte_Buffer (1 .. Max_Write_Path + 16) := [others => 0];
      Name    : Byte_Buffer (1 .. Max_Write_Path) := [others => 0];
      Len     : Natural;
      E       : Error_Kind;
   begin
      Error := Bad_Layout;
      if N_Links not in 1 .. Max_Group_Links then
         return;
      end if;
      if Last > Buf'Last - (Dense_Write.Heap_Header_Bytes + Block_Size
                            + Dense_Write.Btree_Header_Bytes + Node_Size)
      then
         Error := No_Space;
         return;
      end if;
      if Last + 1 < Buf'First then
         Error := Bad_Offset;
         return;
      end if;

      for C in 1 .. N_Links loop
         Encode_Link_Body (Image, Len, Links (C), E);
         if E /= None then
            Error := E;
            return;
         end if;
         if Len > Block_Size - HB - Total then
            Error := Unsupported;
            return;
         end if;
         Total := Total + Len;
      end loop;

      Start := Last + 1;
      Dense_Write.Encode_Heap_Header
        (Buf, Start, Dense_Write.Link_Id_Len, Dense_Write.Link_Max_Bits,
         Block_Size, N_Links, Block_Size - HB - Total,
         Block_Addr, E);
      if E /= None then
         Error := E;
         return;
      end if;

      declare
         Block : constant Natural := Start + Dense_Write.Heap_Header_Bytes;
      begin
         for B in 0 .. Block_Size - 1 loop
            pragma Loop_Invariant (Block + B <= Block + Block_Size - 1);
            Buf (Buffer_Index (Block + B)) := 0;
         end loop;
         Dense_Write.Encode_Direct_Header
           (Buf, Block, Heap_Addr, Dense_Write.Link_Off_W, E);
         if E /= None then
            Error := E;
            return;
         end if;

         Obj_Off := HB;
         for C in 1 .. N_Links loop
            Encode_Link_Body (Image, Len, Links (C), E);
            if E /= None then
               Error := E;
               return;
            end if;
            for B in 1 .. Len loop
               Buf (Buffer_Index (Block + Obj_Off + B - 1)) :=
                 Image (B);
            end loop;
            for B in 1 .. Links (C).Name_Len loop
               Name (B) := Links (C).Name (B);
            end loop;
            Recs (C) :=
              (Hash => Jenkins_Lookup3 (Name (1 .. Links (C).Name_Len)),
               Off  => Obj_Off,
               Len  => Len);
            Obj_Off := Obj_Off + Len;
         end loop;

         Dense_Write.Seal_Direct_Block
           (Buf, Block, Block_Size, Dense_Write.Link_Off_W, E);
         if E /= None then
            Error := E;
            return;
         end if;
      end;

      declare
         Bt : constant Natural :=
           Start + Dense_Write.Heap_Header_Bytes + Block_Size;
      begin
         Dense_Write.Encode_Btree_Header
           (Buf, Bt, Dense_Write.Btree_Type_Link, Node_Size,
            Dense_Write.Link_Rec_Bytes, Node_Addr, N_Links, E);
         if E /= None then
            Error := E;
            return;
         end if;
         Dense_Write.Encode_Node
           (Buf, Bt + Dense_Write.Btree_Header_Bytes,
            Dense_Write.Btree_Type_Link, Node_Size, Recs, N_Links, E);
         if E /= None then
            Error := E;
            return;
         end if;
      end;

      Last := Start + Dense_Write.Heap_Header_Bytes + Block_Size
        + Dense_Write.Btree_Header_Bytes + Node_Size - 1;
      Error := None;
   end Encode_Link_Region;


   procedure Encode_Attr_Region
     (Buf        : in out Byte_Buffer;
      Last       : in out Natural;
      Attrs      : Attr_In_Array;
      Idx        : Attr_Index_Array;
      N_Attrs    : Natural;
      Heap_Addr  : File_Offset;
      Block_Addr : File_Offset;
      Btree_Addr : File_Offset;
      Node_Addr  : File_Offset;
      Block_Size : Natural;
      Node_Size  : Natural;
      Error      : out Error_Kind)
   is
      pragma SPARK_Mode (Off);
      HB      : constant Natural :=
        Dense_Write.Direct_Header_Bytes (Dense_Write.Attr_Off_W);
      Start   : Natural;
      Obj_Off : Natural;
      Total   : Natural := 0;
      Recs    : Dense_Write.Record_Array (1 .. N_Attrs) :=
        [others => (Hash => 0, Off => 0, Len => 0)];
      Image   : Byte_Buffer (1 .. Max_Write_Attr_Msg) := [others => 0];
      Name    : Byte_Buffer (1 .. Max_Write_Attr_Name) := [others => 0];
      Len     : Natural;
      E       : Error_Kind;
   begin
      Error := Bad_Layout;
      if N_Attrs not in 1 .. Max_Attrs_Per_Object then
         return;
      end if;
      if Last > Buf'Last - (Dense_Write.Heap_Header_Bytes + Block_Size
                            + Dense_Write.Btree_Header_Bytes + Node_Size)
      then
         Error := No_Space;
         return;
      end if;
      if Last + 1 < Buf'First then
         Error := Bad_Offset;
         return;
      end if;

      for C in 1 .. N_Attrs loop
         if Idx (C) not in 1 .. Max_Write_Attrs then
            Error := Bad_Layout;
            return;
         end if;
         Encode_Attr_Body (Image, Len, Attrs (Idx (C)), E);
         if E /= None then
            Error := E;
            return;
         end if;
         if Len > Block_Size - HB - Total then
            Error := Unsupported;
            return;
         end if;
         Total := Total + Len;
      end loop;

      Start := Last + 1;
      Dense_Write.Encode_Heap_Header
        (Buf, Start, Dense_Write.Attr_Id_Len, Dense_Write.Attr_Max_Bits,
         Block_Size, N_Attrs, Block_Size - HB - Total,
         Block_Addr, E);
      if E /= None then
         Error := E;
         return;
      end if;

      declare
         Block : constant Natural := Start + Dense_Write.Heap_Header_Bytes;
      begin
         for B in 0 .. Block_Size - 1 loop
            pragma Loop_Invariant (Block + B <= Block + Block_Size - 1);
            Buf (Buffer_Index (Block + B)) := 0;
         end loop;
         Dense_Write.Encode_Direct_Header
           (Buf, Block, Heap_Addr, Dense_Write.Attr_Off_W, E);
         if E /= None then
            Error := E;
            return;
         end if;

         Obj_Off := HB;
         for C in 1 .. N_Attrs loop
            Encode_Attr_Body (Image, Len, Attrs (Idx (C)), E);
            if E /= None then
               Error := E;
               return;
            end if;
            for B in 1 .. Len loop
               Buf (Buffer_Index (Block + Obj_Off + B - 1)) :=
                 Image (B);
            end loop;
            for B in 1 .. Attrs (Idx (C)).Name_Len loop
               Name (B) := Attrs (Idx (C)).Name (B);
            end loop;
            Recs (C) :=
              (Hash => Jenkins_Lookup3
                 (Name (1 .. Attrs (Idx (C)).Name_Len)),
               Off  => Obj_Off,
               Len  => Len);
            Obj_Off := Obj_Off + Len;
         end loop;

         Dense_Write.Seal_Direct_Block
           (Buf, Block, Block_Size, Dense_Write.Attr_Off_W, E);
         if E /= None then
            Error := E;
            return;
         end if;
      end;

      declare
         Bt : constant Natural :=
           Start + Dense_Write.Heap_Header_Bytes + Block_Size;
      begin
         Dense_Write.Encode_Btree_Header
           (Buf, Bt, Dense_Write.Btree_Type_Attr, Node_Size,
            Dense_Write.Attr_Rec_Bytes, Node_Addr, N_Attrs, E);
         if E /= None then
            Error := E;
            return;
         end if;
         Dense_Write.Encode_Node
           (Buf, Bt + Dense_Write.Btree_Header_Bytes,
            Dense_Write.Btree_Type_Attr, Node_Size, Recs, N_Attrs, E);
         if E /= None then
            Error := E;
            return;
         end if;
      end;

      Last := Start + Dense_Write.Heap_Header_Bytes + Block_Size
        + Dense_Write.Btree_Header_Bytes + Node_Size - 1;
      Error := None;
   end Encode_Attr_Region;


   procedure Encode_Dataset_Header_V2_Attrs
     (Buf       : in out Byte_Buffer;
      Last      : in out Natural;
      Rank      : Natural;
      Dims      : Dim_Array;
      D_Class   : Unsigned_8;
      D_Flags   : Unsigned_8;
      D_Size    : Natural;
      Data_Addr : File_Offset;
      Data_Size : Unsigned_64;
      Is_Chunked  : Boolean;
      Chunk_Dims  : Dim_Array;
      Chunk_Btree : File_Offset;
      Chunk_Filter : Filter_Kind;
      Chunk_Level  : Natural;
      N_Attrs   : Natural;
      Attrs     : Attr_In_Array;
      Idx       : Attr_Index_Array;
      Attr_Heap : File_Offset;
      Attr_Btree : File_Offset;
      Attr_Dense : Boolean;
      Error     : out Error_Kind)
   is
      pragma SPARK_Mode (Off);
      Start : Natural;
      Space : Byte_Buffer (1 .. 8 + 8 * Max_Dims) := [others => 0];
      Image : Byte_Buffer (1 .. Max_Write_Attr_Msg) := [others => 0];
      Ts    : Natural;
      Ds    : Natural;
      Lens  : Natural;
      Len   : Natural;
      E     : Error_Kind;
   begin
      Error := Bad_Layout;
      if Rank not in 1 .. Max_Dims or else N_Attrs > Max_Attrs_Per_Object
      then
         return;
      end if;
      if N_Attrs > 8 and then not Attr_Dense then
         return;
      end if;
      for D in 1 .. Max_Dims loop
         exit when D > Rank;
         if Dims (D) = 0 then
            return;
         end if;
      end loop;
      if D_Class = Class_Floating then
         if D_Size not in 4 | 8 or else D_Flags /= Order_Float_LE then
            return;
         end if;
         Ts := 24;
      elsif D_Class = Class_Fixed_Point then
         if D_Size not in 1 | 2 | 4 | 8
           or else (D_Flags /= Order_Signed_LE
                    and then D_Flags /= Order_Unsigned_LE)
         then
            return;
         end if;
         Ts := 16;
      else
         return;
      end if;
      if Chunk_Filter /= Filter_None then
         if not Is_Chunked or else Chunk_Level > 9 then
            Error := Bad_Layout;
            return;
         end if;
      end if;

      Begin_Header_V2 (Buf, Last, Start, E);
      if E /= None then
         Error := E;
         return;
      end if;

      Ds := 8 + Rank * 8;
      Space (1) := 1;
      Space (2) := Unsigned_8 (Rank);
      for D in 1 .. Rank loop
         Put_Offset_LE
           (Space, Buffer_Index (9 + (D - 1) * 8), Dims (D),
            Write_Length_Size);
      end loop;
      Emit_V2_Message (Buf, Last, Msg_Dataspace, Space, Ds, E);
      if E /= None then
         Error := E;
         return;
      end if;

      declare
         Field : Byte_Buffer (1 .. 24) := [others => 0];
         Blen  : constant Natural :=
           (if D_Class = Class_Floating then 24 else 16);
      begin
         Field (1) := 16#10# or D_Class;
         Field (2) := D_Flags;
         Put_U32_LE (Field, 5, Unsigned_32 (D_Size));
         if D_Class = Class_Floating then
            Put_U16_LE (Field, 3, Unsigned_16 (D_Size * 8 - 1));
            Put_U16_LE (Field, 11, Unsigned_16 (D_Size * 8));
            if D_Size = 8 then
               Field (13) := 52;
               Field (14) := 11;
               Field (16) := 52;
               Put_U32_LE (Field, 17, 1023);
            else
               Field (13) := 23;
               Field (14) := 8;
               Field (16) := 23;
               Put_U32_LE (Field, 17, 127);
            end if;
         else
            Put_U16_LE (Field, 11, Unsigned_16 (D_Size * 8));
         end if;
         Emit_V2_Message (Buf, Last, Msg_Datatype, Field, Blen, E);
         if E /= None then
            Error := E;
            return;
         end if;
      end;

      if Chunk_Filter /= Filter_None then
         declare
            Field : Byte_Buffer (1 .. 64) := [others => 0];
            Blen  : Natural := 0;
         begin
            Encode_Filter_Pipeline
              (Field, Blen, Chunk_Filter, D_Size, Chunk_Level);
            if Blen not in 32 | 56 then
               Error := Bad_Layout;
               return;
            end if;
            Emit_V2_Message (Buf, Last, Msg_Filter_Pipeline, Field, Blen, E);
            if E /= None then
               Error := E;
               return;
            end if;
         end;
      end if;

      if Is_Chunked then
         Lens := Pad8 (15 + 4 * Rank);
         declare
            Field : Byte_Buffer (1 .. 64) := [others => 0];
         begin
            Field (1) := 3;
            Field (2) := Layout_Chunked;
            Field (3) := Unsigned_8 (Rank + 1);
            Put_Offset_LE (Field, 4, Chunk_Btree, Write_Offset_Size);
            for D in 1 .. Rank loop
               if Chunk_Dims (D) = 0
                 or else Chunk_Dims (D) > Unsigned_64 (Unsigned_32'Last)
               then
                  Error := Bad_Layout;
                  return;
               end if;
               Put_U32_LE
                 (Field, Buffer_Index (12 + (D - 1) * 4),
                  Unsigned_32 (Chunk_Dims (D)));
            end loop;
            Put_U32_LE
              (Field, Buffer_Index (12 + Rank * 4), Unsigned_32 (D_Size));
            Emit_V2_Message (Buf, Last, Msg_Data_Layout, Field, Lens, E);
            if E /= None then
               Error := E;
               return;
            end if;
         end;
      else
         declare
            Field : Byte_Buffer (1 .. 24) := [others => 0];
         begin
            Field (1) := 3;
            Field (2) := Layout_Contiguous;
            Put_Offset_LE (Field, 3, Data_Addr, Write_Offset_Size);
            Put_Offset_LE (Field, 11, Data_Size, Write_Length_Size);
            Emit_V2_Message (Buf, Last, Msg_Data_Layout, Field, 24, E);
            if E /= None then
               Error := E;
               return;
            end if;
         end;
      end if;

      if Attr_Dense then
         Image (1) := 0;
         Image (2) := 0;
         Put_Offset_LE
           (Image, 3, Unsigned_64 (Attr_Heap), Write_Offset_Size);
         Put_Offset_LE
           (Image, 11, Unsigned_64 (Attr_Btree), Write_Offset_Size);
         Emit_V2_Message (Buf, Last, Msg_Attribute_Info, Image, 18, E);
         if E /= None then
            Error := E;
            return;
         end if;
      else
         for C in 1 .. N_Attrs loop
            if Idx (C) not in 1 .. Max_Write_Attrs then
               Error := Bad_Layout;
               return;
            end if;
            Encode_Attr_Body (Image, Len, Attrs (Idx (C)), E);
            if E /= None then
               Error := E;
               return;
            end if;
            Emit_V2_Message (Buf, Last, Msg_Attribute, Image, Len, E);
            if E /= None then
               Error := E;
               return;
            end if;
         end loop;
      end if;

      Finish_Header_V2 (Buf, Last, Start, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Error := None;
   end Encode_Dataset_Header_V2_Attrs;


end Hdf5_Spot.Writer;
