--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  write_dense: v0.19.0 dense-storage writes. The file holds a root
--  group with 15 links (7 empty groups and 8 datasets), which forces
--  a fractal-heap link set and a type-5 name index; 64 attributes on
--  one dataset, 9 on the root, 9 on an empty group, and 9 on a
--  chunked dataset, all stored densely with type-8 name indexes.
--  Usage: write_dense <file> [contig]  (contig omits the chunked
--  dataset so the non-streamed planner is exercised too)

with Ada.Command_Line; use Ada.Command_Line;
with Ada.Text_IO; use Ada.Text_IO;
with Interfaces; use Interfaces;
with System;
with Hdf5_Spot; use Hdf5_Spot;
with Hdf5_Spot.Dataset; use Hdf5_Spot.Dataset;
with Hdf5_Spot.Groups;
with Hdf5_Spot.Writer;

procedure Write_Dense is
   use type Hdf5_Spot.Writer.Filter_Kind;

   Error  : Error_Kind;
   Groups : Hdf5_Spot.Groups.Group_Name_Array :=
     [others => (Len => 0, Text => [others => ' '])];
   Data   : Hdf5_Spot.Groups.Dataset_Spec_Array :=
     [others =>
        (Path_Len => 0, Path => [others => ' '], Rank => 0,
         Dims => [others => 0], D_Class => 0, D_Flags => 0,
         D_Size => 0, Data_Len => 0, Data_Addr => System.Null_Address,
         Chunk_Rank => 0, Chunk_Dims => [others => 0],
         Chunk_Filter => Hdf5_Spot.Writer.Filter_None,
         Chunk_Level => 0)];
   Attrs  : Hdf5_Spot.Groups.Attr_Spec_Array :=
     [others =>
        (Target_Len => 0, Target => [others => ' '],
         Name_Len => 0, Name => [others => ' '],
         D_Class => 0, D_Flags => 0, D_Size => 0,
         Data => [others => 0])];
   Values : Byte_Buffer (1 .. 8 * 16) := [others => 0];
   A      : Natural := 0;
   V      : Unsigned_32;

   procedure Set_Attr
     (Target : String;
      Name   : String;
      Value  : Integer)
   is
   begin
      A := A + 1;
      Attrs (A).Target_Len := Target'Length;
      Attrs (A).Target (1 .. Target'Length) := Target;
      Attrs (A).Name_Len := Name'Length;
      Attrs (A).Name (1 .. Name'Length) := Name;
      Attrs (A).D_Class := 0;
      Attrs (A).D_Flags := Hdf5_Spot.Writer.Order_Signed_LE;
      Attrs (A).D_Size := 4;
      V := Unsigned_32 (Value);
      Attrs (A).Data (1) := Unsigned_8 (V and 16#FF#);
      Attrs (A).Data (2) := Unsigned_8 (Shift_Right (V, 8) and 16#FF#);
      Attrs (A).Data (3) := Unsigned_8 (Shift_Right (V, 16) and 16#FF#);
      Attrs (A).Data (4) := Unsigned_8 (Shift_Right (V, 24) and 16#FF#);
   end Set_Attr;

   function Image2 (N : Natural) return String is
     (Character'Val (Character'Pos ('0') + N / 10)
      & Character'Val (Character'Pos ('0') + N mod 10));

   function Image1 (N : Natural) return String is
     (1 => Character'Val (Character'Pos ('0') + N));
begin
   if Argument_Count not in 1 .. 2 then
      Put_Line (Standard_Error, "usage: write_dense <file> [contig]");
      Set_Exit_Status (Failure);
      return;
   end if;

   --  Eight datasets, one of them chunked so the streamed planner
   --  also sees dense attributes.
   for D in 0 .. 7 loop
      Data (D + 1).Path_Len := 2;
      Data (D + 1).Path (1 .. 2) := "d" & Image1 (D);
      Data (D + 1).Rank := 1;
      Data (D + 1).Dims (1) := 4;
      Data (D + 1).D_Class := 0;
      Data (D + 1).D_Flags := Hdf5_Spot.Writer.Order_Signed_LE;
      Data (D + 1).D_Size := 4;
      Data (D + 1).Data_Len := 16;
      Data (D + 1).Data_Addr := Values (1 + D * 16)'Address;
      for I in 0 .. 3 loop
         V := Unsigned_32 (D * 10 + I);
         Values (D * 16 + I * 4 + 1) := Unsigned_8 (V and 16#FF#);
         Values (D * 16 + I * 4 + 2) :=
           Unsigned_8 (Shift_Right (V, 8) and 16#FF#);
         Values (D * 16 + I * 4 + 3) :=
           Unsigned_8 (Shift_Right (V, 16) and 16#FF#);
         Values (D * 16 + I * 4 + 4) :=
           Unsigned_8 (Shift_Right (V, 24) and 16#FF#);
      end loop;
   end loop;
   if Argument_Count = 1 then
      Data (8).Chunk_Rank := 1;
      Data (8).Chunk_Dims (1) := 1;
   end if;

   --  Seven empty groups: root then holds 15 links.
   for G in 0 .. 6 loop
      Groups (G + 1).Len := 2;
      Groups (G + 1).Text (1 .. 2) := "g" & Image1 (G);
   end loop;

   --  Dense attribute sets.
   for I in 0 .. 63 loop
      Set_Attr ("d0", "a" & Image2 (I), I);
   end loop;
   for I in 0 .. 8 loop
      Set_Attr ("", "ra" & Image1 (I), 100 + I);
   end loop;
   for I in 0 .. 8 loop
      Set_Attr ("g0", "ga" & Image1 (I), 200 + I);
   end loop;
   for I in 0 .. 8 loop
      Set_Attr ("d1", "b" & Image1 (I), 300 + I);
   end loop;
   for I in 0 .. 8 loop
      Set_Attr ("d7", "c" & Image1 (I), 400 + I);
   end loop;

   Hdf5_Spot.Groups.Create_Multi_File
     (Argument (1), 7, Groups, 8, Data, A, Attrs, Error);
   if Error /= None then
      Put_Line (Standard_Error, "write failed: " & Error_Kind'Image (Error));
      Set_Exit_Status (Failure);
   end if;
end Write_Dense;
