#!/usr/bin/env python3
# Copyright 2026 Ryan
# SPDX-License-Identifier: Apache-2.0
#
# Generate the v0.16.0 compact/shared fixtures and assert the on-disk
# encodings the reader depends on. A libhdf5 change that moves these
# bytes fails here instead of silently invalidating the design.
#
# Usage: make_v16_fixtures.py <output-dir>

import os
import struct
import sys

import h5py
import numpy as np


def fail(msg):
    sys.stderr.write("fixture assertion: " + msg + "\n")
    sys.exit(1)


def checked(cond, msg):
    if not cond:
        fail(msg)


def find_v1_messages(blob, addr):
    """Yield (type, size, flags, body_pos) for a v1 object header."""
    checked(blob[addr] == 1, "expected a v1 object header at %d" % addr)
    count = struct.unpack_from("<H", blob, addr + 2)[0]
    end = addr + 16 + struct.unpack_from("<I", blob, addr + 8)[0]
    pos = addr + 16
    for _ in range(count):
        typ, size = struct.unpack_from("<HH", blob, pos)
        flags = blob[pos + 4]
        yield typ, size, flags, pos + 8
        pos += 8 + size + ((-size) % 8)
        if pos > end:
            break


def v2_messages(blob, addr):
    """Yield (type, size, flags, body_pos) across OHDR/OCHK chunks."""
    checked(blob[addr:addr + 4] == b"OHDR", "expected OHDR at %d" % addr)
    flags = blob[addr + 5]
    corder = bool(flags & 4)
    hdr = 6 if corder else 4
    queue = [(addr, None)]
    while queue:
        base, blen = queue.pop(0)
        if blen is None:
            pos = base + 6
            if flags & 0x20:
                pos += 16
            if flags & 0x10:
                pos += 4
            width = 1 << (flags & 3)
            size = int.from_bytes(blob[pos:pos + width], "little")
            pos += width
            end = pos + size
        else:
            checked(blob[base:base + 4] == b"OCHK", "expected OCHK")
            pos = base + 4
            end = base + blen - 4
        while pos + hdr <= end:
            typ = blob[pos]
            size = struct.unpack_from("<H", blob, pos + 1)[0]
            mflags = blob[pos + 3]
            body = pos + hdr
            yield typ, size, mflags, body
            if typ == 16:
                a = int.from_bytes(blob[body:body + 8], "little")
                ln = int.from_bytes(blob[body + 8:body + 16], "little")
                if ln > 0:
                    queue.append((a, ln))
            pos += hdr + size
            if pos > end:
                break


def messages(path, name):
    with h5py.File(path, "r") as f:
        addr = h5py.h5o.get_info(f[name].id).addr
    blob = open(path, "rb").read()
    if blob[addr:addr + 4] == b"OHDR":
        return blob, list(v2_messages(blob, addr))
    return blob, list(find_v1_messages(blob, addr))


def make_compact(path, libver):
    with h5py.File(path, "w", libver=libver) as f:
        f.create_dataset("pad", data=np.zeros(256, dtype="<i4"))
        sp = h5py.h5s.create_simple((4,))
        dt = h5py.h5t.py_create(np.dtype("<i4"))
        dcpl = h5py.h5p.create(h5py.h5p.DATASET_CREATE)
        dcpl.set_layout(h5py.h5d.COMPACT)
        ds = h5py.h5d.create(f.id, b"c", dt, sp, dcpl=dcpl)
        ds.write(h5py.h5s.ALL, h5py.h5s.ALL, np.arange(4, dtype="<i4"))
    blob, msgs = messages(path, "c")
    layouts = [m for m in msgs if m[0] == 8]
    checked(len(layouts) == 1, "one layout message")
    _, _, _, body = layouts[0]
    checked(blob[body] == 3, "layout version 3")
    checked(blob[body + 1] == 0, "compact class")
    size = struct.unpack_from("<H", blob, body + 2)[0]
    checked(size == 16, "compact size 16")
    checked(blob[body + 4:body + 20] ==
            struct.pack("<4i", 0, 1, 2, 3), "compact bytes")


def make_compact_max(path):
    # Measured libhdf5 2.0: creation succeeds through 65,531 bytes but
    # reopening fails above 65,523 ("message not aligned"), so the
    # readable ceiling we exercise is 65,523. Creation at 65,532 is
    # refused outright.
    with h5py.File(path, "w", libver="earliest") as f:
        n = 65523
        sp = h5py.h5s.create_simple((n,))
        dt = h5py.h5t.py_create(np.dtype("u1"))
        dcpl = h5py.h5p.create(h5py.h5p.DATASET_CREATE)
        dcpl.set_layout(h5py.h5d.COMPACT)
        ds = h5py.h5d.create(f.id, b"c", dt, sp, dcpl=dcpl)
        ds.write(h5py.h5s.ALL, h5py.h5s.ALL, np.arange(n, dtype="u1"))
    blob, msgs = messages(path, "c")
    layout = [m for m in msgs if m[0] == 8][0]
    checked(struct.unpack_from("<H", blob, layout[3] + 2)[0] == 65523,
            "max compact size")
    with h5py.File(path, "r") as f:
        checked(f["c"].shape == (65523,), "max compact reopens")
    try:
        with h5py.File(path + ".over", "w", libver="earliest") as f:
            sp = h5py.h5s.create_simple((65532,))
            dt = h5py.h5t.py_create(np.dtype("u1"))
            dcpl = h5py.h5p.create(h5py.h5p.DATASET_CREATE)
            dcpl.set_layout(h5py.h5d.COMPACT)
            ds = h5py.h5d.create(f.id, b"c", dt, sp, dcpl=dcpl)
            ds.write(h5py.h5s.ALL, h5py.h5s.ALL, np.arange(65532, dtype="u1"))
    except Exception:
        pass
        try:
            os.remove(path + ".over")
        except OSError:
            pass
    else:
        fail("libhdf5 accepted 65,532 compact bytes")


