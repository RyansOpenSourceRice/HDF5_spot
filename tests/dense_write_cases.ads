--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  AUnit suite for the dense-storage encoders added in v0.19.0:
--  fractal-heap header/direct-block/leaf encoders, managed heap IDs,
--  link and version-3 attribute bodies, the compact/dense policy,
--  and the block/node size arithmetic. Vectors are synthetic; the
--  E2E oracle checks the same structures against libhdf5 readers.

with AUnit.Test_Fixtures;
with AUnit.Test_Suites; use AUnit.Test_Suites;

package Dense_Write_Cases is

   type Case_T is new AUnit.Test_Fixtures.Test_Fixture with null record;

   procedure Test_Policy (T : in out Case_T);
   procedure Test_Sizes (T : in out Case_T);
   procedure Test_Heap_Header (T : in out Case_T);
   procedure Test_Direct_Block (T : in out Case_T);
   procedure Test_Link_Node (T : in out Case_T);
   procedure Test_Attr_Node (T : in out Case_T);
   procedure Test_Link_Region (T : in out Case_T);
   procedure Test_Attr_Region (T : in out Case_T);

   function Suite return Access_Test_Suite;

end Dense_Write_Cases;
