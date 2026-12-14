#!/bin/sh
# Copyright 2026 Ryan
# SPDX-License-Identifier: Apache-2.0
#
# End-to-end oracle for hdf5_spot v0.17.0: build fixtures with h5import
# and h5py (including libver='latest' version-2 headers, compact and
# dense links/attributes, every modern chunk index family, partial
# edges, sparse fill values, and checksums), then check list_group /
# read_dataset / list_attrs / read_attr and the C streaming count
# against h5ls / h5dump / h5py.
# Needs: h5import h5dump h5ls alr gprbuild gcc-able toolchain,
#        python3 with h5py (attribute fixtures only).
# Skips gracefully (exit 0) when the HDF5 tools are absent.

set -u

fail=0
pass=0

ok() {
  pass=$((pass + 1))
  echo "ok   $1"
}

no() {
  fail=$((fail + 1))
  echo "FAIL $1"
}

need() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "skip: $1 not installed, oracle needs HDF5 tools"
    exit 0
  fi
}

need h5import
need h5dump
need h5ls

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN="$ROOT/bin"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT INT TERM

cd "$ROOT" || exit 1
alr -n build >/dev/null || { echo "FAIL alr build"; exit 1; }
alr exec -- gprbuild -P examples/examples.gpr >/dev/null || {
  echo "FAIL examples build"
  exit 1
}

# ---- fixtures: contiguous LE int32 + nested LE float64 ----
seq 1 24 | tr '\n' ' ' > "$TMP/i32.txt"
printf 'PATH /dset_i32\nINPUT-CLASS TEXTIN\nINPUT-SIZE 32\nRANK 2\nDIMENSION-SIZES 4 6\nOUTPUT-CLASS IN\nOUTPUT-SIZE 32\nOUTPUT-ARCHITECTURE STD\nOUTPUT-BYTE-ORDER LE\n' > "$TMP/i32.conf"
python3 -c "print(' '.join(f'{i*0.5:.1f}' for i in range(1,9)))" > "$TMP/f64.txt"
printf 'PATH /grp/sub/dset_f64\nINPUT-CLASS TEXTFP\nINPUT-SIZE 64\nRANK 1\nDIMENSION-SIZES 8\nOUTPUT-CLASS FP\nOUTPUT-SIZE 64\nOUTPUT-ARCHITECTURE IEEE\nOUTPUT-BYTE-ORDER LE\n' > "$TMP/f64.conf"
h5import "$TMP/i32.txt" -c "$TMP/i32.conf" -o "$TMP/fix.h5" || {
  echo "FAIL fixture int32"
  exit 1
}
h5import "$TMP/f64.txt" -c "$TMP/f64.conf" -o "$TMP/fix.h5" || {
  echo "FAIL fixture float64"
  exit 1
}
# ---- negative fixtures: big-endian + chunked ----
printf 'PATH /dset_be\nINPUT-CLASS TEXTIN\nINPUT-SIZE 32\nRANK 2\nDIMENSION-SIZES 4 6\nOUTPUT-CLASS IN\nOUTPUT-SIZE 32\nOUTPUT-ARCHITECTURE STD\nOUTPUT-BYTE-ORDER BE\n' > "$TMP/be.conf"
h5import "$TMP/i32.txt" -c "$TMP/be.conf" -o "$TMP/fix.h5" || {
  echo "FAIL fixture big-endian"
  exit 1
}
printf 'PATH /dset_chunk\nINPUT-CLASS TEXTIN\nINPUT-SIZE 32\nRANK 2\nDIMENSION-SIZES 4 6\nOUTPUT-CLASS IN\nOUTPUT-SIZE 32\nCHUNKED-DIMENSION-SIZES 2 2\n' > "$TMP/chunk.conf"
h5import "$TMP/i32.txt" -c "$TMP/chunk.conf" -o "$TMP/fix.h5" || {
  echo "FAIL fixture chunked"
  exit 1
}

# 1. root listing
"$BIN/list_group" "$TMP/fix.h5" / | LC_ALL=C sort > "$TMP/got_root.txt"
printf 'dset_be\ndset_chunk\ndset_i32\ngrp\n' > "$TMP/want_root.txt"
if cmp -s "$TMP/got_root.txt" "$TMP/want_root.txt"; then
  ok "root listing"
else
  no "root listing"
fi

# 2. nested listings
if [ "$("$BIN/list_group" "$TMP/fix.h5" /grp)" = "sub" ]; then
  ok "group /grp"
else
  no "group /grp"
fi
if [ "$("$BIN/list_group" "$TMP/fix.h5" /grp/sub)" = "dset_f64" ]; then
  ok "group /grp/sub"
else
  no "group /grp/sub"
fi

# 3. dataset bytes equal h5dump binary output
"$BIN/read_dataset" "$TMP/fix.h5" /dset_i32 > "$TMP/got_i32.bin" || {
  no "read i32 runs"
}
h5dump -d /dset_i32 -o "$TMP/exp_i32.bin" -b "$TMP/fix.h5" >/dev/null
if cmp -s "$TMP/got_i32.bin" "$TMP/exp_i32.bin"; then
  ok "i32 bytes match h5dump"
else
  no "i32 bytes match h5dump"
fi
"$BIN/read_dataset" "$TMP/fix.h5" /grp/sub/dset_f64 > "$TMP/got_f64.bin" || {
  no "read f64 runs"
}
h5dump -d /grp/sub/dset_f64 -o "$TMP/exp_f64.bin" -b "$TMP/fix.h5" >/dev/null
if cmp -s "$TMP/got_f64.bin" "$TMP/exp_f64.bin"; then
  ok "f64 bytes match h5dump"
else
  no "f64 bytes match h5dump"
fi

# 4. unsupported layouts refuse honestly
if "$BIN/read_dataset" "$TMP/fix.h5" /dset_be 2>&1 | grep -q UNSUPPORTED; then
  ok "big-endian refused"
else
  no "big-endian refused"
fi
# h5import chunked (4x6 with 2x2 chunks) now reads via the chunk map.
"$BIN/read_dataset" "$TMP/fix.h5" /dset_chunk > "$TMP/got_chunk.bin" || {
  no "read chunked runs"
}
h5dump -d /dset_chunk -o "$TMP/exp_chunk.bin" -b "$TMP/fix.h5" >/dev/null
if cmp -s "$TMP/got_chunk.bin" "$TMP/exp_chunk.bin"; then
  ok "chunked bytes match h5dump"
else
  no "chunked bytes match h5dump"
fi

# 5. C smoke test through the public ABI (needs binder elaboration,
#    so it is built with gprbuild, not bare gcc)
alr exec -- gprbuild -P "$ROOT/tests/c_smoke.gpr" >/dev/null || {
  no "c smoke build"
}
if "$BIN/e2e_c_smoke" "$TMP/fix.h5"; then
  ok "c smoke"
else
  no "c smoke"
fi

