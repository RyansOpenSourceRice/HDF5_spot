/* Copyright 2026 Ryan
 * SPDX-License-Identifier: Apache-2.0
 *
 * C large-value write: 2 MiB contiguous int32 through
 * hdf5_write_dataset_file, which must stream from the caller's
 * buffer without a 1 MiB copy. Usage: e2e_c_large <file>
 */

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include "hdf5_spot.h"

extern void adainit(void);
extern void adafinal(void);

int main(int argc, char **argv) {
  const unsigned long long n = 524288; /* 2 MiB */
  unsigned long long dims[1];
  int32_t *buf;
  unsigned long long i;
  int rc;

  if (argc != 2) {
    fprintf(stderr, "usage: e2e_c_large <file>\n");
    return 2;
  }
  buf = (int32_t *)malloc((size_t)n * sizeof(int32_t));
  if (!buf) {
    fprintf(stderr, "malloc failed\n");
    return 1;
  }
  for (i = 0; i < n; i++) {
    buf[i] = (int32_t)(i % 65536);
  }
  dims[0] = n;
  adainit();
  rc = hdf5_write_dataset_file(argv[1], "d", 1, dims, 0, 4,
                               buf, (unsigned long long)n * 4);
  adafinal();
  free(buf);
  if (rc != HDF5_OK) {
    fprintf(stderr, "large write: %s\n", hdf5_last_error());
    return 1;
  }
  printf("C large write OK\n");
  return 0;
}
