#!/bin/sh
# Copyright 2026 Ryan
# SPDX-License-Identifier: Apache-2.0
#
# Differential compat oracle: compare HDF5_spot against the reference
# HDF5 stack (h5py/libhdf5 + hdf5-tools) on identical multi-dataset
# nested-group trees. Producers: Ada/C/h5py for contiguous, chunked,
# attribute, and filtered-chunk files (h5py uses libver='earliest'),
# plus a libver='latest' modern-format matrix (object header v2,
# compact links, dataspace v2, filter v2, single-chunk and fixed-array
# indexes, dense groups/attributes, chunk-index families). Consumers:
# our read_dataset/list_group, h5dump/h5ls, h5py, and the C streaming
# count.
# Values must be identical across every producer and every reader;
# Ada/C files must also be byte-identical.
# Needs: h5dump h5ls alr gprbuild gcc-able toolchain, python3+h5py.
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
    echo "skip: $1 not installed, compat needs HDF5 tools"
    exit 0
  fi
}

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
alr exec -- gprbuild -P tests/c_smoke.gpr >/dev/null || {
  echo "FAIL c_smoke build"
  exit 1
}

echo "compat versions:"
echo "  hdf5_spot: $(grep '^version' alire.toml | head -1)"
echo "  hdf5-tools: $(h5ls -V 2>&1 | head -1)"
if command -v python3 >/dev/null 2>&1; then
  echo "  h5py:     $(python3 -c 'import h5py; print(h5py.version.version, h5py.version.hdf5_version)' 2>/dev/null || echo absent)"
else
  echo "skip: python3 absent, compat needs h5py as reference library"
  exit 0
fi
need python3
python3 -c "import h5py" 2>/dev/null || {
  echo "skip: h5py absent, compat needs reference library"
  exit 0
}

# ---- producers: same logical tree from three libraries ----
"$BIN/write_multi" "$TMP/ada.h5" || { echo "FAIL ada producer"; exit 1; }
"$BIN/e2e_c_write_multi" "$TMP/c.h5" || { echo "FAIL c producer"; exit 1; }
cat > "$TMP/mkref.py" <<PY
import h5py
import numpy as np
with h5py.File("$TMP/ref.h5", 'w', libver='earliest') as f:
    f.create_dataset('dset_i32', (4,6), dtype='<i4',
                     data=np.arange(1,25, dtype='<i4').reshape(4,6))
    g = f.create_group('grp')
    g.create_dataset('gdata', (4,6), dtype='<i4',
                     data=np.arange(25,49, dtype='<i4').reshape(4,6))
    s = g.create_group('sub')
    s.create_dataset('fdata', (8,), dtype='<f8',
                     data=np.array([0.5,1.0,1.5,2.0,2.5,3.0,3.5,4.0]))
PY
python3 "$TMP/mkref.py" || { echo "FAIL h5py producer"; exit 1; }

# ---- 1. deterministic planner: Ada and C files byte-identical ----
if cmp -s "$TMP/ada.h5" "$TMP/c.h5"; then
  ok "ada/c producers identical"
else
  no "ada/c producers identical"
fi

# ---- 2. same tree in h5ls across all three producers ----
h5ls -r "$TMP/ada.h5" > "$TMP/ls_ada.txt" 2>/dev/null
h5ls -r "$TMP/ref.h5" > "$TMP/ls_ref.txt" 2>/dev/null
h5ls -r "$TMP/c.h5" > "$TMP/ls_c.txt" 2>/dev/null
if cmp -s "$TMP/ls_ada.txt" "$TMP/ls_ref.txt" &&
   cmp -s "$TMP/ls_c.txt" "$TMP/ls_ref.txt"; then
  ok "h5ls tree matches reference"
else
  no "h5ls tree matches reference"
fi

# ---- 3. byte matrix: each dataset x each producer x each reader ----
cat > "$TMP/h5read.py" <<PYEOF2
import h5py, sys
f = h5py.File(sys.argv[1], 'r')
o = f
for c in sys.argv[2].strip('/').split('/'):
    o = o[c]
