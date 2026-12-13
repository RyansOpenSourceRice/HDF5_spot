--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  write_unbounded: v0.18.0 streamed chunk metadata. One file holds
--  a 300,000-chunk rank-1 dataset (four-level v1 B-tree, well past
--  the old 5,000-chunk pool and 1 MiB metadata image), a 100,000-chunk
--  shuffled+deflated dataset, a small partial-edge rank-2 dataset, and
--  a rank-8 cube with one-element chunks (largest v1 node/key shape).
--  Usage: write_unbounded <file>

with Ada.Command_Line; use Ada.Command_Line;
with Ada.Text_IO; use Ada.Text_IO;
with Interfaces; use Interfaces;
with System;
with Hdf5_Spot; use Hdf5_Spot;
with Hdf5_Spot.Dataset; use Hdf5_Spot.Dataset;
with Hdf5_Spot.Groups;
with Hdf5_Spot.Writer;

procedure Write_Unbounded is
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
   Deep   : Byte_Buffer (1 .. 300_000 * 4) := [others => 0];
   Pairs  : Byte_Buffer (1 .. 200_000 * 4) := [others => 0];
   Grid   : Byte_Buffer (1 .. 33 * 17 * 4) := [others => 0];
   Cube   : Byte_Buffer (1 .. 256 * 4) := [others => 0];
   V      : Unsigned_32;
begin
   if Argument_Count /= 1 then
      Put_Line (Standard_Error, "usage: write_unbounded <file>");
      Set_Exit_Status (Failure);
      return;
   end if;

   for I in 0 .. 299_999 loop
      V := Unsigned_32 (I);
      Deep (4 * I + 1) := Unsigned_8 (V and 16#FF#);
      Deep (4 * I + 2) := Unsigned_8 (Shift_Right (V, 8) and 16#FF#);
      Deep (4 * I + 3) := Unsigned_8 (Shift_Right (V, 16) and 16#FF#);
      Deep (4 * I + 4) := Unsigned_8 (Shift_Right (V, 24) and 16#FF#);
   end loop;
   for I in 0 .. 199_999 loop
      V := Unsigned_32 ((I * 7) mod 65_536);
      Pairs (4 * I + 1) := Unsigned_8 (V and 16#FF#);
      Pairs (4 * I + 2) := Unsigned_8 (Shift_Right (V, 8) and 16#FF#);
   end loop;
   for I in 0 .. 33 * 17 - 1 loop
      V := Unsigned_32 (I + 1);
      Grid (4 * I + 1) := Unsigned_8 (V and 16#FF#);
      Grid (4 * I + 2) := Unsigned_8 (Shift_Right (V, 8) and 16#FF#);
   end loop;
   for I in 0 .. 255 loop
      V := Unsigned_32 (I + 1);
      Cube (4 * I + 1) := Unsigned_8 (V and 16#FF#);
      Cube (4 * I + 2) := Unsigned_8 (Shift_Right (V, 8) and 16#FF#);
   end loop;

   Data (1).Path_Len := 4;
   Data (1).Path (1 .. 4) := "deep";
   Data (1).Rank := 1;
   Data (1).Dims (1) := 300_000;
   Data (1).D_Class := 0;
   Data (1).D_Flags := Hdf5_Spot.Writer.Order_Signed_LE;
   Data (1).D_Size := 4;
   Data (1).Data_Len := 1_200_000;
   Data (1).Data_Addr := Deep'Address;
   Data (1).Chunk_Rank := 1;
   Data (1).Chunk_Dims (1) := 1;

   Data (2).Path_Len := 5;
   Data (2).Path (1 .. 5) := "pairs";
   Data (2).Rank := 1;
   Data (2).Dims (1) := 200_000;
   Data (2).D_Class := 0;
   Data (2).D_Flags := Hdf5_Spot.Writer.Order_Signed_LE;
   Data (2).D_Size := 4;
   Data (2).Data_Len := 800_000;
   Data (2).Data_Addr := Pairs'Address;
   Data (2).Chunk_Rank := 1;
   Data (2).Chunk_Dims (1) := 2;
   Data (2).Chunk_Filter := Hdf5_Spot.Writer.Filter_Shuffle_Deflate;
   Data (2).Chunk_Level := 1;

   Data (3).Path_Len := 4;
   Data (3).Path (1 .. 4) := "grid";
   Data (3).Rank := 2;
   Data (3).Dims (1) := 33;
   Data (3).Dims (2) := 17;
   Data (3).D_Class := 0;
   Data (3).D_Flags := Hdf5_Spot.Writer.Order_Signed_LE;
   Data (3).D_Size := 4;
   Data (3).Data_Len := 33 * 17 * 4;
   Data (3).Data_Addr := Grid'Address;
   Data (3).Chunk_Rank := 2;
   Data (3).Chunk_Dims (1) := 4;
   Data (3).Chunk_Dims (2) := 5;

   Data (4).Path_Len := 4;
   Data (4).Path (1 .. 4) := "cube";
   Data (4).Rank := 8;
   for I in 1 .. 8 loop
      Data (4).Dims (I) := 2;
      Data (4).Chunk_Dims (I) := 1;
   end loop;
   Data (4).D_Class := 0;
   Data (4).D_Flags := Hdf5_Spot.Writer.Order_Signed_LE;
   Data (4).D_Size := 4;
   Data (4).Data_Len := 256 * 4;
   Data (4).Data_Addr := Cube'Address;
   Data (4).Chunk_Rank := 8;

   Hdf5_Spot.Groups.Create_Multi_File
     (Argument (1), 0, Groups, 4, Data, 0, Attrs, Error);
   if Error /= None then
      Put_Line (Standard_Error, "write failed: " & Error'Image);
      Set_Exit_Status (Failure);
   end if;
end Write_Unbounded;
