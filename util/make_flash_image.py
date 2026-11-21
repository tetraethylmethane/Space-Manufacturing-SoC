#!/usr/bin/env python3
"""Make a program image for the image loader (rtl/system/img_loader.sv).

  make_flash_image.py <program ELF> <output prefix> [--ram-base 0x0] [--ram-size 0x20000]

Writes <prefix>.bin (header + payload, for util/program_flash_boolean.tcl at
flash offset 0x380000) and <prefix>.hex (one byte per line, for the
simulator's flash model: +flash_image=<prefix>.hex +flash_image_len=<bytes>),
and prints the length in bytes.

Header, little-endian words: magic 0x494D4731, payload length in words,
CRC-32 of the payload (zlib.crc32). The payload is the RAM image from the
ELF's loadable segments, from the RAM base to the end of the last one;
gaps are zero.
"""
import argparse
import struct
import sys
import zlib

MAGIC = 0x494D4731


def ram_image(elf, base, size):
    data = open(elf, 'rb').read()
    if data[:4] != b'\x7fELF' or data[4] != 1 or data[5] != 1:
        sys.exit(f'{elf}: not a 32-bit little-endian ELF')
    phoff, = struct.unpack_from('<I', data, 0x1C)
    phentsize, phnum = struct.unpack_from('<HH', data, 0x2A)
    image = bytearray()
    for i in range(phnum):
        p_type, p_offset, _, p_paddr, p_filesz, _, _, _ = struct.unpack_from('<8I', data, phoff + i * phentsize)
        if p_type != 1 or p_filesz == 0:  # PT_LOAD with contents
            continue
        start = p_paddr - base
        if start < 0 or start + p_filesz > size:
            sys.exit(f'{elf}: segment at {p_paddr:#x} is outside the RAM')
        if len(image) < start + p_filesz:
            image.extend(bytes(start + p_filesz - len(image)))
        image[start:start + p_filesz] = data[p_offset:p_offset + p_filesz]
    image.extend(bytes(-len(image) % 4))
    return bytes(image)


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('elf')
    ap.add_argument('prefix')
    ap.add_argument('--ram-base', type=lambda x: int(x, 0), default=0)
    ap.add_argument('--ram-size', type=lambda x: int(x, 0), default=0x20000)
    a = ap.parse_args()
    payload = ram_image(a.elf, a.ram_base, a.ram_size)
    out = struct.pack('<III', MAGIC, len(payload) // 4, zlib.crc32(payload)) + payload
    open(a.prefix + '.bin', 'wb').write(out)
    with open(a.prefix + '.hex', 'w') as f:
        f.write(''.join(f'{b:02x}\n' for b in out))
    print(len(out))


if __name__ == '__main__':
    main()
