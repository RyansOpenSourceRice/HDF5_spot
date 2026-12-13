--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  AUnit suite for the writer: Jenkins checksum vector, superblock
--  bytes, layout planning, structural encoders (parsed back by the
--  reader units), refusal paths, and temp-file round trips through
--  the full write/read stack for contiguous, chunked, filtered,
--  and attribute-carrying files.

with AUnit.Test_Fixtures;
with AUnit.Test_Suites; use AUnit.Test_Suites;

package Writer_Cases is

   type Case_T is new AUnit.Test_Fixtures.Test_Fixture with null record;

   procedure Test_Jenkins_Vector (T : in out Case_T);
   procedure Test_Superblock_Bytes (T : in out Case_T);
   procedure Test_Plan_Layout (T : in out Case_T);
   procedure Test_Heap_Bytes (T : in out Case_T);
   procedure Test_Btree_Bytes (T : in out Case_T);
   procedure Test_Snod_Bytes (T : in out Case_T);
   procedure Test_Dataset_Header (T : in out Case_T);
   procedure Test_Refusals (T : in out Case_T);
   procedure Test_Round_Trip_File (T : in out Case_T);
   procedure Test_Plan_Multi (T : in out Case_T);
   procedure Test_Multi_Encoders (T : in out Case_T);
   procedure Test_Multi_Refusals (T : in out Case_T);
   procedure Test_Multi_Round_Trip (T : in out Case_T);
   procedure Test_Chunk_Plan (T : in out Case_T);
   procedure Test_Chunk_Refusals (T : in out Case_T);
   procedure Test_Chunk_Round_Trip (T : in out Case_T);
   procedure Test_Filter_Plan (T : in out Case_T);
   procedure Test_Filter_Refusals (T : in out Case_T);
   procedure Test_Filter_Round_Trip (T : in out Case_T);
   procedure Test_Tree_Geometry (T : in out Case_T);
   procedure Test_Chunk_Tree_100 (T : in out Case_T);
   procedure Test_Stream_Plan (T : in out Case_T);
   procedure Test_Node_Codec (T : in out Case_T);
   procedure Test_Attr_Plan (T : in out Case_T);
   procedure Test_Attr_Refusals (T : in out Case_T);
   procedure Test_Attr_Round_Trip (T : in out Case_T);

   function Suite return Access_Test_Suite;

end Writer_Cases;
