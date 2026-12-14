--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0

pragma SPARK_Mode (Off);

with System.Address_To_Access_Conversions;
with System.Storage_Elements;
with Hdf5_Spot.Attributes;
with Hdf5_Spot.Dataset;
with Hdf5_Spot.Groups;
with Hdf5_Spot.Stream_File;
with Hdf5_Spot.Superblock;
with Hdf5_Spot.Writer;

package body Hdf5_Spot.C_API is

   package U8_Overlay is
     new System.Address_To_Access_Conversions (Unsigned_8);

   --  Dim_C_Array overlays the caller's C dims array (up to 8).
   type Dim_C_Array is array (0 .. 7) of aliased unsigned_long_long;
   package Dim_Overlay is
     new System.Address_To_Access_Conversions (Dim_C_Array);

   use type System.Address;
   use type Hdf5_Spot.Groups.Link_Kind;
   use Interfaces.C.Strings;

   Msg : aliased char_array := [0 .. 127 => nul];
   --  Static error text; overwritten on every call.

   procedure Note (E : Error_Kind) is
      Text : constant String := E'Image;
      N    : constant Natural := Natural'Min (Text'Length, 127);
   begin
      Msg := [others => nul];
      for I in 1 .. N loop
         Msg (size_t (I - 1)) := To_C (Text (Text'First + I - 1));
      end loop;
   end Note;

   function To_C_Error (E : Error_Kind) return int is
     (case E is
        when None         => HDF5_OK,
        when Truncated    => HDF5_TRUNCATED,
        when Bad_Signature => HDF5_BAD_SIG,
        when Bad_Version  => HDF5_BAD_VERSION,
        when Bad_Offset   => HDF5_BAD_OFFSET,
        when Bad_Checksum => HDF5_BAD_SUM,
        when Bad_Layout   => HDF5_BAD_LAYOUT,
        when Unsupported  => HDF5_UNSUPPORTED,
        when No_Space     => HDF5_NO_SPACE,
        when Io_Error     => HDF5_IO_ERROR,
        when Not_Open     => HDF5_NOT_OPEN,
        when Bad_Handle   => HDF5_BAD_HANDLE,
        when Too_Many_Open => HDF5_TOO_MANY,
        when Not_Found    => HDF5_NOT_FOUND);

   function In_Table (H : int) return Boolean is
     (H >= 1 and then H <= int (Max_Open_Files)
      and then Hdf5_Spot.Stream_File.Is_Open (Hdf5_Spot.Stream_File.Handle (H)));

   function Hdf5_Open
     (Path  : Interfaces.C.Strings.chars_ptr;
      H_Out : access int) return int
   is
      H : Hdf5_Spot.Stream_File.Handle;
      E : Error_Kind;
   begin
      if Path = Null_Ptr or else H_Out = null then
         Note (Bad_Handle);
         return HDF5_BAD_HANDLE;
      end if;
      begin
         Hdf5_Spot.Stream_File.Open_Read (Value (Path), H, E);
      exception
         when others =>
            E := Io_Error;
      end;
      Note (E);
      if E = None then
         H_Out.all := int (H);
      end if;
      return To_C_Error (E);
   end Hdf5_Open;

   function Hdf5_Close (H : int) return int is
   begin
      if H < 1 or else H > int (Max_Open_Files) then
         Note (Bad_Handle);
         return HDF5_BAD_HANDLE;
      end if;
      Hdf5_Spot.Stream_File.Close (Hdf5_Spot.Stream_File.Handle (H));
      Note (None);
      return HDF5_OK;
   exception
      when others =>
         Note (Io_Error);
         return HDF5_IO_ERROR;
   end Hdf5_Close;

   function Hdf5_Read_At
     (H      : int;
      Offset : unsigned_long_long;
      Buf    : System.Address;
      Len    : size_t) return int
   is
      use System.Storage_Elements;
      N   : constant Natural := Natural (Len);
      Tmp : Byte_Buffer (1 .. Buffer_Index (Max_Read_Chunk));
      E   : Error_Kind;
   begin
      if Buf = System.Null_Address then
         Note (Bad_Handle);
         return HDF5_BAD_HANDLE;
      end if;
      if Len = 0 or else Len > size_t (Max_Read_Chunk) then
         Note (No_Space);
         return HDF5_NO_SPACE;
      end if;
      if not In_Table (H) then
         Note ((if H >= 1 and then H <= int (Max_Open_Files)
                then Not_Open else Bad_Handle));
         return (if H >= 1 and then H <= int (Max_Open_Files)
                 then HDF5_NOT_OPEN else HDF5_BAD_HANDLE);
      end if;
      begin
         Hdf5_Spot.Stream_File.Read_At
           (Hdf5_Spot.Stream_File.Handle (H),
            File_Offset (Offset), Tmp (1 .. Buffer_Index (N)), E);
      exception
         when others =>
            E := Io_Error;
      end;
      Note (E);
      if E /= None then
         return To_C_Error (E);
      end if;
      for I in 1 .. N loop
         U8_Overlay.To_Pointer
           (Buf + Storage_Offset (I - 1)).all := Tmp (Buffer_Index (I));
      end loop;
      return HDF5_OK;
   end Hdf5_Read_At;

   function Hdf5_Superblock
     (H       : int;
      Version : access unsigned_char;
      Eof_At  : access unsigned_long_long;
      Root_At : access unsigned_long_long) return int
   is
      Head : Byte_Buffer (1 .. Buffer_Index (512));
      Super : Hdf5_Spot.Superblock.Superblock_View;
      E : Error_Kind;
   begin
      if Version = null or else Eof_At = null or else Root_At = null then
         Note (Bad_Handle);
         return HDF5_BAD_HANDLE;
      end if;
      if not In_Table (H) then
         Note ((if H >= 1 and then H <= int (Max_Open_Files)
                then Not_Open else Bad_Handle));
         return (if H >= 1 and then H <= int (Max_Open_Files)
                 then HDF5_NOT_OPEN else HDF5_BAD_HANDLE);
      end if;
      begin
         Hdf5_Spot.Stream_File.Read_At
           (Hdf5_Spot.Stream_File.Handle (H), 0, Head, E);
         if E = None then
            Hdf5_Spot.Superblock.Parse (Head, Head'First, Super, E);
         end if;
      exception
         when others =>
            E := Io_Error;
      end;
      Note (E);
      if E /= None then
         return To_C_Error (E);
      end if;
      Version.all := unsigned_char (Super.Version);
      Eof_At.all := unsigned_long_long (Super.End_Of_File_Address);
      Root_At.all := unsigned_long_long (Super.Root_Header_Address);
      return HDF5_OK;
   end Hdf5_Superblock;

   function Hdf5_Last_Error return Interfaces.C.Strings.chars_ptr is
   begin
      return To_Chars_Ptr (Msg'Unchecked_Access);
   end Hdf5_Last_Error;

   function Hdf5_List_Names
     (H     : int;
      Path  : Interfaces.C.Strings.chars_ptr;
      Buf   : System.Address;
      Cap   : size_t;
      Count : access int) return int
   is
      use System.Storage_Elements;
      Head   : Byte_Buffer (1 .. Buffer_Index (512));
      Super  : Hdf5_Spot.Superblock.Superblock_View;
      H_Addr : File_Offset;
      C      : Hdf5_Spot.Groups.Link_Cursor;
      Kind   : Hdf5_Spot.Groups.Link_Kind;
      Total  : Unsigned_64;
      E      : Error_Kind;
      Dst_Off : Storage_Offset := 0;
      Name   : String (1 .. 256);
      NL     : Natural;
      Tgt    : File_Offset;
      Written : Unsigned_64 := 0;
   begin
      if Path = Null_Ptr or else Buf = System.Null_Address
        or else Count = null
      then
         Note (Bad_Handle);
         return HDF5_BAD_HANDLE;
      end if;
      if not In_Table (H) then
         Note ((if H >= 1 and then H <= int (Max_Open_Files)
                then Not_Open else Bad_Handle));
         return (if H >= 1 and then H <= int (Max_Open_Files)
                 then HDF5_NOT_OPEN else HDF5_BAD_HANDLE);
      end if;
      begin
         Hdf5_Spot.Stream_File.Read_At
           (Hdf5_Spot.Stream_File.Handle (H), 0, Head, E);
         if E = None then
            Hdf5_Spot.Superblock.Parse (Head, Head'First, Super, E);
         end if;
      exception
         when others =>
            E := Io_Error;
      end;
      if E /= None then
         Note (E);
         return To_C_Error (E);
      end if;
      begin
         Hdf5_Spot.Groups.Resolve_Path
           (Hdf5_Spot.Stream_File.Handle (H),
            Super.Root_Header_Address,
            Super.Size_Of_Offsets, Super.Size_Of_Lengths,
            Value (Path), H_Addr, E);
         if E = None then
            Hdf5_Spot.Groups.Open_Links
              (Hdf5_Spot.Stream_File.Handle (H), H_Addr,
               Super.Size_Of_Offsets, Super.Size_Of_Lengths,
               C, Kind, Total, E);
         end if;
      exception
         when others =>
            E := Io_Error;
      end;
      Note (E);
      if E /= None then
         return To_C_Error (E);
      end if;

      if Kind = Hdf5_Spot.Groups.Link_Compact then
         declare
            Links : Hdf5_Spot.Groups.Link_Array;
            Found : Natural;
         begin
            begin
               Hdf5_Spot.Groups.List_Group
                 (Hdf5_Spot.Stream_File.Handle (H), H_Addr,
                  Super.Size_Of_Offsets, Super.Size_Of_Lengths,
                  Links, Found, E);
            exception
               when others =>
                  E := Io_Error;
            end;
            Note (E);
            if E /= None then
               return To_C_Error (E);
            end if;
            Count.all := int (Found);
            for I in 1 .. Found loop
               declare
                  Need : constant Storage_Offset :=
                    Storage_Offset (Links (I).Len) + 1;
               begin
                  if Dst_Off + Need > Storage_Offset (Cap) then
                     return HDF5_NO_SPACE;
                  end if;
                  for Cc in 1 .. Links (I).Len loop
                     U8_Overlay.To_Pointer
                       (Buf + Dst_Off + Storage_Offset (Cc - 1)).all :=
                         Character'Pos (Links (I).Name (Cc));
                  end loop;
                  U8_Overlay.To_Pointer (Buf + Dst_Off + Need - 1).all := 0;
                  Dst_Off := Dst_Off + Need;
               end;
            end loop;
            return HDF5_OK;
         end;
      end if;

      if Total > Unsigned_64 (int'Last) then
         Note (Unsupported);
         return HDF5_UNSUPPORTED;
      end if;
      Count.all := int (Total);
      loop
         begin
            Hdf5_Spot.Groups.Next_Link
              (Hdf5_Spot.Stream_File.Handle (H), C, Name, NL, Tgt, E);
         exception
            when others =>
               E := Io_Error;
         end;
         if E = Not_Found then
            exit;
         elsif E /= None then
            Note (E);
            return To_C_Error (E);
         end if;
         declare
            Need : constant Storage_Offset := Storage_Offset (NL) + 1;
         begin
            if Dst_Off + Need > Storage_Offset (Cap) then
               return HDF5_NO_SPACE;
            end if;
            for Cc in 1 .. NL loop
               U8_Overlay.To_Pointer
                 (Buf + Dst_Off + Storage_Offset (Cc - 1)).all :=
                   Character'Pos (Name (Cc));
            end loop;
            U8_Overlay.To_Pointer (Buf + Dst_Off + Need - 1).all := 0;
            Dst_Off := Dst_Off + Need;
            Written := Written + 1;
         end;
      end loop;
      if Written /= Total then
         Note (Truncated);
         return HDF5_TRUNCATED;
      end if;
      return HDF5_OK;
   end Hdf5_List_Names;

   function Hdf5_List_Attrs
     (H        : int;
      Obj_Path : Interfaces.C.Strings.chars_ptr;
      Buf      : System.Address;
      Cap      : size_t;
      Count    : access int) return int
   is
      use System.Storage_Elements;
      Head   : Byte_Buffer (1 .. Buffer_Index (512));
      Super  : Hdf5_Spot.Superblock.Superblock_View;
      H_Addr : File_Offset;
      C      : Hdf5_Spot.Groups.Attr_Cursor;
      Dense  : Boolean;
      Total  : Unsigned_64;
      E      : Error_Kind;
      Dst_Off : Storage_Offset := 0;
      Name   : String (1 .. 256);
      NL     : Natural;
      Written : Unsigned_64 := 0;
   begin
      if Obj_Path = Null_Ptr or else Buf = System.Null_Address
        or else Count = null
      then
         Note (Bad_Handle);
         return HDF5_BAD_HANDLE;
      end if;
      if not In_Table (H) then
         Note ((if H >= 1 and then H <= int (Max_Open_Files)
                then Not_Open else Bad_Handle));
         return (if H >= 1 and then H <= int (Max_Open_Files)
                 then HDF5_NOT_OPEN else HDF5_BAD_HANDLE);
      end if;
      begin
         Hdf5_Spot.Stream_File.Read_At
           (Hdf5_Spot.Stream_File.Handle (H), 0, Head, E);
         if E = None then
            Hdf5_Spot.Superblock.Parse (Head, Head'First, Super, E);
         end if;
      exception
         when others =>
            E := Io_Error;
      end;
      if E /= None then
         Note (E);
         return To_C_Error (E);
      end if;
      begin
         Hdf5_Spot.Groups.Resolve_Path
           (Hdf5_Spot.Stream_File.Handle (H),
            Super.Root_Header_Address,
            Super.Size_Of_Offsets, Super.Size_Of_Lengths,
            Value (Obj_Path), H_Addr, E);
         if E = None then
            Hdf5_Spot.Groups.Open_Attributes
              (Hdf5_Spot.Stream_File.Handle (H), H_Addr,
               Super.Size_Of_Offsets, Super.Size_Of_Lengths,
               C, Dense, Total, E);
         end if;
      exception
         when others =>
            E := Io_Error;
      end;
      Note (E);
      if E /= None then
         return To_C_Error (E);
      end if;

      if not Dense then
         declare
            Attrs : Hdf5_Spot.Attributes.Attr_Name_Array;
            Found : Natural;
         begin
            begin
               Hdf5_Spot.Groups.List_Attributes
                 (Hdf5_Spot.Stream_File.Handle (H), H_Addr,
                  Super.Size_Of_Offsets, Super.Size_Of_Lengths,
                  Attrs, Found, E);
            exception
               when others =>
                  E := Io_Error;
            end;
            Note (E);
            if E /= None then
               return To_C_Error (E);
            end if;
            Count.all := int (Found);
            for I in 1 .. Found loop
               declare
                  Need : constant Storage_Offset :=
                    Storage_Offset (Attrs (I).Len) + 1;
               begin
                  if Dst_Off + Need > Storage_Offset (Cap) then
                     return HDF5_NO_SPACE;
                  end if;
                  for Cc in 1 .. Attrs (I).Len loop
                     U8_Overlay.To_Pointer
                       (Buf + Dst_Off + Storage_Offset (Cc - 1)).all :=
                         Attrs (I).Text (Buffer_Index (Cc));
                  end loop;
                  U8_Overlay.To_Pointer (Buf + Dst_Off + Need - 1).all := 0;
                  Dst_Off := Dst_Off + Need;
               end;
            end loop;
            return HDF5_OK;
         end;
      end if;

      if Total > Unsigned_64 (int'Last) then
         Note (Unsupported);
         return HDF5_UNSUPPORTED;
      end if;
      Count.all := int (Total);
      loop
         begin
            Hdf5_Spot.Groups.Next_Attribute
              (Hdf5_Spot.Stream_File.Handle (H), C, Name, NL, E);
         exception
            when others =>
               E := Io_Error;
         end;
         if E = Not_Found then
            exit;
         elsif E /= None then
            Note (E);
            return To_C_Error (E);
         end if;
         declare
            Need : constant Storage_Offset := Storage_Offset (NL) + 1;
         begin
            if Dst_Off + Need > Storage_Offset (Cap) then
               return HDF5_NO_SPACE;
            end if;
            for Cc in 1 .. NL loop
               U8_Overlay.To_Pointer
                 (Buf + Dst_Off + Storage_Offset (Cc - 1)).all :=
                   Character'Pos (Name (Cc));
            end loop;
            U8_Overlay.To_Pointer (Buf + Dst_Off + Need - 1).all := 0;
            Dst_Off := Dst_Off + Need;
            Written := Written + 1;
         end;
      end loop;
      if Written /= Total then
         Note (Truncated);
         return HDF5_TRUNCATED;
      end if;
      return HDF5_OK;
   end Hdf5_List_Attrs;

   function Hdf5_Attr_Size
     (H        : int;
      Obj_Path : Interfaces.C.Strings.chars_ptr;
      Name     : Interfaces.C.Strings.chars_ptr;
      Size     : access unsigned_long_long) return int
   is
      Head   : Byte_Buffer (1 .. Buffer_Index (512));
      Super  : Hdf5_Spot.Superblock.Superblock_View;
      H_Addr : File_Offset;
      Got    : Unsigned_64;
      E      : Error_Kind;
   begin
      if Obj_Path = Null_Ptr or else Name = Null_Ptr or else Size = null then
         Note (Bad_Handle);
         return HDF5_BAD_HANDLE;
      end if;
      if not In_Table (H) then
         Note ((if H >= 1 and then H <= int (Max_Open_Files)
                then Not_Open else Bad_Handle));
         return (if H >= 1 and then H <= int (Max_Open_Files)
                 then HDF5_NOT_OPEN else HDF5_BAD_HANDLE);
      end if;
      begin
         Hdf5_Spot.Stream_File.Read_At
           (Hdf5_Spot.Stream_File.Handle (H), 0, Head, E);
         if E = None then
            Hdf5_Spot.Superblock.Parse (Head, Head'First, Super, E);
         end if;
      exception
         when others =>
            E := Io_Error;
      end;
      if E /= None then
         Note (E);
         return To_C_Error (E);
      end if;
      begin
         Hdf5_Spot.Groups.Resolve_Path
           (Hdf5_Spot.Stream_File.Handle (H),
            Super.Root_Header_Address,
            Super.Size_Of_Offsets, Super.Size_Of_Lengths,
            Value (Obj_Path), H_Addr, E);
         if E = None then
            Hdf5_Spot.Groups.Attribute_Size
              (Hdf5_Spot.Stream_File.Handle (H), H_Addr,
               Super.Size_Of_Offsets, Super.Size_Of_Lengths,
               Value (Name), Got, E);
         end if;
      exception
         when others =>
            E := Io_Error;
      end;
      Note (E);
      if E /= None then
         return To_C_Error (E);
      end if;
      Size.all := unsigned_long_long (Got);
      return HDF5_OK;
   end Hdf5_Attr_Size;

   function Hdf5_Read_Attr
     (H        : int;
      Obj_Path : Interfaces.C.Strings.chars_ptr;
      Name     : Interfaces.C.Strings.chars_ptr;
      Buf      : System.Address;
      Len      : size_t) return int
   is
      use System.Storage_Elements;
      Head   : Byte_Buffer (1 .. Buffer_Index (512));
      Super  : Hdf5_Spot.Superblock.Superblock_View;
      H_Addr : File_Offset;
      Tmp    : Byte_Buffer (1 .. Buffer_Index (Hdf5_Spot.Attributes.Max_Attr_Data));
      Got    : Natural;
      E      : Error_Kind;
   begin
      if Obj_Path = Null_Ptr or else Name = Null_Ptr
        or else Buf = System.Null_Address
      then
         Note (Bad_Handle);
         return HDF5_BAD_HANDLE;
      end if;
      if Len = 0
        or else Len > size_t (Hdf5_Spot.Attributes.Max_Attr_Data)
      then
         Note (No_Space);
         return HDF5_NO_SPACE;
      end if;
      if not In_Table (H) then
         Note ((if H >= 1 and then H <= int (Max_Open_Files)
                then Not_Open else Bad_Handle));
         return (if H >= 1 and then H <= int (Max_Open_Files)
                 then HDF5_NOT_OPEN else HDF5_BAD_HANDLE);
      end if;
      begin
         Hdf5_Spot.Stream_File.Read_At
           (Hdf5_Spot.Stream_File.Handle (H), 0, Head, E);
         if E = None then
            Hdf5_Spot.Superblock.Parse (Head, Head'First, Super, E);
         end if;
      exception
         when others =>
            E := Io_Error;
      end;
      if E /= None then
         Note (E);
         return To_C_Error (E);
      end if;
      begin
         Hdf5_Spot.Groups.Resolve_Path
           (Hdf5_Spot.Stream_File.Handle (H),
            Super.Root_Header_Address,
            Super.Size_Of_Offsets, Super.Size_Of_Lengths,
            Value (Obj_Path), H_Addr, E);
         if E = None then
            Hdf5_Spot.Groups.Read_Attribute
              (Hdf5_Spot.Stream_File.Handle (H), H_Addr,
               Super.Size_Of_Offsets, Super.Size_Of_Lengths,
               Value (Name), Tmp, Got, E);
         end if;
      exception
         when others =>
            E := Io_Error;
      end;
      Note (E);
      if E /= None then
         return To_C_Error (E);
      end if;
      if size_t (Got) /= Len then
         Note (No_Space);
         return HDF5_NO_SPACE;
      end if;
      for I in 1 .. Got loop
         U8_Overlay.To_Pointer
           (Buf + Storage_Offset (I - 1)).all :=
             Tmp (Buffer_Index (I));
      end loop;
      return HDF5_OK;
   end Hdf5_Read_Attr;

   function Hdf5_Write_Dataset_File
     (Path        : Interfaces.C.Strings.chars_ptr;
      Name        : Interfaces.C.Strings.chars_ptr;
      Rank        : int;
      Dims        : access unsigned_long_long;
      Dtype_Class : int;
      Dtype_Size  : int;
      Data        : System.Address;
      Len         : unsigned_long_long) return int
   is
      Dims_Ada : Hdf5_Spot.Dataset.Dim_Array := [others => 0];
      Total    : Unsigned_64 := 1;
      Need     : Unsigned_64;
      D_Class  : Unsigned_8;
      D_Flags  : Unsigned_8;
      D_Size   : Natural;
      E        : Error_Kind;
   begin
      if Path = Null_Ptr or else Name = Null_Ptr
        or else Dims = null or else Data = System.Null_Address
      then
         Note (Bad_Handle);
         return HDF5_BAD_HANDLE;
      end if;
      if Rank < 1 or else Rank > 8 then
         Note (Bad_Layout);
         return HDF5_BAD_LAYOUT;
      end if;
      if Dtype_Class = 0 then
         D_Class := Class_Fixed_Point;
         D_Flags := Hdf5_Spot.Writer.Order_Signed_LE;
      elsif Dtype_Class = 1 then
         D_Class := Class_Floating;
         D_Flags := Hdf5_Spot.Writer.Order_Float_LE;
      elsif Dtype_Class = 2 then
         D_Class := Class_Fixed_Point;
         D_Flags := Hdf5_Spot.Writer.Order_Unsigned_LE;
      else
         Note (Bad_Layout);
         return HDF5_BAD_LAYOUT;
      end if;
      if Dtype_Size = 1 or else Dtype_Size = 2
        or else Dtype_Size = 4 or else Dtype_Size = 8
      then
         D_Size := Natural (Dtype_Size);
      else
         Note (Bad_Layout);
         return HDF5_BAD_LAYOUT;
      end if;
      if D_Class = Class_Floating
        and then D_Size /= 4 and then D_Size /= 8
      then
         Note (Unsupported);
         return HDF5_UNSUPPORTED;
      end if;
      begin
         for D in 1 .. Natural (Rank) loop
            Dims_Ada (D) :=
              Unsigned_64
                (Dim_Overlay.To_Pointer (Dims.all'Address) (D - 1));
            if Dims_Ada (D) = 0 then
               Note (Bad_Layout);
               return HDF5_BAD_LAYOUT;
            end if;
            if Total > Unsigned_64'Last / Dims_Ada (D) then
               Note (Unsupported);
               return HDF5_UNSUPPORTED;
            end if;
            Total := Total * Dims_Ada (D);
         end loop;
         if Total > Unsigned_64'Last / Unsigned_64 (D_Size) then
            Note (Unsupported);
            return HDF5_UNSUPPORTED;
         end if;
         Need := Total * Unsigned_64 (D_Size);
         if Need /= Unsigned_64 (Len) then
            Note (Bad_Layout);
            return HDF5_BAD_LAYOUT;
         end if;
         Hdf5_Spot.Groups.Create_Dataset_File_From
           (Value (Path), Value (Name), Natural (Rank), Dims_Ada,
            D_Class, D_Flags, D_Size, Data, Unsigned_64 (Len), E);
      exception
         when others =>
            E := Io_Error;
      end;
      Note (E);
      return To_C_Error (E);
   end Hdf5_Write_Dataset_File;

   function Write_Multi_Inner
     (File      : Interfaces.C.Strings.chars_ptr;
      Groups    : System.Address;
      Ngroups   : size_t;
      Datasets  : System.Address;
      Ndatasets : size_t;
      Attrs     : System.Address;
      Nattrs    : size_t) return int
   is
      use System.Storage_Elements;
      type Group_Ptr_Array is
        array (0 .. 7) of aliased Interfaces.C.Strings.chars_ptr;
      package Group_Overlay is
        new System.Address_To_Access_Conversions (Group_Ptr_Array);
      type C_Dataset_Array is
        array (0 .. 7) of aliased C_Dataset_In;
      package Dataset_Overlay is
        new System.Address_To_Access_Conversions (C_Dataset_Array);
      --  One slot per attribute the writer accepts (256 since
      --  v0.19.0, when dense sets raised the per-file cap).
      type C_Attr_Array is
        array (0 .. 255) of aliased C_Attr_In;
      package Attr_Overlay is
        new System.Address_To_Access_Conversions (C_Attr_Array);
      G_Array : Hdf5_Spot.Groups.Group_Name_Array;
      D_Array : Hdf5_Spot.Groups.Dataset_Spec_Array;
      A_Array : Hdf5_Spot.Groups.Attr_Spec_Array;
      NG : Natural := 0;
      Num_D : Natural := 0;
      Num_A : Natural := 0;
      E  : Error_Kind;
   begin
      for G in G_Array'Range loop
         G_Array (G) := (Len => 0, Text => [others => ' ']);
      end loop;
      for D in D_Array'Range loop
         D_Array (D) :=
           (Path_Len => 0, Path => [others => ' '], Rank => 0,
            Dims => [others => 0], D_Class => 0, D_Flags => 0,
            D_Size => 0, Data_Addr => System.Null_Address,
            Data_Len => 0, Chunk_Rank => 0,
            Chunk_Dims => [others => 0],
            Chunk_Filter => Hdf5_Spot.Writer.Filter_None,
            Chunk_Level => 0);
      end loop;
      for A in A_Array'Range loop
         A_Array (A) :=
           (Target_Len => 0, Target => [others => ' '],
            Name_Len => 0, Name => [others => ' '],
            D_Class => 0, D_Flags => 0, D_Size => 0,
            Data => [others => 0]);
      end loop;
      if File = Null_Ptr then
         Note (Bad_Handle);
         return HDF5_BAD_HANDLE;
      end if;
      if Ngroups > size_t (Hdf5_Spot.Groups.Max_Write_Groups)
        or else Ndatasets > size_t (Hdf5_Spot.Groups.Max_Write_Datasets)
        or else Nattrs > size_t (Hdf5_Spot.Groups.Max_Write_Attrs)
      then
         Note (Unsupported);
         return HDF5_UNSUPPORTED;
      end if;
      if Ngroups > 0 and then Groups = System.Null_Address then
         Note (Bad_Handle);
         return HDF5_BAD_HANDLE;
      end if;
      if Ndatasets > 0 and then Datasets = System.Null_Address then
         Note (Bad_Handle);
         return HDF5_BAD_HANDLE;
      end if;
      if Nattrs > 0 and then Attrs = System.Null_Address then
         Note (Bad_Handle);
         return HDF5_BAD_HANDLE;
      end if;
      if Ngroups = 0 and then Ndatasets = 0 then
         Note (Bad_Layout);
         return HDF5_BAD_LAYOUT;
      end if;
      NG := Natural (Ngroups);
      Num_D := Natural (Ndatasets);
      begin
         for G in 0 .. 7 loop
            exit when G >= NG;
            declare
               GP : constant Interfaces.C.Strings.chars_ptr :=
                 Group_Overlay.To_Pointer (Groups).all (G);
               GS : constant String :=
                 (if GP = Null_Ptr then "" else Value (GP));
            begin
               if GP = Null_Ptr
                 or else GS'Length = 0
                 or else GS'Length > 256
               then
                  Note (Bad_Layout);
                  return HDF5_BAD_LAYOUT;
               end if;
               G_Array (G + 1).Len := GS'Length;
               for C in 1 .. GS'Length loop
                  G_Array (G + 1).Text (C) := GS (GS'First + (C - 1));
               end loop;
            end;
         end loop;
         for D in 0 .. 7 loop
            exit when D >= Num_D;
            declare
               DS : C_Dataset_In renames
                 Dataset_Overlay.To_Pointer (Datasets).all (D);
               Total : Unsigned_64 := 1;
               Need  : Unsigned_64;
               D_Class : Unsigned_8;
               D_Flags : Unsigned_8;
               D_Size  : Natural;
            begin
               if DS.Path = Null_Ptr then
                  Note (Bad_Handle);
                  return HDF5_BAD_HANDLE;
               end if;
               declare
                  PS : constant String := Value (DS.Path);
               begin
                  if PS'Length = 0 or else PS'Length > 256 then
                     Note (Bad_Layout);
                     return HDF5_BAD_LAYOUT;
                  end if;
                  D_Array (D + 1).Path_Len := PS'Length;
                  for C in 1 .. PS'Length loop
                     D_Array (D + 1).Path (C) :=
                       PS (PS'First + (C - 1));
                  end loop;
               end;
               if DS.Rank < 1 or else DS.Rank > 8 then
                  Note (Bad_Layout);
                  return HDF5_BAD_LAYOUT;
               end if;
               D_Array (D + 1).Rank := Natural (DS.Rank);
               for K in 1 .. Natural (DS.Rank) loop
                  D_Array (D + 1).Dims (K) :=
                    Unsigned_64 (DS.Dims (K - 1));
                  if D_Array (D + 1).Dims (K) = 0 then
                     Note (Bad_Layout);
                     return HDF5_BAD_LAYOUT;
                  end if;
                  if Total > Unsigned_64'Last
                    / D_Array (D + 1).Dims (K)
                  then
                     Note (Unsupported);
                     return HDF5_UNSUPPORTED;
                  end if;
                  Total := Total * D_Array (D + 1).Dims (K);
               end loop;
               if DS.Dtype_Class = 0 then
                  D_Class := Class_Fixed_Point;
                  D_Flags := Hdf5_Spot.Writer.Order_Signed_LE;
               elsif DS.Dtype_Class = 1 then
                  D_Class := Class_Floating;
                  D_Flags := Hdf5_Spot.Writer.Order_Float_LE;
               elsif DS.Dtype_Class = 2 then
                  D_Class := Class_Fixed_Point;
                  D_Flags := Hdf5_Spot.Writer.Order_Unsigned_LE;
               else
                  Note (Bad_Layout);
                  return HDF5_BAD_LAYOUT;
               end if;
               if DS.Dtype_Size = 1 or else DS.Dtype_Size = 2
                 or else DS.Dtype_Size = 4 or else DS.Dtype_Size = 8
               then
                  D_Size := Natural (DS.Dtype_Size);
               else
                  Note (Bad_Layout);
                  return HDF5_BAD_LAYOUT;
               end if;
               if D_Class = Class_Floating
                 and then D_Size /= 4 and then D_Size /= 8
               then
                  Note (Unsupported);
                  return HDF5_UNSUPPORTED;
               end if;
               if Total > Unsigned_64'Last / Unsigned_64 (D_Size) then
                  Note (Unsupported);
                  return HDF5_UNSUPPORTED;
               end if;
               Need := Total * Unsigned_64 (D_Size);
               if Need /= Unsigned_64 (DS.Len) then
                  Note (Bad_Layout);
                  return HDF5_BAD_LAYOUT;
               end if;
               if DS.Len > unsigned_long_long (Max_Read_Chunk) then
                  Note (No_Space);
                  return HDF5_NO_SPACE;
               end if;
               if DS.Data = System.Null_Address then
                  Note (Bad_Handle);
                  return HDF5_BAD_HANDLE;
               end if;
               D_Array (D + 1).D_Class := D_Class;
               D_Array (D + 1).D_Flags := D_Flags;
               D_Array (D + 1).D_Size := D_Size;
               D_Array (D + 1).Data_Addr := DS.Data;
               D_Array (D + 1).Data_Len := Unsigned_64 (DS.Len);
               if DS.Chunk_Rank < 0 or else DS.Chunk_Rank > 8 then
                  Note (Bad_Layout);
                  return HDF5_BAD_LAYOUT;
               end if;
               D_Array (D + 1).Chunk_Rank := Natural (DS.Chunk_Rank);
               for K in 1 .. Natural (DS.Chunk_Rank) loop
                  D_Array (D + 1).Chunk_Dims (K) :=
                    Unsigned_64 (DS.Chunk_Dims (K - 1));
               end loop;
               if DS.Chunk_Filter not in 0 .. 3
                 or else DS.Chunk_Level < 0
                 or else DS.Chunk_Level > 9
               then
                  Note (Bad_Layout);
                  return HDF5_BAD_LAYOUT;
               end if;
               D_Array (D + 1).Chunk_Filter :=
                 Hdf5_Spot.Writer.Filter_Kind'Val (DS.Chunk_Filter);
               D_Array (D + 1).Chunk_Level := Natural (DS.Chunk_Level);
            end;
         end loop;
         Num_A := Natural (Nattrs);
         for A in 0 .. 255 loop
            exit when A >= Num_A;
            declare
               AS : C_Attr_In renames
                 Attr_Overlay.To_Pointer (Attrs).all (A);
               C_Class : Unsigned_8;
               C_Flags : Unsigned_8;
               C_Size  : Natural;
            begin
               if AS.Target = Null_Ptr or else AS.Name = Null_Ptr then
                  Note (Bad_Handle);
                  return HDF5_BAD_HANDLE;
               end if;
               declare
                  TS : constant String := Value (AS.Target);
                  NS : constant String := Value (AS.Name);
               begin
                  if TS'Length > 256 then
                     Note (Bad_Layout);
                     return HDF5_BAD_LAYOUT;
                  end if;
                  if NS'Length = 0 or else NS'Length > 255 then
                     Note (Bad_Layout);
                     return HDF5_BAD_LAYOUT;
                  end if;
                  A_Array (A + 1).Target_Len := TS'Length;
                  for C in 1 .. TS'Length loop
                     A_Array (A + 1).Target (C) :=
                       TS (TS'First + (C - 1));
                  end loop;
                  A_Array (A + 1).Name_Len := NS'Length;
                  for C in 1 .. NS'Length loop
                     A_Array (A + 1).Name (C) :=
                       NS (NS'First + (C - 1));
                  end loop;
               end;
               if AS.Dtype_Class = 0 then
                  C_Class := Class_Fixed_Point;
                  C_Flags := Hdf5_Spot.Writer.Order_Signed_LE;
               elsif AS.Dtype_Class = 1 then
                  C_Class := Class_Floating;
                  C_Flags := Hdf5_Spot.Writer.Order_Float_LE;
               elsif AS.Dtype_Class = 2 then
                  C_Class := Class_Fixed_Point;
                  C_Flags := Hdf5_Spot.Writer.Order_Unsigned_LE;
               else
                  Note (Bad_Layout);
                  return HDF5_BAD_LAYOUT;
               end if;
               if AS.Dtype_Size in 1 | 2 | 4 | 8 then
                  C_Size := Natural (AS.Dtype_Size);
               else
                  Note (Bad_Layout);
                  return HDF5_BAD_LAYOUT;
               end if;
               if C_Class = Class_Floating
                 and then C_Size /= 4 and then C_Size /= 8
               then
                  Note (Unsupported);
                  return HDF5_UNSUPPORTED;
               end if;
               if AS.Value = System.Null_Address then
                  Note (Bad_Handle);
                  return HDF5_BAD_HANDLE;
               end if;
               A_Array (A + 1).D_Class := C_Class;
               A_Array (A + 1).D_Flags := C_Flags;
               A_Array (A + 1).D_Size := C_Size;
               for C in 1 .. C_Size loop
                  A_Array (A + 1).Data (Buffer_Index (C)) :=
                    U8_Overlay.To_Pointer
                      (AS.Value + Storage_Offset (C - 1)).all;
               end loop;
            end;
         end loop;
         Hdf5_Spot.Groups.Create_Multi_File
           (Value (File), NG, G_Array, Num_D, D_Array,
            Num_A, A_Array, E);
      exception
         when others =>
            E := Io_Error;
      end;
      Note (E);
      return To_C_Error (E);
   end Write_Multi_Inner;

   function Hdf5_Write_Multi_File
     (File      : Interfaces.C.Strings.chars_ptr;
      Groups    : System.Address;
      Ngroups   : size_t;
      Datasets  : System.Address;
      Ndatasets : size_t) return int is
   begin
      return Write_Multi_Inner
        (File, Groups, Ngroups, Datasets, Ndatasets,
         System.Null_Address, 0);
   end Hdf5_Write_Multi_File;

   function Hdf5_Write_Multi_File_Attrs
     (File      : Interfaces.C.Strings.chars_ptr;
      Groups    : System.Address;
      Ngroups   : size_t;
      Datasets  : System.Address;
      Ndatasets : size_t;
      Attrs     : System.Address;
      Nattrs    : size_t) return int is
   begin
      return Write_Multi_Inner
        (File, Groups, Ngroups, Datasets, Ndatasets, Attrs, Nattrs);
   end Hdf5_Write_Multi_File_Attrs;


end Hdf5_Spot.C_API;