sys.stdout.buffer.write(o[...].tobytes())
PYEOF2
for D in /dset_i32 /grp/gdata /grp/sub/fdata; do
  for P in ada c ref; do
    "$BIN/read_dataset" "$TMP/$P.h5" "$D" > "$TMP/got.bin" 2>/dev/null || {
      no "our read $D on $P runs"
      continue
    }
    h5dump -d "$D" -o "$TMP/exp.bin" -b "$TMP/$P.h5" >/dev/null 2>&1
    if cmp -s "$TMP/got.bin" "$TMP/exp.bin"; then
      ok "our/h5dump agree $D on $P"
    else
      no "our/h5dump agree $D on $P"
    fi
    python3 "$TMP/h5read.py" "$TMP/$P.h5" "$D" > "$TMP/want.bin" 2>/dev/null || {
      no "h5py read $D on $P runs"
      continue
    }
    if cmp -s "$TMP/got.bin" "$TMP/want.bin"; then
      ok "our/h5py agree $D on $P"
    else
      no "our/h5py agree $D on $P"
    fi
  done
done

# ---- 4. attributes: creation-time scalars on root, group, dataset --
"$BIN/write_attrs" "$TMP/at_ada.h5" || { echo "FAIL ada attr producer"; exit 1; }
"$BIN/e2e_c_write_attrs" "$TMP/at_c.h5" || { echo "FAIL c attr producer"; exit 1; }
if cmp -s "$TMP/at_ada.h5" "$TMP/at_c.h5"; then
  ok "ada/c attr producers identical"
else
  no "ada/c attr producers identical"
fi
cat > "$TMP/mkattr.py" <<PY
import h5py
import numpy as np
with h5py.File("$TMP/at_ref.h5", 'w', libver='earliest') as f:
    d = f.create_dataset('grp/dset', (4,), dtype='<i4',
                         data=np.arange(10,14, dtype='<i4'))
    f.attrs.create('version', np.int32(7))
    f['grp'].attrs.create('level', np.int16(3))
    d.attrs.create('scale', np.float64(1.5))
PY
python3 "$TMP/mkattr.py" || { echo "FAIL h5py attr producer"; exit 1; }

for P in at_ada at_c at_ref; do
  if [ "$("$BIN/list_attrs" "$TMP/$P.h5" /)" = "version" ] &&
     [ "$("$BIN/list_attrs" "$TMP/$P.h5" grp)" = "level" ] &&
     [ "$("$BIN/list_attrs" "$TMP/$P.h5" grp/dset)" = "scale" ]; then
    ok "attr names match on $P"
  else
    no "attr names match on $P"
  fi
  for A in /version /grp/level /grp/dset/scale; do
    case "$A" in
      /version)        OBJ=/;          NAME=version ;;
      /grp/level)      OBJ=grp;        NAME=level ;;
      /grp/dset/scale) OBJ=grp/dset;   NAME=scale ;;
    esac
    "$BIN/read_attr" "$TMP/$P.h5" "$OBJ" "$NAME" > "$TMP/got_attr.bin" 2>/dev/null || {
      no "our attr read $A on $P runs"
      continue
    }
    python3 "$TMP/h5read.py" "$TMP/$P.h5" >/dev/null 2>&1
    python3 -c "import h5py,sys; f=h5py.File('$TMP/$P.h5','r'); sys.stdout.buffer.write(f['$OBJ'].attrs['$NAME'].tobytes())" > "$TMP/want_attr.bin" 2>/dev/null || {
      no "h5py attr read $A on $P runs"
      continue
    }
    if cmp -s "$TMP/got_attr.bin" "$TMP/want_attr.bin"; then
      ok "our/h5py agree attr $A on $P"
    else
      no "our/h5py agree attr $A on $P"
    fi
  done
done
if h5dump -a /version "$TMP/at_ada.h5" 2>/dev/null | grep -q "(0): 7" &&
   h5dump -a /grp/level "$TMP/at_ada.h5" 2>/dev/null | grep -q "(0): 3" &&
   h5dump -a /grp/dset/scale "$TMP/at_ada.h5" 2>/dev/null | grep -q "(0): 1.5"; then
  ok "h5dump reads our attributes"
else
  no "h5dump reads our attributes"
fi

