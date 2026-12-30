#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Tests of the recovery of the 32-bit e-reader (docs/recovery.md, "A device without
# UEFI: the i.MX6SL"), with Docker, nothing on a device:
#   1. the core and the screen's parts on this computer: ramenv/test/unit-guard.c (what
#      is never armed) and ramenv/test/epdc-panel.py (the panel program without a
#      display). The core's other unit tests: scripts/test-recovery.sh;
#   2. the armv7 recovery initramfs (--target recovery-armv7), its size, and the core's
#      unit tests built and run as 32-bit ARM;
#   3. the screen, headless, on the 1072x1448 page (ramenv/test/screen-headless.sh):
#      its pages against ramenv/test/screen-1072x1448/;
#   4. the whole image started in QEMU (ramenv/test/qemu-recovery-armv7.sh) on a
#      generic armv7 kernel: USB, the writes, the deployments, the screen.
# 32-bit ARM runs through the build computer's binfmt emulation where it isn't native.
#   scripts/test-recovery-armv7.sh [--no-qemu]      exit 0 = all passed
#   UPDATE=1: the screen's pages become the golden images (look at every one).
set -eu
P=$(cd "$(dirname "$0")/.." && pwd)
DEVICE=tolino-vision3hd
O=${OUT:-$P/.out/test-recovery-armv7}
mkdir -p "$O/kit"
OWN="$(id -u):$(id -g)"
case $(uname -m) in x86_64) NATIVE=amd64 ;; *) NATIVE=arm64 ;; esac

echo "== unit (what is never armed; the panel program)"
${CC:-cc} -DGLASSINE_RECOVERY -O2 -Wall -Wextra -Wno-unused-function -pthread -o "$O/unit-guard" "$P/ramenv/test/unit-guard.c"
timeout 300 "$O/unit-guard"
${CC:-cc} -O2 -Wall -Wextra -Werror -I "$P/ramenv/epdc/include" -I /usr/include/libdrm -o "$O/panel" "$P/ramenv/epdc/glassine-epdc-panel.c"
timeout 300 python3 "$P/ramenv/test/epdc-panel.py" "$O/panel"

echo "== the recovery stage (production initramfs, armv7)"
rm -rf "${O:?}/stage"
timeout 3600 docker buildx build -q --platform linux/arm/v7 --target recovery-initramfs-armv7 --build-arg "DEVICE=$DEVICE" \
	-o "type=local,dest=$O/stage" "$P" > "$O/stage.log" 2>&1 \
	|| { cat "$O/stage.log" >&2; echo "test-recovery-armv7: the recovery stage failed" >&2; exit 1; }
set -- "$O"/stage/out/recovery/*.cpio.gz
[ $# = 1 ] && [ -f "$1" ] || { echo "test-recovery-armv7: expected one initramfs, found: $*" >&2; exit 1; }
cp "$1" "$O/kit/recovery.cpio.gz"
max=$(sed -n 's/^RECOVERY_INITRAMFS_MAX=//p' "$P/ramenv/targets/$DEVICE.conf")
n=$(stat -c %s "$1")
echo "initramfs $(basename "$1"), $n bytes (at most $max)"
[ "$n" -le "$max" ] || { echo "test-recovery-armv7: the initramfs is too large" >&2; exit 1; }

echo "== the core's unit tests, 32-bit; the USB client"
timeout 1800 docker run --rm --platform linux/arm/v7 -e OWNER="$OWN" -v "$P/ramenv:/src:ro" -v "$O/kit:/out" alpine:3.24 sh -c '
	set -e
	apk add -q gcc musl-dev linux-headers >/dev/null
	for t in unit unit-recovery unit-guard; do
		gcc -DGLASSINE_RECOVERY -O2 -Wall -Wextra -Wno-unused-function -pthread -o /tmp/$t /src/test/$t.c
		timeout 600 /tmp/$t > /tmp/$t.log 2>&1 || { grep -v "^ok" /tmp/$t.log; echo "FAIL $t (armv7)"; exit 1; }
		echo "ok   $t (armv7): $(grep -c "^ok" /tmp/$t.log) checks"
	done
	gcc -static -O2 -Wall -Werror -Wno-unused-function -pthread -o /out/client-usb /src/test/client-usb.c
	chown "$OWNER" /out/client-usb'

echo "== the screen (headless, 1072x1448)"
cp "$P/stages/device-$DEVICE/rootfs/etc/glassine/epd.conf" "$O/kit/epd.conf"
echo "touch=$(sed -n 's/^RECOVERY_SCREEN_TOUCH=//p' "$P/ramenv/targets/$DEVICE.conf")" >> "$O/kit/epd.conf"
rc=0
timeout 1800 docker run --rm --platform linux/arm/v7 -e OWNER="$OWN" -e EPD_CONF=/out/epd.conf -e GOLD=/src/test/screen-1072x1448 \
	-v "$P/ramenv:/src:ro" -v "$P/keys:/keys:ro" -v "$O/kit:/out" alpine:3.24 sh /src/test/screen-headless.sh || rc=$?
if [ "${UPDATE:-}" = 1 ]; then
	rm -f "$P"/ramenv/test/screen-1072x1448/*.png
	cp "$O"/kit/screen/*.png "$P/ramenv/test/screen-1072x1448/"
	echo "test-recovery-armv7: the golden images written (UPDATE=1)"
elif [ $rc != 0 ]; then echo "test-recovery-armv7: the screen's headless test failed" >&2; exit 1; fi
[ "${1:-}" != --no-qemu ] || exit 0

echo "== the guest kernel"
timeout 1800 docker run --rm --platform "linux/$NATIVE" -e KIT_ARCH=armhf -e KIT_FAT=1 -e OWNER="$OWN" \
	-v "$P/ramenv/test/kit.sh:/run/kit.sh:ro" -v "$O/kit:/out" debian:trixie sh /run/kit.sh

echo "== QEMU"
timeout 7200 docker run --rm --platform "linux/$NATIVE" -e OWNER="$OWN" -v "$P/ramenv:/src:ro" -v "$O/kit:/out" alpine:3.24 sh /src/test/qemu-recovery-armv7.sh
echo "test-recovery-armv7: all passed (logs in $O/kit/logs)"
