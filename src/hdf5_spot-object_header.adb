--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0

pragma SPARK_Mode (On);

package body Hdf5_Spot.Object_Header is

   procedure Parse_V2_Prefix
     (Buf   : Byte_Buffer;
      Pos   : Buffer_Index;
      Info  : out Prefix_Info;
      Error : out Error_Kind)
   is
      F     : Unsigned_8;
      Width : Natural;
      Off   : Natural;
      Raw   : Unsigned_64;
      Size  : Natural;
   begin
      Info :=
        (Flags              => 0,
         Prefix_Length      => 0,
         Chunk0_Size        => 0,
         Total_Length       => 0,
         Has_Creation_Order => False);
      Error := Bad_Signature;

      if Buf (Pos .. Pos + 3) /= Header_Magic then
         return;
      end if;
      if Buf (Pos + 4) /= 2 then
         Error := Bad_Version;
         return;
      end if;

      F := Buf (Pos + 5);
      Width := (case F and 3 is
                   when 0 => 1,
                   when 1 => 2,
                   when 2 => 4,
                   when others => 8);
      --  Optional fields, in file order: the four 32-bit times (flag
      --  bit 5), then the two 16-bit attribute phase values (bit 4).
      --  Bits 2/3 add no prefix bytes; they add a 2-byte creation
      --  order to every message header instead.
      Off := Natural (Pos) + 6;
      if (F and 16#20#) /= 0 then
         Off := Off + 16;
      end if;
      if (F and 16#10#) /= 0 then
         Off := Off + 4;
      end if;

      --  Off is the position of the first chunk-size byte.
      Error := Truncated;
      if Off > Natural (Buf'Last) then
         return;
      end if;
      if Width > Natural (Buf'Last) - Off + 1 then
         return;
      end if;
      Raw := Get_Offset_LE (Buf, Buffer_Index (Off), Width);
      if Raw > Unsigned_64 (Natural'Last) then
         Error := Unsupported;
         return;
      end if;
      Size := Natural (Raw);
      if Size > Natural'Last - (Off - Natural (Pos) + Width) - 4 then
         Error := Unsupported;
         return;
      end if;

      Info :=
        (Flags              => F,
         Prefix_Length      => Off - Natural (Pos) + Width,
         Chunk0_Size        => Size,
         Total_Length       =>
           (Off - Natural (Pos) + Width) + Size + 4,
         Has_Creation_Order => (F and 16#04#) /= 0);
      Error := None;
   end Parse_V2_Prefix;

   procedure Next_V2_Message
     (Buf                : Byte_Buffer;
      P                  : Buffer_Index;
      Area_End           : Buffer_Index;
      Has_Creation_Order : Boolean;
      Done               : out Boolean;
      Msg                : out V2_Message;
      Error              : out Error_Kind)
   is
      Hdr_Len : Natural;
      Remain  : Natural;
   begin
      Msg :=
        (M_Type => 0, Size => 0, Flags => 0,
         Data_At => P, Next => P);
      Done := False;
      Error := None;

      if P > Area_End then
         Done := True;
         return;
      end if;
      --  A gap is always smaller than a message prefix.
      if Natural (Area_End) - Natural (P) + 1 < 4 then
         Done := True;
         return;
      end if;
      if P + 3 > Buf'Last then
         Error := Truncated;
         return;
      end if;

      Msg.M_Type := Unsigned_16 (Buf (P));
      Msg.Size := Natural (Get_U16_LE (Buf, P + 1));
      Msg.Flags := Buf (P + 3);
      Hdr_Len := (if Has_Creation_Order then 6 else 4);
      Remain := Natural (Area_End) - Natural (P) + 1;
      if Hdr_Len > Remain then
         Error := Truncated;
         return;
      end if;
      Msg.Data_At := P + Buffer_Index (Hdr_Len);
      --  The body may be empty; then Body = Area_End + 1, which is
      --  still inside Buffer_Index (the caller's chunk has a
      --  checksum after the area).
      if Msg.Size > Natural (Area_End) - Natural (Msg.Data_At) + 1 then
         Error := Truncated;
         return;
      end if;
      Msg.Next := Msg.Data_At + Buffer_Index (Msg.Size + 1) - 1;
   end Next_V2_Message;

   function Has_Message
     (Buf     : Byte_Buffer;
      Hdr_Pos : Buffer_Index;
      Msg     : Unsigned_16) return Boolean
   is
      Msg_Count : Unsigned_16;
      Hdr_Size  : Unsigned_32;
      Total     : Natural;
      Hdr_End   : Buffer_Index;
      P         : Buffer_Index;
      M_Size    : Unsigned_16;
   begin
      if Buf (Hdr_Pos) /= 1 then
         return False;
      end if;
      Msg_Count := Get_U16_LE (Buf, Hdr_Pos + 2);
      Hdr_Size := Get_U32_LE (Buf, Hdr_Pos + 8);
      if Msg_Count = 0 or else Msg_Count > 64 then
         return False;
      end if;
      if Hdr_Size > Unsigned_32 (Buf'Length - 16) then
         return False;
      end if;
      Total := 16 + Natural (Hdr_Size);
      if Total > Natural (Buf'Last) - Natural (Hdr_Pos) + 1 then
         return False;
      end if;
      Hdr_End := Hdr_Pos + Buffer_Index (Total);

      P := Hdr_Pos + 16;
      for M in 1 .. 64 loop
         pragma Loop_Invariant (P >= Hdr_Pos + 16);
         pragma Loop_Invariant (P <= Hdr_End + 7);
         exit when M > Natural (Msg_Count);
         if P + 8 > Hdr_End then
            return False;
         end if;
         if Get_U16_LE (Buf, P) = Msg then
            return True;
         end if;
         M_Size := Get_U16_LE (Buf, P + 2);
         if Natural (M_Size) > Buf'Length then
            return False;
         end if;
         if P + 8 + Natural (M_Size) > Hdr_End then
            return False;
         end if;
         declare
            Adv : constant Integer :=
              8 + Integer (M_Size) + ((-(Integer (M_Size))) mod 8);
         begin
            P := P + Buffer_Index (Adv);
         end;
      end loop;
      return False;
   end Has_Message;

   function Checksum_OK
     (Buf : Byte_Buffer;
      Pos : Buffer_Index;
      Len : Natural) return Boolean
   is
   begin
      if Len < 5 then
         return False;
      end if;
      declare
         Last   : constant Buffer_Index :=
           Pos + Buffer_Index (Len - 4) - 1;
         Stored : constant Buffer_Index := Pos + Buffer_Index (Len - 4);
      begin
         return Jenkins_Lookup3 (Buf (Pos .. Last))
           = Get_U32_LE (Buf, Stored);
      end;
   end Checksum_OK;

end Hdf5_Spot.Object_Header;
