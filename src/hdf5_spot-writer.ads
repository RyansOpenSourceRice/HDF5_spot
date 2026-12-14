--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  Writer, v0.5.0 single plus v0.7.0 multi contiguous-dataset
--  files. Encoders for the version-2 superblock, group structures
--  (symbol table, B-tree, SNOD, local heap), and version-1 dataset
--  headers (dataspace, datatype, contiguous layout), plus
--  file-layout planners that assign every address. Layouts per the
--  HDF5 File Format Specification (see DESIGN.md References); byte
--  patterns mirror what h5import and h5py emit. Multi-file bounds
--  are bounded subsets of spec-unbounded structures for SPARK proof
--  and streaming.

pragma SPARK_Mode (On);

with Hdf5_Spot.Dataset; use Hdf5_Spot.Dataset;
with Hdf5_Spot.Dense_Write;

package Hdf5_Spot.Writer is

   --  Target superblock version for files this library writes.
   Write_Version : constant Unsigned_8 := 2;

   --  Fixed sizes of offsets/lengths in written files.
   Write_Offset_Size : constant Natural := 8;
   Write_Length_Size : constant Natural := 8;

   --  Version-1 group B-tree node size readers load (K=16
   --  internal sizing: 8 byte head, two sibling addresses,
   --  33 keys and 32 children of 8 bytes). One node per group
   --  suffices while each group holds at most Snod_Links entries
   --  (single SNOD child, the HDF5 leaf default).
   Btree_1_Size : constant Natural := 544;

   --  Version-1 SNOD node size readers load (2K entries with the
   --  K=4 leaf default: 8 byte head, eight 40 byte entries).
   --  Each written group holds at most Snod_Links links.
   Snod_1_Size : constant Natural := 328;
   Snod_Links : constant Positive := 8;

   --  The most links any written group can hold: every dataset plus
   --  every other group, all parented by one group. Above Snod_Links
   --  the group is written new-style with dense link storage.
   Max_Group_Links : constant Positive := 16;

   --  Multi-file bounds (bounded subsets of spec-unbounded
   --  structures): group and dataset counts, path lengths, and the
   --  buffered header image. Values stream from the caller pointer
   --  without a per-value cap; chunk-tree regions are streamed too.
   Max_Write_Groups : constant Positive := 8;
   Max_Write_Datasets : constant Positive := 8;
   Max_Write_Path : constant Positive := 256;
   --  Buffered header-metadata budget (1 MiB), shared by every object
   --  in the file. The streamed planner charges only the fixed header
   --  image to it; chunk-tree regions are reserved after Header_End
   --  and written in place. The legacy bounded planner also charges
   --  its tree block to this budget.
   Max_Write_Meta : constant Positive := 1_048_576;

   --  Chunked-write subset. Chunk dims need only be at most their
   --  dataset dim, so edge chunks are partial; the writer stores the
   --  full chunk shape with the out-of-edge region zeroed. A v1 chunk
   --  B-tree node holds 2K entries with K=32.
   Chunk_Btree_K    : constant Positive := 32;

   --  Legacy bounded planner budget (v0.17.0): a *total* pool across
   --  the file used by Plan_Multi_File and Encode_Chunk_Tree. The
   --  streamed planner (v0.18.0) has no pool; it keeps this constant
   --  only for the bounded compatibility path and its tests.
   Max_Write_Chunks : constant Positive := 5_000;

   --  Streamed chunk-count ceiling (v0.18.0). The planner, tree
   --  geometry, and writer build metadata in per-node/per-leaf
   --  windows, so memory no longer scales with the chunk count; this
   --  cap only keeps the per-file address arithmetic inside 64 bits
   --  and the level/node counters inside Natural. 100 million
   --  one-element chunks already need a multi-gigabyte chunk tree,
   --  far past any practical single-file run today.
   Max_Stream_Chunks : constant Positive := 100_000_000;
   Max_Stream_Levels : constant Positive := 8;

   --  Bound on the nodes in one legacy chunk B-tree (79 leaves + two
   --  level-1 nodes + root at 5,000 chunks).
   Max_Write_Tree_Nodes : constant Positive := 96;

   --  Chunk filter selection (v0.10.0), mirroring libhdf5's filter
   --  pipeline. Shuffle is applied before deflate; readers reverse
   --  that order. Filters require a chunked dataset.
   type Filter_Kind is
     (Filter_None,
      Filter_Shuffle,
      Filter_Deflate,
      Filter_Shuffle_Deflate);

   --  Per-chunk stored (post-filter) sizes and planned payload
   --  addresses. Unfiltered datasets store the logical size; deflate
   --  may store more than the logical size, so Stored is validated
   --  against Max_Stored_Chunk rather than Max_Read_Chunk.
   type Chunk_Size_Array is
     array (Positive range 1 .. Max_Write_Chunks) of Natural;
   type Chunk_Offset_Array is
     array (Positive range 1 .. Max_Write_Chunks) of File_Offset;

   --  First global chunk slot of each requested dataset (0 for a
   --  contiguous dataset). The slices are assigned in request order
   --  and travel with the dataset plan through the sort.
   type Chunk_First_Array is
     array (Positive range 1 .. Max_Write_Datasets) of Natural;

   --  Attribute subset written with the file (creation-time only;
   --  in-place append is a later milestone). Scalar little-endian
   --  integer/float values, mirroring the v0.4.0 read subset.
   --  At most Max_Attrs_Per_Object attributes per object (inline up
   --  to Max_Inline_Attrs, dense above) and Max_Write_Attrs per file; names are 1 .. 255 bytes plus NUL;
   --  values are at most Max_Write_Attr_Data bytes; one attribute
   --  message is at most Max_Write_Attr_Msg; one object header image is
   --  at most Max_Write_Header bytes (continuation emission is a
   --  later milestone; readers already follow other writers').
   Max_Write_Attrs      : constant Positive := 256;
   Max_Attrs_Per_Object : constant Positive := 64;
   --  Inline attribute messages stop at the libhdf5 default compact
   --  limit; above it the set moves to a fractal heap + v2 B-tree.
   Max_Inline_Attrs : constant Positive := 8;
   Max_Write_Attr_Name  : constant Positive := 256;
   Max_Write_Attr_Data  : constant Positive := 64;
   Max_Write_Attr_Msg   : constant Positive := 1_024;
   Max_Write_Header     : constant Positive := 4_096;

   --  Dtype order bytes: signed and unsigned fixed-point, float.
   Order_Signed_LE   : constant Unsigned_8 := 16#08#;
   Order_Unsigned_LE : constant Unsigned_8 := 16#00#;
   Order_Float_LE    : constant Unsigned_8 := 16#20#;

   --  File layout for one single-dataset file (offsets are 8,
   --  lengths are 8). The metadata image covers file bytes
   --  [0 .. Meta_End); the value follows at Data_Addr.
   type File_Layout is record
      Root_Addr   : File_Offset;
      Btree_Addr  : File_Offset;
      Snod_Addr   : File_Offset;
      Heap_Addr   : File_Offset;
      Heap_Seg    : File_Offset;
      Heap_Seg_Len : Natural;
      Dset_Addr   : File_Offset;
      Data_Addr   : File_Offset;
      Data_Size   : Unsigned_64;
      Eof_At      : File_Offset;
      Meta_End    : File_Offset;
   end record;

   --  Validate the request and compute every address: root header,
   --  B-tree, SNOD, heap, dataset header, then the value. Name_Len
   --  counts name bytes without the terminator (1 .. 256). Dims holds
   --  Rank current sizes. D_Class is 0 (fixed-point) or 1 (float);
   --  D_Flags is the order byte (signed/unsigned/float LE).
   --  Data_Len must equal the exact product; anything else is a
   --  caller error, never a truncated file.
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
   with
     Pre => Rank in 1 .. Max_Dims
       and then D_Size in 1 | 2 | 4 | 8;

   --  Encode a version-2 superblock (offsets/lengths 8) with the end
   --  of file and root header addresses. Needs 48 bytes.
   procedure Encode_Superblock
     (Buf    : in out Byte_Buffer;
      Last   : in out Natural;
      Eof_At : File_Offset;
      Root_At : File_Offset;
      Error  : out Error_Kind)
   with
     Pre => Last <= Buf'Last
       and then (Buf'First = 1 or else Last >= Buf'First - 1)
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Encode a version-1 group header (prefix plus one symbol-table
   --  message). Needs 40 bytes.
   procedure Encode_Group_Header
     (Buf        : in out Byte_Buffer;
      Last       : in out Natural;
      Btree_Addr : File_Offset;
      Heap_Addr  : File_Offset;
      Error      : out Error_Kind)
   with
     Pre => Last <= Buf'Last
       and then (Buf'First = 1 or else Last >= Buf'First - 1)
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Encode one version-1 group B-tree leaf (TREE, one link):
   --  key 0, the SNOD child, and the name-heap offset key. Readers
   --  load the K=16 internal-node size (544 bytes), so the node is
   --  emitted at that size with the entry first and zeros after
   --  (unused entries are undefined per the spec).
   --  Needs 544 bytes.
   procedure Encode_Btree_1
     (Buf      : in out Byte_Buffer;
      Last     : in out Natural;
      Snod_Addr : File_Offset;
      Name_Off : Unsigned_64;
      Error    : out Error_Kind)
   with
     Pre => Last <= Buf'Last
       and then (Buf'First = 1 or else Last >= Buf'First - 1)
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Encode one version-1 SNOD node (one valid link entry, cache
   --  type none, remaining entries zero). Needs 328 bytes.
   procedure Encode_Snod_1
     (Buf      : in out Byte_Buffer;
      Last     : in out Natural;
      Name_Off : Unsigned_64;
      Hdr_Addr : File_Offset;
      Error    : out Error_Kind)
   with
     Pre => Last <= Buf'Last
       and then (Buf'First = 1 or else Last >= Buf'First - 1)
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Encode a local heap (header plus data segment): 8 zero bytes,
   --  the NUL-terminated name, zero padding. No free space, so the
   --  free-list head is the undefined address (spec-sanctioned).
   --  Needs 32 + 8 + padded name bytes.
   procedure Encode_Heap
     (Buf      : in out Byte_Buffer;
      Last     : in out Natural;
      Name     : String;
      Seg_Addr : File_Offset;
      Error    : out Error_Kind)
   with
     Pre => Last <= Buf'Last
       and then (Buf'First = 1 or else Last >= Buf'First - 1)
       and then Name'Length in 1 .. 256
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   type Path_Bytes is array (1 .. Max_Write_Path) of Unsigned_8;

   type Group_In is record
      Len  : Natural;
      Text : Path_Bytes;
   end record;

   type Group_In_Array is
     array (Positive range 1 .. Max_Write_Groups) of Group_In;

   type Dataset_In is record
      Path_Len : Natural;
      Path     : Path_Bytes;
      Rank     : Natural;
      Dims     : Dim_Array;
      D_Class  : Unsigned_8;
      D_Flags  : Unsigned_8;
      D_Size   : Natural;
      Data_Len : Unsigned_64;
      --  Chunk_Rank = 0 writes a contiguous dataset (v3 layout).
      --  Otherwise it must equal Rank and Chunk_Dims holds one
      --  dividing chunk size per dimension. Chunk_Filter selects the
      --  pipeline (none, shuffle, deflate, shuffle+deflate) and
      --  Chunk_Level is the zlib level (0 .. 9, deflate only).
      Chunk_Rank   : Natural;
      Chunk_Dims   : Dim_Array;
      Chunk_Filter : Filter_Kind;
      Chunk_Level  : Natural;
   end record;

   type Dataset_In_Array is
     array (Positive range 1 .. Max_Write_Datasets) of Dataset_In;

   --  One scalar attribute to create with the file. Target names the
   --  object: Length 0 is the root group, otherwise a group or
   --  dataset path (full path; groups exclude root). Names are
   --  arbitrary bytes except NUL and need not avoid '/', because
   --  attributes are not links. Data holds D_Size little-endian
   --  value bytes (Data_Len = D_Size).
   type Attr_In is record
      Target_Len : Natural;
      Target     : Path_Bytes;
      Name_Len   : Natural;
      Name       : Path_Bytes;
      D_Class    : Unsigned_8;
      D_Flags    : Unsigned_8;
      D_Size     : Natural;
      Data_Len   : Natural;
      Data       : Byte_Buffer (1 .. Max_Write_Attr_Data);
   end record;

   type Attr_In_Array is
     array (Positive range 1 .. Max_Write_Attrs) of Attr_In;

   type Attr_Index_Array is
     array (Positive range 1 .. Max_Attrs_Per_Object) of Natural;

   --  One link inside a group: last-component name, heap offset of
   --  the name in the group heap, the child object-header address
   --  (subgroup header or dataset header), and for subgroup
   --  children the cached B-tree/heap addresses (SNOD cache type 1,
   --  the HDF5 group-link norm; dataset links use cache type 0).
   type Child_Link is record
      Name_Len    : Natural;
      Name        : Path_Bytes;
      Heap_Off    : Unsigned_64;
      Child_Addr  : File_Offset;
      Is_Group    : Boolean;
      --  False for a new-style child group: its header carries Link
      --  Info instead of a symbol table, so the SNOD cache type is 0.
      Has_Symbol_Table : Boolean;
      Child_Btree : File_Offset;
      Child_Heap  : File_Offset;
   end record;

   type Child_Array is
     array (Positive range 1 .. Max_Group_Links) of Child_Link;

   --  One dense-storage region: a fractal-heap header and direct
   --  block followed by a v2 B-tree header and leaf node.
   type Dense_Region is record
      Present    : Boolean;
      Heap_Addr  : File_Offset;
      Block_Addr : File_Offset;
      Block_Size : Natural;
      Btree_Addr : File_Offset;
      Node_Addr  : File_Offset;
      Node_Size  : Natural;
   end record;

   type Group_Plan is record
      Header_Addr : File_Offset;
      Btree_Addr  : File_Offset;
      Snod_Addr   : File_Offset;
      Heap_Addr   : File_Offset;
      Heap_Seg    : File_Offset;
      Heap_Seg_Len : Natural;
      N_Links     : Natural;
      Links       : Child_Array;
      N_Attrs     : Natural;
      Attr_Idx    : Attr_Index_Array;
      --  New_Style is True when the group uses a version-2 header
      --  (dense links or dense attributes). Link_Region is present
      --  only for more than Snod_Links links.
      New_Style   : Boolean;
      Link_Region : Dense_Region;
      Attr_Region : Dense_Region;
   end record;

   type Group_Plan_Array is
     array (Positive range 1 .. Max_Write_Groups) of Group_Plan;

   type Dataset_Plan is record
      Path_Len    : Natural;
      Path        : Path_Bytes;
      Header_Addr : File_Offset;
      Header_Size : Natural;
      Data_Addr   : File_Offset;
      Data_Size   : Unsigned_64;
      --  Chunked datasets add one leaf B-tree node between the
      --  headers and the payloads; payloads stay back-to-back, one
      --  per entry, sized by the stored (post-filter) length.
      Rank             : Natural;
      Dims             : Dim_Array;
      Is_Chunked       : Boolean;
      Chunk_Rank       : Natural;
      Chunk_Dims       : Dim_Array;
      Chunk_Count      : Natural;
      Chunk_First      : Natural;
      Chunk_Bytes      : Natural;
      Chunk_Filter     : Filter_Kind;
      Chunk_Level      : Natural;
      Elem_Size        : Natural;
      Chunk_Tree_Addr  : File_Offset;
      Chunk_Tree_Nodes : Natural;
      Chunk_Btree_Addr : File_Offset;
      N_Attrs     : Natural;
      Attr_Idx    : Attr_Index_Array;
      --  Dense attributes force a version-2 dataset header.
      New_Style   : Boolean;
      Attr_Region : Dense_Region;
   end record;

   type Dataset_Plan_Array is
     array (Positive range 1 .. Max_Write_Datasets) of Dataset_Plan;

   type Multi_Layout is record
      N_Groups   : Natural;
      Groups     : Group_Plan_Array;
      N_Datasets : Natural;
      Datasets   : Dataset_Plan_Array;
      Chunk_Stored : Chunk_Size_Array;
      Chunk_Addr : Chunk_Offset_Array;
      Eof_At     : File_Offset;
      --  Meta_End is the first payload byte (headers plus any chunk
      --  tree regions). Header_End is the end of the buffered,
      --  fixed-size header image; for streamed plans the chunk tree
      --  regions sit between Header_End and Meta_End and are written
      --  in place, not buffered.
      Meta_End   : File_Offset;
      Header_End : File_Offset;
      Payload_Start : File_Offset;
   end record;

   --  Validate multi-object requests and assign every address: root
   --  plus N_Groups explicit/implicit groups (total including root
   --  at most Max_Write_Groups) and N_Datasets contiguous datasets.
   --  Group paths exclude root ("" is the root, never listed);
   --  dataset paths are full paths (parent "" means root). Names
   --  follow HDF5 link rules (no '/' or NUL inside components,
   --  component 1 .. 255 bytes, depth at most 8, full path at most
   --  256 bytes); intermediate groups auto-create (h5py norm).
   --  Each group holds at most Snod_Links links (single SNOD child,
   --  the K=4 leaf default); each value is at most Max_Read_Chunk
   --  (the v0.5.0 cap retained) and metadata at most Max_Write_Meta.
   --  `Stored` carries the measured per-chunk stored sizes for
   --  deflate/combined filters, indexed like the input Datasets
   --  (the planner sorts it alongside them); unfiltered and
   --  shuffle-only datasets ignore it. Children sort by name bytes
   --  (HDF5 name order). Anything else is Bad_Layout (malformed) or
   --  Unsupported (valid but beyond the bounded subset), never a
   --  truncated file.
   procedure Plan_Multi_File
     (N_Groups   : Natural;
      Group_Paths: Group_In_Array;
      N_Datasets : Natural;
      Datasets   : Dataset_In_Array;
      N_Attrs    : Natural;
      Attrs      : Attr_In_Array;
      Stored     : Chunk_Size_Array;
      Chunk_First : Chunk_First_Array;
      Layout     : out Multi_Layout;
      Error      : out Error_Kind)
   with SPARK_Mode => Off;

   --  Streamed planner (v0.18.0). Same object rules as
   --  Plan_Multi_File, but chunk counts are bounded only by
   --  Max_Stream_Chunks and the chunk B-tree regions are reserved
   --  between Header_End and Meta_End instead of being buffered in
   --  the 1 MiB metadata image. Per-chunk payload addresses are not
   --  known until the payload pass, so Data_Addr/Eof_At are zero on
   --  return; Create_Multi_File records them during the write.
   procedure Plan_Multi_File_Streamed
     (N_Groups   : Natural;
      Group_Paths: Group_In_Array;
      N_Datasets : Natural;
      Datasets   : Dataset_In_Array;
      N_Attrs    : Natural;
      Attrs      : Attr_In_Array;
      Layout     : out Multi_Layout;
      Error      : out Error_Kind)
   with SPARK_Mode => Off;

   --  One chunk B-tree entry (leaf: chunk origin, stored size, and
   --  payload address; internal: first key of the child and the
   --  child node address). Encode_Chunk_Node writes a complete v1
   --  B-tree node (header, Used entries, terminator key) into Buf.
   type Chunk_Node_Entry is record
      Origin : Dim_Array;
      Stored : Natural;
      Addr   : File_Offset;
   end record;

   type Chunk_Node_Entry_Array is
     array (Positive range <>) of Chunk_Node_Entry;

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
   with
     Pre => Rank in 1 .. Max_Dims
       and then Buf'First = 1
       and then Buf'Length = Chunk_Btree_Size (Rank)
       and then Entries'First = 1
       and then Entries'Length in 1 .. 2 * Chunk_Btree_K
       and then Elem_Size in 1 | 2 | 4 | 8
       and then Level <= 255;

   --  Read back the first key, terminator key, and level/used counts
   --  from a node this writer just emitted: the inverse of
   --  Encode_Chunk_Node, used by the round-trip codec test. Returns
   --  Bad_Layout for a node that is not a well-formed TREE block.
   procedure Decode_Chunk_Node_Keys
     (Buf       : Byte_Buffer;
      Rank      : Natural;
      Level     : out Natural;
      Used      : out Natural;
      First     : out Chunk_Node_Entry;
      Term      : out Chunk_Node_Entry;
      Term_Edge : out Boolean;
      Error     : out Error_Kind)
   with
     Pre => Rank in 1 .. Max_Dims
       and then Buf'First = 1
       and then Buf'Length = Chunk_Btree_Size (Rank);

   --  Encode one version-1 SNOD node with N link entries (cache
   --  type none, remaining entries zero). Needs Snod_1_Size bytes.
   procedure Encode_Snod_N
     (Buf      : in out Byte_Buffer;
      Last     : in out Natural;
      Links    : Child_Array;
      N_Links  : Natural;
      Error    : out Error_Kind)
   with
     Pre => N_Links in 1 .. Snod_Links
       and then Last <= Buf'Last
       and then (Buf'First = 1 or else Last >= Buf'First - 1)
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Encode a local heap (header plus data segment) holding N
   --  NUL-terminated names: 8 zero bytes, packed names, zero
   --  padding, one free block. Needs 32 + Seg_Len bytes where
   --  Seg_Len = 8 + sum Pad8(len+1) + 16.
   procedure Encode_Heap_Multi
     (Buf      : in out Byte_Buffer;
      Last     : in out Natural;
      Links    : Child_Array;
      N_Links  : Natural;
      Seg_Addr : File_Offset;
      Seg_Len  : Natural;
      Error    : out Error_Kind)
   with
     Pre => N_Links in 1 .. Snod_Links
       and then Seg_Len in 32 .. 4_096
       and then Last <= Buf'Last
       and then (Buf'First = 1 or else Last >= Buf'First - 1)
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Encode one version-1 dataset header (dataspace without maxima,
   --  datatype, contiguous layout v3) with the data address and size.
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
   with
     Pre => Last <= Buf'Last
       and then (Buf'First = 1 or else Last >= Buf'First - 1)
       and then Rank in 1 .. Max_Dims
       and then D_Size in 1 | 2 | 4 | 8
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  On-disk size of one v1 chunk B-tree node (type 1, level 0) for
   --  Rank dimensions: 24-byte header, 2K entries of key (stored
   --  size + mask + Rank+1 offsets) plus the 8-byte child address,
   --  and the trailing right key. K=32 (two_k = 64) matches
   --  libhdf5's default chunk B-tree and the reader's 64-chunk cap.
   function Chunk_Btree_Size (Rank : Natural) return Natural
   with
     Pre => Rank in 1 .. Max_Dims,
     Post => Chunk_Btree_Size'Result in 2_096 .. 5_736
       and then Chunk_Btree_Size'Result
         = 24 + Chunk_Btree_K * 2
                * (8 + (Rank + 1) * 8 + 8)
              + (8 + (Rank + 1) * 8);

   --  Number of levels and nodes in a v1 chunk B-tree built from
   --  Count chunks: leaves are packed full (2K entries), internal
   --  nodes hold 2K children, and the last level is the root.
   function Chunk_Tree_Levels (Count : Natural) return Natural
   with
     Pre => Count in 1 .. Max_Stream_Chunks,
     Post => Chunk_Tree_Levels'Result in 1 .. Max_Stream_Levels;

   function Chunk_Tree_Nodes (Count : Natural) return Natural
   with
     Pre => Count in 1 .. Max_Stream_Chunks,
     Post => Chunk_Tree_Nodes'Result >= 1;

   function Chunk_Tree_Bytes
     (Rank : Natural; Count : Natural) return Unsigned_64
   with
     Pre => Rank in 1 .. Max_Dims
       and then Count in 1 .. Max_Stream_Chunks,
     Post => Chunk_Tree_Bytes'Result
       >= Unsigned_64 (Chunk_Btree_Size (Rank));

   --  Encode one v1 chunk B-tree (TREE, type 1) covering
   --  Count chunks from the global slices Stored/Addrs starting at
   --  First. Leaves are packed full, internal nodes duplicate the
   --  first key of each child, the terminator is the next chunk key
   --  (or the dataset edge on the last leaf), and the root is the
   --  last node in the block. Base is the block's file address; the
   --  planner places the root at Base + (Nodes-1)*Node_Size.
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
   with
     SPARK_Mode => Off,
     Pre => Rank in 1 .. Max_Dims
       and then Chunk_Count in 1 .. Max_Write_Chunks
       and then Chunk_First in 1 .. Max_Write_Chunks
       and then Chunk_First + Chunk_Count - 1 <= Max_Write_Chunks
       and then Nodes = Chunk_Tree_Nodes (Chunk_Count)
       and then Nodes * Chunk_Btree_Size (Rank) <= Max_Write_Meta
       and then Elem_Size in 1 | 2 | 4 | 8
       and then Last <= Buf'Last
       and then (Buf'First = 1 or else Last >= Buf'First - 1)
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Encoded size of one attribute message: 8-byte message header
   --  plus the version-1 body (fixed fields, padded name, datatype,
   --  scalar dataspace, value) padded to 8.
   function Attribute_Message_Size (A : Attr_In) return Natural
   with
     Post => Attribute_Message_Size'Result <= Max_Write_Attr_Msg;

   --  Encode N_Attrs messages (values are the Attrs entries named by
   --  Idx) starting after Last. Each is a 0x000C version-1 message.
   procedure Encode_Attribute_Messages
     (Buf     : in out Byte_Buffer;
      Last    : in out Natural;
      N_Attrs : Natural;
      Attrs   : Attr_In_Array;
      Idx     : Attr_Index_Array;
      Error   : out Error_Kind)
   with
     Pre => N_Attrs <= Max_Attrs_Per_Object
       and then Last <= Buf'Last
       and then (Buf'First = 1 or else Last >= Buf'First - 1)
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Encode a version-1 group header with its symbol-table message
   --  plus N_Attrs attribute messages. The header is one block
   --  (at most Max_Write_Header bytes).
   procedure Encode_Group_Header_Attrs
     (Buf        : in out Byte_Buffer;
      Last       : in out Natural;
      Btree_Addr : File_Offset;
      Heap_Addr  : File_Offset;
      N_Attrs    : Natural;
      Attrs      : Attr_In_Array;
      Idx        : Attr_Index_Array;
      Error      : out Error_Kind)
   with
     Pre => N_Attrs <= Max_Attrs_Per_Object
       and then Last <= Buf'Last
       and then (Buf'First = 1 or else Last >= Buf'First - 1)
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Encoded size of one filter pipeline message (0 when no filter,
   --  40 for one filter, 64 for shuffle+deflate). Mirrors libhdf5's
   --  version-1 message: 8-byte header plus 32 bytes per filter.
   function Filter_Message_Size (F : Filter_Kind) return Natural
   with
     Post => Filter_Message_Size'Result in 0 .. 64;

   --  Encode a version-1 dataset header (dataspace, datatype, an
   --  optional v1 filter pipeline message, then a contiguous v3
   --  layout or, when Is_Chunked, a chunked v3 layout naming the
   --  chunk B-tree and the per-dimension chunk sizes) plus N_Attrs
   --  attribute messages. Chunk_Level is 0 .. 9 (deflate only).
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
   with
     Pre => Last <= Buf'Last
       and then (Buf'First = 1 or else Last >= Buf'First - 1)
       and then Rank in 1 .. Max_Dims
       and then D_Size in 1 | 2 | 4 | 8
       and then N_Attrs <= Max_Attrs_Per_Object
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Dense storage (v0.19.0). A group is new-style when it holds
   --  more than Snod_Links links or more than Max_Attrs_Per_Object
   --  inline attributes; a dataset is new-style when its attribute
   --  set is dense. The callers use the same predicates to size the
   --  header image.
   --  Empty groups are new-style too: a symbol-table group needs a
   --  non-empty leaf, while a version-2 header with Link Info and no
   --  link messages is the natural empty form.
   function Group_New_Style (N_Links, N_Attrs : Natural) return Boolean is
     (N_Links = 0
      or else N_Links > Snod_Links
      or else N_Attrs > Max_Inline_Attrs);

   function Dataset_New_Style (N_Attrs : Natural) return Boolean is
     (N_Attrs > Max_Inline_Attrs);

   --  Body sizes without the message header: one Link message body
   --  (version 1, flags 0, one-byte or two-byte name length, name,
   --  target) and one version-3 attribute body (fixed fields, name
   --  with NUL, datatype, four-byte scalar dataspace, value).
   function Link_Body_Size (Name_Len : Natural) return Natural
   with Pre => Name_Len <= Max_Write_Path,
     Post => Link_Body_Size'Result in 11 .. 268;

   function Attr_Body_Size (A : Attr_In) return Natural
   with Pre => A.Name_Len <= Max_Write_Attr_Name
     and then A.Data_Len <= Max_Write_Attr_Data
     and then A.D_Class in Class_Fixed_Point | Class_Floating,
     Post => Attr_Body_Size'Result <= 358;

   --  Managed heap block and B-tree leaf node sizes for a dense set:
   --  powers of two, at least 512, at most 65,536. A result of
   --  65,536 that is still too small is rejected by the encoder.
   function Link_Block_Size (Links : Child_Array; N : Natural) return Natural
   with Pre => N <= Max_Group_Links,
     Post => Link_Block_Size'Result in 512 .. Dense_Write.Max_Block_Bytes;

   function Link_Node_Size (N : Natural) return Natural
   with Pre => N <= Max_Group_Links,
     Post => Link_Node_Size'Result in 512 .. Dense_Write.Max_Node_Bytes;

   function Attr_Block_Size
     (Attrs : Attr_In_Array; Idx : Attr_Index_Array; N : Natural)
      return Natural
   with Pre => N <= Max_Attrs_Per_Object,
     Post => Attr_Block_Size'Result in 512 .. Dense_Write.Max_Block_Bytes;

   function Attr_Node_Size (N : Natural) return Natural
   with Pre => N <= Max_Attrs_Per_Object,
     Post => Attr_Node_Size'Result in 512 .. Dense_Write.Max_Node_Bytes;

   --  Encode a new-style group header: ginfo, linfo, compact link
   --  messages when N_Links <= Snod_Links, inline v3 attributes when
   --  N_Attrs <= Max_Attrs_Per_Object, and otherwise only the ainfo
   --  message naming the dense attribute heap/tree.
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
   with
     Pre => N_Links <= Max_Group_Links
       and then N_Attrs <= Max_Attrs_Per_Object
       and then Last <= Buf'Last
       and then (Buf'First = 1 or else Last >= Buf'First - 1)
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Encode one dense link region: FRHP, FHDB with packed link
   --  bodies, BTHD and one BTLF leaf in Sorted_hash order.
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
   with
     Pre => N_Links in 1 .. Max_Group_Links
       and then Block_Size in 512 .. Dense_Write.Max_Block_Bytes
       and then Node_Size in 512 .. Dense_Write.Max_Node_Bytes
       and then Last <= Buf'Last
       and then (Buf'First = 1 or else Last >= Buf'First - 1)
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Encode one dense attribute region (version-3 bodies in the
   --  heap, type-8 records in the leaf).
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
   with
     Pre => N_Attrs in 1 .. Max_Attrs_Per_Object
       and then Block_Size in 512 .. Dense_Write.Max_Block_Bytes
       and then Node_Size in 512 .. Dense_Write.Max_Node_Bytes
       and then Last <= Buf'Last
       and then (Buf'First = 1 or else Last >= Buf'First - 1)
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Encode a version-2 dataset header: the same dataspace,
   --  datatype, filter and layout bodies as the v1 encoder, plus
   --  inline v3 attributes or an ainfo message for a dense set.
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
   with
     Pre => Last <= Buf'Last
       and then (Buf'First = 1 or else Last >= Buf'First - 1)
       and then Rank in 1 .. Max_Dims
       and then D_Size in 1 | 2 | 4 | 8
       and then N_Attrs <= Max_Attrs_Per_Object
       and then Buf'Last <= Buffer_Index'Last - 16_384;

end Hdf5_Spot.Writer;
