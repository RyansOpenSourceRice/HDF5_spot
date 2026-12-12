--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  Shared object-header message references. An object-header message
--  whose flag bit 1 is set stores one of these records instead of the
--  message body: version 1 carries a local-heap address plus the
--  object-header address, versions 2 and 3 carry a type byte and
--  either an object-header address (committed) or an 8-byte SOHM heap
--  ID (version 3, type 1). Layouts per libhdf5 H5Oshared.c and the
--  HDF5 File Format Specification (see DESIGN.md References).
--
--  This unit is pure decoding only. Resolution (reading the committed
--  target's header and substituting its message) lives in
--  Hdf5_Spot.Groups, which owns the I/O.
--
--  Type byte values: 0 = unshared (never valid in a shared message),
--  1 = stored in the SOHM heap, 2 = committed in another object
--  header, 3 = shareable but stored in this header.

pragma SPARK_Mode (On);

package Hdf5_Spot.Shared is

   --  Committed datatypes may chain (a committed type whose datatype
   --  message is itself committed); four links is well past anything
   --  libhdf5 writes and cuts cycles structurally.
   Max_Depth : constant Positive := 4;

   type Shared_Kind is
     (Shared_None,
      Shared_Sohm,
      Shared_Committed,
      Shared_Here);

   type Shared_Info is record
      Version : Natural;
      Kind    : Shared_Kind;
      Addr    : File_Offset;
      Len     : Natural;
      --  Encoded body length for this version/type. Len <= Size on a
      --  None return.
   end record;

   --  Decode one shared-message record at Buf (Pos .. Pos + Size - 1).
   --  A record that does not fit is Truncated; a reserved type or a
   --  version outside 1 .. 3 is Bad_Version/Bad_Layout. Shared_Sohm
   --  and Shared_Here decode successfully and are the caller's cue to
   --  report Unsupported (they are not silently skipped).
   procedure Parse
     (Buf   : Byte_Buffer;
      Pos   : Buffer_Index;
      Size  : Natural;
      S_Off : Natural;
      S_Len : Natural;
      Info  : out Shared_Info;
      Error : out Error_Kind)
   with
     Pre => Pos >= Buf'First
       and then Size in 2 .. 1_024
       and then Pos + Buffer_Index (Size) - 1 <= Buf'Last
       and then S_Off in 2 | 4 | 8
       and then S_Len in 2 | 4 | 8;

end Hdf5_Spot.Shared;
