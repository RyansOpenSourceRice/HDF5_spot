--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  AUnit suite for the v0.16.0 shared-message decoder: versions 1/2/3,
--  committed and SOHM records, truncation, reserved types, and
--  undefined addresses.

with AUnit.Test_Fixtures;
with AUnit.Test_Suites; use AUnit.Test_Suites;

package Shared_Cases is

   type Case_T is new AUnit.Test_Fixtures.Test_Fixture with null record;

   procedure Test_V2_Committed (T : in out Case_T);
   procedure Test_V2_Sohm (T : in out Case_T);
   procedure Test_V1_Committed (T : in out Case_T);
   procedure Test_Truncated (T : in out Case_T);
   procedure Test_Reserved_Type (T : in out Case_T);
   procedure Test_Bad_Version (T : in out Case_T);
   procedure Test_Undefined_Address (T : in out Case_T);

   function Suite return Access_Test_Suite;

end Shared_Cases;
