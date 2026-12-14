# Changelog

All notable changes to `hdf5_spot` are documented here.
Format follows Keep a Changelog; versioning follows SemVer.

## [Unreleased]

## [0.19.0] - 2026-12-14

### Added

- Dense (fractal-heap) writes for group links and attributes. A
  group with 9..16 links, dense attributes, or no links is written
  as a new-style group: version-2 object header, Group Info and Link
  Info messages, compact link messages up to eight links, and above
  that one managed fractal-heap direct block plus a depth-0 version-2
  B-tree name index (type 5). Empty groups are now written.
- Dense attributes: 9..64 attributes on one object use a version-2
  header with Attribute Info, version-3 attribute bodies in a
  fractal heap, and a depth-0 type-8 name index. The per-file cap
  rises from 64 to 256; eight or fewer attributes stay inline.
- `Hdf5_Spot.Dense_Write` (SPARK-On): FRHP, FHDB, BTHD, and BTLF
  encoders, managed heap IDs, Jenkins name ordering, and the
  block/node size arithmetic. Checksums mirror libhdf5 (FRHP over
  142 bytes, BTHD over 34, a leaf over its used bytes, direct blocks
  over the whole block with the field zeroed).
- `Writer.Encode_Group_Header_New`, `Encode_Link_Region`,
  `Encode_Attr_Region`, and `Encode_Dataset_Header_V2_Attrs`;
  `Group_New_Style`/`Dataset_New_Style` policy predicates;
  `Max_Group_Links` = 16 and `Max_Inline_Attrs` = 8.
- `examples/write_dense` (streamed and contiguous planner modes) and
  `tests/e2e_c_dense_write` (15 links and 64+9 attributes through
  the C ABI).
- AUnit `Dense_Write_Cases` (8 routines) and E2E/compat checks for
  dense writes against h5py, h5dump, h5ls, h5stat, and our reader.

### Changed

- `Max_Write_Attrs` is 256 per file and `Max_Attrs_Per_Object` is 64;
  `Child_Array` grows to `Max_Group_Links` and `Child_Link` carries
  `Has_Symbol_Table` so links to new-style child groups use SNOD
  cache type 0.
- The planner computes final header and dense-region sizes after
  attribute placement; `Multi_Layout` gains region addresses and
  sizes. The metadata image still caps at 1 MiB.
- Dense storage is one managed direct block (at most 65,536 bytes of
  objects) and a depth-0 name index; filtered heaps, indirect-root
  heaps, deeper indexes, and the huge-object B-tree remain later
  milestones. Larger sets are rejected as `Unsupported` before any
  byte is written.

### Verification

- AUnit 115/115; E2E oracle 168/168; differential compat 109/109.
- Proof: flow 684 checks, Silver 4,110 checks, zero unproved,
  peak engine RSS 964 MiB under the 8 GiB per-tool cap.

## [0.18.0] - 2026-12-13

### Added

- Streamed chunk metadata. A chunked dataset may hold up to
  `Max_Stream_Chunks` = 100,000,000 chunks; the writer keeps one
  64-entry leaf window and at most 64 boundary records per level
  instead of a whole-file chunk pool or tree image. Nodes are written
  to their reserved slots bottom-up, and headers are encoded after
  the payload pass because dataset addresses depend on compressed
  sizes. Depth 4 is exercised at 300,000 chunks and depth 3 at
  100,000 filtered chunks.
- `Writer.Plan_Multi_File_Streamed` reserves header, per-dataset tree,
  and payload regions without stored sizes. `Multi_Layout` gains
  `Header_End` and `Payload_Start`; `Chunk_Tree_Levels/Nodes` accept
  the streamed ceiling and `Chunk_Tree_Bytes` returns `Unsigned_64`.
- Per-node codec: `Chunk_Node_Entry`, `Encode_Chunk_Node`, and
  `Decode_Chunk_Node_Keys`. The streamed encoder is SPARK-On.
- `examples/write_unbounded` (300,000-chunk depth-4 tree, 100,000
  filtered chunks, partial-edge grid) and `tests/e2e_c_chunk_large`
  (6,000 chunks through the C API).
- E2E/compat checks for the large streamed writer against h5py,
  h5dump, h5ls, and our reader.

### Changed

- `Groups.Create_Multi_File` routes any chunked request through the
  streamed writer. The legacy `Plan_Multi_File`/`Encode_Chunk_Tree`
  path remains for the bounded planner and its tests.
- Filtered chunks are compressed once in the streamed path (the
  legacy path still measures and writes).
- The 1 MiB `Max_Write_Meta` now bounds the buffered header image
  only; chunk-tree regions are written in place outside it.
- The C ABI is unchanged; the existing `hdf5_dataset_spec` chunk
  fields accept counts past 5,000.
- `scripts/prove.sh` defaults to an 8 GiB per-tool address-space cap;
  the full project outgrew the previous 6 GiB virtual cap while peak
  RSS stayed near 2.5 GiB.

### Verification

- AUnit 107/107; E2E oracle 158/158; differential compat 108/108.
- Proof: flow 604 checks, Silver 3,815 checks, zero unproved,
  project-scoped peak engine RSS 2,523 MiB under the 8 GiB per-tool
  address-space cap.

### Out of scope

