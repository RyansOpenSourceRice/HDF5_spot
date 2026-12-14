# HDF5_spot

[![License](https://img.shields.io/badge/license-Apache--2.0-blue?style=flat-square)](LICENSE)
[![SPARK](https://img.shields.io/badge/SPARK-Silver%20(starting%20point)-teal?style=flat-square)](SPECIFICATION.md)
[![Tests](https://img.shields.io/badge/tests-present%20from%20day%20one-green?style=flat-square)](tests/)
[![Status](https://img.shields.io/badge/status-early%20build%2C%20subset%20read--only-orange?style=flat-square)](ROADMAP.md)

Pure-Ada HDF5 reader with a C API. The goal is a multi-year path to a
full HDF5 reader/writer in Ada with SPARK assurance. The starting point
is SPARK Silver plus tests — not the end state.

> **Early-build notice.** This repository is under active construction.
> It reads a subset (superblock versions 0/2/3, version-1 and
> version-2 object headers with checksums, contiguous little-endian
> integer/float datasets, compact datasets, chunked datasets
> indexed by a v1 B-tree (any depth), Single Chunk, Implicit, Fixed
> Array (paged or unpaged), Extensible Array, or v2 B-tree, with
> partial-edge and sparse/fill chunks, committed datatype/dataspace
> references (including dense attributes), scalar
> little-endian integer/float attributes, old-style groups,
> new-style compact links, and dense (fractal-heap + v2 B-tree)
> groups/attributes) through a streaming API, writes nested
> multi-dataset files (8 groups / 8 datasets / 1 MiB buffered-header
> cap) of contiguous or chunked little-endian integer/float datasets
> (streamed multi-level v1 B-trees up to 100,000,000 chunks per
> dataset, partial edges, 1 MiB per chunk), unfiltered or with
> shuffle, deflate, or shuffle+deflate filters, streams contiguous
> values of any size,
> with creation-time scalar attributes (up to 64 per object, 256 per
> file, 64 bytes each; more than eight per object use dense
> fractal-heap storage), dense group links above eight, empty groups,
> and reads chunked
> datasets (any chunk index kind, any chunk count, partial edges,
> fill values, unfiltered chunks above 1 MiB) with the same
> shuffle/deflate filters via the C zlib shim (1 MiB logical
> chunk, `compressBound` stored headroom).
> Filtered fractal heaps, indirect-root or multi-block dense heaps,
> deeper name indexes, other filters, SOHM heap references,
> array/string attributes, and writer over-cap files are reported as
> `Unsupported`, never misread. Dense group/attribute reads, old-style symbol-table groups
> of any size, and chunked dataset reads are streamed without a count
> cap; the C listing calls report the exact total even when the caller
> buffer is short. `List_Group` remains a bounded 256-link convenience
> array; the unbounded path is `Open_Links`/`Next_Link`. Header-image
> memory is caller-chosen: `Read_Header` caps at the buffer you pass,
> and `Max_Header_Image` = 69,632 is only the convenience default.
> See `ROADMAP.md` for what works, what does not, and what is planned.

## Why this shape

- **Streaming first.** No unit ever loads a whole file. Callers pass
  fixed-size chunks plus 64-bit offsets, so the same code path serves a
  kilobyte test file and a 500 TiB archive.
- **Platform-agnostic Ada.** The parsing core uses only standard Ada
  2022 and `Interfaces`. File I/O goes through one thin
  `Ada.Streams.Stream_IO` backend. Linux x86_64 is the baseline;
  anything with a 64-bit Ada toolchain is expected to work.
- **C-callable.** `Hdf5_Spot.C_API` exports `hdf5_open`, `hdf5_close`,
  `hdf5_read_at`, `hdf5_superblock`, `hdf5_list_names`, `hdf5_list_attrs`,
  `hdf5_attr_size`, `hdf5_read_attr`, `hdf5_write_dataset_file`,
  `hdf5_write_multi_file`, `hdf5_write_multi_file_attrs`, and
  `hdf5_last_error` with a stable error-code ABI (`include/hdf5_spot.h`),
  so C programs can call the library without an Ada toolchain. Static
  linking requires the standard `adainit`/`adafinal` pair around use
  (see `tests/e2e_c_smoke.c`).

## Layout

```text
src/        library (Hdf5_Spot + Superblock/Dataset/Object_Header/Links/Attributes/Fixed_Array/Groups/Stream_File/Writer/C_API/Filters + c_shim)
include/    public C header (hdf5_spot.h)
tests/      AUnit suites + runner (tests.gpr),
            E2E oracle (e2e_oracle.sh), differential compat (compat.sh),
            C smoke/write (c_smoke.gpr)
examples/   open_info / read_chunk / stream_sum / list_group / read_dataset / list_attrs / read_attr / write_dataset / write_multi / write_attrs / write_chunked / write_filtered
```

## Build / test / prove

```sh
alr build
alr test
alr exec -- gprbuild -P examples/examples.gpr
alr exec -- ./tests/e2e_oracle.sh   # needs h5import h5dump h5ls
alr exec -- gnatprove -P hdf5_spot.gpr --mode=silver --level=2 --checks-as-errors=on
```

`main` is protected; work lands via `dev` and reviewed pull requests.

## Spec / design / roadmap

- `SPECIFICATION.md` — behavioral contract (numbered rules).
- `DESIGN.md` — rationale: why streaming-first, where the SPARK
  boundary sits, which CI jobs are skipped and why.
- `ROADMAP.md` — what works, what does not, and the phase plan.
- `AGENTS.md` — instructions for agentic contributors.

## Trademark note

HDF5 is developed by The HDF Group. All product names, logos, and brands
are property of their respective owners. This project is independent and
is not affiliated with or endorsed by The HDF Group.

## License

Apache-2.0 — see `LICENSE`. Third-party notices in
`THIRD_PARTY_NOTICES.md`. Cite via `CITATION.cff`.
