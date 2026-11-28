#!/bin/bash
# Build the shim and wrap it in an Android boot image.
#
# The boot image layout has to match what the board's bootloader accepts:
# the Mi 8 stock image is header v1 with a gzipped kernel and the board DTB
# appended right after the gzip stream, and its header (os_version, addresses)
# is taken verbatim from a stock Mi 8 boot.img (shim/boot-header-dipper.bin).
set -euo pipefail
SHIMDIR=$(cd "$(dirname "$0")" && pwd)
REPO=$(dirname "$SHIMDIR")
cd "$SHIMDIR"

# Board: fajita (OnePlus 6T) or dipper (Mi 8). The board env file carries the
# panel geometry, the default board DTB and the boot header template.
BOARD=${BOARD:-fajita}
ENVFILE=$REPO/tools/${BOARD}.env
[ -f "$ENVFILE" ] || { echo "error: no board env $ENVFILE" >&2; exit 1; }
# shellcheck disable=SC1090
. "$ENVFILE"
# The board DTB: the downstream tree of that board.
DTB=${DTB:-$REPO/$DTB_DEFAULT}
# 1: the stock layout - header v1, the DTB appended to the kernel blob (both
# the fajita and the Mi 8 stock boot images start with 1f 8b at the kernel
# offset -> Image.gz-dtb). 2: header v2 with a separate dtb section, which the
# OnePlus ABL refuses.
HDR=${SHIM_HDR:-1}
# Boot image builder. Without a template the stock AOSP mkbootimg is used
# (fajita); with one, our own builder patches the stock board header.
if [ -n "${MKBOOTIMG:-}" ]; then
	MKBOOTIMG_CMD=("$MKBOOTIMG")
elif [ -n "${HEADER_TEMPLATE:-}" ]; then
	MKBOOTIMG_CMD=(python3 "$REPO/tools/mkbootimg.py" --template "$REPO/$HEADER_TEMPLATE")
else
	MKBOOTIMG_CMD=(mkbootimg)
fi
CC=aarch64-linux-gnu-gcc
OBJCOPY=aarch64-linux-gnu-objcopy
CFLAGS="-O2 -ffreestanding -nostdlib -fno-pic -mgeneral-regs-only -mstrict-align -fno-stack-protector -Wall -Wextra"
# Board geometry from the env file (see tools/<board>.env).
CFLAGS="$CFLAGS -DFB_BASE=${FB_BASE}UL -DFB_W=${FB_W} -DFB_H=${FB_H} -DFB_STRIDE=${FB_STRIDE}UL -DFB_PHYS=${FB_BASE}UL"
echo "board=$BOARD fb=$FB_BASE ${FB_W}x${FB_H} dtb=$DTB hdr=$HDR"
mkdir -p out
for f in start.S shim.c console.c mmu.c fdt.c loader.c ufs.c; do
	$CC $CFLAGS -c $f -o out/${f%.*}.o
done
# The image runs wherever ABL puts it with no relocation pass: only the
# header's image_size (start.o, linked at 0) may be an absolute address.
abs=$(aarch64-linux-gnu-readelf -r out/shim.o out/console.o out/mmu.o out/fdt.o out/loader.o out/ufs.o | grep -c ABS64 || true)
[ "$abs" = 0 ] || { echo "error: $abs absolute relocations in C objects" >&2; exit 1; }
$CC $CFLAGS -static -T shim.ld -Wl,--build-id=none -Wl,--no-warn-rwx-segments -Wl,-N \
	out/start.o out/shim.o out/console.o out/mmu.o out/fdt.o out/loader.o out/ufs.o -o out/shim.elf
$OBJCOPY -O binary out/shim.elf out/Image
# ABL copies the file; pad to image_size so .bss/stacks exist as zeroed bytes.
size=$(aarch64-linux-gnu-nm out/shim.elf | awk '$3=="_end"{print strtonum("0x"$1)}')
truncate -s "$size" out/Image
# Ramdisk: an xnu payload (tools/mkpayload.py) if given as $1, else an empty
# newc cpio (ABL dislikes a zero-size ramdisk on some builds) -> diagnostics.
if [ -n "${1:-}" ]; then
	cp "$1" out/ramdisk.bin
else
	(cd out && rm -rf rd && mkdir rd && cd rd && find . | cpio -o -H newc --quiet | gzip -9 > ../ramdisk.bin)
fi
# The stock os_version of the board header is kept as it is (the bootloader
# checks it against its minimum); OS_VERSION= overrides it when set.
OS_ARGS=()
if [ -n "${OS_VERSION:-}" ]; then
	OS_ARGS+=(--os_version "$OS_VERSION")
fi
if [ -n "${OS_PATCH_LEVEL:-}" ]; then
	OS_ARGS+=(--os_patch_level "$OS_PATCH_LEVEL")
fi
if [ "$HDR" = 1 ]; then
	# Stock layout: gzipped Image with the DTB appended right after the gzip
	# stream (both stock fajita boot images start with 1f 8b at the kernel
	# offset -> Image.gz-dtb), header v1 and no dtb section. ABL gunzips the
	# kernel and puts the DTB directly after the decompressed image, which is
	# exactly where fdt_locate() looks (_end).
	gzip -9 -n -c out/Image > out/Image.gz
	cat out/Image.gz "$DTB" > out/Image.gz-dtb
	"${MKBOOTIMG_CMD[@]}" --header_version 1 --kernel out/Image.gz-dtb --ramdisk out/ramdisk.bin \
		--base 0 --kernel_offset 0x8000 --ramdisk_offset 0x1000000 \
		--tags_offset 0x100 --pagesize 4096 \
		"${OS_ARGS[@]}" --cmdline "console=null" -o out/shim-boot.img
else
	"${MKBOOTIMG_CMD[@]}" --header_version 2 --kernel out/Image --ramdisk out/ramdisk.bin \
		--dtb "$DTB" --base 0 --kernel_offset 0x8000 --ramdisk_offset 0x1000000 \
		--tags_offset 0x100 --dtb_offset 0x1f00000 --pagesize 4096 \
		"${OS_ARGS[@]}" --cmdline "console=null" -o out/shim-boot.img
fi
# Host render of the console layout.
gcc -O1 -Wall -o out/host_test console.c host_test.c && ./out/host_test
ls -l out/Image out/shim-boot.img