- Dense/fractal-heap writes, filtered-heap writes, and SOHM heap
  references move to v0.19.0.
- More than 8 datasets, more than 8 links per group, and group-count
  growth (multi-SNOD group B-trees) remain later milestones.
- Continuation-block emission for headers and true per-chunk
  streaming (a chunk is still gathered into a bounded 1 MiB buffer)
  remain later milestones.

## [0.17.0] - 2026-12-12

### Added

- Partial-edge chunk writes. Chunk dimensions only need to be at most
  the dataset dimension; the writer stores the full chunk shape,
  zero-fills the out-of-edge region, gathers only valid source
  elements, and filters the full chunk. Reads through h5py, h5dump,
  and our reader agree for unfiltered and deflate edges.
- Multi-leaf and deeper v1 chunk B-trees. A deterministic bottom-up
  builder packs full 64-entry leaves, duplicates each child's first
  key into its parent, uses the next chunk key (or the last chunk
  origin for the final leaf) as the terminator, sets sibling pointers,
  and points the layout message at the root. Depth 3 is exercised at
  5,000 chunks.
- One global chunk pool: `Max_Write_Chunks` = 5,000 total across the
  file, per-dataset `Chunk_First`/`Chunk_Count`, and global
  `Chunk_Stored`/`Chunk_Addr` arrays. `Max_Write_Meta` grows to 1 MiB
  and `Max_Write_Tree_Nodes` = 96 bounds one tree.
- Values above 1 MiB. Contiguous values stream from the caller
  pointer in `Max_Read_Chunk` segments; chunked totals grow with the
  chunk pool. `Groups.Create_Dataset_File_From` and the C
  `hdf5_write_dataset_file` path stream without a 1 MiB copy.
- `examples/write_scaled` (partial edge, 4,995-chunk depth-3 tree, and
  a 2 MiB contiguous value), `tests/e2e_c_large.c`, AUnit tree
  geometry and 100-chunk encoding cases, and E2E/compat scale-up
  checks against h5py and h5dump.

### Changed

- `Max_Write_Chunks` is a total budget, not a per-dataset cap;
  `Chunk_Store_Array` is removed and `Chunk_First_Array` is added.
- `Multi_Layout` carries the global `Chunk_Stored`/`Chunk_Addr`;
  `Dataset_Plan` carries `Chunk_First`, `Chunk_Tree_Addr`, and
  `Chunk_Tree_Nodes`.
- `Plan_Multi_File` takes `Chunk_First` and the global `Stored`;
  `Encode_Chunk_Btree` becomes `Encode_Chunk_Tree`; `Chunk_Value`
  takes `First` and the global arrays.
- `Groups.Create_Dataset_File` keeps its buffer form and delegates to
  the new pointer form.
- `hdf5_write_dataset_file` no longer copies into a 1 MiB buffer.
- `Writer.Encode_Chunk_Tree` is `SPARK_Mode => Off` with a Pre/Post
  contract; the tree geometry and planner stay SPARK-On. The encoder
  is covered by the 100/4,995-chunk, edge, filter, and h5py/h5dump
  fixtures.

### Verification

- AUnit 105/105; E2E oracle 150/150; differential compat 101/101.
- Proof: flow 576 checks, Silver 3,541 checks, zero unproved,
  project-scoped peak engine RSS 2,535 MiB under the 6 GiB per-tool
  cap.

### Out of scope

- More than 5,000 total chunks, more than 8 datasets, more than 8
  links per group, and group-count growth (multi-SNOD group B-trees)
  remain later milestones.
- Continuation-block emission for headers, true per-chunk streaming
  (a chunk is still gathered into a bounded buffer), more than 1 MiB
  per chunk, dense/fractal-heap writes, and filtered-heap writes.
- Edge padding uses the default zero fill; non-default fill values are
  not written.

## [0.16.0] - 2026-12-12

### Added

- Compact datasets (data layout message versions 3/4/5, class 0).
  `Dataset.Locate` records `Dataset_View.Is_Compact` and
  `Compact_Offset`, and validates that the inline byte count equals
  the dataspace's logical size. `Dataset_Stream.Read` emits the
  inline bytes in one bounded `Put`; the oracle exercises 65,523
  bytes (libhdf5 creates up to 65,531 but cannot reopen above
  65,523).
- `Hdf5_Spot.Shared`, a pure SPARK-On shared-message decoder for
  versions 1/2/3 and types 0..3 (unshared, SOHM, committed, here).
  Committed records carry an object-header address; SOHM records
  carry an 8-byte heap ID.
- Committed datatype/dataspace resolution in `Groups.Read_Header`:
  a message whose header flag bit 1 is set is replaced by the target
  header's inline body before `Dataset`/`Attributes`/`Links` see it.
  Chains are capped at `Shared.Max_Depth` = 4 and cycles are refused.
- Attribute-internal shared datatype/dataspace fields (attribute
  flags bit 0/1), including records read from dense fractal-heap
  attribute storage. `Attributes.Shared_Fields` reports the fields and
  `Attributes.Rewrite_Inline` rebuilds a version-3 inline body.
- `tests/make_v16_fixtures.py` generates and asserts the measured
  compact/shared encodings, used by the E2E and compat oracles.