# 6. attributes (h5py fixture, libver=earliest for v1 headers).
#    Skipped gracefully when h5py is absent; CI installs it.
if python3 -c "import h5py" 2>/dev/null; then
  python3 "$ROOT/tests/make_attr_fixtures.py" "$TMP/attr.h5" || {
    echo "FAIL attr fixture"
    exit 1
  }
  "$BIN/list_attrs" "$TMP/attr.h5" / | LC_ALL=C sort > "$TMP/got_attr.txt"
  printf 'root_flt\nroot_int\n' > "$TMP/want_attr.txt"
  if cmp -s "$TMP/got_attr.txt" "$TMP/want_attr.txt"; then
    ok "attr root listing"
  else
    no "attr root listing"
  fi
  "$BIN/list_attrs" "$TMP/attr.h5" /dset | LC_ALL=C sort > "$TMP/got_dattr.txt"
  printf 'scale\nunits\nvec\n' > "$TMP/want_dattr.txt"
  if cmp -s "$TMP/got_dattr.txt" "$TMP/want_dattr.txt"; then
    ok "attr dataset listing"
  else
    no "attr dataset listing"
  fi
  for A in root_int root_flt; do
    "$BIN/read_attr" "$TMP/attr.h5" / "$A" > "$TMP/got_$A.bin" || {
      no "read attr $A runs"
    }
    h5dump -a "/$A" -o "$TMP/exp_$A.bin" -b "$TMP/attr.h5" >/dev/null
    if cmp -s "$TMP/got_$A.bin" "$TMP/exp_$A.bin"; then
      ok "attr $A bytes match h5dump"
    else
      no "attr $A bytes match h5dump"
    fi
  done
  "$BIN/read_attr" "$TMP/attr.h5" /dset scale > "$TMP/got_scale.bin" || {
    no "read attr scale runs"
  }
  h5dump -a /dset/scale -o "$TMP/exp_scale.bin" -b "$TMP/attr.h5" >/dev/null
  if cmp -s "$TMP/got_scale.bin" "$TMP/exp_scale.bin"; then
    ok "attr scale bytes match h5dump"
  else
    no "attr scale bytes match h5dump"
  fi
  if "$BIN/read_attr" "$TMP/attr.h5" /dset units 2>&1 | grep -q UNSUPPORTED; then
    ok "string attr refused"
  else
    no "string attr refused"
  fi
  if "$BIN/read_attr" "$TMP/attr.h5" /dset vec 2>&1 | grep -q UNSUPPORTED; then
    ok "array attr refused"
  else
    no "array attr refused"
  fi
  if "$BIN/read_attr" "$TMP/attr.h5" /dset nosuch 2>&1 | grep -q NOT_FOUND; then
    ok "missing attr reported"
  else
    no "missing attr reported"
  fi
  if "$BIN/e2e_c_smoke" "$TMP/fix.h5" "$TMP/attr.h5"; then
    ok "c smoke attrs"
  else
    no "c smoke attrs"
  fi
else
  echo "skip: h5py absent, attribute oracle skipped"
fi