# ---- 5. chunked writes: Ada/C/h5py producers, three readers --------
"$BIN/write_chunked" "$TMP/ck_ada.h5" || { echo "FAIL ada chunk producer"; exit 1; }
"$BIN/e2e_c_write_chunked" "$TMP/ck_c.h5" || { echo "FAIL c chunk producer"; exit 1; }
if cmp -s "$TMP/ck_ada.h5" "$TMP/ck_c.h5"; then
  ok "ada/c chunk producers identical"
else
  no "ada/c chunk producers identical"
fi
cat > "$TMP/mkck.py" <<PY
import h5py
import numpy as np
with h5py.File("$TMP/ck_ref.h5", 'w', libver='earliest') as f:
    f.create_dataset('dset_i32', (4, 6), dtype='<i4',
                     data=np.arange(1, 25, dtype='<i4').reshape(4, 6))
    g = f.create_group('grp')
    g.create_dataset('cdata', (8, 8), dtype='<i4',
                     data=np.arange(1, 65, dtype='<i4').reshape(8, 8),
                     chunks=(4, 4))
    g.create_dataset('r1', (12,), dtype='<i4',
                     data=np.arange(100, 112, dtype='<i4'), chunks=(3,))
PY
python3 "$TMP/mkck.py" || { echo "FAIL h5py chunk producer"; exit 1; }

for P in ck_ada ck_c ck_ref; do
  if h5ls -r "$TMP/$P.h5" | grep -q "/grp/cdata" &&
     h5ls -r "$TMP/$P.h5" | grep -q "/grp/r1" &&
     h5ls -r "$TMP/$P.h5" | grep -q "/dset_i32"; then
    ok "chunk tree lists on $P"
  else
    no "chunk tree lists on $P"
  fi
  for D in /dset_i32 /grp/cdata /grp/r1; do
    "$BIN/read_dataset" "$TMP/$P.h5" "$D" > "$TMP/got_ck.bin" 2>/dev/null || {
      no "our chunk read $D on $P runs"
      continue
    }
    python3 -c "import h5py,sys; f=h5py.File('$TMP/$P.h5','r'); sys.stdout.buffer.write(f['$D'][...].tobytes())" > "$TMP/want_ck.bin" 2>/dev/null || {
      no "h5py chunk read $D on $P runs"
      continue
    }
    if cmp -s "$TMP/got_ck.bin" "$TMP/want_ck.bin"; then
      ok "our/h5py agree chunk $D on $P"
    else
      no "our/h5py agree chunk $D on $P"
    fi
  done
done
if h5dump -pH "$TMP/ck_ada.h5" | grep -q "CHUNKED ( 4, 4 )" &&
   h5dump -pH "$TMP/ck_ada.h5" | grep -q "CHUNKED ( 3 )" &&
   h5dump -pH "$TMP/ck_ada.h5" | grep -q "CONTIGUOUS"; then
  ok "h5dump reads our chunk layouts"
else
  no "h5dump reads our chunk layouts"
fi

# ---- 6. filtered chunk writes: Ada/C/h5py producers, two readers ---
"$BIN/write_filtered" "$TMP/fl_ada.h5" || { echo "FAIL ada filter producer"; exit 1; }
"$BIN/e2e_c_write_filtered" "$TMP/fl_c.h5" || { echo "FAIL c filter producer"; exit 1; }
if cmp -s "$TMP/fl_ada.h5" "$TMP/fl_c.h5"; then
  ok "ada/c filter producers identical"
else
  no "ada/c filter producers identical"
fi
cat > "$TMP/mkfl.py" <<PY
import h5py
import numpy as np
x = 1
noisy = []
for _ in range(64):
    x = (x * 1664525 + 1013904223) & 0xFFFFFFFF
    noisy.append(x if x < 2**31 else x - 2**32)
with h5py.File("$TMP/fl_ref.h5", 'w', libver='earliest') as f:
    f.create_dataset('dset_i32', (4, 6), dtype='<i4',
                     data=np.arange(1, 25, dtype='<i4').reshape(4, 6))
    g = f.create_group('grp')
    g.create_dataset('shuf', (8, 8), dtype='<i4',
                     data=np.arange(1, 65, dtype='<i4').reshape(8, 8),
                     chunks=(4, 4), shuffle=True)
    g.create_dataset('defl', (8, 8), dtype='<i4',
                     data=np.arange(1, 65, dtype='<i4').reshape(8, 8),
                     chunks=(4, 4), compression='gzip', compression_opts=4)
    g.create_dataset('sd1', (12,), dtype='<i4',
                     data=np.arange(100, 112, dtype='<i4'), chunks=(3,),
                     shuffle=True, compression='gzip', compression_opts=4)
    g.create_dataset('noisy', (8, 8), dtype='<i4',
                     data=np.array(noisy, dtype='<i4').reshape(8, 8),
                     chunks=(4, 4), compression='gzip', compression_opts=4)
