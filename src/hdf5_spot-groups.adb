--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0

pragma SPARK_Mode (Off);

with Hdf5_Spot.Filters;
with Hdf5_Spot.Fixed_Array;
with Hdf5_Spot.Links;
with Hdf5_Spot.Object_Header;
with Hdf5_Spot.Shared;
with System.Address_To_Access_Conversions;
with System.Storage_Elements;

package body Hdf5_Spot.Groups is

   package U8_Overlay is
     new System.Address_To_Access_Conversions (Unsigned_8);

   use Hdf5_Spot.Stream_File;
   use type Dataset.Chunk_Index_Kind;
   use type Shared.Shared_Kind;

   Name_Read : constant := 257;
   --  Bytes fetched per link name: longest accepted name plus NUL.

   function Valid_Sizes (S_Off, S_Len : Natural) return Boolean is
     ((S_Off = 2 or else S_Off = 4 or else S_Off = 8)
      and then (S_Len = 2 or else S_Len = 4 or else S_Len = 8));

   function Undefined_Offset (S_Off : Natural) return Unsigned_64 is
     (case S_Off is
         when 2 => 16#FFFF#,
         when 4 => 16#FFFF_FFFF#,
         when others => Unsigned_64'Last)
   with Inline;

   --  Read exactly Len bytes at Addr into Buf (1 .. Len).
   procedure Read_Exact
     (H     : Handle;
      Addr  : File_Offset;
      Buf   : out Byte_Buffer;
      Len   : Natural;
      Error : out Error_Kind)
   is
   begin
      Error := Io_Error;
      if Len = 0 or else Len > Buf'Length then
         Error := Bad_Offset;
         return;
      end if;
      Read_At (H, Addr, Buf (Buf'First .. Buf'First + Len - 1), Error);
   end Read_Exact;

   --  Fetch one inline message body from a committed target object
   --  header. Committed datatypes/dataspaces may chain; Max_Depth cuts
   --  cycles. The target image uses the default Max_Header_Image
   --  buffer (committed descriptions are small); a target message
   --  larger than the caller's Body buffer is Unsupported.
   procedure Fetch_Committed_Body
     (H      : Handle;
      S_Off  : Natural;
      S_Len  : Natural;
      Addr   : File_Offset;
      Want   : Unsigned_16;
      Depth  : Natural;
      Out_Body : out Byte_Buffer;
      Body_Len : out Natural;
      Error  : out Error_Kind)
   is
      Target : Byte_Buffer (1 .. Max_Header_Image);
      Last   : Natural;
      P      : Buffer_Index;
      Cnt    : Unsigned_16;
      T      : Natural;
      S      : Natural;
      F      : Unsigned_8;
      E      : Error_Kind;
      Info   : Shared.Shared_Info;
   begin
      Body_Len := 0;
      Error := Unsupported;
      if Depth > Shared.Max_Depth then
         return;
      end if;
      Read_Header (H, Addr, S_Off, S_Len, Target, Last, E,
                   Shared_Depth => Depth);
      if E /= None then
         Error := E;
         return;
      end if;

      Cnt := Get_U16_LE (Target, Target'First + 2);
      P := Target'First + 16;
      for M in 1 .. 64 loop
         exit when M > Natural (Cnt);
         if P + 8 > Buffer_Index (Last) then
            Error := Bad_Layout;
            return;
         end if;
         T := Natural (Get_U16_LE (Target, P));
         S := Natural (Get_U16_LE (Target, P + 2));
         F := Target (P + 4);
         if T = Natural (Want) then
            if S = 0 then
               Error := Bad_Layout;
               return;
            end if;
            if (F and 16#02#) /= 0 then
               Shared.Parse
                 (Target, P + 8, S, S_Off, S_Len, Info, E);
               if E /= None then
                  Error := E;
                  return;
               end if;
               if Info.Kind /= Shared.Shared_Committed then
                  Error := Unsupported;
                  return;
               end if;
               Fetch_Committed_Body
                 (H, S_Off, S_Len, Info.Addr, Want, Depth + 1,
                  Out_Body, Body_Len, E);
               return;
            end if;
            if S > Out_Body'Length then
               Error := Unsupported;
               return;
            end if;
            if P + 8 + Buffer_Index (S) - 1 > Buffer_Index (Last) then
               Error := Bad_Layout;
               return;
            end if;
            for I in 1 .. S loop
               Out_Body (Out_Body'First + Buffer_Index (I) - 1) :=
                 Target (P + Buffer_Index (7 + I));
            end loop;
            Body_Len := S;
            Error := None;
            return;
         end if;
         declare
            Adv : constant Natural :=
              8 + S + ((-(Integer (S))) mod 8);
         begin
            P := P + Buffer_Index (Adv);
         end;
      end loop;
      Error := Bad_Layout;
   end Fetch_Committed_Body;

   --  Resolve an attribute body's shared datatype/dataspace fields
   --  into one inline version-3 body. Structural=false and Rewritten=
   --  false means the body has no shared fields; the caller uses the
   --  original bytes. Structural=true means the body did not parse
   --  structurally and should also be passed through raw, so the
   --  listing/value parsers report the honest error.
   procedure Resolve_Shared_Attribute
     (H          : Handle;
      S_Off      : Natural;
      S_Len      : Natural;
      Depth      : Natural;
      Buf        : Byte_Buffer;
      Body_Pos   : Buffer_Index;
      Body_Size  : Natural;
      Out_Buf    : in out Byte_Buffer;
      Out_Len    : out Natural;
      Rewritten  : out Boolean;
      Structural : out Boolean;
      Error      : out Error_Kind)
   is
      Info     : Shared.Shared_Info;
      E        : Error_Kind;
      T_Off    : Natural;
      T_Size   : Natural;
      S_Off_A  : Natural;
      S_Size   : Natural;
      T_Shared : Boolean;
      S_Shared : Boolean;
      Type_Body : Byte_Buffer
        (1 .. Attributes.Max_Dtype_Size) := [others => 0];
      Type_Len  : Natural := 0;
      Space_Body : Byte_Buffer
        (1 .. Attributes.Max_Dspace_Size) := [others => 0];
      Space_Len : Natural := 0;
      R_Len     : Natural;
   begin
      Out_Len := 0;
      Rewritten := False;
      Structural := False;
      Error := None;

      Attributes.Shared_Fields
        (Buf, Body_Pos, Body_Size,
         T_Off, T_Size, S_Off_A, S_Size, T_Shared, S_Shared, E);
      if E /= None then
         Structural := True;
         Error := E;
         return;
      end if;
      if not (T_Shared or S_Shared) then
         return;
      end if;

      if T_Shared then
         if T_Size < 2 then
            Error := Bad_Layout;
            return;
         end if;
         Shared.Parse
           (Buf, Body_Pos + Buffer_Index (T_Off), T_Size,
            S_Off, S_Len, Info, E);
         if E /= None then
            Error := E;
            return;
         end if;
         if Info.Kind /= Shared.Shared_Committed then
            Error := Unsupported;
            return;
         end if;
         Fetch_Committed_Body
           (H, S_Off, S_Len, Info.Addr, Msg_Datatype, Depth + 1,
            Type_Body, Type_Len, E);
         if E /= None then
            Error := E;
            return;
         end if;
      else
         if T_Size > Type_Body'Length then
            Error := Unsupported;
            return;
         end if;
         for I in 1 .. T_Size loop
            Type_Body (Buffer_Index (I)) :=
              Buf (Body_Pos + Buffer_Index (T_Off + (I - 1)));
         end loop;
         Type_Len := T_Size;
      end if;

      if S_Shared then
         if S_Size < 2 then
            Error := Bad_Layout;
            return;
         end if;
         Shared.Parse
           (Buf, Body_Pos + Buffer_Index (S_Off_A), S_Size,
            S_Off, S_Len, Info, E);
         if E /= None then
            Error := E;
            return;
         end if;
         if Info.Kind /= Shared.Shared_Committed then
            Error := Unsupported;
            return;
         end if;
         Fetch_Committed_Body
           (H, S_Off, S_Len, Info.Addr, Msg_Dataspace, Depth + 1,
            Space_Body, Space_Len, E);
         if E /= None then
            Error := E;
            return;
         end if;
      else
         if S_Size > Space_Body'Length then
            Error := Unsupported;
            return;
         end if;
         for I in 1 .. S_Size loop
            Space_Body (Buffer_Index (I)) :=
              Buf (Body_Pos + Buffer_Index (S_Off_A + (I - 1)));
         end loop;
         Space_Len := S_Size;
      end if;

      Attributes.Rewrite_Inline
        (Buf, Body_Pos, Body_Size,
         Type_Body (1 .. Buffer_Index (Type_Len)),
         Space_Body (1 .. Buffer_Index (Space_Len)),
         Out_Buf, R_Len, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if R_Len > Out_Buf'Length then
         Error := Unsupported;
         return;
      end if;
      Out_Len := R_Len;
      Rewritten := True;
   end Resolve_Shared_Attribute;

   --  Append one normalized message to the v1-shaped image, resolving
   --  shared message bodies and shared attribute fields first. The
   --  image gets the resolved inline body and a message size that
   --  matches it, so Dataset/Attributes/Links never see a reference.
   procedure Append_Message
     (H          : Handle;
      S_Off      : Natural;
      S_Len      : Natural;
      Depth      : Natural;
      Stage      : Byte_Buffer;
      Body_Pos   : Buffer_Index;
      Body_Size  : Natural;
      M_Type     : Unsigned_16;
      Msg_Flags  : Unsigned_8;
      Buf        : in out Byte_Buffer;
      Base       : Buffer_Index;
      Img_Used   : in out Natural;
      Msg_N      : in out Natural;
      Error      : out Error_Kind)
   is
      Info      : Shared.Shared_Info;
      E         : Error_Kind;
      Tmp       : Byte_Buffer (1 .. 512) := [others => 0];
      Tmp_Len   : Natural := 0;
      In_Stage  : Boolean := True;
      Src_Len   : Natural := Body_Size;
      Did       : Boolean;
      Struct    : Boolean;
      Need      : Natural;
      Adv       : Natural;
      Img_At    : Buffer_Index;
   begin
      Error := Bad_Layout;

      if (Msg_Flags and 16#02#) /= 0 then
         --  Message-level shared record.
         if M_Type /= Msg_Datatype and then M_Type /= Msg_Dataspace then
            Error := Unsupported;
            return;
         end if;
         if Body_Size < 2 then
            Error := Bad_Layout;
            return;
         end if;
         Shared.Parse
           (Stage, Body_Pos, Body_Size, S_Off, S_Len, Info, E);
         if E /= None then
            Error := E;
            return;
         end if;
         if Info.Kind /= Shared.Shared_Committed then
            Error := Unsupported;
            return;
         end if;
         Fetch_Committed_Body
           (H, S_Off, S_Len, Info.Addr, M_Type, Depth + 1,
            Tmp, Tmp_Len, E);
         if E /= None then
            Error := E;
            return;
         end if;
         In_Stage := False;
         Src_Len := Tmp_Len;

      elsif M_Type = Msg_Attribute then
         Resolve_Shared_Attribute
           (H, S_Off, S_Len, Depth, Stage, Body_Pos, Body_Size,
            Tmp, Tmp_Len, Did, Struct, E);
         if Struct then
            null;  --  pass the raw body through; parsers report it
         elsif E /= None then
            Error := E;
            return;
         elsif Did then
            In_Stage := False;
            Src_Len := Tmp_Len;
         end if;
      end if;

      Need := 8 + Src_Len;
      Adv := Need + ((-(Integer (Src_Len))) mod 8);
      if Msg_N = 64 or else Img_Used + Adv > Buf'Length - 16 then
         Error := Unsupported;
         return;
      end if;
      Img_At := Base + Buffer_Index (16 + Img_Used);
      Buf (Img_At) := Unsigned_8 (M_Type and 16#FF#);
      Buf (Img_At + 1) := 0;
      Buf (Img_At + 2) := Unsigned_8 (Src_Len mod 256);
      Buf (Img_At + 3) := Unsigned_8 (Src_Len / 256);
      Buf (Img_At + 4) := Msg_Flags and not 16#02#;
      Buf (Img_At + 5) := 0;
      Buf (Img_At + 6) := 0;
      Buf (Img_At + 7) := 0;
      if In_Stage then
         for I in 1 .. Src_Len loop
            Buf (Img_At + Buffer_Index (7 + I)) :=
              Stage (Body_Pos + Buffer_Index (I) - 1);
         end loop;
      else
         for I in 1 .. Src_Len loop
            Buf (Img_At + Buffer_Index (7 + I)) :=
              Tmp (Buffer_Index (I));
         end loop;
      end if;
      for I in Src_Len + 1 .. Adv - 8 loop
         Buf (Img_At + Buffer_Index (7 + I)) := 0;
      end loop;
      Img_Used := Img_Used + Adv;
      Msg_N := Msg_N + 1;
      Error := None;
   end Append_Message;

   --  Read a version-2 object header (OHDR) and its OCHK continuation
   --  blocks into the same normalized v1-shaped image the version-1
   --  path produces. Every chunk checksum is verified. Packed
   --  4-byte message headers (plus the optional 2-byte creation
   --  order) are expanded to the 8-byte aligned form; NIL messages
   --  are dropped and continuations are queued. The image cap is the
   --  caller's Buf'Length; shared bodies are resolved inline.
   procedure Read_Header_V2
     (H           : Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Buf         : out Byte_Buffer;
      Last        : out Natural;
      Error       : out Error_Kind;
      Shared_Depth : Natural)
   is
      Head  : Byte_Buffer (1 .. 40) := [others => 0];
      Info  : Object_Header.Prefix_Info;
      Prefix_Len : Natural;
      Total      : Natural;
      Img_Used   : Natural := 0;
      Msg_N      : Natural := 0;
      Q_Addr     : array (1 .. Max_Chain_Blocks) of File_Offset;
      Q_Len      : array (1 .. Max_Chain_Blocks) of Natural;
      Q_N        : Natural := 0;
      Q_I        : Natural := 1;
      E          : Error_Kind;
      Base       : Buffer_Index;

      procedure Walk
        (Stage     : Byte_Buffer;
         Start_Pos : Natural;
         End_Pos   : Natural;
         Corder    : Boolean)
      is
         P    : Buffer_Index := Buffer_Index (Start_Pos);
         Done : Boolean;
         Msg  : Object_Header.V2_Message;
         WE   : Error_Kind;
      begin
         loop
            Object_Header.Next_V2_Message
              (Stage, P, Buffer_Index (End_Pos), Corder,
               Done, Msg, WE);
            if WE /= None then
               Error := WE;
               return;
            end if;
            exit when Done;

            if Msg.M_Type = Msg_Continuation then
               if Msg.Size < S_Off + S_Len then
                  Error := Bad_Offset;
                  return;
               end if;
               declare
                  Off : constant Unsigned_64 :=
                    Get_Offset_LE (Stage, Msg.Data_At, S_Off);
                  Len : constant Unsigned_64 :=
                    Get_Offset_LE
                      (Stage, Msg.Data_At + Buffer_Index (S_Off), S_Len);
               begin
                  if Len = 0 then
                     null;
                  elsif Off = Undefined_Offset (S_Off)
                    or else Off > Unsigned_64'Last - Len
                  then
                     Error := Bad_Offset;
                     return;
                  elsif Len > Unsigned_64 (Buf'Length) then
                     Error := Unsupported;
                     return;
                  elsif Q_N = Max_Chain_Blocks then
                     Error := Unsupported;
                     return;
                  else
                     Q_N := Q_N + 1;
                     Q_Addr (Q_N) := Off;
                     Q_Len (Q_N) := Natural (Len);
                  end if;
               end;
            elsif Msg.M_Type = 0 then
               null;
            else
               Append_Message
                 (H, S_Off, S_Len, Shared_Depth, Stage,
                  Msg.Data_At, Msg.Size, Msg.M_Type, Msg.Flags,
                  Buf, Base, Img_Used, Msg_N, WE);
               if WE /= None then
                  Error := WE;
                  return;
               end if;
            end if;
            P := Msg.Next;
            exit when P > Buffer_Index (End_Pos);
         end loop;
      end Walk;

   begin
      Last := Natural (Buf'First) - 1;
      Error := Io_Error;
      if Buf'Length < 24 then
         Error := Bad_Offset;
         return;
      end if;
      if not Valid_Sizes (S_Off, S_Len) then
         Error := Bad_Offset;
         return;
      end if;
      for I in Buf'Range loop
         Buf (I) := 0;
      end loop;
      Base := Buf'First;

      --  First eight bytes: signature, version, flags. The optional
      --  prefix fields follow, so the exact prefix length is known
      --  before the rest is read.
      Read_Exact (H, Header_Addr, Head (1 .. 8), 8, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if Head (1 .. 4) /= Object_Header.Header_Magic then
         Error := Bad_Signature;
         return;
      end if;
      if Head (5) /= 2 then
         Error := Bad_Version;
         return;
      end if;
      declare
         F     : constant Unsigned_8 := Head (6);
         Width : constant Natural :=
           (case F and 3 is
               when 0 => 1,
               when 1 => 2,
               when 2 => 4,
               when others => 8);
         PL    : constant Natural :=
           6
           + (if (F and 16#20#) /= 0 then 16 else 0)
           + (if (F and 16#10#) /= 0 then 4 else 0)
           + Width;
      begin
         if PL > Head'Length then
            Error := Unsupported;
            return;
         end if;
         if PL > 8 then
            Read_Exact
              (H, Header_Addr + File_Offset (8),
               Head (9 .. Buffer_Index (PL)), PL - 8, E);
            if E /= None then
               Error := E;
               return;
            end if;
         end if;
         Object_Header.Parse_V2_Prefix
           (Head (1 .. Buffer_Index (PL)), Head'First, Info, E);
         if E /= None then
            Error := E;
            return;
         end if;
         Prefix_Len := PL;
      end;

      Total := Info.Total_Length;
      if Total < Prefix_Len + 4 or else Total > Buf'Length then
         Error := Unsupported;
         return;
      end if;
      declare
         Stage : Byte_Buffer (1 .. Buffer_Index (Total));
      begin
         for I in 1 .. Prefix_Len loop
            Stage (Buffer_Index (I)) := Head (Buffer_Index (I));
         end loop;
         Read_Exact
           (H, Header_Addr + File_Offset (Prefix_Len),
            Stage (Buffer_Index (Prefix_Len + 1) .. Buffer_Index (Total)),
            Total - Prefix_Len, E);
         if E /= None then
            Error := E;
            return;
         end if;
         if not Object_Header.Checksum_OK (Stage, Stage'First, Total) then
            Error := Bad_Checksum;
            return;
         end if;
         Error := None;
         Walk (Stage, Prefix_Len + 1, Total - 4, Info.Has_Creation_Order);
         if Error /= None then
            return;
         end if;
      end;

      while Q_I <= Q_N loop
         declare
            Len : constant Natural := Q_Len (Q_I);
         begin
            if Len < 8 then
               Error := Bad_Offset;
               return;
            elsif Len > Buf'Length then
               Error := Unsupported;
               return;
            end if;
            declare
               Stage : Byte_Buffer (1 .. Buffer_Index (Len));
            begin
               Read_Exact (H, Q_Addr (Q_I), Stage, Len, E);
               if E /= None then
                  Error := E;
                  return;
               end if;
               if Stage (1 .. 4) /= Object_Header.Chunk_Magic then
                  Error := Bad_Signature;
                  return;
               end if;
               if not Object_Header.Checksum_OK
                 (Stage, Stage'First, Len)
               then
                  Error := Bad_Checksum;
                  return;
               end if;
               Error := None;
               Walk (Stage, 5, Len - 4, Info.Has_Creation_Order);
               if Error /= None then
                  return;
               end if;
            end;
         end;
         Q_I := Q_I + 1;
      end loop;

      --  Fake v1 prefix over the assembled messages.
      Buf (Base) := 1;
      Buf (Base + 1) := 0;
      Buf (Base + 2) := Unsigned_8 (Msg_N);
      Buf (Base + 3) := Unsigned_8 (Shift_Right (Unsigned_16 (Msg_N), 8));
      Buf (Base + 4) := 0;
      Buf (Base + 5) := 0;
      Buf (Base + 6) := 0;
      Buf (Base + 7) := 0;
      Buf (Base + 8) := Unsigned_8 (Unsigned_32 (Img_Used) and 16#FF#);
      Buf (Base + 9) :=
        Unsigned_8 ((Shift_Right (Unsigned_32 (Img_Used), 8)) and 16#FF#);
      Buf (Base + 10) :=
        Unsigned_8 ((Shift_Right (Unsigned_32 (Img_Used), 16)) and 16#FF#);
      Buf (Base + 11) :=
        Unsigned_8 ((Shift_Right (Unsigned_32 (Img_Used), 24)) and 16#FF#);
      Buf (Base + 12) := 0;
      Buf (Base + 13) := 0;
      Buf (Base + 14) := 0;
      Buf (Base + 15) := 0;
      Last := Natural (Base) + 16 + Img_Used - 1;
      Error := None;
   end Read_Header_V2;

   --  Read one version-1 object header plus any continuation blocks
   --  into a single normalized image: a fake v1 prefix (version 1,
   --  message count, message-area size) then 8-byte aligned
   --  messages, continuation messages consumed. Version-1 and
   --  version-2 headers are both accepted; the image cap is the
   --  caller's Buf'Length; short reads are Io_Error. Shared bodies
   --  are resolved inline.
   procedure Read_Header
     (H           : Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Buf         : out Byte_Buffer;
      Last        : out Natural;
      Error       : out Error_Kind;
      Shared_Depth : Natural := 0)
   is
      Prefix   : Byte_Buffer (1 .. 16);
      Hdr_Size : Unsigned_32;
      Base     : Buffer_Index;
      Img_Used : Natural := 0;
      Msg_N    : Natural := 0;
      Q_Addr   : array (1 .. Max_Chain_Blocks) of File_Offset;
      Q_Len    : array (1 .. Max_Chain_Blocks) of Natural;
      Q_N      : Natural := 0;
      Q_I      : Natural := 1;
      Cur_Addr : File_Offset := Header_Addr;
      Cur_Len  : Natural := 0;
      First    : Boolean := True;
      E        : Error_Kind;
   begin
      Last := Natural (Buf'First) - 1;
      Error := Io_Error;
      if Buf'Length < 24 then
         Error := Bad_Offset;
         return;
      end if;
      if not Valid_Sizes (S_Off, S_Len) then
         Error := Bad_Offset;
         return;
      end if;
      for I in Buf'Range loop
         Buf (I) := 0;
      end loop;
      Base := Buf'First;

      loop
         --  Fetch the next block: the header's message area first
         --  (prefix already verified), then each queued
         --  continuation block raw.
         if First then
            --  The first four bytes distinguish the two header
            --  versions: 1 (v1) or "OHDR" (v2). Read only eight
            --  bytes first so a tiny v2 header near EOF is not
            --  over-read.
            Read_Exact (H, Cur_Addr, Prefix (1 .. 8), 8, E);
            if E /= None then
               Error := E;
               return;
            end if;
            if Prefix (1 .. 4) = Object_Header.Header_Magic then
               Read_Header_V2
                 (H, Header_Addr, S_Off, S_Len, Buf, Last, Error,
                  Shared_Depth);
               return;
            end if;
            Read_Exact (H, Cur_Addr + 8, Prefix (9 .. 16), 8, E);
            if E /= None then
               Error := E;
               return;
            end if;
            if Prefix (1) /= 1 then
               Error := Bad_Version;
               return;
            end if;
            Hdr_Size := Get_U32_LE (Prefix, 9);
            if Hdr_Size > Unsigned_32 (Buf'Length - 16) then
               Error := Unsupported;
               return;
            end if;
            if Cur_Addr > Unsigned_64'Last - 16 then
               Error := Bad_Offset;
               return;
            end if;
            Cur_Addr := Cur_Addr + 16;
            Cur_Len := Natural (Hdr_Size);
            First := False;
         end if;

         declare
            Stage : Byte_Buffer (1 .. Buffer_Index (Cur_Len));
         begin
            if Cur_Len > 0 then
               Read_Exact (H, Cur_Addr, Stage, Cur_Len, E);
               if E /= None then
                  Error := E;
                  return;
               end if;
            end if;

            --  Walk the block: append plain messages, queue
            --  continuation targets.
            declare
               P : Natural := 1;
            begin
               while P <= Cur_Len loop
                  if P + 7 > Cur_Len then
                     Error := Truncated;
                     return;
                  end if;
                  declare
                     T    : constant Unsigned_16 :=
                       Get_U16_LE (Stage, Stage'First + (P - 1));
                     S    : constant Unsigned_16 :=
                       Get_U16_LE (Stage, Stage'First + (P + 1));
                     Fl   : constant Unsigned_8 :=
                       Stage (Stage'First + (P + 3));
                     Need : constant Natural := 8 + Natural (S);
                     Adv  : constant Natural :=
                       Need + ((-(Integer (S))) mod 8);
                  begin
                     if Natural (S) > Buf'Length then
                        Error := Unsupported;
                        return;
                     end if;
                     if P + Need - 1 > Cur_Len then
                        Error := Truncated;
                        return;
                     end if;
                     if T = Msg_Continuation then
                        if Natural (S) < S_Off + S_Len then
                           Error := Bad_Offset;
                           return;
                        end if;
                        declare
                           Off : constant Unsigned_64 :=
                             Get_Offset_LE
                               (Stage, Stage'First + (P + 7), S_Off);
                           Len : constant Unsigned_64 :=
                             Get_Offset_LE
                               (Stage, Stage'First + (P + 7 + S_Off),
                                S_Len);
                        begin
                           if Len = 0 then
                              null;
                           elsif Off = Unsigned_64'Last
                             or else Len > Unsigned_64 (Buf'Length)
                             or else Off > Unsigned_64'Last - Len
                           then
                              Error := Bad_Offset;
                              return;
                           else
                              if Q_N = Max_Chain_Blocks then
                                 Error := Unsupported;
                                 return;
                              end if;
                              Q_N := Q_N + 1;
                              Q_Addr (Q_N) := Off;
                              Q_Len (Q_N) := Natural (Len);
                           end if;
                        end;
                     elsif T = 16#0000# then
                        --  NIL padding carries no info; drop it so the
                        --  parser never sees large pad messages.
                        null;
                     else
                        Append_Message
                          (H, S_Off, S_Len, Shared_Depth, Stage,
                           Stage'First + (P + 7), Natural (S), T, Fl,
                           Buf, Base, Img_Used, Msg_N, E);
                        if E /= None then
                           Error := E;
                           return;
                        end if;
                     end if;
                     P := P + Adv;
                  end;
               end loop;
            end;
         end;

         exit when Q_I > Q_N;
         Cur_Addr := Q_Addr (Q_I);
         Cur_Len := Q_Len (Q_I);
         Q_I := Q_I + 1;
      end loop;

      --  Fake v1 prefix over the assembled messages.
      Buf (Base) := 1;
      Buf (Base + 1) := 0;
      Buf (Base + 2) := Unsigned_8 (Msg_N);
      Buf (Base + 3) := Unsigned_8 (Shift_Right (Unsigned_16 (Msg_N), 8));
      Buf (Base + 4) := 0;
      Buf (Base + 5) := 0;
      Buf (Base + 6) := 0;
      Buf (Base + 7) := 0;
      Buf (Base + 8) := Unsigned_8 (Unsigned_32 (Img_Used) and 16#FF#);
      Buf (Base + 9) :=
        Unsigned_8 ((Shift_Right (Unsigned_32 (Img_Used), 8)) and 16#FF#);
      Buf (Base + 10) :=
        Unsigned_8 ((Shift_Right (Unsigned_32 (Img_Used), 16)) and 16#FF#);
      Buf (Base + 11) :=
        Unsigned_8 ((Shift_Right (Unsigned_32 (Img_Used), 24)) and 16#FF#);
      Buf (Base + 12) := 0;
      Buf (Base + 13) := 0;
      Buf (Base + 14) := 0;
      Buf (Base + 15) := 0;
      Last := Natural (Base) + 16 + Img_Used - 1;
      Error := None;
   end Read_Header;

   procedure Link_Storage
     (H           : Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Has_Info    : out Boolean;
      Dense       : out Boolean;
      Heap_Addr   : out File_Offset;
      Btree_Addr  : out File_Offset;
      Error       : out Error_Kind)
   is
      Hdr_Buf  : Byte_Buffer (1 .. Buffer_Index (Header_Chunk));
      Hdr_Last : Natural;
      Heap     : Unsigned_64;
      Btree    : Unsigned_64;
      Compact  : Boolean;
      E        : Error_Kind;
   begin
      Has_Info := False;
      Dense := False;
      Heap_Addr := 0;
      Btree_Addr := 0;
      Error := Bad_Layout;
      if not Valid_Sizes (S_Off, S_Len) then
         return;
      end if;
      Read_Header (H, Header_Addr, S_Off, S_Len, Hdr_Buf, Hdr_Last, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Hdf5_Spot.Links.Dense_Info
        (Hdr_Buf (Hdr_Buf'First .. Hdr_Last), Hdr_Buf'First,
         S_Off, S_Len, Has_Info, Compact, Heap, Btree, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if Has_Info then
         Dense := not Compact;
         Heap_Addr := File_Offset (Heap);
         Btree_Addr := File_Offset (Btree);
      end if;
      Error := None;
   end Link_Storage;

   procedure Read_Symbol_Node
     (H     : Handle;
      Addr  : File_Offset;
      S_Off : Natural;
      S_Len : Natural;
      Buf   : out Byte_Buffer;
      Head  : out Btree_Head;
      Error : out Error_Kind)
   is
      HB : Byte_Buffer (1 .. 24);
      E  : Error_Kind;
   begin
      Head := (Node_Type => 16#FF#, Level => 0, Entries_Used => 0);
      Error := Bad_Layout;
      Read_Exact (H, Addr, HB, 8 + 2 * S_Off, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Parse_Btree_Head (HB, HB'First, S_Off, S_Len, Head, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if Natural (Head.Level) > Max_Tree_Depth then
         Error := Unsupported;
         return;
      end if;
      if Buf'Length <
        Btree_Node_Bytes (Head.Entries_Used, S_Off, S_Len)
      then
         Error := No_Space;
         return;
      end if;
      Read_Exact
        (H, Addr, Buf,
         Btree_Node_Bytes (Head.Entries_Used, S_Off, S_Len), E);
      if E /= None then
         Error := E;
         return;
      end if;
      Error := None;
   end Read_Symbol_Node;

   procedure Read_Symbol_Snod
     (H     : Handle;
      Addr  : File_Offset;
      S_Off : Natural;
      Buf   : out Byte_Buffer;
      Count : out Natural;
      Error : out Error_Kind)
   is
      HB : Byte_Buffer (1 .. 8);
      E  : Error_Kind;
   begin
      Count := 0;
      Error := Bad_Layout;
      Read_Exact (H, Addr, HB, 8, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Parse_Snod_Head (HB, HB'First, S_Off, Count, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if Buf'Length < Snod_Node_Bytes (Count, S_Off) then
         Error := No_Space;
         return;
      end if;
      Read_Exact (H, Addr, Buf, Snod_Node_Bytes (Count, S_Off), E);
      if E /= None then
         Error := E;
         return;
      end if;
      Error := None;
   end Read_Symbol_Snod;

   procedure Read_Heap_Name
     (H        : Handle;
      Heap_At  : File_Offset;
      Heap_Len : Unsigned_64;
      Name_Off : Unsigned_64;
      Name     : out String;
      Len      : out Natural;
      Error    : out Error_Kind)
   is
      Seg  : Byte_Buffer (1 .. Name_Read);
      Nm   : Byte_Buffer (1 .. Buffer_Index (Max_Name_Len));
      Want : Natural;
      NL   : Natural;
      E    : Error_Kind;
   begin
      for I in Name'Range loop
         Name (I) := ' ';
      end loop;
      Len := 0;
      Error := Bad_Offset;
      if Name_Off > Heap_Len then
         return;
      end if;
      Want := Name_Read;
      if Unsigned_64 (Want) > Heap_Len - Name_Off then
         Want := Natural (Heap_Len - Name_Off);
      end if;
      if Want = 0 then
         Error := Truncated;
         return;
      end if;
      if Heap_At > Unsigned_64'Last - Name_Off then
         Error := Bad_Offset;
         return;
      end if;
      Read_Exact (H, Heap_At + Name_Off, Seg, Want, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Heap_Name (Seg (1 .. Buffer_Index (Want)), Nm, NL, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if NL > Name'Length then
         Error := No_Space;
         return;
      end if;
      for I in 1 .. NL loop
         Name (Name'First + (I - 1)) :=
           Character'Val (Nm (Buffer_Index (I)));
      end loop;
      Len := NL;
      Error := None;
   end Read_Heap_Name;

   function Key_Offset_At
     (Buf      : Byte_Buffer;
      Node_Pos : Buffer_Index;
      J        : Natural;
      S_Off    : Natural;
      S_Len    : Natural) return Unsigned_64 is
     (Get_Offset_LE
        (Buf,
         Node_Pos + Buffer_Index
           (8 + 2 * S_Off + J * (S_Len + S_Off)),
         S_Len));

   procedure Compare_Key
     (H       : Handle;
      Heap_At : File_Offset;
      Heap_Len : Unsigned_64;
      Key_Off : Unsigned_64;
      Target  : String;
      Cmp     : out Integer;
      Error   : out Error_Kind)
   is
      KName : String (1 .. Max_Name_Len);
      KL    : Natural;
      E     : Error_Kind;
      N     : Natural;
   begin
      Cmp := 0;
      Read_Heap_Name
        (H, Heap_At, Heap_Len, Key_Off, KName, KL, E);
      if E /= None then
         Error := E;
         return;
      end if;
      N := Natural'Min (KL, Target'Length);
      for I in 1 .. N loop
         if Character'Pos (KName (I)) <
           Character'Pos (Target (Target'First + (I - 1)))
         then
            Cmp := -1;
            Error := None;
            return;
         elsif Character'Pos (KName (I)) >
           Character'Pos (Target (Target'First + (I - 1)))
         then
            Cmp := 1;
            Error := None;
            return;
         end if;
      end loop;
      if KL < Target'Length then
         Cmp := -1;
      elsif KL > Target'Length then
         Cmp := 1;
      end if;
      Error := None;
   end Compare_Key;

   procedure Select_Symbol_Child
     (H       : Handle;
      Node    : Byte_Buffer;
      Used    : Natural;
      S_Off   : Natural;
      S_Len   : Natural;
      Heap_At : File_Offset;
      Heap_Len : Unsigned_64;
      Target  : String;
      Index   : out Natural;
      Found   : out Boolean;
      Error   : out Error_Kind)
   is
      Lo  : Natural := 1;
      Hi  : Natural := Used;
      Mid : Natural;
      Cmp : Integer;
      Key : Unsigned_64;
      E   : Error_Kind;
   begin
      Index := 0;
      Found := False;
      Error := Bad_Layout;
      if Used = 0 then
         return;
      end if;
      --  First key >= Target. Child i covers (key[i], key[i+1]].
      while Lo <= Hi loop
         Mid := Lo + (Hi - Lo) / 2;
         Key := Key_Offset_At (Node, Node'First, Mid, S_Off, S_Len);
         Compare_Key
           (H, Heap_At, Heap_Len, Key, Target, Cmp, E);
         if E /= None then
            Error := E;
            return;
         end if;
         if Cmp < 0 then
            Lo := Mid + 1;
         else
            Hi := Mid - 1;
         end if;
      end loop;
      if Lo > Used then
         Found := False;
         Error := None;
         return;
      end if;
      Index := Lo - 1;
      Found := True;
      Error := None;
   end Select_Symbol_Child;

   procedure Count_Symbol_Links
     (H      : Handle;
      Btree  : File_Offset;
      S_Off  : Natural;
      S_Len  : Natural;
      Total  : out Unsigned_64;
      Error  : out Error_Kind);

   procedure Open_Symbol
     (H           : Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      C           : out Symbol_Cursor;
      Total       : out Unsigned_64;
      Error       : out Error_Kind)
   is
      Hdr_Buf  : Byte_Buffer (1 .. Buffer_Index (Header_Chunk));
      Hdr_Last : Natural;
      Table    : Symbol_Table;
      Heap_Hd  : Heap_Head;
      HB       : Byte_Buffer (1 .. 32);
      E        : Error_Kind;
   begin
      C.Btree_Addr := 0;
      C.Heap_Data := 0;
      C.Heap_Size := 0;
      C.S_Off := S_Off;
      C.S_Len := S_Len;
      C.Top := 0;
      C.Started := False;
      C.Done := False;
      C.Snod_Addr := 0;
      C.Snod_Count := 0;
      C.Snod_Next := 0;
      Total := 0;
      Error := Bad_Layout;

      Read_Header (H, Header_Addr, S_Off, S_Len, Hdr_Buf, Hdr_Last, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Parse_Header
        (Hdr_Buf (Hdr_Buf'First .. Hdr_Last), Hdr_Buf'First,
         S_Off, Table, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Read_Exact
        (H, Table.Heap_Addr, HB, 8 + 2 * S_Len + S_Off, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Parse_Heap_Head (HB, HB'First, S_Off, S_Len, Heap_Hd, E);
      if E /= None then
         Error := E;
         return;
      end if;
      C.Btree_Addr := Table.Btree_Addr;
      C.Heap_Data := Heap_Hd.Data_Addr;
      C.Heap_Size := Heap_Hd.Data_Size;
      Count_Symbol_Links
        (H, C.Btree_Addr, S_Off, S_Len, Total, E);
      Error := E;
   end Open_Symbol;

   procedure Count_Symbol_Links
     (H      : Handle;
      Btree  : File_Offset;
      S_Off  : Natural;
      S_Len  : Natural;
      Total  : out Unsigned_64;
      Error  : out Error_Kind)
   is
      Node_Buf : Byte_Buffer (1 .. Buffer_Index (Max_Node_Bytes));
      HB       : Byte_Buffer (1 .. 24);
      Frames   : Symbol_Frame_Array;
      Top      : Natural := 0;
      B_Head   : Btree_Head;
      E        : Error_Kind;
      Sum      : Unsigned_64 := 0;
      S_Count  : Natural;
      Key      : Unsigned_64;
      Child    : File_Offset;
   begin
      Total := 0;
      Error := Bad_Layout;
      Read_Exact (H, Btree, HB, 8 + 2 * S_Off, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Parse_Btree_Head (HB, HB'First, S_Off, S_Len, B_Head, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if Natural (B_Head.Level) > Max_Tree_Depth then
         Error := Unsupported;
         return;
      end if;
      Top := 1;
      Frames (1) :=
        (Addr  => Btree,
         Level => Natural (B_Head.Level),
         Used  => B_Head.Entries_Used,
         Next  => 0);
      while Top > 0 loop
         Read_Exact
           (H, Frames (Top).Addr, Node_Buf,
            Btree_Node_Bytes
              (Frames (Top).Used, S_Off, S_Len), E);
         if E /= None then
            Error := E;
            return;
         end if;
         if Frames (Top).Level = 0 then
            if Frames (Top).Next < Frames (Top).Used then
               Btree_Entry
                 (Node_Buf, Node_Buf'First, Frames (Top).Next,
                  Frames (Top).Used, S_Off, S_Len, Key, Child, E);
               if E /= None then
                  Error := E;
                  return;
               end if;
               Read_Exact (H, Child, HB, 8, E);
               if E /= None then
                  Error := E;
                  return;
               end if;
               Parse_Snod_Head (HB, HB'First, S_Off, S_Count, E);
               if E /= None then
                  Error := E;
                  return;
               end if;
               if Sum > Unsigned_64'Last - Unsigned_64 (S_Count) then
                  Error := Bad_Offset;
                  return;
               end if;
               Sum := Sum + Unsigned_64 (S_Count);
               Frames (Top).Next := Frames (Top).Next + 1;
            else
               Top := Top - 1;
            end if;
         else
            if Frames (Top).Next < Frames (Top).Used then
               Btree_Entry
                 (Node_Buf, Node_Buf'First, Frames (Top).Next,
                  Frames (Top).Used, S_Off, S_Len, Key, Child, E);
               if E /= None then
                  Error := E;
                  return;
               end if;
               Frames (Top).Next := Frames (Top).Next + 1;
               if Top = Max_Tree_Depth + 1 then
                  Error := Unsupported;
                  return;
               end if;
               Read_Exact (H, Child, HB, 8 + 2 * S_Off, E);
               if E /= None then
                  Error := E;
                  return;
               end if;
               Parse_Btree_Head (HB, HB'First, S_Off, S_Len, B_Head, E);
               if E /= None then
                  Error := E;
                  return;
               end if;
               if Natural (B_Head.Level) /= Frames (Top).Level - 1 then
                  Error := Bad_Layout;
                  return;
               end if;
               Top := Top + 1;
               Frames (Top) :=
                 (Addr  => Child,
                  Level => Natural (B_Head.Level),
                  Used  => B_Head.Entries_Used,
                  Next  => 0);
            else
               Top := Top - 1;
            end if;
         end if;
      end loop;
      Total := Sum;
      Error := None;
   end Count_Symbol_Links;

   procedure Start_Symbol
     (H     : Handle;
      C     : in out Symbol_Cursor;
      Error : out Error_Kind)
   is
      HB     : Byte_Buffer (1 .. 24);
      B_Head : Btree_Head;
      E      : Error_Kind;
   begin
      Error := Bad_Layout;
      Read_Exact (H, C.Btree_Addr, HB, 8 + 2 * C.S_Off, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Parse_Btree_Head (HB, HB'First, C.S_Off, C.S_Len, B_Head, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if Natural (B_Head.Level) > Max_Tree_Depth then
         Error := Unsupported;
         return;
      end if;
      C.Top := 1;
      C.Stack (1) :=
        (Addr  => C.Btree_Addr,
         Level => Natural (B_Head.Level),
         Used  => B_Head.Entries_Used,
         Next  => 0);
      C.Snod_Addr := 0;
      C.Snod_Count := 0;
      C.Snod_Next := 0;
      C.Started := True;
      C.Done := False;
      Error := None;
   end Start_Symbol;

   procedure Next_Symbol_Link
     (H      : Handle;
      C      : in out Symbol_Cursor;
      Name   : out String;
      Len    : out Natural;
      Target : out File_Offset;
      Error  : out Error_Kind)
   is
      B_Head   : Btree_Head;
      S_Count  : Natural;
      Key      : Unsigned_64;
      Child    : File_Offset;
      Name_Off : Unsigned_64;
      Hdr_Addr : File_Offset;
      Cache    : Unsigned_8;
      E        : Error_Kind;
      Advanced : Boolean;
   begin
      for I in Name'Range loop
         Name (I) := ' ';
      end loop;
      Len := 0;
      Target := 0;
      Error := Not_Found;
      if C.Done then
         return;
      end if;
      if not C.Started then
         Start_Symbol (H, C, E);
         if E /= None then
            Error := E;
            return;
         end if;
      end if;
      loop
         if C.Snod_Next < C.Snod_Count then
            Snod_Entry
              (C.Snod_Node, C.Snod_Node'First, C.Snod_Next,
               C.Snod_Count, C.S_Off, Name_Off, Hdr_Addr, Cache, E);
            if E /= None then
               Error := E;
               return;
            end if;
            if Cache = 2 then
               Error := Unsupported;
               return;
            end if;
            if Hdr_Addr = Unsigned_64'Last then
               Error := Unsupported;
               return;
            end if;
            C.Snod_Next := C.Snod_Next + 1;
            Read_Heap_Name
              (H, C.Heap_Data, C.Heap_Size, Name_Off, Name, Len, E);
            if E /= None then
               Error := E;
               return;
            end if;
            Target := Hdr_Addr;
            Error := None;
            return;
         end if;

         Advanced := False;
         while C.Top > 0 and then not Advanced loop
            Read_Symbol_Node
              (H, C.Stack (C.Top).Addr, C.S_Off, C.S_Len,
               C.Tree_Node, B_Head, E);
            if E /= None then
               Error := E;
               return;
            end if;
            if Natural (B_Head.Level) /= C.Stack (C.Top).Level then
               Error := Bad_Layout;
               return;
            end if;
            if C.Stack (C.Top).Level = 0 then
               if C.Stack (C.Top).Next < C.Stack (C.Top).Used then
                  Btree_Entry
                    (C.Tree_Node, C.Tree_Node'First,
                     C.Stack (C.Top).Next, C.Stack (C.Top).Used,
                     C.S_Off, C.S_Len, Key, Child, E);
                  if E /= None then
                     Error := E;
                     return;
                  end if;
                  C.Stack (C.Top).Next := C.Stack (C.Top).Next + 1;
                  Read_Symbol_Snod
                    (H, Child, C.S_Off, C.Snod_Node, S_Count, E);
                  if E /= None then
                     Error := E;
                     return;
                  end if;
                  C.Snod_Addr := Child;
                  C.Snod_Count := S_Count;
                  C.Snod_Next := 0;
                  Advanced := True;
               else
                  C.Top := C.Top - 1;
               end if;
            else
               if C.Stack (C.Top).Next < C.Stack (C.Top).Used then
                  Btree_Entry
                    (C.Tree_Node, C.Tree_Node'First,
                     C.Stack (C.Top).Next, C.Stack (C.Top).Used,
                     C.S_Off, C.S_Len, Key, Child, E);
                  if E /= None then
                     Error := E;
                     return;
                  end if;
                  C.Stack (C.Top).Next := C.Stack (C.Top).Next + 1;
                  if C.Top = Max_Tree_Depth + 1 then
                     Error := Unsupported;
                     return;
                  end if;
                  Read_Exact
                    (H, Child, C.Tree_Node,
                     8 + 2 * C.S_Off, E);
                  if E /= None then
                     Error := E;
                     return;
                  end if;
                  Parse_Btree_Head
                    (C.Tree_Node, C.Tree_Node'First,
                     C.S_Off, C.S_Len, B_Head, E);
                  if E /= None then
                     Error := E;
                     return;
                  end if;
                  if Natural (B_Head.Level) /=
                    C.Stack (C.Top).Level - 1
                  then
                     Error := Bad_Layout;
                     return;
                  end if;
                  C.Top := C.Top + 1;
                  C.Stack (C.Top) :=
                    (Addr  => Child,
                     Level => Natural (B_Head.Level),
                     Used  => B_Head.Entries_Used,
                     Next  => 0);
                  Advanced := True;
               else
                  C.Top := C.Top - 1;
               end if;
            end if;
         end loop;
         if not Advanced then
            C.Done := True;
            Error := Not_Found;
            return;
         end if;
      end loop;
   end Next_Symbol_Link;

   procedure Find_Symbol_Link
     (H           : Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Name        : String;
      Target      : out File_Offset;
      Error       : out Error_Kind)
   is
      Hdr_Buf  : Byte_Buffer (1 .. Buffer_Index (Header_Chunk));
      Hdr_Last : Natural;
      Table    : Symbol_Table;
      Heap_Hd  : Heap_Head;
      HB       : Byte_Buffer (1 .. 32);
      Node_Buf : Byte_Buffer (1 .. Buffer_Index (Max_Node_Bytes));
      Snod_Buf : Byte_Buffer (1 .. Buffer_Index (Max_Node_Bytes));
      B_Head   : Btree_Head;
      S_Count  : Natural;
      Addr     : File_Offset;
      Level    : Natural;
      Index    : Natural;
      Found    : Boolean;
      Key      : Unsigned_64;
      Child    : File_Offset;
      Name_Off : Unsigned_64;
      Hdr_Addr : File_Offset;
      Cache    : Unsigned_8;
      Nm       : String (1 .. Max_Name_Len);
      NL       : Natural;
      Cmp      : Integer;
      E        : Error_Kind;
   begin
      Target := 0;
      Error := Bad_Layout;
      Read_Header (H, Header_Addr, S_Off, S_Len, Hdr_Buf, Hdr_Last, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Parse_Header
        (Hdr_Buf (Hdr_Buf'First .. Hdr_Last), Hdr_Buf'First,
         S_Off, Table, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Read_Exact
        (H, Table.Heap_Addr, HB, 8 + 2 * S_Len + S_Off, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Parse_Heap_Head (HB, HB'First, S_Off, S_Len, Heap_Hd, E);
      if E /= None then
         Error := E;
         return;
      end if;

      Addr := Table.Btree_Addr;
      Read_Symbol_Node
        (H, Addr, S_Off, S_Len, Node_Buf, B_Head, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Level := Natural (B_Head.Level);
      loop
         Select_Symbol_Child
           (H, Node_Buf, B_Head.Entries_Used, S_Off, S_Len,
            Heap_Hd.Data_Addr, Heap_Hd.Data_Size, Name,
            Index, Found, E);
         if E /= None then
            Error := E;
            return;
         end if;
         if not Found then
            Error := Not_Found;
            return;
         end if;
         Btree_Entry
           (Node_Buf, Node_Buf'First, Index, B_Head.Entries_Used,
            S_Off, S_Len, Key, Child, E);
         if E /= None then
            Error := E;
            return;
         end if;
         if Level = 0 then
            Read_Symbol_Snod (H, Child, S_Off, Snod_Buf, S_Count, E);
            if E /= None then
               Error := E;
               return;
            end if;
            for I in 0 .. S_Count - 1 loop
               Snod_Entry
                 (Snod_Buf, Snod_Buf'First, I, S_Count, S_Off,
                  Name_Off, Hdr_Addr, Cache, E);
               if E /= None then
                  Error := E;
                  return;
               end if;
               if Cache = 2 then
                  Error := Unsupported;
                  return;
               end if;
               if Hdr_Addr = Unsigned_64'Last then
                  Error := Unsupported;
                  return;
               end if;
               Read_Heap_Name
                 (H, Heap_Hd.Data_Addr, Heap_Hd.Data_Size,
                  Name_Off, Nm, NL, E);
               if E /= None then
                  Error := E;
                  return;
               end if;
               Cmp := 0;
               if NL /= Name'Length then
                  Cmp := (if NL < Name'Length then -1 else 1);
               else
                  for J in 1 .. NL loop
                     if Character'Pos (Nm (J)) <
                       Character'Pos (Name (Name'First + (J - 1)))
                     then
                        Cmp := -1;
                        exit;
                     elsif Character'Pos (Nm (J)) >
                       Character'Pos (Name (Name'First + (J - 1)))
                     then
                        Cmp := 1;
                        exit;
                     end if;
                  end loop;
               end if;
               if Cmp = 0 then
                  Target := Hdr_Addr;
                  Error := None;
                  return;
               end if;
            end loop;
            Error := Not_Found;
            return;
         end if;
         Addr := Child;
         Level := Level - 1;
         Read_Symbol_Node
           (H, Addr, S_Off, S_Len, Node_Buf, B_Head, E);
         if E /= None then
            Error := E;
            return;
         end if;
         if Natural (B_Head.Level) /= Level then
            Error := Bad_Layout;
            return;
         end if;
      end loop;
   end Find_Symbol_Link;

   procedure Open_Links
     (H           : Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      C           : out Link_Cursor;
      Kind        : out Link_Kind;
      Total       : out Unsigned_64;
      Error       : out Error_Kind)
   is
      Has_Info : Boolean;
      Dense    : Boolean;
      Heap     : File_Offset;
      Btree    : File_Offset;
      E        : Error_Kind;
   begin
      Kind := Link_Compact;
      Total := 0;
      C.Kind := Link_Compact;
      Link_Storage
        (H, Header_Addr, S_Off, S_Len, Has_Info, Dense, Heap, Btree, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if not Has_Info then
         Kind := Link_Symbol;
         C.Kind := Link_Symbol;
         Open_Symbol (H, Header_Addr, S_Off, S_Len, C.S, Total, E);
         Error := E;
         return;
      end if;
      if Dense then
         Kind := Link_Dense;
         C.Kind := Link_Dense;
         Hdf5_Spot.Dense.Open_Links
           (H, Heap, Btree, S_Off, S_Len, C.D, Total, E);
         Error := E;
         return;
      end if;
      Error := None;
   end Open_Links;

   procedure Open_Links
     (H           : Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      C           : out Link_Cursor;
      Dense       : out Boolean;
      Total       : out Unsigned_64;
      Error       : out Error_Kind)
   is
      Kind : Link_Kind;
   begin
      Open_Links
        (H, Header_Addr, S_Off, S_Len, C, Kind, Total, Error);
      Dense := Kind = Link_Dense;
   end Open_Links;

   procedure Next_Link
     (H      : Handle;
      C      : in out Link_Cursor;
      Name   : out String;
      Len    : out Natural;
      Target : out File_Offset;
      Error  : out Error_Kind)
   is
   begin
      if C.Kind = Link_Symbol then
         Next_Symbol_Link (H, C.S, Name, Len, Target, Error);
      elsif C.Kind = Link_Dense then
         Hdf5_Spot.Dense.Next_Link (H, C.D, Name, Len, Target, Error);
      else
         for I in Name'Range loop
            Name (I) := ' ';
         end loop;
         Len := 0;
         Target := 0;
         Error := Unsupported;
      end if;
   end Next_Link;

   procedure Attr_Storage
     (H           : Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Dense       : out Boolean;
      Heap_Addr   : out File_Offset;
      Btree_Addr  : out File_Offset;
      Error       : out Error_Kind)
   is
      Hdr_Buf  : Byte_Buffer (1 .. Buffer_Index (Header_Chunk));
      Hdr_Last : Natural;
      Has_Info : Boolean;
      Heap     : Unsigned_64;
      Btree    : Unsigned_64;
      E        : Error_Kind;
   begin
      Dense := False;
      Heap_Addr := 0;
      Btree_Addr := 0;
      Error := Bad_Layout;
      if not Valid_Sizes (S_Off, S_Len) then
         return;
      end if;
      Read_Header (H, Header_Addr, S_Off, S_Len, Hdr_Buf, Hdr_Last, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Hdf5_Spot.Attributes.Dense_Info
        (Hdr_Buf (Hdr_Buf'First .. Hdr_Last), Hdr_Buf'First,
         S_Off, S_Len, Has_Info, Dense, Heap, Btree, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if Dense then
         Heap_Addr := File_Offset (Heap);
         Btree_Addr := File_Offset (Btree);
      end if;
      Error := None;
   end Attr_Storage;

   procedure Open_Attributes
     (H           : Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      C           : out Attr_Cursor;
      Dense       : out Boolean;
      Total       : out Unsigned_64;
      Error       : out Error_Kind)
   is
      Heap  : File_Offset;
      Btree : File_Offset;
      E     : Error_Kind;
   begin
      Dense := False;
      Total := 0;
      Attr_Storage (H, Header_Addr, S_Off, S_Len, Dense, Heap, Btree, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if not Dense then
         Error := None;
         return;
      end if;
      Hdf5_Spot.Dense.Open_Attributes
        (H, Heap, Btree, S_Off, S_Len, C.D, Total, E);
      Error := E;
   end Open_Attributes;

   procedure Next_Attribute
     (H    : Handle;
      C    : in out Attr_Cursor;
      Name : out String;
      Len  : out Natural;
      Error : out Error_Kind)
   is
   begin
      Hdf5_Spot.Dense.Next_Attribute (H, C.D, Name, Len, Error);
   end Next_Attribute;

   procedure List_Group
     (H           : Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Links       : out Link_Array;
      Count       : out Natural;
      Error       : out Error_Kind)
   is
      Hdr_Buf : Byte_Buffer (1 .. Buffer_Index (Header_Chunk));
      E       : Error_Kind;
      L_Arr   : Hdf5_Spot.Links.Link_Array;
      L_Count : Natural;
   begin
      for L in Links'Range loop
         Links (L) := (Len => 0, Name => [others => ' '], Header_Addr => 0);
      end loop;
      Count := 0;
      Error := Bad_Layout;

      if not Valid_Sizes (S_Off, S_Len) then
         return;
      end if;

      --  Group header -> symbol table (B-tree + heap addresses).
      --  Two-step read: prefix for the size, then the exact block.
      --  Works for headers at any file offset, including near EOF.
      declare
         Hdr_Last : Natural;
      begin
         Read_Header (H, Header_Addr, S_Off, S_Len, Hdr_Buf, Hdr_Last, E);
         if E /= None then
            Error := E;
            return;
         end if;
         --  New-style groups advertise compact links through Link
         --  Info; old-style groups carry a Symbol Table message.
         --  Anything else (including dense link storage) refuses.
         if Object_Header.Has_Message
           (Hdr_Buf (Hdr_Buf'First .. Hdr_Last),
            Hdr_Buf'First, Msg_Link_Info)
         then
            declare
               Has_Info : Boolean;
               Compact  : Boolean;
               Heap     : Unsigned_64;
               Btree    : Unsigned_64;
               IE       : Error_Kind;
            begin
               Hdf5_Spot.Links.Dense_Info
                 (Hdr_Buf (Hdr_Buf'First .. Hdr_Last), Hdr_Buf'First,
                  S_Off, S_Len, Has_Info, Compact, Heap, Btree, IE);
               if IE /= None then
                  Error := IE;
                  return;
               end if;
               if not Compact then
                  declare
                     C   : Hdf5_Spot.Dense.Link_Cursor;
                     Tot : Unsigned_64;
                     Nm  : String (1 .. Max_Name_Len);
                     NL  : Natural;
                     Tgt : File_Offset;
                     DE  : Error_Kind;
                  begin
                     Hdf5_Spot.Dense.Open_Links
                       (H, File_Offset (Heap), File_Offset (Btree),
                        S_Off, S_Len, C, Tot, DE);
                     if DE /= None then
                        Error := DE;
                        return;
                     end if;
                     if Tot > Unsigned_64 (Max_Links) then
                        Error := Unsupported;
                        return;
                     end if;
                     for K in 1 .. Natural (Tot) loop
                        Hdf5_Spot.Dense.Next_Link
                          (H, C, Nm, NL, Tgt, DE);
                        if DE /= None then
                           Error := DE;
                           return;
                        end if;
                        Links (K).Len := NL;
                        Links (K).Header_Addr := Tgt;
                        for Cc in 1 .. NL loop
                           Links (K).Name (Cc) := Nm (Cc);
                        end loop;
                     end loop;
                     Count := Natural (Tot);
                     Error := None;
                     return;
                  end;
               end if;
            end;
            Hdf5_Spot.Links.List_Compact
              (Hdr_Buf (Hdr_Buf'First .. Hdr_Last), Hdr_Buf'First,
               S_Off, S_Len, L_Arr, L_Count, E);
            if E /= None then
               Error := E;
               return;
            end if;
            for I in 1 .. L_Count loop
               Links (I).Len := L_Arr (I).Len;
               Links (I).Header_Addr := L_Arr (I).Target;
               for C in 1 .. L_Arr (I).Len loop
                  Links (I).Name (C) := L_Arr (I).Name (C);
               end loop;
            end loop;
            Count := L_Count;
            Error := None;
            return;
         elsif not Object_Header.Has_Message
           (Hdr_Buf (Hdr_Buf'First .. Hdr_Last),
            Hdr_Buf'First, Msg_Symbol_Table)
         then
            Error := Unsupported;
            return;
         end if;
      end;

      --  Old-style symbol table: stream through the unbounded cursor,
      --  then apply the bounded convenience-list cap.
      declare
         C    : Link_Cursor;
         Kind : Link_Kind;
         Tot  : Unsigned_64;
         Nm   : String (1 .. Max_Name_Len);
         NL   : Natural;
         Tgt  : File_Offset;
         CE   : Error_Kind;
      begin
         Open_Links
           (H, Header_Addr, S_Off, S_Len, C, Kind, Tot, CE);
         if CE /= None then
            Error := CE;
            return;
         end if;
         if Kind /= Link_Symbol then
            Error := Bad_Layout;
            return;
         end if;
         if Tot > Unsigned_64 (Max_Links) then
            Error := Unsupported;
            return;
         end if;
         Count := 0;
         loop
            Next_Link (H, C, Nm, NL, Tgt, CE);
            exit when CE = Not_Found;
            if CE /= None then
               Error := CE;
               return;
            end if;
            Count := Count + 1;
            Links (Count).Len := NL;
            Links (Count).Header_Addr := Tgt;
            for I in 1 .. NL loop
               Links (Count).Name (I) := Nm (I);
            end loop;
         end loop;
         Error := None;
      end;
   end List_Group;

   procedure Find_Link_Any
     (H           : Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Name        : String;
      Target      : out File_Offset;
      Error       : out Error_Kind)
   is
      Has_Info : Boolean;
      Dense    : Boolean;
      Heap     : Unsigned_64;
      Btree    : Unsigned_64;
      E        : Error_Kind;
   begin
      Target := 0;
      Link_Storage
        (H, Header_Addr, S_Off, S_Len, Has_Info, Dense, Heap, Btree, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if Dense then
         Hdf5_Spot.Dense.Find_Link
           (H, File_Offset (Heap), File_Offset (Btree),
            S_Off, S_Len, Name, Target, E);
         Error := E;
         return;
      end if;

      if Has_Info then
         declare
            L_Arr : Link_Array;
            L_Num : Natural;
         begin
            List_Group
              (H, Header_Addr, S_Off, S_Len, L_Arr, L_Num, E);
            if E /= None then
               Error := E;
               return;
            end if;
            Error := Not_Found;
            for L in 1 .. L_Num loop
               if L_Arr (L).Len = Name'Length
                 and then L_Arr (L).Name (1 .. L_Arr (L).Len) = Name
               then
                  Target := L_Arr (L).Header_Addr;
                  Error := None;
                  return;
               end if;
            end loop;
         end;
         return;
      end if;

      Find_Symbol_Link
        (H, Header_Addr, S_Off, S_Len, Name, Target, E);
      Error := E;
   end Find_Link_Any;

   procedure Resolve_Path
     (H           : Handle;
      Root_Addr   : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Path        : String;
      Header_Addr : out File_Offset;
      Error       : out Error_Kind)
   is
      E     : Error_Kind;
      Cur   : File_Offset := Root_Addr;
      Start : Positive := Path'First;
      Stop  : Natural;
   begin
      Header_Addr := Root_Addr;
      Error := Bad_Layout;

      if not Valid_Sizes (S_Off, S_Len) then
         return;
      end if;
      if Path'Length = 0 or else Path = "/" then
         Header_Addr := Root_Addr;
         Error := None;
         return;
      end if;

      for Comp in 1 .. Max_Components + 1 loop
         --  Next '/'-terminated component (leading '/' skipped).
         while Start <= Path'Last and then Path (Start) = '/' loop
            Start := Start + 1;
         end loop;
         exit when Start > Path'Last;
         Stop := Start;
         while Stop <= Path'Last and then Path (Stop) /= '/' loop
            Stop := Stop + 1;
         end loop;
         if Comp > Max_Components
           or else Stop - Start > Max_Comp_Len
         then
            Error := Unsupported;
            return;
         end if;
         declare
            Next_Addr : File_Offset;
         begin
            Find_Link_Any
              (H, Cur, S_Off, S_Len, Path (Start .. Stop - 1),
               Next_Addr, E);
            if E /= None then
               Error := E;
               return;
            end if;
            Cur := Next_Addr;
         end;
         Start := Stop;
      end loop;

      Header_Addr := Cur;
      Error := None;
   end Resolve_Path;

   procedure List_Attributes
     (H           : Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Attrs       : out Attributes.Attr_Name_Array;
      Count       : out Natural;
      Error       : out Error_Kind)
   is
      Hdr_Buf  : Byte_Buffer (1 .. Buffer_Index (Header_Chunk));
      Hdr_Last : Natural;
      E        : Error_Kind;
   begin
      for N in Attrs'Range loop
         Attrs (N) := (Len => 0, Text => [others => 0]);
      end loop;
      Count := 0;
      Error := Bad_Layout;

      if not Valid_Sizes (S_Off, S_Len) then
         return;
      end if;
      Read_Header (H, Header_Addr, S_Off, S_Len, Hdr_Buf, Hdr_Last, E);
      if E /= None then
         Error := E;
         return;
      end if;
      declare
         Has_Info : Boolean;
         Dense    : Boolean;
         Heap     : Unsigned_64;
         Btree    : Unsigned_64;
         IE       : Error_Kind;
      begin
         Hdf5_Spot.Attributes.Dense_Info
           (Hdr_Buf (Hdr_Buf'First .. Hdr_Last), Hdr_Buf'First,
            S_Off, S_Len, Has_Info, Dense, Heap, Btree, IE);
         if IE /= None then
            Error := IE;
            return;
         end if;
         if Dense then
            declare
               C   : Hdf5_Spot.Dense.Attr_Cursor;
               Tot : Unsigned_64;
               Nm  : String (1 .. Attributes.Max_Attr_Name);
               NL  : Natural;
               DE  : Error_Kind;
            begin
               Hdf5_Spot.Dense.Open_Attributes
                 (H, File_Offset (Heap), File_Offset (Btree),
                  S_Off, S_Len, C, Tot, DE);
               if DE /= None then
                  Error := DE;
                  return;
               end if;
               if Tot > Unsigned_64 (Attributes.Max_Attrs) then
                  Error := Unsupported;
                  return;
               end if;
               for K in 1 .. Natural (Tot) loop
                  Hdf5_Spot.Dense.Next_Attribute
                    (H, C, Nm, NL, DE);
                  if DE /= None then
                     Error := DE;
                     return;
                  end if;
                  Attrs (K) := (Len => NL, Text => [others => 0]);
                  for Cc in 1 .. NL loop
                     Attrs (K).Text (Buffer_Index (Cc)) :=
                       Character'Pos (Nm (Cc));
                  end loop;
               end loop;
               Count := Natural (Tot);
               Error := None;
               return;
            end;
         end if;
      end;
      Attributes.List_Names
        (Hdr_Buf (Hdr_Buf'First .. Hdr_Last), Hdr_Buf'First,
         S_Off, S_Len, Attrs, Count, E);
      Error := E;
   end List_Attributes;

   procedure Attribute_Size
     (H           : Stream_File.Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Name        : String;
      Size        : out Unsigned_64;
      Error       : out Error_Kind)
   is
      Hdr_Buf : Byte_Buffer (1 .. Buffer_Index (Header_Chunk));
      Hdr_Last : Natural;
      Want    : Byte_Buffer (1 .. Buffer_Index (Attributes.Max_Attr_Name));
      Class   : Unsigned_8;
      E_Size  : Positive;
      D_Pos   : Buffer_Index;
      D_Len   : Natural;
      E       : Error_Kind;
   begin
      Size := 0;
      Error := Bad_Layout;

      if not Valid_Sizes (S_Off, S_Len) then
         return;
      end if;
      if Name'Length = 0
        or else Name'Length > Attributes.Max_Attr_Name
      then
         Error := Not_Found;
         return;
      end if;
      for I in 1 .. Name'Length loop
         Want (Buffer_Index (I)) :=
           Unsigned_8 (Character'Pos (Name (Name'First + (I - 1))));
      end loop;
      Read_Header (H, Header_Addr, S_Off, S_Len, Hdr_Buf, Hdr_Last, E);
      if E /= None then
         Error := E;
         return;
      end if;
      declare
         Has_Info : Boolean;
         Dense    : Boolean;
         Heap     : Unsigned_64;
         Btree    : Unsigned_64;
         IE       : Error_Kind;
      begin
         Hdf5_Spot.Attributes.Dense_Info
           (Hdr_Buf (Hdr_Buf'First .. Hdr_Last), Hdr_Buf'First,
            S_Off, S_Len, Has_Info, Dense, Heap, Btree, IE);
         if IE /= None then
            Error := IE;
            return;
         end if;
         if Dense then
            declare
               Obj   : Byte_Buffer
                 (1 .. Buffer_Index (Attributes.Max_Attr_Msg));
               OL    : Natural;
               Found : Boolean;
               DE    : Error_Kind;
               Cl    : Unsigned_8;
               ES    : Positive;
               DP    : Buffer_Index;
               DL    : Natural;
            begin
               Hdf5_Spot.Dense.Find_Attribute
                 (H, File_Offset (Heap), File_Offset (Btree),
                  S_Off, S_Len, Name, Obj, OL, Found, DE);
               if DE /= None then
                  Error := DE;
                  return;
               end if;
               if not Found then
                  Error := Not_Found;
                  return;
               end if;
               declare
                  Alt   : Byte_Buffer
                    (1 .. Buffer_Index (Attributes.Max_Attr_Msg)) :=
                    [others => 0];
                  ALen  : Natural;
                  Did   : Boolean;
                  Struct : Boolean;
               begin
                  Resolve_Shared_Attribute
                    (H, S_Off, S_Len, 0, Obj, 1, OL,
                     Alt, ALen, Did, Struct, DE);
                  if Struct then
                     Attributes.Attr_Value_At
                       (Obj, 1, OL, Cl, ES, DP, DL, DE);
                  elsif DE = None and then Did then
                     Attributes.Attr_Value_At
                       (Alt, 1, ALen, Cl, ES, DP, DL, DE);
                  elsif DE = None then
                     Attributes.Attr_Value_At
                       (Obj, 1, OL, Cl, ES, DP, DL, DE);
                  end if;
               end;
               if DE /= None then
                  Error := DE;
                  return;
               end if;
               Size := Unsigned_64 (DL);
               Error := None;
               return;
            end;
         end if;
      end;
      Attributes.Find_Value
        (Hdr_Buf (Hdr_Buf'First .. Hdr_Last), Hdr_Buf'First,
         S_Off, S_Len, Want (1 .. Buffer_Index (Name'Length)),
         Class, E_Size, D_Pos, D_Len, E);
      if E = None then
         Size := Unsigned_64 (D_Len);
      end if;
      Error := E;
   end Attribute_Size;

   procedure Read_Attribute
     (H           : Stream_File.Handle;
      Header_Addr : File_Offset;
      S_Off       : Natural;
      S_Len       : Natural;
      Name        : String;
      Value       : out Byte_Buffer;
      Len         : out Natural;
      Error       : out Error_Kind)
   is
      Hdr_Buf : Byte_Buffer (1 .. Buffer_Index (Header_Chunk));
      Hdr_Last : Natural;
      Want    : Byte_Buffer (1 .. Buffer_Index (Attributes.Max_Attr_Name));
      Class   : Unsigned_8;
      E_Size  : Positive;
      D_Pos   : Buffer_Index;
      D_Len   : Natural;
      E       : Error_Kind;
   begin
      for I in Value'Range loop
         Value (I) := 0;
      end loop;
      Len := 0;
      Error := Bad_Layout;

      if not Valid_Sizes (S_Off, S_Len) then
         return;
      end if;
      if Name'Length = 0
        or else Name'Length > Attributes.Max_Attr_Name
      then
         Error := Not_Found;
         return;
      end if;
      for I in 1 .. Name'Length loop
         Want (Buffer_Index (I)) :=
           Unsigned_8 (Character'Pos (Name (Name'First + (I - 1))));
      end loop;
      Read_Header (H, Header_Addr, S_Off, S_Len, Hdr_Buf, Hdr_Last, E);
      if E /= None then
         Error := E;
         return;
      end if;
      declare
         Has_Info : Boolean;
         Dense    : Boolean;
         Heap     : Unsigned_64;
         Btree    : Unsigned_64;
         IE       : Error_Kind;
      begin
         Hdf5_Spot.Attributes.Dense_Info
           (Hdr_Buf (Hdr_Buf'First .. Hdr_Last), Hdr_Buf'First,
            S_Off, S_Len, Has_Info, Dense, Heap, Btree, IE);
         if IE /= None then
            Error := IE;
            return;
         end if;
         if Dense then
            declare
               Obj   : Byte_Buffer
                 (1 .. Buffer_Index (Attributes.Max_Attr_Msg));
               OL    : Natural;
               Found : Boolean;
               DE    : Error_Kind;
               Cl    : Unsigned_8;
               ES    : Positive;
               DP    : Buffer_Index;
               DL    : Natural;
            begin
               Hdf5_Spot.Dense.Find_Attribute
                 (H, File_Offset (Heap), File_Offset (Btree),
                  S_Off, S_Len, Name, Obj, OL, Found, DE);
               if DE /= None then
                  Error := DE;
                  return;
               end if;
               if not Found then
                  Error := Not_Found;
                  return;
               end if;
               declare
                  Alt   : Byte_Buffer
                    (1 .. Buffer_Index (Attributes.Max_Attr_Msg)) :=
                    [others => 0];
                  ALen  : Natural;
                  Did   : Boolean;
                  Struct : Boolean;
                  From_Alt : Boolean := False;
               begin
                  Resolve_Shared_Attribute
                    (H, S_Off, S_Len, 0, Obj, 1, OL,
                     Alt, ALen, Did, Struct, DE);
                  if Struct then
                     Attributes.Attr_Value_At
                       (Obj, 1, OL, Cl, ES, DP, DL, DE);
                  elsif DE = None and then Did then
                     Attributes.Attr_Value_At
                       (Alt, 1, ALen, Cl, ES, DP, DL, DE);
                     From_Alt := True;
                  elsif DE = None then
                     Attributes.Attr_Value_At
                       (Obj, 1, OL, Cl, ES, DP, DL, DE);
                  end if;

                  if DE = None then
                     if DL > Value'Length then
                        Error := No_Space;
                        return;
                     end if;
                     for I in 1 .. DL loop
                        if From_Alt then
                           Value (Value'First + (I - 1)) :=
                             Alt (DP + (I - 1));
                        else
                           Value (Value'First + (I - 1)) :=
                             Obj (DP + (I - 1));
                        end if;
                     end loop;
                  end if;
               end;
               if DE /= None then
                  Error := DE;
                  return;
               end if;
               Len := DL;
               Error := None;
               return;
            end;
         end if;
      end;
      Attributes.Find_Value
        (Hdr_Buf (Hdr_Buf'First .. Hdr_Last), Hdr_Buf'First,
         S_Off, S_Len, Want (1 .. Buffer_Index (Name'Length)),
         Class, E_Size, D_Pos, D_Len, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if D_Len > Value'Length then
         Error := No_Space;
         return;
      end if;
      for I in 1 .. D_Len loop
         Value (Value'First + (I - 1)) := Hdr_Buf (D_Pos + (I - 1));
      end loop;
      Len := D_Len;
      Error := None;
   end Read_Attribute;

   --  Gather one chunk at Origin (row-major chunk grid), zero-fill
   --  the out-of-edge region, and apply the filter pipeline. Tmp
   --  holds the logical chunk (1 MiB cap); Filt holds the stored
   --  form (Max_Stored_Chunk). Stored is the post-filter size.
   procedure Gather_Chunk
     (Src         : System.Address;
      Rank        : Natural;
      Dims        : Dataset.Dim_Array;
      Chunk_Dims  : Dataset.Dim_Array;
      Elem_Size   : Natural;
      Origin      : Dataset.Dim_Array;
      Chunk_Bytes : Natural;
      Filter      : Hdf5_Spot.Writer.Filter_Kind;
      Level       : Natural;
      Tmp         : in out Byte_Buffer;
      Filt        : in out Byte_Buffer;
      Stored      : out Natural;
      Error       : out Error_Kind)
   is
      use Hdf5_Spot.Writer;
      use System.Storage_Elements;
      Stride  : Dataset.Dim_Array := [others => 1];
      Pos     : Dataset.Dim_Array := [others => 0];
      Row_Len : Natural;
      Rows    : Natural;
      Off     : Unsigned_64;
      Base    : Unsigned_64;
      E2      : Error_Kind;
      St      : Natural;
   begin
      Stored := 0;
      Error := Bad_Layout;
      if Rank not in 1 .. Dataset.Max_Dims
        or else Elem_Size not in 1 | 2 | 4 | 8
        or else Chunk_Bytes not in 1 .. Max_Read_Chunk
        or else Chunk_Bytes > Tmp'Length
      then
         return;
      end if;
      if Level > 9
        or else (Filter /= Hdf5_Spot.Writer.Filter_None
                 and then Filt'Length < Max_Stored_Chunk)
      then
         return;
      end if;
      if Chunk_Dims (Rank) = 0
        or else Chunk_Dims (Rank) > Unsigned_64 (Natural'Last / Elem_Size)
      then
         return;
      end if;
      Row_Len := Natural (Chunk_Dims (Rank)) * Elem_Size;
      if Row_Len = 0 or else Chunk_Bytes mod Row_Len /= 0 then
         return;
      end if;
      Rows := Chunk_Bytes / Row_Len;

      --  Row-major strides in elements (last dimension contiguous).
      Stride (Rank) := 1;
      for D in reverse 1 .. Rank - 1 loop
         Stride (D) := Stride (D + 1) * Dims (D + 1);
      end loop;

      --  Start from the fill value so an edge chunk's out-of-range
      --  region is zero; only valid elements are gathered.
      for B in 1 .. Chunk_Bytes loop
         Tmp (Buffer_Index (B)) := 0;
      end loop;
      Pos := [others => 0];
      for R in 0 .. Rows - 1 loop
         declare
            Valid : Boolean := Origin (Rank) < Dims (Rank);
            Last_Valid : Natural;
            Valid_Bytes : Natural;
         begin
            for D in 1 .. Rank - 1 loop
               if Origin (D) + Pos (D) >= Dims (D) then
                  Valid := False;
               end if;
            end loop;
            if Valid then
               Last_Valid := Natural
                 (Unsigned_64'Min
                    (Chunk_Dims (Rank),
                     Dims (Rank) - Origin (Rank)));
               Valid_Bytes := Last_Valid * Elem_Size;
               Off := Origin (Rank);
               for D in 1 .. Rank - 1 loop
                  Off := Off + (Origin (D) + Pos (D)) * Stride (D);
               end loop;
               if Off > Unsigned_64'Last / Unsigned_64 (Elem_Size) then
                  Error := Bad_Offset;
                  return;
               end if;
               Base := Off * Unsigned_64 (Elem_Size);
               if Base > Unsigned_64'Last
                 - Unsigned_64 (Natural (R) * Row_Len)
                 - Unsigned_64 (Valid_Bytes)
               then
                  Error := Bad_Offset;
                  return;
               end if;
               for B in 0 .. Valid_Bytes - 1 loop
                  Tmp (Buffer_Index (Natural (R) * Row_Len + B + 1)) :=
                    U8_Overlay.To_Pointer
                      (Src + Storage_Offset
                         (Base + Unsigned_64 (B))).all;
               end loop;
            end if;
         end;
         --  Next row: last non-final dimension increments fastest.
         declare
            D : Natural := Rank - 1;
         begin
            while D >= 1 loop
               Pos (D) := Pos (D) + 1;
               if Pos (D) < Chunk_Dims (D) then
                  exit;
               end if;
               Pos (D) := 0;
               D := D - 1;
            end loop;
         end;
      end loop;

      if Filter = Hdf5_Spot.Writer.Filter_None then
         St := Chunk_Bytes;
      else
         Hdf5_Spot.Filters.Compress_Chunk
           (Tmp, Chunk_Bytes, Filt, St,
            Filter = Hdf5_Spot.Writer.Filter_Shuffle
              or else Filter = Hdf5_Spot.Writer.Filter_Shuffle_Deflate,
            Filter = Hdf5_Spot.Writer.Filter_Deflate
              or else Filter = Hdf5_Spot.Writer.Filter_Shuffle_Deflate,
            Elem_Size, Level, E2);
         if E2 /= None then
            Error := E2;
            return;
         end if;
         if St = 0 or else St > Max_Stored_Chunk then
            Error := Bad_Layout;
            return;
         end if;
      end if;
      Stored := St;
      Error := None;
   end Gather_Chunk;

   --  One chunked value: gather each chunk row-major from the
   --  caller's buffer, optionally apply the filter pipeline, and
   --  either measure the stored size (To_File = False) or write it
   --  at the planned address (To_File = True).
   procedure Chunk_Value
     (H           : Handle;
      Src         : System.Address;
      Rank        : Natural;
      Dims        : Dataset.Dim_Array;
      Chunk_Dims  : Dataset.Dim_Array;
      Elem_Size   : Natural;
      Chunk_Count : Natural;
      Chunk_Bytes : Natural;
      Filter      : Hdf5_Spot.Writer.Filter_Kind;
      Level       : Natural;
      Stored      : out Hdf5_Spot.Writer.Chunk_Size_Array;
      Addrs       : Hdf5_Spot.Writer.Chunk_Offset_Array;
      First       : Natural;
      To_File     : Boolean;
      Tmp         : in out Byte_Buffer;
      Filt        : in out Byte_Buffer;
      Error       : out Error_Kind)
   is
      use Hdf5_Spot.Writer;
      Origin : Dataset.Dim_Array := [others => 0];
      E2     : Error_Kind;
      St     : Natural;
   begin
      Error := Bad_Layout;
      if Rank not in 1 .. Dataset.Max_Dims
        or else Elem_Size not in 1 | 2 | 4 | 8
        or else Chunk_Count not in 1 .. Hdf5_Spot.Writer.Max_Write_Chunks
        or else First not in 1 .. Hdf5_Spot.Writer.Max_Write_Chunks
        or else First + Chunk_Count - 1 > Hdf5_Spot.Writer.Max_Write_Chunks
        or else Chunk_Bytes not in 1 .. Max_Read_Chunk
        or else Chunk_Bytes > Tmp'Length
      then
         return;
      end if;
      if Level > 9
        or else (Filter /= Hdf5_Spot.Writer.Filter_None
                 and then Filt'Length < Max_Stored_Chunk)
      then
         return;
      end if;

      for C in 0 .. Chunk_Count - 1 loop
         Gather_Chunk
           (Src, Rank, Dims, Chunk_Dims, Elem_Size, Origin,
            Chunk_Bytes, Filter, Level, Tmp, Filt, St, E2);
         if E2 /= None then
            Error := E2;
            return;
         end if;
         if C + 1 > Hdf5_Spot.Writer.Max_Write_Chunks then
            Error := Bad_Layout;
            return;
         end if;
         Stored (First + C) := St;

         if To_File then
            if Filter = Hdf5_Spot.Writer.Filter_None then
               Stream_File.Write_At
                 (H, Addrs (First + C),
                  Tmp (Tmp'First .. Tmp'First + Chunk_Bytes - 1), E2);
            else
               if Filt'First + Buffer_Index (St) - 1 > Filt'Last then
                  Error := Bad_Layout;
                  return;
               end if;
               Stream_File.Write_At
                 (H, Addrs (First + C),
                  Filt (Filt'First .. Filt'First + St - 1), E2);
            end if;
            if E2 /= None then
               Error := E2;
               return;
            end if;
         end if;

         --  Next chunk: row-major odometer over the chunk grid.
         declare
            D : Natural := Rank;
         begin
            loop
               Origin (D) := Origin (D) + Chunk_Dims (D);
               if Origin (D) < Dims (D) then
                  exit;
               end if;
               Origin (D) := 0;
               exit when D = 1;
               D := D - 1;
            end loop;
         end;
      end loop;
      Error := None;
   end Chunk_Value;

   --  Exact-division chunk geometry, used by the measuring pass
   --  before the planner has run. The planner re-validates.
   function Chunk_Geometry
     (Rank       : Natural;
      Dims       : Dataset.Dim_Array;
      Chunk_Dims : Dataset.Dim_Array;
      Elem_Size  : Natural;
      Count      : out Natural;
      Bytes      : out Natural) return Boolean
   is
      CE : Unsigned_64 := 1;
      NC : Unsigned_64 := 1;
   begin
      Count := 0;
      Bytes := 0;
      if Rank not in 1 .. Dataset.Max_Dims
        or else Elem_Size not in 1 | 2 | 4 | 8
      then
         return False;
      end if;
      for D in 1 .. Rank loop
         declare
            CD : constant Unsigned_64 := Chunk_Dims (D);
            DM : constant Unsigned_64 := Dims (D);
         begin
            if CD = 0 or else DM = 0 or else CD > DM
              or else DM > Unsigned_64'Last - CD + 1
            then
               return False;
            end if;
            if CE > Unsigned_64'Last / CD then
               return False;
            end if;
            CE := CE * CD;
            declare
               G : constant Unsigned_64 := (DM + CD - 1) / CD;
            begin
               if G = 0
                 or else NC > Unsigned_64 (Hdf5_Spot.Writer.Max_Write_Chunks) / G
               then
                  return False;
               end if;
               NC := NC * G;
            end;
         end;
      end loop;
      if CE > Unsigned_64'Last / Unsigned_64 (Elem_Size) then
         return False;
      end if;
      declare
         CB : constant Unsigned_64 := CE * Unsigned_64 (Elem_Size);
      begin
         if CB = 0 or else CB > Unsigned_64 (Max_Read_Chunk)
           or else NC not in 1 .. Unsigned_64 (Hdf5_Spot.Writer.Max_Write_Chunks)
         then
            return False;
         end if;
         Count := Natural (NC);
         Bytes := Natural (CB);
      end;
      return True;
   end Chunk_Geometry;

   --  Streamed chunk payloads and v1 B-tree metadata (v0.18.0).
   --  Leaves are emitted as their 64 entries complete (the previous
   --  leaf waits for the next chunk's stored size, which becomes its
   --  terminator key); parent levels cascade from bounded per-level
   --  boundary windows. Only one node buffer and at most 64 boundary
   --  records per level are live, so the chunk count is not bounded
   --  by an in-memory pool. The caller has already reserved
   --  [Tree_Addr, Tree_Addr + Nodes*Node_Sz) and starts payloads at
   --  Payload_Start; Payload_End is the first byte after the last
   --  chunk.
   procedure Write_Chunked_Streamed
     (H             : Handle;
      Src           : System.Address;
      Rank          : Natural;
      Dims          : Dataset.Dim_Array;
      Chunk_Dims    : Dataset.Dim_Array;
      Elem_Size     : Natural;
      Chunk_Count   : Natural;
      Chunk_Bytes   : Natural;
      Filter        : Hdf5_Spot.Writer.Filter_Kind;
      Level         : Natural;
      Tree_Addr     : File_Offset;
      Nodes         : Natural;
      Payload_Start : File_Offset;
      Payload_End   : out File_Offset;
      Tmp           : in out Byte_Buffer;
      Filt          : in out Byte_Buffer;
      Error         : out Error_Kind)
   is
      use Hdf5_Spot.Writer;
      Node_Sz : constant Natural := Chunk_Btree_Size (Rank);
      Two_K   : constant Natural := 2 * Chunk_Btree_K;

      type Boundary is record
         First_Origin : Dataset.Dim_Array;
         First_Stored : Natural;
         End_Origin   : Dataset.Dim_Array;
         End_Stored   : Natural;
         End_Edge     : Boolean;
         Addr         : File_Offset;
      end record;

      type Boundary_Array is
        array (Positive range 1 .. Two_K) of Boundary;
      type Boundary_Table is
        array (Natural range 0 .. Max_Stream_Levels - 1) of Boundary_Array;

      Blank : constant Boundary :=
        (First_Origin => [others => 0], First_Stored => 0,
         End_Origin => [others => 0], End_Stored => 0,
         End_Edge => False, Addr => 0);

      Counts    : array (0 .. Max_Stream_Levels - 1) of Natural :=
        [others => 0];
      First_Idx : array (0 .. Max_Stream_Levels - 1) of Natural :=
        [others => 0];
      Emitted   : array (0 .. Max_Stream_Levels - 1) of Natural :=
        [others => 0];
      Pending   : Boundary_Table := [others => [others => Blank]];
      Pending_N : array (0 .. Max_Stream_Levels - 1) of Natural :=
        [others => 0];

      Node_Buf  : Byte_Buffer (1 .. Buffer_Index (5_736)) := [others => 0];
      Leaf      : Chunk_Node_Entry_Array (1 .. Two_K) :=
        [others => (Origin => [others => 0], Stored => 0, Addr => 0)];
      Entries   : Chunk_Node_Entry_Array (1 .. Two_K) :=
        [others => (Origin => [others => 0], Stored => 0, Addr => 0)];
      Origin    : Dataset.Dim_Array := [others => 0];
      Last_Orig : Dataset.Dim_Array := [others => 0];
      Leaf_N    : Natural := 0;
      Payload   : File_Offset := Payload_Start;
      St        : Natural := 0;
      E2        : Error_Kind := None;
      Levels    : Natural := 0;

      procedure Add_Pending (Lev : Natural; B : Boundary) is
      begin
         Pending_N (Lev) := Pending_N (Lev) + 1;
         Pending (Lev) (Pending_N (Lev)) := B;
      end Add_Pending;

      procedure Flush_Level (Child_Lev : Natural);

      procedure Flush_Level (Child_Lev : Natural) is
         N          : constant Natural := Pending_N (Child_Lev);
         Parent_Lev : constant Natural := Child_Lev + 1;
         B          : Boundary;
         Idx        : Natural;
         Addr       : File_Offset;
         Left       : File_Offset;
         Right      : File_Offset;
      begin
         if N not in 1 .. Two_K or else Parent_Lev >= Levels then
            E2 := Bad_Layout;
            return;
         end if;
         Idx := First_Idx (Parent_Lev) + Emitted (Parent_Lev);
         Addr := Tree_Addr + Unsigned_64 (Idx - 1) * Unsigned_64 (Node_Sz);
         Left :=
           (if Emitted (Parent_Lev) = 0 then Unsigned_64'Last
            else Addr - File_Offset (Node_Sz));
         Right :=
           (if Idx = First_Idx (Parent_Lev)
                     + Counts (Parent_Lev) - 1
            then Unsigned_64'Last
            else Addr + File_Offset (Node_Sz));
         for J in 1 .. N loop
            Entries (J) :=
              (Origin => Pending (Child_Lev) (J).First_Origin,
               Stored => Pending (Child_Lev) (J).First_Stored,
               Addr   => Pending (Child_Lev) (J).Addr);
         end loop;
         B :=
           (First_Origin => Pending (Child_Lev) (1).First_Origin,
            First_Stored => Pending (Child_Lev) (1).First_Stored,
            End_Origin   => Pending (Child_Lev) (N).End_Origin,
            End_Stored   => Pending (Child_Lev) (N).End_Stored,
            End_Edge     => Pending (Child_Lev) (N).End_Edge,
            Addr         => Addr);
         Encode_Chunk_Node
           (Node_Buf (1 .. Node_Sz), Rank, Parent_Lev, Entries (1 .. N),
            (Origin => B.End_Origin, Stored => B.End_Stored, Addr => 0),
            B.End_Edge, Left, Right, Elem_Size, E2);
         if E2 /= None then
            return;
         end if;
         Stream_File.Write_At
           (H, Addr, Node_Buf (1 .. Node_Sz), E2);
         if E2 /= None then
            return;
         end if;
         Pending_N (Child_Lev) := 0;
         Emitted (Parent_Lev) := Emitted (Parent_Lev) + 1;
         if Counts (Parent_Lev) = 1 then
            return;
         end if;
         Add_Pending (Parent_Lev, B);
         if Pending_N (Parent_Lev) = Two_K
           or else Emitted (Parent_Lev) = Counts (Parent_Lev)
         then
            Flush_Level (Parent_Lev);
         end if;
      end Flush_Level;

      procedure Emit_Leaf
        (N    : Natural;
         Term : Chunk_Node_Entry;
         Edge : Boolean)
      is
         Idx   : constant Natural := Emitted (0) + 1;
         Addr  : constant File_Offset :=
           Tree_Addr + Unsigned_64 (Idx - 1) * Unsigned_64 (Node_Sz);
         Left  : constant File_Offset :=
           (if Idx = 1 then Unsigned_64'Last
            else Addr - File_Offset (Node_Sz));
         Right : constant File_Offset :=
           (if Idx = Counts (0) then Unsigned_64'Last
            else Addr + File_Offset (Node_Sz));
         B     : constant Boundary :=
           (First_Origin => Leaf (1).Origin,
            First_Stored => Leaf (1).Stored,
            End_Origin   => Term.Origin,
            End_Stored   => Term.Stored,
            End_Edge     => Edge,
            Addr         => Addr);
      begin
         if N not in 1 .. Two_K then
            E2 := Bad_Layout;
            return;
         end if;
         Encode_Chunk_Node
           (Node_Buf (1 .. Node_Sz), Rank, 0, Leaf (1 .. N), Term, Edge,
            Left, Right, Elem_Size, E2);
         if E2 /= None then
            return;
         end if;
         Stream_File.Write_At
           (H, Addr, Node_Buf (1 .. Node_Sz), E2);
         if E2 /= None then
            return;
         end if;
         Emitted (0) := Emitted (0) + 1;
         Add_Pending (0, B);
         if Levels > 1
           and then (Pending_N (0) = Two_K
                     or else Emitted (0) = Counts (0))
         then
            Flush_Level (0);
         end if;
      end Emit_Leaf;

   begin
      Payload_End := Payload_Start;
      Error := Bad_Layout;
      if Rank not in 1 .. Dataset.Max_Dims
        or else Chunk_Count not in 1 .. Max_Stream_Chunks
        or else Chunk_Bytes not in 1 .. Max_Read_Chunk
        or else Chunk_Bytes > Tmp'Length
        or else Elem_Size not in 1 | 2 | 4 | 8
        or else Level > 9
        or else (Filter /= Filter_None
                 and then Filt'Length < Max_Stored_Chunk)
        or else Nodes /= Chunk_Tree_Nodes (Chunk_Count)
      then
         return;
      end if;

      Levels := Chunk_Tree_Levels (Chunk_Count);
      if Levels not in 1 .. Max_Stream_Levels
        or else Nodes /= Chunk_Tree_Nodes (Chunk_Count)
      then
         return;
      end if;
      Counts (0) := (Chunk_Count + Two_K - 1) / Two_K;
      for L in 1 .. Levels - 1 loop
         Counts (L) := (Counts (L - 1) + Two_K - 1) / Two_K;
      end loop;
      First_Idx (0) := 1;
      for L in 1 .. Levels - 1 loop
         First_Idx (L) := First_Idx (L - 1) + Counts (L - 1);
      end loop;
      if First_Idx (Levels - 1) + Counts (Levels - 1) - 1 /= Nodes then
         return;
      end if;

      for C in 1 .. Chunk_Count loop
         Gather_Chunk
           (Src, Rank, Dims, Chunk_Dims, Elem_Size, Origin,
            Chunk_Bytes, Filter, Level, Tmp, Filt, St, E2);
         if E2 /= None then
            Error := E2;
            return;
         end if;
         if Filter = Filter_None then
            Stream_File.Write_At
              (H, Payload,
               Tmp (Tmp'First .. Tmp'First + Chunk_Bytes - 1), E2);
         else
            if Filt'First + Buffer_Index (St) - 1 > Filt'Last then
               Error := Bad_Layout;
               return;
            end if;
            Stream_File.Write_At
              (H, Payload,
               Filt (Filt'First .. Filt'First + St - 1), E2);
         end if;
         if E2 /= None then
            Error := E2;
            return;
         end if;

         --  Chunk C+1 starts a new leaf: the completed leaf's
         --  terminator is this chunk's key.
         if C > 1 and then (C - 1) mod Two_K = 0 then
            Emit_Leaf
              (Leaf_N,
               (Origin => Origin, Stored => St, Addr => 0), False);
            if E2 /= None then
               Error := E2;
               return;
            end if;
            Leaf_N := 0;
         end if;

         Leaf_N := Leaf_N + 1;
         Leaf (Leaf_N) :=
           (Origin => Origin, Stored => St, Addr => Payload);
         Last_Orig := Origin;
         if Payload > Unsigned_64'Last - Unsigned_64 (St) then
            Error := Bad_Offset;
            return;
         end if;
         Payload := Payload + File_Offset (St);

         --  Next chunk: row-major odometer over the chunk grid.
         declare
            D : Natural := Rank;
         begin
            loop
               Origin (D) := Origin (D) + Chunk_Dims (D);
               if Origin (D) < Dims (D) then
                  exit;
               end if;
               Origin (D) := 0;
               exit when D = 1;
               D := D - 1;
            end loop;
         end;
      end loop;

      if Leaf_N = 0 then
         Error := Bad_Layout;
         return;
      end if;
      Emit_Leaf
        (Leaf_N,
         (Origin => Last_Orig, Stored => 0, Addr => 0), True);
      if E2 /= None then
         Error := E2;
         return;
      end if;
      if Emitted (0) /= Counts (0)
        or else Emitted (Levels - 1) /= 1
      then
         Error := Bad_Layout;
         return;
      end if;
      Payload_End := Payload;
      Error := None;
   end Write_Chunked_Streamed;

   --  Streamed multi-file writer: headers are encoded after the
   --  payload pass because dataset data addresses depend on the
   --  compressed chunk sizes. Chunk trees live in reserved regions
   --  between Header_End and Meta_End, so the 1 MiB header image no
   --  longer bounds the chunk count.

   --  Emit one planned group: old-style symbol table or a version-2
   --  header with compact/dense links, followed by any dense regions.
   procedure Emit_Group
     (Img    : in out Byte_Buffer;
      Last   : in out Natural;
      G      : Natural;
      Layout : Hdf5_Spot.Writer.Multi_Layout;
      Attrs  : Hdf5_Spot.Writer.Attr_In_Array;
      Error  : out Error_Kind)
   is
      GP : Hdf5_Spot.Writer.Group_Plan renames Layout.Groups (G);
      E  : Error_Kind;
   begin
      Error := Bad_Layout;
      if GP.New_Style then
         Hdf5_Spot.Writer.Encode_Group_Header_New
           (Img, Last, GP.Links, GP.N_Links, GP.N_Attrs, Attrs,
            GP.Attr_Idx,
            GP.Link_Region.Heap_Addr, GP.Link_Region.Btree_Addr,
            GP.Link_Region.Present,
            GP.Attr_Region.Heap_Addr, GP.Attr_Region.Btree_Addr,
            GP.Attr_Region.Present, E);
         if E /= None then
            Error := E;
            return;
         end if;
         if GP.Link_Region.Present then
            Hdf5_Spot.Writer.Encode_Link_Region
              (Img, Last, GP.Links, GP.N_Links,
               GP.Link_Region.Heap_Addr, GP.Link_Region.Block_Addr,
               GP.Link_Region.Btree_Addr, GP.Link_Region.Node_Addr,
               GP.Link_Region.Block_Size, GP.Link_Region.Node_Size, E);
            if E /= None then
               Error := E;
               return;
            end if;
         end if;
         if GP.Attr_Region.Present then
            Hdf5_Spot.Writer.Encode_Attr_Region
              (Img, Last, Attrs, GP.Attr_Idx, GP.N_Attrs,
               GP.Attr_Region.Heap_Addr, GP.Attr_Region.Block_Addr,
               GP.Attr_Region.Btree_Addr, GP.Attr_Region.Node_Addr,
               GP.Attr_Region.Block_Size, GP.Attr_Region.Node_Size, E);
            if E /= None then
               Error := E;
               return;
            end if;
         end if;
      else
         Hdf5_Spot.Writer.Encode_Group_Header_Attrs
           (Img, Last, GP.Btree_Addr, GP.Heap_Addr,
            GP.N_Attrs, Attrs, GP.Attr_Idx, E);
         if E /= None then
            Error := E;
            return;
         end if;
         Hdf5_Spot.Writer.Encode_Btree_1
           (Img, Last, GP.Snod_Addr, GP.Links (GP.N_Links).Heap_Off, E);
         if E /= None then
            Error := E;
            return;
         end if;
         Hdf5_Spot.Writer.Encode_Snod_N
           (Img, Last, GP.Links, GP.N_Links, E);
         if E /= None then
            Error := E;
            return;
         end if;
         Hdf5_Spot.Writer.Encode_Heap_Multi
           (Img, Last, GP.Links, GP.N_Links, GP.Heap_Seg,
            GP.Heap_Seg_Len, E);
         if E /= None then
            Error := E;
            return;
         end if;
      end if;
      Error := None;
   end Emit_Group;

   --  Emit one planned dataset header and its dense attribute region.
   procedure Emit_Dataset
     (Img       : in out Byte_Buffer;
      Last      : in out Natural;
      Spec      : Dataset_Spec;
      Plan      : Hdf5_Spot.Writer.Dataset_Plan;
      Data_Addr : File_Offset;
      Attrs     : Hdf5_Spot.Writer.Attr_In_Array;
      Error     : out Error_Kind)
   is
      E : Error_Kind;
   begin
      Error := Bad_Layout;
      if Plan.New_Style then
         Hdf5_Spot.Writer.Encode_Dataset_Header_V2_Attrs
           (Img, Last, Spec.Rank, Spec.Dims,
            Spec.D_Class, Spec.D_Flags, Spec.D_Size,
            Data_Addr, Plan.Data_Size, Plan.Is_Chunked,
            Plan.Chunk_Dims, Plan.Chunk_Btree_Addr,
            Plan.Chunk_Filter, Plan.Chunk_Level,
            Plan.N_Attrs, Attrs, Plan.Attr_Idx,
            Plan.Attr_Region.Heap_Addr, Plan.Attr_Region.Btree_Addr,
            Plan.Attr_Region.Present, E);
         if E /= None then
            Error := E;
            return;
         end if;
         if Plan.Attr_Region.Present then
            Hdf5_Spot.Writer.Encode_Attr_Region
              (Img, Last, Attrs, Plan.Attr_Idx, Plan.N_Attrs,
               Plan.Attr_Region.Heap_Addr, Plan.Attr_Region.Block_Addr,
               Plan.Attr_Region.Btree_Addr, Plan.Attr_Region.Node_Addr,
               Plan.Attr_Region.Block_Size, Plan.Attr_Region.Node_Size, E);
            if E /= None then
               Error := E;
               return;
            end if;
         end if;
      else
         Hdf5_Spot.Writer.Encode_Dataset_Header_Attrs
           (Img, Last, Spec.Rank, Spec.Dims,
            Spec.D_Class, Spec.D_Flags, Spec.D_Size,
            Data_Addr, Plan.Data_Size, Plan.Is_Chunked,
            Plan.Chunk_Dims, Plan.Chunk_Btree_Addr,
            Plan.Chunk_Filter, Plan.Chunk_Level,
            Plan.N_Attrs, Attrs, Plan.Attr_Idx, E);
         if E /= None then
            Error := E;
            return;
         end if;
      end if;
      Error := None;
   end Emit_Dataset;

   procedure Write_Streamed_Multi
     (File_Path  : String;
      N_Groups   : Natural;
      Groups     : Hdf5_Spot.Writer.Group_In_Array;
      N_Datasets : Natural;
      WDatasets  : Hdf5_Spot.Writer.Dataset_In_Array;
      Specs      : Dataset_Spec_Array;
      N_Attrs    : Natural;
      Attrs      : Hdf5_Spot.Writer.Attr_In_Array;
      Error      : out Error_Kind)
   is
      use Hdf5_Spot.Writer;
      use System.Storage_Elements;
      Layout  : Multi_Layout;
      Img     : Byte_Buffer (1 .. Buffer_Index (Max_Write_Meta));
      Tmp     : Byte_Buffer (1 .. Buffer_Index (Max_Read_Chunk));
      Filt    : Byte_Buffer (1 .. Buffer_Index (Max_Stored_Chunk));
      Last    : Natural := 0;
      H       : Stream_File.Handle := Stream_File.Handle'First;
      E       : Error_Kind;
      Cur     : File_Offset;
      Data_Addrs : Hdf5_Spot.Writer.Chunk_Offset_Array := [others => 0];
      Spec_Idx : array (Positive range 1 .. Max_Write_Datasets)
        of Natural := [others => 0];
   begin
      Plan_Multi_File_Streamed
        (N_Groups, Groups, N_Datasets, WDatasets, N_Attrs, Attrs,
         Layout, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if Layout.Header_End = 0
        or else Layout.Header_End > File_Offset (Max_Write_Meta)
        or else Layout.Meta_End /= Layout.Payload_Start
      then
         Error := Unsupported;
         return;
      end if;

      --  Map sorted layout rows back to the caller's input rows.
      for D in 1 .. Layout.N_Datasets loop
         for S in 1 .. N_Datasets loop
            if WDatasets (S).Path_Len = Layout.Datasets (D).Path_Len then
               declare
                  Same : Boolean := True;
               begin
                  for B in 1 .. Max_Write_Path loop
                     exit when B > WDatasets (S).Path_Len;
                     if WDatasets (S).Path (B) /= Layout.Datasets (D).Path (B)
                     then
                        Same := False;
                     end if;
                  end loop;
                  if Same then
                     Spec_Idx (D) := S;
                  end if;
               end;
            end if;
         end loop;
         if Spec_Idx (D) = 0 then
            Error := Bad_Layout;
            return;
         end if;
      end loop;

      Stream_File.Create_Write (File_Path, H, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Cur := Layout.Payload_Start;

      for D in 1 .. Layout.N_Datasets loop
         declare
            S : constant Natural := Spec_Idx (D);
            Sent : Unsigned_64 := 0;
         begin
            if S not in 1 .. N_Datasets then
               Stream_File.Close (H);
               Error := Bad_Layout;
               return;
            end if;
            Data_Addrs (D) := Cur;
            if Layout.Datasets (D).Is_Chunked then
               Write_Chunked_Streamed
                 (H, Specs (S).Data_Addr,
                  Layout.Datasets (D).Rank, Specs (S).Dims,
                  Layout.Datasets (D).Chunk_Dims,
                  Layout.Datasets (D).Elem_Size,
                  Layout.Datasets (D).Chunk_Count,
                  Layout.Datasets (D).Chunk_Bytes,
                  Layout.Datasets (D).Chunk_Filter,
                  Layout.Datasets (D).Chunk_Level,
                  Layout.Datasets (D).Chunk_Tree_Addr,
                  Layout.Datasets (D).Chunk_Tree_Nodes,
                  Cur, Cur, Tmp, Filt, E);
               if E /= None then
                  Stream_File.Close (H);
                  Error := E;
                  return;
               end if;
            else
               if Specs (S).Data_Len /= Layout.Datasets (D).Data_Size then
                  Stream_File.Close (H);
                  Error := Bad_Layout;
                  return;
               end if;
               while Sent < Specs (S).Data_Len loop
                  declare
                     Want : constant Unsigned_64 :=
                       Unsigned_64'Min
                         (Specs (S).Data_Len - Sent,
                          Unsigned_64 (Max_Read_Chunk));
                     Got : constant Natural := Natural (Want);
                  begin
                     for I in 1 .. Got loop
                        Tmp (Buffer_Index (I)) :=
                          U8_Overlay.To_Pointer
                            (Specs (S).Data_Addr
                             + Storage_Offset (Sent)
                             + Storage_Offset (I - 1)).all;
                     end loop;
                     Stream_File.Write_At
                       (H, Cur + Sent,
                        Tmp (Tmp'First .. Tmp'First + Got - 1), E);
                     if E /= None then
                        Stream_File.Close (H);
                        Error := E;
                        return;
                     end if;
                     Sent := Sent + Want;
                  end;
               end loop;
               if Cur > Unsigned_64'Last - Specs (S).Data_Len then
                  Stream_File.Close (H);
                  Error := Bad_Offset;
                  return;
               end if;
               Cur := Cur + Specs (S).Data_Len;
            end if;
         end;
      end loop;

      --  Headers last: only now are payload addresses final.
      Encode_Superblock
        (Img, Last, Cur, Layout.Groups (1).Header_Addr, E);
      if E /= None then
         Stream_File.Close (H);
         Error := E;
         return;
      end if;
      for G in 1 .. Layout.N_Groups loop
         Emit_Group (Img, Last, G, Layout, Attrs, E);
         if E /= None then
            Stream_File.Close (H);
            Error := E;
            return;
         end if;
      end loop;
      for D in 1 .. Layout.N_Datasets loop
         declare
            S : constant Natural := Spec_Idx (D);
         begin
            Emit_Dataset
              (Img, Last, Specs (S), Layout.Datasets (D), Data_Addrs (D),
               Attrs, E);
            if E /= None then
               Stream_File.Close (H);
               Error := E;
               return;
            end if;
         end;
      end loop;
      if File_Offset (Last) /= Layout.Header_End then
         Stream_File.Close (H);
         Error := Bad_Layout;
         return;
      end if;
      Stream_File.Write_At
        (H, 0, Img (Img'First .. Img'First + Last - 1), E);
      if E /= None then
         Stream_File.Close (H);
         Error := E;
         return;
      end if;
      Stream_File.Close (H);
      Error := None;
   end Write_Streamed_Multi;

   procedure Create_Multi_File
     (File_Path  : String;
      N_Groups   : Natural;
      Groups     : Group_Name_Array;
      N_Datasets : Natural;
      Datasets   : Dataset_Spec_Array;
      N_Attrs    : Natural;
      Attrs      : Attr_Spec_Array;
      Error      : out Error_Kind)
   is
      use Hdf5_Spot.Writer;
      use System.Storage_Elements;
      use type System.Address;
      WGroups : Group_In_Array;
      WDatasets : Dataset_In_Array;
      WAttrs  : Attr_In_Array;
      Layout  : Multi_Layout;
      Img     : Byte_Buffer (1 .. Buffer_Index (Max_Write_Meta));
      Last    : Natural := 0;
      H       : Stream_File.Handle := Stream_File.Handle'First;
      E       : Error_Kind;
      Tmp     : Byte_Buffer (1 .. Buffer_Index (Max_Read_Chunk));
      Filt    : Byte_Buffer (1 .. Buffer_Index (Max_Stored_Chunk));
      Stored  : Hdf5_Spot.Writer.Chunk_Size_Array := [others => 0];
      Chunk_First : Hdf5_Spot.Writer.Chunk_First_Array := [others => 0];
      No_Addr : constant Hdf5_Spot.Writer.Chunk_Offset_Array :=
        [others => 0];
      Next_Chunk : Natural := 1;
   begin
      Error := Bad_Layout;
      if File_Path'Length = 0 then
         return;
      end if;
      if N_Groups > Max_Write_Groups
        or else N_Datasets > Max_Write_Datasets
        or else N_Attrs > Max_Write_Attrs
      then
         Error := Unsupported;
         return;
      end if;
      if N_Groups = 0 and then N_Datasets = 0 then
         return;
      end if;
      for I in 1 .. Max_Write_Groups loop
         WGroups (I) := (Len => 0, Text => [others => 0]);
         exit when I > N_Groups;
         if Groups (I).Len = 0 or else Groups (I).Len > 256 then
            return;
         end if;
         WGroups (I).Len := Groups (I).Len;
         for B in 1 .. 256 loop
            exit when B > Groups (I).Len;
            if Groups (I).Text (B) = Character'Val (0) then
               return;
            end if;
            WGroups (I).Text (B) :=
              Unsigned_8 (Character'Pos (Groups (I).Text (B)));
         end loop;
      end loop;
      for I in 1 .. Max_Write_Datasets loop
         WDatasets (I) :=
           (Path_Len => 0, Path => [others => 0],
            Rank => 0, Dims => [others => 0],
            D_Class => 16#FF#, D_Flags => 0, D_Size => 0,
            Data_Len => 0, Chunk_Rank => 0,
            Chunk_Dims => [others => 0],
            Chunk_Filter => Filter_None, Chunk_Level => 0);
         exit when I > N_Datasets;
         if Datasets (I).Path_Len = 0
           or else Datasets (I).Path_Len > 256
         then
            return;
         end if;
         if Datasets (I).Rank not in 1 .. Dataset.Max_Dims then
            return;
         end if;
         if Datasets (I).Data_Len = 0 then
            return;
         end if;
         if Datasets (I).Data_Addr = System.Null_Address then
            Error := Bad_Handle;
            return;
         end if;
         WDatasets (I).Path_Len := Datasets (I).Path_Len;
         for B in 1 .. 256 loop
            exit when B > Datasets (I).Path_Len;
            if Datasets (I).Path (B) = Character'Val (0) then
               Error := Bad_Layout;
               return;
            end if;
            WDatasets (I).Path (B) :=
              Unsigned_8 (Character'Pos (Datasets (I).Path (B)));
         end loop;
         WDatasets (I).Rank := Datasets (I).Rank;
         WDatasets (I).Dims := Datasets (I).Dims;
         WDatasets (I).D_Class := Datasets (I).D_Class;
         WDatasets (I).D_Flags := Datasets (I).D_Flags;
         WDatasets (I).D_Size := Datasets (I).D_Size;
         WDatasets (I).Data_Len := Datasets (I).Data_Len;
         if Datasets (I).Chunk_Rank > Dataset.Max_Dims then
            Error := Bad_Layout;
            return;
         end if;
         WDatasets (I).Chunk_Rank := Datasets (I).Chunk_Rank;
         WDatasets (I).Chunk_Dims := Datasets (I).Chunk_Dims;
         if Datasets (I).Chunk_Level > 9 then
            Error := Bad_Layout;
            return;
         end if;
         WDatasets (I).Chunk_Filter := Datasets (I).Chunk_Filter;
         WDatasets (I).Chunk_Level := Datasets (I).Chunk_Level;
      end loop;

      for A in 1 .. Max_Write_Attrs loop
         WAttrs (A) :=
           (Target_Len => 0, Target => [others => 0],
            Name_Len => 0, Name => [others => 0],
            D_Class => 16#FF#, D_Flags => 0, D_Size => 0,
            Data_Len => 0, Data => [others => 0]);
         exit when A > N_Attrs;
         if Attrs (A).Target_Len > 256
           or else Attrs (A).Name_Len not in 1 .. 255
           or else Attrs (A).D_Size not in 1 .. Max_Write_Attr_Data
         then
            return;
         end if;
         WAttrs (A).Target_Len := Attrs (A).Target_Len;
         for B in 1 .. 256 loop
            exit when B > Attrs (A).Target_Len;
            if Attrs (A).Target (B) = Character'Val (0) then
               return;
            end if;
            WAttrs (A).Target (B) :=
              Unsigned_8 (Character'Pos (Attrs (A).Target (B)));
         end loop;
         WAttrs (A).Name_Len := Attrs (A).Name_Len;
         for B in 1 .. 256 loop
            exit when B > Attrs (A).Name_Len;
            if Attrs (A).Name (B) = Character'Val (0) then
               return;
            end if;
            WAttrs (A).Name (B) :=
              Unsigned_8 (Character'Pos (Attrs (A).Name (B)));
         end loop;
         WAttrs (A).D_Class := Attrs (A).D_Class;
         WAttrs (A).D_Flags := Attrs (A).D_Flags;
         WAttrs (A).D_Size := Attrs (A).D_Size;
         WAttrs (A).Data_Len := Attrs (A).D_Size;
         for B in 1 .. Attrs (A).D_Size loop
            WAttrs (A).Data (Buffer_Index (B)) :=
              Attrs (A).Data (Buffer_Index (B));
         end loop;
      end loop;

      --  Any chunked request takes the streamed path: chunk trees are
      --  written into reserved regions and are not bounded by the
      --  1 MiB header image or the legacy 5,000-chunk pool.
      declare
         Any_Chunked : Boolean := False;
      begin
         for D in 1 .. N_Datasets loop
            if WDatasets (D).Chunk_Rank /= 0 then
               Any_Chunked := True;
            end if;
         end loop;
         if Any_Chunked then
            Write_Streamed_Multi
              (File_Path, N_Groups, WGroups, N_Datasets, WDatasets,
               Datasets, N_Attrs, WAttrs, Error);
            return;
         end if;
      end;

      --  Assign each chunked dataset a slice of the global chunk pool,
      --  then measure filtered chunks: B-tree keys carry stored sizes,
      --  so the layout needs them in advance. Values are gathered from
      --  the caller buffer twice (measure, write); compression is
      --  deterministic for the same level.
      for D in 1 .. Max_Write_Datasets loop
         exit when D > N_Datasets;
         if Datasets (D).Chunk_Rank /= 0 then
            declare
               Cnt : Natural;
               CB  : Natural;
            begin
               if not Chunk_Geometry
                 (Datasets (D).Rank, Datasets (D).Dims,
                  Datasets (D).Chunk_Dims, Datasets (D).D_Size,
                  Cnt, CB)
               then
                  Error := Bad_Layout;
                  return;
               end if;
               if Next_Chunk + Cnt - 1 > Hdf5_Spot.Writer.Max_Write_Chunks
               then
                  Error := Unsupported;
                  return;
               end if;
               Chunk_First (D) := Next_Chunk;
               Next_Chunk := Next_Chunk + Cnt;
               if Datasets (D).Chunk_Filter /= Filter_None then
                  Chunk_Value
                    (H, Datasets (D).Data_Addr, Datasets (D).Rank,
                     Datasets (D).Dims, Datasets (D).Chunk_Dims,
                     Datasets (D).D_Size, Cnt, CB,
                     Datasets (D).Chunk_Filter, Datasets (D).Chunk_Level,
                     Stored, No_Addr, Chunk_First (D), False, Tmp, Filt, E);
                  if E /= None then
                     Error := E;
                     return;
                  end if;
               end if;
            end;
         end if;
      end loop;

      Plan_Multi_File
        (N_Groups, WGroups, N_Datasets, WDatasets,
         N_Attrs, WAttrs, Stored, Chunk_First, Layout, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if Layout.Meta_End = 0
        or else Layout.Meta_End > File_Offset (Max_Write_Meta)
      then
         Error := Unsupported;
         return;
      end if;

      Encode_Superblock (Img, Last, Layout.Eof_At,
        Layout.Groups (1).Header_Addr, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if File_Offset (Last) /= Layout.Groups (1).Header_Addr then
         Error := Bad_Layout;
         return;
      end if;
      for G in 1 .. Max_Write_Groups loop
         exit when G > Layout.N_Groups;
         Emit_Group (Img, Last, G, Layout, WAttrs, E);
         if E /= None then
            Error := E;
            return;
         end if;
         if G < Layout.N_Groups then
            if File_Offset (Last)
              /= Layout.Groups (G + 1).Header_Addr
            then
               Error := Bad_Layout;
               return;
            end if;
         elsif Layout.N_Datasets > 0 then
            if File_Offset (Last)
              /= Layout.Datasets (1).Header_Addr
            then
               Error := Bad_Layout;
               return;
            end if;
         else
            if File_Offset (Last) /= Layout.Meta_End then
               Error := Bad_Layout;
               return;
            end if;
         end if;
      end loop;
      for D in 1 .. Max_Write_Datasets loop
         exit when D > Layout.N_Datasets;
         declare
            Found : Natural := 0;
         begin
            for S in 1 .. Max_Write_Datasets loop
               exit when S > N_Datasets;
               if Datasets (S).Path_Len
                 = Layout.Datasets (D).Path_Len
               then
                  declare
                     Same : Boolean := True;
                  begin
                     for B in 1 .. 256 loop
                        exit when B > Datasets (S).Path_Len;
                        if Unsigned_8 (Character'Pos
                          (Datasets (S).Path (B)))
                          /= Layout.Datasets (D).Path (B)
                        then
                           Same := False;
                        end if;
                     end loop;
                     if Same then
                        Found := S;
                     end if;
                  end;
               end if;
            end loop;
            if Found = 0 then
               Error := Bad_Layout;
               return;
            end if;
            Emit_Dataset
              (Img, Last, Datasets (Found), Layout.Datasets (D),
               Layout.Datasets (D).Data_Addr, WAttrs, E);
            if E /= None then
               Error := E;
               return;
            end if;
            if D < Layout.N_Datasets then
               if File_Offset (Last)
                 /= Layout.Datasets (D + 1).Header_Addr
               then
                  Error := Bad_Layout;
                  return;
               end if;
            end if;
         end;
      end loop;

      --  One chunk B-tree leaf per chunked dataset, after every
      --  dataset header and before the payloads.
      for D in 1 .. Layout.N_Datasets loop
         if Layout.Datasets (D).Is_Chunked then
            if File_Offset (Last)
              /= Layout.Datasets (D).Chunk_Tree_Addr
            then
               Error := Bad_Layout;
               return;
            end if;
            Encode_Chunk_Tree
              (Img, Last,
               Layout.Datasets (D).Rank,
               Layout.Datasets (D).Dims,
               Layout.Datasets (D).Chunk_Dims,
               Layout.Datasets (D).Chunk_Count,
               Layout.Chunk_Stored,
               Layout.Chunk_Addr,
               Layout.Datasets (D).Chunk_First,
               Layout.Datasets (D).Chunk_Tree_Addr,
               Layout.Datasets (D).Chunk_Tree_Nodes,
               Layout.Datasets (D).Elem_Size,
               E);
            if E /= None then
               Error := E;
               return;
            end if;
         end if;
      end loop;
      if File_Offset (Last) /= Layout.Meta_End then
         Error := Bad_Layout;
         return;
      end if;

      Stream_File.Create_Write (File_Path, H, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Stream_File.Write_At
        (H, 0,
         Img (Img'First .. Img'First + Natural (Layout.Meta_End) - 1),
         E);
      if E /= None then
         Stream_File.Close (H);
         Error := E;
         return;
      end if;
      for D in 1 .. Max_Write_Datasets loop
         exit when D > Layout.N_Datasets;
         declare
            Found : Natural := 0;
            Sent  : Unsigned_64 := 0;
         begin
            for S in 1 .. Max_Write_Datasets loop
               exit when S > N_Datasets;
               if Datasets (S).Path_Len
                 = Layout.Datasets (D).Path_Len
               then
                  declare
                     Same : Boolean := True;
                  begin
                     for B in 1 .. 256 loop
                        exit when B > Datasets (S).Path_Len;
                        if Unsigned_8 (Character'Pos
                          (Datasets (S).Path (B)))
                          /= Layout.Datasets (D).Path (B)
                        then
                           Same := False;
                        end if;
                     end loop;
                     if Same then
                        Found := S;
                     end if;
                  end;
               end if;
            end loop;
            if Found = 0 then
               Stream_File.Close (H);
               Error := Bad_Layout;
               return;
            end if;
            if Datasets (Found).Data_Len
              /= Layout.Datasets (D).Data_Size
            then
               Stream_File.Close (H);
               Error := Bad_Layout;
               return;
            end if;
            if Layout.Datasets (D).Is_Chunked then
               Chunk_Value
                 (H, Datasets (Found).Data_Addr,
                  Datasets (Found).Rank, Datasets (Found).Dims,
                  Datasets (Found).Chunk_Dims, Datasets (Found).D_Size,
                  Layout.Datasets (D).Chunk_Count,
                  Layout.Datasets (D).Chunk_Bytes,
                  Layout.Datasets (D).Chunk_Filter,
                  Layout.Datasets (D).Chunk_Level,
                  Stored, Layout.Chunk_Addr,
                  Layout.Datasets (D).Chunk_First, True,
                  Tmp, Filt, E);
               if E /= None then
                  Stream_File.Close (H);
                  Error := E;
                  return;
               end if;
            else
               while Sent < Datasets (Found).Data_Len loop
                  declare
                     Want : constant Unsigned_64 :=
                       Unsigned_64'Min
                         (Datasets (Found).Data_Len - Sent,
                          Unsigned_64 (Max_Read_Chunk));
                     Got : constant Natural := Natural (Want);
                  begin
                     for I in 1 .. Got loop
                        Tmp (Buffer_Index (I)) :=
                          U8_Overlay.To_Pointer
                            (Datasets (Found).Data_Addr
                             + Storage_Offset (Sent)
                             + Storage_Offset (I - 1)).all;
                     end loop;
                     Stream_File.Write_At
                       (H, Layout.Datasets (D).Data_Addr + Sent,
                        Tmp (Tmp'First .. Tmp'First + Got - 1), E);
                     if E /= None then
                        Stream_File.Close (H);
                        Error := E;
                        return;
                     end if;
                     Sent := Sent + Want;
                  end;
               end loop;
            end if;
         end;
      end loop;
      Stream_File.Close (H);
      Error := None;
   end Create_Multi_File;


   procedure Create_Dataset_File_From
     (Path    : String;
      Name    : String;
      Rank    : Natural;
      Dims    : Dataset.Dim_Array;
      D_Class : Unsigned_8;
      D_Flags : Unsigned_8;
      D_Size  : Natural;
      Data    : System.Address;
      Len     : Unsigned_64;
      Error   : out Error_Kind)
   is
      use Hdf5_Spot.Writer;
      use System.Storage_Elements;
      Layout : File_Layout;
      Img    : Byte_Buffer (1 .. Buffer_Index (4096));
      Tmp    : Byte_Buffer (1 .. Buffer_Index (Max_Read_Chunk));
      Last   : Natural := 0;
      H      : Stream_File.Handle;
      E      : Error_Kind;
      Sent   : Unsigned_64 := 0;
   begin
      Error := Bad_Layout;

      if Name'Length = 0 or else Name'Length > 256 then
         return;
      end if;
      for I in 1 .. Name'Length loop
         if Name (Name'First + (I - 1)) = '/' then
            Error := Unsupported;
            return;
         end if;
      end loop;

      Plan_Dataset_File
        (Name'Length, Rank, Dims, D_Class, D_Flags, D_Size,
         Len, Layout, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if Layout.Meta_End > 4096 then
         Error := Unsupported;
         return;
      end if;

      --  One contiguous metadata image: superblock, group header,
      --  B-tree, SNOD, heap, dataset header. Sizes match the plan
      --  by construction; the checks below turn any drift into an
      --  error instead of a corrupt file.
      Encode_Superblock (Img, Last, Layout.Eof_At, Layout.Root_Addr, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if File_Offset (Last) /= Layout.Root_Addr then
         Error := Bad_Layout;
         return;
      end if;
      Encode_Group_Header
        (Img, Last, Layout.Btree_Addr, Layout.Heap_Addr, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if File_Offset (Last) /= Layout.Btree_Addr then
         Error := Bad_Layout;
         return;
      end if;
      Encode_Btree_1 (Img, Last, Layout.Snod_Addr, 8, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if File_Offset (Last) /= Layout.Snod_Addr then
         Error := Bad_Layout;
         return;
      end if;
      Encode_Snod_1 (Img, Last, 8, Layout.Dset_Addr, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if File_Offset (Last) /= Layout.Heap_Addr then
         Error := Bad_Layout;
         return;
      end if;
      Encode_Heap (Img, Last, Name, Layout.Heap_Seg, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if File_Offset (Last) /= Layout.Dset_Addr then
         Error := Bad_Layout;
         return;
      end if;
      Encode_Dataset_Header
        (Img, Last, Rank, Dims, D_Class, D_Flags, D_Size,
         Layout.Data_Addr, Layout.Data_Size, E);
      if E /= None then
         Error := E;
         return;
      end if;
      if File_Offset (Last) /= Layout.Data_Addr then
         Error := Bad_Layout;
         return;
      end if;

      Stream_File.Create_Write (Path, H, E);
      if E /= None then
         Error := E;
         return;
      end if;
      Stream_File.Write_At
        (H, 0, Img (Img'First .. Img'First + Natural (Layout.Meta_End) - 1), E);
      if E /= None then
         Stream_File.Close (H);
         Error := E;
         return;
      end if;
      while Sent < Len loop
         declare
            Want : constant Unsigned_64 :=
              Unsigned_64'Min (Len - Sent,
                 Unsigned_64 (Max_Read_Chunk));
            Got : constant Natural := Natural (Want);
         begin
            for I in 1 .. Got loop
               Tmp (Buffer_Index (I)) :=
                 U8_Overlay.To_Pointer
                   (Data + Storage_Offset (Sent)
                    + Storage_Offset (I - 1)).all;
            end loop;
            Stream_File.Write_At
              (H, Layout.Data_Addr + Sent,
               Tmp (Tmp'First .. Tmp'First + Got - 1), E);
            if E /= None then
               Stream_File.Close (H);
               Error := E;
               return;
            end if;
            Sent := Sent + Want;
         end;
      end loop;
      Stream_File.Close (H);
      Error := None;
   end Create_Dataset_File_From;

   procedure Create_Dataset_File
     (Path    : String;
      Name    : String;
      Rank    : Natural;
      Dims    : Dataset.Dim_Array;
      D_Class : Unsigned_8;
      D_Flags : Unsigned_8;
      D_Size  : Natural;
      Data    : Byte_Buffer;
      Error   : out Error_Kind)
   is
   begin
      Create_Dataset_File_From
        (Path, Name, Rank, Dims, D_Class, D_Flags, D_Size,
         Data'Address, Unsigned_64 (Data'Length), Error);
   end Create_Dataset_File;

end Hdf5_Spot.Groups;
