# Roadmap

Silver is the starting point, not the end state. Tests ship from day one.
Each entry below moves the contract in `SPECIFICATION.md` and records the
delta in `CHANGELOG.md` in the same change.

## Works today (v0.18.0)

- Superblock parse: versions 0/2/3, sizes of offsets/lengths 2/4/8.
  Superblock v2 write with Jenkins checksum.
- Object-header v1 and v2 walks (16-byte v1 prefix or `OHDR` flags,
  optional times/phase fields, packed 4-byte messages, per-message
  creation order), `OCHK` continuations, Jenkins chunk checksums,
  bounded normalized image.
- Dataspace v1/v2 rank 1..8 (length-sized dims), LE integer/float
  datatype, compact, contiguous, and unfiltered/filtered chunked
  layouts (v3/v4/v5), modern chunk indexes (Single Chunk and unpaged
  Fixed Array), and committed datatype/dataspace references. Shuffle/deflate chunk filters via
  the C `zlib` shim (pipeline v1 and v2, mask zero, 1 MiB logical
  chunk cap), dataset locate with a validated chunk map plus stored
  sizes. Chunked reads stream through `Hdf5_Spot.Chunks` with no
  chunk-count cap, any v1 B-tree depth, partial-edge chunks, sparse
  holes with fill values, and unfiltered chunks above 1 MiB copied in
  bounded segments.
- Group traversal: old-style symbol-table/B-tree v1/SNOD/local heap;
  new-style compact Link Info + Group Info + hard Link messages
  (OCHK-aware); and dense storage through the fractal heap + v2
  B-tree name index (type 5). Dense iteration streams without a
  count cap via cursors, and path lookup descends by Jenkins hash;
  `List_Group` stays a bounded 256-link convenience array. Soft/
  external links and filtered heaps are refused.
- Attribute reads: message 0x000C v1/v2/v3 (v3 9-byte header), scalar
  LE integer/float values with v1/v2 scalar dataspaces; compact and
  dense storage. Dense attributes stream without a count cap through
  the heap + type-8 name index, including creation-order-tracked
  sets; huge attribute objects are named/located and their values
  stay `Unsupported`. `List_Attributes` is a bounded 64-entry
  convenience array.
- Multi-dataset nested-group file creation (v2 superblock, one
  header per group, B-tree/SNOD/heap per group, contiguous
  datasets, streamed values), verified by h5dump/h5ls/h5py and a
  byte-identical read-back plus the differential compat oracle
  (Ada/C/h5py producers crossed with our/h5dump/h5py readers).
- Creation-time scalar attribute writes (v0.8.0): 0x000C version-1
  messages inline in root, group, or dataset headers; little-endian
  integer/float values. Verified through our reader, h5dump and
  h5py, with Ada/C producers byte-identical.
- Chunked writes (v0.9.0): one chunk B-tree leaf per dataset, exact
  division, at most 64 chunks, 1 MiB per chunk. v3 chunked layout
  plus row-major keys; the caller's row-major value is scattered
  into equal-sized payloads. Mixed contiguous/chunked files verified
  through our reader, h5dump, h5ls and h5py, with Ada/C producers
  byte-identical.
- Filtered chunk writes (v0.10.0): version-1 pipeline messages with
  shuffle, deflate, or shuffle+deflate; per-chunk stored sizes drive
  the B-tree keys and payload addresses, so deflate may expand a
  chunk while the mask stays zero. Verified through our reader,
  h5dump, h5ls and h5py, with Ada/C producers byte-identical and a
  1 MiB incompressible fixture crossing the stored-size cap.
- Streaming element reads, `read_dataset` and `read_attr` to stdout,
  `write_dataset` to new files.
- C API: `hdf5_open`, `hdf5_close`, `hdf5_read_at`, `hdf5_superblock`,
  `hdf5_last_error`, `hdf5_list_names`, `hdf5_list_attrs`,
  `hdf5_attr_size`, `hdf5_read_attr`, `hdf5_write_dataset_file`,
  `hdf5_write_multi_file` (+ `include/hdf5_spot.h`).
