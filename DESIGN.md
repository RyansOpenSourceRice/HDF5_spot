# DESIGN — hdf5_spot v0.18.0

Audience: the next maintainer re-deriving the architecture. `SPECIFICATION.md`
is the contract; this file is the reasoning. `ROADMAP.md` is the direction.

## Naming (v0.14.0)

v0.14.0 is a naming release, not an architecture change. The crate,
Ada package, GPR, source files, C header, C functions, and C error
constants all use the HDF5 prefix now. Reader and writer behavior, the
SPARK layering, and the proof obligations are unchanged; the rename
exists so the project name matches the file format it implements. The
Ada package is `Hdf5_Spot` and the C entry points are `hdf5_*`.

## Why streaming-first

HDF5 files in the wild range from kilobytes to hundreds of terabytes.
A library that loads whole files fails exactly where the format matters
most. Every parse therefore takes a caller-owned chunk plus an absolute
64-bit offset, and every element read is a caller-planned segment
(`Dataset.Next_Segment`). The 500 TiB goal is a design input now, not a
later retrofit: fixed-size scratch buffers, no per-element allocation,
offset arithmetic guarded against 64-bit wrap in the SPARK contracts.

## Why the SPARK boundary sits where it does

- `Hdf5_Spot`, `Superblock`, `Dataset`, `Object_Header`, `Links`,
  `Fixed_Array`, `Symbol`, `Attributes`, `Dense_Write`: `SPARK_Mode
  => On`; `Writer` is On except for the version-2 dense encoders and
  the two multi-file planners, which are Off with contracts (v0.19.0,
  documented below).
  Pure buffer math, provable at Silver today, higher levels later.
- `Stream_File`: `SPARK_Mode => Off`. It wraps `Ada.Streams.Stream_IO`,
  which is outside the SPARK subset. It does no parsing — it moves bytes
  into caller buffers and converts OS failures to `Error_Kind`.
- `Groups`: `SPARK_Mode => Off`. It orchestrates I/O between SPARK
  parsing steps (header size probe, exact block read, parse, repeat).
  Every address is range-checked before the read that uses it, cycles
  are cut by requiring each child level to be exactly one less than its
  parent and by `Max_Tree_Depth`. The walk logic is
  straight-line and bounded; the proofs stay where the byte-level
  invariants live (the `Symbol` parsers).
- `C_API`: `SPARK_Mode => Off`. C pointers, NUL-terminated strings, and
  a process-global error text cannot be expressed in SPARK. It only
  marshals; every wrapper catches all exceptions so none cross into C.

This is the same thin-shim discipline as the operator's `pcapng_in_ada`
reference: unprovable surface area is minimized and fenced, the core
stays provable.

## Why platform-agnostic Ada with a Linux x86_64 baseline

The parsing core uses only Ada 2022 and `Interfaces`, with no
endianness, word-size, or OS assumptions beyond "8-bit bytes". The one
platform-sensitive point is `Stream_IO.Count` width for 64-bit seeks;
Linux x86_64 (64-bit counts) is the verified baseline, and any 64-bit
Ada target is expected to work. Narrow-count targets would surface as
`Bad_Offset`, never as silent truncation. No POSIX or Win32 calls exist
in the tree.

## Why the writer landed single-shot in v0.5.0

The stub shapes published since v0.1.0 froze the ABI that C callers
program against; v0.5.0 fills them in for one contiguous dataset per
file (see "Why the writer is single-shot with a layout plan" below).
Every emitted byte is oracle-verified — h5dump, h5ls, h5py, and our
own reader must all agree — before any broader write surface (nested
groups, chunked data, attributes on write) is attempted.

## Root-directory budget

Required governance files exceed the 8-file soft budget at the root
(alire/GNAT descriptors, pre-commit, Renovate, license, plus nine
governance documents). The overflow is intentional: the file names are
mandated by the operator's repository standards, and grouping them into
a subdirectory would break contributor expectations. This note is the
documented reason.

## CI job disposition

- `pre-commit` (Betterleaks, Codespell, hygiene): runs, gate.
- `build-test-prove`: runs — `alr build`, `tests.gpr` drivers,
  `gnatprove --mode=silver --level=2 --checks-as-errors=on`.
- `sast` (OpenGrep): runs; Ada is outside its rule coverage, so it
  surfaces findings on workflows, docs, and scripts while GNATprove
  covers the Ada assurance.
- `container` (Trivy): skipped — no container image in this repo.
- `dynamic` (Nyx): deferred — no standalone runtime to probe yet; the
  malformed-input drivers plus the future differential oracle are the
  dynamic surface until a CLI probe exists.
- `reliability` (Plumbline): skipped — no LLM or agent code in this repo.
- Scorecard workflow: runs (pinning and permissions hygiene).

## Why headers are normalized before parsing

`Read_At` is exact: short reads are corruption, not partial results.
Object headers near end-of-file are shorter than any fixed window, so
every header read is two-step — 16-byte prefix for the message-area
size, then exactly that block (capped at the caller's buffer length,
else Unsupported; `Max_Header_Image` = 69,632 is the convenience
default). The walkers additionally tolerate short chunks with
`Truncated`, so a prefix-sized slice never misparses.

