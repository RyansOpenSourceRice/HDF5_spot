--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  Version-2 object headers (HDF5 1.10+ "latest" format): the OHDR
--  prefix, packed 4-byte message headers (with the optional two-byte
--  creation order), OCHK continuation blocks, and the Jenkins
--  lookup3 checksum that covers each chunk. Pure parsing only; the
--  caller owns I/O and the normalized v1-shaped image that the
--  existing Symbol/Dataset/Attributes walkers consume.
--
--  Layouts per the HDF5 File Format Specification IV.A.1.b and
--  IV.A.2.q (see DESIGN.md References).

pragma SPARK_Mode (On);


package Hdf5_Spot.Object_Header is

   Header_Magic : constant Byte_Buffer (1 .. 4) :=
     [Character'Pos ('O'), Character'Pos ('H'),
      Character'Pos ('D'), Character'Pos ('R')];

   Chunk_Magic : constant Byte_Buffer (1 .. 4) :=
     [Character'Pos ('O'), Character'Pos ('C'),
      Character'Pos ('H'), Character'Pos ('K')];

   type Prefix_Info is record
      Flags              : Unsigned_8;
      Prefix_Length      : Natural;
      --  Bytes from the signature through the chunk-size field.
      Chunk0_Size        : Natural;
      --  Size of chunk 0's message area (checksum excluded).
      Total_Length       : Natural;
      --  Prefix_Length + Chunk0_Size + 4 (the trailing checksum).
      Has_Creation_Order : Boolean;
      --  Header flag bit 2: every message carries a 2-byte order.
   end record;

   --  Parse the fixed prefix of an OHDR v2 header. Buf (Pos ..) must
   --  hold at least the signature, version, flags, optional fields
   --  and the chunk-size field. Over-cap sizes are Unsupported, short
   --  reads Truncated, a non-OHDR signature Bad_Signature and a
   --  non-2 version Bad_Version.
   procedure Parse_V2_Prefix
     (Buf   : Byte_Buffer;
      Pos   : Buffer_Index;
      Info  : out Prefix_Info;
      Error : out Error_Kind)
   with
     Pre => Pos >= Buf'First
       and then Pos + 5 <= Buf'Last
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  One packed v2 message. Data_At points at the first body byte and
   --  Next at the first byte after the body (inside the chunk, or
   --  one past its end for a body that ends the chunk).
   type V2_Message is record
      M_Type : Unsigned_16;
      Size   : Natural;
      Flags  : Unsigned_8;
      Data_At : Buffer_Index;
      Next   : Buffer_Index;
   end record;

   --  Decode the next message in a v2 chunk whose message area is
   --  Buf (.. Area_End), inclusive. Done is set when the area is
   --  exhausted or the remaining bytes form a gap (fewer than the
   --  4-byte message prefix, as the format allows). Error is
   --  Truncated when a prefix or body crosses Area_End.
   procedure Next_V2_Message
     (Buf                : Byte_Buffer;
      P                  : Buffer_Index;
      Area_End           : Buffer_Index;
      Has_Creation_Order : Boolean;
      Done               : out Boolean;
      Msg                : out V2_Message;
      Error              : out Error_Kind)
   with
     Pre => P >= Buf'First
       and then P <= Buf'Last + 1
       and then Area_End >= Buf'First
       and then Area_End <= Buf'Last
       and then Buf'Last <= Buffer_Index'Last - 70_000;

   --  True when the normalized header image contains the given
   --  message type. Used to distinguish new-style (Link Info) from
   --  old-style (Symbol Table) groups without misreading a dense
   --  group as empty.
   function Has_Message
     (Buf     : Byte_Buffer;
      Hdr_Pos : Buffer_Index;
      Msg     : Unsigned_16) return Boolean
   with
     Pre => Hdr_Pos >= Buf'First
       and then Hdr_Pos + 23 <= Buf'Last + 1
       and then Buf'Last <= Buffer_Index'Last - 70_000;

   --  True when the trailing 4 bytes of Buf (Pos .. Pos + Len - 1)
   --  equal Jenkins lookup3 over the preceding Len - 4 bytes.
   function Checksum_OK
     (Buf : Byte_Buffer;
      Pos : Buffer_Index;
      Len : Natural) return Boolean
   with
     Pre => Len in 5 .. Buf'Length
       and then Pos >= Buf'First
       and then Pos <= Buf'Last
       and then Buffer_Index (Len) <= Buf'Last - Pos + 1
       and then Buf'Last <= Buffer_Index'Last - 16_384;

end Hdf5_Spot.Object_Header;
