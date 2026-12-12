--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0

pragma SPARK_Mode (Off);

with Hdf5_Spot.Chunks;
with Hdf5_Spot.Filters;

package body Hdf5_Spot.Dataset_Stream is

   function Min64 (A : Unsigned_64; B : Unsigned_64) return Unsigned_64 is
     (if A < B then A else B);

   procedure Read
     (H            : Stream_File.Handle;
      View         : Dataset.Dataset_View;
      Header_Image : Byte_Buffer;
      S_Off        : Natural;
      S_Len        : Natural;
      Error        : out Error_Kind)
   is
      Elem : constant Natural := View.Datatype.Elem_Size;
      Rank : constant Natural := View.Rank;
      Buf  : Byte_Buffer (1 .. Buffer_Index (Max_Read_Chunk));
      Stored : Byte_Buffer (1 .. Buffer_Index (Max_Stored_Chunk));
      E    : Error_Kind;
   begin
      Error := Unsupported;
      if Rank not in 1 .. Dataset.Max_Dims
        or else Elem not in 1 | 2 | 4 | 8
      then
         return;
      end if;

      ---------------------------------------------------------------
      --  Compact storage: the bytes are inline in the header image.
      ---------------------------------------------------------------
      if View.Is_Compact then
         if View.Compact_Offset > Header_Image'Length
           or else View.Data_Size > Unsigned_64 (Header_Image'Length)
             - Unsigned_64 (View.Compact_Offset)
         then
            Error := Bad_Layout;
            return;
         end if;
         if View.Data_Size > 0 then
            Put (Header_Image
                   (Header_Image'First + View.Compact_Offset
                    .. Header_Image'First + View.Compact_Offset
                       + Natural (View.Data_Size) - 1));
         end if;
         Error := None;
         return;
      end if;

      ---------------------------------------------------------------
      --  Contiguous storage: stream the value in bounded segments.
      ---------------------------------------------------------------
      if not View.Is_Chunked then
         declare
            Cur : Dataset.Read_Cursor :=
              Dataset.Start_Reads (View.Data_Offset, View.Data_Size);
            Off : File_Offset;
            Len : Natural;
         begin
            while not Dataset.Is_Done (Cur) loop
               Dataset.Next_Segment (Cur, Max_Read_Chunk, Off, Len, E);
               if E /= None then
                  Error := E;
                  return;
               end if;
               Stream_File.Read_At
                 (H, Off, Buf (1 .. Buffer_Index (Len)), E);
               if E /= None then
                  Error := E;
                  return;
               end if;
               Put (Buf (1 .. Buffer_Index (Len)));
            end loop;
            Error := None;
            return;
         end;
      end if;

      ---------------------------------------------------------------
      --  Chunked storage.
      ---------------------------------------------------------------
      declare
         Cur : Chunks.Cursor;
         Chunk_Err : Error_Kind;
         CBytes : constant Unsigned_64 := View.Chunk_Bytes;
         CB     : constant Natural :=
           (if CBytes > Unsigned_64 (Max_Read_Chunk) then 0
            else Natural (CBytes));
         Grid : Dataset.Dim_Array := [others => 0];
         Stride : Dataset.Dim_Array := [others => 1];
         CStride : Dataset.Dim_Array := [others => 1];
         Dims : constant Dataset.Dim_Array := View.Dims;
         CDims : constant Dataset.Dim_Array := View.Chunk_Dims;
         Coord : Dataset.Dim_Array := [others => 0];
         Rows  : constant Unsigned_64 := Dims (Rank);
         Outer : Unsigned_64;
         Row_Within : Unsigned_64;
         Outer_Base : Unsigned_64;
         Cached_Valid : Boolean := False;
         Cached_Idx : Unsigned_64 := 0;
         Cached_Ent : Dataset.Chunk_Entry :=
           (Origin => [others => 0], Logical_Bytes => 0, Addr => 0,
            Stored_Size => 0, Filter_Mask => 0, Defined => False);
         Cached_Data : Byte_Buffer (1 .. Buffer_Index (Max_Read_Chunk));
         Cached_Loaded : Boolean := False;
         Fill_Unknown : Boolean := False;
         Fill_Pat : Byte_Buffer (1 .. Dataset.Max_Fill_Bytes) :=
           [others => 0];

         procedure Emit_Fill (Bytes : Unsigned_64; Err : out Error_Kind)
         is
            Pat : Byte_Buffer (1 .. 4_096);
            N : Natural;
            Left : Unsigned_64 := Bytes;
            Take : Natural;
         begin
            Err := None;
            if Bytes = 0 then
               return;
            end if;
            if Fill_Unknown then
               Err := Unsupported;
               return;
            end if;
            for I in 1 .. 4_096 loop
               Pat (I) := Fill_Pat
                 (Positive (((I - 1) mod Elem) + 1));
            end loop;
            while Left > 0 loop
               if Left > Unsigned_64 (4_096) then
                  Take := 4_096;
               else
                  Take := Natural (Left);
               end if;
               N := Take;
               Put (Pat (1 .. N));
               Left := Left - Unsigned_64 (N);
            end loop;
         end Emit_Fill;

         procedure Get_Chunk
           (Idx : Unsigned_64;
            Ent : out Dataset.Chunk_Entry;
            Def : out Boolean;
            Err : out Error_Kind)
         is
            N : Natural;
            Off : File_Offset;
         begin
            Err := None;
            if Cached_Valid and then Cached_Idx = Idx then
               Ent := Cached_Ent;
               Def := Cached_Ent.Defined;
               return;
            end if;
            Chunks.Find_Chunk (Cur, Idx, Ent, Def, Chunk_Err);
            if Chunk_Err /= None then
               Err := Chunk_Err;
               return;
            end if;
            Cached_Valid := True;
            Cached_Idx := Idx;
            Cached_Ent := Ent;
            Cached_Loaded := False;
            if Def and then View.Is_Filtered then
               if Ent.Stored_Size = 0
                 or else Ent.Stored_Size
                   > Unsigned_64 (Max_Stored_Chunk)
                 or else CB = 0
               then
                  Err := Bad_Layout;
                  return;
               end if;
               N := Natural (Ent.Stored_Size);
               Off := Ent.Addr;
               Stream_File.Read_At
                 (H, Off, Stored (1 .. Buffer_Index (N)), E);
               if E /= None then
                  Err := E;
                  return;
               end if;
               Filters.Decompress_Chunk
                 (Stored (1 .. Buffer_Index (N)), N,
                  Cached_Data (1 .. Buffer_Index (CB)), CB,
                  View.Has_Shuffle, View.Has_Deflate, Elem, E);
               if E /= None then
                  Err := E;
                  return;
               end if;
               Cached_Loaded := True;
            end if;
         end Get_Chunk;

      begin
         if Rank not in 1 .. Dataset.Max_Dims or else CDims (Rank) = 0 then
            Error := Unsupported;
            return;
         end if;

         --  Fill pattern (default zero, or the stored value).
         if not View.Fill.Known then
            Fill_Unknown := True;
         elsif View.Fill.Defined then
            if View.Fill.Len /= Elem then
               Fill_Unknown := True;
            else
               for I in 1 .. Elem loop
                  Fill_Pat (I) := View.Fill.Value (I);
               end loop;
            end if;
         end if;

         Chunks.Open (H, View, S_Off, S_Len, Cur, Chunk_Err);
         if Chunk_Err /= None then
            Error := Chunk_Err;
            return;
         end if;

         --  Chunk grid and row-major strides (last dimension fastest).
         for D in 1 .. Dataset.Max_Dims loop
            exit when D > Rank;
            if CDims (D) = 0 then
               Error := Unsupported;
               return;
            end if;
            Grid (D) := (Dims (D) - 1) / CDims (D) + 1;
         end loop;
         Stride (Rank) := 1;
         for D in reverse 1 .. Rank - 1 loop
            Stride (D) := Stride (D + 1) * Grid (D + 1);
         end loop;
         CStride (Rank) := 1;
         for D in reverse 1 .. Rank - 1 loop
            CStride (D) := CStride (D + 1) * CDims (D + 1);
         end loop;

         Outer := View.Total_Elems / Rows;
         for Row in 0 .. Outer - 1 loop
            --  Outer chunk origin and within-chunk row offset.
            Outer_Base := 0;
            Row_Within := 0;
            for D in 1 .. Dataset.Max_Dims loop
               exit when D > Rank - 1;
               Outer_Base := Outer_Base
                 + (Coord (D) / CDims (D)) * Stride (D);
               Row_Within := Row_Within
                 + (Coord (D) mod CDims (D)) * CStride (D);
            end loop;

            declare
               Col : Unsigned_64 := 0;
            begin
               while Col < Rows loop
                  declare
                     Last_Chunk : constant Unsigned_64 :=
                       Col / CDims (Rank);
                     Col_In : constant Unsigned_64 :=
                       Col mod CDims (Rank);
                     Run : constant Unsigned_64 :=
                       Min64 (CDims (Rank) - Col_In, Rows - Col);
                     Idx : constant Unsigned_64 :=
                       Outer_Base + Last_Chunk;
                     Ent : Dataset.Chunk_Entry;
                     Def : Boolean;
                     Run_Bytes : constant Unsigned_64 :=
                       Run * Unsigned_64 (Elem);
                     Within : constant Unsigned_64 :=
                       Row_Within + Col_In;
                     Byte_Off : Unsigned_64;
                     Left : Unsigned_64;
                     F_Off : File_Offset;
                  begin
                     Get_Chunk (Idx, Ent, Def, E);
                     if E /= None then
                        Error := E;
                        return;
                     end if;

                     if not Def then
                        Emit_Fill (Run_Bytes, E);
                        if E /= None then
                           Error := E;
                           return;
                        end if;
                     else
                        Byte_Off := Within * Unsigned_64 (Elem);
                        if View.Is_Filtered then
                           if not Cached_Loaded then
                              Error := Bad_Layout;
                              return;
                           end if;
                           if Byte_Off + Run_Bytes
                             > Unsigned_64 (CB)
                           then
                              Error := Bad_Layout;
                              return;
                           end if;
                           Put (Cached_Data
                                  (Buffer_Index (Byte_Off + 1)
                                   .. Buffer_Index
                                     (Byte_Off + Run_Bytes)));
                        else
                           if Ent.Addr = 0
                             or else Byte_Off > Unsigned_64'Last
                               - Unsigned_64 (Ent.Addr)
                           then
                              Error := Bad_Layout;
                              return;
                           end if;
                           F_Off := Ent.Addr + File_Offset (Byte_Off);
                           Left := Run_Bytes;
                           while Left > 0 loop
                              declare
                                 N : constant Natural :=
                                   (if Left > Unsigned_64 (Max_Read_Chunk)
                                    then Max_Read_Chunk
                                    else Natural (Left));
                              begin
                                 Stream_File.Read_At
                                   (H, F_Off, Buf (1 .. Buffer_Index (N)),
                                    E);
                                 if E /= None then
                                    Error := E;
                                    return;
                                 end if;
                                 Put (Buf (1 .. Buffer_Index (N)));
                                 F_Off := F_Off + File_Offset (N);
                                 Left := Left - Unsigned_64 (N);
                              end;
                           end loop;
                        end if;
                     end if;
                     Col := Col + Run;
                  end;
               end loop;
            end;

            --  Next row (last non-final dimension fastest).
            if Rank > 1 then
               declare
                  D : Natural := Rank - 1;
               begin
                  while D >= 1 loop
                     Coord (D) := Coord (D) + 1;
                     if Coord (D) < Dims (D) then
                        exit;
                     end if;
                     Coord (D) := 0;
                     D := D - 1;
                  end loop;
               end;
            end if;
         end loop;

         Error := None;
      end;
   end Read;

end Hdf5_Spot.Dataset_Stream;
