--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  AUnit suite for attribute reads: message 0x000C versions 1/2/3,
--  scalar values, and every honest refusal (strings, arrays,
--  big-endian data, shared encodings, malformed names).

with AUnit.Test_Fixtures;
with AUnit.Test_Suites; use AUnit.Test_Suites;

package Attribute_Cases is

   type Case_T is new AUnit.Test_Fixtures.Test_Fixture with null record;

   procedure Test_V1_Int (T : in out Case_T);
   procedure Test_V1_Float (T : in out Case_T);
   procedure Test_V2_Unpadded (T : in out Case_T);
   procedure Test_V3_Charset (T : in out Case_T);
   procedure Test_String_Refused (T : in out Case_T);
   procedure Test_Array_Refused (T : in out Case_T);
   procedure Test_Big_Endian_Refused (T : in out Case_T);
   procedure Test_Shared_Listed (T : in out Case_T);
   procedure Test_Bad_Version (T : in out Case_T);
   procedure Test_Missing_Nul (T : in out Case_T);
   procedure Test_Over_Cap_Name (T : in out Case_T);
   procedure Test_Not_Found (T : in out Case_T);

   function Suite return Access_Test_Suite;

end Attribute_Cases;
