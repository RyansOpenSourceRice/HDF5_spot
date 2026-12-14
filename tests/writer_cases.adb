--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0

with AUnit.Test_Caller;
with AUnit.Assertions; use AUnit.Assertions;
with Interfaces; use Interfaces;
with Hdf5_Spot; use Hdf5_Spot;
with Hdf5_Spot.Dataset; use Hdf5_Spot.Dataset;
with Hdf5_Spot.Attributes;
with Hdf5_Spot.Filters;
with Hdf5_Spot.Groups;
with Hdf5_Spot.Chunks;
with Hdf5_Spot.Stream_File;
with Hdf5_Spot.Superblock; use Hdf5_Spot.Superblock;
with Hdf5_Spot.Symbol; use Hdf5_Spot.Symbol;
with Hdf5_Spot.Writer; use Hdf5_Spot.Writer;
with Hdf5_Spot.V1_Chunk_Tree;
with System;

package body Writer_Cases is

   --  Empty attribute sets for the pre-v0.8.0 planner/creation cases.
   subtype Principal_Attrs is Hdf5_Spot.Writer.Attr_In_Array;
   subtype Spec_Attrs is Hdf5_Spot.Groups.Attr_Spec_Array;
   No_Attrs : constant Principal_Attrs :=
     [others =>
        (Target_Len => 0, Target => [others => 0],
         Name_Len => 0, Name => [others => 0],
         D_Class => 0, D_Flags => 0, D_Size => 0,
         Data_Len => 0, Data => [others => 0])];
   No_Stored : constant Chunk_Size_Array := [others => 0];
   No_First  : constant Chunk_First_Array := [1 => 1, others => 0];
   No_Attrs_Specs : constant Spec_Attrs :=
     [others =>
        (Target_Len => 0, Target => [others => ' '],
         Name_Len => 0, Name => [others => ' '],
         D_Class => 0, D_Flags => 0, D_Size => 0,
         Data => [others => 0])];

   package Runner is new AUnit.Test_Caller (Case_T);

   procedure Test_Jenkins_Vector (T : in out Case_T) is
      pragma Unreferenced (T);
      --  First 44 bytes of a real v2 superblock (h5py file):
      --  checksum must equal the stored trailing word.
      Sb : constant Byte_Buffer (1 .. 44) :=
        [16#89#, 16#48#, 16#44#, 16#46#,
         16#0D#, 16#0A#, 16#1A#, 16#0A#,
         16#02#, 16#08#, 16#08#, 16#00#,
         16#00#, 16#00#, 16#00#, 16#00#,
         16#00#, 16#00#, 16#00#, 16#00#,
         16#FF#, 16#FF#, 16#FF#, 16#FF#,
         16#FF#, 16#FF#, 16#FF#, 16#FF#,
         16#18#, 16#08#, 16#00#, 16#00#,
         16#00#, 16#00#, 16#00#, 16#00#,
         16#30#, 16#00#, 16#00#, 16#00#,
         16#00#, 16#00#, 16#00#, 16#00#];
   begin
      Assert (Jenkins_Lookup3 (Sb) = 16#F8AD1FB8#,
        "third-party checksum vector");
   end Test_Jenkins_Vector;

   procedure Test_Superblock_Bytes (T : in out Case_T) is
      pragma Unreferenced (T);
      Buf   : Byte_Buffer (1 .. 512) := [others => 0];
      Head  : Byte_Buffer (1 .. 48) := [others => 0];
      Last  : Natural := 0;
      Super : Superblock_View;
      Error : Error_Kind;
      Sum   : Unsigned_32;
   begin
      Encode_Superblock (Head, Last, 1224, 48, Error);
      Assert (Error = None, "encode ok, got " & Error'Image);
      Assert (Last = 48, "48 bytes");
      Assert (Head (1 .. 8) = Signature, "signature");
      Assert (Head (9) = 2, "version 2");
      Assert (Head (10) = 8 and then Head (11) = 8, "sizes 8/8");
      Buf (1 .. 48) := Head;
      Parse (Buf, Buf'First, Super, Error);
      Assert (Error = None, "reader parses it, got " & Error'Image);
      Assert (Super.Version = 2, "version round trip");
      Assert (Super.Size_Of_Offsets = 8, "offset size");
      Assert (Super.Size_Of_Lengths = 8, "length size");
      Assert (Super.End_Of_File_Address = 1224, "eof round trip");
      Assert (Super.Root_Header_Address = 48, "root round trip");
      Sum := Jenkins_Lookup3 (Head (1 .. 44));
      Assert (Sum = Get_U32_LE (Head, 45), "checksum covers head");
   end Test_Superblock_Bytes;

   procedure Test_Plan_Layout (T : in out Case_T) is
      pragma Unreferenced (T);
      Dims   : Dim_Array := [others => 0];
      Layout : File_Layout;
      Error  : Error_Kind;
   begin
      Dims (1) := 4;
      Dims (2) := 6;
      Plan_Dataset_File (5, 2, Dims, 0, 16#08#, 4, 96, Layout, Error);
      Assert (Error = None, "plan ok, got " & Error'Image);
      Assert (Layout.Root_Addr = 48, "root");
      Assert (Layout.Btree_Addr = 88, "btree");
      Assert (Layout.Snod_Addr = 88 + 544, "snod");
      Assert (Layout.Heap_Addr = 88 + 544 + 328, "heap");
      Assert (Layout.Heap_Seg = 88 + 544 + 328 + 32, "heap segment");
      Assert (Layout.Heap_Seg_Len = 8 + 8 + 16, "segment size");
      Assert (Layout.Dset_Addr = 88 + 544 + 328 + 32 + 32, "dataset");
      Assert (Layout.Data_Addr = 88 + 544 + 328 + 32 + 32 + 104,
        "data");
      Assert (Layout.Data_Size = 96, "data size");
      Assert (Layout.Eof_At = 88 + 544 + 328 + 32 + 32 + 104 + 96,
        "eof");
      Assert (Layout.Meta_End = Layout.Data_Addr, "meta end");
   end Test_Plan_Layout;

   procedure Test_Heap_Bytes (T : in out Case_T) is
      pragma Unreferenced (T);
      Buf   : Byte_Buffer (1 .. 64) := [others => 0];
      Last  : Natural := 0;
      Head  : Heap_Head;
      Name  : Byte_Buffer (1 .. Max_Name_Len);
      Len   : Natural;
      Error : Error_Kind;
   begin
      Encode_Heap (Buf, Last, "hi", 500, Error);
      Assert (Error = None, "encode ok, got " & Error'Image);
      Assert (Buf (1 .. 4) = Heap_Signature, "HEAP sig");
      Parse_Heap_Head (Buf, Buf'First, 8, 8, Head, Error);
      Assert (Error = None, "reader parses it");
      Assert (Head.Data_Size = 8 + 8 + 16, "segment size");
      Assert (Head.Data_Addr = 500, "segment address");
      Heap_Name (Buf (41 .. 48), Name, Len, Error);
      Assert (Error = None and then Len = 2, "name found");
      Assert (Name (1) = Character'Pos ('h')
        and then Name (2) = Character'Pos ('i'), "hi bytes");
   end Test_Heap_Bytes;

   procedure Test_Btree_Bytes (T : in out Case_T) is
      pragma Unreferenced (T);
      Buf   : Byte_Buffer (1 .. 544) := [others => 0];
      Last  : Natural := 0;
      Head  : Btree_Head;
      Key   : Unsigned_64;
      Child : File_Offset;
      Error : Error_Kind;
   begin
      Encode_Btree_1 (Buf, Last, 632, 8, Error);
      Assert (Error = None, "encode ok, got " & Error'Image);
      Assert (Last = 544, "K-sized node");
      Assert (Buf (1 .. 4) = Btree_Signature, "TREE sig");
      Parse_Btree_Head (Buf, Buf'First, 8, 8, Head, Error);
      Assert (Error = None, "reader parses it");
      Assert (Head.Node_Type = 0 and then Head.Level = 0
        and then Head.Entries_Used = 1, "leaf, one entry");
      Btree_Entry (Buf, Buf'First, 0, 1, 8, 8, Key, Child, Error);
      Assert (Error = None and then Key = 0 and then Child = 632,
        "key 0, child snod");
      Assert (Get_Offset_LE (Buf, 41, 8) = 8, "key1 is name offset");
   end Test_Btree_Bytes;

   procedure Test_Snod_Bytes (T : in out Case_T) is
      pragma Unreferenced (T);
      Buf   : Byte_Buffer (1 .. 328) := [others => 0];
      Last  : Natural := 0;
      Count : Natural;
      Name_Off : Unsigned_64;
      Hdr   : File_Offset;
      Cache : Unsigned_8;
      Error : Error_Kind;
   begin
      Encode_Snod_1 (Buf, Last, 8, 728, Error);
      Assert (Error = None, "encode ok, got " & Error'Image);
      Assert (Last = 328, "K-sized node");
      Assert (Buf (1 .. 4) = Snod_Signature, "SNOD sig");
      Parse_Snod_Head (Buf, Buf'First, 8, Count, Error);
      Assert (Error = None and then Count = 1, "one entry");
      Snod_Entry (Buf, Buf'First, 0, 1, 8, Name_Off, Hdr, Cache, Error);
      Assert (Error = None, "entry parses");
      Assert (Name_Off = 8 and then Hdr = 728 and then Cache = 0,
        "name, header, no cache");
   end Test_Snod_Bytes;

   procedure Test_Dataset_Header (T : in out Case_T) is
      pragma Unreferenced (T);
      Buf   : Byte_Buffer (1 .. 256) := [others => 0];
      Last  : Natural := 0;
      Dims  : Dim_Array := [others => 0];
      View  : Dataset_View;
      Error : Error_Kind;
   begin
      Dims (1) := 4;
      Dims (2) := 6;
      Encode_Dataset_Header
        (Buf, Last, 2, Dims, 0, 16#08#, 4, 1128, 96, Error);
      Assert (Error = None, "encode ok, got " & Error'Image);
      Locate (Buf (1 .. Last), Buf'First, 8, 8, View, Error);
      Assert (Error = None, "reader locates it, got " & Error'Image);
      Assert (View.Rank = 2, "rank 2");
      Assert (View.Dims (1) = 4 and then View.Dims (2) = 6, "dims");
      Assert (View.Datatype.Class_Code = Class_Fixed_Point
        and then View.Datatype.Elem_Size = 4, "int32 le");
      Assert (View.Data_Offset = 1128 and then View.Data_Size = 96,
        "data range");
   end Test_Dataset_Header;

   procedure Test_Refusals (T : in out Case_T) is
      pragma Unreferenced (T);
      Dims   : Dim_Array := [others => 0];
      Layout : File_Layout;
      Error  : Error_Kind;
   begin
      Dims (1) := 4;
      Dims (2) := 6;
      Plan_Dataset_File (0, 2, Dims, 0, 16#08#, 4, 96, Layout, Error);
      Assert (Error = Bad_Layout, "empty name rejected");
      Plan_Dataset_File (300, 2, Dims, 0, 16#08#, 4, 96, Layout, Error);
      Assert (Error = Bad_Layout, "long name rejected");
      Dims (1) := 0;
      Plan_Dataset_File (5, 2, Dims, 0, 16#08#, 4, 96, Layout, Error);
      Assert (Error = Bad_Layout, "zero dim rejected");
      Dims (1) := 4;
      Plan_Dataset_File (5, 2, Dims, 0, 16#08#, 4, 95, Layout, Error);
      Assert (Error = Bad_Layout, "size mismatch rejected");
      Plan_Dataset_File (5, 2, Dims, 9, 16#08#, 4, 96, Layout, Error);
      Assert (Error = Unsupported, "bad class refused");
      Plan_Dataset_File (5, 2, Dims, 1, 16#20#, 2, 96, Layout, Error);
      Assert (Error = Unsupported, "half float refused");
      Plan_Dataset_File (5, 2, Dims, 1, 16#00#, 4, 96, Layout, Error);
      Assert (Error = Unsupported, "flag mismatch refused");
      declare
         Small : Byte_Buffer (1 .. 40) := [others => 0];
         S_Last : Natural := 0;
      begin
         Encode_Superblock (Small, S_Last, 100, 48, Error);
         Assert (Error = No_Space, "small buffer refused");
      end;
   end Test_Refusals;

   procedure Test_Round_Trip_File (T : in out Case_T) is
      pragma Unreferenced (T);
      Dims  : Dim_Array := [others => 0];
      Total : constant := 257 * 1024;
      Data  : Byte_Buffer (1 .. Total * 4);
      Got   : Byte_Buffer (1 .. Total * 4);
      Head  : Byte_Buffer (1 .. 512) := [others => 0];
      Super : Superblock_View;
      Addr  : File_Offset;
      Hdr   : Byte_Buffer (1 .. 4096);
      Hdr_Total : Natural;
      View  : Dataset_View;
      Cur   : Read_Cursor;
      Seg_At : File_Offset;
      Seg_Len : Natural;
      Seg_Err : Error_Kind;
      Off     : Natural := 0;
      H     : Hdf5_Spot.Stream_File.Handle;
      Error : Error_Kind;
   begin
      --  257 x 1024 int32 values: two streaming chunks through
      --  the writer, one segment plan back through the reader.
      Dims (1) := 257;
      Dims (2) := 1024;
      for I in 1 .. Total loop
         Data (4 * I - 3) := Unsigned_8 (I mod 251);
         Data (4 * I - 2) := 0;
         Data (4 * I - 1) := 0;
         Data (4 * I) := 0;
      end loop;
      Hdf5_Spot.Groups.Create_Dataset_File
        ("test_write_tmp.h5", "big", 2, Dims, 0, 16#08#, 4,
         Data, Error);
      Assert (Error = None, "write ok, got " & Error'Image);
      Hdf5_Spot.Stream_File.Open_Read ("test_write_tmp.h5", H, Error);
      Assert (Error = None, "reopen ok");
      Hdf5_Spot.Stream_File.Read_At (H, 0, Head, Error);
      Assert (Error = None, "head read ok");
      Parse (Head, Head'First, Super, Error);
      Assert (Error = None and then Super.Version = 2,
        "v2 superblock round trip");
      Hdf5_Spot.Groups.Resolve_Path
        (H, Super.Root_Header_Address,
         Super.Size_Of_Offsets, Super.Size_Of_Lengths,
         "/big", Addr, Error);
      Assert (Error = None, "resolve ok, got " & Error'Image);
      Hdf5_Spot.Groups.Read_Header
        (H, Addr, Super.Size_Of_Offsets, Super.Size_Of_Lengths,
         Hdr, Hdr_Total, Error);
      Assert (Error = None, "header ok");
      Locate (Hdr (1 .. Hdr_Total), Hdr'First,
        Super.Size_Of_Offsets, Super.Size_Of_Lengths, View, Error);
      Assert (Error = None, "locate ok, got " & Error'Image);
      Assert (View.Data_Size = Data'Length, "size round trip");
      Cur := Start_Reads (View.Data_Offset, View.Data_Size);
      Got := [others => 0];
      Off := 0;
      while not Is_Done (Cur) loop
         Next_Segment (Cur, Max_Read_Chunk, Seg_At, Seg_Len, Seg_Err);
         exit when Seg_Err /= None;
         Hdf5_Spot.Stream_File.Read_At
           (H, Seg_At,
            Got (Got'First + Off .. Got'First + Off + Seg_Len - 1), Error);
         exit when Error /= None;
         Off := Off + Seg_Len;
      end loop;
      Hdf5_Spot.Stream_File.Close (H);
      Assert (Seg_Err = None and then Error = None, "stream ok");
      Assert (Got = Data, "bytes round trip");
   end Test_Round_Trip_File;

   procedure Test_Plan_Multi (T : in out Case_T) is
      pragma Unreferenced (T);
      use Hdf5_Spot.Writer;
      G : Group_In_Array;
      D : Dataset_In_Array;
      L : Multi_Layout;
      Error : Error_Kind;
      procedure Set_Path (T : out Path_Bytes; S : String) is
      begin
         T := [others => 0];
         for I in 1 .. S'Length loop
            T (I) := Unsigned_8 (Character'Pos (S (S'First + I - 1)));
         end loop;
      end Set_Path;
   begin
      for I in G'Range loop
         G (I) := (Len => 0, Text => [others => 0]);
      end loop;
      for I in D'Range loop
         D (I) :=
           (Path_Len => 0, Path => [others => 0], Rank => 0,
            Dims => [others => 0], D_Class => 0, D_Flags => 0,
            D_Size => 0, Data_Len => 0,
            Chunk_Rank => 0, Chunk_Dims => [others => 0],
         Chunk_Filter => Hdf5_Spot.Writer.Filter_None,
         Chunk_Level => 0);
      end loop;
      G (1) := (Len => 3, Text => [others => 0]);
      Set_Path (G (1).Text, "grp");
      G (2) := (Len => 7, Text => [others => 0]);
      Set_Path (G (2).Text, "grp/sub");
      D (1).Path_Len := 8;
      Set_Path (D (1).Path, "dset_i32");
      D (1).Rank := 2;
      D (1).Dims (1) := 4;
      D (1).Dims (2) := 6;
      D (1).D_Class := Class_Fixed_Point;
      D (1).D_Flags := Order_Signed_LE;
      D (1).D_Size := 4;
      D (1).Data_Len := 96;
      D (2).Path_Len := 9;
      Set_Path (D (2).Path, "grp/gdata");
      D (2).Rank := 2;
      D (2).Dims (1) := 4;
      D (2).Dims (2) := 6;
      D (2).D_Class := Class_Fixed_Point;
      D (2).D_Flags := Order_Signed_LE;
      D (2).D_Size := 4;
      D (2).Data_Len := 96;
      D (3).Path_Len := 13;
      Set_Path (D (3).Path, "grp/sub/fdata");
      D (3).Rank := 1;
      D (3).Dims (1) := 8;
      D (3).D_Class := Class_Floating;
      D (3).D_Flags := Order_Float_LE;
      D (3).D_Size := 8;
      D (3).Data_Len := 64;
      Plan_Multi_File (2, G, 3, D, 0, No_Attrs, No_Stored, No_First, L, Error);
      Assert (Error = None, "multi plan ok, got " & Error'Image);
      Assert (L.N_Groups = 3, "root + 2 groups");
      Assert (L.N_Datasets = 3, "3 datasets");
      Assert (L.Meta_End <= File_Offset (Max_Write_Meta),
        "meta bounded");
      Assert (L.Eof_At = L.Meta_End + 256, "eof after values");
      Assert (L.Groups (1).N_Links = 2, "root 2 links");
      Assert (L.Groups (2).N_Links = 2, "grp 2 links");
      Assert (L.Groups (3).N_Links = 1, "sub 1 link");
      Assert (L.Groups (2).Links (2).Is_Group, "sub link is group");
      Assert (not L.Groups (2).Links (1).Is_Group,
        "gdata link is dataset");
      Assert (L.Groups (2).Links (2).Child_Btree /= 0,
        "group cache btree set");
   end Test_Plan_Multi;

   procedure Test_Multi_Encoders (T : in out Case_T) is
      pragma Unreferenced (T);
      use Hdf5_Spot.Writer;
      Links : Child_Array;
      Buf : Byte_Buffer (1 .. 4096) := [others => 0];
      Last : Natural := 0;
      Error : Error_Kind;
      N1 : Path_Bytes := [others => 0];
      N2 : Path_Bytes := [others => 0];
   begin
      N1 (1) := Unsigned_8 (Character'Pos ('b'));
      N2 (1) := Unsigned_8 (Character'Pos ('a'));
      Links (1) :=
        (Name_Len => 1, Name => N1, Heap_Off => 8,
         Child_Addr => 1000, Is_Group => False,
         Has_Symbol_Table => False, Child_Btree => 0, Child_Heap => 0);
      Links (2) :=
        (Name_Len => 1, Name => N2, Heap_Off => 16,
         Child_Addr => 2000, Is_Group => False,
         Has_Symbol_Table => False, Child_Btree => 0, Child_Heap => 0);
      for I in 3 .. Snod_Links loop
         Links (I) :=
           (Name_Len => 0, Name => [others => 0], Heap_Off => 0,
            Child_Addr => 0, Is_Group => False,
            Has_Symbol_Table => False, Child_Btree => 0, Child_Heap => 0);
      end loop;
      --  Planner sorts children by name; encoder writes given order.
      Encode_Snod_N (Buf, Last, Links, 2, Error);
      Assert (Error = None, "snod_n ok");
      Assert (Buf (1) = 16#53#, "SNOD magic");
      Assert (Get_U16_LE (Buf, 7) = 2, "2 entries used");
      declare
         H_Start : constant Natural := Last + 1;
      begin
         Encode_Heap_Multi (Buf, Last, Links, 2, 5000, 40, Error);
         Assert (Error = None, "heap_multi ok, got " & Error'Image);
         Assert (Buf (Buffer_Index (H_Start)) = 16#48#,
           "HEAP magic at second block");
      end;
   end Test_Multi_Encoders;

   procedure Test_Multi_Refusals (T : in out Case_T) is
      pragma Unreferenced (T);
      use Hdf5_Spot.Writer;
      G : Group_In_Array;
      D : Dataset_In_Array;
      L : Multi_Layout;
      Error : Error_Kind;
      procedure Set_Path (T : out Path_Bytes; S : String) is
      begin
         T := [others => 0];
         for I in 1 .. S'Length loop
            T (I) := Unsigned_8 (Character'Pos (S (S'First + I - 1)));
         end loop;
      end Set_Path;
   begin
      for I in G'Range loop
         G (I) := (Len => 0, Text => [others => 0]);
      end loop;
      for I in D'Range loop
         D (I) :=
           (Path_Len => 0, Path => [others => 0], Rank => 0,
            Dims => [others => 0], D_Class => 0, D_Flags => 0,
            D_Size => 0, Data_Len => 0,
            Chunk_Rank => 0, Chunk_Dims => [others => 0],
         Chunk_Filter => Hdf5_Spot.Writer.Filter_None,
         Chunk_Level => 0);
      end loop;
      --  Duplicate dataset paths are malformed.
      D (1).Path_Len := 1;
      Set_Path (D (1).Path, "a");
      D (1).Rank := 1;
      D (1).Dims (1) := 1;
      D (1).D_Class := Class_Fixed_Point;
      D (1).D_Flags := Order_Signed_LE;
      D (1).D_Size := 1;
      D (1).Data_Len := 1;
      D (2) := D (1);
      Plan_Multi_File (0, G, 2, D, 0, No_Attrs, No_Stored, No_First, L, Error);
      Assert (Error = Bad_Layout, "dup paths malformed");
      --  Empty explicit group with no children is Unsupported.
      G (1).Len := 3;
      Set_Path (G (1).Text, "lonely");
      D (2).Path_Len := 1;
      Set_Path (D (2).Path, "b");
      Plan_Multi_File (1, G, 2, D, 0, No_Attrs, No_Stored, No_First, L, Error);
      Assert (Error = None, "empty group accepted, got " & Error'Image);
      Assert (L.Groups (2).New_Style, "empty group is new-style");
      --  Nine datasets in root exceed the 8-link SNOD child.
      for I in 1 .. 8 loop
         D (I).Path_Len := 2;
         D (I).Path (1) := Unsigned_8 (Character'Pos ('d'));
         D (I).Path (2) := Unsigned_8 (48 + I);
         D (I).Rank := 1;
         D (I).Dims (1) := 1;
         D (I).D_Class := Class_Fixed_Point;
         D (I).D_Flags := Order_Signed_LE;
         D (I).D_Size := 1;
         D (I).Data_Len := 1;
      end loop;
      Plan_Multi_File (0, G, 8, D, 0, No_Attrs, No_Stored, No_First, L, Error);
      Assert (Error = None, "8 links fit, got " & Error'Image);
   end Test_Multi_Refusals;

   procedure Test_Multi_Round_Trip (T : in out Case_T) is
      pragma Unreferenced (T);
      use Hdf5_Spot.Groups;
      G : Group_Name_Array;
      Specs : Dataset_Spec_Array;
      D1 : Byte_Buffer (1 .. 96) := [others => 0];
      D2 : Byte_Buffer (1 .. 64) := [others => 0];
      H : Hdf5_Spot.Stream_File.Handle;
      Head : Byte_Buffer (1 .. 512) := [others => 0];
      Super : Superblock_View;
      Addr : File_Offset;
      Hdr : Byte_Buffer (1 .. 4096);
      Hdr_Total : Natural;
      View : Dataset_View;
      Got : Byte_Buffer (1 .. 96) := [others => 0];
      Error : Error_Kind;
   begin
      for I in G'Range loop
         G (I) := (Len => 0, Text => [others => ' ']);
      end loop;
      G (1) := (Len => 3, Text => ['g', 'r', 'p', others => ' ']);
      for I in Specs'Range loop
         Specs (I) :=
           (Path_Len => 0, Path => [others => ' '], Rank => 0,
            Dims => [others => 0], D_Class => 0, D_Flags => 0,
            D_Size => 0, Data_Addr => System.Null_Address,
            Data_Len => 0, Chunk_Rank => 0,
            Chunk_Dims => [others => 0],
         Chunk_Filter => Hdf5_Spot.Writer.Filter_None,
         Chunk_Level => 0);
      end loop;
      for I in 1 .. 24 loop
         D1 (Buffer_Index ((I - 1) * 4 + 1)) := Unsigned_8 (I);
      end loop;
      for I in 1 .. 8 loop
         D2 (Buffer_Index ((I - 1) * 8 + 1)) := Unsigned_8 (I);
      end loop;
      Specs (1) :=
        (Path_Len => 8, Path => ['d', 's', 'e', 't', '_', 'i', '3',
          '2', others => ' '],
         Rank => 2, Dims => [4, 6, others => 0],
         D_Class => Class_Fixed_Point, D_Flags => 16#08#,
         D_Size => 4, Data_Addr => D1'Address, Data_Len => 96,
         Chunk_Rank => 0, Chunk_Dims => [others => 0],
         Chunk_Filter => Hdf5_Spot.Writer.Filter_None,
         Chunk_Level => 0);
      Specs (2) :=
        (Path_Len => 13,
         Path => ['g', 'r', 'p', '/', 's', 'u', 'b', '/', 'f', 'd',
           'a', 't', 'a', others => ' '],
         Rank => 1, Dims => [8, others => 0],
         D_Class => Class_Fixed_Point, D_Flags => 16#08#,
         D_Size => 8, Data_Addr => D2'Address, Data_Len => 64,
         Chunk_Rank => 0, Chunk_Dims => [others => 0],
         Chunk_Filter => Hdf5_Spot.Writer.Filter_None,
         Chunk_Level => 0);
      Create_Multi_File ("test_multi_tmp.h5", 1, G, 2, Specs, 0, No_Attrs_Specs, Error);
      Assert (Error = None, "multi write ok, got " & Error'Image);
      Hdf5_Spot.Stream_File.Open_Read ("test_multi_tmp.h5", H, Error);
      Assert (Error = None, "reopen ok");
      Hdf5_Spot.Stream_File.Read_At (H, 0, Head, Error);
      Assert (Error = None, "head ok");
      Parse (Head, Head'First, Super, Error);
      Assert (Error = None and then Super.Version = 2, "v2 root");
      Hdf5_Spot.Groups.Resolve_Path
        (H, Super.Root_Header_Address, Super.Size_Of_Offsets,
         Super.Size_Of_Lengths, "/grp/sub/fdata", Addr, Error);
      Assert (Error = None, "nested resolve ok, got " & Error'Image);
      Hdf5_Spot.Groups.Read_Header
        (H, Addr, Super.Size_Of_Offsets, Super.Size_Of_Lengths,
         Hdr, Hdr_Total, Error);
      Assert (Error = None, "nested header ok");
      Locate (Hdr (1 .. Hdr_Total), Hdr'First,
        Super.Size_Of_Offsets, Super.Size_Of_Lengths, View, Error);
      Assert (Error = None, "nested locate ok, got " & Error'Image);
      Assert (View.Data_Size = 64, "nested size");
      Hdf5_Spot.Stream_File.Read_At
        (H, View.Data_Offset, Got (1 .. 64), Error);
      Assert (Error = None, "nested value ok");
      Assert (Got (1 .. 64) = D2, "nested bytes round trip");
      Hdf5_Spot.Stream_File.Close (H);
   end Test_Multi_Round_Trip;


   Jenkins_Case : aliased Runner.Test_Case;
   Sb_Case      : aliased Runner.Test_Case;
   Plan_Case    : aliased Runner.Test_Case;
   Heap_Case    : aliased Runner.Test_Case;
   Btree_Case   : aliased Runner.Test_Case;
   Snod_Case    : aliased Runner.Test_Case;
   Dset_Case    : aliased Runner.Test_Case;
   Rej_Case     : aliased Runner.Test_Case;
   Rt_Case      : aliased Runner.Test_Case;
   PlanM_Case   : aliased Runner.Test_Case;
   EncM_Case    : aliased Runner.Test_Case;
   RejM_Case    : aliased Runner.Test_Case;
   RtM_Case     : aliased Runner.Test_Case;
   ChunkPlan_Case : aliased Runner.Test_Case;
   ChunkRej_Case  : aliased Runner.Test_Case;
   ChunkRt_Case   : aliased Runner.Test_Case;
   FiltPlan_Case  : aliased Runner.Test_Case;
   FiltRej_Case   : aliased Runner.Test_Case;
   FiltRt_Case    : aliased Runner.Test_Case;
   AttrPlan_Case : aliased Runner.Test_Case;
   AttrRej_Case  : aliased Runner.Test_Case;
   AttrRt_Case   : aliased Runner.Test_Case;
   TreeGeom_Case : aliased Runner.Test_Case;
   Tree100_Case  : aliased Runner.Test_Case;
   StreamPlan_Case : aliased Runner.Test_Case;
   NodeCodec_Case  : aliased Runner.Test_Case;

   procedure Test_Attr_Plan (T : in out Case_T) is
      pragma Unreferenced (T);
      G : Group_In_Array;
      D : Dataset_In_Array;
      A : Attr_In_Array := No_Attrs;
      L0, L1 : Multi_Layout;
      Error : Error_Kind;
   begin
      for I in G'Range loop
         G (I) := (Len => 0, Text => [others => 0]);
      end loop;
      for I in D'Range loop
         D (I) :=
           (Path_Len => 0, Path => [others => 0], Rank => 0,
            Dims => [others => 0], D_Class => 0, D_Flags => 0,
            D_Size => 0, Data_Len => 0,
            Chunk_Rank => 0, Chunk_Dims => [others => 0],
         Chunk_Filter => Hdf5_Spot.Writer.Filter_None,
         Chunk_Level => 0);
      end loop;
      G (1).Len := 3;
      G (1).Text (1 .. 3) :=
        [Unsigned_8 (Character'Pos ('g')),
         Unsigned_8 (Character'Pos ('r')),
         Unsigned_8 (Character'Pos ('p'))];
      D (1).Path_Len := 8;
      D (1).Path (1 .. 8) :=
        [Unsigned_8 (Character'Pos ('g')),
         Unsigned_8 (Character'Pos ('r')),
         Unsigned_8 (Character'Pos ('p')),
         Unsigned_8 (Character'Pos ('/')),
         Unsigned_8 (Character'Pos ('d')),
         Unsigned_8 (Character'Pos ('s')),
         Unsigned_8 (Character'Pos ('e')),
         Unsigned_8 (Character'Pos ('t'))];
      D (1).Rank := 1;
      D (1).Dims (1) := 4;
      D (1).D_Class := Class_Fixed_Point;
      D (1).D_Flags := Order_Signed_LE;
      D (1).D_Size := 4;
      D (1).Data_Len := 16;

      Plan_Multi_File (1, G, 1, D, 0, No_Attrs, No_Stored, No_First, L0, Error);
      Assert (Error = None, "attr baseline plan ok");

      A (1).Name_Len := 7;
      A (1).Name (1 .. 7) :=
        [Unsigned_8 (Character'Pos ('v')),
         Unsigned_8 (Character'Pos ('e')),
         Unsigned_8 (Character'Pos ('r')),
         Unsigned_8 (Character'Pos ('s')),
         Unsigned_8 (Character'Pos ('i')),
         Unsigned_8 (Character'Pos ('o')),
         Unsigned_8 (Character'Pos ('n'))];
      A (1).D_Class := Class_Fixed_Point;
      A (1).D_Flags := Order_Signed_LE;
      A (1).D_Size := 4;
      A (1).Data_Len := 4;
      A (1).Data (1 .. 4) := [7, 0, 0, 0];
      A (2) := A (1);
      A (2).Target_Len := 3;
      A (2).Target (1 .. 3) :=
        [Unsigned_8 (Character'Pos ('g')),
         Unsigned_8 (Character'Pos ('r')),
         Unsigned_8 (Character'Pos ('p'))];
      A (2).Name_Len := 5;
      A (2).Name (1 .. 5) :=
        [Unsigned_8 (Character'Pos ('l')),
         Unsigned_8 (Character'Pos ('e')),
         Unsigned_8 (Character'Pos ('v')),
         Unsigned_8 (Character'Pos ('e')),
         Unsigned_8 (Character'Pos ('l'))];
      A (2).D_Size := 2;
      A (2).Data_Len := 2;
      A (2).Data (1 .. 2) := [3, 0];
      A (3) := A (1);
      A (3).Target_Len := 8;
      A (3).Target (1 .. 8) :=
        [Unsigned_8 (Character'Pos ('g')),
         Unsigned_8 (Character'Pos ('r')),
         Unsigned_8 (Character'Pos ('p')),
         Unsigned_8 (Character'Pos ('/')),
         Unsigned_8 (Character'Pos ('d')),
         Unsigned_8 (Character'Pos ('s')),
         Unsigned_8 (Character'Pos ('e')),
         Unsigned_8 (Character'Pos ('t'))];
      A (3).Name_Len := 5;
      A (3).Name (1 .. 5) :=
        [Unsigned_8 (Character'Pos ('s')),
         Unsigned_8 (Character'Pos ('c')),
         Unsigned_8 (Character'Pos ('a')),
         Unsigned_8 (Character'Pos ('l')),
         Unsigned_8 (Character'Pos ('e'))];
      A (3).D_Class := Class_Floating;
      A (3).D_Flags := Order_Float_LE;
      A (3).D_Size := 8;
      A (3).Data_Len := 8;

      Assert (Attribute_Message_Size (A (1)) = 56, "root attr size 56");
      Assert (Attribute_Message_Size (A (2)) = 56, "group attr size 56");
      Assert (Attribute_Message_Size (A (3)) = 64, "dset attr size 64");

      Plan_Multi_File (1, G, 1, D, 3, A, No_Stored, No_First, L1, Error);
      Assert (Error = None, "attr plan ok, got " & Error'Image);
      Assert (L1.Groups (1).N_Attrs = 1, "root one attr");
      Assert (L1.Groups (2).N_Attrs = 1, "grp one attr");
      Assert (L1.Datasets (1).N_Attrs = 1, "dset one attr");
      Assert (L1.Meta_End = L0.Meta_End + 176,
        "metadata grew by the three messages");
   end Test_Attr_Plan;

   procedure Test_Attr_Refusals (T : in out Case_T) is
      pragma Unreferenced (T);
      G : Group_In_Array;
      D : Dataset_In_Array;
      A : Attr_In_Array := No_Attrs;
      L : Multi_Layout;
      Error : Error_Kind;
   begin
      for I in G'Range loop
         G (I) := (Len => 0, Text => [others => 0]);
      end loop;
      for I in D'Range loop
         D (I) :=
           (Path_Len => 0, Path => [others => 0], Rank => 0,
            Dims => [others => 0], D_Class => 0, D_Flags => 0,
            D_Size => 0, Data_Len => 0,
            Chunk_Rank => 0, Chunk_Dims => [others => 0],
         Chunk_Filter => Hdf5_Spot.Writer.Filter_None,
         Chunk_Level => 0);
      end loop;
      D (1).Path_Len := 4;
      D (1).Path (1 .. 4) :=
        [Unsigned_8 (Character'Pos ('d')),
         Unsigned_8 (Character'Pos ('s')),
         Unsigned_8 (Character'Pos ('e')),
         Unsigned_8 (Character'Pos ('t'))];
      D (1).Rank := 1;
      D (1).Dims (1) := 2;
      D (1).D_Class := Class_Fixed_Point;
      D (1).D_Flags := Order_Signed_LE;
      D (1).D_Size := 4;
      D (1).Data_Len := 8;
      A (1).Name_Len := 1;
      A (1).Name (1) := Unsigned_8 (Character'Pos ('a'));
      A (1).D_Class := Class_Fixed_Point;
      A (1).D_Flags := Order_Signed_LE;
      A (1).D_Size := 4;
      A (1).Data_Len := 4;

      --  Unknown target.
      A (1).Target_Len := 7;
      A (1).Target (1 .. 7) :=
        [Unsigned_8 (Character'Pos ('m')),
         Unsigned_8 (Character'Pos ('i')),
         Unsigned_8 (Character'Pos ('s')),
         Unsigned_8 (Character'Pos ('s')),
         Unsigned_8 (Character'Pos ('i')),
         Unsigned_8 (Character'Pos ('n')),
         Unsigned_8 (Character'Pos ('g'))];
      Plan_Multi_File (0, G, 1, D, 1, A, No_Stored, No_First, L, Error);
      Assert (Error = Bad_Layout, "unknown target refused");

      --  Duplicate name on the same target.
      A (1).Target_Len := 0;
      A (2) := A (1);
      Plan_Multi_File (0, G, 1, D, 2, A, No_Stored, No_First, L, Error);
      Assert (Error = Bad_Layout, "duplicate name refused");

      --  Value length must equal the element size.
      A (2) := A (1);
      A (1).Data_Len := 3;
      Plan_Multi_File (0, G, 1, D, 1, A, No_Stored, No_First, L, Error);
      Assert (Error = Bad_Layout, "short value refused");
      A (1).Data_Len := 4;

      --  Float width and class are bounded.
      A (1).D_Class := Class_Floating;
      A (1).D_Size := 2;
      A (1).Data_Len := 2;
      Plan_Multi_File (0, G, 1, D, 1, A, No_Stored, No_First, L, Error);
      Assert (Error = Unsupported, "float16 refused");
      A (1).D_Class := 9;
      A (1).D_Size := 4;
      A (1).Data_Len := 4;
      Plan_Multi_File (0, G, 1, D, 1, A, No_Stored, No_First, L, Error);
      Assert (Error = Unsupported, "unknown class refused");

      --  Nine attributes on one object exceed the per-object cap.
      A (1).D_Class := Class_Fixed_Point;
      A (1).D_Flags := Order_Signed_LE;
      A (1).D_Size := 4;
      A (1).Data_Len := 4;
      for K in 2 .. 9 loop
         A (K) := A (1);
         A (K).Name_Len := 1;
         A (K).Name (1) :=
           Unsigned_8 (Character'Pos ('a') + Unsigned_8 (K));
      end loop;
      Plan_Multi_File (0, G, 1, D, 9, A, No_Stored, No_First, L, Error);
      Assert (Error = None, "9 attrs on one object accepted, got "
              & Error'Image);
      Assert (L.Groups (1).New_Style, "dense attributes force v2");
      Assert (L.Groups (1).Attr_Region.Present,
              "dense attribute region placed");
   end Test_Attr_Refusals;

   procedure Test_Attr_Round_Trip (T : in out Case_T) is
      pragma Unreferenced (T);
      use Hdf5_Spot.Groups;
      G : Group_Name_Array;
      Specs : Dataset_Spec_Array;
      Attrs : Attr_Spec_Array := No_Attrs_Specs;
      Values : Byte_Buffer (1 .. 16) := [others => 0];
      H : Hdf5_Spot.Stream_File.Handle;
      Head : Byte_Buffer (1 .. 512) := [others => 0];
      Super : Superblock_View;
      Hdr : Byte_Buffer (1 .. 4096);
      Hdr_Total : Natural;
      Addr : File_Offset;
      Want : Byte_Buffer (1 .. Hdf5_Spot.Attributes.Max_Attr_Name) :=
        [others => 0];
      Class : Unsigned_8;
      Size : Positive;
      Pos : Buffer_Index;
      Len : Natural;
      Error : Error_Kind;
   begin
      for I in G'Range loop
         G (I) := (Len => 0, Text => [others => ' ']);
      end loop;
      G (1) := (Len => 3, Text => ['g', 'r', 'p', others => ' ']);
      for I in Specs'Range loop
         Specs (I) :=
           (Path_Len => 0, Path => [others => ' '], Rank => 0,
            Dims => [others => 0], D_Class => 0, D_Flags => 0,
            D_Size => 0, Data_Addr => System.Null_Address,
            Data_Len => 0, Chunk_Rank => 0,
            Chunk_Dims => [others => 0],
         Chunk_Filter => Hdf5_Spot.Writer.Filter_None,
         Chunk_Level => 0);
      end loop;
      for I in 1 .. 4 loop
         Values (Buffer_Index ((I - 1) * 4 + 1)) := Unsigned_8 (9 + I);
      end loop;
      Specs (1) :=
        (Path_Len => 8,
         Path => ['g', 'r', 'p', '/', 'd', 's', 'e', 't', others => ' '],
         Rank => 1, Dims => [4, others => 0],
         D_Class => Class_Fixed_Point, D_Flags => 16#08#,
         D_Size => 4, Data_Addr => Values'Address, Data_Len => 16,
       Chunk_Rank => 0, Chunk_Dims => [others => 0],
         Chunk_Filter => Hdf5_Spot.Writer.Filter_None,
         Chunk_Level => 0);
      Attrs (1) :=
        (Target_Len => 0, Target => [others => ' '],
         Name_Len => 7,
         Name => ['v', 'e', 'r', 's', 'i', 'o', 'n', others => ' '],
         D_Class => Class_Fixed_Point, D_Flags => 16#08#, D_Size => 4,
         Data => [7, 0, 0, 0, others => 0]);
      Attrs (2) :=
        (Target_Len => 3, Target => ['g', 'r', 'p', others => ' '],
         Name_Len => 5,
         Name => ['l', 'e', 'v', 'e', 'l', others => ' '],
         D_Class => Class_Fixed_Point, D_Flags => 16#08#, D_Size => 2,
         Data => [3, 0, others => 0]);
      Attrs (3) :=
        (Target_Len => 8,
         Target => ['g', 'r', 'p', '/', 'd', 's', 'e', 't', others => ' '],
         Name_Len => 5,
         Name => ['s', 'c', 'a', 'l', 'e', others => ' '],
         D_Class => Class_Floating, D_Flags => 16#20#, D_Size => 8,
         Data => [0, 0, 0, 0, 0, 0, 248, 63, others => 0]);
      Create_Multi_File
        ("test_attrs_tmp.h5", 1, G, 1, Specs, 3, Attrs, Error);
      Assert (Error = None, "attr write ok, got " & Error'Image);
      Hdf5_Spot.Stream_File.Open_Read ("test_attrs_tmp.h5", H, Error);
      Assert (Error = None, "attr reopen ok");
      Hdf5_Spot.Stream_File.Read_At (H, 0, Head, Error);
      Assert (Error = None, "attr superblock read");
      Parse (Head, Head'First, Super, Error);
      Assert (Error = None and then Super.Version = 2, "attr v2 root");

      --  Root attribute.
      Hdf5_Spot.Groups.Read_Header
        (H, Super.Root_Header_Address, Super.Size_Of_Offsets,
         Super.Size_Of_Lengths, Hdr, Hdr_Total, Error);
      Assert (Error = None, "root header read");
      Want := [others => 0];
      Want (1 .. 7) :=
        [Unsigned_8 (Character'Pos ('v')),
         Unsigned_8 (Character'Pos ('e')),
         Unsigned_8 (Character'Pos ('r')),
         Unsigned_8 (Character'Pos ('s')),
         Unsigned_8 (Character'Pos ('i')),
         Unsigned_8 (Character'Pos ('o')),
         Unsigned_8 (Character'Pos ('n'))];
      Hdf5_Spot.Attributes.Find_Value
        (Hdr (1 .. Hdr_Total), Hdr'First, Super.Size_Of_Offsets,
         Super.Size_Of_Lengths, Want (1 .. 7),
         Class, Size, Pos, Len, Error);
      Assert (Error = None, "root attr found, got " & Error'Image);
      Assert (Class = Class_Fixed_Point and then Size = 4 and then Len = 4,
        "root attr type");
      Assert (Hdr (Pos .. Pos + 3) = [7, 0, 0, 0], "root attr value");

      --  Dataset attribute.
      Hdf5_Spot.Groups.Resolve_Path
        (H, Super.Root_Header_Address, Super.Size_Of_Offsets,
         Super.Size_Of_Lengths, "grp/dset", Addr, Error);
      Assert (Error = None, "attr resolve ok");
      Hdf5_Spot.Groups.Read_Header
        (H, Addr, Super.Size_Of_Offsets, Super.Size_Of_Lengths,
         Hdr, Hdr_Total, Error);
      Assert (Error = None, "dset header read");
      Want := [others => 0];
      Want (1 .. 5) :=
        [Unsigned_8 (Character'Pos ('s')),
         Unsigned_8 (Character'Pos ('c')),
         Unsigned_8 (Character'Pos ('a')),
         Unsigned_8 (Character'Pos ('l')),
         Unsigned_8 (Character'Pos ('e'))];
      Hdf5_Spot.Attributes.Find_Value
        (Hdr (1 .. Hdr_Total), Hdr'First, Super.Size_Of_Offsets,
         Super.Size_Of_Lengths, Want (1 .. 5),
         Class, Size, Pos, Len, Error);
      Assert (Error = None, "dset attr found, got " & Error'Image);
      Assert (Class = Class_Floating and then Size = 8 and then Len = 8,
        "dset attr type");
      Assert (Hdr (Pos .. Pos + 7) =
        [0, 0, 0, 0, 0, 0, 248, 63], "dset attr value");
      Hdf5_Spot.Stream_File.Close (H);
   end Test_Attr_Round_Trip;

   procedure Test_Chunk_Plan (T : in out Case_T) is
      pragma Unreferenced (T);
      G : Group_In_Array;
      D : Dataset_In_Array;
      A : Attr_In_Array := No_Attrs;
      L0, L1, L2 : Multi_Layout;
      Error : Error_Kind;
   begin
      for I in G'Range loop
         G (I) := (Len => 0, Text => [others => 0]);
      end loop;
      for I in D'Range loop
         D (I) :=
           (Path_Len => 0, Path => [others => 0], Rank => 0,
            Dims => [others => 0], D_Class => 0, D_Flags => 0,
            D_Size => 0, Data_Len => 0,
            Chunk_Rank => 0, Chunk_Dims => [others => 0],
         Chunk_Filter => Hdf5_Spot.Writer.Filter_None,
         Chunk_Level => 0);
      end loop;
      D (1).Path_Len := 1;
      D (1).Path (1) := Unsigned_8 (Character'Pos ('d'));
      D (1).Rank := 2;
      D (1).Dims (1) := 4;
      D (1).Dims (2) := 4;
      D (1).D_Class := Class_Fixed_Point;
      D (1).D_Flags := Order_Signed_LE;
      D (1).D_Size := 4;
      D (1).Data_Len := 64;

      Plan_Multi_File (0, G, 1, D, 0, No_Attrs, No_Stored, No_First, L0, Error);
      Assert (Error = None, "contiguous baseline ok, got " & Error'Image);
      Assert (not L0.Datasets (1).Is_Chunked, "baseline not chunked");

      D (1).Chunk_Rank := 2;
      D (1).Chunk_Dims (1) := 2;
      D (1).Chunk_Dims (2) := 2;
      Plan_Multi_File (0, G, 1, D, 0, No_Attrs, No_Stored, No_First, L1, Error);
      Assert (Error = None, "chunked plan ok, got " & Error'Image);
      Assert (L1.Datasets (1).Is_Chunked, "marked chunked");
      Assert (L1.Datasets (1).Chunk_Count = 4, "four chunks");
      Assert (L1.Datasets (1).Chunk_Bytes = 16, "16 byte chunks");
      Assert (L1.Datasets (1).Data_Size = 64, "logical size kept");
      Assert (L1.Datasets (1).Chunk_Btree_Addr = L0.Meta_End,
        "tree follows the headers");
      Assert (L1.Meta_End = L0.Meta_End + Unsigned_64 (Chunk_Btree_Size (2)),
        "metadata grew by one chunk tree");
      Assert (L1.Datasets (1).Data_Addr =
        L0.Datasets (1).Data_Addr + Unsigned_64 (Chunk_Btree_Size (2)),
        "payloads shifted by the tree");
      Assert (L0.Datasets (1).Header_Addr = L1.Datasets (1).Header_Addr,
        "header address unchanged");

      --  Attributes and chunking coexist: the header carries both.
      A (1) :=
        (Target_Len => 1, Target => [Unsigned_8 (Character'Pos ('d')),
                                    others => 0],
         Name_Len => 1, Name => [Unsigned_8 (Character'Pos ('a')),
                                 others => 0],
         D_Class => Class_Fixed_Point, D_Flags => Order_Signed_LE,
         D_Size => 4, Data_Len => 4, Data => [7, 0, 0, 0, others => 0]);
      Plan_Multi_File (0, G, 1, D, 1, A, No_Stored, No_First, L2, Error);
      Assert (Error = None, "chunk+attr plan ok, got " & Error'Image);
      Assert (L2.Datasets (1).Chunk_Count = 4, "chunks kept with attr");
      Assert (L2.Datasets (1).N_Attrs = 1, "attribute placed");
      Assert (L2.Datasets (1).Header_Size > L1.Datasets (1).Header_Size,
        "header grew for the attribute");
   end Test_Chunk_Plan;

   procedure Test_Chunk_Refusals (T : in out Case_T) is
      pragma Unreferenced (T);
      G : Group_In_Array;
      D : Dataset_In_Array;
      L : Multi_Layout;
      Error : Error_Kind;
   begin
      for I in G'Range loop
         G (I) := (Len => 0, Text => [others => 0]);
      end loop;
      for I in D'Range loop
         D (I) :=
           (Path_Len => 0, Path => [others => 0], Rank => 0,
            Dims => [others => 0], D_Class => 0, D_Flags => 0,
            D_Size => 0, Data_Len => 0,
            Chunk_Rank => 0, Chunk_Dims => [others => 0],
         Chunk_Filter => Hdf5_Spot.Writer.Filter_None,
         Chunk_Level => 0);
      end loop;
      D (1).Path_Len := 1;
      D (1).Path (1) := Unsigned_8 (Character'Pos ('d'));
      D (1).Rank := 2;
      D (1).Dims (1) := 4;
      D (1).Dims (2) := 4;
      D (1).D_Class := Class_Fixed_Point;
      D (1).D_Flags := Order_Signed_LE;
      D (1).D_Size := 4;
      D (1).Data_Len := 64;
      D (1).Chunk_Rank := 2;
      D (1).Chunk_Dims (1) := 2;
      D (1).Chunk_Dims (2) := 2;

      --  Chunk rank must equal the dataset rank.
      D (1).Chunk_Rank := 1;
      Plan_Multi_File (0, G, 1, D, 0, No_Attrs, No_Stored, No_First, L, Error);
      Assert (Error = Bad_Layout, "chunk rank mismatch refused");
      D (1).Chunk_Rank := 2;

      --  Chunk dims may leave a partial edge.
      D (1).Chunk_Dims (1) := 3;
      Plan_Multi_File (0, G, 1, D, 0, No_Attrs, No_Stored, No_First, L, Error);
      Assert (Error = None, "partial-edge chunk accepted");
      Assert (L.Datasets (1).Chunk_Count = 4, "edge grid is ceil");
      D (1).Chunk_Dims (1) := 0;
      Plan_Multi_File (0, G, 1, D, 0, No_Attrs, No_Stored, No_First, L, Error);
      Assert (Error = Bad_Layout, "zero chunk refused");
      D (1).Chunk_Dims (1) := 2;

      --  The global pool caps the total chunk count.
      D (1).Dims (1) := 5_001;
      D (1).Dims (2) := 1;
      D (1).Chunk_Dims (1) := 1;
      D (1).Chunk_Dims (2) := 1;
      D (1).Data_Len := 5_001 * 4;
      Plan_Multi_File (0, G, 1, D, 0, No_Attrs, No_Stored, No_First, L, Error);
      Assert (Error = Unsupported, "5,001 chunks refused");

      --  One chunk must fit the 1 MiB read cap.
      D (1).Dims (1) := 300_000;
      D (1).Dims (2) := 1;
      D (1).Chunk_Dims (1) := 300_000;
      D (1).Chunk_Dims (2) := 1;
      D (1).Data_Len := 300_000 * 4;
      Plan_Multi_File (0, G, 1, D, 0, No_Attrs, No_Stored, No_First, L, Error);
      Assert (Error = Unsupported, "over-cap chunk refused");
   end Test_Chunk_Refusals;

   procedure Test_Chunk_Round_Trip (T : in out Case_T) is
      pragma Unreferenced (T);
      use Hdf5_Spot.Groups;
      G : Group_Name_Array;
      Specs : Dataset_Spec_Array;
      Attrs : Attr_Spec_Array := No_Attrs_Specs;
      Values : Byte_Buffer (1 .. 64) := [others => 0];
      H : Hdf5_Spot.Stream_File.Handle;
      Head : Byte_Buffer (1 .. 512) := [others => 0];
      Super : Superblock_View;
      Hdr : Byte_Buffer (1 .. 4096);
      Hdr_Total : Natural;
      Addr : File_Offset;
      View : Dataset_View;
      Cur  : Hdf5_Spot.Chunks.Cursor;
      Ent  : Chunk_Entry;
      Done : Boolean;
      Idx  : Unsigned_64;
      Addr0 : File_Offset := 0;
      Addr3 : File_Offset := 0;
      Got : Byte_Buffer (1 .. 16) := [others => 0];
      Error : Error_Kind;
   begin
      for I in G'Range loop
         G (I) := (Len => 0, Text => [others => ' ']);
      end loop;
      G (1) := (Len => 3, Text => ['g', 'r', 'p', others => ' ']);
      for I in Specs'Range loop
         Specs (I) :=
           (Path_Len => 0, Path => [others => ' '], Rank => 0,
            Dims => [others => 0], D_Class => 0, D_Flags => 0,
            D_Size => 0, Data_Addr => System.Null_Address,
            Data_Len => 0, Chunk_Rank => 0,
            Chunk_Dims => [others => 0],
         Chunk_Filter => Hdf5_Spot.Writer.Filter_None,
         Chunk_Level => 0);
      end loop;
      for I in 1 .. 16 loop
         Values (Buffer_Index ((I - 1) * 4 + 1)) := Unsigned_8 (I);
      end loop;
      Specs (1) :=
        (Path_Len => 5,
         Path => ['g', 'r', 'p', '/', 'c', others => ' '],
         Rank => 2, Dims => [4, 4, others => 0],
         D_Class => Class_Fixed_Point, D_Flags => 16#08#,
         D_Size => 4, Data_Addr => Values'Address, Data_Len => 64,
         Chunk_Rank => 2, Chunk_Dims => [2, 2, others => 0],
         Chunk_Filter => Hdf5_Spot.Writer.Filter_None,
         Chunk_Level => 0);
      Create_Multi_File ("test_chunk_tmp.h5", 1, G, 1, Specs, 0, Attrs, Error);
      Assert (Error = None, "chunk write ok, got " & Error'Image);
      Hdf5_Spot.Stream_File.Open_Read ("test_chunk_tmp.h5", H, Error);
      Assert (Error = None, "chunk reopen ok");
      Hdf5_Spot.Stream_File.Read_At (H, 0, Head, Error);
      Assert (Error = None, "chunk head read");
      Parse (Head, Head'First, Super, Error);
      Assert (Error = None and then Super.Version = 2, "chunk v2 root");
      Hdf5_Spot.Groups.Resolve_Path
        (H, Super.Root_Header_Address, Super.Size_Of_Offsets,
         Super.Size_Of_Lengths, "grp/c", Addr, Error);
      Assert (Error = None, "chunk resolve ok");
      Hdf5_Spot.Groups.Read_Header
        (H, Addr, Super.Size_Of_Offsets, Super.Size_Of_Lengths,
         Hdr, Hdr_Total, Error);
      Assert (Error = None, "chunk header read");
      Locate (Hdr (1 .. Hdr_Total), Hdr'First, Super.Size_Of_Offsets,
        Super.Size_Of_Lengths, View, Error);
      Assert (Error = None, "chunk locate ok, got " & Error'Image);
      Assert (View.Is_Chunked, "view marked chunked");
      Assert (View.Chunk_Dims (1) = 2 and then View.Chunk_Dims (2) = 2,
        "chunk dims read back");
      Hdf5_Spot.Chunks.Open
        (H, View, Super.Size_Of_Offsets, Super.Size_Of_Lengths, Cur, Error);
      Assert (Error = None, "chunk cursor ok, got " & Error'Image);
      Assert (View.Chunk_Bytes = 16, "16 bytes per chunk");
      for K in 0 .. 3 loop
         Hdf5_Spot.Chunks.Next_Chunk (Cur, Idx, Ent, Done, Error);
         Assert (Error = None and then not Done, "chunk " & K'Image);
         Assert (Idx = Unsigned_64 (K), "chunk index " & K'Image);
         if K = 0 then
            Addr0 := Ent.Addr;
            Assert (Ent.Origin (1) = 0 and then Ent.Origin (2) = 0,
              "first origin");
         elsif K = 1 then
            Assert (Ent.Origin (1) = 0 and then Ent.Origin (2) = 2,
              "second origin");
         elsif K = 2 then
            Assert (Ent.Origin (1) = 2 and then Ent.Origin (2) = 0,
              "third origin");
         else
            Addr3 := Ent.Addr;
            Assert (Ent.Origin (1) = 2 and then Ent.Origin (2) = 2,
              "fourth origin");
         end if;
      end loop;
      Hdf5_Spot.Chunks.Next_Chunk (Cur, Idx, Ent, Done, Error);
      Assert (Error = None and then Done, "cursor exhausted");
      Hdf5_Spot.Stream_File.Read_At (H, Addr0, Got, Error);
      Assert (Error = None, "first chunk read");
      Assert (Got (1 .. 16) =
        [1, 0, 0, 0, 2, 0, 0, 0, 5, 0, 0, 0, 6, 0, 0, 0],
        "first chunk bytes");
      Hdf5_Spot.Stream_File.Read_At (H, Addr3, Got, Error);
      Assert (Error = None, "last chunk read");
      Assert (Got (1 .. 16) =
        [11, 0, 0, 0, 12, 0, 0, 0, 15, 0, 0, 0, 16, 0, 0, 0],
        "last chunk bytes");
      Hdf5_Spot.Stream_File.Close (H);
   end Test_Chunk_Round_Trip;

   procedure Test_Filter_Plan (T : in out Case_T) is
      pragma Unreferenced (T);
      G : Group_In_Array;
      D : Dataset_In_Array;
      L0, L1, L2 : Multi_Layout;
      Store : Chunk_Size_Array := [others => 0];
      Error : Error_Kind;
   begin
      for I in G'Range loop
         G (I) := (Len => 0, Text => [others => 0]);
      end loop;
      for I in D'Range loop
         D (I) :=
           (Path_Len => 0, Path => [others => 0], Rank => 0,
            Dims => [others => 0], D_Class => 0, D_Flags => 0,
            D_Size => 0, Data_Len => 0,
            Chunk_Rank => 0, Chunk_Dims => [others => 0],
            Chunk_Filter => Filter_None, Chunk_Level => 0);
      end loop;
      D (1).Path_Len := 1;
      D (1).Path (1) := Unsigned_8 (Character'Pos ('d'));
      D (1).Rank := 2;
      D (1).Dims (1) := 4;
      D (1).Dims (2) := 4;
      D (1).D_Class := Class_Fixed_Point;
      D (1).D_Flags := Order_Signed_LE;
      D (1).D_Size := 4;
      D (1).Data_Len := 64;
      D (1).Chunk_Rank := 2;
      D (1).Chunk_Dims (1) := 2;
      D (1).Chunk_Dims (2) := 2;

      Plan_Multi_File (0, G, 1, D, 0, No_Attrs, No_Stored, No_First, L0, Error);
      Assert (Error = None, "plain chunk plan ok, got " & Error'Image);

      --  Shuffle only: one 32-byte filter body, stored = logical.
      D (1).Chunk_Filter := Filter_Shuffle;
      Plan_Multi_File (0, G, 1, D, 0, No_Attrs, No_Stored, No_First, L1, Error);
      Assert (Error = None, "shuffle plan ok, got " & Error'Image);
      Assert (L1.Datasets (1).Header_Size =
        L0.Datasets (1).Header_Size + 40, "shuffle header grew by 40");
      Assert (L1.Chunk_Addr (1) = L1.Datasets (1).Data_Addr,
        "first chunk at payload start");
      Assert (L1.Chunk_Addr (4) =
        L1.Datasets (1).Data_Addr + 48, "fourth chunk offset");
      Assert (L1.Eof_At = L1.Datasets (1).Data_Addr + 64,
        "shuffle payload end");

      --  Shuffle + deflate: two filter bodies, stored sizes supplied.
      D (1).Chunk_Filter := Filter_Shuffle_Deflate;
      D (1).Chunk_Level := 4;
      Store (1) := 9;
      Store (2) := 10;
      Store (3) := 11;
      Store (4) := 12;
      Plan_Multi_File (0, G, 1, D, 0, No_Attrs, Store, No_First, L2, Error);
      Assert (Error = None, "filtered plan ok, got " & Error'Image);
      Assert (L2.Datasets (1).Header_Size =
        L0.Datasets (1).Header_Size + 64, "two filters grow by 64");
      Assert (Store (1 .. 4) = [9, 10, 11, 12], "stored sizes kept");
      Assert (L2.Chunk_Addr (1) = L2.Datasets (1).Data_Addr,
        "first stored chunk start");
      Assert (L2.Chunk_Addr (2) =
        L2.Datasets (1).Data_Addr + 9, "second stored chunk start");
      Assert (L2.Chunk_Addr (3) =
        L2.Datasets (1).Data_Addr + 19, "third stored chunk start");
      Assert (L2.Chunk_Addr (4) =
        L2.Datasets (1).Data_Addr + 30, "fourth stored chunk start");
      Assert (L2.Eof_At = L2.Datasets (1).Data_Addr + 42,
        "payload end is the stored sum");
      Assert (L2.Datasets (1).Data_Size = 64, "logical size kept");
   end Test_Filter_Plan;

   procedure Test_Filter_Refusals (T : in out Case_T) is
      pragma Unreferenced (T);
      G : Group_In_Array;
      D : Dataset_In_Array;
      L : Multi_Layout;
      Store : Chunk_Size_Array := [others => 0];
      Error : Error_Kind;
   begin
      for I in G'Range loop
         G (I) := (Len => 0, Text => [others => 0]);
      end loop;
      for I in D'Range loop
         D (I) :=
           (Path_Len => 0, Path => [others => 0], Rank => 0,
            Dims => [others => 0], D_Class => 0, D_Flags => 0,
            D_Size => 0, Data_Len => 0,
            Chunk_Rank => 0, Chunk_Dims => [others => 0],
            Chunk_Filter => Filter_None, Chunk_Level => 0);
      end loop;
      D (1).Path_Len := 1;
      D (1).Path (1) := Unsigned_8 (Character'Pos ('d'));
      D (1).Rank := 2;
      D (1).Dims (1) := 4;
      D (1).Dims (2) := 4;
      D (1).D_Class := Class_Fixed_Point;
      D (1).D_Flags := Order_Signed_LE;
      D (1).D_Size := 4;
      D (1).Data_Len := 64;
      D (1).Chunk_Rank := 2;
      D (1).Chunk_Dims (1) := 2;
      D (1).Chunk_Dims (2) := 2;

      --  A filter on a contiguous dataset is malformed.
      D (1).Chunk_Filter := Filter_Deflate;
      Plan_Multi_File (0, G, 1, D, 0, No_Attrs, Store, No_First, L, Error);
      Assert (Error = Bad_Layout,
              "filter needs chunks, got " & Error'Image
              & " n=" & Natural'Image (L.Datasets (1).Chunk_Count)
              & " filt=" & Hdf5_Spot.Writer.Filter_Kind'Image
                (L.Datasets (1).Chunk_Filter));

      --  Level above 9 is malformed.
      D (1).Chunk_Filter := Filter_Shuffle_Deflate;
      D (1).Chunk_Level := 10;
      Plan_Multi_File (0, G, 1, D, 0, No_Attrs, Store, No_First, L, Error);
      Assert (Error = Bad_Layout, "level 10 refused");
      D (1).Chunk_Level := 4;

      --  Deflate needs measured stored sizes.
      Plan_Multi_File (0, G, 1, D, 0, No_Attrs, Store, No_First, L, Error);
      Assert (Error = Bad_Layout, "missing stored size refused");
      Store (1) := 16;
      Plan_Multi_File (0, G, 1, D, 0, No_Attrs, Store, No_First, L, Error);
      Assert (Error = Bad_Layout, "partial stored sizes refused");

      Store (1) := Max_Stored_Chunk + 1;
      for E in 2 .. 4 loop
         Store (E) := 16;
      end loop;
      Plan_Multi_File (0, G, 1, D, 0, No_Attrs, Store, No_First, L, Error);
      Assert (Error = Bad_Layout, "over-cap stored size refused");

      --  Shuffle alone ignores supplied sizes and stores the logical.
      D (1).Chunk_Filter := Filter_Shuffle;
      Store (1) := 1;
      Plan_Multi_File (0, G, 1, D, 0, No_Attrs, Store, No_First, L, Error);
      Assert (Error = None, "shuffle ignores supplied sizes");
      Assert (L.Chunk_Addr (1) = L.Datasets (1).Data_Addr,
        "shuffle payload starts at the first chunk");
   end Test_Filter_Refusals;

   procedure Test_Tree_Geometry (T : in out Case_T) is
      pragma Unreferenced (T);
   begin
      Assert (Chunk_Tree_Nodes (1) = 1, "one chunk is one leaf");
      Assert (Chunk_Tree_Nodes (64) = 1, "64 chunks fit one leaf");
      Assert (Chunk_Tree_Nodes (65) = 3, "65 chunks add a root");
      Assert (Chunk_Tree_Nodes (4_096) = 65, "4,096 chunks = 64 + root");
      Assert (Chunk_Tree_Nodes (5_000) = 82,
        "5,000 chunks = 79 + 2 + root");
      Assert (Chunk_Tree_Levels (1) = 1, "one level");
      Assert (Chunk_Tree_Levels (64) = 1, "leaf level");
      Assert (Chunk_Tree_Levels (65) = 2, "two levels");
      Assert (Chunk_Tree_Levels (4_096) = 2, "two levels at 64 leaves");
      Assert (Chunk_Tree_Levels (4_097) = 3, "three levels past 64 leaves");
      Assert (Chunk_Tree_Levels (5_000) = 3, "depth 3 at 5,000");
      Assert
        (Chunk_Tree_Bytes (8, 5_000)
           = Unsigned_64 (82 * Chunk_Btree_Size (8)),
         "rank-8 depth-3 tree bytes");
   end Test_Tree_Geometry;

   procedure Test_Stream_Plan (T : in out Case_T) is
      pragma Unreferenced (T);
      G : Group_In_Array := [others => (Len => 0, Text => [others => 0])];
      D : Dataset_In_Array :=
        [others =>
           (Path_Len => 0, Path => [others => 0], Rank => 0,
            Dims => [others => 0], D_Class => 0, D_Flags => 0,
            D_Size => 0, Data_Len => 0, Chunk_Rank => 0,
            Chunk_Dims => [others => 0], Chunk_Filter => Filter_None,
            Chunk_Level => 0)];
      L : Multi_Layout;
      E : Error_Kind;
      Node : constant Natural := Chunk_Btree_Size (1);
      Name : constant String := "large";
   begin
      D (1).Path_Len := 5;
      for I in 1 .. 5 loop
         D (1).Path (I) :=
           Unsigned_8 (Character'Pos (Name (I)));
      end loop;
      D (1).Rank := 1;
      D (1).Dims (1) := 300_000;
      D (1).D_Class := Class_Fixed_Point;
      D (1).D_Flags := Order_Signed_LE;
      D (1).D_Size := 4;
      D (1).Data_Len := 1_200_000;
      D (1).Chunk_Rank := 1;
      D (1).Chunk_Dims (1) := 1;

      Plan_Multi_File_Streamed
        (0, G, 1, D, 0, No_Attrs, L, E);
      Assert (E = None, "stream plan ok, got " & E'Image);
      Assert (L.Datasets (1).Chunk_Count = 300_000,
        "stream keeps the full chunk count");
      Assert (L.Datasets (1).Chunk_Tree_Nodes = 4_765,
        "300,000 chunks = 4,688 + 74 + 2 + root");
      Assert (Chunk_Tree_Levels (300_000) = 4,
        "300,000 chunks need four levels");
      Assert
        (Chunk_Tree_Bytes (1, 300_000)
           = Unsigned_64 (4_765 * Node),
         "300,000-chunk rank-1 tree bytes");
      Assert (L.Header_End > 0 and then L.Meta_End > L.Header_End,
        "tree region follows the header image");
      Assert (L.Payload_Start = L.Meta_End, "payload starts after trees");
      Assert (L.Datasets (1).Chunk_Tree_Addr = L.Header_End,
        "tree starts at header end");
      Assert
        (L.Datasets (1).Chunk_Btree_Addr
           = L.Header_End + Unsigned_64 ((4_765 - 1) * Node),
         "root is the last node");
      Assert
        (L.Meta_End = L.Header_End + Unsigned_64 (4_765 * Node),
         "reserved tree region length");
      Assert
        (L.Datasets (1).Data_Addr = 0 and then L.Eof_At = 0,
         "payload addresses are assigned during the write");

      D (1).Dims (1) := 5_001;
      D (1).Data_Len := 20_004;
      Plan_Multi_File_Streamed
        (0, G, 1, D, 0, No_Attrs, L, E);
      Assert (E = None, "5,001-chunk stream plan ok");
      Assert (L.Datasets (1).Chunk_Count = 5_001,
        "streamed plan accepts past the legacy pool");
      Assert (L.Datasets (1).Chunk_Tree_Nodes = 82,
        "5,001 chunks = 79 + 2 + root");

      --  The streamed ceiling needs 64-bit tree arithmetic.
      D (1).Dims (1) := 100_000_000;
      D (1).Data_Len := 400_000_000;
      Plan_Multi_File_Streamed
        (0, G, 1, D, 0, No_Attrs, L, E);
      Assert (E = None, "100,000,000-chunk stream plan ok");
      Assert (L.Datasets (1).Chunk_Count = 100_000_000,
        "streamed ceiling accepted");
      Assert (L.Datasets (1).Chunk_Tree_Nodes = 1_587_304,
        "100M chunks = 1,562,500 + 24,415 + 382 + 6 + root");
      Assert (Chunk_Tree_Levels (100_000_000) = 5,
        "100M chunks need five levels");
      Assert
        (Chunk_Tree_Bytes (1, 100_000_000)
           = Unsigned_64 (1_587_304 * Node),
         "100M-chunk rank-1 tree bytes");
      Assert
        (Chunk_Tree_Bytes (1, 100_000_000)
           > Unsigned_64 (Natural'Last),
         "tree bytes exceed 32-bit Natural");
      Assert
        (L.Datasets (1).Chunk_Btree_Addr
           = L.Header_End
             + Unsigned_64 (1_587_304 - 1) * Unsigned_64 (Node),
         "100M-chunk root address uses 64-bit math");
   end Test_Stream_Plan;

   procedure Test_Chunk_Tree_100 (T : in out Case_T) is
      pragma Unreferenced (T);
      use Hdf5_Spot.V1_Chunk_Tree;
      Nodes : constant Natural := Chunk_Tree_Nodes (100);
      Buf   : Byte_Buffer
        (1 .. Buffer_Index (Chunk_Tree_Bytes (1, 100)));
      Stored : Chunk_Size_Array := [others => 16];
      Addrs  : Chunk_Offset_Array := [others => 0];
      Dims   : Dim_Array := [1 => 100, others => 0];
      CDims  : Dim_Array := [1 => 1, others => 0];
      Last   : Natural := 0;
      E      : Error_Kind;
      Root   : Header;
      Leaf1  : Header;
      Leaf2  : Header;
      Raw    : Chunk_Raw;
      Org    : Dim_Array;
      Rsv    : Unsigned_64;
      Child  : File_Offset;
   begin
      Encode_Chunk_Tree
        (Buf, Last, 1, Dims, CDims, 100, Stored, Addrs, 1, 0,
         Nodes, 4, E);
      Assert (E = None, "tree encodes, got " & E'Image);
      Assert (Nodes = 3, "100 chunks use three nodes");
      Assert
        (Unsigned_64 (Last) = Chunk_Tree_Bytes (1, 100),
         "block length");

      Parse_Header (Buf, 4_193, 8, Root, E);
      Assert (E = None, "root parses, got " & E'Image);
      Assert (Root.Level = 1, "root level 1");
      Assert (Root.Used = 2, "root has two children");

      Decode_Entry (Buf, 4_193, 8, 1, 0, Root, Raw, Org, Rsv, E);
      Assert (E = None and then Raw.Addr = 0, "first leaf child");
      Assert (Org (1) = 0, "first child key at 0");
      Decode_Entry (Buf, 4_193, 8, 1, 1, Root, Raw, Org, Rsv, E);
      Assert (E = None and then Raw.Addr = File_Offset (Chunk_Btree_Size (1)),
        "second leaf child");
      Assert (Org (1) = 64, "second child key at 64");

      Parse_Header (Buf, 1, 8, Leaf1, E);
      Assert (E = None and then Leaf1.Level = 0 and then Leaf1.Used = 64,
        "first leaf is full");
      Assert (Leaf1.Right = File_Offset (Chunk_Btree_Size (1)),
        "first leaf right sibling");
      Parse_Header
        (Buf, Buffer_Index (Chunk_Btree_Size (1) + 1), 8, Leaf2, E);
      Assert (E = None and then Leaf2.Level = 0 and then Leaf2.Used = 36,
        "second leaf is partial");
      Assert (Leaf2.Left = 0, "second leaf left sibling");
      Decode_Entry
        (Buf, Buffer_Index (Chunk_Btree_Size (1) + 1), 8, 1, 0,
         Leaf2, Raw, Org, Rsv, E);
      Assert (E = None and then Org (1) = 64, "second leaf starts at 64");
   end Test_Chunk_Tree_100;

   procedure Test_Node_Codec (T : in out Case_T) is
      pragma Unreferenced (T);
      Buf : Byte_Buffer
        (1 .. Buffer_Index (Chunk_Btree_Size (2))) := [others => 0];
      Entries : Chunk_Node_Entry_Array (1 .. 3) :=
        [others => (Origin => [others => 0], Stored => 0, Addr => 0)];
      Term : Chunk_Node_Entry :=
        (Origin => [others => 0], Stored => 0, Addr => 0);
      First : Chunk_Node_Entry :=
        (Origin => [others => 0], Stored => 0, Addr => 0);
      Got_Term : Chunk_Node_Entry :=
        (Origin => [others => 0], Stored => 0, Addr => 0);
      Level : Natural := 99;
      Used  : Natural := 99;
      Edge  : Boolean := False;
      E     : Error_Kind;
   begin
      Entries (1) :=
        (Origin => [1 => 0, 2 => 0, others => 0],
         Stored => 80, Addr => 4_000);
      Entries (2) :=
        (Origin => [1 => 0, 2 => 5, others => 0],
         Stored => 80, Addr => 4_080);
      Entries (3) :=
        (Origin => [1 => 0, 2 => 10, others => 0],
         Stored => 80, Addr => 4_160);
      Term :=
        (Origin => [1 => 0, 2 => 15, others => 0],
         Stored => 76, Addr => 0);
      Encode_Chunk_Node
        (Buf, 2, 0, Entries, Term, True, 0, Unsigned_64'Last, 4, E);
      Assert (E = None, "node encodes, got " & E'Image);
      Decode_Chunk_Node_Keys
        (Buf, 2, Level, Used, First, Got_Term, Edge, E);
      Assert (E = None, "node decodes, got " & E'Image);
      Assert (Level = 0 and then Used = 3, "node header round trip");
      Assert (First.Stored = 80 and then First.Origin (2) = 0,
        "first key round trip");
      Assert
        (Got_Term.Stored = 76 and then Got_Term.Origin (2) = 15
         and then Edge,
         "terminator key round trip");
   end Test_Node_Codec;

   procedure Test_Filter_Round_Trip (T : in out Case_T) is
      pragma Unreferenced (T);
      use Hdf5_Spot.Groups;
      G : Group_Name_Array;
      Specs : Dataset_Spec_Array;
      Attrs : Attr_Spec_Array := No_Attrs_Specs;
      Values : Byte_Buffer (1 .. 64) := [others => 0];
      Noisy  : Byte_Buffer (1 .. 64) := [others => 0];
      H : Hdf5_Spot.Stream_File.Handle;
      Head : Byte_Buffer (1 .. 512) := [others => 0];
      Super : Superblock_View;
      Hdr : Byte_Buffer (1 .. 4096);
      Hdr_Total : Natural;
      Addr : File_Offset;
      View : Dataset_View;
      Cur  : Hdf5_Spot.Chunks.Cursor;
      Ent  : Chunk_Entry;
      Done : Boolean;
      Idx  : Unsigned_64;
      Stored : Byte_Buffer (1 .. Buffer_Index (Max_Stored_Chunk));
      Decomp : Byte_Buffer (1 .. Buffer_Index (Max_Read_Chunk));
      Error : Error_Kind;
      X : Unsigned_32 := 1;

      procedure Put_I32
        (B : in out Byte_Buffer; First : Natural; Value : Unsigned_64)
      is
      begin
         for K in 0 .. 3 loop
            B (Buffer_Index (First + K)) :=
              Unsigned_8 ((Shift_Right (Value, 8 * K)) and 16#FF#);
         end loop;
      end Put_I32;

      procedure Read_And_Check (Path : String; Expect : Byte_Buffer) is
      begin
         Hdf5_Spot.Groups.Resolve_Path
           (H, Super.Root_Header_Address, Super.Size_Of_Offsets,
            Super.Size_Of_Lengths, Path, Addr, Error);
         Assert (Error = None, "filter resolve " & Path);
         Hdf5_Spot.Groups.Read_Header
           (H, Addr, Super.Size_Of_Offsets, Super.Size_Of_Lengths,
            Hdr, Hdr_Total, Error);
         Assert (Error = None, "filter header " & Path);
         Locate (Hdr (1 .. Hdr_Total), Hdr'First, Super.Size_Of_Offsets,
           Super.Size_Of_Lengths, View, Error);
         Assert (Error = None, "filter locate " & Path);
         Assert (View.Is_Filtered, "filtered view " & Path);
         Hdf5_Spot.Chunks.Open
           (H, View, Super.Size_Of_Offsets, Super.Size_Of_Lengths, Cur, Error);
         Assert (Error = None, "filter cursor " & Path);
         for E in 1 .. 4 loop
            Hdf5_Spot.Chunks.Next_Chunk (Cur, Idx, Ent, Done, Error);
            Assert (Error = None and then not Done,
              "filtered chunk " & Path);
            Assert (Ent.Stored_Size /= 0
              and then Ent.Stored_Size <= Unsigned_64 (Max_Stored_Chunk),
              "stored size in range " & Path);
            Hdf5_Spot.Stream_File.Read_At
              (H, Ent.Addr,
               Stored (1 .. Buffer_Index (Natural (Ent.Stored_Size))), Error);
            Assert (Error = None, "stored read " & Path);
            Hdf5_Spot.Filters.Decompress_Chunk
              (Stored, Natural (Ent.Stored_Size),
               Decomp, Natural (View.Chunk_Bytes),
               View.Has_Shuffle, View.Has_Deflate,
               View.Datatype.Elem_Size, Error);
            Assert (Error = None, "decompress " & Path);
            for R in 0 .. 1 loop
               for C in 0 .. 1 loop
                  declare
                     Row : constant Unsigned_64 :=
                       Ent.Origin (1) + Unsigned_64 (R);
                     Col : constant Unsigned_64 :=
                       Ent.Origin (2) + Unsigned_64 (C);
                     Idx : constant Natural :=
                       Natural (Row * 4 + Col) * 4;
                  begin
                     for B in 1 .. 4 loop
                        Assert
                          (Decomp (Buffer_Index ((R * 2 + C) * 4 + B))
                             = Expect (Buffer_Index (Idx + B)),
                           "filtered element " & Path);
                     end loop;
                  end;
               end loop;
            end loop;
         end loop;
      end Read_And_Check;
   begin
      for I in G'Range loop
         G (I) := (Len => 0, Text => [others => ' ']);
      end loop;
      G (1) := (Len => 3, Text => ['g', 'r', 'p', others => ' ']);
      for I in Specs'Range loop
         Specs (I) :=
           (Path_Len => 0, Path => [others => ' '], Rank => 0,
            Dims => [others => 0], D_Class => 0, D_Flags => 0,
            D_Size => 0, Data_Addr => System.Null_Address,
            Data_Len => 0, Chunk_Rank => 0,
            Chunk_Dims => [others => 0],
            Chunk_Filter => Filter_None, Chunk_Level => 0);
      end loop;
      for I in 1 .. 16 loop
         Put_I32 (Values, (I - 1) * 4 + 1, Unsigned_64 (I));
         X := X * 1664525 + 1013904223;
         Put_I32 (Noisy, (I - 1) * 4 + 1, Unsigned_64 (X));
      end loop;
      Specs (1) :=
        (Path_Len => 5, Path => ['g', 'r', 'p', '/', 'f', others => ' '],
         Rank => 2, Dims => [4, 4, others => 0],
         D_Class => Class_Fixed_Point, D_Flags => 16#08#,
         D_Size => 4, Data_Addr => Values'Address, Data_Len => 64,
         Chunk_Rank => 2, Chunk_Dims => [2, 2, others => 0],
         Chunk_Filter => Filter_Shuffle_Deflate, Chunk_Level => 4);
      Specs (2) :=
        (Path_Len => 5, Path => ['g', 'r', 'p', '/', 'n', others => ' '],
         Rank => 2, Dims => [4, 4, others => 0],
         D_Class => Class_Fixed_Point, D_Flags => 16#08#,
         D_Size => 4, Data_Addr => Noisy'Address, Data_Len => 64,
         Chunk_Rank => 2, Chunk_Dims => [2, 2, others => 0],
         Chunk_Filter => Filter_Deflate, Chunk_Level => 4);

      Create_Multi_File
        ("test_filter_tmp.h5", 1, G, 2, Specs, 0, Attrs, Error);
      Assert (Error = None, "filter write ok, got " & Error'Image);
      Hdf5_Spot.Stream_File.Open_Read ("test_filter_tmp.h5", H, Error);
      Assert (Error = None, "filter reopen ok");
      Hdf5_Spot.Stream_File.Read_At (H, 0, Head, Error);
      Parse (Head, Head'First, Super, Error);
      Assert (Error = None and then Super.Version = 2, "filter v2 root");
      Read_And_Check ("grp/f", Values);
      Read_And_Check ("grp/n", Noisy);
      Hdf5_Spot.Stream_File.Close (H);
   end Test_Filter_Round_Trip;

   function Suite return Access_Test_Suite is
      S : constant Access_Test_Suite := New_Suite;
   begin
      Runner.Create (Jenkins_Case, "jenkins vector",
        Test_Jenkins_Vector'Access);
      Runner.Create (Sb_Case, "superblock bytes",
        Test_Superblock_Bytes'Access);
      Runner.Create (Plan_Case, "plan layout", Test_Plan_Layout'Access);
      Runner.Create (Heap_Case, "heap bytes", Test_Heap_Bytes'Access);
      Runner.Create (Btree_Case, "btree bytes",
        Test_Btree_Bytes'Access);
      Runner.Create (Snod_Case, "snod bytes", Test_Snod_Bytes'Access);
      Runner.Create (Dset_Case, "dataset header",
        Test_Dataset_Header'Access);
      Runner.Create (Rej_Case, "refusals", Test_Refusals'Access);
      Runner.Create (Rt_Case, "round trip file",
        Test_Round_Trip_File'Access);
      Runner.Create (PlanM_Case, "plan multi",
        Test_Plan_Multi'Access);
      Runner.Create (EncM_Case, "multi encoders",
        Test_Multi_Encoders'Access);
      Runner.Create (RejM_Case, "multi refusals",
        Test_Multi_Refusals'Access);
      Runner.Create (RtM_Case, "multi round trip",
        Test_Multi_Round_Trip'Access);
      Runner.Create (AttrPlan_Case, "attr plan",
        Test_Attr_Plan'Access);
      Runner.Create (AttrRej_Case, "attr refusals",
        Test_Attr_Refusals'Access);
      Runner.Create (AttrRt_Case, "attr round trip",
        Test_Attr_Round_Trip'Access);
      Runner.Create (ChunkPlan_Case, "chunk plan",
        Test_Chunk_Plan'Access);
      Runner.Create (ChunkRej_Case, "chunk refusals",
        Test_Chunk_Refusals'Access);
      Runner.Create (ChunkRt_Case, "chunk round trip",
        Test_Chunk_Round_Trip'Access);
      Runner.Create (FiltPlan_Case, "filter plan",
        Test_Filter_Plan'Access);
      Runner.Create (FiltRej_Case, "filter refusals",
        Test_Filter_Refusals'Access);
      Runner.Create (FiltRt_Case, "filter round trip",
        Test_Filter_Round_Trip'Access);
      Runner.Create (TreeGeom_Case, "tree geometry",
        Test_Tree_Geometry'Access);
      Runner.Create (Tree100_Case, "chunk tree 100",
        Test_Chunk_Tree_100'Access);
      Runner.Create (StreamPlan_Case, "stream plan",
        Test_Stream_Plan'Access);
      Runner.Create (NodeCodec_Case, "node codec",
        Test_Node_Codec'Access);
      S.Add_Test (Jenkins_Case'Access);
      S.Add_Test (Sb_Case'Access);
      S.Add_Test (Plan_Case'Access);
      S.Add_Test (Heap_Case'Access);
      S.Add_Test (Btree_Case'Access);
      S.Add_Test (Snod_Case'Access);
      S.Add_Test (Dset_Case'Access);
      S.Add_Test (Rej_Case'Access);
      S.Add_Test (Rt_Case'Access);
      S.Add_Test (PlanM_Case'Access);
      S.Add_Test (EncM_Case'Access);
      S.Add_Test (RejM_Case'Access);
      S.Add_Test (RtM_Case'Access);
      S.Add_Test (AttrPlan_Case'Access);
      S.Add_Test (AttrRej_Case'Access);
      S.Add_Test (AttrRt_Case'Access);
      S.Add_Test (ChunkPlan_Case'Access);
      S.Add_Test (ChunkRej_Case'Access);
      S.Add_Test (ChunkRt_Case'Access);
      S.Add_Test (FiltPlan_Case'Access);
      S.Add_Test (FiltRej_Case'Access);
      S.Add_Test (FiltRt_Case'Access);
      S.Add_Test (TreeGeom_Case'Access);
      S.Add_Test (Tree100_Case'Access);
      S.Add_Test (StreamPlan_Case'Access);
      S.Add_Test (NodeCodec_Case'Access);
      return S;
   end Suite;

end Writer_Cases;