PY
python3 "$TMP/mkfl.py" || { echo "FAIL h5py filter producer"; exit 1; }

for P in fl_ada fl_c fl_ref; do
  if h5ls -r "$TMP/$P.h5" | grep -q "/grp/shuf" &&
     h5ls -r "$TMP/$P.h5" | grep -q "/grp/defl" &&
     h5ls -r "$TMP/$P.h5" | grep -q "/grp/sd1" &&
     h5ls -r "$TMP/$P.h5" | grep -q "/grp/noisy"; then
    ok "filter tree lists on $P"
  else
    no "filter tree lists on $P"
  fi
  for D in /dset_i32 /grp/shuf /grp/defl /grp/sd1 /grp/noisy; do
    "$BIN/read_dataset" "$TMP/$P.h5" "$D" > "$TMP/got_fl.bin" 2>/dev/null || {
      no "our filter read $D on $P runs"
      continue
    }
    python3 -c "import h5py,sys; f=h5py.File('$TMP/$P.h5','r'); sys.stdout.buffer.write(f['$D'][...].tobytes())" > "$TMP/want_fl.bin" 2>/dev/null || {
      no "h5py filter read $D on $P runs"
      continue
    }
    if cmp -s "$TMP/got_fl.bin" "$TMP/want_fl.bin"; then
      ok "our/h5py agree filter $D on $P"
    else
      no "our/h5py agree filter $D on $P"
    fi
  done
done
if h5dump -pH "$TMP/fl_ada.h5" | grep -q "COMPRESSION DEFLATE { LEVEL 4 }" &&
   h5dump -pH "$TMP/fl_ada.h5" | grep -q "PREPROCESSING SHUFFLE" &&
   h5dump -pH "$TMP/fl_ada.h5" | grep -q "CHUNKED ( 4, 4 )"; then
  ok "h5dump reads our filter pipelines"
else
  no "h5dump reads our filter pipelines"
fi

# ---- 7. modern format: h5py libver='latest' producer ----------------
if command -v python3 >/dev/null 2>&1 &&
   python3 -c "import h5py" >/dev/null 2>&1; then
  cat > "$TMP/mklatest.py" <<'PYLAT'
import h5py, numpy as np, sys
p = sys.argv[1]
with h5py.File(p, "w", libver="latest") as f:
    f.create_dataset("contig", data=np.arange(1, 7, dtype="<i4").reshape(2, 3))
    f["contig"].attrs["a"] = np.int32(7)
    g = f.create_group("g")
    g.create_dataset("single", data=np.arange(8, dtype="<i4"),
                     chunks=(8,), compression="gzip", compression_opts=4)
    g.create_dataset("fixed", data=np.arange(64, dtype="<i4"),
                     chunks=(8,), compression="gzip", compression_opts=4)
    g.create_dataset("plain", data=np.arange(12, dtype="<i4"), chunks=(3,))
PYLAT
  python3 "$TMP/mklatest.py" "$TMP/lat_ref.h5" || {
    echo "FAIL h5py latest producer"
    exit 1
  }
  for D in /contig /g/single /g/fixed /g/plain; do
    "$BIN/read_dataset" "$TMP/lat_ref.h5" "$D" > "$TMP/got_lat.bin" 2>/dev/null || {
      no "our latest read $D runs"
      continue
    }
    python3 -c "import h5py,sys; f=h5py.File('$TMP/lat_ref.h5','r'); sys.stdout.buffer.write(f['$D'][...].tobytes())" > "$TMP/want_lat.bin" 2>/dev/null || {
      no "h5py latest read $D runs"
      continue
    }
    if cmp -s "$TMP/got_lat.bin" "$TMP/want_lat.bin"; then
      ok "our/h5py agree latest $D"
    else
      no "our/h5py agree latest $D"
    fi
  done
  "$BIN/list_group" "$TMP/lat_ref.h5" / | LC_ALL=C sort > "$TMP/got_lat_root.txt"
  printf 'contig\ng\n' > "$TMP/want_lat_root.txt"
  if cmp -s "$TMP/got_lat_root.txt" "$TMP/want_lat_root.txt"; then
    ok "our latest root listing"
  else
    no "our latest root listing"
  fi
  if "$BIN/read_attr" "$TMP/lat_ref.h5" /contig a | od -An -tx1 |
       tr -d ' \n' | grep -q '^07000000$'; then
    ok "our latest attribute value"
  else
    no "our latest attribute value"
  fi
