/* Copyright 2026 Ryan
 * SPDX-License-Identifier: Apache-2.0
 *
 * C API for the Hdf5_Spot pure-Ada HDF5 reader (subset, read-only,
 * streaming-first). Opaque integer handles; every function returns an int status and never raises into the caller. The static
 * buffer behind hdf5_last_error is valid until the next hdf5_* call.
 */

#ifndef HDF5_SPOT_H
#define HDF5_SPOT_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define HDF5_OK          0
#define HDF5_TRUNCATED   1
#define HDF5_BAD_SIG     2
#define HDF5_BAD_VERSION 3
#define HDF5_BAD_OFFSET  4
#define HDF5_BAD_SUM     5
#define HDF5_BAD_LAYOUT  6
#define HDF5_UNSUPPORTED 7
#define HDF5_NO_SPACE    8
#define HDF5_IO_ERROR    9
#define HDF5_NOT_OPEN    10
#define HDF5_BAD_HANDLE  11
#define HDF5_TOO_MANY    12
#define HDF5_NOT_FOUND   13

/* Open a file for streaming reads. On success *handle holds a
 * handle for the other calls. Path is NUL-terminated UTF-8. */
int hdf5_open(const char *path, int *handle);

int hdf5_close(int handle);

/* Read len bytes at absolute offset into buf. Short reads and zero
 * lengths are errors; size reads from parsed metadata. */
int hdf5_read_at(int handle, unsigned long long offset,
                void *buf, size_t len);

/* Parse the superblock: version, end-of-file address, root-group
 * object-header address. Null out-pointers are rejected. */
int hdf5_superblock(int handle, unsigned char *version,
                   unsigned long long *eof_at,
                   unsigned long long *root_at);

/* Human-readable text for the last error. Never NULL. */
const char *hdf5_last_error(void);

/* List a group's links: NUL-separated names in buf, *count names.
 * Dense groups stream from the fractal heap/v2 B-tree, so the count
 * is not capped. Returns HDF5_NO_SPACE when cap is short (count still
 * reports the exact total). group_path like "/a/b"; "" and "/" mean
 * the root group. */
int hdf5_list_names(int handle, const char *group_path,
                   char *buf, size_t cap, int *count);

/* List an object's attribute names: NUL-separated names in buf,
 * *count names. Dense attributes stream from the fractal heap/v2
 * B-tree, so the count is not capped. obj_path like "/a/b"; "" and
 * "/" mean the root group. Returns HDF5_NO_SPACE when cap is short
 * (count still reports the exact total). */
int hdf5_list_attrs(int handle, const char *obj_path,
                   char *buf, size_t cap, int *count);

/* Size in bytes of one attribute value (*size). Scalar values only;
 * present-but-unreadable data reports HDF5_UNSUPPORTED. */
int hdf5_attr_size(int handle, const char *obj_path, const char *name,
                  unsigned long long *size);

/* Copy one attribute value into buf. len must equal the size from
 * hdf5_attr_size exactly; anything else is HDF5_NO_SPACE. */
int hdf5_read_attr(int handle, const char *obj_path, const char *name,
                  void *buf, size_t len);

/* Multi-object write (file-level equivalent of H5Fcreate + H5Gcreate +
 * H5Dcreate/H5Dwrite for contiguous LE integer/float datasets): v2
 * superblock, one object header per group (B-tree, SNOD, heap sized
 * for its links), one v1 dataset header per dataset, then each value
 * streamed from its data pointer. groups holds ngroups full group
 * paths (no leading slash, e.g. "grp/sub"; parents auto-create like
 * h5py); datasets holds ndatasets specs in any order (children sort
 * by name bytes). dtype_class is 0 (signed int), 1 (float),
 * 2 (unsigned int); each len must equal its exact product, and values
 * stream from the caller pointer in bounded segments. Up to 16 links
 * per group are supported; more than 8 use dense fractal-heap storage
 * (empty groups are written new-style). Over-cap links and buffered
 * header metadata above 1 MiB report HDF5_UNSUPPORTED; chunked
 * datasets use streamed metadata, so their chunk count is not charged
 * to that image. Existing files are
 * truncated; partial files may remain on HDF5_IO_ERROR.
 *
 * Zero-initialise the struct (e.g. memset) before filling it: fields
 * appended after a release default to contiguous and unfiltered when
 * zero, and a nonzero chunk_rank or chunk_filter that does not
 * describe a valid request is rejected. */
