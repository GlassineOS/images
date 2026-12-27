#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Host test of the Reader's /usr/libexec/glassine-panel-waveform on an invented eMMC
# image (random bytes behind the protected area's header; nothing of a real device).
#
#   scripts/test-panel-waveform.sh      exit 0 = all passed
set -eu
P=$(cd "$(dirname "$0")/.." && pwd)
S=$P/stages/device-tolino-vision3hd/rootfs/usr/libexec/glassine-panel-waveform
W=$(mktemp -d); trap 'rm -rf "${W:?}"' EXIT
fails=0 images=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
AT=7340032
le32() { printf '%b' "$(printf '\\0%o\\0%o\\0%o\\0%o' $(($1 & 255)) $(($1 >> 8 & 255)) $(($1 >> 16 & 255)) $(($1 >> 24 & 255)))"; }
# image SIZE_FIELD [MAGIC]: the made-up eMMC; data.bin is what follows the header
image() {
	images=$((images + 1)) T=$W/$images
	mkdir -p "$T/dev" "$T/sys/block/mmcblk0boot0" "$T/sys/block/mmcblk0boot1" "$T/sys/block/mmcblk0" \
		"$T/sys/block/mmcblk1" "$T/sys/module/firmware_class/parameters" "$T/run"
	: > "$T/sys/module/firmware_class/parameters/path"
	d=$T/dev/mmcblk0
	truncate -s $((AT + 1048576)) "$d"
	dd if="$W/data.bin" of="$d" bs=4096 seek=$((AT / 4096)) conv=notrunc status=none
	{ printf '%b' "${2:-\0377\0365\0257\0377\0170\0126\0064\0022}"; le32 "$1"; le32 0; } \
		| dd of="$d" bs=1 seek=$((AT - 16)) conv=notrunc status=none
	before=$(sha256sum < "$d")
}
run() { rc=0; GLASSINE_SYS=$T/sys GLASSINE_DEV=$T/dev GLASSINE_RUN=$T/run sh "$S" > "$T/out" 2>&1 || rc=$?; }
fw() { echo "$T/run/glassine/device/imx/epdc/epdc.fw"; }
path() { cat "$T/sys/module/firmware_class/parameters/path"; }

head -c 1048576 /dev/urandom > "$W/data.bin"
printf 'INVENTEDWAVEFORMMARK' | dd of="$W/data.bin" conv=notrunc status=none

image 204801; run
check "a waveform is read" '[ $rc = 0 ]'
check "exactly its bytes" '[ "$(stat -c %s "$(fw)")" = 204801 ] && head -c 204801 "$W/data.bin" | cmp -s - "$(fw)"'
check "mode 0600, directories 0700" '[ "$(stat -c %a "$(fw)")" = 600 ] && [ "$(stat -c %a "$T/run/glassine/device" "$T/run/glassine/device/imx" "$T/run/glassine/device/imx/epdc" | tr "\n" " ")" = "700 700 700 " ]'
check "the firmware path is set, without a newline" '[ "$(path)" = "$T/run/glassine/device" ] && [ "$(wc -l < "$T/sys/module/firmware_class/parameters/path")" = 0 ]'
check "the disk is unchanged" '[ "$(sha256sum < "$T/dev/mmcblk0")" = "$before" ]'
check "nothing of the waveform is printed" '! grep -q INVENTED "$T/out"'

image 204800; printf '%s' /elsewhere > /dev/null
printf '%s' "$T/seed" > "$T/sys/module/firmware_class/parameters/path"; run
check "a path set already stays, the waveform goes there" '[ $rc = 0 ] && [ "$(path)" = "$T/seed" ] && [ -f "$T/seed/imx/epdc/epdc.fw" ]'

refused() { [ $rc != 0 ] && [ ! -e "$(fw)" ] && [ -z "$(path)" ] && grep -q "$1" "$T/out" && ! grep -q INVENTED "$T/out" && [ "$(sha256sum < "$T/dev/mmcblk0")" = "$before" ]; }
image 204800 '\0377\0365\0257\0377\0170\0126\0064\0023'; run
check "a wrong magic is refused" 'refused "wrong magic"'
image 102399; run
check "a size below 100 KiB is refused" 'refused "not between"'
image $((0xC00000 + 1)); run
check "a size above 0xC00000 is refused" 'refused "not between"'
image 102400; run
check "100 KiB is taken" '[ $rc = 0 ]'
image 2097152; run
check "a disk with fewer bytes than the size is refused" 'refused "fewer than"'
image 204800; rm -rf "$T/sys/block/mmcblk0boot0"; run
check "no eMMC (no boot areas) is refused" 'refused "not one eMMC"'

echo "test-panel-waveform: $fails failed"
[ $fails = 0 ]