- AUnit suites `Shared_Cases` and `Compact_Cases`, and E2E/compat
  cases for compact v1/v2/max, committed datasets and attributes,
  dense committed attributes, C `hdf5_read_attr`, and corrupt
  shared/compact negatives.

### Changed

- Header-image caps are now the caller's `Buf'Length`, not a compiled
  constant. `Groups.Read_Header` reads the prefix, computes the
  declared size, and refuses only what does not fit; `Stage` is sized
  per declared chunk. `Max_Header_Image` = 69,632 is the convenience
  default and `Symbol.Header_Chunk` is an alias of it.
- `Dataset_Stream.Read` gains a `Header_Image : Byte_Buffer`
  parameter (ignored for contiguous/chunked datasets). Callers pass
  the same image they parsed the view from, so a compact read needs
  no header re-read and no extra buffer.
- `Groups.Read_Header` gains a defaulted `Shared_Depth` parameter.
  `Object_Header.Checksum_OK` drops the fixed 65,536-byte length
  bound, and `Attributes.Max_Header_Block` is replaced by the actual
  image length.
- `Dataset.Locate`'s 1 KiB per-message guard now excepts a compact
  layout, whose inline body is bounded by the format.
- `hdf5_read_attr` and attribute listings inherit shared-attribute
  resolution through the same header normalizer.

### Verification

- AUnit 103/103; E2E oracle 142/142; differential compat 95/95.
- Proof: flow 582 checks, Silver 3,646 checks, zero unproved,
  project-scoped peak engine RSS 2,162 MiB under the 6 GiB per-tool
  cap.

### Out of scope

- SOHM heap references (shared version 3, type 1) and "here" records
  remain `Unsupported`, never silently skipped.
- Committed dataspaces have no libhdf5 2.0 producer (`H5Scommit` is
  absent); the decoder and resolver are covered by synthetic AUnit
  cases.
- Writer scale-up (partial-edge chunks, multi-leaf chunk B-trees,
  streamed chunk values) moves to v0.17.0; the writer still emits
  contiguous and single-leaf chunked datasets only.

## [0.15.0] - 2026-12-11

### Added

- Old-style (symbol-table) groups are no longer capped at 256 links.
  `Groups.Open_Links` now returns a `Link_Kind` and initialises an
  unbounded symbol-table cursor for `Link_Symbol`; `Next_Link` streams
  names in lexicographic B-tree/SNOD order with a depth-bounded stack,
  two 64 KiB node buffers, and no per-link storage.
- `Groups.Open_Links` reports the exact symbol-table link count through
  an O(n) node/SNOD-head pass. `hdf5_list_names` uses it, so the C
  listing reports the true total and returns `HDF5_NO_SPACE` with that
  count when the caller buffer is short.
- `Groups.Resolve_Path` descends old-style B-trees by key comparison
  (binary search over node keys, heap-name comparison, then a SNOD
  scan), so lookups no longer list the whole group.
- `Symbol` node limits are byte-derived from `Max_Node_Bytes` =
  65,536: `Max_Btree_Entries`, `Max_Snod_Entries`, and a depth cap of
  64. B-tree and SNOD nodes above that budget are `Unsupported`.
- AUnit coverage for byte-derived node caps, 300-entry B-tree/SNOD
  nodes, over-budget rejection, and 300/10,000-link E2E fixtures with
  h5py differential listing, first/middle/last path reads, C exact
  counts, and corrupt depth/node/child-level negatives.

### Changed

- `Symbol.Max_Tree_Depth` is 64 (was 8); `Parse_Btree_Head` now takes
  `S_Off`/`S_Len`, and `Parse_Snod_Head` takes `S_Off`, so caps are
  checked per node rather than against a global 256-entry limit.
- `List_Group` remains the bounded convenience array (256 links) and
  now uses the cursor internally. Dense and compact-link storage
  behavior is unchanged.
- `Groups.Open_Links`’s original `Dense : out Boolean` form is kept
  and now also initialises symbol cursors and reports their exact
  `Total`.

### Verification

- AUnit 91/91; E2E oracle 120/120; differential compat 81/81.
- Proof: flow 551 checks, Silver 3,482 checks, zero unproved,
  project-scoped peak engine RSS 2,181 MiB under the 6 GiB per-tool
  cap.

### Out of scope

- Compact datasets and shared/committed datatype/dataspace messages
  move to v0.16.0. Compact-link groups above 256 links remain bounded.

## [0.14.0] - 2026-12-11

### Changed

- Renamed the project and every shipped identifier to the HDF5 prefix:
  the Alire crate and GPR are `hdf5_spot`, the Ada package is
  `Hdf5_Spot`, the Ada source and C shim files use `hdf5_spot-*` /
  `hdf5_filters.c`, the public header is `include/hdf5_spot.h`, the C
  functions are `hdf5_*`, and the C error constants are `HDF5_*`.
- This is a breaking pre-1.0 source and C ABI change; existing bindings
  must update their include path and symbol names. File-format
  behavior, error meanings, and the reader/writer subsets are
  unchanged.
- Repository and documentation URLs now point at
  `https://github.com/RyansOpenSourceRice/HDF5_spot`.

## [0.13.0] - 2026-12-11

### Added

- Streaming chunk cursor (`Hdf5_Spot.Chunks`): `Open_Chunks`,
  `Next_Chunk`, `Find_Chunk`, and `Total`, with no chunk-count cap.
  One index node/page and (for filtered data) one logical chunk are
  held in memory; chunks are produced in row-major index order and
  holes are reported as undefined entries.
