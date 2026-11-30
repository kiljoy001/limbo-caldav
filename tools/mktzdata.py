#!/usr/bin/env python3
"""Compile TZif files into the Limbo tzdata blob described in DESIGN.md.

Usage: mktzdata.py ZONEINFO_DIR OUT VERSION

ZONEINFO_DIR is a directory of TZif files (the tzdata Python package's
zoneinfo works).  It is read only; nothing is fetched.
"""
import os
import struct
import sys


def parse_tzif(data):
    if len(data) < 44 or data[:4] != b"TZif":
        raise ValueError("not a TZif file")
    version = data[4:5]
    counts = struct.unpack(">6I", data[20:44])
    isutcnt, isstdcnt, leapcnt, timecnt, typecnt, charcnt = counts

    def block(off, tsize):
        times = []
        for i in range(timecnt):
            if tsize == 8:
                times.append(struct.unpack(">q", data[off:off + 8])[0])
            else:
                times.append(struct.unpack(">i", data[off:off + 4])[0])
            off += tsize
        idx = list(data[off:off + timecnt])
        off += timecnt
        types = []
        for i in range(typecnt):
            utoff, isdst, abbrind = struct.unpack(">iBB", data[off:off + 6])
            types.append((utoff, isdst, abbrind))
            off += 6
        chars = data[off:off + charcnt]
        off += charcnt
        off += leapcnt * (tsize + 4)
        off += isstdcnt + isutcnt
        return times, idx, types, chars, off

    if version in (b"2", b"3", b"4"):
        _, _, _, _, off = block(44, 4)
        if len(data) < off + 44:
            raise ValueError("truncated v2 header")
        counts2 = struct.unpack(">6I", data[off + 20:off + 44])
        isutcnt, isstdcnt, leapcnt, timecnt, typecnt, charcnt = counts2
        times, idx, types, chars, off = block(off + 44, 8)
        tail = ""
        if off < len(data) and data[off:off + 1] == b"\n":
            end = data.find(b"\n", off + 1)
            if end < 0:
                end = len(data)
            tail = data[off + 1:end].decode("ascii", "replace")
        return times, idx, types, chars, tail
    times, idx, types, chars, off = block(44, 4)
    return times, idx, types, chars, ""


def abbr(chars, i):
    end = chars.find(b"\0", i)
    if end < 0:
        end = len(chars)
    return chars[i:end].decode("ascii", "replace")


def zone_blob(path):
    data = open(path, "rb").read()
    times, idx, types, chars, tail = parse_tzif(data)
    # Initial state: type 0, before the first transition.
    trans = [(-(1 << 63), types[0][0], types[0][1], abbr(chars, types[0][2]))]
    for t, i in zip(times, idx):
        if i >= len(types):
            raise ValueError("bad type index")
        off, isdst, ai = types[i]
        trans.append((t, off, isdst, abbr(chars, ai)))
    out = [struct.pack(">II", len(trans), 1 if tail else 0)]
    for at, off, isdst, name in trans:
        nb = name.encode("ascii", "replace")[:255]
        out.append(struct.pack(">qiBB", at, off, 1 if isdst else 0, len(nb)))
        out.append(nb)
    if tail:
        tb = tail.encode("ascii", "replace")[:65535]
        out.append(struct.pack(">iBBH", types[0][0], 0, 0, len(tb)))
        out.append(tb)
    return b"".join(out)


def main():
    if len(sys.argv) != 4:
        sys.stderr.write("usage: mktzdata.py ZONEINFO_DIR OUT VERSION\n")
        return 2
    root, outpath, version = sys.argv[1], sys.argv[2], sys.argv[3]
    skip = {"zone.tab", "zone1970.tab", "iso3166.tab", "leapseconds",
            "tzdata.zi", "zonenow.tab", "+VERSION"}
    names = []
    for dirpath, dirnames, filenames in os.walk(root):
        dirnames[:] = [d for d in dirnames if d not in ("posix", "right")]
        for fn in filenames:
            if fn in skip or fn.startswith("."):
                continue
            full = os.path.join(dirpath, fn)
            rel = os.path.relpath(full, root).replace(os.sep, "/")
            names.append(rel)
    names.sort()
    blobs = []
    kept = []
    for name in names:
        full = os.path.join(root, name)
        try:
            if open(full, "rb").read(4) != b"TZif":
                continue
        except OSError:
            continue
        kept.append(name)
    names = kept
    blobs = []
    for name in names:
        try:
            blobs.append(zone_blob(os.path.join(root, name)))
        except Exception as e:
            sys.stderr.write("mktzdata: %s: %s\n" % (name, e))
            return 1
    version_bytes = version.encode("ascii")[:16].ljust(16, b"\0")
    indexoff = 4 + 16 + 4 + 4
    index = []
    indexlen = sum(2 + len(n.encode("utf-8")) + 8 for n in names)
    off = indexoff + indexlen
    for name, blob in zip(names, blobs):
        nb = name.encode("utf-8")
        if len(nb) > 65535:
            raise ValueError("name too long")
        index.append(struct.pack(">H", len(nb)) + nb +
                     struct.pack(">II", off, len(blob)))
        off += len(blob)
    header = b"TZDB" + version_bytes + struct.pack(">II", len(names), indexoff)
    out = header + b"".join(index) + b"".join(blobs)
    with open(outpath, "wb") as f:
        f.write(out)
    with open(outpath + ".version", "w") as f:
        f.write(version + "\n")
    print("mktzdata: %d zones, %d bytes, version %s" % (len(names), len(out), version))
    return 0


if __name__ == "__main__":
    sys.exit(main())