def make_committed(path, libver):
    with h5py.File(path, "w", libver=libver) as f:
        f.create_dataset("pad", data=np.zeros(256, dtype="<i4"))
        t = h5py.h5t.py_create(np.dtype("<i4"))
        t.commit(f.id, b"ct")
        sp = h5py.h5s.create_simple((4,))
        ds = h5py.h5d.create(f.id, b"x", t, sp)
        ds.write(h5py.h5s.ALL, h5py.h5s.ALL, np.arange(4, dtype="<i4"))
        scalar = h5py.h5s.create(h5py.h5s.SCALAR)
        aid = h5py.h5a.create(ds, b"sh", t, scalar)
        aid.write(np.array(7, dtype="<i4"))
        with h5py.File(path, "r") as g:
            ct_addr = h5py.h5o.get_info(g["ct"].id).addr

    blob, msgs = messages(path, "x")
    types = [m for m in msgs if m[0] == 3]
    checked(len(types) == 1, "one datatype message")
    _, _, flags, body = types[0]
    checked(flags & 0x02, "dataset datatype shared flag")
    checked(blob[body] == 2 and blob[body + 1] == 2,
            "shared version 2 type 2")
    checked(int.from_bytes(blob[body + 2:body + 10], "little") == ct_addr,
            "committed address")

    attrs = [m for m in msgs if m[0] == 12]
    checked(len(attrs) == 1, "one attribute message")
    _, _, _, abody = attrs[0]
    checked(blob[abody] in (2, 3), "attribute version 2/3")
    checked(blob[abody + 1] & 0x01, "attribute datatype shared flag")
    tsize = struct.unpack_from("<H", blob, abody + 4)[0]
    checked(tsize >= 10, "attribute type field holds the reference")
    # Offsets: v2 has an 8-byte header, v3 adds one charset byte.
    fixed = 9 if blob[abody] == 3 else 8
    nsize = struct.unpack_from("<H", blob, abody + 2)[0]
    toff = abody + fixed + nsize
    checked(blob[toff] == 2 and blob[toff + 1] == 2,
            "attribute shared reference body")
    checked(int.from_bytes(blob[toff + 2:toff + 10], "little") == ct_addr,
            "attribute committed address")

    blob, msgs = messages(path, "ct")
    types = [m for m in msgs if m[0] == 3]
    checked(len(types) == 1, "one committed datatype message")
    _, _, cflags, _ = types[0]
    checked(cflags == 0x05, "committed target flags 0x05")


def make_dense_committed(path, libver):
    with h5py.File(path, "w", libver=libver) as f:
        f.create_dataset("pad", data=np.zeros(256, dtype="<i4"))
        t = h5py.h5t.py_create(np.dtype("<i4"))
        t.commit(f.id, b"ct")
        sp = h5py.h5s.create_simple((4,))
        ds = h5py.h5d.create(f.id, b"x", t, sp)
        ds.write(h5py.h5s.ALL, h5py.h5s.ALL, np.arange(4, dtype="<i4"))
        scalar = h5py.h5s.create(h5py.h5s.SCALAR)
        for i in range(12):
            aid = h5py.h5a.create(ds, ("a%02d" % i).encode(), t, scalar)
            aid.write(np.array(i, dtype="<i4"))
    with h5py.File(path, "r") as f:
        checked(len(f["x"].attrs) == 12, "12 dense attributes")


def main():
    if len(sys.argv) != 2:
        sys.stderr.write("usage: make_v16_fixtures.py <out-dir>\n")
        return 2
    out = sys.argv[1]
    os.makedirs(out, exist_ok=True)

    make_compact(os.path.join(out, "compact_v1.h5"), "earliest")
    make_compact(os.path.join(out, "compact_v2.h5"), "latest")
    make_compact_max(os.path.join(out, "compact_max.h5"))
    make_committed(os.path.join(out, "committed_v1.h5"), "earliest")
    make_committed(os.path.join(out, "committed_v2.h5"), "latest")
    make_dense_committed(os.path.join(out, "committed_dense_v1.h5"), "earliest")
    make_dense_committed(os.path.join(out, "committed_dense_v2.h5"), "latest")
    print("v0.16.0 fixtures: compact v1/v2 + max, committed v1/v2")
    return 0


if __name__ == "__main__":
    sys.exit(main())