else
  echo "skip: python3+h5py absent, latest-format compat skipped"
fi

# ---- 8. dense group/attribute storage (h5py latest) ----------------
if python3 -c "import h5py" >/dev/null 2>&1; then
  python3 - "$TMP/dense_ref.h5" <<'PYDEN'
import h5py, numpy as np, sys
with h5py.File(sys.argv[1], "w", libver="latest") as f:
    t = f.create_dataset("t", data=np.arange(2, dtype="<i4"))
    g = f.create_group("g")
    for i in range(12):
        g["d%02d" % i] = t
    d = f.create_dataset("d", data=np.arange(4, dtype="<i4"))
    for i in range(12):
        d.attrs["a%02d" % i] = np.int32(i)
PYDEN
  "$BIN/list_group" "$TMP/dense_ref.h5" /g | LC_ALL=C sort > "$TMP/got_dense_g.txt"
  python3 -c "import h5py; print('\n'.join(sorted(h5py.File('$TMP/dense_ref.h5','r')['g'].keys())))" > "$TMP/want_dense_g.txt"
  if cmp -s "$TMP/got_dense_g.txt" "$TMP/want_dense_g.txt"; then
    ok "our/h5py agree dense group names"
  else
    no "our/h5py agree dense group names"
  fi
  "$BIN/list_attrs" "$TMP/dense_ref.h5" /d | LC_ALL=C sort > "$TMP/got_dense_a.txt"
  python3 -c "import h5py; print('\n'.join(sorted(h5py.File('$TMP/dense_ref.h5','r')['d'].attrs.keys())))" > "$TMP/want_dense_a.txt"
  if cmp -s "$TMP/got_dense_a.txt" "$TMP/want_dense_a.txt"; then
    ok "our/h5py agree dense attribute names"
  else
    no "our/h5py agree dense attribute names"
  fi
  for P in /g/d07 /d; do
    "$BIN/read_dataset" "$TMP/dense_ref.h5" "$P" > "$TMP/got_dense.bin" 2>/dev/null || {
      no "our dense read $P runs"
      continue
    }
    python3 -c "import h5py,sys; f=h5py.File('$TMP/dense_ref.h5','r'); sys.stdout.buffer.write(f['$P'][...].tobytes())" > "$TMP/want_dense.bin" 2>/dev/null || {
      no "h5py dense read $P runs"
      continue
    }
    if cmp -s "$TMP/got_dense.bin" "$TMP/want_dense.bin"; then
      ok "our/h5py agree dense $P"
    else
      no "our/h5py agree dense $P"
    fi
  done
  if "$BIN/e2e_c_dense" names "$TMP/dense_ref.h5" /g 12 &&
     "$BIN/e2e_c_dense" attrs "$TMP/dense_ref.h5" /d 12; then
    ok "C API dense streaming count"
  else
    no "C API dense streaming count"
  fi
fi

# ---- 9. old-style symbol-table group above 256 links --------------
if python3 -c "import h5py" >/dev/null 2>&1; then
  python3 - "$TMP/sym_ref.h5" <<'PYSYM'
import h5py, numpy as np, sys
with h5py.File(sys.argv[1], "w", libver="earliest") as f:
    d = f.create_dataset("d", data=np.arange(4, dtype="<i4"))
    g = f.create_group("g")
    for i in range(10000):
        g["link_%05d" % i] = d