struct hdf5_dataset_spec {
  const char *path;
  int rank;
  unsigned long long dims[8];
  int dtype_class;
  int dtype_size;
  const void *data;
  unsigned long long len;
  /* Chunking property (H5Pset_chunk equivalent). chunk_rank = 0 keeps
   * the dataset contiguous; otherwise chunk_rank must equal rank and
   * chunk_dims holds one chunk size per dimension, each at most its
   * dimension; edge chunks are partial and padded with zeros. Chunk
   * metadata is streamed, so a dataset may hold up to 100,000,000
   * chunks; each chunk is at most 1 MiB. */
  int chunk_rank;
  unsigned long long chunk_dims[8];
  /* Filter pipeline (H5Pset_shuffle/H5Pset_deflate equivalent, v0.10.0).
   * chunk_filter is one of HDF5_FILTER_*; chunk_level is the zlib level
   * 0..9 and is meaningful only for deflate/combined (4 is the
   * h5py/libhdf5 norm). Filters require a chunked dataset: a nonzero
   * filter with chunk_rank = 0 is HDF5_BAD_LAYOUT. */
  int chunk_filter;
  int chunk_level;
};

#define HDF5_FILTER_NONE 0
#define HDF5_FILTER_SHUFFLE 1
#define HDF5_FILTER_DEFLATE 2
#define HDF5_FILTER_SHUFFLE_DEFLATE 3

int hdf5_write_multi_file(const char *file,
                         const char *const *groups, size_t ngroups,
                         const struct hdf5_dataset_spec *datasets,
                         size_t ndatasets);

/* One scalar attribute created with the file (H5Acreate/H5Awrite
 * equivalent, creation-time only). target names the object: "" is the
 * root, otherwise a group or dataset path. name is 1..255 bytes;
 * dtype_class is 0 (signed int), 1 (float), 2 (unsigned int);
 * dtype_size is int 1/2/4/8 or float 4/8; value points at
 * dtype_size little-endian bytes. At most 64 attributes per object
 * and 256 per file; more than 8 on one object use dense
 * fractal-heap storage. Names above 255 bytes, values above 64
 * bytes, inline messages above 1 KiB, and in-place append report
 * HDF5_UNSUPPORTED. */
struct hdf5_attr_spec {
  const char *target;
  const char *name;
  int dtype_class;
  int dtype_size;
  const void *value;
};

int hdf5_write_multi_file_attrs(const char *file,
                               const char *const *groups, size_t ngroups,
                               const struct hdf5_dataset_spec *datasets,
                               size_t ndatasets,
                               const struct hdf5_attr_spec *attrs,
                               size_t nattrs);

/* Create a new file with one contiguous dataset: v2 superblock, root
 * group with one link (name, no slashes), then len value bytes
 * streamed from data. dims holds rank current sizes; dtype_class is
 * 0 (signed int), 1 (float), 2 (unsigned int); dtype_size the element
 * size (int 1/2/4/8, float 4/8). len must equal the exact product;
 * the value streams from data in bounded segments, with no per-value
 * cap. Existing files are truncated; partial files may remain on
 * HDF5_IO_ERROR. */
int hdf5_write_dataset_file(const char *path, const char *name,
                           int rank, const unsigned long long *dims,
                           int dtype_class, int dtype_size,
                           const void *data, unsigned long long len);

#ifdef __cplusplus
}
#endif

#endif /* HDF5_SPOT_H */
