# SPECIFICATION — hdf5_spot v0.18.0

Authoritative behavioral contract. `DESIGN.md` explains why; this file says what.
`ROADMAP.md` records what is planned. Change the behavior → update this file
and `CHANGELOG.md` in the same change.

## 1. Scope

Reads of version-1 and version-2 object headers, old-style
(symbol-table) and new-style compact groups, compact, contiguous, or
chunked modern-format datasets, and committed datatype/dataspace
references, plus multi-dataset nested-group writes with
creation-time scalar attributes and single-leaf chunked datasets,
unfiltered or shuffle/deflate filtered. Root package `Hdf5_Spot`,
crate/GPR `hdf5_spot`.

- Superblock versions 0 (root via the symbol-table entry's header
  address), 2, 3 (root via the object-header address).
- Version-1 object headers: 16-byte prefix, messages 8-byte aligned,
  stored sizes include padding. Version-2 object headers (`OHDR`,
  one-byte flags, optional times/attribute-phase fields, packed
  1/2/4/8-byte chunk sizes, optional 2-byte message creation order,
  trailing Jenkins checksum) and their `OCHK` continuation blocks are
  read and normalized into the same image; every chunk checksum is
  verified.
- Dataspace versions 1 and 2: rank 1..8, length-sized dimensions
  (all current sizes, then all maxima). Version 2 scalars (rank 0)
  and permutation indices are Unsupported.
- Datatype: fixed-point/integer and floating-point, little-endian,
  1/2/4/8 bytes. A datatype or dataspace message whose header flag
  bit 1 is set carries a shared-message record: version 1/2/3,
  committed targets are read from the target object header (depth
  capped at `Shared.Max_Depth` = 4, cycles refused), and the target's
  inline body replaces the reference in the normalized image. SOHM
  (version 3 type 1) and "here" (type 3) records are Unsupported.
- Data layout: contiguous (message versions 3/4/5), compact (message
  versions 3/4/5 class 0, inline byte count plus data), and chunked v3
  (single leaf B-tree v1 node) or v4/v5 (Single Chunk and unpaged
  Fixed Array indexes), with chunk dims dividing the dataset dims
  exactly and at most 64 chunks. A compact layout's byte count must
  equal the dataspace's logical size; the bytes live in the header
  image the caller parsed. The writer emits the v3 subset,
  unfiltered or with shuffle, deflate, or shuffle+deflate chunks
  (v0.10.0); chunked filters are shuffle (ID 2) and deflate (ID 1)
  in shuffle-then-deflate order (either alone or combined, mask zero,
  logical chunk at most 1 MiB, stored chunk at most
  `Max_Stored_Chunk`, decompressed via the C zlib shim).
  Partial-edge, over-cap, virtual, implicit-index, extensible-array,
  v2 B-tree, paged Fixed Array, and other-filtered datasets are
  Unsupported.
- Old-style groups: symbol-table message (0x0011), version-1 group
  B-trees, SNOD nodes, local heaps, link-name extraction. Listing and
  path lookup stream through a depth-bounded cursor with no link-count
  cap; `List_Group`/`Link_Array` remain bounded convenience APIs.
- New-style groups: Link Info (0x0002) with undefined dense-storage
  addresses, Group Info (0x000A), and compact hard-link messages
  (0x0006). Dense link storage, soft/external/user-defined links, and
  groups without Link Info are Unsupported.
- Attributes: message 0x000C versions 1 (padded), 2, 3 (unpadded,
  9-byte header with one charset byte), scalar little-endian
  integer/float values with version-1 or version-2 scalar dataspaces.
  Attribute Info (0x0015) with a defined fractal-heap address streams
  dense attributes; compact attributes are inline.
  String, enum, compound, and variable-length datatypes, array
  dataspaces, and big-endian data are Unsupported. Shared
  datatype/dataspace fields (flags bit 0/1) are resolved from the
  committed target header into an inline version-3 body before the
  value parser runs; SOHM (heap) references remain Unsupported.
  Attribute data lives inline in the message and is copied out, never
  addressed.
- Path resolution (`/a/b`, `a/b`; `""` and `"/"` mean root) with
  Not_Found for missing components, for any object (groups,
  datasets) that carries attributes.
- Streaming element reads, single-group listing, attribute listing,
  attribute size query, and exact-size attribute value reads through
  caller-owned chunks.
- C API: `hdf5_open`, `hdf5_close`, `hdf5_read_at`, `hdf5_superblock`,
  `hdf5_last_error`, `hdf5_list_names`, `hdf5_list_attrs`,
  `hdf5_attr_size`, `hdf5_read_attr`, `hdf5_write_dataset_file`,
  `hdf5_write_multi_file`, `hdf5_write_multi_file_attrs`
  (no new error codes; see rules 15/15a/15b).
- Writing: one contiguous little-endian integer/float dataset per
  file, at a single root-level link (no slashes), or a multi-object
  file whose datasets are contiguous or chunked, unfiltered or
  shuffle/deflate filtered (v0.10.0). Files carry a
  version-2 superblock (offsets/lengths 8, Jenkins lookup3
  checksum), a one-link old-style group (K-sized B-tree and SNOD
  nodes, local heap with one free block), and a version-1 dataset
  header (dataspace without maxima, datatype, contiguous layout
  v3). The value streams from the caller pointer in `Max_Read_Chunk`
  segments; there is no per-value cap. Existing files are truncated;
  partial files may remain after `Io_Error`.
