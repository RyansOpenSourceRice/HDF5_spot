/* Copyright 2026 Ryan
 * SPDX-License-Identifier: Apache-2.0
 *
 * C dense-write test: a root group with 15 links (7 empty groups and
 * 8 datasets) plus 64 dense attributes on d0 and 9 on the root,
 * through hdf5_write_multi_file_attrs, then listed and read back
 * through the same ABI. h5py verification happens in compat.sh.
 */

#include <stdio.h>
#include <string.h>
#include "hdf5_spot.h"

extern void adainit(void);
extern void adafinal(void);

static char names[15][4];
static char attr_names[64][4];
static int data[8][4];
static int attr_value[64];

int main(int argc, char **argv) {
  int h = -1;
  int rc, i, d;
  char buf[4096];
  int count = 0;
  unsigned long long dims[8] = {4, 0, 0, 0, 0, 0, 0, 0};
  struct hdf5_dataset_spec ds[8];
  struct hdf5_attr_spec at[73];
  const char *groups[7];
  int n = 0;

  if (argc != 2) {
    fprintf(stderr, "usage: e2e_c_dense_write <out.h5>\n");
    return 2;
  }
  for (i = 0; i < 7; i++) {
    snprintf(names[i], sizeof names[i], "g%d", i);
    groups[i] = names[i];
  }
  for (d = 0; d < 8; d++) {
    for (i = 0; i < 4; i++) data[d][i] = d * 10 + i;
    snprintf(names[7 + d], sizeof names[7 + d], "d%d", d);
    memset(&ds[d], 0, sizeof ds[d]);
    ds[d].path = names[7 + d];
    ds[d].rank = 1;
    memcpy(ds[d].dims, dims, sizeof dims);
    ds[d].dtype_class = 0;
    ds[d].dtype_size = 4;
    ds[d].data = data[d];
    ds[d].len = sizeof data[d];
  }
  for (i = 0; i < 64; i++) {
    snprintf(attr_names[i], sizeof attr_names[i], "a%02d", i);
    attr_value[i] = i;
    at[n].target = "d0";
    at[n].name = attr_names[i];
    at[n].dtype_class = 0;
    at[n].dtype_size = 4;
    at[n].value = &attr_value[i];
    n++;
  }
  for (i = 0; i < 9; i++) {
    attr_value[i] = 100 + i;
    at[n].target = "";
    at[n].name = attr_names[i];
    at[n].dtype_class = 0;
    at[n].dtype_size = 4;
    at[n].value = &attr_value[i];
    n++;
  }

  adainit();
  rc = hdf5_write_multi_file_attrs(argv[1], groups, 7, ds, 8, at, n);
  if (rc != HDF5_OK) {
    fprintf(stderr, "write: %s\n", hdf5_last_error());
    adafinal();
    return 1;
  }
  rc = hdf5_open(argv[1], &h);
  if (rc != HDF5_OK || h <= 0) {
    fprintf(stderr, "open: %s\n", hdf5_last_error());
    adafinal();
    return 1;
  }
  rc = hdf5_list_names(h, "/", buf, sizeof buf, &count);
  if (rc != HDF5_OK || count != 15) {
    fprintf(stderr, "root links: %s (count=%d)\n", hdf5_last_error(), count);
    adafinal();
    return 1;
  }
  rc = hdf5_list_names(h, "g0", buf, sizeof buf, &count);
  if (rc != HDF5_OK || count != 0) {
    fprintf(stderr, "empty group: %s (count=%d)\n", hdf5_last_error(), count);
    adafinal();
    return 1;
  }
  rc = hdf5_list_attrs(h, "d0", buf, sizeof buf, &count);
  if (rc != HDF5_OK || count != 64) {
    fprintf(stderr, "d0 attrs: %s (count=%d)\n", hdf5_last_error(), count);
    adafinal();
    return 1;
  }
  rc = hdf5_list_attrs(h, "/", buf, sizeof buf, &count);
  if (rc != HDF5_OK || count != 9) {
    fprintf(stderr, "root attrs: %s (count=%d)\n", hdf5_last_error(), count);
    adafinal();
    return 1;
  }
  {
    unsigned long long size = 0;
    int v = -1;
    rc = hdf5_attr_size(h, "d0", "a63", &size);
    if (rc != HDF5_OK || size != 4) {
      fprintf(stderr, "attr size: %s (size=%llu)\n", hdf5_last_error(), size);
      adafinal();
      return 1;
    }
    rc = hdf5_read_attr(h, "d0", "a63", &v, 4);
    if (rc != HDF5_OK || v != 63) {
      fprintf(stderr, "attr value: %s (v=%d)\n", hdf5_last_error(), v);
      adafinal();
      return 1;
    }
  }
  if (hdf5_close(h) != HDF5_OK) {
    fprintf(stderr, "close: %s\n", hdf5_last_error());
    adafinal();
    return 1;
  }
  printf("C dense write OK (15 links, 64+9 attributes)\n");
  adafinal();
  return 0;
}
