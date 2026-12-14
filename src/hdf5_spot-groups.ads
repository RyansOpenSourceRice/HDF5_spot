--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  Group traversal orchestration. SPARK_Mode is Off: it drives file
--  I/O between SPARK-parsed steps (header -> symbol table -> B-tree
--  nodes -> SNODs -> heap names) and walks multi-level B-trees with
--  bounded work lists. No step trusts the file: every address is
--  range-checked before the read that uses it, cycles are cut by the
--  node cap, depth by Max_Tree_Depth. Rationale in DESIGN.md.

pragma SPARK_Mode (Off);

with Hdf5_Spot.Attributes;
with Hdf5_Spot.Dataset;
with Hdf5_Spot.Dense;
with Hdf5_Spot.Stream_File;
with Hdf5_Spot.Symbol; use Hdf5_Spot.Symbol;
with Hdf5_Spot.Writer;
with System;

package Hdf5_Spot.Groups is

   Max_Components : constant Positive := 8;
   Max_Comp_Len   : constant Positive := 255;

   type Link_Info is record
      Len         : Natural;
      Name        : String (1 .. Max_Name_Len);
      Header_Addr : File_Offset;
   end record;

   type Link_Array is
     array (Positive range 1 .. Max_Links) of Link_Info;

   Max_Chain_Blocks : constant Positive := 8;
   --  Continuation blocks followed per header read (modern
   --  writers chain many small OCHK blocks; the assembled image
   --  cap still bounds total metadata).

   --  Read one version-1 or version-2 object header plus any
   --  continuation blocks (raw v1 blocks or checksummed OCHK blocks)
   --  into a single normalized image: a v1 prefix (version 1,
   --  message count, message-area size) then 8-byte aligned
   --  messages, continuation messages consumed. The image cap is the
   --  caller's Buf'Length (Hdf5_Spot.Max_Header_Image is the
   --  convenience default); over-cap images and deeper chains are
   --  Unsupported, short reads Io_Error, checksum mismatches
   --  Bad_Checksum. Shared datatype/dataspace/attribute messages are
   --  resolved to inline bodies; Shared_Depth bounds committed-type
   --  chains and cuts cycles.
   procedure Read_Header
     (H           : Stream_File.Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Buf         : out Byte_Buffer;
      Last        : out Natural;
      Error       : out Error_Kind;
      Shared_Depth : Natural := 0);

   --  List one group whose object header sits at Header_Addr.
   --  At most Max_Links entries; larger groups are Unsupported.
   --  Symbolic links are Unsupported (nothing is silently skipped).
   procedure List_Group
     (H           : Stream_File.Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Links       : out Link_Array;
      Count       : out Natural;
      Error       : out Error_Kind);

   --  Resolve "/a/b" (or "a/b", "" and "/" mean the root) starting at
   --  Root_Addr. Missing components are Not_Found. At most
   --  Max_Components of Max_Comp_Len bytes each.
   procedure Resolve_Path
     (H           : Stream_File.Handle;
      Root_Addr   : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Path        : String;
      Header_Addr : out File_Offset;
      Error       : out Error_Kind);

   --  List the attribute names of one object whose header sits at
   --  Header_Addr. At most Max_Attrs entries; attribute messages
   --  that fail structural parse are skipped, larger groups and
   --  version-2 headers are Unsupported.
   procedure List_Attributes
     (H           : Stream_File.Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Attrs       : out Attributes.Attr_Name_Array;
      Count       : out Natural;
      Error       : out Error_Kind);

   --  Size in bytes of one attribute value (scalar, so this is the
   --  element size). Present-but-unreadable data is Unsupported,
   --  absent names are Not_Found.
   procedure Attribute_Size
     (H           : Stream_File.Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Name        : String;
      Size        : out Unsigned_64;
      Error       : out Error_Kind);

   --  Copy one attribute value into Value (1 .. Len on success).
   --  Value must hold the whole value; short buffers are No_Space.
   procedure Read_Attribute
     (H           : Stream_File.Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Name        : String;
      Value       : out Byte_Buffer;
      Len         : out Natural;
      Error       : out Error_Kind);

   Max_Write_Groups : constant Positive := Hdf5_Spot.Writer.Max_Write_Groups;
   Max_Write_Datasets : constant Positive :=
     Hdf5_Spot.Writer.Max_Write_Datasets;

   type Group_Name is record
      Len  : Natural;
      Text : String (1 .. 256);
   end record;

   type Group_Name_Array is
     array (Positive range 1 .. Max_Write_Groups) of Group_Name;

   --  One dataset to write: full Path (parent "" means root),
   --  header fields as in Create_Dataset_File, Data_Addr/Len for
   --  the streamed value (contiguous values may exceed 1 MiB;
   --  chunked totals are bounded by the writer chunk pool). Chunk_Rank
   --  is 0 for a contiguous dataset; otherwise it equals Rank and
   --  Chunk_Dims holds one chunk size <= the dataset dimension per
   --  axis (edge chunks are padded).
   --  Chunk_Filter selects the pipeline (v0.10.0) and Chunk_Level
   --  is the zlib level (0 .. 9, deflate only).
   type Dataset_Spec is record
      Path_Len  : Natural;
      Path      : String (1 .. 256);
      Rank      : Natural;
      Dims      : Dataset.Dim_Array;
      D_Class   : Unsigned_8;
      D_Flags   : Unsigned_8;
      D_Size    : Natural;
      Data_Addr : System.Address;
      Data_Len  : Unsigned_64;
      Chunk_Rank : Natural;
      Chunk_Dims : Dataset.Dim_Array;
      Chunk_Filter : Hdf5_Spot.Writer.Filter_Kind;
      Chunk_Level  : Natural;
   end record;

   type Dataset_Spec_Array is
     array (Positive range 1 .. Max_Write_Datasets) of Dataset_Spec;

   Max_Write_Attrs : constant Positive := Hdf5_Spot.Writer.Max_Write_Attrs;
   Max_Write_Attr_Data : constant Positive :=
     Hdf5_Spot.Writer.Max_Write_Attr_Data;

   --  One scalar attribute created with the file. Target names the
   --  object: Length 0 is the root group, otherwise a group or
   --  dataset full path (groups exclude root). Name is 1 .. 255
   --  bytes; D_Class is 0 (fixed-point) or 1 (float); D_Flags the
   --  order byte; D_Size the element size (int 1/2/4/8, float
   --  4/8); Data holds D_Size little-endian value bytes.
   type Attr_Spec is record
      Target_Len : Natural;
      Target     : String (1 .. 256);
      Name_Len   : Natural;
      Name       : String (1 .. 256);
      D_Class    : Unsigned_8;
      D_Flags    : Unsigned_8;
      D_Size     : Natural;
      Data       : Byte_Buffer (1 .. Max_Write_Attr_Data);
   end record;

   type Attr_Spec_Array is
     array (Positive range 1 .. Max_Write_Attrs) of Attr_Spec;

   --  Create a new file with nested groups and contiguous or chunked
   --  datasets: v2 superblock, one object header per group (B-tree,
   --  SNOD, heap sized for its links), one v1 dataset header per
   --  dataset, then each value streamed from its Data_Addr. Group
   --  paths exclude root; dataset parents auto-create intermediate
   --  groups (h5py norm). Children sort by name bytes; empty groups,
   --  over-cap links, and buffered header metadata above
   --  Max_Write_Meta are Unsupported. Chunked requests use the
   --  streamed writer, so chunk counts are bounded only by
   --  Max_Stream_Chunks; chunk-tree regions live outside the header
   --  image. Contiguous values stream in Max_Read_Chunk segments.
   --  Existing files are truncated; partial files may remain on
   --  Io_Error.
   --
   --  Attributes are creation-time only: N_Attrs scalar values are
   --  placed inline in their object's header (root, group, or
   --  dataset), at most Writer.Max_Attrs_Per_Object per object and
   --  Writer.Max_Write_Attrs per file. More than eight on one object
   --  use dense fractal-heap storage. In-place append and
   --  continuation emission are later milestones.
   procedure Create_Multi_File
     (File_Path  : String;
      N_Groups   : Natural;
      Groups     : Group_Name_Array;
      N_Datasets : Natural;
      Datasets   : Dataset_Spec_Array;
      N_Attrs    : Natural;
      Attrs      : Attr_Spec_Array;
      Error      : out Error_Kind);

   --  Create a new single-dataset file: v2 superblock, root group
   --  with one link (Name, no slashes), contiguous dataset, then
   --  the value bytes streamed from Data. Rank is 1 .. 8, Dims holds
   --  the current sizes, D_Class is 0 (fixed-point) or 1 (float),
   --  D_Flags the order byte, D_Size the element size. Data'Length
   --  must equal the exact product; partial files on Io_Error are
   --  left in place and reported.
   procedure Create_Dataset_File
     (Path    : String;
      Name    : String;
      Rank    : Natural;
      Dims    : Dataset.Dim_Array;
      D_Class : Unsigned_8;
      D_Flags : Unsigned_8;
      D_Size  : Natural;
      Data    : Byte_Buffer;
      Error   : out Error_Kind);

   --  Pointer form of Create_Dataset_File: streams Len bytes from
   --  Data without copying the whole value, so the C API and callers
   --  holding a foreign buffer can write values above 1 MiB. Len must
   --  equal the dataset's exact byte size.
   procedure Create_Dataset_File_From
     (Path    : String;
      Name    : String;
      Rank    : Natural;
      Dims    : Dataset.Dim_Array;
      D_Class : Unsigned_8;
      D_Flags : Unsigned_8;
      D_Size  : Natural;
      Data    : System.Address;
      Len     : Unsigned_64;
      Error   : out Error_Kind);

   --  Storage form of one group's links, from its Link Info message.
   --  Dense groups also expose the fractal-heap and name-index
   --  addresses. A group with neither Link Info nor a Symbol Table
   --  message is Unsupported.
   procedure Link_Storage
     (H           : Stream_File.Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Has_Info    : out Boolean;
      Dense       : out Boolean;
      Heap_Addr   : out File_Offset;
      Btree_Addr  : out File_Offset;
      Error       : out Error_Kind);

   --  Streaming link iteration. Compact link storage is bounded by
   --  List_Group (256 links); dense and old-style symbol-table groups
   --  use the cursor without a total cap.
   type Link_Kind is (Link_Compact, Link_Dense, Link_Symbol);

   type Link_Cursor is limited private;

   --  Storage-aware open. Total is exact for dense and symbol groups;
   --  it is zero for compact storage, where the caller uses
   --  List_Group. Next_Link returns Not_Found at end of stream.
   procedure Open_Links
     (H           : Stream_File.Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      C           : out Link_Cursor;
      Kind        : out Link_Kind;
      Total       : out Unsigned_64;
      Error       : out Error_Kind);

   --  Backward-compatible convenience form: Dense is True only for
   --  dense storage. Symbol groups now also initialise the cursor and
   --  report their exact Total.
   procedure Open_Links
     (H           : Stream_File.Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      C           : out Link_Cursor;
      Dense       : out Boolean;
      Total       : out Unsigned_64;
      Error       : out Error_Kind);

   procedure Next_Link
     (H      : Stream_File.Handle;
      C      : in out Link_Cursor;
      Name   : out String;
      Len    : out Natural;
      Target : out File_Offset;
      Error  : out Error_Kind);

   procedure Attr_Storage
     (H           : Stream_File.Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Dense       : out Boolean;
      Heap_Addr   : out File_Offset;
      Btree_Addr  : out File_Offset;
      Error       : out Error_Kind);

   type Attr_Cursor is limited private;
   procedure Open_Attributes
     (H           : Stream_File.Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      C           : out Attr_Cursor;
      Dense       : out Boolean;
      Total       : out Unsigned_64;
      Error       : out Error_Kind);

   procedure Next_Attribute
     (H    : Stream_File.Handle;
      C    : in out Attr_Cursor;
      Name : out String;
      Len  : out Natural;
      Error : out Error_Kind);