Modern writers spill messages into continuation blocks (h5py puts
even small attribute sets and the symbol-table message there), so
the Groups reader follows message 0x0010 (bounded: 8 blocks, image
capped by the caller's buffer) and assembles one normalized image — synthesized v1
prefix, 8-byte aligned messages — before any walk runs. Every parser
(`Symbol`, `Dataset`, `Attributes`) therefore sees a single uniform
shape and stays continuation-oblivious; the one choke point carries
the bound and the cycle cut. Continuation pointers decode with the
superblock's offset/length sizes, and malformed pointers are
`Bad_Offset`, never followed blindly.

## Format lessons (against real files, not memory)

Four places where the first implementation encoded folklore and the
E2E oracle against `h5import` output corrected it. Each is pinned by a
fixture or an AUnit case, not by recollection:

- Version-1 object headers have a 16-byte prefix (a second reserved
  word follows the size field) and messages are 8-byte aligned with
  padding counted in the stored size.
- A version-0 superblock ends with a full symbol-table *entry*; the
  root header address is its second field, not a trailing address.
- Version-3/4 contiguous layout messages are `version, class, address,
  size` — no dimensionality byte (that belongs to versions 1/2).
- Version-1 dataspace dimensions are length-sized, all current sizes
  first, then all maxima; permutation indices are rejected.
- Attribute messages live twice: inline and in continuation blocks.
  The first h5py fixtures proved the reader had to follow message
  0x0010 before any attribute work — the symbol-table message rides
  in the continuation too, so group traversal needed it as well.
- Version-3 attribute messages add a charset byte after the size
  fields (12-byte fixed header, not 8); versions 1 and 2 differ only
  in field padding.

## Why AUnit cases live at package-body level

`AUnit.Test_Suites.Add_Test` keeps `T.all'Unchecked_Access` to the
case object. Function-local cases dangle after `Suite` returns; the
resulting stack reuse crashed the runner with zero output (the text
reporter only prints at the end, which hid the location for a full
bisect). Every suite therefore declares its cases at package-body
level, where they live for the program. Heap allocation would also
work but diverges from the surrounding suites for no gain.

## Why the writer is single-shot with a layout plan

v0.5.0 writes exactly one contiguous dataset per file in a single
call: `Groups.Create_Dataset_File` validates everything upfront,
`Writer.Plan_Dataset_File` assigns every address with wrap checks,
encoders fill one metadata image (superblock, group header, B-tree,
SNOD, heap, dataset header), the image goes out in one write, and
the value streams in `Max_Read_Chunk` pieces. No partial headers are
ever possible: the drift checks after each encoder (`Last + 1`
against the plan) turn any size mismatch into an error instead of a
corrupt file, and the plan itself is byte-asserted in AUnit.

Three format facts only the oracle could have taught:

- B-tree and SNOD nodes have K-fixed sizes, not entry-sized ones.
  Readers load the K=16 internal B-tree size (544 bytes) and 2K SNOD
  entries with the K=4 leaf default (328 bytes); smaller nodes read
  as truncation past end-of-file. The writer emits exactly those
  sizes with zeros after the one valid entry.
- A heap with no free space is spec-legal (undefined free-list
  head) but libhdf5 rejects it in practice ("bad heap free list").
  The writer always appends one 16-byte free block and points the
  head at it, mirroring h5py files.
- Stored message sizes count padding (h5import-style), so the
  writer emits padded sizes (datatype 16/24, layout 24); every
  real reader aligns advances and parses both conventions.

The value buffer is caller-owned and capped at 1 MiB in the C call
(`HDF5_NO_SPACE` above it); true streaming writes with no cap are
future work. Unsigned integers reuse the fixed-point layout with a
clear order byte — bytes exact, display class signed — rather than
growing a second encoding path before any reader needs it.

## Why single-chunk reads need no chunk iterator

v0.6.0 resolves only the case where chunk dims equal dataset dims:
the layout's dimensionality is rank+1 (last dim is the element size),
the v1 chunk B-tree (node type 1) holds one entry with filter mask
zero and all-zero offsets, and the child address is the whole dataset.
A 512-byte B-tree prefix suffices (worst case 192 bytes for rank 8),
so the resolver never needs the full node size or K value. Multi-chunk
shapes refuse at layout time when chunk dims differ, or at node time
when the used count or terminator disagrees — never a misread. Two
oracle facts made this possible: h5py pads modern headers with a 128-byte
NIL message (dropped in `Read_Header` normalization so the 120-byte
parser limit stands), and chunked B-tree keys are always
size(4)+mask(4)+offsets((D+1)*8) with a zero-sized terminator key.

## Why multi-chunk needs exact division and a chunk map

v0.6.1 lifts the v0.6.0 equality rule (chunk dims equal dataset
dims) to divisibility: every chunk dim divides its dataset dim, so
all chunks share one byte size and the grid is complete (no partial
edges). The B-tree must be a single leaf (level 0, type 1) with 1 ..
64 entries whose count equals the grid volume; each key carries
size, zero mask, Rank+1 offsets (last always zero), and a defined
child, followed by a zero-sized terminator. The parser checks
alignment (`origin mod chunk = 0`), bounds, equal sizes, sorted
order (B-tree order is row-major, so sorted implies no duplicates),
and pairwise non-overlap — a corrupt map refuses instead of
misreading. The 64-chunk cap keeps the node in one 8 KiB prefix
(worst case 5660 bytes for rank 8) and the O(N-squared) overlap
check trivial; larger trees stay Unsupported for a later milestone
with real B-tree descent. Filters still force Unsupported at locate
time, before any map work.

Reassembly is row-wise in the caller (`read_dataset`, outside
SPARK): for each outer position it gathers the G_Last last-dim
segments from the grid, verifying each entry's origin against the
computed grid before reading. Rank 1 degenerates to concatenation;
single-chunk keeps its contiguous fast path (one address, no
scatter). Two oracle facts carried over: h5import 4x6/2x2 and h5py
8x8/4x4 both present single-leaf maps with sorted origins, and
filtered h5py files (gzip) were refused by the pipeline message
before the map ran; v0.6.2 parses them (see below).

## Why multi-file planning stays in SPARK and I/O in shims

v0.7.0 generalizes the v0.5.0 single-file planner: the group table
is root plus explicit and implicit parent groups (total including
root at most 8), datasets sort by full path bytes, children sort by
last-component name bytes (HDF5 name order). Each group keeps one
B-tree node (the K=16 internal sizing, 544 bytes) with a single SNOD
child; the B-tree key is the heap offset of the last link (h5py
emits the greatest offset, not the first — single-link files keep
8 either way). Subgroup SNOD entries use cache type 1 with the
child B-tree/heap addresses; dataset links stay cache type 0. Heap
segments pack NUL-terminated names (8-byte prefix, padded names,
one 16-byte free block). Dataset headers reuse the v0.5.0 encoders
(dataspace without maxima, LE integer/float, contiguous v3);
float messages carry precision - 1 in bytes 2-3 (31 for f32,
63 for f64 — a latent v0.5.0 bug caught by h5py's "mantissa and
sign positions overlap" error, fixed here). Addresses assign in
table order (groups, headers, values back-to-back); drift checks
after every encode turn planner/encoder skew into errors instead
of corrupt files. Bounds (8 groups, 8 datasets, 256-byte paths,
64 KiB metadata, 1 MiB per value) are bounded subsets of
spec-unbounded structures for proof and streaming; over-cap
shapes stay Unsupported.

## Why attributes are creation-time only (v0.8.0)

HDF5 stores attributes as object-header messages (0x000C). A small
set lives inline in the object's own header; when it does not fit,
the header grows through continuation messages (0x0010) pointing at
more header blocks; a large set switches to dense storage (fractal
heap plus a B-tree). The reader already covers the first two forms
(it follows and normalizes continuations) and refuses dense storage
honestly. The writer implements the first form only.

The writer is single-shot: every file is created from scratch, and
there is no free-space manager. Appending an attribute to an
existing object is therefore not a byte append but an allocation
problem (find or extend a header block, rewrite addresses, update
free space), which the v0.8.0 milestone deliberately leaves out.
That gap is listed in ROADMAP.md as the next attribute milestone.

The inline subset is bounded so one object header never needs a
continuation: at most 8 attributes per object, names of 1..255
bytes, scalar values of at most 64 bytes, one message at most
1 KiB, one header image at most 4 KiB. The planner resolves each
target after the group/dataset tables are sorted (root is group 1),
rejects unknown targets and duplicate names, and adds each
message's encoded size to the owning header. Address assignment
then uses those sizes, so every later header, heap, and value
address shifts consistently.

Message layout mirrors the reference stack byte for byte (verified
against h5py/libhdf5 output): version 1, name size including the
NUL terminator, datatype, scalar dataspace, value, with each field
padded to 8 and the stored message size including that padding. The
datatype reuses the dataset encoder's 16-byte integer / 24-byte
float encoding, which h5dump and h5py already accept for datasets.
Ada and C producers run the same planner and emit identical files
(`tests/compat.sh`).

The new proof obligations are kept small the same way as the
planner: `Attribute_Message_Size` and `Same_Name` are total
functions that clamp their inputs (the encoder validates
separately), and `Place_Multi_Attrs` re-checks resolved table
indices before indexing the attribute rows. A cold gate run after
v0.8.0: flow 299 checks, Silver 1,951 checks, zero unproved, peak
engine RSS 1.2 GiB.

## Why chunked writes are single-shot and unfiltered first (v0.9.0)

HDF5 treats chunking as a dataset-creation property (h5py `chunks=`,
libhdf5 `H5Pset_chunk`) and the filter pipeline as a separate
property/message. v0.9.0 therefore extends `Dataset_In` and
`struct hdf5_dataset_spec` with `chunk_rank`/`chunk_dims` instead of
adding a create call, and implements the chunk layout and index
before any filter encoder. Readers already accept other writers'
shuffle/deflate chunks; writing them is a later milestone, not a
missing read.

The emitted subset is exactly what `Dataset.Parse_Chunk_Node`
accepts: v3 chunked layout (`ver, class, dim = Rank+1, btree
address`, then one 4-byte chunk size per dimension plus the element
size), and one leaf B-tree (type 1, level 0). Chunk dims divide their
dataset dims exactly, so every chunk has one byte size and the grid
is complete. Non-dividing or partial-edge shapes stay `Unsupported`,
matching the reader's refusal rather than writing a file the library
cannot read back.

The node size was the one fact memory could not settle, so it was
measured: h5py places the first chunk immediately after the node,
and the distance equals `24 + 64*(key + 8) + key` with
`key = 8 + (Rank+1)*8` (rank 1 = 2,096 bytes, rank 2 = 2,616, rank 8
= 5,736). That is the default v1 chunk B-tree: 2K entries with K=32,
i.e. the same 64-chunk bound the reader enforces. Keys store element
origins; libhdf5's `H5D__btree_new_node` initialises the trailing
right key to `scaled origin + 1` per dimension, which is the grid's
right edge. The writer emits that right edge (dataset dims, element
size for the last dimension) instead of h5py's history-dependent
stale value; h5py and h5dump read the result, and the compat oracle
keeps it honest.

Values stay one logical row-major buffer, like `H5Dwrite` with the
default all-selection. `Groups.Write_Chunked_Value` scatters rows
(last dimension contiguous) into a fixed 1 MiB staging buffer and
writes each equal-sized payload back-to-back, the exact inverse of
`read_dataset`'s row-wise gather. The planner sizes one extra leaf
per chunked dataset (up to 5,736 bytes), which is why the metadata
budget moved from 16 KiB to 64 KiB: eight rank-8 chunked datasets
need about 46 KiB of nodes alone. Everything else — address
assignment, drift checks, the 1 MiB per-value cap — is the v0.7.0
machinery unchanged.

One C-ABI consequence: `struct hdf5_dataset_spec` grew at the end, so
callers must zero-initialise it (a zero `chunk_rank` means
contiguous). Our own C tests gained the missing `memset`, and a
nonzero invalid rank is refused rather than guessed.

The proof needed one shape change worth recording: indexing the node
with an absolute cursor (`P`) and an invariant that `P` stays inside
the node made the prover re-derive a multiplication for every write,
and the overflow checks stayed unproved. A relative cursor with a
bounded subtype (`Off in 0 .. 6_000`) plus a "room for one entry"
check turns each write into `Start + Off + constant` and discharges
locally. A cold gate after v0.9.0: flow 314 checks, Silver 2,162
checks, zero unproved, peak engine RSS 2.9 GiB (hard cap 6 GiB). The
peak grew because chunk encoders add per-entry VCs; it stays bounded
by the same `ulimit -v` that protects the machine.

## Why filtered chunk writes reuse the reader's measured form (v0.10.0)

The filter pipeline is a separate dataset-creation property, so
v0.10.0 extends `Dataset_In`/`struct hdf5_dataset_spec` with
`chunk_filter`/`chunk_level` rather than adding a create call. The
on-disk shape was decoded from an h5py `shuffle+gzip` fixture, not
guessed: message `0x000B` **version 1**, `ver, nfilters, 6 reserved`
then per filter `id, name_len=8, flags=1, nvalues=1`, the standard
NUL name padded to 8, and one 4-byte client value padded to 8 (element
size for shuffle, level for deflate). One filter makes a 32-byte body
(40 with the message header), shuffle+deflate 56 (64). Order is
shuffle then deflate; readers reverse it.

Two facts set the rest of the design. First, the chunk B-tree key's
size field is the **stored** size, and libhdf5 keeps the mask at zero
even when deflate expands incompressible data (measured: 267 stored
for a 256-byte random chunk). Second, payloads are back-to-back by
those stored sizes with no alignment. The writer therefore cannot
derive addresses from the logical chunk size; it needs every chunk's
stored size before the metadata image is written. `Groups.Chunk_Value`
gathers each chunk from the caller's row-major buffer once to measure
(`To_File = False`) and again to write, applying the same
deterministic zlib calls. `Plan_Multi_File` takes a
`Chunk_Store_Array`, sorts it alongside the dataset rows, and computes
payload addresses as prefix sums; the B-tree encoder just writes the
precomputed stored size and address. Three bounded ~1 MiB buffers
(logical, shuffled, stored) replace any staging of whole datasets.

The read side needed one honest widening: a filtered chunk's stored
size may exceed the logical 1 MiB by `compressBound` overhead, so
`Max_Stored_Chunk = Max_Read_Chunk + 4_096` (newer zlib: +333;
older: at most +1,061). The chunk map's overlap check already handled
varying filtered sizes. The 1 MiB incompressible gzip fixture also
exposed a pre-existing reader bug: a rank-1 single-entry B-tree node
is 60 bytes, and `Resolve_Chunk_List` rejected anything under the
64-byte probe length. The guard now only rejects nodes larger than
the read buffer; the 64-byte probe covers the small node.

The C ABI grew again at the end (`chunk_filter`, `chunk_level`; zero
means no filter), so the zero-initialisation rule from v0.9.0 still
holds and an invalid filter/level is refused. A cold gate after
v0.10.0: flow 323 checks, Silver 2,270 checks, zero unproved, peak
engine RSS 2.3 GiB (hard cap 6 GiB). The new planner arrays are
fixed-shape (8 datasets x 64 chunks), so the proof grew only by the
filter and prefix-sum obligations.

## Why the proof gate bounds unrolling and splits the planner

The first v0.7.0 Silver run took the machine down: a single
`gnatwhy3` engine reached ~15 GiB RSS with 1 GiB free, and the box
swapped out. gnat2why aborts with `Fatal error: out of memory`,
which GNATprove surfaces as `unexpected character 'F'` at `1:1`:
the diagnostic is the first letter of "Fatal", mis-parsed as a
source error. `--memlimit` does not help, because it caps provers,
not the front end that builds the formula.

Three causes compounded, and all three are now fixed.

**Static-bound loops were unrolled.** GNATprove unrolls loops with
static bounds. Every `for G in 1 .. Max_Write_Groups` in the
planner (8) and every 256-byte path scan produced a 16-way path
split: one source-level index check became sixteen prover goals.
Profiling a single subprogram showed each check split into 16 VCs
at ~6,000 steps, and the planner took ~14 minutes for that
subprogram alone. Proof switches now include
`--no-loop-unrolling`, and loops whose checks need facts carry
explicit `Loop_Invariant`s (`Valid_Path_Bytes`, `Split_Parent`,
`Copy_Name`, the heap size scans, the chunk-node cursor).

**The planner was one ~700-line procedure.** Even without the
splits it generated a 12 MiB formula. It is now a sequence of
phases (`Validate_Multi_Inputs`, `Build_Multi_Tables`,
`Sort_Multi_Tables`, `Build_Multi_Children`,
`Size_Multi_Objects`, `Assign_Multi_Addresses`,
`Fill_Multi_Links`) over a `Multi_Plan_State` record whose group,
dataset, and link counts are bounded subtypes. Later phases get
their index bounds from the type instead of re-proving the
builder, the same reason `Finish_Locate` is separate in the
reader.

**Nested record/array writes exploded Why3 terms.** Assigning
`Layout.Groups (G).Links (C).Name` component by component made
every write update a nested 8 x 8 x 256-byte map; `Fill_Multi_Links`
alone reached 33 MiB. Building a local `Child_Array` (or per-group
child rows in `Build_Multi_Children`) and storing it with one
assignment dropped those formulas to 2.9 MiB and 5.2 MiB.
Doing the arithmetic in `Natural` before converting once also
matters: `Buffer_Index` starts at 1, so converting `B - 1` before
adding `Pos` raises `Constraint_Error` on the first byte.

Proof remains bounded: `--steps=20000`, `--ce-steps=1000`,
`--timeout=10`, `--memlimit=2000`. A check that exceeds the budget
reports unproved and fails the gate instead of exhausting memory.
Belt-and-braces, `scripts/prove.sh` runs flow and Silver under a
hard `ulimit -v` (8 GiB by default from v0.18.0; the full project
outgrew the v0.17 6 GiB virtual-address cap while RSS stayed near
2.5 GiB), samples engine RSS into
`proof/logs/`, and leaves Why3 sessions in place so an interrupted
run resumes rather than restarting cold.

One trap worth recording: switches passed on the `gnatprove`
command line replace the project's `Proof_Switches` rather than
adding to them. An early retry therefore ran without the bounded
set even though the project file had it. CI and `scripts/prove.sh`
now pass the full set explicitly, so the effective configuration
does not depend on which entry point is used.

Result on a cold run: flow 266 checks proved, Silver 1,489 checks
proved, zero unproved, peak engine RSS 987 MiB.

## Why modern-format reads are a separate parser layer (v0.11.0)

h5py with `libver='latest'` (measured on h5py 3.16 / HDF5 2.0)
changes more than the header prefix:

- Object headers become `OHDR` v2: flags 0x00/0x01 (1/2-byte chunk
  size), 0x0C with `track_order` (2-byte creation order on every
  packed 4-byte message header), 0x21 with `track_times` (four 32-bit
  timestamps). Messages are packed (`type:1, size:2, flags:1`) with
  no padding, chunk 0 ends in a 4-byte Jenkins checksum, and
  continuation blocks are `OCHK` with their own checksum; the
  continuation length includes both signature and checksum.
- Groups become new-style: Link Info (0x0002) with undefined
  fractal-heap/name-index addresses, Group Info (0x000A), and compact
  Link messages (0x0006). An eight-link group spilled into an 81-byte
  `OCHK` block; twelve links switch to dense storage (defined heap
  and v2 B-tree addresses), which v0.12.0 reads (see below) instead
  of refusing.
- Dataspaces are version 2 (`ver, rank, flags, type`), and filter
  pipelines are version 2 for built-ins (id < 256 omits the name
  field; `02 01 | id | flags | nvalues | level`).
- Chunked layouts are version 5 with a chunk-dimension encoded width
  and an index type. A one-chunk dataset uses Single Chunk (type 1);
  a fixed-dimension multi-chunk dataset uses Fixed Array (type 3,
  `FAHD` + `FADB`, checksums, entries `address | chunk size | mask`).
  Layout v4 uses the variable "unfiltered size + 1" chunk-size width;
  v5 uses Size of Offsets. Implicit, extensible-array, and v2 B-tree
  indexes stay Unsupported.

The reader normalizes v2/OCHK chunks into the existing v1-shaped
image (8-byte aligned messages, fake v1 prefix), so `Symbol`,
`Dataset`, and `Attributes` keep one walker shape. The checksum work
exposed a latent lookup3 bug: the reference loops `while length >
12`, so a length divisible by 12 keeps its last block for the tail
switch *and then* calls `Final`; the old code mixed that block and
finalized a zero tail. A real 6,276-byte `OCHK` checksum pinned the
fix (12-byte vector `0x5E4AA593`, 24-byte `0x9C0ADD53`). Two more
real-format bugs were fixed on the way: attribute message version 3
has a 9-byte header (one charset byte, no reserved bytes), and its
scalar dataspace may be version 2. Attribute Info with a defined heap
address now selects the dense attribute cursor instead of looking
attribute-free.

Caps at that point: chunk 0 plus continuations at most 4 KiB, at most
8 continuation blocks, 64 chunk
entries, 1 MiB logical chunks, and 1 KiB message bodies. The Fixed
Array is accepted only unpaged; a larger array needs data-block pages
and is a later milestone. A cold gate after v0.11.0: flow 388
checks, Silver 2,669 checks, zero unproved, HDF5-toolchain peak RSS
2.2 GiB (hard 6 GiB cap; the script's own sampler also counted a
concurrent unrelated proof job, so the HDF5-only figure is reported).

## Dense storage: measured facts and layering (v0.12.0)

Dense groups and attributes share one infrastructure: a fractal heap
for the records and a version-2 B-tree for the name index. The
reference output was measured with h5py 3.16 / HDF5 2.0 and
`h5debug`, then pinned by the AUnit vectors:

- A type-5 (link name) record is 11 bytes: 4-byte Jenkins name hash +
  7-byte heap ID. A type-8 (attribute name) record is 17 bytes:
  8-byte heap ID + 1-byte message flags + 4-byte creation order +
  4-byte name hash. A type-1 (huge object) record is 24 bytes at
  8-byte offsets/lengths: address + length + huge ID.
- The heap header is 146 bytes, not 143/139: Maximum Heap Size and
  Starting Rows are 2-byte fields, the root address follows at 132,
  and Current Rows is 2 bytes at 140. Direct-block offset width is
  `ceil(MaximumHeapBits / 8)` (4 bytes for the 32-bit group heap,
  5 bytes for the 40-bit attribute heap), which also fixes the
  direct/indirect block header sizes (21 and 22 bytes for the two
  measured heaps). A direct block checksum covers the whole block
  with the four checksum bytes treated as zero, exactly like
  libhdf5; a v2 B-tree node checksum covers the used records and
  pointers, not the allocated node size (a 512-byte node with five
  records and six child triplets places its checksum at byte 127,
  not 508).
- Version-2 B-tree internal nodes store real records, not duplicated
  separators, so in-order traversal emits `child 0, record 0,
  child 1, ...`. Child record-count widths and total-record widths
  are derived: node 512 / record 11 gives leaf/twig/root capacities
  45/24/22, and a depth-2 root uses 1-byte child counts and 2-byte
  totals. Node 512 / record 17 gives 29/18.
- The doubling table's first two rows are the starting block size
  and later rows double; row base is `width * start * 2^(row-1)`.
  A 20,000-link group with 20-character names (about 620 KB of heap
  objects) crossed the nine-direct-row ceiling and populated a
  nested indirect block at row 9 (base 524,288, seven rows, block
  size 131,072), which the reader follows.

Layering keeps the proof bounded: `Hdf5_Spot.V2_Btree` and
`Hdf5_Spot.Fractal_Heap` are pure SPARK-On parsers; `Hdf5_Spot.Dense`
is the SPARK-Off cursor that reads nodes/blocks and resolves heap
IDs; `Groups` dispatches compact, dense, and symbol-table storage.
Name lookup computes the Jenkins hash, descends the type-5/type-8
index without scanning, verifies the actual name bytes, and only
falls back to an equal-hash scan on a real collision. `List_Group`
and `List_Attributes` remain bounded convenience arrays; the cursor
pair and the C listing calls stream, so link/attribute counts are
not capped.

Scale is exercised by the E2E oracle: 30,000 links (depth-3 name
index), 20,000 links with a nested indirect heap, 1,001 dense
attributes, and a 100 KB huge attribute object. The C API lists
30,000 names and 1,001 attributes through `e2e_c_dense`, checking
both `HDF5_NO_SPACE` with the exact total and a full successful
listing.

A cold gate after v0.12.0: flow 521 checks, Silver 3,248 checks,
zero unproved, peak engine RSS 4.4 GiB under the hard 6 GiB cap.
The proof cost grew because the new pure parsers add per-field
checks on file-derived sizes; the strong contracts keep the
traversal in the SPARK-Off cursor out of the proof.

## Dense writes: measured facts and layering (v0.19.0)

The write side mirrors the read-side structures with one managed
direct block and one depth-0 name index per set. Measured with
h5py 3.16 / HDF5 2.0:

- `libver='earliest'` never densifies: twelve links stay in a
  symbol table and twelve attributes stay inline in a version-1
  header. `libver='latest'` writes a version-2 header with
  `ginfo`/`linfo` or `ainfo`; that measurement is why version-2
  header emission is part of the milestone.
- Link heap: ID length 7 (32-bit offset, 16-bit length), width 4,
  start block 512, maximum direct block 65,536, flags 2
  (checksummed direct blocks). Attribute heap: ID length 8 (40-bit
  offset), start 1,024.
- BTHD is 38 bytes; a leaf has a six-byte header, records, then
  a Jenkins checksum over the used bytes (the rest of the node is
  padding). Type-5 records are hash then heap ID (11 bytes); type-8
  records are heap ID, flags, untracked creation order 0xFFFF, then
  hash (17 bytes), sorted by hash.
- FRHP checksums cover the first 142 bytes, BTHD the first 34, and
  FHDB the whole block with its checksum field zeroed.
- libhdf5 accepts a heap whose free-space-manager address is
  undefined even with free space left in the block (read-only and
  `r+`), a B-tree node size of 1,024, a heap start block of 1,024,
  and a version-2 header whose chunk 0 has no NIL gap. Those
  experiments removed the format risk before the encoders were
  wired into the planner.

Policy matches the libhdf5 defaults: up to 8 links keep the
version-1 symbol table, up to 8 attributes stay inline, and empty
groups are new-style with no link messages (an old-style group
needs a non-empty SNOD leaf). A group with 9..15 links (the
8-dataset + 7-subgroup maximum under the current object caps) or a
dense attribute set becomes version-2; links to such a child use
SNOD cache type 0.

`Hdf5_Spot.Dense_Write` is SPARK-On and owns the byte-level
encoders; `Writer` owns the version-2 header, link/attribute
bodies, region sizing, and the planner decisions; `Groups` calls
the encoders in its two header-image builders. The v0.19 planner
formula outgrew the proof budget: with the new sizing and placement
phases inlined, `Plan_Multi_File` peaked above 9 GiB in one
`gnatwhy3` process and was killed. Splitting the sizing code into
five phases and moving the two planners plus the version-2
encoders to `SPARK_Mode => Off` with contracts brought the writer
back under 1 GiB; the phases, the size functions, the policy
predicates, and `Dense_Write` remain On and are proved in their
calling contexts. The encoders also assert their exact byte counts
at run time, and the E2E oracle checks the resulting files with
libhdf5.

A cold gate after v0.19.0: flow 684 checks, Silver 4,110 checks,
zero unproved, project peak engine RSS 964 MiB under the 8 GiB
per-tool cap. The formula peak that forced the planner boundary was
above 9 GiB before the split.

The legacy and
streamed planners share `Place_Group_Header`/`Place_Dataset_Header`
so both emit the same layout. The measured fixture is
`examples/write_dense`: a root group with 15 links, 64 attributes on
one dataset, and 9 attributes each on the root, an empty group, and
a chunked dataset, in both planner modes. h5py, h5dump, h5ls,
h5stat, and this library's reader all agree.

## Old-style groups: measured facts and layering (v0.15.0)

Measured with h5py 3.16 / HDF5 2.0 on default (`libver='earliest'`)
files before the cursor was written:

- Superblock group leaf K = 4, internal K = 16; 10,000 hard links
  produce a depth-2 tree with 95 B-tree nodes, 28 entries in a full
  internal node, 2,499 SNODs, 8 symbols in a full SNOD, and a
  180,224-byte local heap.
- A 300-link group produces a depth-1 tree with a 3-entry root and
  28-entry leaves. Link names are emitted in lexicographic order even
  though B-tree keys are heap offsets; comparisons are by name text.
- Node byte size is `8 + 2*S_Off + (Used+1)*S_Len + Used*S_Off`; SNOD
  size is `8 + Count*(2*S_Off+24)`. With 8-byte offsets/lengths the
  64 KiB budget allows 4,094 B-tree entries and 1,638 SNOD entries,
  far above the default K values but bounded for adversarial files.

The cursor keeps a stack of `(address, level, used, next)` frames
bounded by `Max_Tree_Depth` (64), one B-tree node buffer and one SNOD
buffer at `Max_Node_Bytes` (64 KiB), and a 257-byte heap-name read.
`Next_Link` walks leaves left-to-right and SNOD entries in order; it
never stores a link list. `Open_Links` first counts links by reading
B-tree nodes and 8-byte SNOD heads only, so the C `count` is exact
without a second full name pass. Child levels must be exactly one
less than the parent, which cuts cycles structurally.

Path lookup is key-directed: binary-search the node keys by name,
descend, then scan the selected SNOD. `List_Group` remains the
bounded 256-entry convenience array and is implemented on the same
cursor. Layering: `Hdf5_Spot.Symbol` stays pure SPARK-On for node
arithmetic and header/SNOD parsing; `Groups` stays SPARK-Off for the
I/O and stack traversal.

A cold gate after v0.15.0: flow 551 checks, Silver 3,482 checks,
zero unproved. The sampler is now project-scoped (it matches process
paths against the repository root), so a concurrent unrelated proof
job no longer inflates the reported peak; the project’s peak engine
RSS was 2,181 MiB against the 6 GiB per-tool address-space cap.

## Compact datasets and shared messages (v0.16.0)

Measured with h5py 3.16 / HDF5 2.0 before the code was written:

- A compact layout is message `0x0008`, version 3/4/5, class 0, body
  `03 00 <U16 size> <bytes>`. The bytes sit inline in the object
  header; there is no separate file address and no filter pipeline.
- The largest compact payload libhdf5 writes is 65,531 bytes, but a
  file above 65,523 bytes fails to reopen ("message not aligned"), so
  the readable ceiling exercised by the oracle is 65,523. Creation at
  65,532 is refused outright.
- The largest v1 header (or v2 chunk 0) is 65,776 bytes. The
  normalized image adds a 16-byte fake v1 prefix and 8-byte message
  alignment, so the default image size is 69,632 bytes.
- A dataset that uses a committed datatype stores a datatype message
  with flags `0x03` and body `02 02 <S_Off address>` (shared version
  2, type 2). The committed target is an object header whose datatype
  message has flags `0x05`. The same encoding appears in v1 and v2
  object headers.
- A scalar attribute with a committed datatype stores attribute
  version 2/3, body flags `0x01`, and a 10-byte type field holding
  `02 02 <address>`; the dataspace field stays inline. Dense
  (fractal-heap) attribute records carry the same shared field.
- Shared version 1 is `ver+type+6 reserved+S_Len heap address+S_Off
  header address`; version 3 adds the SOHM form (type 1, 8-byte heap
  ID). Types are 0 unshared, 1 SOHM, 2 committed, 3 "here"
  (libhdf5 `H5Oshared.c` / `H5Oprivate.h`).

The reader normalizes every header into one v1-shaped image before a
walker sees it, so resolution happens once, in `Groups.Read_Header`:
message-level shared datatype/dataspace records are replaced by the
committed target's inline body, and attribute-internal shared fields
are rewritten to a version-3 body by `Attributes.Rewrite_Inline`.
`Hdf5_Spot.Shared` is the pure SPARK-On decoder; `Groups` owns the
target header read and the depth-4 cycle cut. A committed target
header is read into one `Max_Header_Image` scratch buffer; the chain
depth is at most four, so the recursion is bounded.

The image cap is deliberately the caller's `Buf'Length`, not a
compiled constant. `Read_Header` reads the prefix first, computes the
declared size, and refuses only what does not fit the caller's buffer;
`Stage` is sized per declared chunk. `Max_Header_Image = 69,632` is
the convenience default used by the examples, the C API, and the
high-level group routines. `Dataset_Stream.Read` takes the same image
the caller passed to `Locate`, so a compact read is one bounded `Put`
with no header re-read and no extra allocation, matching how jhdf and
hdf5-pure carry compact bytes with the parsed layout and how libhdf5
keeps the parsed header in its object cache.

A cold gate after v0.16.0: flow 582 checks, Silver 3,646 checks, zero
unproved, project peak engine RSS 2,162 MiB under the 6 GiB per-tool
address-space cap.

A cold gate after v0.17.0: flow 576 checks, Silver 3,541 checks, zero
unproved, project peak engine RSS 2,535 MiB under the then-6 GiB cap.

A cold gate after v0.18.0: flow 604 checks, Silver 3,815 checks, zero
unproved, project peak engine RSS 2,523 MiB under the 8 GiB per-tool
address-space cap.

## Chunked writes: measured facts and layering (v0.17.0)

Measured with h5py 3.16 / HDF5 2.0 before the writer scale-up:

- A 5×5 int32 dataset with 3×3 chunks stores **four 36-byte chunks**.
  Edge chunks are written at the full chunk shape; the out-of-edge
  region is fill/zero. The reader already exposes only the valid part.
- A 100-chunk v1 B-tree is a level-1 root with two leaves. libhdf5's
  insertion split produced 57 + 43 entries; optimal packing gives
  64 + 36. Nodes hold at most 2K = 64 entries; reads do not require a
  minimum occupancy.
- A 5,000-chunk tree is depth 3. libhdf5 built 91 nodes (88 leaves);
  optimal packing needs 82 (79 leaves + 2 level-1 + root).
- A v1 chunk node is `24 + 64*(key+8) + key` bytes with
  `key = 8 + (Rank+1)*8`: **2,096 B** at rank 1, **5,736 B** at rank
  8. A rank-8 depth-3 tree of 82 nodes is **470,352 B**.
- Parent entries duplicate the first key of each child. A leaf
  terminator is the next chunk key; the last leaf's terminator is its
  **last chunk origin** with stored size 0 and the element-size key
  (not the dataspace dims). This was the difference that made h5py
  ignore the last chunks in an early build.

The writer uses one global chunk pool: `Chunk_Size_Array` and
`Chunk_Offset_Array` are indexed by a global chunk number, each
dataset carries `Chunk_First`/`Chunk_Count`, and the planner fills a
global `Chunk_Stored`/`Chunk_Addr` plus the tree block. `Max_Write_Chunks`
= 5,000 is a total budget, `Max_Write_Meta` = 1 MiB covers the tree
blocks and headers, and `Max_Write_Tree_Nodes` = 96 bounds one tree.
The tree builder (`Writer.Encode_Chunk_Tree`) is a deterministic
bottom-up pass: full leaves, then each parent level, root last; it is
SPARK-On and uses fixed key/node records. The gather
(`Groups.Chunk_Value`) is SPARK-Off: it zeroes the full chunk, copies
only valid rows/elements from the caller's pointer, and filters the
full chunk. Contiguous values stream from the caller pointer in
`Max_Read_Chunk` segments; there is no per-value cap. Edge bytes are
the default zero fill, matching the writer's fill subset.

The tree geometry (`Chunk_Tree_Levels/Nodes/Bytes`) and the planner
remain SPARK-On. `Encode_Chunk_Tree` is the one SPARK-Off subprogram,
with a proved Pre/Post boundary: it is a pure byte builder over
bounded node records, and the 5,000-chunk/deep-tree node arithmetic
exceeded the per-check proof budget (the bound-heavy body produced
dozens of unproved arithmetic checks). Its callers rely on the
contract, and the encoder is covered by the 100- and 4,995-chunk
differential fixtures, partial edges, filters, and h5py/h5dump reads.
This is a deliberate proof-boundary exception like `Stream_File` and
`C_API`, not an unproved parser.

### Streamed chunk metadata (v0.18.0)

The v0.17 pool made memory scale with the chunk count: every chunk
put a stored size and an address into fixed arrays, and the planner
buffered the whole tree in the 1 MiB metadata image. v0.18.0 removes
both dependencies for chunked writes:

- `Chunk_Tree_Levels/Nodes` are closed-form/loop geometry up to
  `Max_Stream_Chunks` = 100,000,000. `Chunk_Tree_Bytes` is 64-bit.
- `Plan_Multi_File_Streamed` lays out headers, then one reserved
  tree region per chunked dataset, then the payload start. It does
  not take stored sizes or chunk addresses, so it cannot depend on
  the payload pass.
- Payloads are written first. Each chunk is gathered, filtered once,
  written at the running address, and its stored size and address
  enter the current 64-entry leaf window. The leaf is emitted when
  the next chunk's stored size is known, because that becomes the
  non-last terminator key. A cascade keeps at most 64 boundary
  records per level and emits each parent as soon as its children
  complete. Only one node buffer is live.
- Headers are encoded last and written at offset 0, because a
  dataset's `Data_Addr` depends on the compressed byte totals of all
  earlier datasets. The superblock's end-of-file address is final at
  that point too. The reserved tree regions sit between
  `Header_End` and `Meta_End` (`Payload_Start`), so the header image
  stays a bounded 1 MiB and trees are written in place.

Measured fixtures and checks:

- 300,000 one-element int32 chunks: 4,688 leaves + 74 level-1 +
  2 level-2 + root = 4,765 nodes, depth 4, 9,987,440 rank-1 tree
  bytes. h5py, h5dump, our reader, and `read_direct_chunk` agree.
- 100,000 two-element int32 chunks with shuffle+deflate: 1,563
  leaves + 25 level-1 + root = 1,589 nodes, depth 3. The filter
  stream is compressed once and the measured size is the B-tree key;
  h5py and our reader reproduce all 200,000 values.
- A 6,000-chunk C API write crosses the old pool; h5py reads it.
- A rank-8 2×2×2×2×2×2×2×2 cube with one-element chunks: 256 chunks,
  four leaves plus a root, 5 nodes at the maximum 5,736-byte node /
  80-byte key shape. h5py and our reader agree.

The leaf-window boundary exposed one ordering bug worth recording:
the parent cascade reused the leaf-entry scratch array, so a new
leaf's first entry could take a parent's stored size instead of its
own. Keeping the current chunk's stored size in a dedicated scalar
fixed it; the first failing chunk was exactly the first chunk after
a leaf boundary.

The streamed node codec (`Encode_Chunk_Node`,
`Decode_Chunk_Node_Keys`) and the geometry are SPARK-On; the
orchestration lives in SPARK-Off `Groups` with `Stream_File`, like
the rest of the traversal code. The legacy
`Encode_Chunk_Tree` remains the one SPARK-Off encoder with a proved
Pre/Post contract, because its 5,000-chunk arithmetic exceeded the
per-check budget; it still backs `Plan_Multi_File` and the bounded
tests. This is a deliberate proof-boundary exception like
`Stream_File` and `C_API`, not an unproved parser.

## Chunked reads: measured facts and layering (v0.13.0)

Every index family was measured with h5py 3.16 / HDF5 2.0 before it
was implemented; the oracle now pins the layouts:

- Default h5py (earliest format) writes a version-1 chunk B-tree.
  A 200,000-element int32 dataset chunked at 100 (2,000 chunks)
  produced a depth-2 tree: a level-1 root with 35 children and
  57-entry leaves. Node entries are `size(4) mask(4) origin(rank+1
  offsets) child`, so a rank-1 unfiltered entry is 32 bytes. The leaf
  terminator key is the right-edge key (size 400), not a zero key.
- `libver='latest'` with fixed dimensions writes a Fixed Array. The
  28-byte `FAHD` carried page bits 10 (1,024 entries/page), 2,000
  max entries and a data-block address. The paged `FADB` prefix is
  signature/version/client/header-address, a page-init bitmap
  (ceil(pages/8) bytes, MSB-first), and a checksum; each page is its
  entries followed by a checksum. Unfiltered entries are the
  offset-sized address (8 B); filtered entries are address + stored
  size + mask (20 B in the measured v4 file).
- One unlimited dimension writes an Extensible Array. The 72-byte
  `EAHD` carried max-elements bits 32, 4 index-block elements, 16
  minimum data-block elements, 4 minimum super-block pointers and
  page bits 10. A 2,000,000-element dataset (200,000 chunks) used
  29 super blocks; super block 13's `EASB` was 598 bytes: prefix 18,
  a 64-byte page-init area, 64 data-block addresses, checksum. The
  page-init bits are numbered continuously per libhdf5:
  `bit = dblk * npages + page`, MSB-first, not one byte per data
  block. `EADB` prefixes are 18 bytes (unpaged) or 18 + checksum
  (paged); paged blocks store full pages of `page_nelmts * entry +
  checksum`. The direct data-block offset uses the global block
  index; super-block blocks use the local index, matching
  `H5EA__lookup_elmt`.
- Two unlimited dimensions write a v2 B-tree. The header type is 10
  (unfiltered) or 11 (filtered); node size 2,048 and record size
  `address + rank*8` (24 B for rank 2) or
  `address + stored-size + mask + rank*8` (36 B measured). 10,000
  chunks produced depth 2. Contrary to one third-party description,
  HDF5 2.0 stores the address first, then the scaled offsets.
- Partial-edge chunks keep the full chunk byte size on disk; a
  filtered 50-element edge chunk of a 100-element chunk decompressed
  to the full 400-byte logical chunk and its stored size was 108.
- Chunked reads are streaming-only: the cursor walks the index in
  row-major order or descends it by key; no chunk map is allocated.
  Unfiltered chunks above 1 MiB are copied in `Max_Read_Chunk`
  segments; filtered chunks use the existing 1 MiB decompression
  bound. Unwritten chunks emit the fill value (zero by default),
  matching libhdf5.

Proof layering follows the dense design: every byte-level decoder
(`V1_Chunk_Tree`, `Fixed_Array`, `Extensible_Array`, `V2_Btree`) is
SPARK-On, while the Extensible Array doubling-table geometry, page
placement and page-bit numbering live in the SPARK-Off cursor. That
keeps the proven surface to signatures, field widths and checksums;
the arithmetic-heavy placement is the same kind of orchestration as
the dense cursor. `Dataset.Locate` remains SPARK-On and now proves
unlimited dimensions, non-dividing chunk shapes and fill parsing.

A cold gate after v0.13.0: flow 549 checks, Silver 3,466 checks,
zero unproved, peak engine RSS 3.1 GiB under the hard 6 GiB cap.
The byte decoders stayed small enough that the previous cap and step
budget still hold; moving the Extensible Array geometry to the
SPARK-Off cursor was the difference between a 20-minute partial proof
and this bounded gate.

## Why compat is differential against h5py and hdf5-tools

The file format is the contract: `tests/compat.sh` writes one
canonical tree (root i32, nested i32, nested f64) from three
producers (Ada `write_multi`, C `hdf5_write_multi_file`, h5py with
`libver='earliest'`) and reads every dataset with three readers
(our `read_dataset`, `h5dump -b`, `h5py`), plus `h5ls -r` tree
comparison. Ada and C share the SPARK planner, so their files are
byte-identical by construction (asserted in CI). Reference bytes
come from h5py/h5import fixtures pinned like the v0.3.0 oracle.

## Why shuffle/deflate live in C outside SPARK

v0.6.2 accepts filter pipeline version 1 with shuffle (ID 2) and
deflate (ID 1) in shuffle-then-deflate order (flags 0/1, empty or
standard names, deflate level 0..9, shuffle size equal to the
element size). Anything else — unknown IDs, duplicates, bad order,
masks — stays Unsupported at locate time, before any I/O. The chunk
map keeps one logical size plus per-entry stored sizes (stored in
1..1 MiB, logical capped at 1 MiB for bounded decompression);
unfiltered maps keep the equality rule. Overlap is checked on
stored regions since compressed sizes vary.

Decompression is not parsing: `Hdf5_Spot.Filters` (SPARK Off) binds
`src/c_shim/hdf5_filters.c` (`uncompress` from zlib, out-of-place
byte unshuffle). The caller (`read_dataset`) reads each stored
chunk exactly, inflates then unshuffles into a 1 MiB buffer, and
emits the row slice — the same order defense as the unfiltered
scatter. Single-chunk filtered files use the same path (no fast
path, since stored size differs). Fletcher32 and other filters
stay Unsupported: h5py fletcher32 fixtures prove the refusal.

## Why attribute fixtures come from h5py

`h5import` cannot write attributes at all, so the v0.4.0 oracle
generates them with h5py pinned to `libver='earliest'` (superblock v0,
version-1 object headers and attribute messages — the supported
subset, verified byte-by-byte before any assertion runs). The version
pin is load-bearing: newer encodings write object-header v2, which is
honestly Unsupported, and an unpinned generator would silently move
the fixtures out from under the suite. The `h5py` dependency touches
only `tests/` (never `src/`), installed via pip in CI and skipped
gracefully when absent locally.

## Rejected alternatives

- Wrapping `libhdf5` with a thin binding: faster, but inherits C memory
  safety as the assurance ceiling and defeats the project's purpose.
- Whole-file reads with `mmap`-style access: simpler parsers, but caps
  the library below its stated scale goal from day one.
- Mirroring the `H5F/H5D/H5S` API surface: familiarity at the cost of a
  large, unprovable contract; the small `hdf5_*` surface stays provable.

## References

- HDF Group, *HDF5 File Format Specification* (canonical, versioned):
  <https://docs.hdfgroup.org/documentation/hdf5/latest/_f_m_t3.html>
- HDF5 format PDF mirror (Version 2.0, via NASA Earthdata):
  <https://www.earthdata.nasa.gov/s3fs-public/imported/apdxa_h5-format.pdf>
  — kept as a stable offline-readable copy; the canonical link above
  wins on any discrepancy.