- AUnit suites (105 routines) via `alr test`; E2E oracle
  (`tests/e2e_oracle.sh`, 150 checks) green against `h5import` +
  `h5py` fixtures, our own written files, chunked/filtered fixtures,
  and `libver='latest'` fixtures (v2 headers, compact/OCHK groups,
  track-order/times, dataspace/filter v2, Single Chunk and Fixed
  Array, compact/dense groups up to 30,000 links with nested indirect
  heaps, 1,001 dense attributes, a huge attribute, corrupted heap/
  B-tree checksums, and chunk indexes: default multi-level v1 trees,
  paged Fixed Arrays, Extensible Arrays with secondary/paged blocks,
  v2 B-tree chunk indexes, partial edges, sparse fill values,
  >1 MiB unfiltered chunks, and corrupted FA/EA/BT2 headers).
- Chunked writes scale up: partial-edge chunks store the full chunk
  with a zeroed edge; v1 chunk B-trees are built bottom-up with
  streamed per-leaf/per-level metadata, so a dataset may hold up to
  100,000,000 chunks and depth 4 without a chunk pool or whole-tree
  image; filtered chunks are compressed once during the payload pass;
  and contiguous values above 1 MiB stream from the caller pointer.
- Old-style (symbol-table) groups stream through an unbounded cursor:
  300- and 10,000-link fixtures list in lexicographic order, path
  lookup descends the B-tree by key, the C listing reports the exact
  total, and corrupt depth/node/child-level cases are refused.
- Compact datasets read their inline bytes from the caller's header
  image (v1 and v2 headers, tested at 65,523 bytes); committed
  datatypes resolve through the target header in both header
  versions, including scalar and dense attributes, with corrupt/
  SOHM/cycle negatives refused.
- Differential compat oracle (`tests/compat.sh`, 101 checks, CI
  `compat` job) green: Ada/C/h5py producers (including latest-format
  and dense storage) crossed with our/h5dump/h5py readers, plus the
  C streaming-count check.
- `gnatprove --mode=silver --level=2 --checks-as-errors=on` clean.

## Does NOT work yet

Filtered fractal heaps, indirect-root or multi-block dense heaps,
name indexes deeper than one leaf, links beyond the current object
caps, SOHM heap references, compact-link groups above 256 links,
true per-chunk streaming, chunks above 1 MiB, big-endian data,
variable-length/compound/enum datatypes, attributes on existing
files, and symbolic links. Reads of unsupported structures return
`Unsupported`, never a misread; the writer refuses them before
emitting a byte.

### Chunked write gaps (v0.18.0 -> next chunk milestone)

- **Larger object counts.** More than 8 datasets, more than 15 links
  per group, and more than 7 explicit groups need a larger metadata
  policy. Dense link storage removes the single-SNOD limit at nine
  links; object-count growth is still scheduled. Chunk counts are
  already streamed up to 100,000,000 per dataset.
- **True per-chunk streaming.** A chunk is still gathered into one
  bounded buffer (at most 1 MiB); unfiltered chunks above 1 MiB would
  need segment-wise payload writes and B-tree address planning.
- **Continuation-block emission.** Headers stay under 4 KiB; larger
  headers need continuation blocks and free-space handling.

### Attribute write gaps (v0.8.0 -> next attribute milestone)

- **Append/rewrite on existing files.** The writer is single-shot;
  adding an attribute to an existing object needs header growth or
  relocation plus free-space handling.
- **Continuation-block emission.** Attributes are inline only, and
  the 4 KiB per-header cap keeps that true. Readers already follow
  other writers' continuations.
- **Dense/fractal-heap attribute storage** for sets larger than the
  single-block/depth-0 ceiling (multi-block heaps and deeper indexes).
- **Array, string, enum, compound, variable-length, and big-endian
  attribute values** (scalar little-endian integer/float only).
- **Shared datatype/dataspace references** inside attribute
  messages.

### Read coverage still to come (v0.20.0+)

Each of these is one milestone, promoted from `Unsupported` only
with its own oracle fixtures:

- **Dense storage writes beyond one block**: indirect-root heaps,
  multiple direct blocks, deeper name indexes, and filtered heaps
  (v0.19.0 wrote the single-block/depth-0 subset).
- **SOHM heap references**: shared version 3 type 1. Fixtures need a
  libhdf5 writer with shared-message indexes enabled.
