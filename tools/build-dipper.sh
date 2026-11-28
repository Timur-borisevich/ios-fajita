#!/usr/bin/env bash
# Build the dipper (Xiaomi Mi 8) ADT + payload + shim boot image.
#
#   XNU_KERNEL=xnu/out/kernel.development.sweet DTB=boards/dipper/dipper.dtb \
#       tools/build-dipper.sh
#
# The Mi 8 shares the SDM845 platform with fajita (same splash framebuffer at
# 0x9d400000, same UFS host, same GIC, same IMEM); the differences are the
# panel height (2248 instead of 2340), the size of the upper RAM bank and the
# touch controller (ST FTS instead of Synaptics RMI4 - not ported yet, so
# sweettouch stays off).
set -euo pipefail
cd "$(dirname "$0")/.."
export PATH="$HOME/.local/bin:$PATH"
# shellcheck disable=SC1091
. tools/dipper.env

XNU_KERNEL=${XNU_KERNEL:-xnu/out/kernel.development.sweet}
DTB=${DTB:-boards/dipper/dipper.dtb}
ADT=${ADT:-shim/out/dipper.adt}
PAYLOAD=${PAYLOAD:-shim/out/payload.bin}
BOARD=dipper
# The Mi 8 touch is an ST FTS on I2C (a98000, 0x49). The fajita patches bring
# a Synaptics RMI4 driver, which does not apply here, so the touch stays off
# until the ST FTS driver is ported. Same for the PM8998 keys: sweettouch=0 /
# sweetkeys=0 keep the kernel from touching hardware it does not know.
CMDLINE=${CMDLINE:-"debug=0xc serial=3 cpus=8 sweetsmp=1 keepsyms=1 -noprogress nointr_consio=1 rd=ufsroot0 unentitled_ios_sim_launch=1 ignition_level=1 wdt_test=no_user_checkin ufsrw=1 rootrw=1 launchd_unsecure_cache=1 wdt=-1 sweetfb_hz=10 sweetecon=1 sweetfb_noconsole=1 sweetlog=1 sweettouch=0 sweetkeys=0 rpmhrsc=0x179e0000 rpmhtcs=0x179e0d00"}

[[ -f "$XNU_KERNEL" ]] || { echo "missing XNU kernel: $XNU_KERNEL" >&2; exit 1; }
[[ -f "$DTB" ]] || { echo "missing board DTB: $DTB" >&2; exit 1; }

mkdir -p shim/out
python3 tools/mkadt.py "$ADT" --highmem --board=dipper
# Firmware the drivers want before there is a root travels in the payload, not
# in git: mkpayload.py --blob announces each file as sweetfwN=<pa>:<size>.
BLOB_ARGS=()
for f in ${GPU_FW:-$HOME/gpu-fw/a630_gmu.bin}; do
	[[ -f "$f" ]] && BLOB_ARGS+=(--blob "$f")
done
# A second blob: 64 KiB of zeroes, the memory the GMU reaches through the GPU
# SMMU (page tables, dummy, HFI, dump, log). Nothing of it is committed.
GMEM_BLOB=${GMEM_BLOB:-$HOME/gpu-fw/gmem.bin}
SQE_FW=${SQE_FW:-$HOME/gpu-fw/a630_sqe.fw}
ZAP_MDT=${ZAP_MDT:-$HOME/gpu-fw/a630_zap.mdt}
ZAP_SEG=${ZAP_SEG:-$HOME/gpu-fw/a630_zap.b02}
mkdir -p "$(dirname "$GMEM_BLOB")"
dd if=/dev/zero of="$GMEM_BLOB" bs=1024 count=208 status=none
if [[ -f "$SQE_FW" ]]; then
	tail -c +5 "$SQE_FW" | dd of="$GMEM_BLOB" bs=1024 seek=112 conv=notrunc status=none
	echo "gmem: $(stat -c%s "$SQE_FW") bytes of sqe microcode at +0x1c000"
else
	echo "gmem: WARNING no $SQE_FW - the CP will not be able to fetch" >&2
fi
if [[ -f "$ZAP_MDT" && -f "$ZAP_SEG" ]]; then
	dd if="$ZAP_MDT" of="$GMEM_BLOB" bs=4 seek=$((0x25000 / 4)) conv=notrunc status=none
	dd if="$ZAP_SEG" of="$GMEM_BLOB" bs=4 seek=$((0x27000 / 4)) conv=notrunc status=none
	echo "gmem: zap mdt $(stat -c%s "$ZAP_MDT") + segment $(stat -c%s "$ZAP_SEG") at +0x27000"
else
	echo "gmem: WARNING no zap files - stage 7c will report them missing" >&2
fi
BLOB_ARGS+=(--blob "$GMEM_BLOB")
# The buffer arena the ABI hands out (sweetfw2).
ARENA_MIB=${ARENA_MIB:-64}
ARENA_BLOB=${ARENA_BLOB:-$HOME/gpu-fw/arena.bin}
if [[ ! -f "$ARENA_BLOB" || $(stat -c%s "$ARENA_BLOB" 2>/dev/null || echo 0) -ne $((ARENA_MIB * 1048576)) ]]; then
	mkdir -p "$(dirname "$ARENA_BLOB")"
	dd if=/dev/zero of="$ARENA_BLOB" bs=1048576 count="$ARENA_MIB" status=none
fi
echo "arena: $ARENA_MIB MiB"
BLOB_ARGS+=(--blob "$ARENA_BLOB")
# The GPU page-table pool (stage 8f): 512 L3 tables of 4 KiB.
PTE_BLOB=${PTE_BLOB:-$HOME/gpu-fw/pte.bin}
if [[ ! -f "$PTE_BLOB" || $(stat -c%s "$PTE_BLOB" 2>/dev/null || echo 0) -ne 2097152 ]]; then
	mkdir -p "$(dirname "$PTE_BLOB")"
	dd if=/dev/zero of="$PTE_BLOB" bs=1024 count=2048 status=none
fi
BLOB_ARGS+=(--blob "$PTE_BLOB")
python3 tools/mkpayload.py "$XNU_KERNEL" "$ADT" "$PAYLOAD" --cmdline "$CMDLINE" "${BLOB_ARGS[@]}"
# shim/build.sh cds into shim/, so hand it absolute paths. SHIM_HDR=1 is the
# stock layout (header v1, gzipped Image.gz-dtb): the Mi 8 stock boot.img has
# the same shape (gzip kernel, DTBs appended after the gzip stream).
SHIM_HDR=1 BOARD=$BOARD DTB=$(realpath "$DTB") shim/build.sh "$(realpath "$PAYLOAD")"

echo "built: shim/out/shim-boot.img"
