#!/bin/bash
# Build the iOS root for the SWEET/dipper port on macOS.
#
#   sudo tools/mkiosroot-macos.sh OS.dmg SystemOS.dmg AppOS.dmg OUT.img [SIZE]
#
# Must run as root: the volume has to be mounted with the ownership honoured
# (macOS mounts a disk image HFS+ volume "noowners" by default) and every file
# has to keep the uid/gid of the iOS root (root:wheel, mobile:mobile, ...).
#
# The IPSW images are APFS; macOS reads them natively (hdiutil attach), so
# no apfs-fuse is needed here - unlike the Linux tools/mkiosroot.sh.
set -euo pipefail

[[ $# -ge 4 ]] || { sed -n '2,12p' "$0"; exit 2; }
[[ "$(id -u)" == 0 ]] || { echo "run this as root (sudo)" >&2; exit 1; }
os=$(realpath "$1"); sysos=$(realpath "$2"); appos=$(realpath "$3"); out=$4 size=${5:-16G}
[[ ! -e $out ]] || { echo "refusing to overwrite $out" >&2; exit 1; }
here=$(cd "$(dirname "$0")" && pwd)

work=$(mktemp -d /tmp/iosroot.XXXXXX)
devs=()
cleanup() {
	for d in "${devs[@]:-}"; do
		[ -n "$d" ] && hdiutil detach -force "$d" >/dev/null 2>&1 || true
	done
	# The mounted read-only volumes cannot be removed with rm; that noise
	# (dozens of "Read-only file system" lines) hides the real error.
	rm -rf "$work" 2>/dev/null || true
}
trap cleanup EXIT

# --- mount the three APFS images read-only -----------------------------------
# A previous run that was killed leaves the images attached; hdiutil then
# refuses to attach them again ("resource busy"). Detach whatever belongs to
# our image paths first.
detach_stale() {
	local img=$1 dev
	# The volume slice has to go before its container, and the container
	# before the whole disk - otherwise hdiutil refuses the detach.
	for dev in $(hdiutil info | awk -v p="$img" '
		/^image-path/ { match_img = (index($0, p) > 0); next }
		match_img && /^\/dev/ { print $1 }' | awk '{ a[NR] = $0 } END { for (i = NR; i >= 1; i--) print a[i] }'); do
		echo "detaching stale $dev"
		diskutil unmount force "$dev" >/dev/null 2>&1 || true
		hdiutil detach -force "$dev" >/dev/null 2>&1 || true
	done
	# Whatever is left of this image must not block the attach.
	if hdiutil info | awk -v p="$img" '
		/^image-path/ { match_img = (index($0, p) > 0); next }
		match_img && /^\/dev/ { found = 1 } END { exit found ? 0 : 1 }'; then
		echo "ERROR: $img is still attached:" >&2
		hdiutil info | awk -v p="$img" '
			/^image-path/ { match_img = (index($0, p) > 0); next }
			match_img && /^\/dev/ { print "  " $0 }' >&2
		echo "  detach it by hand: sudo hdiutil detach -force <device>" >&2
		exit 1
	fi
}

mount_img() {          # mount_img IMAGE NAME -> echoes the mount point
	local img=$1 name=$2 mp="$work/$2"
	mkdir -p "$mp"
	detach_stale "$img"
	# -owners on: without it macOS mounts the APFS volume "noowners" and every
	# file shows up as owned by the mounting user (root), so the whole iOS root
	# would end up root:root instead of root:wheel / mobile:mobile (501).
	hdiutil attach -readonly -owners on -nobrowse -mountpoint "$mp" "$img" >/dev/null
	# A UDIF with an APFS container inside mounts the container's volume; if
	# that volume is not the rootfs the copy below would silently produce an
	# empty image (that is exactly what happened once). Check the layout of an
	# iOS root instead of counting entries: it has 16 of them (System, usr,
	# private, bin, sbin, Library, ...).
	local n
	n=$(ls -A "$mp" 2>/dev/null | wc -l | tr -d ' ')
	# The info line must go to stderr: the caller captures stdout and expects
	# the mount point and nothing else.
	echo "mounted $img at $mp ($n entries)" >&2
	if [ ! -d "$mp/System" ] || [ ! -d "$mp/usr" ]; then
		echo "ERROR: $mp is not an iOS root filesystem (no System/usr)" >&2
		echo "       the APFS volume of $img is a different one;" >&2
		echo "       check 'hdiutil info' for the other volumes." >&2
		ls -A "$mp" 2>&1 | head -20 >&2
		exit 1
	fi
	echo "$mp"
}
# The OS image is a UDIF with an APFS volume inside; the cryptexes are raw
# APFS volumes. Both mount with hdiutil; the mount point is the volume root
# (the "root" subdirectory only exists in the apfs-fuse layout).
os_mnt=$(mount_img "$os" os)
sysos_mnt=$(mount_img "$sysos" sysos)
appos_mnt=$(mount_img "$appos" appos)
# The "root" subdirectory only exists in the apfs-fuse layout; with the native
# macOS driver the mount point itself is the volume root.
os_root="$os_mnt"
if [ -d "$os_mnt/root" ]; then os_root="$os_mnt/root"; fi
sysos_root="$sysos_mnt"
if [ -d "$sysos_mnt/root" ]; then sysos_root="$sysos_mnt/root"; fi
appos_root="$appos_mnt"
if [ -d "$appos_mnt/root" ]; then appos_root="$appos_mnt/root"; fi
echo "os=$os_root sysos=$sysos_root appos=$appos_root"

# --- the HFS+ volume -------------------------------------------------------
truncate -s "$size" "$out"
dev=$(hdiutil attach -nomount "$out" | head -1 | awk '{print $1}')
devs+=("$dev")
# -s: case sensitive (iOS has files that differ only in case), -J: journaled
# (XNU replays the journal after a panic).
newfs_hfs -v iOSRoot -s -J 512M "$dev"
hdiutil detach "$dev" >/dev/null 2>&1
# Mount it with the ownership honoured (macOS defaults to noowners for images).
# `mount -t hfsplus -o owners` does not work any more: macOS 15 has no
# /Library/Filesystems/hfsplus.fs/.../mount_hfsplus helper, so the mount
# fails with "No such file or directory". hdiutil mounts the HFS+ volume of
# the image itself and keeps the owners.
mkdir -p "$work/root"
dev=$(hdiutil attach -owners on -nobrowse -mountpoint "$work/root" "$out" |
	head -1 | awk '{print $1}')
devs+=("$dev")
mounted=1
# The ownership has to be honoured, otherwise every file would end up owned by
# the mounting user and launchd would refuse to start its daemons.
touch "$work/root/.ownertest"
chown 0:0 "$work/root/.ownertest" || { echo "the volume is mounted without ownership" >&2; exit 1; }
rm -f "$work/root/.ownertest"
cleanup_mount() { diskutil unmount force "$work/root" >/dev/null 2>&1 || true; }
trap 'cleanup_mount; cleanup' EXIT

copy() {
	local rc=0 n
	echo "copying $1 -> ${2#$work/root}"
	mkdir -p "$2"
	# /dev holds device nodes, which HFS+ cannot store (and which XNU's devfs
	# recreates at boot anyway) - the Linux build skips them the same way,
	# because apfs-fuse does not expose them.
	# rsync must not abort the whole build on a single bad file: log its
	# errors and keep the rest, then verify the result below.
	rsync -aH --numeric-ids --exclude='/dev/*' "$1/" "$2/" >"$work/rsync.log" 2>&1 || rc=$?
	rc=${rc:-0}
	if [ "$rc" -ne 0 ]; then
		echo "WARNING: rsync exited with $rc, errors:" >&2
		tail -20 "$work/rsync.log" >&2
	fi
	local srcn dstn
	srcn=$(find "$1" -type f 2>/dev/null | wc -l | tr -d ' ')
	dstn=$(find "$2" -type f 2>/dev/null | wc -l | tr -d ' ')
	echo "copied $dstn files into ${2#$work/root} (source has $srcn)"
	# The check has to be relative: the main root has ~180k files, the OS
	# cryptex ~1.5k and the App cryptex <1k, so a fixed limit would either
	# pass an empty copy or reject a small but complete one. The /dev nodes
	# are excluded from the copy, hence 90% and not 100%.
	[ "$dstn" -gt 0 ] || { echo "ERROR: nothing copied from $1" >&2; exit 1; }
	[ "$dstn" -ge $(( srcn * 9 / 10 )) ] || {
		echo "ERROR: copied only $dstn of $srcn files from $1" >&2; exit 1; }
}
copy "$os_root" "$work/root"
copy "$sysos_root" "$work/root/private/preboot/Cryptexes/OS"
copy "$appos_root" "$work/root/private/preboot/Cryptexes/App"

# Shared cache where dyld looks at ignition level 1: hard links, no extra space.
dsc=private/preboot/Cryptexes/OS/System/Library/Caches/com.apple.dyld
mkdir -p "$work/root/System/Library/Caches/com.apple.dyld"
for f in "$work/root/$dsc"/*; do
	[ -e "$f" ] || continue
	ln -f "$f" "$work/root/System/Library/Caches/com.apple.dyld/${f##*/}"
done

# dyld does not search the cryptexes at ignition level 1: hard-link every
# cryptex file that has no counterpart in the OS root.
for c in OS App; do
	(cd "$work/root/private/preboot/Cryptexes/$c" && find . ! -type d ! -path './System/Library/Caches/com.apple.dyld/*') |
	while IFS= read -r f; do
		f=${f#./}
		if [ ! -e "$work/root/$f" ] && [ ! -L "$work/root/$f" ]; then
			mkdir -p "$work/root/$(dirname "$f")"
			src="$work/root/private/preboot/Cryptexes/$c/$f"
			if [ -L "$src" ]; then cp -P "$src" "$work/root/$f"; else ln "$src" "$work/root/$f"; fi
		fi
	done
done

# --- the SWEET bring-up tweaks ----------------------------------------------
python3 "$here/sweet-root-tweaks.py" "$work/root"

# --- logd / keybag fixups (same as the Linux script) ------------------------
db="$work/root/private/var/db"
mkdir -p "$db/diagnostics" "$db/uuidtext" "$db/diagnostics/timesync"
chown 272:272 "$db/diagnostics" "$db/uuidtext" "$db/diagnostics/timesync"
chmod 0751 "$db/diagnostics"
chmod 0755 "$db/uuidtext" "$db/diagnostics/timesync"
for d in diagnostics uuidtext diagnostics/timesync; do
	touch "$db/$d/.migrated"
	chown 272:272 "$db/$d/.migrated"
	chmod 0644 "$db/$d/.migrated"
done
mkdir -p "$work/root/private/var/keybags"
chown 0:0 "$work/root/private/var/keybags"
chmod 0700 "$work/root/private/var/keybags"
printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?>' \
	'<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">' \
	'<plist version="1.0"><dict><key>KeyBagKeys</key><data>U1dFRVQ=</data></dict></plist>' |
	tee "$work/root/private/var/keybags/systembag.kb" >/dev/null
chown 0:0 "$work/root/private/var/keybags/systembag.kb"
chmod 0600 "$work/root/private/var/keybags/systembag.kb"

df -h "$work/root"
echo "unmounting..."
diskutil unmount force "$work/root" >/dev/null 2>&1 || true
mounted=0
hdiutil detach "$dev" >/dev/null 2>&1

# --- Android sparse for fastboot --------------------------------------------
# Write the sparse image under a temporary name and rename it at the end: a
# file that exists under the final name is then always a complete image.
# (The conversion of a 16 GiB volume takes minutes, and a watcher that only
# looks for the file name would otherwise flash a half-written image.)
python3 "$here/sparse_tool.py" r2s "$out" "$out.simg.tmp"
mv "$out.simg.tmp" "$out.simg"
ls -la "$out" "$out.simg"
echo "done: $out (raw) and $out.simg (sparse)"