- Version-1 B-tree chunk indexes at any depth (default/earliest
  format), including internal-node descent, in-order leaves, and
  layout v4/v5 index type 0.
- Implicit chunk index (layout index type 2): contiguous full chunks
  from the layout address, unfiltered and exact-division only.
- Fixed Array paging: the FADB page-init bitmap, per-page entries,
  and per-page checksums, in addition to the existing unpaged form;
  any entry count within the documented 64 KiB page bound.
- Extensible Array reads: `EAHD`, `EAIB`, `EASB`, and `EADB`,
  including the doubling-table geometry, secondary blocks, and
  paged data blocks with continuously numbered page-init bits.
- v2 B-tree chunk indexes (file types 10 unfiltered / 11 filtered),
  reusing the version-2 B-tree node parser; record size/widths are
  derived from the header.
- Partial-edge chunks: chunk dimensions need not divide the
  dataspace dimensions; the last chunk in a dimension is copied
  through its valid extent, for filtered and unfiltered chunks.
- Sparse chunks and fill values: fill-value message 0x0005 v2/v3 is
  parsed; unwritten chunks emit the fill value (zero by default) and
  ambiguous fill forms fail only if a hole is actually read.
- Unfiltered chunks above 1 MiB stream in bounded segments;
  filtered chunks keep the existing 1 MiB logical / stored caps.
- `Hdf5_Spot.Dataset_Stream.Read`: a reusable row-major streaming
  reader with a caller sink, used by `read_dataset`.
- AUnit suite `Chunk_Index` (7 routines): multi-level v1 nodes,
  paged FA prefix/bitmap/entries, EA header/entry decoding, v2 B-tree
  chunk records, implicit cursor, and partial-edge math. Total AUnit
  routines: 88.
- E2E oracle (110 checks): default multi-level v1 tree, paged Fixed
  Array, Extensible Array with secondary/paged blocks, v2 B-tree
  chunk index, filtered and unfiltered partial edges, sparse
  non-zero fill, unfiltered >1 MiB chunks, and corrupted FA/EA/BT2
  index headers, each compared byte-for-byte with h5py.
- Proof: flow 549 checks, Silver 3,466 checks, zero unproved, peak
  engine RSS 3.1 GiB under the 6 GiB cap.

### Changed

- Chunked reads are streaming-only. `Groups.Resolve_Chunk_List`,
  `Groups.Resolve_Single_Chunk`, `Dataset.Chunk_Plan`,
  `Dataset.Chunk_Array`, `Dataset.Parse_Chunk_Node`, and
  `Dataset.Parse_Single_Chunk_Node` were removed (pre-1.0 API).
- `Dataset_View` now carries current and maximum dimensions,
  unlimited flags, fill info, Unsigned_64 chunk counts, and the new
  index kinds. `Chunk_Entry` carries the origin, logical byte
  extent, stored size, filter mask, and defined flag.
- Extensible Array byte validation is SPARK-On; the doubling-table
  geometry, page placement, and page-bit numbering live in the
  SPARK-Off cursor. Fixed Array and v1/v2 B-tree decoders stay
  SPARK-On.
- The C ABI is unchanged; `hdf5_read_at` remains the raw-offset
  primitive.

### Out of scope (tracked in ROADMAP.md)

- Dense/fractal-heap writes; filtered fractal heaps; compact
  datasets; shared header messages; old-style group streaming above
  256 links; writer multi-leaf/partial-edge/streaming chunked writes;
  big-endian/compound/string values.

## [0.12.0] - 2026-12-10

### Added

- Dense group reads: `Link Info` with a defined fractal heap and
  name index is resolved through the heap (tiny, managed, huge
  direct/indirect IDs) and the version-2 B-tree (type 5). Compact
  groups keep the existing path; soft/external/user links and
  filtered heaps stay `Unsupported`.
- Dense attribute reads: `Attribute Info` with a defined heap is
  resolved through the heap and the type-8 name index, including
  creation-order-tracked sets. Values keep the scalar little-endian
  integer/float subset; a huge (out-of-line) attribute object is
  still named and located, and its value reports `Unsupported`.
- Full version-2 B-tree parser: `BTHD`, `BTLF`, and `BTIN` with
  derived child/total record-count widths, in-order traversal of
  internal records, type 1/5/8 records, and per-node checksums over
  the used prefix. Depth is bounded at 64.
- Full unfiltered fractal heap parser: `FRHP`, `FHDB` (whole-block
  checksum with the checksum field zeroed, matching libhdf5), `FHIB`
  (nested indirect blocks and the doubling table), and all heap ID
  forms.
- Streaming APIs: `Groups.Link_Storage`/`Attr_Storage`,
  `Groups.Open_Links`/`Next_Link`, `Groups.Open_Attributes`/
  `Next_Attribute`, plus `Hdf5_Spot.Dense` cursors. Name lookup uses
  the Jenkins hash and descends the index without scanning; a real
  hash collision falls back to an equal-hash scan.
- C API: `hdf5_list_names`/`hdf5_list_attrs` stream dense storage and
  report `HDF5_NO_SPACE` with the exact total when the buffer is
  short, so dense groups/attribute sets are not count-capped. No new
  functions or error codes.
