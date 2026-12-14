--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0

with AUnit.Assertions; use AUnit.Assertions;
with AUnit.Test_Caller;
with Interfaces; use Interfaces;
with Hdf5_Spot; use Hdf5_Spot;
with Hdf5_Spot.Dense_Write;
with Hdf5_Spot.Fractal_Heap;
with Hdf5_Spot.Object_Header;
with Hdf5_Spot.Writer;
with Hdf5_Spot.Dataset;

package body Dense_Write_Cases is

   package Runner is new AUnit.Test_Caller (Case_T);

   use type Hdf5_Spot.Dataset.Dim_Array;
   use type Hdf5_Spot.Writer.Filter_Kind;
   use type Hdf5_Spot.Fractal_Heap.Id_Kind;

   Buf : Byte_Buffer (1 .. 16_384) := [others => 0];

   function Link (Name : String; Target : File_Offset) return
     Hdf5_Spot.Writer.Child_Link
   is
      L : Hdf5_Spot.Writer.Child_Link :=
        (Name_Len => Name'Length, Name => [others => 0], Heap_Off => 0,
         Child_Addr => Target, Is_Group => False,
         Has_Symbol_Table => False, Child_Btree => 0, Child_Heap => 0);
   begin
      for I in Name'Range loop
         L.Name (I - Name'First + 1) :=
           Unsigned_8 (Character'Pos (Name (I)));
      end loop;
      return L;
   end Link;

   procedure Test_Policy (T : in out Case_T) is
      pragma Unreferenced (T);
      use Hdf5_Spot.Writer;
   begin
      Assert (Group_New_Style (0, 0), "empty group is new-style");
      Assert (not Group_New_Style (8, 8), "8/8 stays old-style");
      Assert (Group_New_Style (9, 0), "9 links dense");
      Assert (Group_New_Style (1, 9), "9 attrs force new-style");
      Assert (not Dataset_New_Style (8), "8 attrs inline");
      Assert (Dataset_New_Style (9), "9 attrs dense");
   end Test_Policy;

   procedure Test_Sizes (T : in out Case_T) is
      pragma Unreferenced (T);
      use Hdf5_Spot.Writer;
      Attr : Attr_In :=
        (Target_Len => 0, Target => [others => 0], Name_Len => 2,
         Name => [others => 0], D_Class => Class_Fixed_Point,
         D_Flags => Order_Signed_LE, D_Size => 4, Data_Len => 4,
         Data => [others => 0]);
      L : Child_Array := [others => Link ("x", 0)];
   begin
      Assert (Link_Body_Size (2) = 13, "2-byte link body is 13");
      Assert (Attr_Body_Size (Attr) = 36, "i32 attr body is 36");
      Assert (Dense_Write.Node_Bytes (15, 11) = 512, "15 links one 512 node");
      Assert (Dense_Write.Node_Bytes (64, 17) = 2_048, "64 attrs 2 KiB node");
      for I in L'Range loop
         L (I) := Link ((1 .. 255 => 'n'), 0);
      end loop;
      Assert
        (Link_Block_Size (L, 15) = 4_096,
         "15 long names need a 4 KiB block, got "
         & Natural'Image (Link_Block_Size (L, 15)));
   end Test_Sizes;

   procedure Test_Heap_Header (T : in out Case_T) is
      pragma Unreferenced (T);
      E : Error_Kind;
   begin
      Dense_Write.Encode_Heap_Header
        (Buf, 1, Dense_Write.Attr_Id_Len, Dense_Write.Attr_Max_Bits,
         1_024, 9, 700, 4_096, E);
      Assert (E = None, "heap header encoded");
      Assert
        (Buf (1 .. 4) = Byte_Buffer'([16#46#, 16#52#, 16#48#, 16#50#]),
         "FRHP");
      Assert (Get_U16_LE (Buf, 6) = 8, "attribute heap ID length");
      Assert (Buf (10) = 2, "checksummed direct blocks flag");
      Assert (Get_U64_LE (Buf, 113) = 1_024, "starting block size");
      Assert (Get_U16_LE (Buf, 129) = 40, "max heap bits");
      Assert (Get_U64_LE (Buf, 133) = 4_096, "root address");
      Assert
        (Hdf5_Spot.Object_Header.Checksum_OK (Buf, 1, 146),
         "FRHP checksum");
   end Test_Heap_Header;

   procedure Test_Direct_Block (T : in out Case_T) is
      pragma Unreferenced (T);
      E : Error_Kind;
   begin
      for I in Buf'Range loop
         Buf (I) := 0;
      end loop;
      Dense_Write.Encode_Direct_Header
        (Buf, 1, 5_000, Dense_Write.Link_Off_W, E);
      Assert (E = None, "direct header encoded");
      for I in 22 .. 512 loop
         Buf (Buffer_Index (I)) := Unsigned_8 (I mod 251);
      end loop;
      Dense_Write.Seal_Direct_Block
        (Buf, 1, 512, Dense_Write.Link_Off_W, E);
      Assert (E = None, "direct block sealed");
      Assert
        (Buf (1 .. 4) = Byte_Buffer'([16#46#, 16#48#, 16#44#, 16#42#]),
         "FHDB");
      Assert (Get_U64_LE (Buf, 6) = 5_000, "heap address");
      Assert (Get_U32_LE (Buf, 18) /= 0, "checksum written");
   end Test_Direct_Block;

   procedure Test_Link_Node (T : in out Case_T) is
      pragma Unreferenced (T);
      E : Error_Kind;
      Recs : Dense_Write.Record_Array (1 .. 3) :=
        ((Hash => 30, Off => 10, Len => 13),
         (Hash => 10, Off => 40, Len => 13),
         (Hash => 20, Off => 70, Len => 13));
      H : constant Hdf5_Spot.Fractal_Heap.Header :=
        (Id_Len => 7, Filter_Len => 0, Flags => 2,
         Max_Managed => 4_096, Huge_Btree => 0, Num_Managed => 3,
         Num_Huge => 0, Num_Tiny => 0, Width => 4, Start_Size => 512,
         Max_Direct => 65_536, Max_Bits => 32, Root_Addr => 0,
         Root_Rows => 0);
      Kind : Hdf5_Spot.Fractal_Heap.Id_Kind;
      Off  : Unsigned_64;
      Len  : Unsigned_64;
      Data_At : Buffer_Index;
   begin
      Dense_Write.Encode_Node
        (Buf, 1, Dense_Write.Btree_Type_Link, 512, Recs, 3, E);
      Assert (E = None, "link node encoded");
      Assert
        (Buf (1 .. 4) = Byte_Buffer'([16#42#, 16#54#, 16#4C#, 16#46#]),
         "BTLF");
      Assert (Buf (6) = Dense_Write.Btree_Type_Link, "type 5");
      Assert (Get_U32_LE (Buf, 7) = 10, "records sorted by hash");
      Assert
        (Hdf5_Spot.Object_Header.Checksum_OK (Buf, 1, 6 + 3 * 11 + 4),
         "node checksum");
      declare
         Id : Byte_Buffer (1 .. 7);
      begin
         for I in 1 .. 7 loop
            Id (Buffer_Index (I)) := Buf (Buffer_Index (10 + I));
         end loop;
         Hdf5_Spot.Fractal_Heap.Decode_Id
           (Id, H, 8, 8, Kind, Off, Len, Data_At, E);
         Assert (E = None, "heap ID decodes");
         Assert (Kind = Hdf5_Spot.Fractal_Heap.Managed, "managed kind");
         Assert (Off = 40 and then Len = 13, "offset 40 length 13");
      end;
   end Test_Link_Node;

   procedure Test_Attr_Node (T : in out Case_T) is
      pragma Unreferenced (T);
      E : Error_Kind;
      Recs : Dense_Write.Record_Array (1 .. 2) :=
        ((Hash => 16#FFFF_FFFF#, Off => 0, Len => 36),
         (Hash => 16#0000_0001#, Off => 36, Len => 36));
   begin
      Dense_Write.Encode_Node
        (Buf, 1, Dense_Write.Btree_Type_Attr, 512, Recs, 2, E);
      Assert (E = None, "attr node encoded");
      Assert (Buf (6) = Dense_Write.Btree_Type_Attr, "type 8");
      Assert (Get_U32_LE (Buf, 7 + 13) = 16#0000_0001#, "hash at +13");
      Assert (Get_U32_LE (Buf, 7 + 9) = 16#FFFF#, "untracked order");
   end Test_Attr_Node;

   procedure Test_Link_Region (T : in out Case_T) is
      pragma Unreferenced (T);
      E : Error_Kind;
      Links : Hdf5_Spot.Writer.Child_Array := [others => Link ("x", 0)];
      Last : Natural := 0;
   begin
      Links (1) := Link ("alpha", 1_000);
      Links (2) := Link ("beta", 2_000);
      for I in 3 .. Hdf5_Spot.Writer.Max_Group_Links loop
         Links (I) := Link ("x", 0);
      end loop;
      Hdf5_Spot.Writer.Encode_Link_Region
        (Buf, Last, Links, 2, 10_000, 10_146, 10_658, 10_696,
         512, 512, E);
      Assert (E = None, "link region encoded");
      Assert (Last = 146 + 512 + 38 + 512, "region byte count");
      Assert
        (Buf (1 .. 4) = Byte_Buffer'([16#46#, 16#52#, 16#48#, 16#50#]),
         "FRHP");
      Assert
        (Buf (Buffer_Index (147) .. Buffer_Index (150)) =
           Byte_Buffer'([16#46#, 16#48#, 16#44#, 16#42#]), "FHDB");
      Assert
        (Buf (Buffer_Index (659) .. Buffer_Index (662)) =
           Byte_Buffer'([16#42#, 16#54#, 16#48#, 16#44#]), "BTHD");
      Assert
        (Buf (Buffer_Index (697) .. Buffer_Index (700)) =
           Byte_Buffer'([16#42#, 16#54#, 16#4C#, 16#46#]), "BTLF");
      Assert
        (Get_U16_LE (Buf, Buffer_Index (683)) = 2, "tree records");
   end Test_Link_Region;

   procedure Test_Attr_Region (T : in out Case_T) is
      pragma Unreferenced (T);
      E : Error_Kind;
      Attrs : Hdf5_Spot.Writer.Attr_In_Array :=
        [others => (Target_Len => 0, Target => [others => 0],
                    Name_Len => 0, Name => [others => 0],
                    D_Class => 0, D_Flags => 0, D_Size => 0,
                    Data_Len => 0, Data => [others => 0])];
      Idx : Hdf5_Spot.Writer.Attr_Index_Array := [others => 0];
      Last : Natural := 0;
   begin
      for I in 1 .. 9 loop
         Attrs (I).Name_Len := 2;
         Attrs (I).Name (1) := Unsigned_8 (Character'Pos ('a'));
         Attrs (I).Name (2) := Unsigned_8 (Character'Pos ('0') + I - 1);
         Attrs (I).D_Class := Class_Fixed_Point;
         Attrs (I).D_Flags := Hdf5_Spot.Writer.Order_Signed_LE;
         Attrs (I).D_Size := 4;
         Attrs (I).Data_Len := 4;
         Idx (I) := I;
      end loop;
      Hdf5_Spot.Writer.Encode_Attr_Region
        (Buf, Last, Attrs, Idx, 9, 1_000, 1_146, 1_658, 1_696,
         512, 512, E);
      Assert (E = None, "attr region encoded");
      Assert (Last = 146 + 512 + 38 + 512, "attribute region bytes");
      Assert
        (Buf (Buffer_Index (169) .. Buffer_Index (171)) =
           Byte_Buffer'([16#03#, 16#00#, 16#03#]),
         "first v3 attribute body");
   end Test_Attr_Region;

   function Suite return Access_Test_Suite is
      S : constant Access_Test_Suite := New_Suite;
   begin
      S.Add_Test
        (Runner.Create ("dense policy", Test_Policy'Access));
      S.Add_Test
        (Runner.Create ("dense sizes", Test_Sizes'Access));
      S.Add_Test
        (Runner.Create ("dense heap header", Test_Heap_Header'Access));
      S.Add_Test
        (Runner.Create ("dense direct block", Test_Direct_Block'Access));
      S.Add_Test
        (Runner.Create ("dense link node", Test_Link_Node'Access));
      S.Add_Test
        (Runner.Create ("dense attr node", Test_Attr_Node'Access));
      S.Add_Test
        (Runner.Create ("dense link region", Test_Link_Region'Access));
      S.Add_Test
        (Runner.Create ("dense attr region", Test_Attr_Region'Access));
      return S;
   end Suite;

end Dense_Write_Cases;
