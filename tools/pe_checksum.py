#!/usr/bin/env python3
"""Write the PE checksum into a .sys file (Windows refuses drivers without one)."""
import struct
import sys

path = sys.argv[1]
b = bytearray(open(path, "rb").read())
off = struct.unpack_from("<I", b, 0x3C)[0] + 24 + 64
struct.pack_into("<I", b, off, 0)
s = 0
for i in range(0, len(b) - len(b) % 2, 2):
    s += b[i] | (b[i + 1] << 8)
    s = (s & 0xFFFF) + (s >> 16)
s = (s & 0xFFFF) + (s >> 16) + len(b)
struct.pack_into("<I", b, off, s)
open(path, "wb").write(b)
print(f"{path}: checksum {s:#x}")
