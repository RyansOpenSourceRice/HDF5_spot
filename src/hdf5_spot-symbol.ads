--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  Old-style group symbols: symbol-table message (0x0011), version-1
--  B-tree nodes (group type), SNOD symbol-table nodes, and local-heap
--  headers plus NUL-terminated name extraction.
--  Node-level caps are derived from a fixed 64 KiB node budget, so a
--  node is accepted whenever it fits the caller's chunk regardless of
--  the number of entries it holds. Max_Links remains the bound for the
--  convenience list API in Hdf5_Spot.Groups; the streaming cursor is
--  not limited by it. Layouts per the HDF5 File Format Specification
--  (see DESIGN.md References).

pragma SPARK_Mode (On);

package Hdf5_Spot.Symbol is

   Max_Links      : constant Positive := 256;
   Max_Name_Len   : constant Positive := 256;
   --  Default image size for the convenience header reads. The
   --  low-level reader caps at the caller's buffer length; this is
   --  the measured format maximum and matches Max_Header_Image.
   Header_Chunk   : constant Positive := Max_Header_Image;
   Max_Tree_Nodes : constant Positive := 64;
   Max_Tree_Depth : constant Positive := 64;
   Max_Node_Bytes : constant Positive := 65_536;

   Group_Btree_Type : constant Unsigned_8 := 0;
   Snod_Version     : constant Unsigned_8 := 1;
   Heap_Version     : constant Unsigned_8 := 0;

   Btree_Signature : constant Byte_Buffer (1 .. 4) := [84, 82, 69, 69];
   Snod_Signature  : constant Byte_Buffer (1 .. 4) := [83, 78, 79, 68];
   Heap_Signature  : constant Byte_Buffer (1 .. 4) := [72, 69, 65, 80];

   type Symbol_Table is record
      Btree_Addr : File_Offset;
      Heap_Addr  : File_Offset;
   end record;

   --  Walk a version-1 object header chunk for the symbol-table
   --  message. The chunk should span the whole header block
   --  (16-byte prefix + header_size bytes); the walk itself stops
   --  with Truncated if the message is not fully inside.
   procedure Parse_Header
     (Buf     : Byte_Buffer;
      Hdr_Pos : Buffer_Index;
      S_Off   : Natural;
      Table   : out Symbol_Table;
      Error   : out Error_Kind)
   with
     Pre => Hdr_Pos >= Buf'First
       and then Hdr_Pos + 23 <= Buf'Last + 1
       and then S_Off in 2 | 4 | 8
       and then Buf'Last <= Buffer_Index'Last - 70_000;

   type Btree_Head is record
      Node_Type    : Unsigned_8;
      Level        : Unsigned_8;
      Entries_Used : Natural;
   end record;

   --  Largest entry count whose B-tree node fits Max_Node_Bytes.
   function Max_Btree_Entries
     (S_Off : Natural; S_Len : Natural) return Natural is
     ((Max_Node_Bytes - 8 - 2 * S_Off - S_Len) / (S_Len + S_Off))
   with
     Pre => S_Off in 2 | 4 | 8
       and then S_Len in 2 | 4 | 8;

   --  Parse the 8 head bytes. Only group B-trees (type 0) are
   --  accepted; a node whose entries do not fit Max_Node_Bytes is
   --  Unsupported.
   procedure Parse_Btree_Head
     (Buf      : Byte_Buffer;
      Node_Pos : Buffer_Index;
      S_Off    : Natural;
      S_Len    : Natural;
      Head     : out Btree_Head;
      Error    : out Error_Kind)
   with
     Pre => Node_Pos >= Buf'First
       and then Node_Pos + 7 <= Buf'Last
       and then S_Off in 2 | 4 | 8
       and then S_Len in 2 | 4 | 8;

   --  Full node bytes for Used entries (head + siblings + keys +
   --  children + trailing key).
   function Btree_Node_Bytes
     (Used  : Natural;
      S_Off : Natural;
      S_Len : Natural) return Natural is
     (8 + 2 * S_Off + (Used + 1) * S_Len + Used * S_Off)
   with
     Pre => S_Off in 2 | 4 | 8
       and then S_Len in 2 | 4 | 8
       and then Used <= Max_Btree_Entries (S_Off, S_Len);

   --  Entry I (0-based) of Used: heap offset of the key name and the
   --  child object address. Node chunk must hold the whole node.
   procedure Btree_Entry
     (Buf        : Byte_Buffer;
      Node_Pos   : Buffer_Index;
      I          : Natural;
      Used       : Natural;
      S_Off      : Natural;
      S_Len      : Natural;
      Key_Off    : out Unsigned_64;
      Child_Addr : out File_Offset;
      Error      : out Error_Kind)
   with
     Pre => S_Off in 2 | 4 | 8
       and then S_Len in 2 | 4 | 8
       and then Used in 1 .. Max_Btree_Entries (S_Off, S_Len)
       and then I < Used
       and then Node_Pos >= Buf'First
       and then Node_Pos + Btree_Node_Bytes (Used, S_Off, S_Len)
         <= Buf'Last + 1;

   --  Largest symbol count whose SNOD fits Max_Node_Bytes.
   function Max_Snod_Entries (S_Off : Natural) return Natural is
     ((Max_Node_Bytes - 8) / (2 * S_Off + 24))
   with Pre => S_Off in 2 | 4 | 8;

   --  SNOD head: signature, version 1, symbol count. Needs the
   --  8 head bytes addressable.
   procedure Parse_Snod_Head
     (Buf      : Byte_Buffer;
      Node_Pos : Buffer_Index;
      S_Off    : Natural;
      Count    : out Natural;
      Error    : out Error_Kind)
   with
     Pre => Node_Pos >= Buf'First
       and then Node_Pos + 7 <= Buf'Last
       and then S_Off in 2 | 4 | 8;

   --  One entry stride; full node bytes for Count entries.
   function Snod_Entry_Bytes (S_Off : Natural) return Natural is
     (2 * S_Off + 24)
   with Pre => S_Off in 2 | 4 | 8;

   function Snod_Node_Bytes
     (Count : Natural; S_Off : Natural) return Natural is
     (8 + Count * Snod_Entry_Bytes (S_Off))
   with
     Pre => S_Off in 2 | 4 | 8
       and then Count <= Max_Snod_Entries (S_Off);

   --  Entry I (0-based): heap offset of the link name, object header
   --  address, and cache type (0 none, 1 group, 2 symlink).
   procedure Snod_Entry
     (Buf       : Byte_Buffer;
      Node_Pos  : Buffer_Index;
      I         : Natural;
      Count     : Natural;
      S_Off     : Natural;
      Name_Off  : out Unsigned_64;
      Hdr_Addr  : out File_Offset;
      Cache     : out Unsigned_8;
      Error     : out Error_Kind)
   with
     Pre => S_Off in 2 | 4 | 8
       and then Count in 1 .. Max_Snod_Entries (S_Off)
       and then I < Count
       and then Node_Pos >= Buf'First
       and then Node_Pos + Snod_Node_Bytes (Count, S_Off)
         <= Buf'Last + 1;

   type Heap_Head is record
      Data_Addr : File_Offset;
      Data_Size : Unsigned_64;
   end record;

   --  Heap header: signature, version 0, data size (lengths-sized),
   --  free-list head (skipped), data segment address (offset-sized).
   --  The bound covers the address end byte exactly.
   procedure Parse_Heap_Head
     (Buf     : Byte_Buffer;
      Pos     : Buffer_Index;
      S_Off   : Natural;
      S_Len   : Natural;
      Head    : out Heap_Head;
      Error   : out Error_Kind)
   with
     Pre => S_Off in 2 | 4 | 8
       and then S_Len in 2 | 4 | 8
       and then Pos >= Buf'First
       and then Pos + 8 + 2 * S_Len + S_Off <= Buf'Last + 1;

   --  First NUL-terminated name in a heap data-segment chunk: copies
   --  up to Name'Length bytes. No NUL inside the cap, or no bytes at
   --  all, is Truncated (the caller sizes reads at 257 bytes, so a
   --  longer name is honestly too long for Phase 1).
   procedure Heap_Name
     (Seg   : Byte_Buffer;
      Name  : out Byte_Buffer;
      Len   : out Natural;
      Error : out Error_Kind)
   with
     Pre => Seg'First <= Seg'Last
       and then Seg'Last <= Buffer_Index'Last - Max_Name_Len - 1
       and then Name'Length in 1 .. Max_Name_Len;

end Hdf5_Spot.Symbol;