- AUnit suite `Dense` (8 routines: BTHD/layout, BTIN child pointers,
  FRHP header, heap IDs, row mapping, direct-block checksum, dense
  info messages, link body). Total AUnit routines: 81.
- E2E oracle (97 checks): dense group/attribute listing and values,
  a 30,000-link group (depth-3 name index), a 20,000-link group with
  a nested indirect heap, 1,001 dense attributes, a 100 KB huge
  attribute, dense soft-link refusal, corrupt heap/B-tree checksums,
  and the `e2e_c_dense` streaming count check.
- Differential compat matrix (79 checks) adds dense group/attribute
  names and values against h5py and the C streaming count.
- Proof: flow 521 checks, Silver 3,248 checks, zero unproved, peak HDF5
  toolchain RSS 4.4 GiB under the 6 GiB cap (the sampler also sees
  concurrent unrelated proof jobs).

### Changed

- Attribute `Maximum Creation Index` is 2 bytes (HDF5 uses a 16-bit
  value), fixing dense/tracked attribute info parsing.
- `Link Info` and `Attribute Info` now expose their addresses through
  `Links.Dense_Info` and `Attributes.Dense_Info`; the old
  `Unsupported` refusals for dense storage are gone.

### Out of scope (tracked in ROADMAP.md)

- Dense (fractal-heap) writes; filtered fractal heaps; B-tree types
  other than 1/5/8; old-style groups above 256 links.
- Implicit, extensible-array, and v2 B-tree chunk indexes; paged
  Fixed Array; compact datasets; shared messages.
- Big-endian, compound, enum, string, variable-length, and array
  values; attributes on existing files; symbolic links.

## [0.11.0] - 2026-12-10

### Added

- Version-2 object headers (`OHDR`): all optional prefix fields
  (timestamps, attribute phase values), 1/2/4/8-byte chunk-0 sizes,
  packed 4-byte message headers, optional 2-byte creation order, gap
  handling, and bounded `OCHK` continuation following. Every chunk
  checksum is verified and a mismatch reports `Bad_Checksum`.
- New-style compact groups: Link Info (`0x0002`), Group Info
  (`0x000A`), and hard-link messages (`0x0006`) with all name-length
  widths and creation-order/type/charset flags. Dense link storage
  and soft/external/user-defined links are `Unsupported`.
- Dataspace version 2 (simple only) and filter pipeline version 2
  (built-in ids omit the name field), alongside the existing v1
  readers.
- Modern chunk indexes: layout v4/v5 Single Chunk (including the
  filtered stored-size/mask form) and unpaged Fixed Array
  (`FAHD`/`FADB`, both checksums verified, layout-v4 variable
  chunk-size width and layout-v5 offset-sized size). Entries produce
  the same `Chunk_Plan` as the v1 B-tree.
- AUnit suite `Modern` (11 routines) for lookup3 vectors, OHDR
  prefixes, creation order, checksums, compact/dense/soft links,
  layout v5, Fixed Array v4/v5, and attribute v3 with a v2 scalar
  dataspace. Total AUnit routines: 73.
- E2E oracle (84 checks) and differential compat matrix (74 checks)
  now include `libver='latest'` producers: contiguous, Single Chunk
  and Fixed Array datasets, OCHK and creation-order groups, compact
  attributes, dense-group/dense-attribute/soft-link refusals, and a
  corrupted header checksum.

### Fixed

- `Jenkins_Lookup3` matched lookup3 for lengths not divisible by 12
  but not for exact multiples: the reference keeps the final 12 bytes
  for the tail switch before `Final`. A real 6,276-byte `OCHK`
  checksum exposed it (vectors `0x5E4AA593`, `0x9C0ADD53`).
- Attribute message version 3 has a 9-byte header (one charset byte),
  not 12; the old offset made every real v3 attribute unreadable.
- Attribute scalar dataspaces may be version 2 (type 0); values were
  previously reported `Bad_Layout`.
- `Dataset.Locate`/`Symbol.Parse_Header` accept message bodies up to
  1 KiB, so ordinary v2 attribute messages no longer fail dataset or
  group location; larger out-of-scope messages are `Unsupported`.
- Dense attribute storage (`Attribute Info` with a defined fractal
  heap) now reports `Unsupported` instead of listing no attributes.
- Proof: flow 388 checks, Silver 2,669 checks, zero unproved, peak
  HDF5 toolchain RSS 2.2 GiB under the 6 GiB cap.

### Out of scope (tracked in ROADMAP.md)

- Dense/fractal-heap groups and attributes (v2 B-tree + fractal heap).
- Implicit, extensible-array, and v2 B-tree chunk indexes; paged
  Fixed Arrays.
- Shared header messages, compact/virtual datasets, big-endian data,
  partial-edge chunks, more than 64 chunks, and user-defined filters.

## [0.10.0] - 2026-12-09

### Added

- Filtered chunk writes: `Dataset_In`/`Dataset_Spec` carry
  `Chunk_Filter` (none, shuffle, deflate, shuffle+deflate) and
  `Chunk_Level` (0..9). `Writer.Encode_Filter_Pipeline` emits the
  measured libhdf5 form: message `0x000B` version 1, flags 1,
  standard NUL names, shuffle before deflate, element size and level
  as client values.
