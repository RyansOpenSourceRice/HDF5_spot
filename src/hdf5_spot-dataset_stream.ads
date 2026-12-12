--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  Streaming dataset reader: emits the logical elements of a
--  contiguous or chunked dataset as row-major byte runs through a
--  caller-supplied sink. Chunked reads use Hdf5_Spot.Chunks (any
--  index kind, any chunk count), copy only the valid part of a
--  partial-edge chunk, and stream unfiltered chunks in bounded
--  segments. Filtered chunks are decompressed one at a time and
--  cached while their rows are emitted. Unwritten chunks emit the
--  dataset's fill value (zero by default), matching libhdf5.
--
--  Memory is O(one chunk buffer + one row segment); no dataset-sized
--  allocation. SPARK_Mode is Off because the sink and file I/O live
--  outside SPARK; every metadata parser is SPARK-On.

pragma SPARK_Mode (Off);

with Hdf5_Spot.Stream_File;
with Hdf5_Spot.Dataset;

package Hdf5_Spot.Dataset_Stream is

   generic
      with procedure Put (Data : Byte_Buffer);
   procedure Read
     (H            : Stream_File.Handle;
      View         : Dataset.Dataset_View;
      Header_Image : Byte_Buffer;
      S_Off        : Natural;
      S_Len        : Natural;
      Error        : out Error_Kind)
   with
     Pre => Header_Image'Last <= Buffer_Index'Last - 16_384;
   --  Header_Image is the normalized image the view was parsed from.
   --  Compact datasets read their inline bytes from it (at
   --  View.Compact_Offset); contiguous and chunked datasets ignore it,
   --  but callers must still pass a buffer with at least one byte.

end Hdf5_Spot.Dataset_Stream;
