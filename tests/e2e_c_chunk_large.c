/* Copyright 2026 Ryan
 * SPDX-License-Identifier: Apache-2.0
 *
 * C streamed chunk-metadata write: 6,000 one-element int32 chunks,
 * past the legacy 5,000-chunk pool, through hdf5_write_multi_file.
 * Usage: e2e_c_chunk_large <file>
 */

#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include "hdf5_spot.h"

extern void adainit(void);
extern void adafinal(void);

int main(int argc, char **argv) {
  const unsigned long long n = 6000;
  struct hdf5_dataset_spec spec;
  int32_t *buf;
  unsigned long long i;
  int rc;

  if (argc != 2) {
    fprintf(stderr, "usage: e2e_c_chunk_large <file>\n");
    return 2;
  }
  buf = (int32_t *)malloc((size_t)n * sizeof(int32_t));
  if (!buf) {
    fprintf(stderr, "malloc failed\n");
    return 1;
  }
  for (i = 0; i < n; i++) {
    buf[i] = (int32_t)(i * 3);
  }
  memset(&spec, 0, sizeof(spec));
  spec.path = "c";
  spec.rank = 1;
  spec.dims[0] = n;
  spec.dtype_class = 0;
  spec.dtype_size = 4;
  spec.data = buf;
  spec.len = n * 4;
  spec.chunk_rank = 1;
  spec.chunk_dims[0] = 1;

  adainit();
  rc = hdf5_write_multi_file(argv[1], NULL, 0, &spec, 1);
  adafinal();
  free(buf);
  if (rc != HDF5_OK) {
    fprintf(stderr, "C chunk write: %s\n", hdf5_last_error());
    return 1;
  }
  printf("C chunk large write OK\n");
  return 0;
}
