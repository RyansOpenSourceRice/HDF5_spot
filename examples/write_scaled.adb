--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  write_scaled: one file exercising the v0.17.0 writer scale-up:
--  a 5x5 int32 dataset with 3x3 chunks (partial edges), a 4,995-element
--  int32 dataset with 1-element chunks (three-level chunk B-tree), and
--  a 2 MiB contiguous int32 dataset (streamed in segments).
--  Usage: write_scaled <file>

with Ada.Command_Line; use Ada.Command_Line;
with Ada.Text_IO; use Ada.Text_IO;
with Interfaces; use Interfaces;
with System;
with Hdf5_Spot; use Hdf5_Spot;
with Hdf5_Spot.Dataset; use Hdf5_Spot.Dataset;
with Hdf5_Spot.Groups;
with Hdf5_Spot.Writer;

procedure Write_Scaled is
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
   Edge  : Byte_Buffer (1 .. 25 * 4) := [others => 0];
   Many  : Byte_Buffer (1 .. 4_995 * 4) := [others => 0];
   Big   : Byte_Buffer (1 .. 524_288 * 4) := [others => 0];
   V     : Unsigned_32;
begin
   if Argument_Count /= 1 then
      Put_Line (Standard_Error, "usage: write_scaled <file>");
      Set_Exit_Status (Failure);
      return;
   end if;

   for I in 0 .. 24 loop
      V := Unsigned_32 (I + 1);
      Edge (4 * I + 1) := Unsigned_8 (V and 16#FF#);
      Edge (4 * I + 2) := Unsigned_8 (Shift_Right (V, 8) and 16#FF#);
   end loop;
   for I in 0 .. 4_994 loop
      V := Unsigned_32 (I);
      Many (4 * I + 1) := Unsigned_8 (V and 16#FF#);
      Many (4 * I + 2) := Unsigned_8 (Shift_Right (V, 8) and 16#FF#);
   end loop;
   for I in 0 .. 524_287 loop
      V := Unsigned_32 (I mod 65_536);
      Big (4 * I + 1) := Unsigned_8 (V and 16#FF#);
      Big (4 * I + 2) := Unsigned_8 (Shift_Right (V, 8) and 16#FF#);
   end loop;

   Data (1).Path_Len := 4;
   Data (1).Path (1 .. 4) := "edge";
   Data (1).Rank := 2;
   Data (1).Dims (1) := 5;
   Data (1).Dims (2) := 5;
   Data (1).D_Class := 0;
   Data (1).D_Flags := Hdf5_Spot.Writer.Order_Signed_LE;
   Data (1).D_Size := 4;
   Data (1).Data_Len := 100;
   Data (1).Data_Addr := Edge'Address;
   Data (1).Chunk_Rank := 2;
   Data (1).Chunk_Dims (1) := 3;
   Data (1).Chunk_Dims (2) := 3;

   Data (2).Path_Len := 4;
   Data (2).Path (1 .. 4) := "many";
   Data (2).Rank := 1;
   Data (2).Dims (1) := 4_995;
   Data (2).D_Class := 0;
   Data (2).D_Flags := Hdf5_Spot.Writer.Order_Signed_LE;
   Data (2).D_Size := 4;
   Data (2).Data_Len := 19_980;
   Data (2).Data_Addr := Many'Address;
   Data (2).Chunk_Rank := 1;
   Data (2).Chunk_Dims (1) := 1;

   Data (3).Path_Len := 3;
   Data (3).Path (1 .. 3) := "big";
   Data (3).Rank := 1;
   Data (3).Dims (1) := 524_288;
   Data (3).D_Class := 0;
   Data (3).D_Flags := Hdf5_Spot.Writer.Order_Signed_LE;
   Data (3).D_Size := 4;
   Data (3).Data_Len := 2_097_152;
   Data (3).Data_Addr := Big'Address;

   Hdf5_Spot.Groups.Create_Multi_File
     (Argument (1), 0, Groups, 3, Data, 0, Attrs, Error);
   if Error /= None then
      Put_Line (Standard_Error, "write failed: " & Error'Image);
      Set_Exit_Status (Failure);
   end if;
end Write_Scaled;
