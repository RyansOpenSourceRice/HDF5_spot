--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0

with AUnit.Test_Caller;
with AUnit.Assertions; use AUnit.Assertions;
with Interfaces; use Interfaces;
with Hdf5_Spot; use Hdf5_Spot;
with Hdf5_Spot.Attributes;
with Hdf5_Spot.Dataset; use Hdf5_Spot.Dataset;
with Hdf5_Spot.Fixed_Array;
with Hdf5_Spot.Object_Header;
with Hdf5_Spot.Links;
with Hdf5_Spot.Object_Header;

package body V2_Cases is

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
         Buf (Q) := Unsigned_8 (Shift_Right (V, 8 * I) and 16#FF#);
         exit when I = 7;
         Q := Q + 1;
      end loop;
   end Put_LE64;

   --  Store the Jenkins checksum of Buf (1 .. Last - 4) in the last
   --  four bytes, matching the metadata checksum convention.
   procedure Seal (Buf : in out Byte_Buffer; Last : Positive) is
   begin
      Put_LE32
        (Buf, Buffer_Index (Last - 3),
         Jenkins_Lookup3 (Buf (Buf'First .. Buffer_Index (Last - 4))));
   end Seal;

   procedure Test_Jenkins_Twelve (T : in out Case_T) is
      pragma Unreferenced (T);
      B12 : Byte_Buffer (1 .. 12);
      B24 : Byte_Buffer (1 .. 24);
   begin
      for I in B12'Range loop
         B12 (I) := Unsigned_8 (I - 1);
      end loop;
      for I in B24'Range loop
         B24 (I) := Unsigned_8 (I - 1);
      end loop;
      Assert (Jenkins_Lookup3 (B12) = 16#5E4AA593#,
        "12-byte lookup3 vector (tail switch, not a zero tail)");
      Assert (Jenkins_Lookup3 (B24) = 16#9C0ADD53#,
        "24-byte lookup3 vector");
   end Test_Jenkins_Twelve;

   procedure Test_Prefix_Flags (T : in out Case_T) is
      pragma Unreferenced (T);
      B : Byte_Buffer (1 .. 40) := [others => 0];
      Info : Hdf5_Spot.Object_Header.Prefix_Info;
      Error : Error_Kind;
   begin
      B (1 .. 4) := Hdf5_Spot.Object_Header.Header_Magic;
      B (5) := 2;
      --  flags: width 2 (value 1) plus timestamps (bit 5).
      B (6) := 16#21#;
      Put_LE16 (B, 23, 100);
      Hdf5_Spot.Object_Header.Parse_V2_Prefix (B, 1, Info, Error);
      Assert (Error = None, "v2 prefix parses, got " & Error'Image);
      Assert (Info.Prefix_Length = 24, "timestamps add 16 bytes");
      Assert (Info.Chunk0_Size = 100, "chunk size");
      Assert (Info.Total_Length = 128, "prefix + chunk + checksum");
      Assert (not Info.Has_Creation_Order, "no creation order");

      --  flags: width 1, creation order tracked (bit 2), phase
      --  values (bit 4).
      B := [others => 0];
      B (1 .. 4) := Hdf5_Spot.Object_Header.Header_Magic;
      B (5) := 2;
      B (6) := 16#14#;
      B (11) := 7;
      Hdf5_Spot.Object_Header.Parse_V2_Prefix (B, 1, Info, Error);
      Assert (Error = None, "phase prefix parses");
      Assert (Info.Prefix_Length = 11, "phase adds 4 bytes");
      Assert (Info.Chunk0_Size = 7, "small chunk");
      Assert (Info.Has_Creation_Order, "creation order tracked");
   end Test_Prefix_Flags;

   procedure Test_Message_Creation_Order (T : in out Case_T) is
      pragma Unreferenced (T);
      B : Byte_Buffer (1 .. 16) := [others => 0];
      Msg : Hdf5_Spot.Object_Header.V2_Message;
      Done : Boolean;
      Error : Error_Kind;
   begin
      B (1) := 16#0C#;
      Put_LE16 (B, 2, 3);
      B (4) := 16#01#;
      Put_LE16 (B, 5, 9);      --  creation order field
      B (7 .. 9) := [1, 2, 3];
      Hdf5_Spot.Object_Header.Next_V2_Message
        (B, 1, 9, True, Done, Msg, Error);
      Assert (Error = None and then not Done, "message decodes");
      Assert (Msg.M_Type = 16#0C# and then Msg.Size = 3, "type and size");
      Assert (Msg.Data_At = 7, "body after creation order");
      Assert (Msg.Next = 10, "next message position");
   end Test_Message_Creation_Order;

   procedure Test_Checksum (T : in out Case_T) is
      pragma Unreferenced (T);
      B : Byte_Buffer (1 .. 20);
   begin
      for I in B'Range loop
         B (I) := Unsigned_8 (I * 3);
      end loop;
      Seal (B, 20);
      Assert
        (Hdf5_Spot.Object_Header.Checksum_OK (B, 1, 20),
         "checksum validates");
      B (5) := B (5) xor 16#FF#;
      Assert
        (not Hdf5_Spot.Object_Header.Checksum_OK (B, 1, 20),
         "corrupted checksum refused");
   end Test_Checksum;

   procedure Test_Compact_Links (T : in out Case_T) is
      pragma Unreferenced (T);
      B : Byte_Buffer (1 .. 128) := [others => 0];
      Links : Hdf5_Spot.Links.Link_Array;
      Count : Natural;
      Error : Error_Kind;
   begin
      B (1) := 1;
      Put_LE16 (B, 3, 3);
      Put_LE32 (B, 9, 72);
      --  Link Info: undefined heap and name index.
      Put_LE16 (B, 17, Msg_Link_Info);
      Put_LE16 (B, 19, 18);
      for I in 27 .. 42 loop
         B (Buffer_Index (I)) := 16#FF#;
      end loop;
      --  Group Info: version 0, flags 0.
      Put_LE16 (B, 49, Msg_Group_Info);
      Put_LE16 (B, 51, 2);
      --  Link: version 1, flags 0, one-byte name "x", target 5000.
      Put_LE16 (B, 65, Msg_Link);
      Put_LE16 (B, 67, 12);
      B (73) := 1;
      B (75) := 1;
      B (76) := Character'Pos ('x');
      Put_LE64 (B, 77, 5000);
      Hdf5_Spot.Links.List_Compact
        (B, 1, 8, 8, Links, Count, Error);
      Assert (Error = None, "compact links parse, got " & Error'Image);
      Assert (Count = 1, "one link");
      Assert (Links (1).Len = 1 and then Links (1).Name (1) = 'x',
        "name x");
      Assert (Links (1).Target = 5000, "target address");
   end Test_Compact_Links;

   procedure Test_Dense_Links_Refused (T : in out Case_T) is
      pragma Unreferenced (T);
      B : Byte_Buffer (1 .. 128) := [others => 0];
      Links : Hdf5_Spot.Links.Link_Array;
      Count : Natural;
      Error : Error_Kind;
   begin
      B (1) := 1;
      Put_LE16 (B, 3, 1);
      Put_LE32 (B, 9, 32);
      Put_LE16 (B, 17, Msg_Link_Info);
      Put_LE16 (B, 19, 18);
      --  Heap address 16 (defined) means dense storage.
      Put_LE64 (B, 27, 16);
      Hdf5_Spot.Links.List_Compact
        (B, 1, 8, 8, Links, Count, Error);
      Assert (Error = Unsupported, "dense links refused");
   end Test_Dense_Links_Refused;

   procedure Test_Soft_Link_Refused (T : in out Case_T) is
      pragma Unreferenced (T);
      B : Byte_Buffer (1 .. 128) := [others => 0];
      Links : Hdf5_Spot.Links.Link_Array;
      Count : Natural;
      Error : Error_Kind;
   begin
      B (1) := 1;
      Put_LE16 (B, 3, 2);
      Put_LE32 (B, 9, 56);
      Put_LE16 (B, 17, Msg_Link_Info);
      Put_LE16 (B, 19, 18);
      for I in 27 .. 42 loop
         B (Buffer_Index (I)) := 16#FF#;
      end loop;
      Put_LE16 (B, 49, Msg_Link);
      Put_LE16 (B, 51, 13);
      B (57) := 1;
      B (58) := 16#08#;        --  link type present
      B (59) := 1;             --  soft link
      B (60) := 1;             --  name length
      B (61) := Character'Pos ('s');
      Hdf5_Spot.Links.List_Compact
        (B, 1, 8, 8, Links, Count, Error);
      Assert (Error = Unsupported, "soft link refused");
   end Test_Soft_Link_Refused;

   procedure Test_Layout_V5_Single (T : in out Case_T) is
      pragma Unreferenced (T);
      Hdr : Byte_Buffer (1 .. 256) := [others => 0];
      View : Dataset_View;
      Error : Error_Kind;
   begin
      Hdr (1) := 1;
      Put_LE16 (Hdr, 3, 4);
      Put_LE32 (Hdr, 9, 112);
      --  Dataspace v2: rank 1, flags 1, type 1, dims 8/8.
      Put_LE16 (Hdr, 17, Msg_Dataspace);
      Put_LE16 (Hdr, 19, 20);
      Hdr (25) := 2;
      Hdr (26) := 1;
      Hdr (27) := 1;
      Hdr (28) := 1;
      Put_LE64 (Hdr, 29, 8);
      Put_LE64 (Hdr, 37, 8);
      --  Datatype: little-endian int32.
      Put_LE16 (Hdr, 49, Msg_Datatype);
      Put_LE16 (Hdr, 51, 8);
      Hdr (57) := 16#10#;
      Put_LE32 (Hdr, 61, 4);
      --  Layout v5: chunked, flags 2 (single filtered), 2 dims,
      --  1-byte widths, dims 8 and 4, single-chunk index, stored
      --  32, mask 0, address 5000.
      Put_LE16 (Hdr, 65, Msg_Data_Layout);
      Put_LE16 (Hdr, 67, 28);
      Hdr (73) := 5;
      Hdr (74) := Layout_Chunked;
      Hdr (75) := 2;
      Hdr (76) := 2;
      Hdr (77) := 1;
      Hdr (78) := 8;
      Hdr (79) := 4;
      Hdr (80) := 1;
      Put_LE64 (Hdr, 81, 32);
      Put_LE64 (Hdr, 93, 5000);
      --  Filter pipeline v2: one deflate, level 4.
      Put_LE16 (Hdr, 105, Msg_Filter_Pipeline);
      Put_LE16 (Hdr, 107, 12);
      Hdr (113) := 2;
      Hdr (114) := 1;
      Put_LE16 (Hdr, 115, 1);
      Put_LE16 (Hdr, 117, 1);
      Put_LE16 (Hdr, 119, 1);
      Put_LE32 (Hdr, 121, 4);

      Locate (Hdr (1 .. 128), 1, 8, 8, View, Error);
      Assert (Error = None, "v5 single locates, got " & Error'Image);
      Assert (View.Is_Chunked, "chunked");
      Assert (View.Chunk_Index = Index_Single, "single-chunk index");
      Assert (View.Index_Addr = 5000, "single address");
      Assert (View.Single_Stored = 32, "stored size");
      Assert (View.Layout_Version = 5, "layout version 5");
      Assert (View.Chunk_Count = 1, "one chunk");
      Assert (View.Chunk_Bytes = 32, "32 logical bytes");
      Assert (View.Is_Filtered and then View.Has_Deflate, "deflate");
   end Test_Layout_V5_Single;

   procedure Make_Fixed_Array_View
     (View : out Dataset_View; Filtered : Boolean)
   is
   begin
      View :=
        (Rank        => 1,
         Dims        => [1 => 8, others => 0],
         Max_Dims_Arr => [1 => 8, others => 0],
         Unlimited   => [others => False],
         Total_Elems => 8,
         Datatype    =>
           (Class_Code => Class_Fixed_Point, Elem_Size => 4,
            Big_Endian => False),
         Data_Offset => 0,
         Data_Size   => 32,
         Is_Chunked  => True,
         Is_Compact  => False,
         Compact_Offset => 0,
         Chunk_Dims  => [1 => 2, others => 0],
         Is_Filtered => Filtered,
         Has_Shuffle => False,
         Has_Deflate => Filtered,
         Chunk_Index => Index_Fixed_Array,
         Index_Addr  => 1000,
         Index_Page_Bits => 10,
         Chunk_Count => 4,
         Chunk_Bytes => 8,
         Single_Stored => 0,
         Layout_Version => 5,
         Fill        => Default_Fill);
   end Make_Fixed_Array_View;

   procedure Test_Fixed_Array_V5 (T : in out Case_T) is
      pragma Unreferenced (T);
      H : Byte_Buffer (1 .. 64) := [others => 0];
      B : Byte_Buffer (1 .. 128) := [others => 0];
      Info : Hdf5_Spot.Fixed_Array.Header_Info;
      Raw  : Chunk_Raw;
      Error : Error_Kind;
   begin
      H (1 .. 4) := [Character'Pos ('F'), Character'Pos ('A'),
                     Character'Pos ('H'), Character'Pos ('D')];
      H (6) := 0;            --  unfiltered client
      H (7) := 8;            --  entry size
      H (8) := 10;           --  page bits
      Put_LE64 (H, 9, 4);
      Put_LE64 (H, 17, 1000);
      Seal (H, 28);
      Hdf5_Spot.Fixed_Array.Parse_Header (H, 1, 8, 8, Info, Error);
      Assert (Error = None, "FAHD parses, got " & Error'Image);

      B (1 .. 4) := [Character'Pos ('F'), Character'Pos ('A'),
                     Character'Pos ('D'), Character'Pos ('B')];
      B (6) := 0;
      Put_LE64 (B, 7, 500);
      for I in 0 .. 3 loop
         Put_LE64 (B, Buffer_Index (15 + I * 8),
           Unsigned_64 (2000 + I * 8));
      end loop;
      Seal (B, 50);
      Assert (Hdf5_Spot.Object_Header.Checksum_OK (B, 1, 50),
        "FADB block checksum");
      for I in 0 .. 3 loop
         Hdf5_Spot.Fixed_Array.Parse_Entry
           (B, Buffer_Index (15 + I * 8), 8, 0, False, Raw, Error);
         Assert (Error = None, "FA entry " & I'Image);
         Assert (Raw.Addr = Unsigned_64 (2000 + I * 8),
           "address " & I'Image);
      end loop;
      Assert (Info.Max_Entries = 4, "four entries");
   end Test_Fixed_Array_V5;

   procedure Test_Fixed_Array_V4_Filtered (T : in out Case_T) is
      pragma Unreferenced (T);
      H : Byte_Buffer (1 .. 64) := [others => 0];
      B : Byte_Buffer (1 .. 128) := [others => 0];
      Info : Hdf5_Spot.Fixed_Array.Header_Info;
      Raw  : Chunk_Raw;
      Error : Error_Kind;
   begin
      H (1 .. 4) := [Character'Pos ('F'), Character'Pos ('A'),
                     Character'Pos ('H'), Character'Pos ('D')];
      H (6) := 1;            --  filtered client
      H (7) := 14;           --  offset + 2-byte size + mask
      H (8) := 10;
      Put_LE64 (H, 9, 4);
      Put_LE64 (H, 17, 1000);
      Seal (H, 28);
      Hdf5_Spot.Fixed_Array.Parse_Header (H, 1, 8, 8, Info, Error);
      Assert (Error = None, "v4 FAHD parses, got " & Error'Image);

      B (1 .. 4) := [Character'Pos ('F'), Character'Pos ('A'),
                     Character'Pos ('D'), Character'Pos ('B')];
      B (6) := 1;
      Put_LE64 (B, 7, 500);
      for I in 0 .. 3 loop
         Put_LE64 (B, Buffer_Index (15 + I * 14),
           Unsigned_64 (2000 + I * 16));
         Put_LE16 (B, Buffer_Index (23 + I * 14),
           Unsigned_16 (10 + I));
      end loop;
      Seal (B, 74);
      for I in 0 .. 3 loop
         Hdf5_Spot.Fixed_Array.Parse_Entry
           (B, Buffer_Index (15 + I * 14), 8, 2, True, Raw, Error);
         Assert (Error = None, "v4 FA entry " & I'Image);
         Assert (Raw.Addr = Unsigned_64 (2000 + I * 16),
           "v4 address " & I'Image);
         Assert (Raw.Stored_Size = Unsigned_64 (10 + I),
           "v4 stored " & I'Image);
      end loop;
      Assert (Info.Entry_Size = 14, "v4 filtered entry size");
   end Test_Fixed_Array_V4_Filtered;

   procedure Test_Attribute_V3_Scalar (T : in out Case_T) is
      pragma Unreferenced (T);
      B : Byte_Buffer (1 .. 64) := [others => 0];
      Class : Unsigned_8;
      Elem : Positive;
      D_Pos : Buffer_Index;
      D_Len : Natural;
      Error : Error_Kind;
   begin
      --  v3: ver, flags, name/dtype/dspace sizes, charset, then the
      --  name and unpadded descriptions.
      B (1) := 3;
      Put_LE16 (B, 3, 2);
      Put_LE16 (B, 5, 12);
      Put_LE16 (B, 7, 4);
      B (9) := 0;
      B (10) := Character'Pos ('a');
      B (11) := 0;
      B (12 .. 23) :=
        [16#10#, 16#08#, 0, 0, 4, 0, 0, 0, 0, 0, 16#20#, 0];
      B (24 .. 27) := [2, 0, 0, 0];
      Put_LE32 (B, 28, 11);
      Hdf5_Spot.Attributes.Attr_Value_At
        (B, 1, 31, Class, Elem, D_Pos, D_Len, Error);
      Assert (Error = None, "v3 scalar attribute parses, got "
        & Error'Image);
      Assert (Class = Class_Fixed_Point and then Elem = 4, "int32");
      Assert (D_Pos = 28 and then D_Len = 4, "inline value");
      Assert (Get_U32_LE (B, D_Pos) = 11, "value 11");
   end Test_Attribute_V3_Scalar;

   function Suite return Access_Test_Suite is
      S : constant Access_Test_Suite := New_Suite;
   begin
      S.Add_Test (Runner.Create
        ("jenkins multiple of twelve", Test_Jenkins_Twelve'Access));
      S.Add_Test (Runner.Create
        ("v2 prefix flags", Test_Prefix_Flags'Access));
      S.Add_Test (Runner.Create
        ("v2 message creation order", Test_Message_Creation_Order'Access));
      S.Add_Test (Runner.Create
        ("v2 chunk checksum", Test_Checksum'Access));
      S.Add_Test (Runner.Create
        ("compact links", Test_Compact_Links'Access));
      S.Add_Test (Runner.Create
        ("dense links refused", Test_Dense_Links_Refused'Access));
      S.Add_Test (Runner.Create
        ("soft link refused", Test_Soft_Link_Refused'Access));
      S.Add_Test (Runner.Create
        ("layout v5 single chunk", Test_Layout_V5_Single'Access));
      S.Add_Test (Runner.Create
        ("fixed array v5", Test_Fixed_Array_V5'Access));
      S.Add_Test (Runner.Create
        ("fixed array v4 filtered", Test_Fixed_Array_V4_Filtered'Access));
      S.Add_Test (Runner.Create
        ("attribute v3 scalar", Test_Attribute_V3_Scalar'Access));
      return S;
   end Suite;

end V2_Cases;
