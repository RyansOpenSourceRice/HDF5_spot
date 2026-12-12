--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  Attribute reads: message 0x000C in version-1 object headers.
--  Versions 1 (fields padded to 8 bytes), 2 and 3 (unpadded; v3 adds
--  a charset byte) with scalar little-endian integer/float values.
--  Shared datatype/dataspace fields are decoded structurally
--  (Shared_Fields) and rewritten into an inline version-3 body
--  (Rewrite_Inline) by the header normalizer before Attr_Value_At
--  runs; an unresolved reference is still Unsupported, never a
--  misread. Strings, enums, compounds, array dataspaces, and
--  big-endian data remain Unsupported. Attribute data lives inline in
--  the message, so the value is located (not copied) and the caller
--  copies from its own header chunk. Layouts per the HDF5 File Format Specification
--  (see DESIGN.md References).

pragma SPARK_Mode (On);

package Hdf5_Spot.Attributes is

   Max_Attrs      : constant Positive := 64;
   Max_Attr_Name  : constant Positive := 256;
   Max_Attr_Data  : constant Positive := 64;
   Max_Attr_Msg   : constant Positive := 1024;
   Max_Dtype_Size : constant Positive := 64;
   Max_Dspace_Size : constant Positive := 64;

   type Attr_Name is record
      Len  : Natural;
      Text : Byte_Buffer (1 .. Buffer_Index (Max_Attr_Name));
   end record;

   type Attr_Name_Array is
     array (Positive range 1 .. Max_Attrs) of Attr_Name;

   --  Structural name extraction from one attribute message body.
   --  Body_Pos points at the first body byte; Body_Size is the stored
   --  message size. Validates version (1..3), size fields, and the
   --  NUL terminator; never judges the datatype or dataspace, so
   --  listing keeps working where reading honestly refuses.
   procedure Attr_Name_At
     (Buf       : Byte_Buffer;
      Body_Pos  : Buffer_Index;
      Body_Size : Natural;
      Name      : out Attr_Name;
      Error     : out Error_Kind)
   with
     Pre => Body_Pos >= Buf'First
       and then Body_Pos + 7 <= Buf'Last
       and then Body_Size <= Max_Attr_Msg
       and then Body_Pos + Body_Size <= Buf'Last + 1
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Full validation of one attribute message body: structural
   --  layout plus scalar little-endian integer/float datatype and a
   --  rank-0 dataspace. Returns the value position inside Buf and
   --  its length (Elem_Size for scalar data).
   procedure Attr_Value_At
     (Buf        : Byte_Buffer;
      Body_Pos   : Buffer_Index;
      Body_Size  : Natural;
      Class_Code : out Unsigned_8;
      Elem_Size  : out Positive;
      Data_Pos   : out Buffer_Index;
      Data_Len   : out Natural;
      Error      : out Error_Kind)
   with
     Pre => Body_Pos >= Buf'First
       and then Body_Pos + 7 <= Buf'Last
       and then Body_Size <= Max_Attr_Msg
       and then Body_Pos + Body_Size <= Buf'Last + 1
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Structural field layout plus the shared-reference flags for one
   --  attribute message body. Does not validate the datatype or
   --  dataspace encodings; the header normalizer uses it to replace
   --  shared fields with the committed target's inline description.
   procedure Shared_Fields
     (Buf          : Byte_Buffer;
      Body_Pos     : Buffer_Index;
      Body_Size    : Natural;
      Type_Off     : out Natural;
      Type_Size    : out Natural;
      Space_Off    : out Natural;
      Space_Size   : out Natural;
      Type_Shared  : out Boolean;
      Space_Shared : out Boolean;
      Error        : out Error_Kind)
   with
     Pre => Body_Pos >= Buf'First
       and then Body_Pos + 7 <= Buf'Last
       and then Body_Size <= Max_Attr_Msg
       and then Body_Pos + Body_Size <= Buf'Last + 1
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Rebuild one attribute message body with inline datatype and
   --  dataspace descriptions, preserving the name and the data bytes.
   --  The result is a version-3 body (unpadded, 9-byte header). Used
   --  after shared fields have been resolved to the target's body.
   procedure Rewrite_Inline
     (Buf        : Byte_Buffer;
      Body_Pos   : Buffer_Index;
      Body_Size  : Natural;
      Type_Body  : Byte_Buffer;
      Space_Body : Byte_Buffer;
      Out_Buf    : out Byte_Buffer;
      Out_Len    : out Natural;
      Error      : out Error_Kind)
   with
     Pre => Body_Pos >= Buf'First
       and then Body_Pos + 7 <= Buf'Last
       and then Body_Size <= Max_Attr_Msg
       and then Body_Pos + Body_Size <= Buf'Last + 1
       and then Type_Body'Length in 1 .. Max_Dtype_Size
       and then Space_Body'Length in 1 .. Max_Dspace_Size
       and then Out_Buf'Length >= 512
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Walk one version-1 object header chunk (16-byte prefix plus
   --  the message area) and collect the names of every structurally
   --  valid attribute message. Messages that fail structural parse
   --  are skipped; more than Max_Attrs attributes, a version-2
   --  header, or a continuation message is Unsupported.
   procedure List_Names
     (Buf     : Byte_Buffer;
      Hdr_Pos : Buffer_Index;
      S_Off   : Natural;
      S_Len   : Natural;
      Names   : out Attr_Name_Array;
      Count   : out Natural;
      Error   : out Error_Kind)
   with
     Pre => Hdr_Pos >= Buf'First
       and then Hdr_Pos + 23 <= Buf'Last + 1
       and then S_Off in 2 | 4 | 8
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Walk one version-1 object header chunk for the attribute whose
   --  name bytes equal Want. Full type validation applies to the
   --  match only: present-but-unreadable data is Unsupported, absent
   --  names are Not_Found.
   procedure Find_Value
     (Buf        : Byte_Buffer;
      Hdr_Pos    : Buffer_Index;
      S_Off      : Natural;
      S_Len      : Natural;
      Want       : Byte_Buffer;
      Class_Code : out Unsigned_8;
      Elem_Size  : out Positive;
      Data_Pos   : out Buffer_Index;
      Data_Len   : out Natural;
      Error      : out Error_Kind)
   with
     Pre => Hdr_Pos >= Buf'First
       and then Hdr_Pos + 23 <= Buf'Last + 1
       and then S_Off in 2 | 4 | 8
       and then Want'Length in 0 .. Max_Attr_Name
       and then Buf'Last <= Buffer_Index'Last - 16_384;

   --  Locate the Attribute Info message in a normalized header image
   --  and report whether attributes are dense. Dense objects also
   --  return the fractal-heap and name-index addresses.
   procedure Dense_Info
     (Buf      : Byte_Buffer;
      Hdr_Pos  : Buffer_Index;
      S_Off    : Natural;
      S_Len    : Natural;
      Has_Info : out Boolean;
      Dense    : out Boolean;
      Heap     : out Unsigned_64;
      Btree    : out Unsigned_64;
      Error    : out Error_Kind)
   with
     Pre => Hdr_Pos >= Buf'First
       and then Hdr_Pos + 23 <= Buf'Last + 1
       and then S_Off in 2 | 4 | 8
       and then S_Len in 2 | 4 | 8
       and then Buf'Last <= Buffer_Index'Last - 16_384;


end Hdf5_Spot.Attributes;
