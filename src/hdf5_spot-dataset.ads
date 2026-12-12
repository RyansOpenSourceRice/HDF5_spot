--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  Dataset locator: walks a version-1 object header chunk, extracts
--  the dataspace (current and maximum dimensions), datatype
--  (class/size/order), data-layout message, and fill value, and
--  produces a Dataset_View describing how the dataset is stored.
--  Contiguous layouts resolve directly; chunked layouts (v3 v1
--  B-tree, and v4/v5 Single Chunk, Implicit, Fixed Array, Extensible
--  Array and v2 B-tree) record the index kind and address for the
--  streaming chunk cursor in Hdf5_Spot.Chunks. Partial-edge chunk
--  shapes are accepted; chunk counts are Unsigned_64 and have no
--  fixed cap. Supported filters are shuffle and deflate (single or
--  shuffle+deflate, mask zero); compact and other filtered layouts
--  report Unsupported (see SPECIFICATION).

pragma SPARK_Mode (On);

package Hdf5_Spot.Dataset is

   Max_Dims : constant Positive := 8;

   type Dim_Array is array (Positive range 1 .. Max_Dims) of Unsigned_64;

   type Datatype_Info is record
      Class_Code : Unsigned_8;
      Elem_Size  : Positive;
      Big_Endian : Boolean;
   end record;

   --  Raw on-disk chunk record, decoded by an index structure before
   --  the cursor adds origins and logical extents.
   type Chunk_Raw is record
      Addr        : File_Offset;
      Stored_Size : Unsigned_64;
      Filter_Mask : Unsigned_32;
      Defined     : Boolean;
   end record;

   --  One chunk as reported by an index structure. Origin is the
   --  element origin of the chunk; the stored chunk always covers
   --  the full chunk shape, while Logical_Bytes is the part inside
   --  the current dataspace (the last chunk in a dimension may be
   --  partial). Stored_Size is the on-disk size: the logical size
   --  for unfiltered chunks, the compressed size for filtered ones.
   --  Defined is False for an unwritten chunk (fill value).
   type Chunk_Entry is record
      Origin        : Dim_Array;
      Logical_Bytes : Unsigned_64;
      Addr          : File_Offset;
      Stored_Size   : Unsigned_64;
      Filter_Mask   : Unsigned_32;
      Defined       : Boolean;
   end record;

   --  How a layout locates its chunks. v3 layouts use the v1 B-tree;
   --  v4/v5 layouts select one of the modern index types.
   type Chunk_Index_Kind is
     (Index_None,
      Index_Implicit,
      Index_V1_Btree,
      Index_Single,
      Index_Fixed_Array,
      Index_Extensible_Array,
      Index_V2_Btree);

   Max_Fill_Bytes : constant Positive := 8;

   type Fill_Array is array (Positive range 1 .. Max_Fill_Bytes)
     of Unsigned_8;

   --  Fill value semantics (message 0x0005, versions 2 and 3).
   --  Known is False when the message could not be interpreted; a
   --  dataset with no holes still reads. Defined is False for the
   --  library default, which is zero bytes for the numeric subset.
   type Fill_Info is record
      Known   : Boolean;
      Defined : Boolean;
      Len     : Natural;
      Value   : Fill_Array;
   end record;

   type Bool_Array is array (Positive range 1 .. Max_Dims) of Boolean;

   type Dataset_View is record
      Rank        : Natural;
      Dims        : Dim_Array;
      Max_Dims_Arr : Dim_Array;
      Unlimited   : Bool_Array;
      Total_Elems : Unsigned_64;
      Datatype    : Datatype_Info;
      Data_Offset : File_Offset;
      Data_Size   : Unsigned_64;
      Is_Chunked  : Boolean;
      Is_Compact  : Boolean;
      Compact_Offset : Natural;
      --  Compact datasets store their bytes inline in the layout
      --  message. Compact_Offset is the 0-based byte offset of those
      --  bytes from the start of the normalized header image the
      --  view was parsed from; Data_Size is the byte count. A
      --  compact view is never chunked and Data_Offset stays 0.
      Chunk_Dims  : Dim_Array;
      Is_Filtered : Boolean;
      Has_Shuffle : Boolean;
      Has_Deflate : Boolean;
      Chunk_Index : Chunk_Index_Kind;
      Index_Addr  : File_Offset;
      Index_Page_Bits : Natural;
      Chunk_Count : Unsigned_64;
      Chunk_Bytes : Unsigned_64;
      Single_Stored : Unsigned_64;
      Layout_Version : Natural;
      Fill        : Fill_Info;
   end record;

   function Valid_Datatype (D : Datatype_Info) return Boolean is
     ((D.Class_Code = Class_Fixed_Point
       or else D.Class_Code = Class_Floating)
      and then D.Elem_Size in 1 | 2 | 4 | 8
      and then not D.Big_Endian)
   with Inline;

   function Default_Fill return Fill_Info is
     ((Known => True, Defined => False, Len => 0, Value => [others => 0]));

   --  Number of chunks in the current dataspace: the product of
   --  ceil(Dims (D) / Chunk_Dims (D)). Zero when the view is not
   --  chunked or a chunk dimension is zero; overflow saturates to
   --  Unsigned_64'Last (Locate rejects that earlier).
   function Grid_Count
     (Dims : Dim_Array; Chunk_Dims : Dim_Array; Rank : Natural)
      return Unsigned_64;

   --  Logical byte length of one chunk at Origin (a partial edge
   --  chunk is shorter than Chunk_Bytes).
   function Chunk_Logical_Bytes
     (View : Dataset_View; Origin : Dim_Array) return Unsigned_64;

   --  Row-major linear chunk index for a chunk origin. Pre: the
   --  origin is aligned to the chunk grid.
   function Linear_Index
     (View : Dataset_View; Origin : Dim_Array) return Unsigned_64;

   --  Walk the messages of one version-1 object header held in Buf.
   --  Hdr_Pos points at the header version byte (16-byte prefix:
   --  version, reserved, count, refcount, size, reserved). Contiguous
   --  layouts of LE integer/float datasets resolve directly; chunked
   --  layouts set Is_Chunked and record the index kind, address and
   --  chunk shape for the streaming cursor (Data_Offset stays 0
   --  until a chunk read). Filter pipeline messages carrying only
   --  shuffle and/or deflate set Is_Filtered/Has_Shuffle/Has_Deflate;
   --  any other filter yields Unsupported (never a raise, never a
   --  misread).
   --  Dataspace dimensions are length-sized: current sizes, then all
   --  maxima when the flag is set; an all-ones maximum is unlimited.
   --  Permutation indices are Unsupported. The chunk should span the
   --  header block; the walk stops with Truncated if a message is
   --  not fully inside. Messages above 1 KiB are Unsupported except a
   --  compact layout, whose inline data is bounded by the format at
   --  65,535 message bytes.
   procedure Locate
     (Buf     : Byte_Buffer;
      Hdr_Pos : Buffer_Index;
      S_Off   : Natural;
      S_Len   : Natural;
      View    : out Dataset_View;
      Error   : out Error_Kind)
   with
     Pre => S_Off in 2 | 4 | 8
       and then S_Len in 2 | 4 | 8
       and then Hdr_Pos >= Buf'First
       and then Hdr_Pos + 23 <= Buf'Last + 1
       and then Buf'Last <= Buffer_Index'Last - 70_000;

   --  Parse one filter pipeline message body (type 0x000B, version 1)
   --  at Msg_Pos with body length Msg_Size. Accepts only shuffle
   --  (ID 2) and deflate (ID 1), in order shuffle then deflate, each
   --  at most once, flags 0 or 1, names empty or the standard
   --  "shuffle"/"deflate" NUL strings, deflate level 0 .. 9,
   --  shuffle element size equal to Elem_Size. Anything else is
   --  Unsupported (never a misread). Buf must hold the whole header
   --  chunk; the caller guarantees Msg_Pos + Msg_Size fits.
   procedure Parse_Filter_Pipeline
     (Buf         : Byte_Buffer;
      Msg_Pos     : Buffer_Index;
      Msg_Size    : Natural;
      Elem_Size   : Natural;
      Has_Shuffle : out Boolean;
      Has_Deflate : out Boolean;
      Error       : out Error_Kind)
   with
     Pre => Elem_Size in 1 | 2 | 4 | 8
       and then Msg_Pos >= Buf'First
       and then Msg_Size in 8 .. 120
       and then Msg_Pos + Buffer_Index (Msg_Size) <= Buf'Last + 1
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Streaming plan: split [Offset, Offset + Size) into caller-sized
   --  chunks. Yields the next (At, Len) segment; Done when the range
   --  is exhausted. Pure cursor math, no I/O, no allocation.
   type Read_Cursor is record
      Next_At   : File_Offset;
      Remaining : Unsigned_64;
   end record;

   function Start_Reads
     (Offset : File_Offset; Size : Unsigned_64) return Read_Cursor is
     ((Next_At => Offset, Remaining => Size))
   with Inline;

   function Is_Done (Cur : Read_Cursor) return Boolean is
     (Cur.Remaining = 0)
   with Inline;

   procedure Next_Segment
     (Cur     : in out Read_Cursor;
      Want    : Natural;
      Seg_Offset : out File_Offset;
      Len     : out Natural;
      Error   : out Error_Kind)
   with
     Pre  => Want in 1 .. Max_Read_Chunk,
     Post => (if Error = None then Len in 1 .. Want);

end Hdf5_Spot.Dataset;
