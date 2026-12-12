--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  AUnit suite for v0.16.0 compact datasets and shared attribute
--  field rewriting.

with AUnit.Test_Fixtures;
with AUnit.Test_Suites; use AUnit.Test_Suites;

package Compact_Cases is

   type Case_T is new AUnit.Test_Fixtures.Test_Fixture with null record;

   procedure Test_Compact_V3 (T : in out Case_T);
   procedure Test_Compact_V4 (T : in out Case_T);
   procedure Test_Compact_Size_Mismatch (T : in out Case_T);
   procedure Test_Compact_Truncated (T : in out Case_T);
   procedure Test_Shared_Attribute_Rewrite (T : in out Case_T);

   function Suite return Access_Test_Suite;

end Compact_Cases;