PYSYM
  "$BIN/list_group" "$TMP/sym_ref.h5" /g > "$TMP/got_sym.txt"
  python3 -c "import h5py; print('\n'.join(sorted(h5py.File('$TMP/sym_ref.h5','r')['g'].keys())))" > "$TMP/want_sym.txt"
  if cmp -s "$TMP/got_sym.txt" "$TMP/want_sym.txt"; then
    ok "our/h5py agree 10000 symbol links"
  else
    no "our/h5py agree 10000 symbol links"
  fi
  if "$BIN/e2e_c_list" "$TMP/sym_ref.h5" /g 10000 \
       link_00000 link_09999; then
    ok "C API exact symbol count"
  else
    no "C API exact symbol count"
  fi
fi

# ---- 10. compact datasets and committed datatypes (v0.16.0) -------
if python3 -c "import h5py" >/dev/null 2>&1; then
  V16="$TMP/v16"
  if python3 "$ROOT/tests/make_v16_fixtures.py" "$V16" >/dev/null; then
    ok "v0.16 fixture encodings"
  else
    no "v0.16 fixture encodings"
  fi
  for f in compact_v1 compact_v2 compact_max; do
    python3 -c "import h5py,sys; sys.stdout.buffer.write(h5py.File(sys.argv[1],'r')['c'][...].tobytes())" \
      "$V16/$f.h5" > "$V16/$f.h5py"
    "$BIN/read_dataset" "$V16/$f.h5" /c > "$V16/$f.ours" 2>/dev/null &&
      cmp -s "$V16/$f.ours" "$V16/$f.h5py" &&
      ok "our/h5py agree $f" || no "our/h5py agree $f"
  done
  for f in committed_v1 committed_v2; do
    python3 -c "import h5py,sys; sys.stdout.buffer.write(h5py.File(sys.argv[1],'r')['x'][...].tobytes())" \
      "$V16/$f.h5" > "$V16/$f.h5py"
    "$BIN/read_dataset" "$V16/$f.h5" /x > "$V16/$f.ours" 2>/dev/null &&
      cmp -s "$V16/$f.ours" "$V16/$f.h5py" &&
      ok "our/h5py agree $f" || no "our/h5py agree $f"
    if "$BIN/e2e_c_attr" "$V16/$f.h5" /x sh 7 >/dev/null; then
      ok "C API committed attribute $f"
    else
      no "C API committed attribute $f"
    fi
  done
  for f in committed_dense_v1 committed_dense_v2; do
    for a in a00 a05 a11; do
      case "$a" in a00) n=0 ;; a05) n=5 ;; a11) n=11 ;; esac
      if "$BIN/e2e_c_attr" "$V16/$f.h5" /x "$a" "$n" >/dev/null; then
        ok "C API dense committed attribute $a $f"
      else
        no "C API dense committed attribute $a $f"
      fi
    done
  done
else
  echo "skip: python3+h5py absent, compact/committed compat skipped"
fi