# 7. write path: our library writes, third-party tools verify,
#    our reader reads back. Needs python3 for expected bytes.
if command -v python3 >/dev/null 2>&1; then
  if "$BIN/e2e_c_write" "$TMP/wrote.h5"; then
    ok "c write runs"
  else
    no "c write runs"
  fi
  if [ "$("$BIN/list_group" "$TMP/wrote.h5" /)" = "wdata" ]; then
    ok "written file lists"
  else
    no "written file lists"
  fi
  h5dump -d /wdata -o "$TMP/exp_wrote.bin" -b "$TMP/wrote.h5" >/dev/null
  python3 -c "import struct,sys; sys.stdout.buffer.write(struct.pack('<24i',*range(1,25)))" > "$TMP/want_wrote.bin"
  if cmp -s "$TMP/exp_wrote.bin" "$TMP/want_wrote.bin"; then
    ok "h5dump reads our file"
  else
    no "h5dump reads our file"
  fi
  "$BIN/read_dataset" "$TMP/wrote.h5" /wdata > "$TMP/got_wrote.bin" || {
    no "read back written file runs"
  }
  if cmp -s "$TMP/got_wrote.bin" "$TMP/want_wrote.bin"; then
    ok "write round trip matches"
  else
    no "write round trip matches"
  fi
  # Ada example writes too (same values, rank 1 to cover both)
  "$BIN/write_dataset" "$TMP/awrote.h5" adata 4 1 24 || {
    echo "FAIL ada write"
    exit 1
  }
  "$BIN/read_dataset" "$TMP/awrote.h5" /adata > "$TMP/got_awrote.bin" || {
    no "read back ada file runs"
  }
  python3 -c "import struct,sys; sys.stdout.buffer.write(struct.pack('<24i',*range(1,25)))" > "$TMP/want_awrote.bin"
  if cmp -s "$TMP/got_awrote.bin" "$TMP/want_awrote.bin"; then
    ok "ada write round trip matches"
  else
    no "ada write round trip matches"
  fi
  "$BIN/write_multi" "$TMP/mw_ada.h5" || {
    no "write_multi runs"
  }
  if "$BIN/e2e_c_write_multi" "$TMP/mw_c.h5"; then
    ok "c multi write runs"
  else
    no "c multi write runs"
  fi
  if cmp -s "$TMP/mw_ada.h5" "$TMP/mw_c.h5"; then
    ok "ada/c multi files identical"
  else
    no "ada/c multi files identical"
  fi
  if [ "$("$BIN/list_group" "$TMP/mw_ada.h5" /)" = "dset_i32
grp" ] &&
     [ "$("$BIN/list_group" "$TMP/mw_ada.h5" /grp)" = "gdata
sub" ] &&
     [ "$("$BIN/list_group" "$TMP/mw_ada.h5" /grp/sub)" = "fdata" ]; then
    ok "multi file lists"
  else
    no "multi file lists"
  fi
  if h5ls -r "$TMP/mw_ada.h5" | grep -q "/grp/sub/fdata" &&
     h5ls -r "$TMP/mw_ada.h5" | grep -q "/grp/gdata" &&
     h5ls -r "$TMP/mw_ada.h5" | grep -q "/dset_i32"; then
    ok "h5ls reads multi file"
  else
    no "h5ls reads multi file"
  fi
  for D in /dset_i32 /grp/gdata /grp/sub/fdata; do
    "$BIN/read_dataset" "$TMP/mw_ada.h5" "$D" > "$TMP/got_mw.bin" || {
      no "read back multi $D runs"
    }
    h5dump -d "$D" -o "$TMP/exp_mw.bin" -b "$TMP/mw_ada.h5" >/dev/null 2>&1
    if cmp -s "$TMP/got_mw.bin" "$TMP/exp_mw.bin"; then
      ok "multi $D matches h5dump"
    else
      no "multi $D matches h5dump"
    fi
  done
  E2E_TMP="$TMP" python3 -c "import h5py; f=h5py.File(\"$TMP/mw_ada.h5\",'r'); assert list(f['dset_i32'][:].flatten()[:6])==[1,2,3,4,5,6]; assert list(f['grp']['gdata'][:].flatten()[:6])==[25,26,27,28,29,30]; assert list(f['grp']['sub']['fdata'][:])==[0.5,1.0,1.5,2.0,2.5,3.0,3.5,4.0]"
  if [ $? -eq 0 ]; then
    ok "h5py reads multi file"
  else
    no "h5py reads multi file"
  fi

  # 7b. attribute writes (creation-time scalar values on root,
  #     group, and dataset). Ada and C producers must agree
  #     byte-for-byte; h5dump/h5py and our reader must agree.
  "$BIN/write_attrs" "$TMP/at_ada.h5" || {
    no "write_attrs runs"
  }
  if "$BIN/e2e_c_write_attrs" "$TMP/at_c.h5"; then
    ok "c attr write runs"
  else
    no "c attr write runs"
  fi
  if cmp -s "$TMP/at_ada.h5" "$TMP/at_c.h5"; then
    ok "ada/c attr files identical"
  else
    no "ada/c attr files identical"
  fi
  if h5dump -A "$TMP/at_ada.h5" | grep -q 'ATTRIBUTE "version"' &&
     h5dump -A "$TMP/at_ada.h5" | grep -q 'ATTRIBUTE "level"' &&
     h5dump -A "$TMP/at_ada.h5" | grep -q 'ATTRIBUTE "scale"' &&
     h5dump -A "$TMP/at_ada.h5" | grep -q '(0): 1.5'; then
    ok "h5dump reads attributes"
  else
    no "h5dump reads attributes"
  fi
  if [ "$("$BIN/list_attrs" "$TMP/at_ada.h5" /)" = "version" ] &&
     [ "$("$BIN/list_attrs" "$TMP/at_ada.h5" grp)" = "level" ] &&
     [ "$("$BIN/list_attrs" "$TMP/at_ada.h5" grp/dset)" = "scale" ]; then
    ok "attr names list"
  else
    no "attr names list"
  fi
  if [ "$("$BIN/read_attr" "$TMP/at_ada.h5" grp/dset scale |
          od -An -tu1 | tr -s ' ')" = " 0 0 0 0 0 0 248 63" ] &&
     [ "$("$BIN/read_attr" "$TMP/at_ada.h5" / version |
          od -An -tu1 | tr -s ' ')" = " 7 0 0 0" ]; then
    ok "attr values match"
  else
    no "attr values match"
  fi
  python3 -c "import h5py; f=h5py.File('$TMP/at_ada.h5','r'); assert f.attrs['version']==7; assert f['grp'].attrs['level']==3; assert abs(f['grp/dset'].attrs['scale']-1.5)<1e-12"
  if [ $? -eq 0 ]; then
    ok "h5py reads attributes"
  else
    no "h5py reads attributes"
  fi

  # 7c. chunked writes: a contiguous dataset plus rank-1 and
  #     rank-2 chunked datasets. Ada and C producers must agree
  #     byte-for-byte; h5dump/h5ls/h5py and our reader must agree.
  "$BIN/write_chunked" "$TMP/ck_ada.h5" || {
    no "write_chunked runs"
  }
  if "$BIN/e2e_c_write_chunked" "$TMP/ck_c.h5"; then
    ok "c chunk write runs"
  else
    no "c chunk write runs"
  fi
  if cmp -s "$TMP/ck_ada.h5" "$TMP/ck_c.h5"; then
    ok "ada/c chunk files identical"
  else
    no "ada/c chunk files identical"
  fi
  for D in /dset_i32 /grp/cdata /grp/r1; do
    "$BIN/read_dataset" "$TMP/ck_ada.h5" "$D" > "$TMP/got_ck.bin" || {
      no "read back chunked $D runs"
    }
    h5dump -d "$D" -o "$TMP/exp_ck.bin" -b "$TMP/ck_ada.h5" >/dev/null 2>&1
    if cmp -s "$TMP/got_ck.bin" "$TMP/exp_ck.bin"; then
      ok "chunked $D matches h5dump"
    else
      no "chunked $D matches h5dump"
    fi
  done
  if h5ls -r "$TMP/ck_ada.h5" | grep -q "/grp/cdata" &&
     h5ls -r "$TMP/ck_ada.h5" | grep -q "/grp/r1" &&
     h5ls -r "$TMP/ck_ada.h5" | grep -q "/dset_i32"; then
    ok "h5ls reads chunked file"
  else
    no "h5ls reads chunked file"
  fi
  python3 -c "import h5py, numpy as np; f=h5py.File('$TMP/ck_ada.h5','r'); assert np.array_equal(f['grp/cdata'][...], np.arange(1,65).reshape(8,8)); assert np.array_equal(f['grp/r1'][...], np.arange(100,112)); assert np.array_equal(f['dset_i32'][...], np.arange(1,25).reshape(4,6)); assert f['grp/cdata'].chunks == (4,4); assert f['grp/r1'].chunks == (3,); assert f['dset_i32'].chunks is None"
  if [ $? -eq 0 ]; then
    ok "h5py reads chunked file"
  else
    no "h5py reads chunked file"
  fi

  # 7d. filtered chunk writes: shuffle, deflate, shuffle+deflate,
  #     and an incompressible dataset whose stored chunk exceeds the
  #     logical size. Ada and C producers must agree byte-for-byte;
  #     h5dump/h5ls/h5py and our reader must agree.
  "$BIN/write_filtered" "$TMP/flt_ada.h5" || {
    no "write_filtered runs"
  }
  if "$BIN/e2e_c_write_filtered" "$TMP/flt_c.h5"; then
    ok "c filtered write runs"
  else
    no "c filtered write runs"
  fi
  if cmp -s "$TMP/flt_ada.h5" "$TMP/flt_c.h5"; then
    ok "ada/c filtered files identical"
  else
    no "ada/c filtered files identical"
  fi
  for D in /dset_i32 /grp/shuf /grp/defl /grp/sd1 /grp/noisy; do
    "$BIN/read_dataset" "$TMP/flt_ada.h5" "$D" > "$TMP/got_flt.bin" || {
      no "read back filtered $D runs"
    }
    h5dump -d "$D" -o "$TMP/exp_flt.bin" -b "$TMP/flt_ada.h5" >/dev/null 2>&1
    if cmp -s "$TMP/got_flt.bin" "$TMP/exp_flt.bin"; then
      ok "filtered $D matches h5dump"
    else
      no "filtered $D matches h5dump"
    fi
  done
  if h5ls -r "$TMP/flt_ada.h5" | grep -q "/grp/shuf" &&
     h5ls -r "$TMP/flt_ada.h5" | grep -q "/grp/defl" &&
     h5ls -r "$TMP/flt_ada.h5" | grep -q "/grp/sd1" &&
     h5ls -r "$TMP/flt_ada.h5" | grep -q "/grp/noisy"; then
    ok "h5ls reads filtered file"
  else
    no "h5ls reads filtered file"
  fi
  python3 -c "import h5py, numpy as np; f=h5py.File('$TMP/flt_ada.h5','r'); assert f['grp/shuf'].shuffle and f['grp/shuf'].compression is None; assert f['grp/defl'].compression=='gzip' and f['grp/defl'].compression_opts==4; assert f['grp/sd1'].shuffle and f['grp/sd1'].compression=='gzip'; assert f['grp/noisy'].compression=='gzip'; assert np.array_equal(f['grp/shuf'][...], np.arange(1,65).reshape(8,8)); assert np.array_equal(f['grp/defl'][...], np.arange(1,65).reshape(8,8)); assert np.array_equal(f['grp/sd1'][...], np.arange(100,112)); x=1; w=[]
for i in range(64):
    x=(x*1664525+1013904223)&0xFFFFFFFF
    w.append(x if x<2**31 else x-2**32)
assert np.array_equal(f['grp/noisy'][...].flatten(), np.array(w,dtype=np.int64))"
  if [ $? -eq 0 ]; then
    ok "h5py reads filtered file"
  else
    no "h5py reads filtered file"
  fi
  if h5dump -pH "$TMP/flt_ada.h5" | grep -q "COMPRESSION DEFLATE { LEVEL 4 }" &&
     h5dump -pH "$TMP/flt_ada.h5" | grep -q "PREPROCESSING SHUFFLE"; then
    ok "h5dump reads filter pipelines"
  else
    no "h5dump reads filter pipelines"
  fi

  # 7e. A libhdf5 1 MiB incompressible gzip chunk: stored size
  #     exceeds the logical chunk while the mask stays zero. The
  #     reader must accept the compressBound headroom.
  E2E_TMP="$TMP" python3 -c "
import h5py, numpy as np, os
rng = np.random.default_rng(7)
data = rng.integers(-2**31, 2**31-1, size=(262144,), dtype=np.int32)
with h5py.File(os.path.join(os.environ['E2E_TMP'], 'noisy_big.h5'), 'w', libver='earliest') as f:
    f.create_dataset('n', data=data, chunks=(262144,), compression='gzip')
"
  if [ $? -eq 0 ]; then
    ok "h5py noisy 1 MiB fixture"
  else
    no "h5py noisy 1 MiB fixture"
  fi
  "$BIN/read_dataset" "$TMP/noisy_big.h5" /n > "$TMP/got_big.bin" || {
    no "noisy 1 MiB read runs"
  }
  python3 -c "import h5py,sys; f=h5py.File('$TMP/noisy_big.h5','r'); sys.stdout.buffer.write(f['n'][...].tobytes())" > "$TMP/exp_big.bin"
  if cmp -s "$TMP/got_big.bin" "$TMP/exp_big.bin"; then
    ok "noisy 1 MiB chunk matches h5py"
  else
    no "noisy 1 MiB chunk matches h5py"
  fi
else
  echo "skip: python3 absent, write oracle skipped"
fi

# 8. chunked reads: single plus multi (rank 1 and 2) match,
#    shuffle/deflate filtered match, unknown filters refuse.
if command -v python3 >/dev/null 2>&1; then
  cat > "$TMP/mkchunk.py" <<PY
import h5py
import numpy as np
import os
tmp = os.environ.get("E2E_TMP", ".")
with h5py.File(os.path.join(tmp, "chunk1.h5"), 'w', libver='earliest') as f:
    d = f.create_dataset('cdata', (4,6), dtype='<i4', chunks=(4,6))
    d[...] = np.arange(1,25, dtype='<i4').reshape(4,6)
with h5py.File(os.path.join(tmp, "chunkM.h5"), 'w', libver='earliest') as f:
    d = f.create_dataset('cdata', (8,8), dtype='<i4', chunks=(4,4))
    d[...] = np.arange(64, dtype='<i4').reshape(8,8)
with h5py.File(os.path.join(tmp, "chunkR1.h5"), 'w', libver='earliest') as f:
    d = f.create_dataset('cdata', (24,), dtype='<i4', chunks=(6,))
    d[...] = np.arange(1,25, dtype='<i4')
with h5py.File(os.path.join(tmp, "chunkF.h5"), 'w', libver='earliest') as f:
    d = f.create_dataset('cdata', (8,8), dtype='<i4', chunks=(4,4),
                         compression='gzip', compression_opts=6)
    d[...] = np.arange(64, dtype='<i4').reshape(8,8)
with h5py.File(os.path.join(tmp, "chunkSH.h5"), 'w', libver='earliest') as f:
    d = f.create_dataset('cdata', (8,8), dtype='<i4', chunks=(4,4),
                         shuffle=True)
    d[...] = np.arange(64, dtype='<i4').reshape(8,8)
with h5py.File(os.path.join(tmp, "chunkSG.h5"), 'w', libver='earliest') as f:
    d = f.create_dataset('cdata', (8,8), dtype='<i4', chunks=(4,4),
                         compression='gzip', compression_opts=9, shuffle=True)
    d[...] = np.arange(64, dtype='<i4').reshape(8,8)
with h5py.File(os.path.join(tmp, "chunkU.h5"), 'w', libver='earliest') as f:
    d = f.create_dataset('cdata', (8,8), dtype='<i4', chunks=(4,4),
                         fletcher32=True)
    d[...] = np.arange(64, dtype='<i4').reshape(8,8)
PY
  E2E_TMP="$TMP" python3 "$TMP/mkchunk.py" >/dev/null
  "$BIN/read_dataset" "$TMP/chunk1.h5" /cdata > "$TMP/got_chunk1.bin" || {
    no "single-chunk read runs"
  }
  python3 -c "import struct,sys; sys.stdout.buffer.write(struct.pack('<24i',*range(1,25)))" > "$TMP/want_chunk1.bin"
  if cmp -s "$TMP/got_chunk1.bin" "$TMP/want_chunk1.bin"; then
    ok "single-chunk bytes match"
  else
    no "single-chunk bytes match"
  fi
  "$BIN/read_dataset" "$TMP/chunkM.h5" /cdata > "$TMP/got_chunkM.bin" || {
    no "multi-chunk read runs"
  }
  python3 -c "import h5py,numpy as np,sys; f=h5py.File('$TMP/chunkM.h5','r'); sys.stdout.buffer.write(f['cdata'][...].tobytes())" > "$TMP/want_chunkM.bin"
  if cmp -s "$TMP/got_chunkM.bin" "$TMP/want_chunkM.bin"; then
    ok "multi-chunk bytes match"
  else
    no "multi-chunk bytes match"
  fi
  "$BIN/read_dataset" "$TMP/chunkR1.h5" /cdata > "$TMP/got_chunkR1.bin" || {
    no "rank-1 multi-chunk read runs"
  }
  if cmp -s "$TMP/got_chunkR1.bin" "$TMP/want_chunk1.bin"; then
    ok "rank-1 multi-chunk bytes match"
  else
    no "rank-1 multi-chunk bytes match"
  fi
  "$BIN/read_dataset" "$TMP/chunkF.h5" /cdata > "$TMP/got_chunkF.bin" || {
    no "deflate read runs"
  }
  python3 -c "import h5py,numpy as np,sys; f=h5py.File('$TMP/chunkF.h5','r'); sys.stdout.buffer.write(f['cdata'][...].tobytes())" > "$TMP/want_chunkF.bin"
  if cmp -s "$TMP/got_chunkF.bin" "$TMP/want_chunkF.bin"; then
    ok "deflate bytes match"
  else
    no "deflate bytes match"
  fi
  "$BIN/read_dataset" "$TMP/chunkSH.h5" /cdata > "$TMP/got_chunkSH.bin" || {
    no "shuffle read runs"
  }
  python3 -c "import h5py,numpy as np,sys; f=h5py.File('$TMP/chunkSH.h5','r'); sys.stdout.buffer.write(f['cdata'][...].tobytes())" > "$TMP/want_chunkSH.bin"
  if cmp -s "$TMP/got_chunkSH.bin" "$TMP/want_chunkSH.bin"; then
    ok "shuffle bytes match"
  else
    no "shuffle bytes match"
  fi
  "$BIN/read_dataset" "$TMP/chunkSG.h5" /cdata > "$TMP/got_chunkSG.bin" || {
    no "shuffle+deflate read runs"
  }
  python3 -c "import h5py,numpy as np,sys; f=h5py.File('$TMP/chunkSG.h5','r'); sys.stdout.buffer.write(f['cdata'][...].tobytes())" > "$TMP/want_chunkSG.bin"
  if cmp -s "$TMP/got_chunkSG.bin" "$TMP/want_chunkSG.bin"; then
    ok "shuffle+deflate bytes match"
  else
    no "shuffle+deflate bytes match"
  fi
  if "$BIN/read_dataset" "$TMP/chunkU.h5" /cdata 2>&1 | grep -q UNSUPPORTED; then
    ok "unknown filter refused"
  else
    no "unknown filter refused"
  fi
else
  echo "skip: python3 absent, chunked oracle skipped"
fi

# ---- modern format (h5py libver='latest') ----
if command -v python3 >/dev/null 2>&1 &&
   python3 -c "import h5py" >/dev/null 2>&1; then
  python3 - "$TMP" <<'PYFI'
import h5py, numpy as np, sys
tmp = sys.argv[1]
with h5py.File(tmp + "/latest.h5", "w", libver="latest") as f:
    f.create_dataset("contig", data=np.arange(1, 7, dtype="<i4").reshape(2, 3))
    f["contig"].attrs["a"] = np.int32(7)
    f["contig"].attrs["b"] = np.float64(1.5)
    f.attrs["root"] = np.int16(-2)
    g = f.create_group("grp")
    g.create_dataset("chunked", data=np.arange(1, 65, dtype="<i4").reshape(8, 8),
                     chunks=(4, 4), compression="gzip", compression_opts=4)
    g.create_dataset("fixed", data=np.arange(1, 65, dtype="<i4"),
                     chunks=(8,), compression="gzip", compression_opts=4)
    g.create_dataset("big", data=np.arange(65536, dtype="<i4"),
                     chunks=(65536,), compression="gzip")
    g.create_dataset("unfilt", data=np.arange(1, 13, dtype="<i4"), chunks=(3,))
    g.create_dataset("single_plain", data=np.arange(8, dtype="<i4"), chunks=(8,))
    g.create_dataset("shuffled", data=np.arange(64, dtype="<i4"), chunks=(8,),
                     shuffle=True, compression="gzip", compression_opts=4)
    f.create_dataset("times", data=np.arange(5, dtype="<i4"), track_times=True)
    octet = f.create_group("octet")
    for i in range(8):
        octet.create_dataset("d%d" % i, data=np.arange(2, dtype="<i4"))
    ordered = f.create_group("ordered", track_order=True)
    for i in range(3):
        ordered.create_dataset("x%d" % i, data=np.arange(2, dtype="<i4"),
                               track_order=True)
    da = f.create_dataset("dattr", data=np.arange(4, dtype="<i4"))
    for i in range(12):
        da.attrs["a%d" % i] = np.int32(i)
with h5py.File(tmp + "/dense.h5", "w", libver="latest") as f:
    g = f.create_group("dense")
    for i in range(12):
        g.create_dataset("d%d" % i, data=np.arange(2, dtype="<i4"))
    d = f.create_dataset("dattr", data=np.arange(4, dtype="<i4"))
    for i in range(12):
        d.attrs["a%d" % i] = np.int32(i)
with h5py.File(tmp + "/soft.h5", "w", libver="latest") as f:
    f.create_dataset("d", data=np.arange(4, dtype="<i4"))
    f["s"] = h5py.SoftLink("/d")
    g = f.create_group("sg")
    for i in range(11):
        g.create_dataset("n%d" % i, data=np.arange(2, dtype="<i4"))
    g["soft"] = h5py.SoftLink("/d")
with h5py.File(tmp + "/dense_big.h5", "w", libver="latest") as f:
    t = f.create_dataset("t", data=np.arange(2, dtype="<i4"))
    big = f.create_group("big")
    for i in range(30000):
        big["l%05d" % i] = t
    nested = f.create_group("nested")
    for i in range(20000):
        nested["name_%015d" % i] = t
    da = f.create_dataset("da", data=np.arange(4, dtype="<i4"))
    for i in range(1000):
        da.attrs["a%04d" % i] = np.int32(i)
    da.attrs["bigstr"] = np.bytes_(b"x" * 100000)
    og = f.create_group("og", track_order=True)
    for i in range(12):
        og["n%02d" % i] = t
    oda = f.create_dataset("oda", data=np.arange(4, dtype="<i4"),
                           track_order=True)
    for i in range(12):
        oda.attrs["a%02d" % i] = np.int32(i)
with h5py.File(tmp + "/latest_contig.h5", "w", libver="latest") as f:
    f.create_dataset("d", data=np.arange(6, dtype="<i4"))
PYFI
  cp "$TMP/latest.h5" "$TMP/corrupt_latest.h5"
  python3 - "$TMP/corrupt_latest.h5" <<'PYCK'
import sys
p = sys.argv[1]
b = bytearray(open(p, "rb").read())
b[60] ^= 0xFF
open(p, "wb").write(b)
PYCK

  "$BIN/list_group" "$TMP/latest.h5" / | LC_ALL=C sort > "$TMP/got_latest_root.txt"
  printf 'contig\ndattr\ngrp\noctet\nordered\ntimes\n' > "$TMP/want_latest_root.txt"
  if cmp -s "$TMP/got_latest_root.txt" "$TMP/want_latest_root.txt"; then
    ok "latest root listing"
  else
    no "latest root listing"
  fi
  "$BIN/list_group" "$TMP/latest.h5" /octet | LC_ALL=C sort > "$TMP/got_octet.txt"
  printf 'd0\nd1\nd2\nd3\nd4\nd5\nd6\nd7\n' > "$TMP/want_octet.txt"
  if cmp -s "$TMP/got_octet.txt" "$TMP/want_octet.txt"; then
    ok "latest OCHK group listing"
  else
    no "latest OCHK group listing"
  fi
  "$BIN/list_group" "$TMP/latest.h5" /ordered | LC_ALL=C sort > "$TMP/got_ordered.txt"
  printf 'x0\nx1\nx2\n' > "$TMP/want_ordered.txt"
  if cmp -s "$TMP/got_ordered.txt" "$TMP/want_ordered.txt"; then
    ok "latest creation-order group listing"
  else
    no "latest creation-order group listing"
  fi

  for D in /contig /grp/chunked /grp/fixed /grp/big /grp/unfilt \
           /grp/single_plain /grp/shuffled /times \
           /octet/d0 /ordered/x1 /dattr; do
    "$BIN/read_dataset" "$TMP/latest.h5" "$D" > "$TMP/got_latest.bin" 2>/dev/null || {
      no "latest read $D runs"
      continue
    }
    python3 -c "import h5py,sys; f=h5py.File('$TMP/latest.h5','r'); sys.stdout.buffer.write(f['$D'][...].tobytes())" > "$TMP/want_latest.bin"
    if cmp -s "$TMP/got_latest.bin" "$TMP/want_latest.bin"; then
      ok "latest bytes $D"
    else
      no "latest bytes $D"
    fi
  done

  "$BIN/list_attrs" "$TMP/latest.h5" /contig > "$TMP/got_latest_attrs.txt"
  printf 'a\nb\n' > "$TMP/want_latest_attrs.txt"
  if cmp -s "$TMP/got_latest_attrs.txt" "$TMP/want_latest_attrs.txt"; then
    ok "latest compact attribute listing"
  else
    no "latest compact attribute listing"
  fi
  if "$BIN/read_attr" "$TMP/latest.h5" /contig a | od -An -tx1 |
       tr -d ' \n' | grep -q '^07000000$'; then
    ok "latest int attribute value"
  else
    no "latest int attribute value"
  fi
  if "$BIN/read_attr" "$TMP/latest.h5" / root | od -An -tx1 |
       tr -d ' \n' | grep -q '^feff$'; then
    ok "latest root attribute value"
  else
    no "latest root attribute value"
  fi

  "$BIN/list_group" "$TMP/dense.h5" /dense | LC_ALL=C sort > "$TMP/got_dense.txt"
  printf 'd0\nd1\nd10\nd11\nd2\nd3\nd4\nd5\nd6\nd7\nd8\nd9\n' > "$TMP/want_dense.txt"
  if cmp -s "$TMP/got_dense.txt" "$TMP/want_dense.txt"; then
    ok "dense group listing"
  else
    no "dense group listing"
  fi
  "$BIN/read_dataset" "$TMP/dense.h5" /dense/d7 > "$TMP/got_dense_d7.bin"
  if [ "$(od -An -tx1 "$TMP/got_dense_d7.bin" | tr -d ' \n')" = "0000000001000000" ]; then
    ok "dense group target read"
  else
    no "dense group target read"
  fi
  "$BIN/list_attrs" "$TMP/dense.h5" /dattr | LC_ALL=C sort > "$TMP/got_dattrs.txt"
  printf 'a0\na1\na10\na11\na2\na3\na4\na5\na6\na7\na8\na9\n' > "$TMP/want_dattrs.txt"
  if cmp -s "$TMP/got_dattrs.txt" "$TMP/want_dattrs.txt"; then
    ok "dense attribute listing"
  else
    no "dense attribute listing"
  fi
  if "$BIN/read_attr" "$TMP/dense.h5" /dattr a7 | od -An -tx1 |
       tr -d ' \n' | grep -q '^07000000$'; then
    ok "dense attribute value"
  else
    no "dense attribute value"
  fi
  if "$BIN/list_group" "$TMP/soft.h5" /sg 2>&1 | grep -q UNSUPPORTED; then
    ok "dense soft link refused"
  else
    no "dense soft link refused"
  fi
  cp "$TMP/dense.h5" "$TMP/corrupt_heap.h5"
  python3 - "$TMP/corrupt_heap.h5" <<'PYCHEAP'
import sys
d = bytearray(open(sys.argv[1], "rb").read())
i = 0
while True:
    i = d.find(b"FHDB", i)
    if i < 0:
        break
    d[i + 18] ^= 0xFF
    i += 4
open(sys.argv[1], "wb").write(d)
PYCHEAP
  if "$BIN/list_group" "$TMP/corrupt_heap.h5" /dense 2>&1 |
       grep -q BAD_CHECKSUM; then
    ok "corrupt fractal heap block refused"
  else
    no "corrupt fractal heap block refused"
  fi
  cp "$TMP/dense.h5" "$TMP/corrupt_btree.h5"
  python3 - "$TMP/corrupt_btree.h5" <<'PYCHEAP2'
import sys
d = bytearray(open(sys.argv[1], "rb").read())
i = d.find(b"BTLF")
d[i + 7] ^= 0xFF
open(sys.argv[1], "wb").write(d)
PYCHEAP2
  if "$BIN/list_group" "$TMP/corrupt_btree.h5" /dense 2>&1 |
       grep -q BAD_CHECKSUM; then
    ok "corrupt v2 B-tree node refused"
  else
    no "corrupt v2 B-tree node refused"
  fi
  if "$BIN/e2e_c_dense" names "$TMP/dense_big.h5" /big 30000; then
    ok "30000-link streaming count + listing"
  else
    no "30000-link streaming count + listing"
  fi
  if "$BIN/e2e_c_dense" names "$TMP/dense_big.h5" /nested 20000; then
    ok "nested indirect heap streaming"
  else
    no "nested indirect heap streaming"
  fi
  if "$BIN/e2e_c_dense" attrs "$TMP/dense_big.h5" /da 1001; then
    ok "1001-attribute streaming"
  else
    no "1001-attribute streaming"
  fi
  if "$BIN/read_dataset" "$TMP/dense_big.h5" /big/l29999 > "$TMP/got_big_last.bin" &&
     [ "$(od -An -tx1 "$TMP/got_big_last.bin" | tr -d ' \n')" = "0000000001000000" ]; then
    ok "deep B-tree lookup (30000th link)"
  else
    no "deep B-tree lookup (30000th link)"
  fi
  if "$BIN/read_attr" "$TMP/dense_big.h5" /da a0999 | od -An -tx1 |
       tr -d ' \n' | grep -q '^e7030000$'; then
    ok "deep attribute lookup (1000th attribute)"
  else
    no "deep attribute lookup (1000th attribute)"
  fi
  if "$BIN/read_attr" "$TMP/dense_big.h5" /da bigstr 2>&1 |
       grep -q UNSUPPORTED; then
    ok "huge attribute located, value refused"
  else
    no "huge attribute located, value refused"
  fi
  "$BIN/list_group" "$TMP/dense_big.h5" /og | LC_ALL=C sort > "$TMP/got_og.txt"
  printf 'n00\nn01\nn02\nn03\nn04\nn05\nn06\nn07\nn08\nn09\nn10\nn11\n' > "$TMP/want_og.txt"
  if cmp -s "$TMP/got_og.txt" "$TMP/want_og.txt"; then
    ok "creation-order dense group listing"
  else
    no "creation-order dense group listing"
  fi
  if "$BIN/read_attr" "$TMP/dense_big.h5" /oda a05 | od -An -tx1 |
       tr -d ' \n' | grep -q '^05000000$'; then
    ok "creation-order dense attribute value"
  else
    no "creation-order dense attribute value"
  fi
  if "$BIN/list_group" "$TMP/soft.h5" / 2>&1 | grep -q UNSUPPORTED; then
    ok "soft link refused"
  else
    no "soft link refused"
  fi
  if "$BIN/read_dataset" "$TMP/corrupt_latest.h5" /contig 2>&1 |
       grep -q BAD_CHECKSUM; then
    ok "corrupt v2 checksum refused"
  else
    no "corrupt v2 checksum refused"
  fi
  if h5dump -H "$TMP/latest_contig.h5" > /dev/null 2>&1; then
    ok "h5dump accepts latest contiguous fixture"
  else
    no "h5dump accepts latest contiguous fixture"
  fi
else
  echo "skip: python3+h5py absent, latest-format oracle skipped"
fi


# ---- chunk indexes (v0.13.0): v1 depth, paged FA, EA, v2 B-tree ----
if command -v python3 >/dev/null 2>&1 &&
   python3 -c "import h5py" >/dev/null 2>&1; then
  python3 - "$TMP" <<'PYCHUNK'
import sys, h5py, numpy as np
t = sys.argv[1]

def want(name, d):
    open(t + "/" + name + ".want", "wb").write(d[:].tobytes())

# default format: multi-level v1 B-tree (2000 chunks)
with h5py.File(t + "/chunk_v1big.h5", "w") as f:
    d = f.create_dataset("d", shape=(200000,), dtype="<i4", chunks=(100,))
    d[:] = np.arange(200000, dtype="<i4")
    want("chunk_v1big", d)
# latest: paged Fixed Array
with h5py.File(t + "/chunk_fa.h5", "w", libver="latest") as f:
    d = f.create_dataset("d", shape=(200000,), dtype="<i4", chunks=(100,))
    d[:] = np.arange(200000, dtype="<i4")
    want("chunk_fa", d)
# latest: Extensible Array with secondary blocks and paged data blocks
with h5py.File(t + "/chunk_ea.h5", "w", libver="latest") as f:
    d = f.create_dataset("d", shape=(2000000,), maxshape=(None,),
                         dtype="<i4", chunks=(100,))
    d[:] = np.arange(2000000, dtype="<i4")
    want("chunk_ea", d)
# latest: v2 B-tree chunk index, two unlimited dimensions
with h5py.File(t + "/chunk_bt2.h5", "w", libver="latest") as f:
    d = f.create_dataset("d", shape=(205, 207), maxshape=(None, None),
                         dtype="<i4", chunks=(10, 10))
    d[:] = np.arange(205 * 207, dtype="<i4").reshape(205, 207)
    want("chunk_bt2", d)
# latest: filtered partial-edge chunks
with h5py.File(t + "/chunk_edge.h5", "w", libver="latest") as f:
    d = f.create_dataset("d", shape=(2050,), dtype="<i4", chunks=(100,),
                         compression="gzip")
    d[:] = np.arange(2050, dtype="<i4")
    want("chunk_edge", d)
# default: unfiltered partial-edge chunk
with h5py.File(t + "/chunk_v1edge.h5", "w") as f:
    d = f.create_dataset("d", shape=(2050,), dtype="<i4", chunks=(100,))
    d[:] = np.arange(2050, dtype="<i4")
    want("chunk_v1edge", d)
# latest: Fixed Array with an unwritten second page
with h5py.File(t + "/chunk_fa_sparse.h5", "w", libver="latest") as f:
    d = f.create_dataset("d", shape=(2000,), dtype="<i4", chunks=(1,),
                         fillvalue=9)
    d[0:10] = np.arange(10, dtype="<i4")
    want("chunk_fa_sparse", d)
# latest: filtered EA with paged data blocks
with h5py.File(t + "/chunk_ea_filtered.h5", "w", libver="latest") as f:
    d = f.create_dataset("d", shape=(2000000,), maxshape=(None,),
                         dtype="<i4", chunks=(100,), compression="gzip")
    d[:] = np.arange(2000000, dtype="<i4")
    want("chunk_ea_filtered", d)
# latest: sparse EA with a non-zero fill value
with h5py.File(t + "/chunk_sparse.h5", "w", libver="latest") as f:
    d = f.create_dataset("d", shape=(200000,), maxshape=(None,), dtype="<i4",
                         chunks=(100,), fillvalue=42)
    d[0:1000] = np.arange(1000, dtype="<i4")
    d[199000:199100] = 7
    want("chunk_sparse", d)
# latest: unfiltered chunks above 1 MiB (streamed in segments)
with h5py.File(t + "/chunk_big.h5", "w", libver="latest") as f:
    d = f.create_dataset("d", shape=(800000,), dtype="<i4", chunks=(400000,))
    d[:] = np.arange(800000, dtype="<i4")
    want("chunk_big", d)
PYCHUNK

  for f in chunk_v1big chunk_fa chunk_ea chunk_bt2 chunk_edge \
           chunk_v1edge chunk_sparse chunk_big chunk_fa_sparse \
           chunk_ea_filtered; do
    if "$BIN/read_dataset" "$TMP/$f.h5" /d > "$TMP/$f.got" 2>"$TMP/$f.err" &&
       cmp -s "$TMP/$f.got" "$TMP/$f.want"; then
      ok "chunk index $f matches h5py"
    else
      no "chunk index $f matches h5py"
    fi
  done

  for f in chunk_fa chunk_ea chunk_bt2; do
    python3 - "$TMP/$f.h5" "$f" <<'PYCORRUPT'
import sys
p, name = sys.argv[1], sys.argv[2]
d = bytearray(open(p, "rb").read())
sig = {"chunk_fa": b"FAHD", "chunk_ea": b"EAHD",
       "chunk_bt2": b"BTHD"}[name]
size = {"chunk_fa": 28, "chunk_ea": 72, "chunk_bt2": 38}[name]
i = d.find(sig)
d[i + size - 1] ^= 0xFF
open(p, "wb").write(d)
PYCORRUPT
    if "$BIN/read_dataset" "$TMP/$f.h5" /d 2>&1 | grep -q BAD_CHECKSUM; then
      ok "corrupt $f index header refused"
    else
      no "corrupt $f index header refused"
    fi
  done
else
  echo "skip: python3+h5py absent, chunk-index oracle skipped"
fi

# ---- old-style groups above 256 links (v0.15.0) ----
if command -v python3 >/dev/null 2>&1 &&
   python3 -c "import h5py" >/dev/null 2>&1; then
  python3 - "$TMP" <<'PYSYM'
import sys, h5py, numpy as np
t = sys.argv[1]
for name, count in (("sym300", 300), ("sym10k", 10000)):
    with h5py.File(t + "/" + name + ".h5", "w", libver="earliest") as f:
        d = f.create_dataset("d", data=np.arange(4, dtype="<i4"))
        g = f.create_group("g")
        for i in range(count):
            g["link_%05d" % i] = d
PYSYM

  "$BIN/list_group" "$TMP/sym300.h5" /g > "$TMP/sym300.got"
  if [ "$(wc -l < "$TMP/sym300.got")" -eq 300 ]; then
    ok "symbol group 300 links"
  else
    no "symbol group 300 links"
  fi
  python3 -c "import h5py; print('\n'.join(sorted(h5py.File('$TMP/sym300.h5')['g'].keys())))" \
    > "$TMP/sym300.want"
  if cmp -s "$TMP/sym300.got" "$TMP/sym300.want"; then
    ok "symbol group 300 order matches h5py"
  else
    no "symbol group 300 order matches h5py"
  fi

  "$BIN/list_group" "$TMP/sym10k.h5" /g > "$TMP/sym10k.got"
  if [ "$(wc -l < "$TMP/sym10k.got")" -eq 10000 ] &&
     [ "$(head -1 "$TMP/sym10k.got")" = "link_00000" ] &&
     [ "$(tail -1 "$TMP/sym10k.got")" = "link_09999" ]; then
    ok "symbol group 10000 links"
  else
    no "symbol group 10000 links"
  fi

  python3 -c "import struct,sys; sys.stdout.buffer.write(struct.pack('<4i',0,1,2,3))" \
    > "$TMP/sym_want.bin"
  for p in link_00000 link_05000 link_09999; do
    if "$BIN/read_dataset" "$TMP/sym10k.h5" "/g/$p" > "$TMP/sym_$p.bin" &&
       cmp -s "$TMP/sym_$p.bin" "$TMP/sym_want.bin"; then
      ok "symbol path $p"
    else
      no "symbol path $p"
    fi
  done

  if "$BIN/e2e_c_list" "$TMP/sym10k.h5" /g 10000 \
       link_00000 link_09999; then
    ok "C symbol listing 10000 exact"
  else
    no "C symbol listing 10000 exact"
  fi

  python3 - "$TMP" <<'PYBAD'
import struct, sys
t = sys.argv[1]
src = open(t + "/sym300.h5", "rb").read()
root = None
i = 0
while True:
    j = src.find(b"TREE", i)
    if j < 0:
        break
    if src[j + 5] == 1:
        root = j
        break
    i = j + 4
assert root is not None
child = struct.unpack_from("<Q", src, root + 32)[0]

d = bytearray(src)
d[root + 5] = 200
open(t + "/sym_bad_level.h5", "wb").write(d)

d = bytearray(src)
d[root + 6:root + 8] = struct.pack("<H", 65535)
open(t + "/sym_bad_used.h5", "wb").write(d)

d = bytearray(src)
d[child + 5] = 3
open(t + "/sym_bad_child.h5", "wb").write(d)
PYBAD

  if "$BIN/list_group" "$TMP/sym_bad_level.h5" /g 2>&1 |
       grep -q "UNSUPPORTED"; then
    ok "corrupt symbol depth refused"
  else
    no "corrupt symbol depth refused"
  fi
  if "$BIN/list_group" "$TMP/sym_bad_used.h5" /g 2>&1 |
       grep -q "UNSUPPORTED"; then
    ok "corrupt symbol node cap refused"
  else
    no "corrupt symbol node cap refused"
  fi
  if "$BIN/list_group" "$TMP/sym_bad_child.h5" /g 2>&1 |
       grep -q "BAD_LAYOUT"; then
    ok "corrupt symbol child level refused"
  else
    no "corrupt symbol child level refused"
  fi
else
  echo "skip: python3+h5py absent, symbol-group oracle skipped"
fi

# ---- compact datasets and committed datatypes (v0.16.0) ----
if command -v python3 >/dev/null 2>&1 &&
   python3 -c "import h5py" >/dev/null 2>&1; then
  V16="$TMP/v16"
  if python3 "$ROOT/tests/make_v16_fixtures.py" "$V16" >/dev/null; then
    ok "v0.16 fixture encodings"
  else
    no "v0.16 fixture encodings"
  fi

  for f in compact_v1 compact_v2 compact_max; do
    python3 -c "import h5py,sys; sys.stdout.buffer.write(h5py.File(sys.argv[1],'r')['c'][...].tobytes())" \
      "$V16/$f.h5" > "$V16/$f.want"
    if "$BIN/read_dataset" "$V16/$f.h5" /c > "$V16/$f.got" &&
       cmp -s "$V16/$f.got" "$V16/$f.want"; then
      ok "compact read $f"
    else
      no "compact read $f"
    fi
  done

  for f in committed_v1 committed_v2; do
    python3 -c "import h5py,sys; sys.stdout.buffer.write(h5py.File(sys.argv[1],'r')['x'][...].tobytes())" \
      "$V16/$f.h5" > "$V16/$f.want"
    if "$BIN/read_dataset" "$V16/$f.h5" /x > "$V16/$f.got" &&
       cmp -s "$V16/$f.got" "$V16/$f.want"; then
      ok "committed dataset read $f"
    else
      no "committed dataset read $f"
    fi
    if "$BIN/list_attrs" "$V16/$f.h5" /x | grep -qx "sh"; then
      ok "committed attribute listed $f"
    else
      no "committed attribute listed $f"
    fi
    if "$BIN/e2e_c_attr" "$V16/$f.h5" /x sh 7; then
      ok "C committed attribute read $f"
    else
      no "C committed attribute read $f"
    fi
  done

  for f in committed_dense_v1 committed_dense_v2; do
    if [ "$("$BIN/list_attrs" "$V16/$f.h5" /x | wc -l)" -eq 12 ]; then
      ok "dense committed attributes listed $f"
    else
      no "dense committed attributes listed $f"
    fi
    for a in a00 a05 a11; do
      case "$a" in a00) n=0 ;; a05) n=5 ;; a11) n=11 ;; esac
      if "$BIN/e2e_c_attr" "$V16/$f.h5" /x "$a" "$n"; then
        ok "dense committed attribute $a $f"
      else
        no "dense committed attribute $a $f"
      fi
    done
  done

  python3 - "$V16/committed_v1.h5" "$V16" <<'PYNEG'
