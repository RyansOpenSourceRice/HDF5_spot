--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0

with AUnit.Test_Caller;
with AUnit.Assertions; use AUnit.Assertions;
with Interfaces; use Interfaces;
with Hdf5_Spot; use Hdf5_Spot;
with Hdf5_Spot.Dataset; use Hdf5_Spot.Dataset;
with Hdf5_Spot.V1_Chunk_Tree;
with Hdf5_Spot.V2_Btree;
with Hdf5_Spot.Fixed_Array;
with Hdf5_Spot.Extensible_Array;
with Hdf5_Spot.Chunks;

package body Chunk_Index_Cases is

   package Runner is new AUnit.Test_Caller (Case_T);

   procedure Put_LE16
     (Buf : in out Byte_Buffer; Pos : Buffer_Index; V : Unsigned_16)
   is
   begin
      Buf (Pos) := Unsigned_8 (V and 16#FF#);
      Buf (Pos + 1) := Unsigned_8 (Shift_Right (V, 8) and 16#FF#);
   end Put_LE16;

   procedure Put_LE32
     (Buf : in out Byte_Buffer; Pos : Buffer_Index; V : Unsigned_32)
   is
   begin
      Put_LE16 (Buf, Pos, Unsigned_16 (V and 16#FFFF#));
      Put_LE16 (Buf, Pos + 2,
        Unsigned_16 (Shift_Right (V, 16) and 16#FFFF#));
   end Put_LE32;

   procedure Put_LE64
     (Buf : in out Byte_Buffer; Pos : Buffer_Index; V : Unsigned_64)
   is
      Q : Buffer_Index := Pos;
   begin
      for I in 0 .. 7 loop
         Buf (Q) := Unsigned_8 ((Shift_Right (V, 8 * I)) and 16#FF#);
         exit when I = 7;
         Q := Q + 1;
      end loop;
   end Put_LE64;

   procedure Seal (Buf : in out Byte_Buffer; Last : Positive) is
   begin
      Put_LE32
        (Buf, Buffer_Index (Last - 3),
         Jenkins_Lookup3 (Buf (1 .. Buffer_Index (Last - 4))));
   end Seal;

   procedure Test_V1_Multi_Level (T : in out Case_T) is
      pragma Unreferenced (T);
      Root : Byte_Buffer (1 .. 128) := [others => 0];
      Leaf : Byte_Buffer (1 .. 128) := [others => 0];
      Hdr  : Hdf5_Spot.V1_Chunk_Tree.Header;
      Raw  : Chunk_Raw;
      O    : Dim_Array;
      Last : Unsigned_64;
      Error : Error_Kind;
   begin
      --  Root: TREE type 1 level 1 used 1; key size 8+(2+1)*8=32,
      --  entry 40, node 24+40+32=96.
      Root (1 .. 4) := [Character'Pos ('T'), Character'Pos ('R'),
                        Character'Pos ('E'), Character'Pos ('E')];
      Root (5) := 1;
      Root (6) := 1;
      Put_LE16 (Root, 7, 1);
      Put_LE64 (Root, 9, Unsigned_64'Last);
      Put_LE64 (Root, 17, Unsigned_64'Last);
      Put_LE32 (Root, 25, 64);       --  stored chunk bytes
      Put_LE64 (Root, 33, 0);        --  origin 0
      Put_LE64 (Root, 41, 0);        --  origin 0
      Put_LE64 (Root, 49, 0);        --  reserved
      Put_LE64 (Root, 57, 5000);     --  child
      Put_LE32 (Root, 89, 0);        --  terminator size

      Hdf5_Spot.V1_Chunk_Tree.Parse_Header (Root, 1, 8, Hdr, Error);
      Assert (Error = None, "root header, got " & Error'Image);
      Assert (Hdr.Level = 1 and then Hdr.Used = 1, "one internal entry");
      Hdf5_Spot.V1_Chunk_Tree.Decode_Entry
        (Root, 1, 8, 2, 0, Hdr, Raw, O, Last, Error);
      Assert (Error = None, "root entry");
      Assert (Raw.Addr = 5000, "child pointer");

      --  Leaf: level 0, origin (0,4), data 6000.
      Leaf (1 .. 4) := Root (1 .. 4);
      Leaf (5) := 1;
      Leaf (6) := 0;
      Put_LE16 (Leaf, 7, 1);
      Put_LE64 (Leaf, 9, Unsigned_64'Last);
      Put_LE64 (Leaf, 17, Unsigned_64'Last);
      Put_LE32 (Leaf, 25, 64);
      Put_LE64 (Leaf, 33, 0);
      Put_LE64 (Leaf, 41, 4);
      Put_LE64 (Leaf, 49, 0);
      Put_LE64 (Leaf, 57, 6000);
      Put_LE32 (Leaf, 89, 0);
      Hdf5_Spot.V1_Chunk_Tree.Parse_Header (Leaf, 1, 8, Hdr, Error);
      Assert (Error = None and then Hdr.Level = 0, "leaf header");
      Hdf5_Spot.V1_Chunk_Tree.Decode_Entry
        (Leaf, 1, 8, 2, 0, Hdr, Raw, O, Last, Error);
      Assert (Raw.Addr = 6000 and then O (2) = 4, "leaf origin (0,4)");
   end Test_V1_Multi_Level;

   procedure Test_Fixed_Array_Paged (T : in out Case_T) is
      pragma Unreferenced (T);
      H : Byte_Buffer (1 .. 64) := [others => 0];
      B : Byte_Buffer (1 .. 64) := [others => 0];
      E : Byte_Buffer (1 .. 16) := [others => 0];
      Info : Hdf5_Spot.Fixed_Array.Header_Info;
      Raw  : Chunk_Raw;
      Error : Error_Kind;
   begin
      H (1 .. 4) := [Character'Pos ('F'), Character'Pos ('A'),
                     Character'Pos ('H'), Character'Pos ('D')];
      H (6) := 0;   --  client
      H (7) := 8;   --  entry size
      H (8) := 10;  --  page bits
      Put_LE64 (H, 9, 2000);
      Put_LE64 (H, 17, 4096);
      Seal (H, 28);
      Hdf5_Spot.Fixed_Array.Parse_Header (H, 1, 8, 8, Info, Error);
      Assert (Error = None, "FAHD, got " & Error'Image);
      Assert (Hdf5_Spot.Fixed_Array.Paged (Info), "2000 > 1024");

      B (1 .. 4) := [Character'Pos ('F'), Character'Pos ('A'),
                     Character'Pos ('D'), Character'Pos ('B')];
      B (6) := 0;
      Put_LE64 (B, 7, 447);
      B (15) := 16#C0#;  --  pages 0 and 1 initialized
      Seal (B, 19);
      Hdf5_Spot.Fixed_Array.Parse_Paged_Prefix
        (B (1 .. 19), 1, 8, Info, 447, Error);
      Assert (Error = None, "FADB prefix, got " & Error'Image);
      Assert (Hdf5_Spot.Fixed_Array.Page_Initialized (B, 1, 8, 0),
        "page 0 initialized");
      Assert (Hdf5_Spot.Fixed_Array.Page_Initialized (B, 1, 8, 1),
        "page 1 initialized");
      Assert (not Hdf5_Spot.Fixed_Array.Page_Initialized (B, 1, 8, 2),
        "page 2 not initialized");

      Put_LE64 (E, 1, 524_404);
      Hdf5_Spot.Fixed_Array.Parse_Entry (E, 1, 8, 0, False, Raw, Error);
      Assert (Error = None and then Raw.Addr = 524_404, "page entry address");
   end Test_Fixed_Array_Paged;

   --  EA header with maxbits 32, 4 index-block elements, minimum
   --  data block 16, minimum super-block pointers 4, page bits 10.
   procedure Make_Ea_Header (H : out Byte_Buffer) is
   begin
      H := [others => 0];
      H (1 .. 4) := [Character'Pos ('E'), Character'Pos ('A'),
                     Character'Pos ('H'), Character'Pos ('D')];
      H (6) := 0;   --  unfiltered
      H (7) := 8;   --  raw element size
      H (8) := 32;  --  max elements bits
      H (9) := 4;   --  index block elements
      H (10) := 16; --  minimum data block elements
      H (11) := 4;  --  minimum super-block pointers
      H (12) := 10; --  page bits
      Put_LE64 (H, 61, 519);
      Seal (H, 72);
   end Make_Ea_Header;

   procedure Test_Extensible_Header (T : in out Case_T) is
      pragma Unreferenced (T);
      H : Byte_Buffer (1 .. 72);
      Info : Hdf5_Spot.Extensible_Array.Header_Info;
      Error : Error_Kind;
   begin
      Make_Ea_Header (H);
      Hdf5_Spot.Extensible_Array.Parse_Header (H, 1, 8, 8, Info, Error);
      Assert (Error = None, "EAHD, got " & Error'Image);
      Assert (Info.Idx_Blk_Elmts = 4, "4 index-block elements");
      Assert (Info.Data_Blk_Min_Elmts = 16, "16 minimum data elements");
      Assert (Info.Sup_Blk_Min_Data_Ptrs = 4, "4 super-block pointers");
      Assert (Hdf5_Spot.Extensible_Array.Block_Offset_Bytes (32) = 4,
        "32-bit max elements use a 4-byte block offset");
   end Test_Extensible_Header;

   procedure Test_Extensible_Block_Offset (T : in out Case_T) is
      pragma Unreferenced (T);
      B : Byte_Buffer (1 .. 32) := [others => 0];
      Raw : Chunk_Raw;
      Error : Error_Kind;
   begin
      Put_LE64 (B, 1, 2048);
      Hdf5_Spot.Extensible_Array.Parse_Entry
        (B, 1, 8, 8, False, Raw, Error);
      Assert (Error = None and then Raw.Addr = 2048, "EA unfiltered entry");
      Put_LE64 (B, 1, 4096);
      Put_LE64 (B, 9, 17);
      Hdf5_Spot.Extensible_Array.Parse_Entry
        (B, 1, 8, 20, True, Raw, Error);
      Assert (Error = None and then Raw.Addr = 4096
        and then Raw.Stored_Size = 17, "EA filtered entry");
   end Test_Extensible_Block_Offset;

   procedure Test_Bt2_Chunk_Record (T : in out Case_T) is
      pragma Unreferenced (T);
      B : Byte_Buffer (1 .. 64) := [others => 0];
      Hdr : Hdf5_Spot.V2_Btree.Header :=
        (Btype => 10, Node_Size => 512, Rec_Size => 24, Depth => 0,
         Root => 0, Root_NRec => 0, Total => 1);
      O   : Dim_Array;
      Raw : Chunk_Raw;
      Error : Error_Kind;
   begin
      Put_LE64 (B, 1, 2048);
      Put_LE64 (B, 9, 0);
      Put_LE64 (B, 17, 1);
      Hdf5_Spot.V2_Btree.Chunk_Record
        (B, 1, Hdr, 2, 8, False, O, Raw, Error);
      Assert (Error = None, "chunk record, got " & Error'Image);
      Assert (Raw.Addr = 2048, "record address first");
      Assert (O (1) = 0 and then O (2) = 1, "scaled offsets");
   end Test_Bt2_Chunk_Record;

   procedure Test_Implicit_Cursor (T : in out Case_T) is
      pragma Unreferenced (T);
      View : Dataset_View :=
        (Rank => 1, Dims => [1 => 10, others => 0],
         Max_Dims_Arr => [1 => 10, others => 0],
         Unlimited => [others => False],
         Total_Elems => 10,
         Datatype => (Class_Code => Class_Fixed_Point, Elem_Size => 4,
                      Big_Endian => False),
         Data_Offset => 0, Data_Size => 40, Is_Chunked => True,
         Is_Compact => False, Compact_Offset => 0,
         Chunk_Dims => [1 => 5, others => 0],
         Is_Filtered => False, Has_Shuffle => False, Has_Deflate => False,
         Chunk_Index => Index_Implicit, Index_Addr => 1000,
         Index_Page_Bits => 0, Chunk_Count => 2, Chunk_Bytes => 20,
         Single_Stored => 0, Layout_Version => 4,
         Fill => Default_Fill);
      Cur : Hdf5_Spot.Chunks.Cursor;
      Ent : Chunk_Entry;
      Def : Boolean;
      Error : Error_Kind;
   begin
      Hdf5_Spot.Chunks.Open (1, View, 8, 8, Cur, Error);
      Assert (Error = None, "implicit cursor, got " & Error'Image);
      Hdf5_Spot.Chunks.Find_Chunk (Cur, 1, Ent, Def, Error);
      Assert (Error = None and then Def, "implicit chunk 1");
      Assert (Ent.Addr = 1020, "implicit address 1000+20");
      Assert (Ent.Origin (1) = 5 and then Ent.Logical_Bytes = 20,
        "implicit origin 5");
   end Test_Implicit_Cursor;

   procedure Test_Partial_Edge_Bytes (T : in out Case_T) is
      pragma Unreferenced (T);
      View : Dataset_View :=
        (Rank => 1, Dims => [1 => 2050, others => 0],
         Max_Dims_Arr => [1 => 2050, others => 0],
         Unlimited => [others => False],
         Total_Elems => 2050,
         Datatype => (Class_Code => Class_Fixed_Point, Elem_Size => 4,
                      Big_Endian => False),
         Data_Offset => 0, Data_Size => 8200, Is_Chunked => True,
         Is_Compact => False, Compact_Offset => 0,
         Chunk_Dims => [1 => 100, others => 0],
         Is_Filtered => False, Has_Shuffle => False, Has_Deflate => False,
         Chunk_Index => Index_Fixed_Array, Index_Addr => 0,
         Index_Page_Bits => 10, Chunk_Count => 21, Chunk_Bytes => 400,
         Single_Stored => 0, Layout_Version => 4,
         Fill => Default_Fill);
   begin
      Assert (Chunk_Logical_Bytes (View, [1 => 2000, others => 0]) = 200,
        "last chunk is 50 elements");
      Assert (Chunk_Logical_Bytes (View, [1 => 0, others => 0]) = 400,
        "full chunk is 100 elements");
      Assert (Grid_Count (View.Dims, View.Chunk_Dims, 1) = 21,
        "21 chunk grid entries");
   end Test_Partial_Edge_Bytes;

   function Suite return Access_Test_Suite is
      S : constant Access_Test_Suite := New_Suite;
   begin
      S.Add_Test (Runner.Create
        ("v1 multi-level node", Test_V1_Multi_Level'Access));
      S.Add_Test (Runner.Create
        ("paged fixed array", Test_Fixed_Array_Paged'Access));
      S.Add_Test (Runner.Create
        ("extensible array header", Test_Extensible_Header'Access));
      S.Add_Test (Runner.Create
        ("extensible array entries", Test_Extensible_Block_Offset'Access));
      S.Add_Test (Runner.Create
        ("v2 btree chunk record", Test_Bt2_Chunk_Record'Access));
      S.Add_Test (Runner.Create
        ("implicit chunk cursor", Test_Implicit_Cursor'Access));
      S.Add_Test (Runner.Create
        ("partial edge bytes", Test_Partial_Edge_Bytes'Access));
      return S;
   end Suite;

end Chunk_Index_Cases;