# ---- 11. writer scale-up: edges, depth 3, >1 MiB (v0.17.0) -------
if python3 -c "import h5py" >/dev/null 2>&1; then
  "$BIN/write_scaled" "$TMP/scaled.h5" || {
    echo "FAIL scaled producer"
    exit 1
  }
  for spec in "edge:(np.arange(1,26).reshape(5,5)).astype(np.int32)" \
              "many:np.arange(4995,dtype=np.int32)" \
              "big:(np.arange(524288,dtype=np.int64) % 65536).astype(np.int32)"; do
    name=${spec%%:*}
    expr=${spec#*:}
    python3 -c "import h5py,numpy as np,sys; \
a=h5py.File(sys.argv[1],'r')['$name'][...]; \
w=$expr; \
sys.stdout.buffer.write(a.tobytes()); \
sys.exit(0 if np.array_equal(a,w) else 1)" "$TMP/scaled.h5"
    if [ $? -eq 0 ]; then
      ok "our writer/h5py agree $name"
    else
      no "our writer/h5py agree $name"
    fi
  done
  if "$BIN/read_dataset" "$TMP/scaled.h5" /edge > "$TMP/edge.got" &&
     python3 -c "import h5py,sys; sys.stdout.buffer.write(h5py.File(sys.argv[1],'r')['edge'][...].tobytes())" \
       "$TMP/scaled.h5" > "$TMP/edge.want" &&
     cmp -s "$TMP/edge.got" "$TMP/edge.want"; then
    ok "our reader agrees on partial-edge chunks"
  else
    no "our reader agrees on partial-edge chunks"
  fi
  if h5dump -pH "$TMP/scaled.h5" 2>/dev/null | grep -q "CHUNKED ( 1 )"; then
    ok "h5dump reads the depth-3 chunk tree"
  else
    no "h5dump reads the depth-3 chunk tree"
  fi
  if "$BIN/e2e_c_large" "$TMP/c_large.h5" >/dev/null; then
    python3 -c "import h5py,numpy as np,sys; \
a=h5py.File(sys.argv[1],'r')['d'][...]; \
w=(np.arange(524288) % 65536).astype(np.int32); \
sys.exit(0 if np.array_equal(a,w) else 1)" "$TMP/c_large.h5"
    if [ $? -eq 0 ]; then
      ok "C API 2 MiB contiguous value"
    else
      no "C API 2 MiB contiguous value"
    fi
  else
    no "C API 2 MiB contiguous value"
  fi
fi

# ---- 12. streamed chunk metadata: >5,000 chunks, depth 4 (v0.18.0)
if python3 -c "import h5py" >/dev/null 2>&1; then
  "$BIN/write_unbounded" "$TMP/unbounded.h5" || {
    echo "FAIL unbounded producer"
    exit 1
  }
  for spec in     "deep:np.arange(300000,dtype=np.int32)"     "pairs:((np.arange(200000)*7) % 65536).astype(np.int32)"     "grid:(np.arange(33*17)+1).reshape(33,17).astype(np.int32)" \
    "cube:(np.arange(256)+1).reshape(2,2,2,2,2,2,2,2).astype(np.int32)"; do
    name=${spec%%:*}
    expr=${spec#*:}
    python3 -c "import h5py,numpy as np,sys; \
a=h5py.File(sys.argv[1],'r')['$name'][...]; \
w=$expr; \
sys.exit(0 if np.array_equal(a,w) else 1)" "$TMP/unbounded.h5"
    if [ $? -eq 0 ]; then
      ok "our writer/h5py agree streamed $name"
    else
      no "our writer/h5py agree streamed $name"
    fi
  done
  if "$BIN/read_dataset" "$TMP/unbounded.h5" /deep > "$TMP/deep.got" &&
     python3 -c "import h5py,sys; sys.stdout.buffer.write(h5py.File(sys.argv[1],'r')['deep'][...].tobytes())" \
       "$TMP/unbounded.h5" > "$TMP/deep.want" &&
     cmp -s "$TMP/deep.got" "$TMP/deep.want"; then
    ok "our reader agrees on the depth-4 tree"
  else
    no "our reader agrees on the depth-4 tree"
  fi
  if h5dump -d /deep "$TMP/unbounded.h5" 2>/dev/null | \
       grep -q "(299999): 299999"; then
    ok "h5dump reads the 300,000-chunk tree"
  else
    no "h5dump reads the 300,000-chunk tree"
  fi
  if "$BIN/e2e_c_chunk_large" "$TMP/c_chunk.h5" >/dev/null; then
    python3 -c "import h5py,numpy as np,sys; \
a=h5py.File(sys.argv[1],'r')['c'][...]; \
w=(np.arange(6000)*3).astype(np.int32); \
sys.exit(0 if np.array_equal(a,w) else 1)" "$TMP/c_chunk.h5"
    if [ $? -eq 0 ]; then
      ok "C API 6,000-chunk streamed value"
    else
      no "C API 6,000-chunk streamed value"
    fi
  else
    no "C API 6,000-chunk streamed value"
  fi

  # ---- dense writes: 15 links and 64+9 attributes through the C ABI
  if "$BIN/e2e_c_dense_write" "$TMP/c_dense.h5" >/dev/null; then
    if python3 -c "import h5py,sys; \
f=h5py.File(sys.argv[1],'r'); \
sys.exit(0 if (len(f.keys())==15 and len(f['d0'].attrs)==64 \
  and len(f.attrs)==9 and int(f['d0'].attrs['a63'])==63 \
  and int(f.attrs['a08'])==108) else 1)" "$TMP/c_dense.h5"; then
      ok "C API dense 15-link/64-attribute write"
    else
      no "C API dense 15-link/64-attribute write"
    fi
  else
    no "C API dense 15-link/64-attribute write"
  fi
fi

echo "compat: $pass passed, $fail failed"
exit "$fail"
