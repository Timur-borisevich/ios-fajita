#!/usr/bin/env python3
"""Android sparse image <-> raw конвертер (для rootfs Mobian).

s2r:  sparse -> raw ext4 (разворачивает FILL/DONT_CARE)
r2s:  raw ext4 -> sparse (нулевые блоки -> DONT_CARE, быстрая прошивка fastboot)

Проверено 27.11.2026 на mobian-sdm845-phosh-20261122.rootfs.img:
образ = 28-байтный заголовок + 16325 чанков (8156 RAW, 8169 FILL),
размер ext4 = 1 952 864 блока = 7 998 929 744 байт.
"""
import os
import struct
import sys

SPARSE_MAGIC = 0xED26FF3A
CHUNK_RAW = 0xCAC1
CHUNK_FILL = 0xCAC2
CHUNK_DONT_CARE = 0xCAC3
CHUNK_CRC32 = 0xCAC4

HDR = struct.Struct("<IHHHHIIII")  # magic, major, minor, hdr_sz, chunk_hdr_sz, blk_sz, total_blks, total_chunks, checksum
CH = struct.Struct("<HHII")        # type, reserved, chunk_sz, total_sz


def sparse_to_raw(src, dst):
    with open(src, "rb") as f:
        (magic, major, minor, file_hdr_sz, chunk_hdr_sz, blk_sz, total_blks,
         total_chunks, _csum) = HDR.unpack(f.read(HDR.size))
        if magic != SPARSE_MAGIC:
            raise SystemExit("not a sparse image: %08x" % magic)
        f.seek(file_hdr_sz)
        written = 0
        n_raw = n_fill = n_dc = 0
        with open(dst, "wb") as o:
            for _ in range(total_chunks):
                ch = f.read(chunk_hdr_sz)
                if len(ch) < chunk_hdr_sz:
                    raise SystemExit("truncated chunk header")
                ctype, _res, chunk_sz, total_sz = CH.unpack(ch)
                if ctype == CHUNK_RAW:
                    data = f.read(chunk_sz * blk_sz)
                    if len(data) != chunk_sz * blk_sz:
                        raise SystemExit("truncated raw chunk")
                    o.write(data)
                    written += len(data)
                    n_raw += 1
                elif ctype == CHUNK_FILL:
                    pat = f.read(total_sz - chunk_hdr_sz)
                    nbytes = chunk_sz * blk_sz
                    reps, rem = divmod(nbytes, len(pat))
                    o.write(pat * reps + pat[:rem])
                    written += nbytes
                    n_fill += 1
                elif ctype == CHUNK_DONT_CARE:
                    nbytes = chunk_sz * blk_sz
                    o.write(b"\0" * nbytes)
                    written += nbytes
                    n_dc += 1
                elif ctype == CHUNK_CRC32:
                    f.read(total_sz - chunk_hdr_sz)
                else:
                    raise SystemExit("unknown chunk type %08x" % ctype)
        expect = total_blks * blk_sz
        if written != expect:
            raise SystemExit("size mismatch: wrote %d, expected %d" % (written, expect))
    print("s2r -> %s : %d bytes (%d raw, %d fill, %d dont_care chunks)"
          % (dst, written, n_raw, n_fill, n_dc))
    return written


def raw_to_sparse(src, dst, blk_sz=4096):
    """Нулевые блоки превращаются в DONT_CARE — образ получается в разы меньше."""
    total = os.path.getsize(src)
    total_blks = total // blk_sz
    zero = b"\0" * blk_sz
    with open(src, "rb") as f, open(dst, "wb") as o:
        o.write(HDR.pack(SPARSE_MAGIC, 1, 0, HDR.size, CH.size, blk_sz,
                         total_blks, 0, 0))
        chunks = 0
        pending_dc = 0  # блоки, помеченные DONT_CARE, идут одним чанком

        def flush_dc():
            nonlocal pending_dc, chunks
            if pending_dc:
                # В формате sparse у DONT_CARE нет payload: total_sz = только
                # заголовок (12 байт). Если указать больше, fastboot/simg
                # потеряет синхронизацию и ошибётся "failed reading".
                o.write(CH.pack(CHUNK_DONT_CARE, 0, pending_dc, CH.size))
                chunks += 1
                pending_dc = 0

        while True:
            blk = f.read(blk_sz)
            if not blk:
                break
            if len(blk) < blk_sz:
                blk += b"\0" * (blk_sz - len(blk))
            if blk == zero:
                pending_dc += 1
                continue
            flush_dc()
            # собираем подряд идущие непустые блоки в RAW-чанк (до 4 МБ)
            data = [blk]
            while len(data) < 1024:
                nxt = f.read(blk_sz)
                if not nxt:
                    break
                if len(nxt) < blk_sz:
                    nxt += b"\0" * (blk_sz - len(nxt))
                if nxt == zero:
                    pending_dc += 1
                    break
                data.append(nxt)
            payload = b"".join(data)
            o.write(CH.pack(CHUNK_RAW, 0, len(data), CH.size + len(payload)))
            o.write(payload)
            chunks += 1
        flush_dc()
        o.seek(20)  # поле total_chunks
        o.write(struct.pack("<I", chunks))
    print("r2s -> %s : %d chunks, %d bytes (исходник %d)"
          % (dst, chunks, os.path.getsize(dst), total))
    return chunks


if __name__ == "__main__":
    mode, src, dst = sys.argv[1], sys.argv[2], sys.argv[3]
    if mode == "s2r":
        sparse_to_raw(src, dst)
    elif mode == "r2s":
        raw_to_sparse(src, dst)
    else:
        raise SystemExit("usage: %s s2r|r2s src dst" % sys.argv[0])
