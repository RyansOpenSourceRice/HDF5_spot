--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0

with AUnit.Test_Caller;
with AUnit.Assertions; use AUnit.Assertions;
with Interfaces; use Interfaces;
with Hdf5_Spot; use Hdf5_Spot;
with Hdf5_Spot.Shared; use Hdf5_Spot.Shared;

package body Shared_Cases is

   package Runner is new AUnit.Test_Caller (Case_T);

   procedure Test_V2_Committed (T : in out Case_T) is
      pragma Unreferenced (T);
      Buf  : Byte_Buffer (1 .. 16) := [others => 0];
      Info : Shared_Info;
      E    : Error_Kind;
   begin
      Buf (1) := 2;
      Buf (2) := 2;
      Buf (3) := 16#34#;
      Buf (4) := 16#12#;
      Parse (Buf, 1, 10, 4, 4, Info, E);
      Assert (E = None, "v2 committed decodes");
      Assert (Info.Version = 2, "version 2");
      Assert (Info.Kind = Shared_Committed, "committed");
      Assert (Info.Addr = 16#1234#, "address");
      Assert (Info.Len = 6, "encoded length");
   end Test_V2_Committed;

   procedure Test_V2_Sohm (T : in out Case_T) is
      pragma Unreferenced (T);
      Buf  : Byte_Buffer (1 .. 16) := [others => 0];
      Info : Shared_Info;
      E    : Error_Kind;
   begin
      Buf (1) := 3;
      Buf (2) := 1;
      Parse (Buf, 1, 10, 8, 8, Info, E);
      Assert (E = None, "v3 SOHM decodes");
      Assert (Info.Kind = Shared_Sohm, "sohm");
      Assert (Info.Len = 10, "heap id length");
   end Test_V2_Sohm;

   procedure Test_V1_Committed (T : in out Case_T) is
      pragma Unreferenced (T);
      Buf  : Byte_Buffer (1 .. 32) := [others => 0];
      Info : Shared_Info;
      E    : Error_Kind;
   begin
      Buf (1) := 1;
      Buf (2) := 2;
      Buf (17) := 16#34#;
      Buf (18) := 16#12#;
      Parse (Buf, 1, 24, 8, 8, Info, E);
      Assert (E = None, "v1 committed decodes");
      Assert (Info.Version = 1, "version 1");
      Assert (Info.Kind = Shared_Committed, "committed");
      Assert (Info.Addr = 16#1234#, "address");
      Assert (Info.Len = 24, "symbol-entry length");
   end Test_V1_Committed;

   procedure Test_Truncated (T : in out Case_T) is
      pragma Unreferenced (T);
      Buf  : Byte_Buffer (1 .. 16) := [others => 0];
      Info : Shared_Info;
      E    : Error_Kind;
   begin
      Buf (1) := 2;
      Buf (2) := 2;
      Parse (Buf, 1, 2, 8, 8, Info, E);
      Assert (E = Truncated, "short record refused");
   end Test_Truncated;

   procedure Test_Reserved_Type (T : in out Case_T) is
      pragma Unreferenced (T);
      Buf  : Byte_Buffer (1 .. 16) := [others => 0];
      Info : Shared_Info;
      E    : Error_Kind;
   begin
      Buf (1) := 2;
      Buf (2) := 0;
      Parse (Buf, 1, 10, 8, 8, Info, E);
      Assert (E = Bad_Layout, "type 0 refused");
   end Test_Reserved_Type;

   procedure Test_Bad_Version (T : in out Case_T) is
      pragma Unreferenced (T);
      Buf  : Byte_Buffer (1 .. 16) := [others => 0];
      Info : Shared_Info;
      E    : Error_Kind;
   begin
      Buf (1) := 4;
      Buf (2) := 2;
      Parse (Buf, 1, 10, 8, 8, Info, E);
      Assert (E = Bad_Version, "version 4 refused");
   end Test_Bad_Version;

   procedure Test_Undefined_Address (T : in out Case_T) is
      pragma Unreferenced (T);
      Buf  : Byte_Buffer (1 .. 16);
      Info : Shared_Info;
      E    : Error_Kind;
   begin
      Buf := [others => 16#FF#];
      Buf (1) := 2;
      Buf (2) := 2;
      Parse (Buf, 1, 10, 8, 8, Info, E);
      Assert (E = Bad_Offset, "undefined address refused");
   end Test_Undefined_Address;

   function Suite return Access_Test_Suite is
      S : constant Access_Test_Suite := New_Suite;
   begin
      S.Add_Test (Runner.Create ("v2 committed", Test_V2_Committed'Access));
      S.Add_Test (Runner.Create ("v2 sohm", Test_V2_Sohm'Access));
      S.Add_Test (Runner.Create ("v1 committed", Test_V1_Committed'Access));
      S.Add_Test (Runner.Create ("truncated", Test_Truncated'Access));
      S.Add_Test (Runner.Create ("reserved type", Test_Reserved_Type'Access));
      S.Add_Test (Runner.Create ("bad version", Test_Bad_Version'Access));
      S.Add_Test (Runner.Create ("undefined address", Test_Undefined_Address'Access));
      return S;
   end Suite;

end Shared_Cases;
