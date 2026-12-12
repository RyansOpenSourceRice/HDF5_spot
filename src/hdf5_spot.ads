--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  Root package for the Hdf5_Spot library.
--  Common scalar types, the HDF5 file signature, fixed-size chunk
--  buffers, 64-bit file offsets, and the shared error model.
--  Streaming-first: no unit in this library ever loads a whole file;
--  callers pass fixed-size chunks plus absolute file offsets.

pragma SPARK_Mode (On);

with Interfaces; use Interfaces;

package Hdf5_Spot is

   --  Scratch chunk used for all metadata parses. The index subtype
   --  stops Max_Chunk_Size short of Positive'Last so that
   --  Pos + Need can never overflow: Pos <= Buffer_Index'Last and
   --  Need <= Max_Chunk_Size always fit in Integer. Buffers up to
   --  ~2 GiB minus one chunk remain addressable.
   Max_Chunk_Size : constant Natural := 16#100000#;

   subtype Buffer_Index is
     Positive range 1 .. Positive'Last - Max_Chunk_Size;

   type Byte_Buffer is array (Buffer_Index range <>) of Unsigned_8;

   --  Absolute byte offset into an HDF5 file. 64 bits cover the
   --  500 TiB scale goal with headroom (max ~16 EiB).
   subtype File_Offset is Unsigned_64;

   --  HDF5 file signature: 89 'H' 'D' 'F' 0D 0A 1A 0A.
   Signature : constant Byte_Buffer (1 .. 8) :=
     [16#89#, 16#48#, 16#44#, 16#46#,
      16#0D#, 16#0A#, 16#1A#, 16#0A#];

   Signature_Size : constant Positive := 8;

   --  Superblock versions this library accepts (v1 was never used).
   Min_Superblock_Version : constant Unsigned_8 := 0;
   Max_Superblock_Version : constant Unsigned_8 := 3;

   --  Object-header message types handled by the reader/writer.
   Msg_Dataspace    : constant Unsigned_16 := 16#0001#;
   Msg_Datatype     : constant Unsigned_16 := 16#0003#;
   Msg_Data_Layout  : constant Unsigned_16 := 16#0008#;
   Msg_Continuation : constant Unsigned_16 := 16#0010#;

   --  Datatype classes (low nibble of the class/version byte).
   Class_Fixed_Point : constant Unsigned_8 := 0;
   Class_Floating    : constant Unsigned_8 := 1;

   --  Symbol-table message type (old-style group links).
   Msg_Symbol_Table : constant Unsigned_16 := 16#0011#;

   --  New-style group messages (object header v2).
   Msg_Link_Info      : constant Unsigned_16 := 16#0002#;
   Msg_Link           : constant Unsigned_16 := 16#0006#;
   Msg_Group_Info     : constant Unsigned_16 := 16#000A#;
   Msg_Attribute_Info : constant Unsigned_16 := 16#0015#;

   --  Data layout classes (layout message, versions 3/4/5).
   Layout_Compact    : constant Unsigned_8 := 0;
   Layout_Contiguous : constant Unsigned_8 := 1;
   Layout_Chunked    : constant Unsigned_8 := 2;
   Layout_Virtual    : constant Unsigned_8 := 3;

   --  Filter pipeline message (only shuffle/deflate supported).
   Msg_Filter_Pipeline : constant Unsigned_16 := 16#000B#;

   --  Fill value message (dataset creation property, 0x0005).
   Msg_Fill_Value : constant Unsigned_16 := 16#0005#;

   --  Attribute message type (names + scalar values, v0.4.0).
   Msg_Attribute : constant Unsigned_16 := 16#000C#;

   --  Streaming chunk cap for dataset element reads.
   Max_Read_Chunk : constant Natural := 16#100000#;

   --  Stored-size cap for one filtered chunk (v0.10.0). Deflate can
   --  expand incompressible data: zlib's compressBound(1 MiB) is at
   --  most Max_Read_Chunk + 1,061 bytes on every supported zlib
   --  (newer versions: +333), so +4 KiB covers the worst case and
   --  keeps decompression buffers fixed.
   Max_Stored_Chunk : constant Natural := Max_Read_Chunk + 4_096;

   --  Default normalized-header image size. Measured format maximum:
   --  a 65,776-byte v1 header or v2 chunk 0, plus the 16-byte fake
   --  v1 prefix and 8-byte message alignment. The low-level reader
   --  caps at the caller's buffer length instead, so callers can
   --  choose a smaller image for a tighter memory profile; this
   --  constant is the convenience default used by the examples, the
   --  C API, and the high-level group routines.
   Max_Header_Image : constant Natural := 69_632;

   --  Open-file table size for the C API / stream backend.
   Max_Open_Files : constant Positive := 16;

   type Error_Kind is
     (None,
      Truncated,
      Bad_Signature,
      Bad_Version,
      Bad_Offset,
      Bad_Checksum,
      Bad_Layout,
      Unsupported,
      No_Space,
      Io_Error,
      Not_Open,
      Bad_Handle,
      Too_Many_Open,
      Not_Found);

   function Has_Signature (Buf : Byte_Buffer) return Boolean is
     (Buf'Length >= Signature_Size
      and then Buf (Buf'First .. Buf'First + Signature_Size - 1)
        = Signature)
   with
     Pre  => Buf'First <= Positive'Last - Signature_Size,
     Inline;

   --  Little-endian decoders. HDF5 metadata is little-endian on disk.
   --  Preconditions are written addition-first so the check itself
   --  cannot overflow (Buffer_Index leaves Max_Chunk_Size headroom).
   function Get_U16_LE (Buf : Byte_Buffer; Pos : Buffer_Index)
     return Unsigned_16 is
     (Unsigned_16 (Buf (Pos))
      or Shift_Left (Unsigned_16 (Buf (Pos + 1)), 8))
   with
     Pre => Pos >= Buf'First and then Pos + 1 <= Buf'Last,
     Inline;

   function Get_U32_LE (Buf : Byte_Buffer; Pos : Buffer_Index)
     return Unsigned_32 is
     (Unsigned_32 (Get_U16_LE (Buf, Pos))
      or Shift_Left (Unsigned_32 (Get_U16_LE (Buf, Pos + 2)), 16))
   with
     Pre => Pos >= Buf'First and then Pos + 3 <= Buf'Last,
     Inline;

   function Get_U64_LE (Buf : Byte_Buffer; Pos : Buffer_Index)
     return Unsigned_64 is
     (Unsigned_64 (Get_U32_LE (Buf, Pos))
      or Shift_Left (Unsigned_64 (Get_U32_LE (Buf, Pos + 4)), 32))
   with
     Pre => Pos >= Buf'First and then Pos + 7 <= Buf'Last,
     Inline;

   --  Sized-offset decoder: Size_Of_Offsets is 2/4/8 in practice
   --  (1 accepted so callers never need a special case).
   function Get_Offset_LE
     (Buf : Byte_Buffer; Pos : Buffer_Index; Size : Natural)
      return Unsigned_64 is
     (case Size is
        when 1 => Unsigned_64 (Buf (Pos)),
        when 2 => Unsigned_64 (Get_U16_LE (Buf, Pos)),
        when 4 => Unsigned_64 (Get_U32_LE (Buf, Pos)),
        when 8 => Get_U64_LE (Buf, Pos),
        when others => 0)
   with
     Pre => Size in 1 | 2 | 4 | 8
       and then Pos >= Buf'First
       and then Pos + Size <= Buf'Last + 1,
     Inline;

   --  Little-endian encoders (writer mirror of the decoders above).
   --  Preconditions are written addition-first, as with the getters.
   procedure Put_U16_LE
     (Buf : in out Byte_Buffer; Pos : Buffer_Index; V : Unsigned_16)
   with
     Pre => Pos >= Buf'First and then Pos + 1 <= Buf'Last,
     Inline;

   procedure Put_U32_LE
     (Buf : in out Byte_Buffer; Pos : Buffer_Index; V : Unsigned_32)
   with
     Pre => Pos >= Buf'First and then Pos + 3 <= Buf'Last,
     Inline;

   procedure Put_U64_LE
     (Buf : in out Byte_Buffer; Pos : Buffer_Index; V : Unsigned_64)
   with
     Pre => Pos >= Buf'First and then Pos + 7 <= Buf'Last,
     Inline;

   --  Sized-offset encoder: Size_Of_Offsets is 2/4/8 in practice.
   procedure Put_Offset_LE
     (Buf  : in out Byte_Buffer;
      Pos  : Buffer_Index;
      V    : Unsigned_64;
      Size : Natural)
   with
     Pre => Size in 2 | 4 | 8
       and then Pos >= Buf'First
       and then Pos + Size <= Buf'Last + 1,
     Inline;

   --  Jenkins lookup3 hash (hashlittle, initval 0) over Buf: the
   --  checksum for version-2 superblocks. Pinned by a third-party
   --  file vector in the AUnit suite. Buf must hold at least one
   --  byte (empty hashes are defined but never needed here, and the
   --  bound keeps every cursor inside Buffer_Index).
   function Jenkins_Lookup3 (Buf : Byte_Buffer) return Unsigned_32
   with
     Pre => Buf'Length >= 1
       and then Buf'Last <= Buffer_Index'Last - 16_384,
     Inline;

end Hdf5_Spot;
