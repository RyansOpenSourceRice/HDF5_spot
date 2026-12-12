--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0

pragma SPARK_Mode (On);

package body Hdf5_Spot.Dataset is

   --  Variable-width little-endian field (layout v4/v5 dimension
   --  sizes may use 1, 2, 3, 4 ... 8 bytes, not just 1/2/4/8).
   function Get_LE_Var
     (Buf   : Byte_Buffer;
      Pos   : Buffer_Index;
      Width : Natural) return Unsigned_64
   with
     Pre => Width in 1 .. 8
       and then Pos >= Buf'First
       and then Pos + Buffer_Index (Width) - 1 <= Buf'Last
   is
      R : Unsigned_64 := 0;
      P : Buffer_Index := Pos;
   begin
      for I in 0 .. Width - 1 loop
         pragma Loop_Invariant (Natural (P) = Natural (Pos) + I);
         R := R or Shift_Left (Unsigned_64 (Buf (P)), 8 * I);
         exit when I = Width - 1;
         P := P + 1;
      end loop;
      return R;
   end Get_LE_Var;

   --  All-ones value for a Size-of-Lengths field; HDF5 writes this
   --  maximum dimension for an unlimited dataspace dimension.
   function All_Ones (Width : Natural) return Unsigned_64 is
     (if Width >= 8 then Unsigned_64'Last
      elsif Width = 0 then 0
      else Shift_Left (Unsigned_64 (1), 8 * Width) - 1);

   function Grid_Count
     (Dims : Dim_Array; Chunk_Dims : Dim_Array; Rank : Natural)
      return Unsigned_64
   is
      R : Unsigned_64 := 1;
   begin
      if Rank not in 1 .. Max_Dims then
         return 0;
      end if;
      for D in 1 .. Max_Dims loop
         exit when D > Rank;
         declare
            CD : constant Unsigned_64 := Chunk_Dims (D);
            DM : constant Unsigned_64 := Dims (D);
         begin
            if CD = 0 then
               return 0;
            end if;
            if DM = 0 then
               return 0;
            end if;
            declare
               G : constant Unsigned_64 := (DM - 1) / CD + 1;
            begin
               if R = 0 then
                  return 0;
               end if;
               if G = 0 then
                  return 0;
               end if;
               if G > Unsigned_64'Last / R then
                  return Unsigned_64'Last;
               end if;
               R := R * G;
            end;
         end;
      end loop;
      return R;
   end Grid_Count;

   function Chunk_Logical_Bytes
     (View : Dataset_View; Origin : Dim_Array) return Unsigned_64
   is
      R : Unsigned_64 := 1;
      E : constant Natural := View.Datatype.Elem_Size;
   begin
      if View.Rank not in 1 .. Max_Dims or else E not in 1 | 2 | 4 | 8 then
         return 0;
      end if;
      for D in 1 .. Max_Dims loop
         exit when D > View.Rank;
         declare
            DM : constant Unsigned_64 := View.Dims (D);
            CD : constant Unsigned_64 := View.Chunk_Dims (D);
            OG : constant Unsigned_64 := Origin (D);
         begin
            if CD = 0 then
               return 0;
            end if;
            if OG >= DM then
               return 0;
            end if;
            declare
               Avail : constant Unsigned_64 := DM - OG;
               Ext   : constant Unsigned_64 :=
                 (if CD < Avail then CD else Avail);
            begin
               if R = 0 then
                  return 0;
               end if;
               if Ext > Unsigned_64'Last / R then
                  return 0;
               end if;
               R := R * Ext;
            end;
         end;
      end loop;
      if R > Unsigned_64'Last / Unsigned_64 (E) then
         return 0;
      end if;
      return R * Unsigned_64 (E);
   end Chunk_Logical_Bytes;

   function Linear_Index
     (View : Dataset_View; Origin : Dim_Array) return Unsigned_64
   is
      Idx    : Unsigned_64 := 0;
      Stride : Unsigned_64 := 1;
   begin
      if View.Rank not in 1 .. Max_Dims then
         return 0;
      end if;
      for K in 1 .. View.Rank loop
         declare
            D  : constant Natural := View.Rank + 1 - K;
            CD : constant Unsigned_64 := View.Chunk_Dims (D);
            DM : constant Unsigned_64 := View.Dims (D);
         begin
            if CD = 0 then
               return 0;
            end if;
            if DM = 0 then
               return 0;
            end if;
            declare
               G : constant Unsigned_64 := (DM - 1) / CD + 1;
            begin
               if Stride = 0 then
                  return 0;
               end if;
               if G = 0 then
                  return 0;
               end if;
               if (Origin (D) / CD) > Unsigned_64'Last / Stride then
                  return 0;
               end if;
               Idx := Idx + (Origin (D) / CD) * Stride;
               if G > Unsigned_64'Last / Stride then
                  return 0;
               end if;
               Stride := Stride * G;
            end;
         end;
      end loop;
      return Idx;
   end Linear_Index;

   --  Second half of Locate for contiguous layouts, split out so each
   --  verification condition stays small and the prover stays fast.
   procedure Finish_Locate
     (Rank      : Natural;
      Dims      : Dim_Array;
      Max_Dims_Arr : Dim_Array;
      Unlimited : Bool_Array;
      D_Class   : Unsigned_8;
      D_Size    : Natural;
      D_BE      : Boolean;
      Data_Addr : Unsigned_64;
      Fill      : Fill_Info;
      View      : out Dataset_View;
      Error     : out Error_Kind)
   with
     Pre => Rank in 1 .. Max_Dims
       and then D_Size in 1 | 2 | 4 | 8
       and then (D_Class = Class_Fixed_Point
                 or else D_Class = Class_Floating)
   is
      Total    : Unsigned_64 := 1;
      Data_Len : Unsigned_64;
   begin
      View :=
        (Rank        => Rank,
         Dims        => Dims,
         Max_Dims_Arr => Max_Dims_Arr,
         Unlimited   => Unlimited,
         Total_Elems => 0,
         Datatype    =>
           (Class_Code => D_Class, Elem_Size => D_Size,
            Big_Endian => False),
         Data_Offset => Data_Addr,
         Data_Size   => 0,
         Is_Chunked  => False,
         Is_Compact  => False,
         Compact_Offset => 0,
         Chunk_Dims  => [others => 0],
         Is_Filtered => False,
         Has_Shuffle => False,
         Has_Deflate => False,
         Chunk_Index => Index_None,
         Index_Addr  => 0,
         Index_Page_Bits => 0,
         Chunk_Count => 0,
         Chunk_Bytes => 0,
         Single_Stored => 0,
         Layout_Version => 0,
         Fill        => Fill);
      Error := Unsupported;

      if D_BE then
         return;
      end if;

      for D in 1 .. Max_Dims loop
         exit when D > Rank;
         if Dims (D) = 0
           or else Total > Unsigned_64'Last / Dims (D)
         then
            return;
         end if;
         Total := Total * Dims (D);
      end loop;

      if Total > Unsigned_64'Last / Unsigned_64 (D_Size) then
         return;
      end if;
      Data_Len := Total * Unsigned_64 (D_Size);
      if Data_Len > Unsigned_64'Last - Data_Addr then
         Error := Bad_Offset;
         return;
      end if;

      View.Total_Elems := Total;
      View.Data_Size := Data_Len;
      Error := None;
   end Finish_Locate;

   --  Compact validation: the inline byte count must equal the
   --  dataspace's logical size exactly, so a truncated or padded
   --  layout can never be read as data.
   procedure Finish_Compact_Locate
     (Rank      : Natural;
      Dims      : Dim_Array;
      Max_Dims_Arr : Dim_Array;
      Unlimited : Bool_Array;
      D_Class   : Unsigned_8;
      D_Size    : Natural;
      D_BE      : Boolean;
      Compact_At : Natural;
      Compact_Size : Natural;
      Fill      : Fill_Info;
      View      : out Dataset_View;
      Error     : out Error_Kind)
   with
     Pre => Rank in 1 .. Max_Dims
       and then D_Size in 1 | 2 | 4 | 8
       and then (D_Class = Class_Fixed_Point
                 or else D_Class = Class_Floating)
   is
      Total    : Unsigned_64 := 1;
      Data_Len : Unsigned_64;
   begin
      View :=
        (Rank        => Rank,
         Dims        => Dims,
         Max_Dims_Arr => Max_Dims_Arr,
         Unlimited   => Unlimited,
         Total_Elems => 0,
         Datatype    =>
           (Class_Code => D_Class, Elem_Size => D_Size,
            Big_Endian => False),
         Data_Offset => 0,
         Data_Size   => 0,
         Is_Chunked  => False,
         Is_Compact  => False,
         Compact_Offset => 0,
         Chunk_Dims  => [others => 0],
         Is_Filtered => False,
         Has_Shuffle => False,
         Has_Deflate => False,
         Chunk_Index => Index_None,
         Index_Addr  => 0,
         Index_Page_Bits => 0,
         Chunk_Count => 0,
         Chunk_Bytes => 0,
         Single_Stored => 0,
         Layout_Version => 0,
         Fill        => Fill);
      Error := Unsupported;

      if D_BE then
         return;
      end if;

      for D in 1 .. Max_Dims loop
         exit when D > Rank;
         if Dims (D) = 0
           or else Total > Unsigned_64'Last / Dims (D)
         then
            return;
         end if;
         Total := Total * Dims (D);
      end loop;

      if Total > Unsigned_64'Last / Unsigned_64 (D_Size) then
         return;
      end if;
      Data_Len := Total * Unsigned_64 (D_Size);
      if Data_Len /= Unsigned_64 (Compact_Size) then
         return;
      end if;

      View.Total_Elems := Total;
      View.Data_Size := Data_Len;
      View.Is_Compact := True;
      View.Compact_Offset := Compact_At;
      Error := None;
   end Finish_Compact_Locate;

   --  Filter pipeline parser (kept verbatim from the v0.6.x reader).
   procedure Parse_Filter_Pipeline
     (Buf         : Byte_Buffer;
      Msg_Pos     : Buffer_Index;
      Msg_Size    : Natural;
      Elem_Size   : Natural;
      Has_Shuffle : out Boolean;
      Has_Deflate : out Boolean;
      Error       : out Error_Kind)
   is
      NF  : Natural;
      P   : Buffer_Index;
      Left : Natural;
   begin
      Has_Shuffle := False;
      Has_Deflate := False;
      Error := Unsupported;
      if Elem_Size not in 1 | 2 | 4 | 8 then
         return;
      end if;
      if Msg_Size not in 8 .. 120 then
         return;
      end if;
      if Buf (Msg_Pos) = 2 then
         --  Version 2: built-in filters (id < 256) omit the name
         --  length and name fields; each entry is id(2) flags(2)
         --  nvalues(2) then 4-byte client values, unpadded.
         if Msg_Size < 12 then
            return;
         end if;
         NF := Natural (Buf (Msg_Pos + 1));
         if NF not in 1 .. 2 then
            return;
         end if;
         P := Msg_Pos + 2;
         Left := Msg_Size - 2;
         for F in 1 .. 2 loop
            pragma Loop_Invariant (P >= Msg_Pos);
            pragma Loop_Invariant (Left <= 120);
            exit when F > NF;
            if Left < 10 then
               return;
            end if;
            if P + 9 > Buf'Last then
               Error := Truncated;
               return;
            end if;
            declare
               Fid   : constant Unsigned_16 := Get_U16_LE (Buf, P);
               Flags : constant Unsigned_16 := Get_U16_LE (Buf, P + 2);
               NCD   : constant Unsigned_16 := Get_U16_LE (Buf, P + 4);
               CD    : constant Unsigned_32 := Get_U32_LE (Buf, P + 6);
            begin
               if Flags /= 0 and then Flags /= 1 then
                  return;
               end if;
               if Fid /= 1 and then Fid /= 2 then
                  return;
               end if;
               if Fid = 1 and then Has_Deflate then
                  return;
               end if;
               if Fid = 2 and then Has_Shuffle then
                  return;
               end if;
               if Fid = 2 and then Has_Deflate then
                  return;
               end if;
               if NCD /= 1 then
                  return;
               end if;
               if Fid = 1 then
                  if CD > 9 then
                     return;
                  end if;
                  Has_Deflate := True;
               else
                  if Unsigned_64 (CD) /= Unsigned_64 (Elem_Size) then
                     return;
                  end if;
                  Has_Shuffle := True;
               end if;
            end;
            P := P + 10;
            Left := Left - 10;
         end loop;
         if Left /= 0 then
            Has_Shuffle := False;
            Has_Deflate := False;
            return;
         end if;
         if not Has_Shuffle and then not Has_Deflate then
            return;
         end if;
         Error := None;
         return;
      end if;
      if Buf (Msg_Pos) /= 1 then
         return;
      end if;
      NF := Natural (Buf (Msg_Pos + 1));
      if NF not in 1 .. 2 then
         return;
      end if;
      for I in 2 .. 7 loop
         if Buf (Msg_Pos + I) /= 0 then
            return;
         end if;
      end loop;
      P := Msg_Pos + 8;
      Left := Msg_Size - 8;
      for F in 1 .. 2 loop
         pragma Loop_Invariant (P >= Msg_Pos);
         pragma Loop_Invariant (Left <= 120);
         exit when F > NF;
         if Left < 8 then
            return;
         end if;
         if P + 7 > Buf'Last then
            Error := Truncated;
            return;
         end if;
         declare
            Fid     : constant Unsigned_16 := Get_U16_LE (Buf, P);
            NameLen : constant Unsigned_16 := Get_U16_LE (Buf, P + 2);
            Flags   : constant Unsigned_16 := Get_U16_LE (Buf, P + 4);
            NCD     : constant Unsigned_16 := Get_U16_LE (Buf, P + 6);
            NamePad : Natural;
            CD_Pos  : Buffer_Index;
            CD      : Unsigned_32;
         begin
            if Flags /= 0 and then Flags /= 1 then
               return;
            end if;
            if Fid /= 1 and then Fid /= 2 then
               return;
            end if;
            if Fid = 1 and then Has_Deflate then
               return;
            end if;
            if Fid = 2 and then Has_Shuffle then
               return;
            end if;
            if Fid = 2 and then Has_Deflate then
               return;
            end if;
            if NameLen /= 0 and then NameLen /= 8 then
               return;
            end if;
            if NCD /= 1 then
               return;
            end if;
            NamePad := (if NameLen = 0 then 0 else 8);
            if Left < 8 + NamePad + 8 then
               return;
            end if;
            if P + Buffer_Index (8 + NamePad + 7) > Buf'Last then
               Error := Truncated;
               return;
            end if;
            if NameLen = 8 then
               if Fid = 1 then
                  if Buf (P + 8) /= Character'Pos ('d')
                    or else Buf (P + 9) /= Character'Pos ('e')
                    or else Buf (P + 10) /= Character'Pos ('f')
                    or else Buf (P + 11) /= Character'Pos ('l')
                    or else Buf (P + 12) /= Character'Pos ('a')
                    or else Buf (P + 13) /= Character'Pos ('t')
                    or else Buf (P + 14) /= Character'Pos ('e')
                    or else Buf (P + 15) /= 0
                  then
                     return;
                  end if;
               else
                  if Buf (P + 8) /= Character'Pos ('s')
                    or else Buf (P + 9) /= Character'Pos ('h')
                    or else Buf (P + 10) /= Character'Pos ('u')
                    or else Buf (P + 11) /= Character'Pos ('f')
                    or else Buf (P + 12) /= Character'Pos ('f')
                    or else Buf (P + 13) /= Character'Pos ('l')
                    or else Buf (P + 14) /= Character'Pos ('e')
                    or else Buf (P + 15) /= 0
                  then
                     return;
                  end if;
               end if;
            end if;
            CD_Pos := P + Buffer_Index (8 + NamePad);
            CD := Get_U32_LE (Buf, CD_Pos);
            if Fid = 1 then
               if CD > 9 then
                  return;
               end if;
               Has_Deflate := True;
            else
               if Unsigned_64 (CD) /= Unsigned_64 (Elem_Size) then
                  return;
               end if;
               Has_Shuffle := True;
            end if;
            P := CD_Pos + 8;
            Left := Left - (8 + NamePad + 8);
         end;
      end loop;
      if Left /= 0 then
         Has_Shuffle := False;
         Has_Deflate := False;
         return;
      end if;
      if not Has_Shuffle and then not Has_Deflate then
         return;
      end if;
      Error := None;
   end Parse_Filter_Pipeline;

   --  Chunked validation. Chunk dimensions are 1 .. the dataspace
   --  dimension; they need not divide it (the last chunk is partial).
   --  The chunk count is product(ceil(dim/chunk)) with no fixed cap.
   --  Filtered chunks must fit Max_Read_Chunk because decompression is
   --  whole-chunk; unfiltered chunks stream in segments and may be
   --  larger. Index-kind-specific cross-checks happen in Chunks.
   procedure Finish_Chunked_Locate
     (Rank       : Natural;
      Dims       : Dim_Array;
      Max_Dims_Arr : Dim_Array;
      Unlimited  : Bool_Array;
      D_Class    : Unsigned_8;
      D_Size     : Natural;
      D_BE       : Boolean;
      Index      : Chunk_Index_Kind;
      Index_Addr : Unsigned_64;
      Page_Bits  : Natural;
      Single_Stored : Unsigned_64;
      Layout_Ver : Natural;
      Dim_Count  : Natural;
      C_Dims     : Dim_Array;
      C_Elem     : Natural;
      F_Filtered : Boolean;
      F_Shuffle  : Boolean;
      F_Deflate  : Boolean;
      Fill       : Fill_Info;
      View       : out Dataset_View;
      Error      : out Error_Kind)
   with
     Pre => Rank in 1 .. Max_Dims
       and then D_Size in 1 | 2 | 4 | 8
       and then (D_Class = Class_Fixed_Point
                 or else D_Class = Class_Floating)
   is
      Total       : Unsigned_64 := 1;
      Chunk_Elems : Unsigned_64 := 1;
      Chunk_Bytes : Unsigned_64;
      Data_Len    : Unsigned_64;
      Grid        : Unsigned_64;
      Stored      : Unsigned_64 := Single_Stored;
   begin
      View :=
        (Rank        => Rank,
         Dims        => Dims,
         Max_Dims_Arr => Max_Dims_Arr,
         Unlimited   => Unlimited,
         Total_Elems => 0,
         Datatype    =>
           (Class_Code => D_Class, Elem_Size => D_Size,
            Big_Endian => False),
         Data_Offset => 0,
         Data_Size   => 0,
         Is_Chunked  => False,
         Is_Compact  => False,
         Compact_Offset => 0,
         Chunk_Dims  => C_Dims,
         Is_Filtered => False,
         Has_Shuffle => False,
         Has_Deflate => False,
         Chunk_Index => Index,
         Index_Addr  => Index_Addr,
         Index_Page_Bits => Page_Bits,
         Chunk_Count => 0,
         Chunk_Bytes => 0,
         Single_Stored => Single_Stored,
         Layout_Version => Layout_Ver,
         Fill        => Fill);
      Error := Unsupported;

      if D_BE then
         return;
      end if;
      if Dim_Count /= Rank + 1 then
         return;
      end if;
      if C_Elem /= D_Size then
         return;
      end if;

      for D in 1 .. Max_Dims loop
         exit when D > Rank;
         if Dims (D) = 0
           or else C_Dims (D) = 0
           or else C_Dims (D) > Dims (D)
         then
            return;
         end if;
         if Total > Unsigned_64'Last / Dims (D) then
            return;
         end if;
         Total := Total * Dims (D);
         if Chunk_Elems > Unsigned_64'Last / C_Dims (D) then
            return;
         end if;
         Chunk_Elems := Chunk_Elems * C_Dims (D);
      end loop;

      if Chunk_Elems = 0
        or else Chunk_Elems > Unsigned_64'Last / Unsigned_64 (D_Size)
      then
         return;
      end if;
      Chunk_Bytes := Chunk_Elems * Unsigned_64 (D_Size);
      if Total > Unsigned_64'Last / Unsigned_64 (D_Size) then
         return;
      end if;
      Data_Len := Total * Unsigned_64 (D_Size);
      Grid := Grid_Count (Dims, C_Dims, Rank);
      if Grid = 0 or else Grid = Unsigned_64'Last then
         return;
      end if;

      if F_Filtered then
         if (not F_Shuffle and then not F_Deflate)
           or else Chunk_Bytes > Unsigned_64 (Max_Read_Chunk)
         then
            return;
         end if;
      else
         if F_Shuffle or else F_Deflate then
            return;
         end if;
      end if;

      --  Index-specific checks. A single-chunk index describes the
      --  whole (one-chunk) dataspace; the implicit index stores
      --  full chunks contiguously at the layout address, so it needs
      --  exact division and no filters.
      if Index not in Index_Implicit | Index_V1_Btree | Index_Single
        | Index_Fixed_Array | Index_Extensible_Array | Index_V2_Btree
      then
         return;
      end if;
      if Index = Index_Single then
         if Grid /= 1 then
            return;
         end if;
         if F_Filtered then
            if Stored = 0
              or else Stored > Unsigned_64 (Max_Stored_Chunk)
            then
               return;
            end if;
         else
            if Stored /= 0 then
               return;
            end if;
            Stored := Chunk_Bytes;
         end if;
      end if;
      if Index = Index_Implicit then
         if F_Filtered then
            return;
         end if;
         for D in 1 .. Max_Dims loop
            exit when D > Rank;
            if C_Dims (D) = 0 then
               return;
            end if;
            if Dims (D) mod C_Dims (D) /= 0 then
               return;
            end if;
         end loop;
      end if;

      View.Total_Elems := Total;
      View.Data_Size := Data_Len;
      View.Is_Chunked := True;
      View.Is_Filtered := F_Filtered;
      View.Has_Shuffle := F_Shuffle;
      View.Has_Deflate := F_Deflate;
      View.Chunk_Count := Grid;
      View.Chunk_Bytes := Chunk_Bytes;
      View.Single_Stored := Stored;
      Error := None;
   end Finish_Chunked_Locate;

   procedure Locate
     (Buf     : Byte_Buffer;
      Hdr_Pos : Buffer_Index;
      S_Off   : Natural;
      S_Len   : Natural;
      View    : out Dataset_View;
      Error   : out Error_Kind)
   is
      Msg_Count : Unsigned_16;
      Hdr_Size  : Unsigned_32;
      P         : Buffer_Index;
      M_Type    : Unsigned_16;
      M_Size    : Unsigned_16;
      Rank      : Natural := 0;
      Dims      : Dim_Array := [others => 0];
      Max_Dims_Arr : Dim_Array := [others => 0];
      Unlimited : Bool_Array := [others => False];
      Slots     : Natural;
      Need      : Natural;
      D_Class   : Unsigned_8 := 16#FF#;
      D_Size    : Natural := 0;
      D_BE      : Boolean := False;
      Have_Space : Boolean := False;
      Have_Type  : Boolean := False;
      Have_Data  : Boolean := False;
      Data_Addr : Unsigned_64 := 0;
      Have_Chunked : Boolean := False;
      Has_Filter_Raw : Boolean := False;
      Filter_Pos   : Buffer_Index := Buffer_Index'First;
      Filter_Size  : Natural := 0;
      F_Filtered : Boolean := False;
      F_Shuffle  : Boolean := False;
      F_Deflate  : Boolean := False;
      Dim_Count    : Natural := 0;
      C_Dims       : Dim_Array := [others => 0];
      C_Elem       : Natural := 0;
      Idx_Kind     : Chunk_Index_Kind := Index_None;
      Idx_Addr     : Unsigned_64 := 0;
      Idx_Page_Bits : Natural := 0;
      Single_Stored : Unsigned_64 := 0;
      Layout_Ver   : Natural := 0;
      Have_Compact : Boolean := False;
      Compact_Size : Natural := 0;
      Compact_At   : Natural := 0;
      Fill         : Fill_Info := Default_Fill;
   begin
      View :=
        (Rank        => 0,
         Dims        => [others => 0],
         Max_Dims_Arr => [others => 0],
         Unlimited   => [others => False],
         Total_Elems => 0,
         Datatype    =>
           (Class_Code => 16#FF#, Elem_Size => 1, Big_Endian => True),
         Data_Offset => 0,
         Data_Size   => 0,
         Is_Chunked  => False,
         Is_Compact  => False,
         Compact_Offset => 0,
         Chunk_Dims  => [others => 0],
         Is_Filtered => False,
         Has_Shuffle => False,
         Has_Deflate => False,
         Chunk_Index => Index_None,
         Index_Addr  => 0,
         Index_Page_Bits => 0,
         Chunk_Count => 0,
         Chunk_Bytes => 0,
         Single_Stored => 0,
         Layout_Version => 0,
         Fill        => Default_Fill);
      Error := Bad_Version;

      --  Object header v1 prefix is 16 bytes: version(1)
      --  reserved(1) msg_count(2) refcount(4) header_size(4)
      --  reserved(4). Messages are 8-byte aligned; the stored size
      --  already includes body padding to a multiple of eight.
      if Buf (Hdr_Pos) /= 1 then
         return;
      end if;
      Msg_Count := Get_U16_LE (Buf, Hdr_Pos + 2);
      Hdr_Size := Get_U32_LE (Buf, Hdr_Pos + 8);
      pragma Unreferenced (Hdr_Size);

      Error := Unsupported;
      if Msg_Count = 0 or else Msg_Count > 64 then
         return;
      end if;

      P := Hdr_Pos + 16;
      for M in 1 .. 64 loop
         pragma Loop_Invariant (P >= Hdr_Pos + 16);
         pragma Loop_Invariant (P <= Buf'Last + 8);
         exit when M > Natural (Msg_Count);
         --  Message header: type(2) size(2) flags(1) reserved(3).
         if P + 7 > Buf'Last then
            Error := Truncated;
            return;
         end if;
         M_Type := Get_U16_LE (Buf, P);
         M_Size := Get_U16_LE (Buf, P + 2);

         if M_Size > 1_024 then
            --  A compact layout carries its data inline and is the
            --  only message that may exceed the metadata guard.
            if not (M_Type = Msg_Data_Layout
                    and then M_Size >= 4
                    and then P + 9 <= Buf'Last
                    and then Buf (P + 8) in 3 .. 5
                    and then Buf (P + 9) = Layout_Compact)
            then
               Error := Unsupported;
               return;
            end if;
         end if;
         if P + 8 + Natural (M_Size) > Buf'Last + 1 then
            Error := Truncated;
            return;
         end if;

         if M_Type = Msg_Dataspace then
            --  v1: ver(1) ndims(1) flags(1) res(5) then S_Len-sized
            --  dims (all current, then all maxima when bit 0 is set).
            --  v2 drops the permutation index and adds a type byte.
            if Natural (M_Size) >= 4 then
               declare
                  Ver    : constant Unsigned_8 := Buf (P + 8);
                  D_Num  : constant Natural := Natural (Buf (P + 9));
                  Sp_Flg : constant Unsigned_8 := Buf (P + 10);
                  Sp_Type : constant Unsigned_8 := Buf (P + 11);
                  Body_Hdr : Natural := 0;
                  Max_Present : Boolean := False;
                  Valid  : Boolean := False;
               begin
                  if Ver = 1 and then Natural (M_Size) >= 8 then
                     Body_Hdr := 8;
                     Max_Present := (Sp_Flg and 16#01#) /= 0;
                     Valid := D_Num in 1 .. Max_Dims
                       and then (Sp_Flg and 16#02#) = 0;
                  elsif Ver = 2 then
                     Body_Hdr := 4;
                     Max_Present := (Sp_Flg and 16#01#) /= 0;
                     Valid := Sp_Type = 1
                       and then D_Num in 1 .. Max_Dims;
                  end if;
                  if Valid then
                     declare
                        Slot_Count : constant Natural :=
                          (if Max_Present then 2 else 1);
                     begin
                        Slots := D_Num * Slot_Count;
                        Need := Body_Hdr + Slots * S_Len;
                        if Natural (M_Size) >= Need then
                           Rank := D_Num;
                           for D in 1 .. Max_Dims loop
                              exit when D > D_Num;
                              declare
                                 Off : constant Natural :=
                                   8 + Body_Hdr + (D - 1) * S_Len;
                                 Q   : constant Buffer_Index :=
                                   P + Buffer_Index (Off);
                              begin
                                 Dims (D) :=
                                   Get_Offset_LE (Buf, Q, S_Len);
                                 if Max_Present then
                                    declare
                                       MOff : constant Natural :=
                                         8 + Body_Hdr
                                         + D_Num * S_Len
                                         + (D - 1) * S_Len;
                                       MQ : constant Buffer_Index :=
                                         P + Buffer_Index (MOff);
                                    begin
                                       Max_Dims_Arr (D) :=
                                         Get_Offset_LE (Buf, MQ, S_Len);
                                    end;
                                 else
                                    Max_Dims_Arr (D) := Dims (D);
                                 end if;
                                 Unlimited (D) :=
                                   Max_Dims_Arr (D) = All_Ones (S_Len);
                              end;
                           end loop;
                           Have_Space := True;
                        end if;
                     end;
                  end if;
               end;
            end if;
         elsif M_Type = Msg_Datatype then
            --  class+ver(1) bits(3) size(4): fixed(0)/float(1) only.
            if M_Size >= 8 then
               D_Class := Buf (P + 8) and 16#0F#;
               declare
                  Raw : constant Unsigned_32 := Get_U32_LE (Buf, P + 12);
               begin
                  D_Size := (if Raw in 1 | 2 | 4 | 8 then Natural (Raw)
                             else 0);
               end;
               D_BE := (Buf (P + 9) and 16#01#) /= 0;
               if (D_Class = Class_Fixed_Point
                   or else D_Class = Class_Floating)
                 and then D_Size /= 0
               then
                  Have_Type := True;
               end if;
            end if;
         elsif M_Type = Msg_Fill_Value then
            --  Fill value: version 2 (alloc, fill time, defined,
            --  INT32 size, value) or version 3 (flags, UINT32 size,
            --  value). The library default is zero bytes; an
            --  unparsable form stays Unknown and is only fatal if a
            --  hole is actually read.
            if M_Size >= 1 then
               declare
                  Ver : constant Unsigned_8 := Buf (P + 8);
                  Known : Boolean := False;
                  Defined : Boolean := False;
                  FLen : Natural := 0;
                  FBuf : Fill_Array := [others => 0];
               begin
                  if Ver = 3 and then M_Size >= 2 then
                     declare
                        Flags : constant Unsigned_8 := Buf (P + 9);
                     begin
                        if (Flags and 16#10#) /= 0 then
                           Known := False;
                        elsif (Flags and 16#20#) /= 0 then
                           if M_Size >= 6 then
                              declare
                                 Raw : constant Unsigned_32 :=
                                   Get_U32_LE (Buf, P + 10);
                              begin
                                 if Raw = Unsigned_32 (D_Size)
                                   and then Raw <= Unsigned_32 (Max_Fill_Bytes)
                                   and then Natural (M_Size) >= 6 + Natural (Raw)
                                 then
                                    FLen := Natural (Raw);
                                    for I in 1 .. FLen loop
                                       FBuf (I) := Buf (P + 14
                                         + Buffer_Index (I) - 1);
                                    end loop;
                                    Defined := True;
                                    Known := True;
                                 end if;
                              end;
                           end if;
                        else
                           Defined := False;
                           Known := True;
                        end if;
                     end;
                  elsif Ver = 2 and then M_Size >= 4 then
                     if Buf (P + 11) = 0 then
                        Defined := False;
                        Known := True;
                     elsif M_Size >= 8 then
                        declare
                           Raw : constant Unsigned_32 :=
                             Get_U32_LE (Buf, P + 12);
                        begin
                           if Raw = Unsigned_32 (D_Size)
                             and then Raw <= Unsigned_32 (Max_Fill_Bytes)
                             and then Natural (M_Size) >= 8 + Natural (Raw)
                           then
                              FLen := Natural (Raw);
                              for I in 1 .. FLen loop
                                 FBuf (I) := Buf (P + 16
                                   + Buffer_Index (I) - 1);
                              end loop;
                              Defined := True;
                              Known := True;
                           end if;
                        end;
                     end if;
                  end if;
                  Fill := (Known => Known, Defined => Defined,
                           Len => FLen, Value => FBuf);
               end;
            end if;
         elsif M_Type = Msg_Data_Layout then
            if M_Size < 2 or else P + 9 > Buf'Last then
               Error := Truncated;
               return;
            end if;
            --  Contiguous: versions 3/4/5 share the same body (class
            --  byte, then address and length).
            if Natural (M_Size) >= 4
              and then Buf (P + 8) in 3 .. 5
              and then Buf (P + 9) = Layout_Compact
            then
               --  Compact: class then a U16 byte count, data inline.
               declare
                  Sz : constant Unsigned_16 := Get_U16_LE (Buf, P + 10);
               begin
                  if Natural (Sz) + 4 <= Natural (M_Size)
                    and then (Natural (Sz) = 0
                              or else P + 11
                                + Buffer_Index (Natural (Sz))
                                <= Buf'Last)
                  then
                     Have_Compact := True;
                     Compact_Size := Natural (Sz);
                     Compact_At := Natural ((P + 12) - Buf'First);
                  end if;
               end;
            elsif Natural (M_Size) >= 2 + S_Off
              and then Buf (P + 8) in 3 .. 5
              and then Buf (P + 9) = Layout_Contiguous
            then
               Data_Addr := Get_Offset_LE (Buf, P + 10, S_Off);
               Have_Data := True;
            elsif M_Size >= 3
              and then Buf (P + 8) = 3
              and then Buf (P + 9) = Layout_Chunked
            then
               --  v3 chunked: ver(1) class(1) dim(1) btree(S_Off)
               --  then dim*U32 dims (chunk dims, last is elem size).
               declare
                  DC : constant Natural := Natural (Buf (P + 10));
               begin
                  if DC in 2 .. 9
                    and then Natural (M_Size) >= 3 + S_Off + DC * 4
                  then
                     Idx_Addr := Get_Offset_LE (Buf, P + 11, S_Off);
                     Dim_Count := DC;
                     C_Elem := 0;
                     for I in 1 .. 8 loop
                        exit when I > DC;
                        declare
                           Off : constant Natural :=
                             11 + S_Off + (I - 1) * 4;
                           Raw : constant Unsigned_32 :=
                             Get_U32_LE (Buf, P + Buffer_Index (Off));
                        begin
                           if Raw > Unsigned_32 (Natural'Last) then
                              Dim_Count := 0;
                              exit;
                           end if;
                           if I < DC then
                              C_Dims (I) := Unsigned_64 (Raw);
                           else
                              C_Elem := Natural (Raw);
                           end if;
                        end;
                     end loop;
                     --  Rank 8 needs the 9th dim (elem size) separately.
                     if DC = 9 and then Dim_Count = 9 then
                        declare
                           Raw9 : constant Unsigned_32 :=
                             Get_U32_LE
                               (Buf,
                                P + Buffer_Index (11 + S_Off + 8 * 4));
                        begin
                           if Raw9 > Unsigned_32 (Natural'Last) then
                              Dim_Count := 0;
                           else
                              C_Elem := Natural (Raw9);
                           end if;
                        end;
                     end if;
                     if Dim_Count in 2 .. 9 then
                        Layout_Ver := 3;
                        Idx_Kind := Index_V1_Btree;
                        Have_Chunked := True;
                     end if;
                  end if;
               end;
            elsif Buf (P + 8) in 4 | 5
              and then Buf (P + 9) = Layout_Chunked
              and then Natural (M_Size) >= 6
            then
               --  v4/v5 chunked: ver(1) class(1) flags(1) dims(1)
               --  enc_len(1) then dims, index type, index info and
               --  the index address. Body offsets are relative to
               --  the body (P + 8).
               declare
                  Flags : constant Unsigned_8 := Buf (P + 10);
                  DC    : constant Natural := Natural (Buf (P + 11));
                  Enc   : constant Natural := Natural (Buf (P + 12));
                  Type_Off : Natural;
               begin
                  if DC in 2 .. 9
                    and then Enc in 1 .. 8
                    and then (Flags and 16#FC#) = 0
                    and then Natural (M_Size) >= 5 + DC * Enc + 1
                  then
                     Dim_Count := DC;
                     C_Elem := 0;
                     for I in 1 .. 8 loop
                        exit when I > DC;
                        declare
                           Off : constant Natural :=
                             13 + (I - 1) * Enc;
                           Raw : constant Unsigned_64 :=
                             Get_LE_Var
                               (Buf, P + Buffer_Index (Off), Enc);
                        begin
                           if I < DC then
                              C_Dims (I) := Raw;
                           elsif Raw > Unsigned_64 (Natural'Last) then
                              Dim_Count := 0;
                              exit;
                           else
                              C_Elem := Natural (Raw);
                           end if;
                        end;
                     end loop;
                     Type_Off := 5 + DC * Enc;
                     if Dim_Count = DC then
                        declare
                           IT : constant Unsigned_8 :=
                             Buf (P + Buffer_Index (8 + Type_Off));
                        begin
                           if IT = 0 then
                              --  v1 B-tree index (address only).
                              if Natural (M_Size) >= Type_Off + 1 + S_Off then
                                 Idx_Addr := Get_Offset_LE
                                   (Buf, P + Buffer_Index (8 + Type_Off + 1),
                                    S_Off);
                                 Layout_Ver := Natural (Buf (P + 8));
                                 Idx_Kind := Index_V1_Btree;
                                 Have_Chunked := True;
                              else
                                 Dim_Count := 0;
                              end if;
                           elsif IT = 1 then
                              --  Single Chunk; filtered form carries a
                              --  stored size and filter mask.
                              declare
                                 Pos : Natural := Type_Off + 1;
                                 Stored : Unsigned_64 := 0;
                                 Mask   : Unsigned_32 := 0;
                              begin
                                 if (Flags and 16#02#) /= 0 then
                                    if Natural (M_Size) < Pos + S_Len + 4 then
                                       Dim_Count := 0;
                                    else
                                       Stored := Get_Offset_LE
                                         (Buf, P + Buffer_Index (8 + Pos),
                                          S_Len);
                                       Mask := Get_U32_LE
                                         (Buf, P + Buffer_Index
                                            (8 + Pos + S_Len));
                                       Pos := Pos + S_Len + 4;
                                    end if;
                                 end if;
                                 if Dim_Count = DC
                                   and then Mask = 0
                                   and then Natural (M_Size) >= Pos + S_Off
                                 then
                                    Idx_Addr := Get_Offset_LE
                                      (Buf, P + Buffer_Index (8 + Pos),
                                       S_Off);
                                    Single_Stored := Stored;
                                    Layout_Ver := Natural (Buf (P + 8));
                                    Idx_Kind := Index_Single;
                                    Have_Chunked := True;
                                 end if;
                              end;
                           elsif IT = 2 then
                              --  Implicit index: base address only.
                              if Natural (M_Size) >= Type_Off + 1 + S_Off then
                                 Idx_Addr := Get_Offset_LE
                                   (Buf, P + Buffer_Index (8 + Type_Off + 1),
                                    S_Off);
                                 Layout_Ver := Natural (Buf (P + 8));
                                 Idx_Kind := Index_Implicit;
                                 Have_Chunked := True;
                              else
                                 Dim_Count := 0;
                              end if;
                           elsif IT = 3 then
                              --  Fixed Array: page bits then address.
                              if Natural (M_Size) >= Type_Off + 2 + S_Off then
                                 Idx_Page_Bits := Natural
                                   (Buf (P + Buffer_Index
                                          (8 + Type_Off + 1)));
                                 Idx_Addr := Get_Offset_LE
                                   (Buf, P + Buffer_Index (8 + Type_Off + 2),
                                    S_Off);
                                 Layout_Ver := Natural (Buf (P + 8));
                                 Idx_Kind := Index_Fixed_Array;
                                 Have_Chunked := True;
                              else
                                 Dim_Count := 0;
                              end if;
                           elsif IT = 4 then
                              --  Extensible Array: five creation
                              --  parameters then the index address.
                              --  The header carries the authoritative
                              --  geometry, so only the address is used.
                              if Natural (M_Size) >= Type_Off + 6 + S_Off then
                                 Idx_Addr := Get_Offset_LE
                                   (Buf, P + Buffer_Index (8 + Type_Off + 6),
                                    S_Off);
                                 Layout_Ver := Natural (Buf (P + 8));
                                 Idx_Kind := Index_Extensible_Array;
                                 Have_Chunked := True;
                              else
                                 Dim_Count := 0;
                              end if;
                           elsif IT = 5 then
                              --  v2 B-tree: node size(4), split(1),
                              --  merge(1), then the header address.
                              if Natural (M_Size) >= Type_Off + 7 + S_Off then
                                 Idx_Addr := Get_Offset_LE
                                   (Buf, P + Buffer_Index (8 + Type_Off + 7),
                                    S_Off);
                                 Layout_Ver := Natural (Buf (P + 8));
                                 Idx_Kind := Index_V2_Btree;
                                 Have_Chunked := True;
                              else
                                 Dim_Count := 0;
                              end if;
                           end if;
                        end;
                     end if;
                  end if;
               end;
            end if;
         elsif M_Type = Msg_Filter_Pipeline then
            if Has_Filter_Raw then
               Error := Unsupported;
               return;
            end if;
            if M_Size not in 8 .. 120 then
               Error := Unsupported;
               return;
            end if;
            Has_Filter_Raw := True;
            Filter_Pos := P + 8;
            Filter_Size := Natural (M_Size);
         elsif M_Type = Msg_Continuation then
            --  Phase 1 stores the whole header in one chunk.
            Error := Unsupported;
            return;
         end if;

         --  Advance past header(8) + body, 8-byte aligned.
         declare
            Adv : constant Integer :=
              8 + Integer (M_Size) + ((-(Integer (M_Size))) mod 8);
         begin
            P := P + Buffer_Index (Adv);
         end;
      end loop;

      if Has_Filter_Raw then
         if not Have_Type or else D_Size not in 1 | 2 | 4 | 8 then
            Error := Unsupported;
            return;
         end if;
         if Have_Data or else not Have_Chunked then
            Error := Unsupported;
            return;
         end if;
         if Filter_Pos < Buf'First then
            Error := Unsupported;
            return;
         end if;
         if Filter_Size not in 8 .. 120 then
            Error := Unsupported;
            return;
         end if;
         if Filter_Pos + Buffer_Index (Filter_Size) > Buf'Last + 1 then
            Error := Truncated;
            return;
         end if;
         declare
            FS : Boolean;
            FD : Boolean;
            FE : Error_Kind;
         begin
            Parse_Filter_Pipeline
              (Buf, Filter_Pos, Filter_Size, D_Size, FS, FD, FE);
            if FE /= None then
               Error := FE;
               return;
            end if;
            F_Shuffle := FS;
            F_Deflate := FD;
            F_Filtered := True;
         end;
      end if;

      if not (Have_Space and then Have_Type)
        or else (Have_Data and then (Have_Chunked or else Have_Compact))
        or else (Have_Chunked and then Have_Compact)
        or else not (Have_Data or else Have_Chunked or else Have_Compact)
      then
         Error := Unsupported;
         return;
      end if;

      --  Runtime re-validation: the walk above sets these only on
      --  matching messages, but the facts are loop-carried and the
      --  prover cannot follow them cheaply. Re-checking here is both
      --  honest defense and the discharge for every check below.
      if Rank not in 1 .. Max_Dims
        or else D_Size not in 1 | 2 | 4 | 8
        or else (D_Class /= Class_Fixed_Point
                 and then D_Class /= Class_Floating)
      then
         Error := Unsupported;
         return;
      end if;

      if Have_Compact then
         Finish_Compact_Locate
           (Rank, Dims, Max_Dims_Arr, Unlimited, D_Class, D_Size, D_BE,
            Compact_At, Compact_Size, Fill, View, Error);
      elsif Have_Chunked then
         Finish_Chunked_Locate
           (Rank, Dims, Max_Dims_Arr, Unlimited, D_Class, D_Size, D_BE,
            Idx_Kind, Idx_Addr, Idx_Page_Bits, Single_Stored,
            Layout_Ver, Dim_Count, C_Dims, C_Elem,
            F_Filtered, F_Shuffle, F_Deflate, Fill, View, Error);
      else
         Finish_Locate
           (Rank, Dims, Max_Dims_Arr, Unlimited, D_Class, D_Size, D_BE,
            Data_Addr, Fill, View, Error);
      end if;
   end Locate;

   procedure Next_Segment
     (Cur     : in out Read_Cursor;
      Want    : Natural;
      Seg_Offset : out File_Offset;
      Len     : out Natural;
      Error   : out Error_Kind)
   is
   begin
      Seg_Offset := Cur.Next_At;
      Len := 0;
      Error := Truncated;
      if Cur.Remaining = 0 then
         return;
      end if;
      if Cur.Remaining >= Unsigned_64 (Want) then
         Len := Want;
      else
         Len := Natural (Cur.Remaining);
      end if;
      if Len = 0 then
         return;
      end if;
      if Cur.Next_At > File_Offset'Last - Unsigned_64 (Len) then
         Error := Bad_Offset;
         return;
      end if;
      Cur.Next_At := Cur.Next_At + File_Offset (Len);
      Cur.Remaining := Cur.Remaining - Unsigned_64 (Len);
      Error := None;
   end Next_Segment;

end Hdf5_Spot.Dataset;