- **Committed dataspaces**: decode/resolve is present, but libhdf5
  2.0 has no `H5Scommit`; E2E needs a producer or a hand-built file.

## Phases (v0.18.0 complete)

- v0.5.0: write path (v2 superblock + one contiguous dataset per
  file), layout planner, three structural lessons (K-sized nodes,
  heap free block, padded sizes), write/read examples, h5dump
  round-trip E2E, one more C API function (no new error codes).
- v0.6.0: single-chunk unfiltered reads (chunked v3 layout +
  v1 B-tree fast path, NIL padding dropped in header normalization).
- v0.6.1: multi-chunk unfiltered reads (exact division, single
  leaf B-tree, 64-chunk cap, generic rank scatter with order and
  overlap validation).
- v0.6.2: chunk filters (shuffle, deflate) via a C `zlib` shim
  outside the SPARK boundary.
- v0.7.0: multi-dataset and nested-group writes (planner and encoder
  generalization of the v0.5.0 single-dataset path; still contiguous
  little-endian integer/float values only).
- v0.8.0: attribute writes (creation-time scalar little-endian
  integer/float `0x000C` messages mirroring the v0.4.0 read subset,
  inline headers up to 4 KiB; append and dense storage tracked
  above).
- v0.9.0: chunked writes (chunked layout and chunk indexing on
  write, unfiltered and exact-division, verified against the v0.6.0
  read path; single-shot, streaming later).
- v0.10.0: filtered chunk writes (shuffle/deflate, version-1
  pipeline message, stored-size-driven B-tree keys, two-pass
  compression; single-shot, >1 MiB streaming later).
- v0.11.0: modern-format read coverage — version-2 object headers
  and checksums, compact new-style groups, dataspace/filter v2,
  Single Chunk and Fixed Array indexes, compact attributes. Dense
  storage and the remaining modern indexes stay `Unsupported`.
- v0.12.0: dense group/attribute reads — full unfiltered fractal
  heap (tiny/managed/huge IDs, nested indirect blocks) and version-2
  B-tree (types 1/5/8, derived pointer widths, arbitrary depth up to
  64), streaming cursors, hash-directed lookup, uncapped C listing.
  Dense writes and filtered heaps stay out of scope.
- v0.13.0: large chunked reads — streaming chunk cursor with no count
  cap, v1 B-tree any depth, Implicit, paged/unpaged Fixed Array,
  Extensible Array (secondary/paged blocks), v2 B-tree types 10/11,
  partial edges, sparse fill values, >1 MiB unfiltered streaming.
- v0.14.0: naming release — project, Ada package, Alire crate, GPR,
  source files, C header, C functions, and C error constants renamed
  from `HD5` to `HDF5`. No behavioral change; the pre-1.0 C ABI break
  is documented in `CHANGELOG.md`.
- v0.15.0: old-style group parity — unbounded symbol-table cursor,
  exact count pass, key-directed path descent, C listing exact total,
  byte-derived node caps, and 300/10,000-link differential fixtures.
- v0.16.0: read parity remainder — compact datasets, committed
  datatype/dataspace references, dense shared attributes,
  caller-buffer header caps, and the `Hdf5_Spot.Shared` decoder.
- v0.17.0: writer scale-up — partial-edge chunks, multi-leaf/deep v1
  chunk B-tree (5,000 total chunks, 1 MiB metadata), and values above
  1 MiB streamed from the caller pointer.
- v0.18.0: streamed chunk metadata — per-leaf/per-level writing, any
  depth up to 100,000,000 chunks per dataset, headers encoded after
  the payload pass, and one-pass filtered chunks.
- v0.19.0: dense/fractal-heap writes for groups and attributes —
  version-2 headers, compact links, one managed direct block,
  depth-0 type-5/type-8 name indexes, empty groups, 64 attributes per
  object and 256 per file.
- v0.20.0: object-count growth (more datasets, groups, and links) and
  multi-block dense heaps with deeper name indexes.
- v1.0.0: stabilized C ABI, proof level above Silver on the parsing core,
  500 TiB streaming soak tests.

## Non-goals (v1 horizon)

Parallel I/O, virtual datasets, user-defined filters, language bindings
beyond C.
