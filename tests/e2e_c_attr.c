/* Copyright 2026 Ryan
 * SPDX-License-Identifier: Apache-2.0
 *
 * C attribute read: exercises the shared/committed datatype path
 * through hdf5_read_attr. Usage:
 *   e2e_c_attr <file.h5> <object-path> <attr-name> <expected-int32>
 */

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include "hdf5_spot.h"

extern void adainit(void);
extern void adafinal(void);

int main(int argc, char **argv) {
  int h = -1;
  int rc;
  int32_t got = 0;
  int32_t want;

  if (argc != 5) {
    fprintf(stderr, "usage: e2e_c_attr <file> <path> <name> <int32>\n");
    return 2;
  }
  want = (int32_t)strtol(argv[4], NULL, 0);
  adainit();
  rc = hdf5_open(argv[1], &h);
  if (rc != HDF5_OK) {
    fprintf(stderr, "open: %s\n", hdf5_last_error());
    adafinal();
    return 1;
  }
  rc = hdf5_read_attr(h, argv[2], argv[3], &got, sizeof got);
  if (rc != HDF5_OK) {
    fprintf(stderr, "read attr: %s\n", hdf5_last_error());
    adafinal();
    return 1;
  }
  if (got != want) {
    fprintf(stderr, "attr value %d, want %d\n", (int)got, (int)want);
    adafinal();
    return 1;
  }
  adafinal();
  printf("C attr OK (%s %s = %d)\n", argv[2], argv[3], (int)got);
  return 0;
}
