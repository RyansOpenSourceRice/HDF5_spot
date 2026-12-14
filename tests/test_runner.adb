--  Copyright 2026 Ryan
--  SPDX-License-Identifier: Apache-2.0
--
--  AUnit runner: Superblock + Streaming suites, text reporter.
--  Exit status is Success only when every routine passes.

with Ada.Command_Line; use Ada.Command_Line;
with AUnit.Run; use AUnit.Run;
with AUnit.Reporter.Text; use AUnit.Reporter.Text;
with AUnit.Test_Suites; use AUnit.Test_Suites;
use type AUnit.Status;
with Superblock_Cases;
with Streaming_Cases;
with Symbol_Cases;
with Attribute_Cases;
with Writer_Cases;
with Chunked_Cases;
with V2_Cases;
with Dense_Cases;
with Dense_Write_Cases;
with Chunk_Index_Cases;
with Shared_Cases;
with Compact_Cases;

procedure Test_Runner is
   function Suite return Access_Test_Suite is
      S : constant Access_Test_Suite := New_Suite;
   begin
      S.Add_Test (Superblock_Cases.Suite);
      S.Add_Test (Streaming_Cases.Suite);
      S.Add_Test (Symbol_Cases.Suite);
      S.Add_Test (Attribute_Cases.Suite);
      S.Add_Test (Writer_Cases.Suite);
      S.Add_Test (Chunked_Cases.Suite);
      S.Add_Test (V2_Cases.Suite);
      S.Add_Test (Dense_Cases.Suite);
      S.Add_Test (Dense_Write_Cases.Suite);
      S.Add_Test (Chunk_Index_Cases.Suite);
      S.Add_Test (Shared_Cases.Suite);
      S.Add_Test (Compact_Cases.Suite);
      return S;
   end Suite;

   function Runner is new Test_Runner_With_Status (Suite);

   Reporter : Text_Reporter;
   Status : constant AUnit.Status := Runner (Reporter);
begin
   Set_Exit_Status (if Status = AUnit.Success then Success else Failure);
end Test_Runner;