- `Groups.Chunk_Value` gathers each chunk, applies the pipeline, and
  writes it at the planned address; filtered writes measure stored
  sizes first because B-tree keys carry them. `Plan_Multi_File` takes
  a `Chunk_Store_Array` and computes payload addresses as prefix sums
  of stored sizes.
- Deflate output that exceeds the logical chunk (incompressible
  data) is written as-is with mask zero, matching libhdf5.
- C API: `struct hdf5_dataset_spec` gains `chunk_filter` and
  `chunk_level` (appended; zero means no filter) plus the
  `HDF5_FILTER_*` constants. No new functions or error codes;
  callers still zero-initialise the struct.
- Example `write_filtered` (contiguous + shuffle + deflate +
  shuffle+deflate + an incompressible deflate dataset) and C twin
  `e2e_c_write_filtered`; Ada/C output is byte-identical.
- Tests: AUnit writer suite grows to 22 routines (62 total: filter
  plan, refusals, and a filtered read-back through the chunk map);
  E2E oracle 62 checks (including a 1 MiB incompressible gzip
  fixture); differential compat 68 checks (Ada/C/h5py filter
  producers crossed with our and h5py readers).

### Changed

- `Max_Stored_Chunk = Max_Read_Chunk + 4096`: filtered stored sizes
  may exceed the logical 1 MiB by `compressBound` overhead. The
  chunk map and decompressor accept that headroom; the logical chunk
  cap stays 1 MiB.
- `Resolve_Chunk_List` accepts a rank-1 single-entry B-tree node
  (60 bytes), which the previous 64-byte minimum rejected.
- Proof: flow 323 checks, Silver 2,270 checks, zero unproved, peak
  engine RSS 2.8 GiB under the 6 GiB cap.

### Out of scope (tracked in ROADMAP.md)

- Partial-edge chunks, multi-leaf and deeper chunk B-trees, more
  than 64 chunks, filter pipeline versions other than 1, and
  user-defined filters.
- Object header v2, compact datasets, and dense/fractal-heap
  attributes move to the v0.11.0+ read-coverage milestones.

## [0.9.0] - 2026-12-09

### Added

- Chunked writes: `Dataset_In`/`Dataset_Spec` carry `Chunk_Rank`
  (0 = contiguous) and `Chunk_Dims`; `Writer` validates exact
  division, sizes one chunk B-tree leaf per chunked dataset, and
  emits the v3 chunked layout plus a row-major leaf node. New
  `Chunk_Btree_Size` and `Encode_Chunk_Btree` mirror libhdf5's
  default 2K slot node (K=32, 2,096..5,736 bytes by rank), with the
  trailing right key at the grid's right edge.
- `Groups.Write_Chunked_Value` scatters the caller's logical
  row-major buffer into equal-sized chunk payloads, the inverse of
  the reader's row-wise gather. Contiguous and chunked datasets can
  share one file.
- C API: `struct hdf5_dataset_spec` gains `chunk_rank` and
  `chunk_dims[8]`; `hdf5_write_multi_file` and
  `hdf5_write_multi_file_attrs` accept chunked datasets with no new
  functions or error codes. Callers must zero-initialise the struct
  (zero means contiguous).
- Example `write_chunked` (contiguous rank-2, chunked rank-2, chunked
  rank-1) and C test `e2e_c_write_chunked`; Ada/C output is
  byte-identical.
- Tests: AUnit writer suite grows to 19 routines (59 total: chunk
  plan, refusals, and a chunk B-tree read-back); E2E oracle 50 checks
  (mixed file through our reader, h5dump, h5ls, h5py); differential
  compat 48 checks (Ada/C/h5py chunk producers crossed with our and
  h5py readers).
- Metadata budget raised to 64 KiB (chunk B-tree leaves dominate);
  caps: 64 chunks, 1 MiB per chunk, exact division only.
- Proof: flow 314 checks, Silver 2,162 checks, zero unproved, peak
  engine RSS 2.9 GiB under the 6 GiB cap.

### Out of scope (tracked in ROADMAP.md)

- Filtered chunked writes (shuffle/deflate remain read-side only),
  partial-edge chunks, multi-leaf and deeper chunk B-trees, more
  than 64 chunks, chunked streaming above the 1 MiB value cap.

## [0.8.0] - 2026-12-09

### Added

- Creation-time attribute writes: `Writer.Place_Multi_Attrs` and
  `Encode_Attribute_Messages` place scalar 0x000C version-1
  messages inline in root, group, or dataset headers;
  `Groups.Create_Multi_File` carries an attribute array and sizes
  every object header before assigning addresses. Little-endian
  fixed-point (1/2/4/8) and floating (4/8) values, scalar dataspace,
  datatype encoding shared with datasets. Caps: 8 per object, 64
  per file, names 1..255 bytes, values at most 64 bytes, one
  message at most 1 KiB, one object header at most 4 KiB.
  Unknown targets, duplicate names, and out-of-subset dtypes report
  `Bad_Layout`/`Unsupported`, never a miswrite.
- C API `hdf5_write_multi_file_attrs` with `struct hdf5_attr_spec`
  (binding only; the Ada planner owns all validation and encoding).
  `hdf5_write_multi_file` is unchanged and delegates with zero
  attributes.