import h5py, struct, sys
src, out = sys.argv[1], sys.argv[2]
blob = bytearray(open(src, "rb").read())
with h5py.File(src, "r") as f:
    addr = h5py.h5o.get_info(f["x"].id).addr
count = struct.unpack_from("<H", blob, addr + 2)[0]
pos = addr + 16
dt = None
for _ in range(count):
    typ, size = struct.unpack_from("<HH", blob, pos)
    if typ == 3:
        dt = pos + 8
        break
    pos += 8 + size + ((-size) % 8)
assert dt is not None
b = bytearray(blob); b[dt] = 4
open(out + "/shared_v4.h5", "wb").write(b)
b = bytearray(blob); b[dt] = 3; b[dt + 1] = 1
open(out + "/shared_sohm.h5", "wb").write(b)
b = bytearray(blob)
struct.pack_into("<Q", b, dt + 2, addr)
open(out + "/shared_cycle.h5", "wb").write(b)
PYNEG
  for c in shared_v4 shared_sohm shared_cycle; do
    if "$BIN/read_dataset" "$V16/$c.h5" /x 2>&1 |
         grep -qE "UNSUPPORTED|BAD_LAYOUT|BAD_OFFSET|BAD_VERSION"; then
      ok "corrupt shared refused ($c)"
    else
      no "corrupt shared refused ($c)"
    fi
  done

  python3 - "$V16/compact_v1.h5" "$V16/compact_bad_size.h5" <<'PYCS'