- Attributes (v0.8.0): created with the file, scalar little-endian
  integer/float values, inline in their object's version-1 header
  (0x000C version-1 messages, padded fields). Targets are the root,
  a group path, or a dataset path; duplicate names and unknown
  targets are rejected. Caps: 8 per object, 64 per file, names
  1..255 bytes, values at most 64 bytes, one message at most 1 KiB,
  one object header at most 4 KiB. Creation-time only: there is no
  append/rewrite path and no continuation emission yet.
- Out of scope in v0.16.0: filter pipeline versions other than 1/2,
  user-defined filters, attributes on existing files (append or
  rewrite), dense/fractal-heap writes, filtered fractal heaps,
  non-scalar attributes (arrays),
  string/enum/compound/variable-length attribute data,
  SOHM heap references, virtual datasets, big-endian data,
  virtual and other-filtered datasets,
  empty groups, writer group-link and metadata caps (8 groups,
  8 datasets, 8 links/group, 64 KiB metadata), symbolic links
  (whole-group Unsupported on encounter), old-style group descent
  beyond Max_Tree_Depth levels or nodes above Max_Node_Bytes,
  compact-link groups above Max_Links entries, objects above Max_Attrs
  attributes, names above
  Max_Name_Len/Max_Attr_Name bytes, attribute messages above 1024
  bytes, non-attribute messages above 1024 bytes for dataset/group
  location, and header images above the caller's buffer (all
  Unsupported, never a misread).

## 2. Types

- `Byte_Buffer`: `array (Buffer_Index range <>) of Unsigned_8`, where
  `Buffer_Index` is `Positive range 1 .. Positive'Last - Max_Chunk_Size`.
- `File_Offset`: `Unsigned_64`, absolute byte offset into the file.
- `Signature`: `89 48 44 46 0D 0A 1A 0A` (`89 'H' 'D' 'F' CR LF SUB LF`).
- `Error_Kind`: None, Truncated, Bad_Signature, Bad_Version, Bad_Offset,
  Bad_Checksum, Bad_Layout, Unsupported, No_Space, Io_Error, Not_Open,
  Bad_Handle, Too_Many_Open, Not_Found.
- C ABI error codes (`Hdf5_Spot.C_API`): `HDF5_OK` = 0 through
  `HDF5_NOT_FOUND` = 13, in `Error_Kind` declaration order. New codes
  are appended, never inserted, so existing codes stay stable.
