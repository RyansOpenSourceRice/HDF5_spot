--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0

pragma SPARK_Mode (On);

package body Hdf5_Spot.Shared is

   procedure Parse
     (Buf   : Byte_Buffer;
      Pos   : Buffer_Index;
      Size  : Natural;
      S_Off : Natural;
      S_Len : Natural;
      Info  : out Shared_Info;
      Error : out Error_Kind)
   is
      Ver : Unsigned_8;
      Typ : Unsigned_8;
      Len : Natural;
      Addr : File_Offset;
   begin
      Info := (Version => 0, Kind => Shared_None, Addr => 0, Len => 0);
      Error := Bad_Layout;

      Ver := Buf (Pos);
      if Ver = 1 then
         --  ver(1) type(1) reserved(6) heap addr(S_Len) header addr(S_Off)
         if Size < 8 then
            Error := Truncated;
            return;
         end if;
         Len := 8 + S_Len + S_Off;
         if Size < Len then
            Error := Truncated;
            return;
         end if;
         Addr := Get_Offset_LE
           (Buf, Pos + Buffer_Index (8 + S_Len), S_Off);
         if Addr = 0 or else Addr = Unsigned_64'Last then
            Error := Bad_Offset;
            return;
         end if;
         Info := (Version => 1, Kind => Shared_Committed,
                  Addr => Addr, Len => Len);
         Error := None;
         return;
      end if;

      if Ver /= 2 and then Ver /= 3 then
         Error := Bad_Version;
         return;
      end if;

      Typ := Buf (Pos + 1);
      case Typ is
         when 0 =>
            --  An unshared message never carries the shared flag.
            Error := Bad_Layout;
            return;
         when 1 =>
            --  SOHM: version 3 only, type followed by an 8-byte
            --  heap ID. Resolution stays Unsupported, but decoding
            --  must be precise so the error is honest.
            if Ver /= 3 then
               Error := Bad_Layout;
               return;
            end if;
            if Size < 10 then
               Error := Truncated;
               return;
            end if;
            Info := (Version => Natural (Ver), Kind => Shared_Sohm,
                     Addr => 0, Len => 10);
            Error := None;
            return;
         when 2 | 3 =>
            Len := 2 + S_Off;
            if Size < Len then
               Error := Truncated;
               return;
            end if;
            Addr := Get_Offset_LE (Buf, Pos + 2, S_Off);
            if Addr = 0 or else Addr = Unsigned_64'Last then
               Error := Bad_Offset;
               return;
            end if;
            Info :=
              (Version => Natural (Ver),
               Kind    => (if Typ = 2 then Shared_Committed
                           else Shared_Here),
               Addr    => Addr,
               Len     => Len);
            Error := None;
            return;
         when others =>
            Error := Bad_Layout;
            return;
      end case;
   end Parse;

end Hdf5_Spot.Shared;