- Example `write_attrs` (root int32, group int16, dataset float64)
  and C test `e2e_c_write_attrs`; Ada and C producers are
  byte-identical.
- Tests: AUnit Writer suite grows to 16 routines (56 total);
  E2E oracle 43 checks (attribute presence, names, values via our
  reader, h5dump, h5py); differential compat 34 checks (Ada/C/h5py
  producers crossed with our reader and h5py).
- Proof: flow 299 checks, Silver 1,951 checks, zero unproved, peak
  engine RSS 1.2 GiB.

### Out of scope (tracked in ROADMAP.md)

- Attributes on existing files (append/rewrite), dense/fractal-heap
  attribute storage, continuation-block emission, array/string/
  enum/compound attribute values, big-endian attribute data.

## [0.7.0] - 2026-12-09

### Added

- Multi-dataset nested-group writes: `Writer.Plan_Multi_File`
  (group table with implicit parents, name-sorted children, heap
  segments, per-dataset headers, back-to-back values) plus
  `Encode_Snod_N` (cache type 1 for subgroup links) and
  `Encode_Heap_Multi`; `Groups.Create_Multi_File` streams each
  value from its caller address (1 MiB cap retained, 16 KiB
  metadata cap). HDF5 H5Fcreate/H5Gcreate/H5Dcreate file-level
  equivalent, single-shot; h5py auto-create-intermediate-groups
  norm; empty groups and over-cap links stay Unsupported.
- C API `hdf5_write_multi_file` with `struct hdf5_dataset_spec`
  (groups array plus dataset specs, no new error codes); Ada/C
  producers share the planner and are byte-identical.
- Fix: float datatype messages now carry precision - 1 in bytes
  2-3 (latent v0.5.0 bug: h5py rejected our float files).
- Examples `write_multi`, C test `e2e_c_write_multi`, differential
  compat oracle `tests/compat.sh` (20/20) with a CI `compat` job
  comparing Ada/C/h5py producers across our/h5dump/h5py readers.
- AUnit `Writer` suite (13 routines, 53 total); E2E multi-file
  round trips plus h5ls/h5py cross-reads (37/37).

### Fixed

- Proof no longer exhausts memory or stalls. Three causes compounded
  and are all addressed. (1) Static 8-iteration loops in the
  multi-file planner were unrolled into 16-way path splits, so one
  index check became sixteen prover goals; the gate now runs
  `--no-loop-unrolling` and loops that need facts carry explicit
  invariants. (2) The planner was one ~700-line procedure generating
  a 12 MiB Why3 formula; it is now split into phases over a
  `Multi_Plan_State` record whose counts are bounded subtypes.
  (3) Writing `Layout.Groups (G).Links (C)` component by component
  expanded nested 8 x 8 x 256-byte maps to 33 MiB; building a local
  row and storing it once drops that to 2.9 MiB. The original crash
  was gnat2why's `Fatal error: out of memory`, reported by
  GNATprove as the misleading `unexpected character 'F'`.
- Proof budget is explicit (`--steps=20000`, `--ce-steps=1000`,
  `--timeout=10`, `--memlimit=2000`); `scripts/prove.sh` runs flow
  and Silver under a hard address-space cap with RSS sampling and
  resumable sessions, and CI gates on it.
- Flow analysis: multi-file planner tables are fully initialized
  before use, clearing 199 unproved initialization checks.
- `Buffer_Index` starts at 1, so the heap name copy converts
  `Pos + (B - 1)` once in `Natural` instead of converting `B - 1`
  first (which raised `Constraint_Error` on the first byte).

## [0.6.2] - 2026-12-09

### Added

- Chunk filters: shuffle (ID 2) and deflate (ID 1) in
  shuffle-then-deflate order via `Dataset.Parse_Filter_Pipeline`
  (version 1, flags 0/1, standard names, deflate 0..9, shuffle size
  equal to the element size) and per-entry `Stored_Size` in the
  chunk map; unknown IDs, bad order, duplicates, and masks stay
  `Unsupported`.
- `Hdf5_Spot.Filters` (SPARK Off) plus `src/c_shim/hdf5_filters.c`
  (`inflate` via `zlib uncompress`, out-of-place `unshuffle`);
  `read_dataset` decompresses each chunk then scatters row-wise
  with the same order defense (two 1 MiB buffers, logical chunk
  capped at 1 MiB).
- AUnit `Chunked` suite (11 routines, 49 total); E2E deflate,
  shuffle, and shuffle+deflate matches plus fletcher32 refusal
  (29/29).

## [0.6.1] - 2026-12-08

### Added

- Multi-chunk unfiltered reads: chunked v3 layouts with chunk dims
  dividing the dataset dims exactly (at most 64 chunks, single leaf
  B-tree) resolve via `Dataset.Parse_Chunk_Node` and
  `Groups.Resolve_Chunk_List` (mask zero, aligned origins, equal
  sizes, sorted non-overlapping children, zero terminator).
  `read_dataset` scatters any rank generically row-wise with order
  defense; single-chunk keeps its contiguous fast path.
  `Groups.Resolve_Chunk_List` probes the node in two steps so small
  files never trip exact reads past EOF. Partial-edge, over-cap,
  filtered, and sparse maps report `Unsupported`.