private

   type Symbol_Frame is record
      Addr  : File_Offset := 0;
      Level : Natural := 0;
      Used  : Natural := 0;
      Next  : Natural := 0;
   end record;

   type Symbol_Frame_Array is
     array (Positive range 1 .. Max_Tree_Depth + 1) of Symbol_Frame;

   --  Old-style symbol-table cursor: a depth-bounded B-tree stack,
   --  one current SNOD, and two node buffers. Traversal is
   --  depth-first left-to-right, so names come out lexicographic.
   type Symbol_Cursor is record
      Btree_Addr : File_Offset := 0;
      Heap_Data  : File_Offset := 0;
      Heap_Size  : Unsigned_64 := 0;
      S_Off      : Natural := 0;
      S_Len      : Natural := 0;
      Stack      : Symbol_Frame_Array;
      Top        : Natural := 0;
      Started    : Boolean := False;
      Done       : Boolean := False;
      Snod_Addr  : File_Offset := 0;
      Snod_Count : Natural := 0;
      Snod_Next  : Natural := 0;
      Tree_Node  : Byte_Buffer
        (1 .. Buffer_Index (Max_Node_Bytes));
      Snod_Node  : Byte_Buffer
        (1 .. Buffer_Index (Max_Node_Bytes));
   end record;

   type Link_Cursor is limited record
      Kind : Link_Kind := Link_Compact;
      D    : Dense.Link_Cursor;
      S    : Symbol_Cursor;
   end record;

   type Attr_Cursor is limited record
      D : Dense.Attr_Cursor;
   end record;


end Hdf5_Spot.Groups;
