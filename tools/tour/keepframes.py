#!/usr/bin/env python3
"""Marks every frame of a GIF to be kept under the next one (disposal 1).

ffmpeg 9 marked some whole frames to be cleared to the background once
shown, and the small changed rectangle that came next then sat on an
empty canvas: a viewer showed that frame all but blank, black or white.
With every frame opaque, keeping each under the next is always right.
"""
import sys

path = sys.argv[1]
data = bytearray(open(path, "rb").read())
position = 13
if data[10] & 0x80:
    position += 3 * (2 ** ((data[10] & 7) + 1))
while position < len(data):
    block = data[position]
    if block == 0x21:
        label = data[position + 1]
        position += 2
        if label == 0xF9 and data[position] >= 1:
            packed = position + 1
            data[packed] = (data[packed] & ~0x1C) | (1 << 2)
        while data[position] != 0:
            position += data[position] + 1
        position += 1
    elif block == 0x2C:
        packed = data[position + 9]
        position += 10
        if packed & 0x80:
            position += 3 * (2 ** ((packed & 7) + 1))
        position += 1
        while data[position] != 0:
            position += data[position] + 1
        position += 1
    elif block == 0x3B:
        break
    else:
        sys.exit(f"{path}: unexpected block {block:#x} at {position}")
open(path, "wb").write(data)
