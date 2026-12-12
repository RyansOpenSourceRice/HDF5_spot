--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  read_dataset: stream a dataset's raw elements to stdout.
--  Usage: read_dataset <file> </dataset-path> > out.bin
--
--  Uses Hdf5_Spot.Dataset_Stream, so every chunk index kind (v1
--  B-tree, Single, Implicit, Fixed Array, Extensible Array, v2
--  B-tree) streams with bounded memory; partial-edge chunks and
--  unwritten (fill-value) chunks are handled. Filtered chunks are
--  decompressed one at a time (1 MiB logical chunk cap).

with Ada.Command_Line; use Ada.Command_Line;
with Ada.Text_IO; use Ada.Text_IO;
with Ada.Text_IO.Text_Streams;
with Interfaces; use Interfaces;
with Hdf5_Spot; use Hdf5_Spot;
with Hdf5_Spot.Dataset; use Hdf5_Spot.Dataset;
with Hdf5_Spot.Dataset_Stream;
with Hdf5_Spot.Superblock; use Hdf5_Spot.Superblock;
with Hdf5_Spot.Stream_File;
with Hdf5_Spot.Groups;

procedure Read_Dataset is
   H     : Hdf5_Spot.Stream_File.Handle;
   Error : Error_Kind;
   Head  : Byte_Buffer (1 .. 512) := [others => 0];
   Super : Superblock_View;
   Addr  : File_Offset;
   Hdr   : Byte_Buffer (1 .. Max_Header_Image) := [others => 0];
   Hdr_Total : Natural;
   View  : Dataset_View;
   Out_S : Ada.Text_IO.Text_Streams.Stream_Access;

   procedure Emit (Data : Byte_Buffer) is
   begin
      for I in Data'Range loop
         Unsigned_8'Write (Out_S, Data (I));
      end loop;
   end Emit;

   procedure Stream_Dataset is new Hdf5_Spot.Dataset_Stream.Read (Emit);
begin
   if Argument_Count /= 2 then
      Put_Line (Standard_Error, "usage: read_dataset <file> </dataset>");
      Set_Exit_Status (Failure);
      return;
   end if;
   Hdf5_Spot.Stream_File.Open_Read (Argument (1), H, Error);
   if Error /= None then
      Put_Line (Standard_Error, "open failed: " & Error'Image);
      Set_Exit_Status (Failure);
      return;
   end if;
   Hdf5_Spot.Stream_File.Read_At (H, 0, Head, Error);
   if Error /= None then
      Put_Line (Standard_Error, "read failed: " & Error'Image);
      Hdf5_Spot.Stream_File.Close (H);
      Set_Exit_Status (Failure);
      return;
   end if;
   Parse (Head, Head'First, Super, Error);
   if Error /= None then
      Put_Line (Standard_Error, "superblock: " & Error'Image);
      Hdf5_Spot.Stream_File.Close (H);
      Set_Exit_Status (Failure);
      return;
   end if;
   Hdf5_Spot.Groups.Resolve_Path
     (H, Super.Root_Header_Address,
      Super.Size_Of_Offsets, Super.Size_Of_Lengths,
      Argument (2), Addr, Error);
   if Error /= None then
      Put_Line (Standard_Error, "resolve failed: " & Error'Image);
      Hdf5_Spot.Stream_File.Close (H);
      Set_Exit_Status (Failure);
      return;
   end if;
   --  Headers may span continuation blocks (modern writers put
   --  messages there); the Groups reader assembles one image.
   Hdf5_Spot.Groups.Read_Header
     (H, Addr, Super.Size_Of_Offsets, Super.Size_Of_Lengths,
      Hdr, Hdr_Total, Error);
   if Error /= None then
      Put_Line (Standard_Error, "header read failed: " & Error'Image);
      Hdf5_Spot.Stream_File.Close (H);
      Set_Exit_Status (Failure);
      return;
   end if;
   Locate (Hdr (Hdr'First .. Hdr_Total), Hdr'First,
           Super.Size_Of_Offsets, Super.Size_Of_Lengths, View, Error);
   if Error /= None then
      Put_Line (Standard_Error, "dataset: " & Error'Image);
      Hdf5_Spot.Stream_File.Close (H);
      Set_Exit_Status (Failure);
      return;
   end if;

   Out_S := Ada.Text_IO.Text_Streams.Stream (Standard_Output);
   Stream_Dataset
     (H, View, Hdr (Hdr'First .. Hdr_Total),
      Super.Size_Of_Offsets, Super.Size_Of_Lengths, Error);
   Hdf5_Spot.Stream_File.Close (H);
   if Error /= None then
      Put_Line (Standard_Error, "dataset: " & Error'Image);
      Set_Exit_Status (Failure);
   end if;
end Read_Dataset;