- AUnit `Chunked` suite (6 routines, 44 total); E2E h5import chunked
  match plus h5py single/multi rank-1/rank-2 matches and filtered
  refusal (26/26).

## [0.6.0] - 2026-12-08

### Added

- Single-chunk reads: chunked v3 layouts with chunk dims equal to
  the dataset dims resolve through the v1 chunk B-tree
  (`Dataset.Parse_Single_Chunk_Node`, `Groups.Resolve_Single_Chunk`);
  multi-chunk and filtered datasets report `Unsupported`.
  `Groups.Read_Header` drops NIL padding so modern headers parse.
- AUnit `Chunked` suite (4 routines, 42 total); E2E single-chunk
  round trip against h5py plus multi-chunk refusal (24/24).

## [0.5.0] - 2026-12-08

### Added

- Write path: `Hdf5_Spot.Writer` encoders (v2 superblock with Jenkins
  lookup3 checksum, one-link group header/B-tree/SNOD/heap, v1
  dataset headers) plus `Groups.Create_Dataset_File` orchestration
  (layout planning with wrap checks, drift checks, streamed value).
  C API: `hdf5_write_dataset_file` (existing codes reused, none new).
- Examples `write_dataset` (Ada) and `e2e_c_write` (C); E2E
  round-trip (write → h5dump/h5ls/h5py verify → byte-identical
  read-back).
- AUnit `Writer` suite (10 routines, 38 total): checksum vector,
  byte-exact encoders parsed back by the reader units, layout plan,
  refusals, temp-file round trip.

## [0.4.0] - 2026-12-08

### Added

- Scalar attribute reads: `Hdf5_Spot.Attributes` (SPARK, message
  0x000C versions 1/2/3, LE integer/float, rank-0 dataspaces) plus
  `Groups` orchestration (bounded listing, exact-size value reads,
  Not_Found for missing names, Unsupported for unreadable data).
- C API: `hdf5_list_attrs`, `hdf5_attr_size`, `hdf5_read_attr`
  (existing codes reused, no new ones) and header declarations.
- Object-header continuation following in `Groups.Read_Header`
  (bounded: 4 blocks, 4 KiB image), normalizing modern files for
  every walker; `read_dataset` now reads through it too.
- Examples `list_attrs`, `read_attr`.
- E2E attribute fixtures (`tests/make_attr_fixtures.py`, h5py
  `libver='earliest'`): listings and values diffed against
  `h5ls`/`h5dump`, string/array refusals, C smoke attr checks.
- AUnit `Attribute` suite (12 routines, 29 total).

### Fixed

- AUnit suites declare test cases at package-body level:
  `Add_Test` keeps an `Unchecked_Access`, so function-local cases
  dangled and crashed the runner with zero output. All four suites
  use body-level cases now.

## [0.3.0] - 2026-12-07

### Added

- Old-style group traversal: `Hdf5_Spot.Symbol` (symbol-table message,
  B-tree v1, SNOD, local heap, heap names) plus `Hdf5_Spot.Groups`
  orchestration (bounded listing, `/a/b` path resolution, Not_Found).
- C API: `hdf5_list_names` (+ `HDF5_NOT_FOUND` = 13, appended so existing
  codes are stable) and the public `include/hdf5_spot.h` (documents the
  `adainit`/`adafinal` requirement for static linking).
- Examples `list_group`, `read_dataset` (raw elements to stdout).
- E2E oracle (`tests/e2e_oracle.sh` + `tests/e2e_c_smoke.c`): `h5import`
  fixtures (LE int, nested LE float, BE, chunked), listings and bytes
  diffed against `h5ls`/`h5dump`, C smoke through the public header.
- AUnit `Symbol` suite (6 routines, 23 total).

### Fixed

- Version-1 object-header prefix is 16 bytes (was 12); messages are
  8-byte aligned with padding in the stored size.
- Version-0 superblock root resolves through the root symbol-table
  entry's header address (was: name offset).
- Version-3/4 contiguous layout is `version, class, address` (no
  dimensionality byte); dataspace dimensions are length-sized,
  currents-then-maxima.
- `Read_At` at offset 0 and header reads near EOF: prefix-first
  sizing; new `Not_Found` error kind.
- Scorecard action SHA corrected (v2.6.0).

### Added

- AUnit suites (`Superblock`, `Streaming`: 11 routines) with a text
  reporter runner; `alr test` builds and runs them.
- Three single-file examples: `open_info`, `read_chunk`, `stream_sum`.

### Fixed

- `Stream_File.Read_At` at offset 0 raised `Constraint_Error`
  (`Positive_Count (0)`); index now advances in 64 bits. Regression
  covered by the `zero-offset read` routine.

## [0.1.0] - 2026-12-07

### Added

- Phase-1 subset scaffold: `Hdf5_Spot` root types, `Superblock` (v0/v2/v3),
  `Dataset` (v1 object-header walk, contiguous LE locate, streaming plan),
  `Stream_File` backend, `Writer` API shape, `C_API`
  (`hdf5_open/close/read_at/superblock/last_error`).
- Governance set: README, SPECIFICATION, DESIGN, ROADMAP, MAINTAINERS,
  GOVERNANCE, CITATION.cff, SECURITY, AGENTS, THIRD_PARTY_NOTICES,
  project ontology, CI (pre-commit gate, build-test-prove, sast,
  Scorecard).