- Caps: `Max_Links` = 256 (bounded `List_Group` array only),
  `Max_Name_Len` = 256, `Max_Node_Bytes` = 65536 (per B-tree or SNOD
  node), `Max_Tree_Nodes` = 64, `Max_Tree_Depth` = 64,
  `Max_Header_Image` = 69632 (convenience default; the low-level
  reader caps at the caller's `Buf'Length`), `Max_Components` = 8
  path components of `Max_Comp_Len` = 255 bytes, `Max_Attrs` = 64
  attributes per object, `Max_Attr_Name` = 256, `Max_Attr_Data` = 64
  value bytes, `Max_Attr_Msg` = 1024 message bytes,
  `Max_Chain_Blocks` = 8 continuation blocks per header,
  `Max_Write_Chunks` = 5000 total chunks per file (legacy bounded
  planner), `Max_Stream_Chunks` = 100,000,000 chunks per dataset
  (streamed writer), `Max_Write_Tree_Nodes` = 96 nodes per legacy
  chunk B-tree, `Max_Write_Meta` = 1048576 bytes of buffered header
  metadata (chunk-tree regions are outside this buffer in the
  streamed writer), `Max_Stored_Chunk` = `Max_Read_Chunk` + 4096
  bytes (deflate headroom: `compressBound(1 MiB)` is +333 on current
  zlib and at most +1061 on older versions).

## 3. Rules

1. Bytes on disk are little-endian for all parsed metadata.
2. The first 8 bytes of a file must equal `Signature`; else `Bad_Signature`.
3. Superblock version must be 0, 2, or 3; else `Bad_Version`. Sizes of
   offsets/lengths must each be 2, 4, or 8; else `Bad_Version`. Version 0
   roots resolve through the root symbol-table entry's header address;
   versions 2/3 through the root object-header address.
4. `Superblock.Parse` needs a head chunk of at least 512 bytes; the
   buffer contract is `Pos + 512 <= Buf'Last + 1`.
5. Version-1 object headers have a 16-byte prefix; messages are 8-byte
   aligned and the stored size includes padding. Version-2 headers
   begin with `OHDR`, version 2, a flags byte, the optional four
   32-bit times (flag bit 5) and two 16-bit attribute phase values
   (bit 4), then a 1/2/4/8-byte chunk-0 size (flag bits 0-1). Flag
   bit 2 adds a 2-byte creation order to every message header.
   Messages are packed 4-byte headers (`type:1,size:2,flags:1`,
   no padding); chunk 0 ends with a Jenkins lookup3 checksum.
   `Dataset.Locate` and `Symbol.Parse_Header` take the sizes of
   offsets and lengths and a chunk spanning the assembled image.
   Per-message bodies above 1024 bytes are `Unsupported`.
5a. Version-2 continuation blocks carry `OCHK`, then packed
   messages, then a checksum; the continuation message's length
   includes signature and checksum. Every chunk checksum is verified
   (`Bad_Checksum` on mismatch), gaps shorter than a message prefix
   end a chunk, and shared messages (flag bit 1) are `Unsupported`.
   Version-1 and version-2 headers both normalize into one 8-byte
   aligned image with a synthesized v1 prefix, so every walker sees
   one uniform shape.
6. Continuation blocks (message 0x0010) are followed and normalized
   into a single 8-byte aligned image before any walk: at most
   `Max_Chain_Blocks` blocks, image at most `Header_Chunk` bytes,
   deeper chains and over-cap images are `Unsupported`, short blocks
   are `Io_Error`.
6a. Only rank 1..8 dataspaces are accepted, with length-sized
   dimensions (all current sizes, then all maxima when the flag is
   set). Version-2 dataspaces must be simple (type 1); version 2
   dropped permutation indices, so only version-1 bit 1 refuses.
   Permutation indices, scalar and null dataspaces are `Unsupported`.
7. Only fixed-point and floating-point datatypes, element size 1/2/4/8,
   little-endian, are accepted. Big-endian data is `Unsupported`.
8. Contiguous layouts (message versions 3/4/5) resolve directly.
   Chunked layouts resolve through the streaming chunk cursor
   (`Hdf5_Spot.Chunks`) and carry no chunk-count cap:
   - Version-3 layouts use the v1 B-tree (type 1). Every level is
     followed; the key is `size(4) mask(4) offsets((rank+1)*8)` with
     the first `rank` offsets the element origin. Key size is
     `8+(rank+1)*8`, entry size `key+sizeof(offset)`; nodes are read
     header-first then exactly for `used` entries plus the terminator
     key. Depth is bounded at 64. Unfiltered chunk keys store the
     logical `Chunk_Bytes`; filtered keys store the compressed size in
     `1 .. Max_Stored_Chunk`, both with mask zero.
   - Version-4/5 layouts accept index type 0 (v1 B-tree), 1 (Single
     Chunk, filtered stored-size/mask form), 2 (implicit: contiguous
     full chunks from the layout address, no filter, exact division),
     3 (Fixed Array), 4 (Extensible Array) and 5 (v2 B-tree). Index
     types not listed are `Unsupported`.
   - A Fixed Array is `FAHD` plus `FADB`, unpaged or paged. A paged
     data block has a page-init bitmap (MSB-first) and pages of
     2^page_bits entries, each page with its own checksum; every
     header/prefix/page checksum is verified. Filtered entries carry
     the address, a stored size whose width is derived from the entry
     size, and a filter mask (zero only).
   - An Extensible Array is `EAHD` + `EAIB` + optional `EASB` +
     `EADB`. The doubling-table geometry is derived from the header
     (maximum elements bits, index-block elements, minimum data-block
     elements, minimum super-block pointers, maximum data-block page
     bits); data blocks may be paged and their page-init bits are
     numbered continuously as `dblk * npages + page`, MSB-first. The
     index-block and super-block addresses and every checksum are
     validated.
   - A v2 B-tree chunk index uses file types 10 (unfiltered) and 11
     (filtered); records are `address`, optional stored size and mask,
     then `rank` 8-byte scaled offsets. Depth is bounded at 64.
     `Hdf5_Spot.V2_Btree` supplies the node/checksum parsing.
   - Chunk dimensions are 1 .. their dataspace dimension and need not
     divide it; the last chunk in a dimension is partial. The grid is
     product(ceil(dim/chunk)); the chunk key/origin is aligned to that
     grid. A stored chunk always has the full chunk byte size, and the
     reader copies only the valid edge bytes.
   - `Max_Chunk_Node_Bytes` and `Max_Chunk_Page_Bytes` are 65,536-byte
     resource bounds for one node/page, not count caps. Metadata
     blocks larger than their documented buffer bounds are
     `Unsupported`.
   - Compact, virtual, other-filtered, and over-bound layouts are
     `Unsupported`.
   - The cursor yields defined chunks in row-major index order;
     unwritten entries are holes and are filled with the dataset fill
     value (rule 8b). `Find_Chunk` resolves one linear chunk index.
8a. Filter pipeline messages 0x000B version 1 (named filters, padded)
   and version 2 (built-ins omit the name, unpadded) carry only
   shuffle (ID 2) and deflate (ID 1) in shuffle-then-deflate order,
   flags 0/1, deflate level 0..9, shuffle size equal to the element
   size. `Parse_Filter_Pipeline` validates the whole body;
   duplicates, bad order, unknown IDs, and non-zero masks are
   `Unsupported`. Decompression (inflate then unshuffle) and
   compression (shuffle then deflate) run in `Hdf5_Spot.Filters` via
   the C `zlib` shim outside SPARK.
   `Data_Size` is the exact product `elems * elem_size`; wrap in the
   product is `Unsupported`, and an end past `Unsigned_64'Last` is
   `Bad_Offset`.
8b. Fill values: the fill-value message 0x0005 version 2
   (allocation time, fill time, defined byte, INT32 size, value) and
   version 3 (flags, UINT32 size, value) are parsed. A missing or
   default message means zero bytes; the value must be exactly the
   element size (1/2/4/8) and is repeated for each hole. Version-1
   and undefined/ambiguous forms are `Unknown`: a dataset without
   holes still reads, but a hole in such a dataset is `Unsupported`,
   never a fabricated value.
8c. Chunked reads are streaming-only. `Chunks.Next_Chunk` /
   `Find_Chunk` and `Dataset_Stream.Read` keep one index node/page
   and, for filtered data, one logical chunk in memory; no
   dataset-sized map is allocated. Unfiltered chunks of any size are
   copied in segments of at most `Max_Read_Chunk`; filtered chunks
   are bounded by `Max_Read_Chunk` (logical) and `Max_Stored_Chunk`
   (stored). `Groups.Resolve_Chunk_List` and `Dataset.Chunk_Plan` were
   removed in v0.13.0; the cursor is the unbounded read path.
9. `Next_Segment` splits `[Offset, Offset + Size)` into caller-sized
   pieces (`Want` in `1 .. Max_Read_Chunk`); an exhausted plan yields
   `Truncated`, never an empty read.
10. `Stream_File.Read_At` reads exactly `Buf'Length` bytes at an absolute
    offset. Short reads at end-of-file are `Io_Error`, because callers
    size reads from parsed metadata and a short read is corruption, not
    a partial result. Object headers are read prefix-first for the
    message-area size, then exactly, so headers near EOF work.
11. No unit loads a whole file. Metadata parses take caller chunks;
    element reads are caller-planned segments. A 500 TiB file uses the
    same code path as a 5 KiB file, bounded by caller chunk size.
12. Old-style group listing streams through a depth-bounded cursor:
    the B-tree stack holds at most `Max_Tree_Depth` frames, each node
    is read into a `Max_Node_Bytes` buffer, one SNOD and one name are
    current at a time, and no per-link storage is allocated. Nodes
    yield in lexicographic order; names resolve from the local heap.
    `List_Group` remains the bounded 256-entry convenience array.
    Path lookup descends by key comparison (binary search over node
    keys, then a SNOD scan) instead of listing the group, so one
    lookup is independent of the number of links. A node above
    `Max_Node_Bytes`, a depth above `Max_Tree_Depth`, or a child level
    that is not exactly one less than its parent is `Unsupported` or
    `Bad_Layout`, never a misread. The exact link count comes from an
    O(n) node/SNOD-head pass.
    New-style groups are listed from their compact link messages when
    Link Info reports undefined dense-storage addresses. A defined
    fractal heap and name index select dense storage: the name index
    is a version-2 B-tree (type 5) whose records carry a Jenkins name
    hash and a heap ID, and each heap ID is resolved through the
    fractal heap (tiny, managed, or huge IDs; nested indirect blocks,
    direct blocks with their whole-block checksum zeroing the checksum
    field) into a Link message body. Dense iteration is streamed
    through a cursor/visitor and is not limited by a link count;
    `List_Group` remains a bounded convenience array (`Max_Links`).
    Path resolution on a dense group computes the Jenkins lookup3
    hash of the component, descends the name index without scanning,
    and verifies the actual name bytes, so one lookup is independent
    of group size. Only hard links are resolved. Symbolic/soft/
    external links make the whole call `Unsupported`; filtered
    fractal heaps, names or depths beyond the documented caps, and a
    B-tree depth above 64 are `Unsupported`, never truncated
    silently. Missing path components are `Not_Found`.
12b. Compact datasets and shared messages. A layout v3/4/5 class 0
    message stores a U16 byte count then the bytes inline; `Locate`
    records `Is_Compact` and `Compact_Offset` (0-based from the image
    start), and the byte count must equal the dataspace's logical
    size. `Dataset_Stream.Read` takes the image the caller parsed and
    emits those bytes in one bounded `Put` (the format caps the
    message at 65,535 bytes), so there is no header re-read and no
    extra buffer. A message whose header flag bit 1 is set carries a
    shared record: version 1 (heap address plus header address),
    version 2/3 committed (header address), or version 3 SOHM (8-byte
    heap ID). Committed datatypes and dataspaces are fetched from the
    target header and the inline body replaces the reference before
    any parser sees it; depth is capped at `Shared.Max_Depth` = 4 and
    cycles are refused. Attribute-internal shared fields are rewritten
    to a version-3 body (`Rewrite_Inline`). SOHM and "here" records
    are `Unsupported`. The image cap is the caller's buffer; the
    convenience default is `Max_Header_Image` = 69,632, derived from
    the 65,776-byte format maximum plus the fake prefix and alignment.

13. Attribute listing walks the assembled header image and collects
    the names of structurally valid 0x000C messages (versions 1..3;
    version 3 has a 9-byte header with one charset byte); messages
    that fail structural parse are skipped. An Attribute Info message
    whose fractal-heap address is defined selects dense storage: the
    name index is a version-2 B-tree (type 8, 8-byte heap ID, message
    flags, 4-byte creation order, name hash) and each heap object is
    an Attribute message body. Dense attribute iteration is streamed
    without a count cap; `List_Attributes` remains a bounded
    convenience array (`Max_Attrs`). Name lookup hashes the name,
    descends the type-8 index, and verifies the actual name bytes.
    Attribute reads match by exact name bytes and then validate
    fully: only scalar (rank-0) little-endian integer/float data of
    1/2/4/8 bytes with a version-1 or version-2 scalar dataspace is
    returned; anything else present-but-unreadable is `Unsupported`,
    absent names are `Not_Found`. Dense objects are read as a
    bounded prefix (at most `Max_Object_Prefix`), so a huge (out-of-
    line) attribute object is still named and located; values above
    `Max_Attr_Data` bytes and inline messages above `Max_Attr_Msg`
    bytes are `Unsupported`.
14. The C attribute calls reuse the existing codes, no new ones:
    `hdf5_attr_size` reports the exact value size, `hdf5_read_attr`
    requires `Len` to equal that size exactly (anything else is
    `HDF5_NO_SPACE`), and short listing buffers report `HDF5_NO_SPACE`
    with the total still in `*count`.
15. The writer (`Hdf5_Spot.Writer`) encodes version-2 superblocks,
    single-file one-link group structures, and contiguous dataset
    headers; every
    byte pattern mirrors third-party files field by field. Unsigned
    data uses the fixed-point layout with a clear order byte, so the
    value bytes are exact and only the display class is signed.
    `hdf5_write_dataset_file` validates everything upfront (rank,
    sizes, product, exact length) and reports `Bad_Layout` for
    malformed input and `Unsupported` for valid-but-unemittable
    kinds. Values of any size stream from the caller's pointer in
    `Max_Read_Chunk` segments; there is no per-value cap.
15a. Multi-file writes (`Writer.Plan_Multi_File`,
   `Groups.Create_Multi_File`, `hdf5_write_multi_file`) generalize
   rule 15: root plus explicit/implicit groups (total including root
   at most `Max_Write_Groups` = 8) and contiguous datasets (at most
   `Max_Write_Datasets` = 8). Group paths exclude root; dataset
   parents auto-create intermediate groups (h5py norm). A group holds
   at most `Max_Group_Links` = 16 links. Up to `Snod_Links` = 8 links
   it keeps the version-1 symbol table (single SNOD child, the K=4
   leaf default); its B-tree key is the heap offset of the last link
   and subgroup SNOD entries carry cache type 1 with the child
   B-tree/heap addresses (dataset links and new-style child groups
   stay cache type 0). Heap segments pack NUL-terminated names with
   one trailing free block. Groups above eight links, groups with
   dense attributes, and empty groups use the version-2 form in rule
   15e.
   Float datatype messages carry precision - 1 in bytes 2-3 (31/63).
   Values are streamed in `Max_Read_Chunk` segments; a contiguous
   value has no per-value cap. Buffered header metadata is at most
   `Max_Write_Meta` (1 MiB, `Unsupported` above). Chunk-tree regions
   are reserved after that image and written in place; their size is
   `Chunk_Tree_Nodes * Chunk_Btree_Size (Rank)` and is not charged to
   the header image.
15b. Attribute writes (`Writer.Place_Multi_Attrs`,
   `Encode_Attribute_Messages`, `Groups.Create_Multi_File`,
   `hdf5_write_multi_file_attrs`) create scalar attributes with the
   file, mirroring the v0.4.0 read subset: message 0x000C version 1
   (fields padded to 8), fixed-point or floating datatype with the
   same little-endian/order rules as datasets (int 1/2/4/8, float
   4/8), scalar dataspace, value bytes inline. A target names the
   root (length 0), a group path, or a dataset path; unknown
   targets and duplicate names on one object are `Bad_Layout`.
   The first `Max_Inline_Attrs` = 8 attributes stay inline in the
   object header; a larger set is written densely as described in
   rule 15e. Caps: `Max_Attrs_Per_Object` = 64,
   `Max_Write_Attrs` = 256 per file, names 1..255 bytes plus NUL,
   values at most `Max_Write_Attr_Data` = 64 bytes, one inline
   message at most `Max_Write_Attr_Msg` = 1024 bytes, one object
   header at most `Max_Write_Header` = 4096 bytes. Attributes are
   creation-time only: appending to an existing file,
   continuation-block emission, and array/string/enum/compound
   values are `Unsupported` (readers still follow other writers'
   continuations).
15c. Chunked writes (`Writer.Chunk_Tree_Nodes`,
   `Writer.Plan_Multi_File_Streamed`, `Writer.Encode_Chunk_Node`,
   `Dataset_In.Chunk_Rank`/`Chunk_Dims`, `Groups.Create_Multi_File`,
   `struct hdf5_dataset_spec.chunk_rank`) emit a v1 chunk B-tree
   (type 1), packed leaves first and the root last. `Chunk_Rank` is
   0 for a contiguous dataset; otherwise it equals `Rank` and every
   chunk dim is 1 .. its dataset dim. Edge chunks are partial: the
   writer stores the full chunk shape, zeroes the out-of-edge region,
   gathers only valid source elements, and filters the full chunk.
   Chunk sizes are 1 .. `Max_Read_Chunk`; a dataset holds at most
   `Max_Stream_Chunks` = 100,000,000 chunks. The streamed writer
   assigns payload addresses during the payload pass, keeps one leaf
   window (64 entries) and at most 64 boundary records per level
   live, and writes each node to its reserved slot as soon as its
   children are complete; the chunk count is therefore not bounded
   by an in-memory pool. Per-dataset `Chunk_First`/`Chunk_Count` and
   the global stored/address arrays remain for the legacy bounded
   planner. A v1 node is `24 + 64 * (key + 8) + key` bytes with
   `key = 8 + (Rank+1) * 8` (2,096 .. 5,736). Leaves hold at most 64
   chunks, internal nodes at most 64 children, and the build is
   deterministic bottom-up: parent entries duplicate the first key of
   each child, and the terminator is the next chunk key (or, on the
   last leaf, that leaf's last chunk origin with stored size 0 and
   the element-size key). Sibling pointers are set per level; the
   layout message points at the root, the last node in the block.
   Entries carry the stored size (unfiltered/shuffle: the logical
   chunk bytes; deflate: the compressed size measured in the same
   payload pass), zero filter mask, element origins, and
   prefix-sum payload addresses. Non-positive chunk dims, a chunk dim
   above its dataset dim, a chunk rank that differs from `Rank`, a
   filter on a contiguous dataset, a chunk count past
   `Max_Stream_Chunks`, or a chunk above 1 MiB are
   `Bad_Layout`/`Unsupported`.
15d. Filtered chunk writes (`Writer.Filter_Message_Size`,
   `Encode_Filter_Pipeline`, `Dataset_In.Chunk_Filter`/`Chunk_Level`,
   `Groups.Chunk_Value`, `struct hdf5_dataset_spec.chunk_filter`/
   `chunk_level`) emit a version-1 filter pipeline message (0x000B)
   with flags 1, the standard NUL names, shuffle before deflate, the
   element size as shuffle's client value, and the level as
   deflate's. `Chunk_Level` is 0..9 and is meaningful only for
   deflate/combined filters. The streamed writer gathers, shuffles,
   and deflates each chunk once while writing its payload, then
   records the resulting stored size in that chunk's B-tree entry
   (the bounded legacy planner still measures first and writes
   second). Deflate output
   may exceed the logical chunk (incompressible data); the mask
   stays zero because the filter is applied, and the stored size is
   bounded by `Max_Stored_Chunk`. A filter with `Chunk_Rank = 0`,
   a level above 9, a zero or over-cap measured size, or a stored
   size from a caller that did not measure is `Bad_Layout`.
15e. Dense writes (v0.19.0: `Writer.Group_New_Style`,
   `Dataset_New_Style`, `Encode_Group_Header_New`,
   `Encode_Dataset_Header_V2_Attrs`, `Encode_Link_Region`,
   `Encode_Attr_Region`, `Dense_Write`) use a version-2 object header
   (OHDR, flags 2, four-byte chunk-0 size, packed four-byte message
   headers, Jenkins checksum over the header except its last four
   bytes) for every object that needs dense storage. A new-style
   group carries Group Info (0x000A) and Link Info (0x0002); up to
   eight links are compact 0x0006 messages, more than eight are the
   same link bodies packed into one managed fractal-heap direct
   block and indexed by a depth-0 version-2 B-tree (type 5, records
   sorted by the Jenkins name hash). Dense attributes use Attribute
   Info (0x0015), version-3 attribute bodies in the heap, and a
   depth-0 type-8 index (heap ID, flags, untracked creation order
   0xFFFF, hash). Empty groups are new-style with no link messages.
   One managed direct block per set holds at most 65,536 bytes of
   objects; the block size is a power of two from 512 to 65,536 and
   the name index node is a power of two from 512 to 65,536
   (`Dense_Write.Max_Block_Bytes`/`Max_Node_Bytes`). FRHP carries id
   length 7/32-bit offsets for links and 8/40-bit offsets for
   attributes, width 4, maximum direct block 65,536, one root direct
   block (`root_rows = 0`), checksummed direct blocks, and an
   undefined free-space-manager address (libhdf5 creates one if the
   file is later opened read-write). Checksums follow libhdf5:
   FRHP over 142 bytes, BTHD over 34, a leaf over its used bytes,
   and FHDB over the whole block with its checksum field zeroed.
   Sets that do not fit the single-block/depth-0 ceilings, or a
   header above 4096 bytes, are `Unsupported` before any byte is
   written.
16. The C boundary never propagates an Ada exception. Every wrapper
    catches all exceptions and returns a code; `hdf5_last_error` text is
    valid until the next call on the calling thread's sequence. C
    programs that statically link the library must call `adainit` before
    the first `hdf5_*` call and `adafinal` after the last (standard GNAT
    practice; see `tests/e2e_c_smoke.c`).
17. All `src/` parsing units are `SPARK_Mode => On`. `Stream_File`,
    `Groups`, `Dense`, `Chunks`, `Dataset_Stream`, `Filters`, and
    `C_API` are `SPARK_Mode => Off` (C pointers, OS I/O, traversal
    orchestration, zlib binding); the boundary and its audit rule are
    documented in `DESIGN.md`. In v0.13.0 the chunk-index byte
    decoders (`V1_Chunk_Tree`, `Fixed_Array`,
    `Extensible_Array`, `V2_Btree`) stay On; Extensible Array
    doubling-table geometry and page placement are arithmetic
    orchestration in the Off cursor, not byte parsing.
18a. Dense storage reads (v0.12.0) follow the HDF5 File
    Format Specification III.A.2 and III.G literally. Version-2
    B-tree headers (BTHD), leaves (BTLF), and internal nodes (BTIN)
    are parsed with the derived child/record-count field widths and
    per-node Jenkins checksums over the used prefix; depth is bounded
    at 64 (a 64-bit address space cannot hold more) and node size at
    `Max_Node_Bytes` = 65536. Fractal heap headers (FRHP) must be
    unfiltered; heap IDs may be tiny (normal/extended), managed, huge
    direct, or huge indirect through the heap's type-1 B-tree. Direct
    blocks (FHDB) are at most `Max_Block_Bytes` = 65536 and their
    checksum covers the whole block with the four checksum bytes
    treated as zero, matching libhdf5; indirect blocks (FHIB) verify
    the checksum over their used entries. The doubling table supports
    nested indirect blocks and all row widths. Filtered fractal
    heaps, a B-tree type other than 1/5/8, and a heap object prefix
    above `Max_Object_Prefix` = 1024 are `Unsupported`. No new error
    codes are introduced.
18b. The C listing calls stream dense storage: `hdf5_list_names` and
    `hdf5_list_attrs` emit NUL-separated names until `cap`, then
    return `HDF5_NO_SPACE` with `*count` still reporting the exact
    total from the B-tree header (or the symbol count pass; compact
    links use the bounded array). A
    total above `int'Last` is `HDF5_UNSUPPORTED` because the C count
    is an `int`. The Ada `List_Group`/`List_Attributes` arrays remain
    bounded convenience calls (`Max_Links` = 256, `Max_Attrs` = 64);
    the unbounded Ada API is the cursor/visitor pair. Old-style
    symbol-table groups now have no count cap: `Open_Links` returns
    `Link_Symbol`, `Next_Link` streams, and `Total` is the exact count
    from the node/SNOD-head pass. Compact-link groups above
    `Max_Links` remain bounded in this release.
18c. Dense storage is not written. The writer still emits only
    compact links and inline attributes; dense/fractal-heap emission
    is a later milestone.
19. Public API additions in v0.12.0: `Groups.Link_Storage`,
    `Groups.Attr_Storage`, `Groups.Open_Links`/`Next_Link`,
    `Groups.Open_Attributes`/`Next_Attribute`, `Links.Dense_Info`,
    `Links.Parse_Link_Body`, `Attributes.Dense_Info`, the pure
    `Hdf5_Spot.V2_Btree` and `Hdf5_Spot.Fractal_Heap` packages, and the
    `Hdf5_Spot.Dense` cursor units. Existing calls keep their
    signatures and error codes; `hdf5_list_names`/`hdf5_list_attrs`
    keep `HDF5_NO_SPACE` but now report the full total for dense
    groups and attribute sets.
20. Public API changes in v0.13.0: added `Chunks.Open_Chunks`,
    `Next_Chunk`, `Find_Chunk`, and `Total`; `Dataset_Stream.Read`;
    `Dataset.Chunk_Entry` (origin, logical bytes, address, stored
    size, filter mask, defined), `Chunk_Raw`, `Fill_Info`,
    `Grid_Count`, `Chunk_Logical_Bytes`, `Linear_Index`; new
    `Chunk_Index_Kind` values for implicit, extensible-array, and v2
    B-tree indexes; and the pure `V1_Chunk_Tree` and
    `Extensible_Array` units. Removed `Groups.Resolve_Chunk_List`,
    `Groups.Resolve_Single_Chunk`, `Dataset.Chunk_Plan`,
    `Dataset.Chunk_Array`, `Dataset.Parse_Chunk_Node`, and
    `Dataset.Parse_Single_Chunk_Node`. The C ABI is unchanged.
21. Naming (v0.14.0): the Alire crate and GPR are `hdf5_spot`, the Ada
    package is `Hdf5_Spot`, Ada and C shim files use the `hdf5_spot-*`
    / `hdf5_filters.c` names, the public header is
    `include/hdf5_spot.h`, C functions are `hdf5_*`, and C error
    constants are `HDF5_*`. The file format, error meanings, and
    supported subsets are unchanged. This is a breaking pre-1.0 C ABI
    change; bindings must update their include path and symbols.
22. Public API changes in v0.15.0: added `Groups.Link_Kind`
    (`Link_Compact`, `Link_Dense`, `Link_Symbol`) and the
    `Open_Links` overload returning it; the existing `Dense` overload
    is retained and now also initialises symbol cursors and reports
    their exact `Total`. `Symbol` adds `Max_Node_Bytes`,
    `Max_Btree_Entries`, and `Max_Snod_Entries`; `Parse_Btree_Head`
    takes `S_Off`/`S_Len`, `Parse_Snod_Head` takes `S_Off`, and
    `Max_Tree_Depth` is 64. The C ABI is unchanged; `hdf5_list_names`
    reports the exact symbol-group total and keeps `HDF5_NO_SPACE`.

23. Public API changes in v0.16.0: added `Hdf5_Spot.Shared`
    (`Shared_Info`, `Parse`), `Attributes.Shared_Fields` and
    `Rewrite_Inline`, `Dataset_View.Is_Compact`/`Compact_Offset`,
    `Groups.Read_Header`'s `Shared_Depth` default parameter, and
    `Dataset_Stream.Read`'s `Header_Image` parameter (contiguous and
    chunked datasets ignore it). Header-image caps are now the
    caller's `Buf'Length`; `Max_Header_Image` (69,632) is the
    convenience default and `Symbol.Header_Chunk` is an alias of it.
    `Object_Header.Checksum_OK` no longer has a fixed 65,536-byte
    length bound. The C ABI is unchanged; `hdf5_read_attr` inherits
    shared-attribute resolution.

24. Public API changes in v0.17.0: `Max_Write_Chunks` is a total
    pool (5,000) rather than a per-dataset cap; `Max_Write_Meta` is
    1 MiB and `Max_Write_Tree_Nodes` is 96. `Chunk_Store_Array` is
    removed; `Chunk_First_Array` is added. `Multi_Layout` gains
    global `Chunk_Stored`/`Chunk_Addr` arrays. `Dataset_Plan` gains
    `Chunk_First`, `Chunk_Tree_Addr`, and `Chunk_Tree_Nodes`, and
    loses its per-dataset `Chunk_Stored`/`Chunk_Addr` arrays.
    `Plan_Multi_File` gains a `Chunk_First` parameter and takes the
    global `Stored` array; `Encode_Chunk_Btree` becomes
    `Encode_Chunk_Tree`; `Groups.Chunk_Value` takes `First` and the
    global arrays; `Groups.Create_Dataset_File_From` is added for
    pointer-streamed values. The C ABI is unchanged.

25. Public API changes in v0.18.0: `Chunk_Tree_Levels/Nodes` accept
    up to `Max_Stream_Chunks` (100,000,000) and
    `Chunk_Tree_Bytes` returns `Unsigned_64`. `Plan_Multi_File_Streamed`
    is added for metadata-unbounded chunk counts; it returns
    `Header_End`, `Meta_End`, and `Payload_Start`, leaves
    `Data_Addr`/`Eof_At` zero until the write pass, and does not take
    the legacy `Stored`/`Chunk_First` arrays. `Chunk_Node_Entry`,
    `Chunk_Node_Entry_Array`, `Encode_Chunk_Node`, and
    `Decode_Chunk_Node_Keys` are added. `Groups.Create_Multi_File`
    routes any chunked request through the streamed writer;
    contiguous-only requests keep the v0.17 plan/encode path. The C
    ABI is unchanged.

26. Public API changes in v0.19.0: `Max_Group_Links` (16) is added;
    `Child_Array` grows from `Snod_Links` to `Max_Group_Links` and
    `Child_Link` gains `Has_Symbol_Table`. `Max_Attrs_Per_Object`
    becomes 64, `Max_Inline_Attrs` (8) is added, and
    `Max_Write_Attrs` becomes 256 per file. `Dense_Region`,
    `Group_Plan.New_Style`/`Link_Region`/`Attr_Region`, and
    `Dataset_Plan.New_Style`/`Attr_Region` are added.
    `Group_New_Style`, `Dataset_New_Style`, `Link_Body_Size`,
    `Attr_Body_Size`, `Link_Block_Size`, `Link_Node_Size`,
    `Attr_Block_Size`, `Attr_Node_Size`, `Encode_Group_Header_New`,
    `Encode_Link_Region`, `Encode_Attr_Region`, and
    `Encode_Dataset_Header_V2_Attrs` are added, and the
    `Dense_Write` package exposes the FRHP/FHDB/BTHD/BTLF encoders.
    Empty groups are now written (new-style) instead of
    `Unsupported`. The C ABI is unchanged; the C attribute cap is
    now 256 per file and 64 per object.

18. Silver (absence of run-time errors) is the starting point, proven
    with `gnatprove --mode=silver --level=2 --checks-as-errors=on`.
    Proof is bounded (`--steps=20000`, `--ce-steps=1000`,
    `--timeout=10`, `--memlimit=2000`) and disables loop unrolling
    (`--no-loop-unrolling`). Static 8-iteration loops were unrolled
    into 16-way path splits that made the multi-file planner cost
    minutes per check, and a monolithic planner plus nested
    record/array writes once expanded one formula to 58 MiB and
    exhausted memory during generation; the planner is now split
    into phases and writes rows, not components.
    `scripts/prove.sh` additionally runs both analyses under a hard
    address-space cap (8 GiB per tool from v0.18.0; the full
    project's virtual address space outgrew the previous 6 GiB cap
    while peak RSS stayed near 2.5 GiB). A check beyond the budget is
    unproved, never
    a silently different result. Several byte encoders and the
    multi-file planners are deliberate boundary exceptions (v0.19.0):
    the legacy `Writer.Encode_Chunk_Tree`, the version-2 dense
    header/region encoders (`Encode_Group_Header_New`,
    `Encode_Dataset_Header_V2_Attrs`, `Encode_Link_Region`,
    `Encode_Attr_Region`, and the body helpers), and
    `Writer.Plan_Multi_File`/`Plan_Multi_File_Streamed` are
    `SPARK_Mode => Off` with contracts, because their combined
    formulas exceeded the memory budget (the unproved planner proof
    peaked above 9 GiB). The fractal-heap/B-tree byte encoders
    (`Dense_Write`), the size functions, the policy predicates, the
    streamed per-node encoder, and every reader parser remain
    SPARK-On; the off-bodies are covered by the unit suites and the
    differential fixtures. Higher
    assurance levels are future milestones, not present claims.

## 4. Verification

`alr build`, `scripts/prove.sh` (flow + Silver under a hard memory
cap, logs in `proof/logs/`), AUnit suites via `alr test` (Superblock + Streaming +
Symbol + Attributes + Writer + Chunked + Modern + Dense + Dense_Write + Chunk_Index + Shared + Compact: 115 routines on synthetic structures
plus temp-file round trips), `gnatprove --mode=silver --level=2`
(flow 684 checks, Silver 4,110 checks, zero unproved),
and the E2E oracle
(`tests/e2e_oracle.sh`): dataset fixtures generated with `h5import`,
attribute fixtures with `h5py` (`libver='earliest'` v1 headers and
`libver='latest'` v2 headers, compact/OCHK groups, track-order and
track-times headers, dataspace/filter v2, single-chunk and fixed-array
indexes, compact v1/v2 and 65,523-byte datasets, committed datatype
and dataspace references, compact and dense attributes, dense groups up to 30,000
links (nested indirect heaps and depth-3 name indexes), 1,001 dense
attributes, a 100 KB huge attribute, soft links, and corrupted
checksums), chunk-index fixtures for default multi-level v1 B-trees,
paged Fixed Arrays, Extensible Arrays with secondary/paged blocks,
v2 B-tree chunk indexes, partial edges, sparse fill values, and
unfiltered chunks above 1 MiB, writer scale-up fixtures (partial
edges, a 4,995-chunk depth-3 tree, 2 MiB values, a 300,000-chunk
depth-4 tree, and a 100,000-chunk filtered tree), dense writer
fixtures (15 links, 64+9+9+9 attributes, in the streamed and
contiguous planners), written files
(single and multi) generated by the library
itself and verified with `h5dump`/`h5ls`/`h5py` plus a byte-identical
read-back through the reader, and the differential compat oracle
(`tests/compat.sh`): Ada, C, and h5py producers crossed with our,
h5dump, and h5py readers,
group listings, dataset bytes, and attribute values diffed against
`h5ls`/`h5dump`, negatives (big-endian, unknown-filter, string/array
attributes, missing names, malformed write requests) refused, plus C
smoke tests built with `gprbuild` (binder elaboration) against the
public header. The chunk-index oracle compares every new index kind
byte-for-byte with `h5py` and refuses corrupted index headers.
