#!/usr/bin/env python3
"""LZFSE decoder using the system libcompression (macOS has no lzfse CLI).

    lzfse_decode.py < in.bvx2 > out.bin

Drop-in replacement for `lzfse -decode` as used by tools/adt.py.
"""
import ctypes
import ctypes.util
import sys

WORKSPACE = 1 << 20


def decode(src: bytes) -> bytes:
    lib = ctypes.CDLL(ctypes.util.find_library('compression') or '/usr/lib/libcompression.dylib')
    lib.lzfse_decode_buffer.argtypes = [ctypes.c_void_p, ctypes.c_size_t,
                                        ctypes.c_void_p, ctypes.c_size_t, ctypes.c_void_p]
    lib.lzfse_decode_buffer.restype = ctypes.c_size_t
    src_buf = ctypes.create_string_buffer(src)
    scratch = ctypes.create_string_buffer(WORKSPACE)
    size = max(len(src) * 8, 1 << 20)
    for _ in range(12):
        dst = ctypes.create_string_buffer(size)
        n = lib.lzfse_decode_buffer(dst, size, src_buf, len(src), scratch)
        if n:
            return dst.raw[:n]
        if n == 0 and size > (1 << 30):
            raise SystemExit('lzfse: decode failed')
        size *= 4
    raise SystemExit('lzfse: output buffer too small')


def main():
    data = sys.stdin.buffer.read()
    if not data:
        raise SystemExit('lzfse_decode: empty input')
    sys.stdout.buffer.write(decode(data))


if __name__ == '__main__':
    main()
