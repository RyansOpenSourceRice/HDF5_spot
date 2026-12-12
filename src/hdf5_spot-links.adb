--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0

pragma SPARK_Mode (On);

package body Hdf5_Spot.Links is

   function Undefined_Offset (S_Off : Natural) return Unsigned_64 is
     (case S_Off is
         when 2 => 16#FFFF#,
         when 4 => 16#FFFF_FFFF#,
         when others => Unsigned_64'Last)
   with Inline;

   procedure List_Compact
     (Buf     : Byte_Buffer;
      Hdr_Pos : Buffer_Index;
      S_Off   : Natural;
      S_Len   : Natural;
      Links   : out Link_Array;
      Count   : out Natural;
      Error   : out Error_Kind)
   is
      Msg_Count : Unsigned_16;
      Hdr_Size  : Unsigned_32;
      Total     : Natural;
      Hdr_End   : Buffer_Index;
      P         : Buffer_Index;
      M_Type    : Unsigned_16;
      M_Size    : Unsigned_16;
      Body_At   : Buffer_Index;
      Seen_Info : Boolean := False;
      Undefined : constant Unsigned_64 := Undefined_Offset (S_Off);
      N         : Natural := 0;
      pragma Unreferenced (S_Len);
   begin
      for L in Links'Range loop
         Links (L) :=
           (Len => 0, Name => [others => ' '], Target => 0);
      end loop;
      Count := 0;
      Error := Bad_Version;

      if Buf (Hdr_Pos) /= 1 then
         return;
      end if;
      Msg_Count := Get_U16_LE (Buf, Hdr_Pos + 2);
      Hdr_Size := Get_U32_LE (Buf, Hdr_Pos + 8);
      Error := Unsupported;
      if Msg_Count = 0 or else Msg_Count > 64 then
         return;
      end if;
      if Hdr_Size > Unsigned_32 (Buf'Length - 16) then
         return;
      end if;
      Total := 16 + Natural (Hdr_Size);
      if Total > Natural (Buf'Last) - Natural (Hdr_Pos) + 1 then
         Error := Truncated;
         return;
      end if;
      Hdr_End := Hdr_Pos + Buffer_Index (Total);

      P := Hdr_Pos + 16;
      for M in 1 .. 64 loop
         pragma Loop_Invariant (P >= Hdr_Pos + 16);
         pragma Loop_Invariant (P <= Hdr_End + 7);
         pragma Loop_Invariant (N <= Max_Links);
         exit when M > Natural (Msg_Count);
         if P + 8 > Hdr_End then
            Error := Truncated;
            return;
         end if;
         M_Type := Get_U16_LE (Buf, P);
         M_Size := Get_U16_LE (Buf, P + 2);
         if M_Type = Msg_Continuation then
            Error := Unsupported;
            return;
         end if;
         if Natural (M_Size) > Buf'Length then
            Error := Unsupported;
            return;
         end if;
         if P + 8 + Natural (M_Size) > Hdr_End then
            Error := Truncated;
            return;
         end if;
         Body_At := P + 8;

         if M_Type = Msg_Link_Info then
            --  ver(1) flags(1) [max creation index(8)] then
            --  fractal heap address, name-index address, and an
            --  optional creation-order index address.
            if M_Size < 2 then
               Error := Bad_Layout;
               return;
            end if;
            if Body_At >= Hdr_End or else Body_At > Buf'Last then
               Error := Truncated;
               return;
            end if;
            if Buf (Body_At) /= 0 then
               Error := Bad_Version;
               return;
            end if;
            declare
               F     : constant Unsigned_8 := Buf (Body_At + 1);
               Base  : Natural := Natural (Body_At) + 2;
               Heap_At : Buffer_Index;
            begin
               if (F and 16#01#) /= 0 then
                  Base := Base + 8;
               end if;
               --  Heap + name index are two offset-sized fields.
               if Base >= Natural (Hdr_End) then
                  Error := Bad_Layout;
                  return;
               end if;
               declare
                  Need : constant Natural :=
                    (if (F and 16#01#) /= 0 then 8 else 0)
                    + 2 * S_Off;
               begin
                  if Natural (M_Size) < 2 + Need then
                     Error := Bad_Layout;
                     return;
                  end if;
               end;
               Heap_At := Buffer_Index (Base);
               declare
                  Heap : constant Unsigned_64 :=
                    Get_Offset_LE (Buf, Heap_At, S_Off);
                  Name_Idx : constant Unsigned_64 :=
                    Get_Offset_LE
                      (Buf, Heap_At + Buffer_Index (S_Off), S_Off);
               begin
                  if Heap /= Undefined or else Name_Idx /= Undefined then
                     --  Dense link storage (fractal heap + v2 B-tree).
                     Error := Unsupported;
                     return;
                  end if;
               end;
               Seen_Info := True;
            end;
         elsif M_Type = Msg_Link then
            declare
               Ver   : Unsigned_8;
               F     : Unsigned_8;
               Base  : Natural := Natural (Body_At) + 2;
               Width : Natural;
               NLen  : Unsigned_64;
               Target : Unsigned_64;
               Charset : Unsigned_8;
               Kind  : Unsigned_8;
            begin
               if M_Size < 2 then
                  Error := Bad_Layout;
                  return;
               end if;
               if Body_At >= Hdr_End or else Body_At > Buf'Last then
                  Error := Truncated;
                  return;
               end if;
               Ver := Buf (Body_At);
               if Ver /= 1 then
                  Error := Bad_Version;
                  return;
               end if;
               F := Buf (Body_At + 1);
               Width := (case F and 3 is
                            when 0 => 1,
                            when 1 => 2,
                            when 2 => 4,
                            when others => 8);
               --  Creation order (8 bytes) precedes the type byte.
               if (F and 16#04#) /= 0 then
                  Base := Base + 8;
               end if;
               if (F and 16#08#) /= 0 then
                  if Base >= Natural (Hdr_End) then
                     Error := Bad_Layout;
                     return;
                  end if;
                  Kind := Buf (Buffer_Index (Base));
                  Base := Base + 1;
                  if Kind /= 0 then
                     --  Soft, external, or user-defined link.
                     Error := Unsupported;
                     return;
                  end if;
               end if;
               if (F and 16#10#) /= 0 then
                  if Base >= Natural (Hdr_End) then
                     Error := Bad_Layout;
                     return;
                  end if;
                  Charset := Buf (Buffer_Index (Base));
                  pragma Unreferenced (Charset);
                  Base := Base + 1;
               end if;
               if Base >= Natural (Hdr_End) then
                  Error := Bad_Layout;
                  return;
               end if;
               --  Name length + name + target must fit the message.
               if Natural (M_Size) < Base - Natural (Body_At) + Width then
                  Error := Bad_Layout;
                  return;
               end if;
               NLen := Get_Offset_LE
                 (Buf, Buffer_Index (Base), Width);
               Base := Base + Width;
               if NLen = 0 or else NLen > Unsigned_64 (Max_Link_Name) then
                  Error := Unsupported;
                  return;
               end if;
               if Natural (M_Size)
                 < Base - Natural (Body_At) + Natural (NLen) + S_Off
               then
                  Error := Bad_Layout;
                  return;
               end if;
               if Base + Natural (NLen) > Natural (Hdr_End) then
                  Error := Bad_Layout;
                  return;
               end if;
               if N = Max_Links then
                  Error := Unsupported;
                  return;
               end if;
               N := N + 1;
               Links (N).Len := Natural (NLen);
               for C in 1 .. Natural (NLen) loop
                  Links (N).Name (C) :=
                    Character'Val (Buf (Buffer_Index (Base + C - 1)));
               end loop;
               declare
                  Target_At : constant Buffer_Index :=
                    Buffer_Index (Base + Natural (NLen));
               begin
                  Target := Get_Offset_LE (Buf, Target_At, S_Off);
               end;
               if Target = Undefined then
                  Error := Unsupported;
                  return;
               end if;
               Links (N).Target := Target;
            end;
         end if;

         declare
            Adv : constant Integer :=
              8 + Integer (M_Size) + ((-(Integer (M_Size))) mod 8);
         begin
            P := P + Buffer_Index (Adv);
         end;
      end loop;

      if not Seen_Info then
         --  A v2 group must advertise compact storage; without Link
         --  Info we cannot rule out dense links.
         Error := Unsupported;
         return;
      end if;
      Count := N;
      Error := None;
   end List_Compact;

   procedure Parse_Link_Body
     (Buf       : Byte_Buffer;
      Body_Pos  : Buffer_Index;
      Body_Size : Natural;
      S_Off     : Natural;
      Name      : out String;
      Len       : out Natural;
      Target    : out File_Offset;
      Error     : out Error_Kind)
   is
      Ver    : Unsigned_8;
      F      : Unsigned_8;
      Base   : Natural;
      Width  : Natural;
      NLen   : Unsigned_64;
      Kind   : Unsigned_8;
   begin
      for I in Name'Range loop
         Name (I) := ' ';
      end loop;
      Len := 0;
      Target := 0;
      Error := Bad_Layout;

      if Body_Size < 2 then
         return;
      end if;
      Ver := Buf (Body_Pos);
      if Ver /= 1 then
         Error := Bad_Version;
         return;
      end if;
      F := Buf (Body_Pos + 1);
      Width := (case F and 3 is
                   when 0 => 1,
                   when 1 => 2,
                   when 2 => 4,
                   when others => 8);
      Base := Natural (Body_Pos) + 2;

      --  Creation order (8 bytes) precedes the type byte.
      if (F and 16#04#) /= 0 then
         Base := Base + 8;
      end if;
      if (F and 16#08#) /= 0 then
         if Natural (Body_Pos) + Body_Size <= Base then
            Error := Bad_Layout;
            return;
         end if;
         Kind := Buf (Buffer_Index (Base));
         Base := Base + 1;
         if Kind /= 0 then
            --  Soft, external, or user-defined link.
            Error := Unsupported;
            return;
         end if;
      end if;
      if (F and 16#10#) /= 0 then
         if Natural (Body_Pos) + Body_Size <= Base then
            Error := Bad_Layout;
            return;
         end if;
         Base := Base + 1;
      end if;
      if Natural (Body_Pos) + Body_Size < Base + Width then
         Error := Bad_Layout;
         return;
      end if;
      NLen := Get_Offset_LE (Buf, Buffer_Index (Base), Width);
      Base := Base + Width;
      if NLen = 0 or else NLen > Unsigned_64 (Max_Link_Name) then
         Error := Unsupported;
         return;
      end if;
      if Natural (Body_Pos) + Body_Size
        < Base + Natural (NLen) + S_Off
      then
         Error := Bad_Layout;
         return;
      end if;
      if Base + Natural (NLen) > Natural (Buf'Last) + 1 then
         Error := Bad_Layout;
         return;
      end if;
      if Natural (NLen) > Name'Length then
         Error := No_Space;
         return;
      end if;
      if Natural (Buf'Last) < S_Off
        or else Base + Natural (NLen)
          > Natural (Buf'Last) - S_Off + 1
      then
         Error := Bad_Layout;
         return;
      end if;
      for C in 1 .. Natural (NLen) loop
         Name (Name'First + C - 1) :=
           Character'Val (Buf (Buffer_Index (Base + C - 1)));
      end loop;
      Target := Get_Offset_LE
        (Buf, Buffer_Index (Base + Natural (NLen)), S_Off);
      if Target = Undefined_Offset (S_Off) then
         Error := Unsupported;
         return;
      end if;
      Len := Natural (NLen);
      Error := None;
   end Parse_Link_Body;


   procedure Dense_Info
     (Buf      : Byte_Buffer;
      Hdr_Pos  : Buffer_Index;
      S_Off    : Natural;
      S_Len    : Natural;
      Has_Info : out Boolean;
      Compact  : out Boolean;
      Heap     : out Unsigned_64;
      Btree    : out Unsigned_64;
      Error    : out Error_Kind)
   is
      pragma Unreferenced (S_Len);
      Msg_Count : Unsigned_16;
      Hdr_Size  : Unsigned_32;
      Total     : Natural;
      Hdr_End   : Buffer_Index;
      P         : Buffer_Index;
      M_Type    : Unsigned_16;
      M_Size    : Unsigned_16;
      Base      : Natural;
      F         : Unsigned_8;
      Undefined : constant Unsigned_64 := Undefined_Offset (S_Off);
   begin
      Has_Info := False;
      Compact := False;
      Heap := Undefined;
      Btree := Undefined;
      Error := Bad_Version;

      if Buf (Hdr_Pos) /= 1 then
         return;
      end if;
      Msg_Count := Get_U16_LE (Buf, Hdr_Pos + 2);
      Hdr_Size := Get_U32_LE (Buf, Hdr_Pos + 8);
      Error := Unsupported;
      if Msg_Count = 0 or else Msg_Count > 64 then
         return;
      end if;
      if Hdr_Size > Unsigned_32 (Buf'Length - 16) then
         return;
      end if;
      Total := 16 + Natural (Hdr_Size);
      if Total > Natural (Buf'Last) - Natural (Hdr_Pos) + 1 then
         Error := Truncated;
         return;
      end if;
      Hdr_End := Hdr_Pos + Buffer_Index (Total);

      P := Hdr_Pos + 16;
      for M in 1 .. 64 loop
         pragma Loop_Invariant (P >= Hdr_Pos + 16);
         pragma Loop_Invariant (P <= Hdr_End + 7);
         exit when M > Natural (Msg_Count);
         if P + 8 > Hdr_End then
            Error := Truncated;
            return;
         end if;
         M_Type := Get_U16_LE (Buf, P);
         M_Size := Get_U16_LE (Buf, P + 2);
         if M_Type = Msg_Continuation then
            Error := Unsupported;
            return;
         end if;
         if P + 8 + Natural (M_Size) > Hdr_End then
            Error := Truncated;
            return;
         end if;

         if M_Type = Msg_Link_Info then
            if M_Size < 2 then
               Error := Bad_Layout;
               return;
            end if;
            if Buf (P + 8) /= 0 then
               Error := Bad_Version;
               return;
            end if;
            F := Buf (P + 9);
            Base := Natural (P + 8) + 2;
            if (F and 16#01#) /= 0 then
               Base := Base + 8;
            end if;
            declare
               Need : constant Natural :=
                 (if (F and 16#01#) /= 0 then 8 else 0)
                 + 2 * S_Off
                 + (if (F and 16#02#) /= 0 then S_Off else 0);
            begin
               if Natural (M_Size) < 2 + Need then
                  Error := Bad_Layout;
                  return;
               end if;
            end;
            Heap := Get_Offset_LE (Buf, Buffer_Index (Base), S_Off);
            Btree := Get_Offset_LE
              (Buf, Buffer_Index (Base + S_Off), S_Off);
            Has_Info := True;
            if Heap = Undefined and then Btree = Undefined then
               Compact := True;
               Error := None;
               return;
            elsif Heap = Undefined or else Btree = Undefined then
               Error := Bad_Layout;
               return;
            else
               Compact := False;
               Error := None;
               return;
            end if;
         end if;

         declare
            Adv : constant Integer :=
              8 + Integer (M_Size) + ((-(Integer (M_Size))) mod 8);
         begin
            P := P + Buffer_Index (Adv);
         end;
      end loop;

      --  No Link Info message: old-style (symbol table) or another
      --  storage form. The caller decides which.
      Error := None;
   end Dense_Info;


end Hdf5_Spot.Links;