import h5py, struct, sys
src, dst = sys.argv[1], sys.argv[2]
blob = bytearray(open(src, "rb").read())
with h5py.File(src, "r") as f:
    addr = h5py.h5o.get_info(f["c"].id).addr
count = struct.unpack_from("<H", blob, addr + 2)[0]
pos = addr + 16
lay = None
for _ in range(count):
    typ, size = struct.unpack_from("<HH", blob, pos)
    if typ == 8:
        lay = pos + 8
        break
    pos += 8 + size + ((-size) % 8)
assert lay is not None
struct.pack_into("<H", blob, lay + 2, 12)
open(dst, "wb").write(blob)
PYCS
  if "$BIN/read_dataset" "$V16/compact_bad_size.h5" /c 2>&1 |
       grep -q "UNSUPPORTED"; then
    ok "compact size mismatch refused"
  else
    no "compact size mismatch refused"
  fi
else
  echo "skip: python3+h5py absent, compact/committed oracle skipped"
fi

# ---- writer scale-up: edges, depth 3, >1 MiB (v0.17.0) -----------
if command -v python3 >/dev/null 2>&1 &&
   python3 -c "import h5py" >/dev/null 2>&1; then
  W17="$TMP/w17"
  mkdir -p "$W17"
  if "$BIN/write_scaled" "$W17/scaled.h5"; then
    ok "scaled writer file"
  else
    no "scaled writer file"
  fi
  for spec in "edge:(np.arange(1,26).reshape(5,5)).astype(np.int32)" \
              "many:np.arange(4995,dtype=np.int32)" \
              "big:(np.arange(524288,dtype=np.int64) % 65536).astype(np.int32)"; do
    name=${spec%%:*}
    expr=${spec#*:}
    python3 -c "import h5py,numpy as np,sys; \
a=h5py.File(sys.argv[1],'r')['$name'][...]; \
w=$expr; \
sys.stdout.buffer.write(a.tobytes()); \
sys.exit(0 if np.array_equal(a,w) else 1)" \
      "$W17/scaled.h5"
    if [ $? -eq 0 ]; then
      ok "scaled $name matches h5py"
    else
      no "scaled $name matches h5py"
    fi
  done
  python3 -c "import struct,sys; sys.stdout.buffer.write(struct.pack('<25i',*range(1,26)))"     > "$W17/edge.want"
  if "$BIN/read_dataset" "$W17/scaled.h5" /edge > "$W17/edge.got" &&
     cmp -s "$W17/edge.got" "$W17/edge.want"; then
    ok "scaled edge via our reader"
  else
    no "scaled edge via our reader"
  fi
  if python3 -c "import h5py,sys; sys.stdout.buffer.write(h5py.File(sys.argv[1],'r')['many'][...].tobytes())" \
       "$W17/scaled.h5" > "$W17/many.want" &&
     "$BIN/read_dataset" "$W17/scaled.h5" /many > "$W17/many.got" &&
     cmp -s "$W17/many.got" "$W17/many.want"; then
    ok "scaled depth-3 tree via our reader"
  else
    no "scaled depth-3 tree via our reader"
  fi
  if h5dump -pH "$W17/scaled.h5" 2>/dev/null |
       grep -q "CHUNKED ( 1 )"; then
    ok "h5dump reads the 4,995-chunk tree"
  else
    no "h5dump reads the 4,995-chunk tree"
  fi

  if "$BIN/e2e_c_large" "$W17/c_large.h5" >/dev/null; then
    python3 -c "import h5py,numpy as np,sys; \
a=h5py.File(sys.argv[1],'r')['d'][...]; \
w=(np.arange(524288) % 65536).astype(np.int32); \
sys.exit(0 if np.array_equal(a,w) else 1)" "$W17/c_large.h5"
    if [ $? -eq 0 ]; then
      ok "C 2 MiB contiguous write"
    else
      no "C 2 MiB contiguous write"
    fi
  else
    no "C 2 MiB contiguous write"
  fi
  # ---- streamed chunk metadata: >5,000 chunks, depth 4 (v0.18.0)
  W18="$TMP/w18"
  mkdir -p "$W18"
  if "$BIN/write_unbounded" "$W18/unbounded.h5"; then
    ok "unbounded writer file"
  else
    no "unbounded writer file"
  fi
  for spec in     "deep:np.arange(300000,dtype=np.int32)"     "pairs:((np.arange(200000)*7) % 65536).astype(np.int32)"     "grid:(np.arange(33*17)+1).reshape(33,17).astype(np.int32)" \
    "cube:(np.arange(256)+1).reshape(2,2,2,2,2,2,2,2).astype(np.int32)"; do
    name=${spec%%:*}
    expr=${spec#*:}
    python3 -c "import h5py,numpy as np,sys; \
a=h5py.File(sys.argv[1],'r')['$name'][...]; \
w=$expr; \
sys.exit(0 if np.array_equal(a,w) else 1)" \
      "$W18/unbounded.h5"
    if [ $? -eq 0 ]; then
      ok "unbounded $name matches h5py"
    else
      no "unbounded $name matches h5py"
    fi
  done
  if python3 -c "import h5py,sys; sys.stdout.buffer.write(h5py.File(sys.argv[1],'r')['deep'][...].tobytes())" \
       "$W18/unbounded.h5" > "$W18/deep.want" &&
     "$BIN/read_dataset" "$W18/unbounded.h5" /deep > "$W18/deep.got" &&
     cmp -s "$W18/deep.got" "$W18/deep.want"; then
    ok "unbounded depth-4 tree via our reader"
  else
    no "unbounded depth-4 tree via our reader"
  fi
  if h5dump -d /deep "$W18/unbounded.h5" 2>/dev/null | \
       grep -q "(299999): 299999"; then
    ok "h5dump reads the 300,000-chunk tree"
  else
    no "h5dump reads the 300,000-chunk tree"
  fi
  if h5ls -r "$W18/unbounded.h5" | grep -q "/pairs"; then
    ok "h5ls lists the streamed multi-dataset file"
  else
    no "h5ls lists the streamed multi-dataset file"
  fi
else
  echo "skip: python3+h5py absent, writer scale-up oracle skipped"
fi


# ---- dense group/attribute writes (v0.19.0) ----
if python3 -c "import h5py" >/dev/null 2>&1; then
  W19="$TMP/w19"
  mkdir -p "$W19"
  if "$BIN/write_dense" "$W19/dense.h5"; then
    ok "dense writer file (streamed planner)"
  else
    no "dense writer file (streamed planner)"
  fi
  if "$BIN/write_dense" "$W19/dense_c.h5" contig; then
    ok "dense writer file (contiguous planner)"
  else
    no "dense writer file (contiguous planner)"
  fi
  for f in dense dense_c; do
    if python3 -c "import h5py,numpy as np,sys; \
f=h5py.File(sys.argv[1],'r'); \
sys.exit(0 if (len(f.keys())==15 and len(f.attrs)==9 \
  and len(f['d0'].attrs)==64 and len(f['g0'].attrs)==9 \
  and len(f['d1'].attrs)==9 and len(f['d7'].attrs)==9 \
  and int(f['d0'].attrs['a63'])==63 \
  and int(f['g0'].attrs['ga8'])==208 \
  and int(f['d7'].attrs['c8'])==408 \
  and f['d7'][...].tolist()==[70,71,72,73]) else 1)" \
      "$W19/$f.h5"; then
      ok "dense $f: 15 dense links and dense attributes through h5py"
    else
      no "dense $f: 15 dense links and dense attributes through h5py"
    fi
  done
  "$BIN/list_group" "$W19/dense.h5" / | LC_ALL=C sort > "$W19/root.txt"
  printf 'd0\nd1\nd2\nd3\nd4\nd5\nd6\nd7\ng0\ng1\ng2\ng3\ng4\ng5\ng6\n' \
    > "$W19/root.want"
  if cmp -s "$W19/root.txt" "$W19/root.want"; then
    ok "dense root links through our reader"
  else
    no "dense root links through our reader"
  fi
  "$BIN/list_attrs" "$W19/dense.h5" /d0 | LC_ALL=C sort > "$W19/a0.txt"
  if [ "$(wc -l < "$W19/a0.txt")" -eq 64 ]; then
    ok "64 dense attributes listed by our reader"
  else
    no "64 dense attributes listed by our reader"
  fi
  "$BIN/read_attr" "$W19/dense.h5" /d0 a63 > "$W19/a63.bin"
  if [ "$(wc -c < "$W19/a63.bin")" -eq 4 ]; then
    ok "dense attribute value read by our reader"
  else
    no "dense attribute value read by our reader"
  fi
  if h5dump -H "$W19/dense.h5" >/dev/null 2>&1; then
    ok "h5dump parses the dense file"
  else
    no "h5dump parses the dense file"
  fi
  if h5ls -r "$W19/dense.h5" | grep -q "/g6"; then
    ok "h5ls lists the dense group file"
  else
    no "h5ls lists the dense group file"
  fi
  if h5stat "$W19/dense.h5" >/dev/null 2>&1; then
    ok "h5stat parses the dense file"
  else
    no "h5stat parses the dense file"
  fi
else
  echo "skip: python3+h5py absent, dense write oracle skipped"
fi

echo "e2e: $pass passed, $fail failed"
exit "$fail"
