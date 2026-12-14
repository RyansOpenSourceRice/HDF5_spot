--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  Dense-storage encoders (HDF5 File Format Specification III.G and
--  III.A.2): the fractal heap (FRHP/FHDB) and the version-2 name
--  B-tree (BTHD/BTLF) used by new-style group links and dense
--  attributes. This unit is pure and SPARK-On; the planner and the
--  file-writing orchestration live in Writer/Groups.
--
--  v0.19.0 emits one managed direct block per heap and one leaf node
--  per tree: no indirect-block root, no filtered heaps, no huge
--  objects, and no B-tree depth above 0. Every block is checksummed
--  the way libhdf5 does it: FRHP over the first 142 bytes, BTHD over
--  the first 34, a BTLF node over its used bytes, and an FHDB over
--  the whole block with the checksum field zeroed.

pragma SPARK_Mode (On);

package Hdf5_Spot.Dense_Write is

   --  HDF5's documented managed-object and direct-block ceilings.
   Max_Block_Bytes : constant Positive := 65_536;
   Max_Node_Bytes  : constant Positive := 65_536;

   --  One dense set holds at most 64 objects (the per-object
   --  attribute cap); groups are smaller because the writer holds at
   --  most 15 links in one group.
   Max_Objects : constant Positive := 64;

   --  Fixed sizes: FRHP with no filter fields, BTHD with 8-byte
   --  offsets and lengths.
   Heap_Header_Bytes  : constant Natural := 146;
   Btree_Header_Bytes : constant Natural := 38;

   --  Managed heap IDs: version/type byte, offset bytes derived from
   --  the maximum heap size, then a two-byte length.
   Link_Max_Bits : constant Natural := 32;
   Link_Id_Len   : constant Natural := 7;
   Link_Off_W    : constant Natural := 4;
   Attr_Max_Bits : constant Natural := 40;
   Attr_Id_Len   : constant Natural := 8;
   Attr_Off_W    : constant Natural := 5;

   Btree_Type_Link : constant Unsigned_8 := 5;
   Btree_Type_Attr : constant Unsigned_8 := 8;
   Link_Rec_Bytes  : constant Natural := 11;
   Attr_Rec_Bytes  : constant Natural := 17;

   --  One dense-set object: the Jenkins name hash (the B-tree key)
   --  and the object's heap offset and stored length.
   subtype Stored_Length is Natural range 0 .. 65_535;

   type Record_Info is record
      Hash : Unsigned_32;
      Off  : Natural;
      Len  : Stored_Length;
   end record;

   type Record_Array is array (Positive range <>) of Record_Info;

   function Id_Offset_Width (Max_Bits : Natural) return Natural is
     ((Max_Bits + 7) / 8)
   with Pre => Max_Bits in 1 .. 64;

   function Direct_Header_Bytes (Off_W : Natural) return Natural is
     (5 + 8 + Off_W + 4)
   with Pre => Off_W in 1 .. 8;

   --  Smallest legal managed block (a power of two, at least 512)
   --  that holds one direct-block header and Object_Bytes of packed
   --  objects. Saturates at Max_Block_Bytes; callers reject a heap
   --  whose objects do not fit.
   function Heap_Block_Bytes
     (Off_W : Natural; Object_Bytes : Natural) return Natural
   with Pre => Off_W in 1 .. 8,
     Post => Heap_Block_Bytes'Result in 512 .. Max_Block_Bytes;

   --  Smallest legal node (a power of two, at least 512) that holds
   --  the six-byte node header, Count records, and the checksum.
   function Node_Bytes
     (Count : Natural; Rec_Bytes : Natural) return Natural
   with Pre => Rec_Bytes in 1 .. 1_024 and then Count <= Max_Objects,
     Post => Node_Bytes'Result in 512 .. Max_Node_Bytes;

   --  Encode FRHP at Pos. Free_Bytes is the unused tail of the one
   --  managed block (no free-space manager is emitted; libhdf5
   --  creates one if the file is later opened read-write).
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
   with
     Pre => Pos >= Buf'First
       and then Pos <= Buf'Last
       and then Heap_Header_Bytes - 1 <= Buf'Last - Pos
       and then Buf'Last <= Buffer_Index'Last - 16_384
       and then Id_Len in 1 .. 64
       and then Max_Bits in 1 .. 64
       and then Block_Size in 512 .. Max_Block_Bytes
       and then N_Objects <= Max_Objects
       and then Free_Bytes <= Max_Block_Bytes;

   --  Write the FHDB prefix (signature, version, heap address, block
   --  offset 0). The block must already be zeroed; Seal_Direct_Block
   --  fills the checksum after the objects are written.
   procedure Encode_Direct_Header
     (Buf       : in out Byte_Buffer;
      Pos       : Natural;
      Heap_Addr : File_Offset;
      Off_W     : Natural;
      Error     : out Error_Kind)
   with
     Pre => Off_W in 1 .. 8
       and then Pos >= Buf'First
       and then Pos <= Buf'Last
       and then Direct_Header_Bytes (Off_W) - 1 <= Buf'Last - Pos;

   procedure Seal_Direct_Block
     (Buf        : in out Byte_Buffer;
      Pos        : Natural;
      Block_Size : Natural;
      Off_W      : Natural;
      Error      : out Error_Kind)
   with
     Pre => Off_W in 1 .. 8
       and then Block_Size in 512 .. Max_Block_Bytes
       and then Pos >= Buf'First
       and then Pos <= Buf'Last
       and then Block_Size - 1 <= Buf'Last - Pos
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Encode BTHD at Pos. Total is the exact record count (depth 0).
   procedure Encode_Btree_Header
     (Buf       : in out Byte_Buffer;
      Pos       : Natural;
      Btype     : Unsigned_8;
      Node_Size : Natural;
      Rec_Bytes : Natural;
      Root      : File_Offset;
      Total     : Natural;
      Error     : out Error_Kind)
   with
     Pre => Btype in Btree_Type_Link | Btree_Type_Attr
       and then Node_Size in 512 .. Max_Node_Bytes
       and then Rec_Bytes in Link_Rec_Bytes | Attr_Rec_Bytes
       and then Total <= Max_Objects
       and then Pos >= Buf'First
       and then Pos <= Buf'Last
       and then Btree_Header_Bytes - 1 <= Buf'Last - Pos
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Encode one BTLF node: signature, version, type, records sorted
   --  by Jenkins hash, checksum, then zero padding to Node_Size.
   procedure Encode_Node
     (Buf       : in out Byte_Buffer;
      Pos       : Natural;
      Btype     : Unsigned_8;
      Node_Size : Natural;
      Recs      : Record_Array;
      Count     : Natural;
      Error     : out Error_Kind)
   with
     Pre => Btype in Btree_Type_Link | Btree_Type_Attr
       and then Node_Size in 512 .. Max_Node_Bytes
       and then Recs'First = 1
       and then Count in 1 .. Max_Objects
       and then Count <= Recs'Length
       and then Pos >= Buf'First
       and then Pos <= Buf'Last
       and then Node_Size - 1 <= Buf'Last - Pos
       and then Buf'Last <= Buffer_Index'Last - 16_384;

end Hdf5_Spot.Dense_Write;
