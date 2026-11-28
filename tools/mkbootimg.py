#!/usr/bin/env python3
"""Build an Android boot image (header v1/v2) without the AOSP mkbootimg.

The PyPI "mkbootimg" package is not available on the CI runners, and the
stock Mi 8 boot image is the only header layout that board's bootloader is
known to accept, so the header is taken from a template (shim/boot-header-*.bin,
the first 1632 bytes of a stock Mi 8 boot.img) and patched in place.

Usage:
  mkbootimg.py -o OUT --kernel KERNEL [--ramdisk RAMDISK] [--dtb DTB]
               [--template HDR] [--cmdline "..."] [--name N]
               [--header_version 1|2] [--base B] [--kernel_offset O]
               [--ramdisk_offset O] [--tags_offset O] [--dtb_offset O]
               [--pagesize N] [--os_version X.Y.Z] [--os_patch_level YYYY-MM]
"""
import argparse
import hashlib
import struct
import sys

MAGIC = b'ANDROID!'
HDR_SIZE = 1632          # boot_img_hdr_v1
HDR_SIZE_V2 = 1660       # boot_img_hdr_v2 (recovery_dtbo fields + header_size)


def os_version_encode(spec):
    """AOSP-style 'major.minor.patch' -> the packed os_version word.

    Only used for images built without a template (the boards whose stock
    header is not at hand). The packing of the security patch level bits is
    the one of the AOSP mkbootimg of the xnu-8796 era.
    """
    try:
        major, minor, patch = (int(x) for x in spec.split('.'))
    except ValueError:
        return None
    return (major << 14) | (minor << 7) | patch


def patch_level_encode(spec):
    """'YYYY-MM' -> the security patch level packed into os_version."""
    try:
        year, month = (int(x) for x in spec.split('-'))
    except ValueError:
        return None
    return ((year - 2000) << 25) | (month << 21)


def build(args):
    kernel = open(args.kernel, 'rb').read()
    ramdisk = open(args.ramdisk, 'rb').read() if args.ramdisk else b''
    dtb = open(args.dtb, 'rb').read() if args.dtb else b''

    if args.template:
        hdr = bytearray(open(args.template, 'rb').read(HDR_SIZE))
        if len(hdr) < HDR_SIZE:
            raise SystemExit(f'{args.template}: not a boot header')
        # The bootloader checks the os_version in the header against its own
        # minimum, and the packing of that word is not the one this script
        # implements, so the stock value stays as it is.
        if args.os_version or args.os_patch_level:
            raise SystemExit('--os_version/--os_patch_level cannot be combined with '
                             '--template; the stock header value is kept')
    else:
        hdr = bytearray(HDR_SIZE)
        hdr[0:8] = MAGIC

    page = args.pagesize or struct.unpack('<I', hdr[36:40])[0] or 4096
    base = args.base
    if base is None:
        base = 0
    kernel_addr = base + (args.kernel_offset if args.kernel_offset is not None
                          else struct.unpack('<I', hdr[12:16])[0])
    ramdisk_addr = base + (args.ramdisk_offset if args.ramdisk_offset is not None
                            else struct.unpack('<I', hdr[20:24])[0])
    tags_addr = args.tags_offset if args.tags_offset is not None else struct.unpack('<I', hdr[32:36])[0]
    dtb_addr = base + (args.dtb_offset if args.dtb_offset is not None else 0x1f00000)

    struct.pack_into('<I', hdr, 8, len(kernel))
    struct.pack_into('<I', hdr, 12, kernel_addr)
    struct.pack_into('<I', hdr, 16, len(ramdisk))
    struct.pack_into('<I', hdr, 20, ramdisk_addr)
    struct.pack_into('<I', hdr, 24, 0)                 # second_size
    struct.pack_into('<I', hdr, 28, 0)                 # second_addr
    struct.pack_into('<I', hdr, 32, tags_addr)
    struct.pack_into('<I', hdr, 36, page)
    struct.pack_into('<I', hdr, 40, args.header_version)
    if args.os_version:
        v = os_version_encode(args.os_version)
        if v is None:
            raise SystemExit(f'bad --os_version {args.os_version}')
        struct.pack_into('<I', hdr, 44, v)
    if args.os_patch_level:
        p = patch_level_encode(args.os_patch_level)
        if p is None:
            raise SystemExit(f'bad --os_patch_level {args.os_patch_level}')
        cur = struct.unpack('<I', hdr[44:48])[0]
        struct.pack_into('<I', hdr, 44, (cur & 0x1ffffff) | p)
    if args.name is not None:
        name = args.name.encode()[:15]
        hdr[48:64] = name + b'\0' * (16 - len(name))
    if args.cmdline is not None:
        cmd = args.cmdline.encode()
        if len(cmd) > 511:
            raise SystemExit('cmdline too long')
        hdr[64:576] = cmd + b'\0' * (512 - len(cmd))

    # The image id: SHA-1 over the sizes and the payload (AOSP).
    h = hashlib.sha1()
    h.update(struct.pack('<3I', len(kernel), len(ramdisk), 0))
    h.update(kernel)
    h.update(ramdisk)
    hdr[576:608] = h.digest()

    if args.header_version >= 2:
        # boot_img_hdr_v2: recovery_dtbo fields and header_size.
        struct.pack_into('<I', hdr, 1632, 0)
        struct.pack_into('<I', hdr, 1636, 0)
        struct.pack_into('<I', hdr, 1640, HDR_SIZE_V2)

    out = bytearray(hdr)
    while len(out) % page:
        out += b'\0'

    def place(blob):
        """Append a section to the image at the next page-aligned file offset.

        The load addresses (kernel_addr/ramdisk_addr/dtb_addr) live in the
        header only: the bootloader takes the kernel from file offset
        page_size, the ramdisk from page_size + rnd(kernel_size) and so on -
        exactly like the AOSP mkbootimg and like the stock Mi 8 boot.img,
        whose gzipped kernel starts at file offset 0x1000 while its load
        address is 0x8000. Placing the sections at the load addresses instead
        makes the bootloader load a hole of zeroes.
        """
        nonlocal out
        while len(out) % page:
            out += b'\0'
        out += blob

    place(kernel)
    if ramdisk:
        place(ramdisk)
    if args.header_version >= 2 and dtb:
        place(dtb)

    open(args.output, 'wb').write(bytes(out))
    print(f'{args.output}: {len(out)} bytes, kernel {len(kernel)} @0x{kernel_addr:x}, '
          f'ramdisk {len(ramdisk)} @0x{ramdisk_addr:x}, header v{args.header_version}')


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('-o', '--output', required=True)
    ap.add_argument('--kernel', required=True)
    ap.add_argument('--ramdisk')
    ap.add_argument('--dtb')
    ap.add_argument('--template')
    ap.add_argument('--header_version', type=int, default=1)
    ap.add_argument('--base', type=lambda v: int(v, 0))
    ap.add_argument('--kernel_offset', type=lambda v: int(v, 0))
    ap.add_argument('--ramdisk_offset', type=lambda v: int(v, 0))
    ap.add_argument('--tags_offset', type=lambda v: int(v, 0))
    ap.add_argument('--dtb_offset', type=lambda v: int(v, 0))
    ap.add_argument('--pagesize', type=lambda v: int(v, 0))
    ap.add_argument('--os_version')
    ap.add_argument('--os_patch_level')
    ap.add_argument('--cmdline')
    ap.add_argument('--name')
    args = ap.parse_args()
    build(args)


if __name__ == '__main__':
    main()
