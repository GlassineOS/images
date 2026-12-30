#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Builds the RAM environment's initramfs (docs/ramenv.md) in the ramenv stage (arm64
# Alpine with stages/ramenv/packages): busybox (static), glassine-ramread (static, built
# here), the init, and the device's ramenv.conf as /etc/glassine/ramenv.conf. No kernel
# modules: the kernel has USB gadget, FunctionFS, the eMMC and the watchdog built in.
#
# With --recovery, the recovery's initramfs (docs/recovery.md) in the recovery stage
# (stages/recovery/packages): the same, with glassine-ramread built for protocol
# version 3, plus glassine-rcall, the recovery's tools (ramenv/recovery/), and
# GlassineOS/boot's glassine-deploy at BOOT (a checkout of COMMIT, the commit the boot
# initramfs is built from) with what it runs: e2fsprogs' e2fsck, debugfs and dumpe2fs,
# and btrfs (dynamic, with their libraries). With RECOVERY_SCREEN=epd in CONF, also its
# screen (docs/recovery.md, "The screen"): glassine-rscreen (static, built here, its type
# rasterized here from the GlassineOS shell's IBM Plex), glassine-epdd (the package's
# static daemon), the start script, and the panel's adapter /etc/glassine/epd.conf, taken
# from the device package RECOVERY_SCREEN_ADAPTER (fetched, not installed: its version
# and the file's sha256 go into the manifest).
#
#   build.sh [--recovery BOOT COMMIT] SRC CONF DEVICE OUTDIR
#
# Writes OUTDIR/<device>@<sha256-16>.cpio.gz and its .manifest. Reproducible: sorted
# entries, owner 0:0, mtime 0, gzip -n.
#
# For a device whose CONF asks for it (32-bit e-readers; docs/recovery.md, "A device
# without UEFI: the i.MX6SL"):
#   - the lines between ">>glassine-extra" and "<<glassine-extra" in init,
#     glassine-ramread.c and glassine-rscreen.c stay with RECOVERY_WRITE_MIN_SECTOR. Without it they are taken
#     out of a copy before anything is built or hashed: a device that doesn't ask gets
#     the same bytes as if they weren't there;
#   - RECOVERY_SCREEN_ADAPTER_FILE is the panel's adapter, a path in the device stage's
#     rootfs (RECOVERY_DEVICE_ROOTFS). With backend=mxc-epdc the panel program is
#     ramenv/epdc/glassine-epdc-panel.c, not glassine-epdd, and the waveform comes from
#     the device's own tool, RECOVERY_WAVEFORM_TOOL in the same rootfs.
set -eu
die() { echo "ramenv/build.sh: $*" >&2; exit 1; }
BOOT='' COMMIT=''
if [ "${1:-}" = --recovery ]; then
	[ $# -ge 3 ] || die "usage: build.sh [--recovery BOOT COMMIT] SRC CONF DEVICE OUTDIR"
	BOOT=$2 COMMIT=$3; shift 3
	[ -f "$BOOT/sbin/glassine-deploy" ] || die "$BOOT has no sbin/glassine-deploy"
	echo "$COMMIT" | grep -qx '[0-9a-f]\{40\}' || die "COMMIT is not a commit id: $COMMIT"
fi
[ $# = 4 ] || die "usage: build.sh [--recovery BOOT COMMIT] SRC CONF DEVICE OUTDIR"
SRC=$1 CONF=$2 DEVICE=$3 OUT=$4
[ -f "$SRC/init" ] && [ -f "$SRC/glassine-ramread.c" ] || die "$SRC is not the ramenv directory"
[ -f "$CONF" ] || die "no $CONF: the device has no ramenv/targets/<device>.conf"
grep -q '^RAMENV_DISKS=' "$CONF" || die "$CONF sets no RAMENV_DISKS"
confval() { sed -n "s/^$1=//p" "$CONF" | tail -n 1 | tr -d '"'; }
I=$(mktemp -d) G=$(mktemp -d)
trap 'rm -rf "$I" "$G"' EXIT
if [ -z "$BOOT" ] || [ -z "$(confval RECOVERY_WRITE_MIN_SECTOR)" ]; then
	cp -R "$SRC/." "$G/"
	sed -i '/>>glassine-extra/,/<<glassine-extra/d' "$G/init" "$G/glassine-ramread.c" \
		"$G/recovery/screen/glassine-rscreen.c"
	SRC=$G
fi
mkdir -p "$I/bin" "$I/dev" "$I/proc" "$I/sys" "$I/run" "$I/tmp" "$I/etc/glassine" "$OUT"
mknod -m 600 "$I/dev/console" c 5 1
mknod -m 666 "$I/dev/null" c 1 3
cp /bin/busybox.static "$I/bin/busybox"
applets="sh mount mkdir ls head sleep kill reboot cat"
# glassine-deploy and the recovery's tools
[ -z "$BOOT" ] || applets="$applets awk sed tr stat readlink mountpoint blkid flock du date find sync dd cp mv rm
	ln chown chmod cut grep sort uniq tail wc xargs tar gzip sha256sum mktemp setsid dmesg umount touch od
	printf test expr env id basename dirname rmdir cmp uname"
# the screen: the recovery's only (the RAM environment reads the same CONF and has none)
SCREEN=$(confval RECOVERY_SCREEN)
ADAPTER=$(confval RECOVERY_SCREEN_ADAPTER)
[ -n "$BOOT" ] || SCREEN=''
# the panel program: glassine-epdd with the adapter of a device package, or ours with the
# adapter file of the device stage's rootfs
PANEL=epdd ADAPTER_FILE='' WAVEFORM_TOOL=''
if [ -n "$SCREEN" ] && f=$(confval RECOVERY_SCREEN_ADAPTER_FILE) && [ -n "$f" ]; then
	R=${RECOVERY_DEVICE_ROOTFS:?RECOVERY_SCREEN_ADAPTER_FILE needs RECOVERY_DEVICE_ROOTFS}
	ADAPTER_FILE=$R/$f
	[ -f "$ADAPTER_FILE" ] || die "no $f in the device's rootfs"
	grep -qx 'backend=mxc-epdc' "$ADAPTER_FILE" || die "$f: RECOVERY_SCREEN_ADAPTER_FILE is for backend=mxc-epdc"
	PANEL=mxc-epdc
	w=$(confval RECOVERY_WAVEFORM_TOOL)
	[ -n "$w" ] && [ -f "$R/$w" ] || die "RECOVERY_WAVEFORM_TOOL: no such file in the device's rootfs ($w)"
	WAVEFORM_TOOL=$R/$w
fi
case $SCREEN in
'') ;;
epd)
	[ -n "$ADAPTER" ] || [ "$PANEL" = mxc-epdc ] || die "RECOVERY_SCREEN=epd without RECOVERY_SCREEN_ADAPTER (the device package with epd.conf)"
	;;
*) die "RECOVERY_SCREEN: epd or empty (is: $SCREEN)" ;;
esac
for a in $applets; do
	"$I/bin/busybox" --list | grep -qx "$a" || die "busybox.static lacks $a"
done
DEF=''
[ -z "$BOOT" ] || DEF=-DGLASSINE_RECOVERY
# shellcheck disable=SC2086
gcc -static -Os -Wall -Wextra -Werror $DEF -pthread -o "$I/bin/glassine-ramread" "$SRC/glassine-ramread.c"
strip "$I/bin/glassine-ramread"
install -m 755 "$SRC/init" "$I/init"
install -m 644 "$CONF" "$I/etc/glassine/ramenv.conf"
if [ -n "$BOOT" ]; then
	gcc -static -Os -Wall -Wextra -Werror -Wno-unused-function -DGLASSINE_RECOVERY -pthread \
		-o "$I/bin/glassine-rcall" "$SRC/recovery/glassine-rcall.c"
	strip "$I/bin/glassine-rcall"
	mkdir -p "$I/lib/glassine-recovery" "$I/sbin" "$I/usr/lib/glassine-boot" "$I/lib" "$I/usr/lib"
	install -m 644 "$SRC/recovery/common.sh" "$I/lib/glassine-recovery/"
	for t in status describe deploy diag menu uncount; do install -m 755 "$SRC/recovery/$t" "$I/lib/glassine-recovery/"; done
	install -m 755 "$BOOT/sbin/glassine-deploy" "$I/sbin/glassine-deploy"
	# the libraries it reads at its start: all of them, or it can't run at all
	libs=$(sed -n 's/^\. "\([^"]*\)".*/\1/p' "$BOOT/sbin/glassine-deploy" | sed 's|.*/||; s|^\$LIB$|glassine-state.sh|')
	case $libs in *glassine-state.sh*) ;; *) die "glassine-deploy names no libraries" ;; esac
	for l in $libs; do
		[ -f "$BOOT/lib/$l" ] || die "$BOOT has no lib/$l"
		install -m 644 "$BOOT/lib/$l" "$I/usr/lib/glassine-boot/$l"
	done
	# the loader record's library, for uncount
	[ -f "$BOOT/lib/glassine-bootpart.sh" ] || die "$BOOT has no lib/glassine-bootpart.sh"
	install -m 644 "$BOOT/lib/glassine-bootpart.sh" "$I/usr/lib/glassine-boot/"
	# dynamic binaries (Alpine has no static e2fsprogs or btrfs-progs) and their libraries
	ld=$(echo /lib/ld-musl-*.so.1)
	cp "$ld" "$I/lib/"
	ln -s "${ld##*/}" "$I/lib/libc.musl-$(apk --print-arch).so.1"
	for n in e2fsck debugfs dumpe2fs btrfs; do
		b=$(command -v $n) || die "no $n (e2fsprogs, e2fsprogs-extra, btrfs-progs)"
		cp "$b" "$I/sbin/"
		for l in $(ldd "$b" | sed -n 's/.* => \(\/[^ ]*\) .*/\1/p'); do
			case $l in */ld-musl*|*/libc.musl*) ;; *) cp -L "$l" "$I/usr/lib/" ;; esac
		done
	done
	for t in ext2 ext3 ext4; do ln -s e2fsck "$I/sbin/fsck.$t"; done
	printf 'RECOVERY_BOOT_COMMIT=%s\nRECOVERY_DEVICE=%s\nRECOVERY_BUILD=%s\n' "$COMMIT" "$DEVICE" \
		"$( (cat "$SRC/glassine-ramread.c" "$SRC/init"; find "$SRC/recovery" -type f | LC_ALL=C sort | xargs cat; cat "$CONF" "$BOOT/sbin/glassine-deploy"
		   if [ "$PANEL" = mxc-epdc ]; then find "$SRC/epdc" -type f | LC_ALL=C sort | xargs cat; cat "$ADAPTER_FILE" "$WAVEFORM_TOOL"; fi) | sha256sum | cut -c1-16)" \
		> "$I/etc/glassine/recovery.version"
	chmod 644 "$I/etc/glassine/recovery.version"
fi
SCREEN_INFO=''
if [ "$SCREEN" = epd ]; then
	F=/usr/share/fonts/glassine
	need="$F/IBMPlexSans-VF.ttf $F/IBMPlexMono-Medium.ttf"
	INC=''
	if [ "$PANEL" = epdd ]; then need="$need /usr/sbin/glassine-epdd /usr/include/glassine/glassine-epd-proto.h"
	else INC=-I$SRC/epdc/include; fi
	for f in $need; do
		[ -f "$f" ] || die "no $f (glassine-shell-fonts, glassine-epdd, glassine-epdd-dev, freetype-dev)"
	done
	B=$(mktemp -d)
	# shellcheck disable=SC2046
	gcc -O2 -Wall -Wextra -Werror -o "$B/font-gen" "$SRC/recovery/screen/font-gen.c" $(pkg-config --cflags --libs freetype2)
	"$B/font-gen" "$B/rs-font.h" title $F/IBMPlexSans-VF.ttf 600 64 body $F/IBMPlexSans-VF.ttf 400 40 \
		bold $F/IBMPlexSans-VF.ttf 600 40 small $F/IBMPlexSans-VF.ttf 400 32 label $F/IBMPlexMono-Medium.ttf 0 28
	# shellcheck disable=SC2086
	gcc -static -O2 -Wall -Wextra -Werror -Wno-unused-function -DGLASSINE_RECOVERY -pthread -I"$B" $INC \
		-o "$I/bin/glassine-rscreen" "$SRC/recovery/screen/glassine-rscreen.c"
	strip "$I/bin/glassine-rscreen"
	if [ "$PANEL" = epdd ]; then
		install -m 755 /usr/sbin/glassine-epdd "$I/sbin/glassine-epdd"
		install -m 755 "$SRC/recovery/screen/start" "$I/lib/glassine-recovery/screen"
		apk fetch -q --stdout "$ADAPTER" > "$B/adapter.apk" || die "cannot fetch $ADAPTER"
		tar -xzOf "$B/adapter.apk" etc/glassine/epd.conf > "$I/etc/glassine/epd.conf" 2>/dev/null \
			|| die "$ADAPTER has no etc/glassine/epd.conf"
		chmod 644 "$I/etc/glassine/epd.conf"
		av=$(tar -xzOf "$B/adapter.apk" .PKGINFO | sed -n 's/^pkgver = //p')
		ev=$(apk info -e -v glassine-epdd 2>/dev/null || echo glassine-epdd)
		SCREEN_INFO=$(printf 'screen=epd\nscreen_adapter=%s-%s\nepd_conf_sha256=%s\nepdd=%s\nepdd_sha256=%s\nrscreen_sha256=%s\n' \
			"$ADAPTER" "$av" "$(sha256sum "$I/etc/glassine/epd.conf" | cut -c1-64)" "$ev" \
			"$(sha256sum "$I/sbin/glassine-epdd" | cut -c1-64)" "$(sha256sum "$I/bin/glassine-rscreen" | cut -c1-64)")
	else
		# shellcheck disable=SC2086
		gcc -static -Os -Wall -Wextra -Werror $INC -o "$I/sbin/glassine-epdc-panel" "$SRC/epdc/glassine-epdc-panel.c"
		strip "$I/sbin/glassine-epdc-panel"
		install -m 755 "$SRC/epdc/start" "$I/lib/glassine-recovery/screen"
		install -m 755 "$WAVEFORM_TOOL" "$I/lib/glassine-recovery/waveform"
		install -m 644 "$ADAPTER_FILE" "$I/etc/glassine/epd.conf"
		# the touchscreen's evdev name, where the session's adapter doesn't need one
		t=$(confval RECOVERY_SCREEN_TOUCH)
		[ -z "$t" ] || printf 'touch=%s\n' "$t" >> "$I/etc/glassine/epd.conf"
		SCREEN_INFO=$(printf 'screen=epd\npanel=mxc-epdc\nepd_conf_sha256=%s\npanel_sha256=%s\nwaveform_tool_sha256=%s\nrscreen_sha256=%s\n' \
			"$(sha256sum "$I/etc/glassine/epd.conf" | cut -c1-64)" "$(sha256sum "$I/sbin/glassine-epdc-panel" | cut -c1-64)" \
			"$(sha256sum "$I/lib/glassine-recovery/waveform" | cut -c1-64)" "$(sha256sum "$I/bin/glassine-rscreen" | cut -c1-64)")
	fi
	rm -rf "$B"
fi
find "$I" -exec touch -h -d @0 {} +
(cd "$I" && find . | LC_ALL=C sort | cpio -o -H newc -R 0:0 --reproducible --quiet | gzip -9n) > "$I.cpio.gz"
sha=$(sha256sum "$I.cpio.gz" | cut -c1-64)
id=$DEVICE@$(printf '%.16s' "$sha")
mv "$I.cpio.gz" "$OUT/$id.cpio.gz"
printf 'format=1\ndevice=%s\nsha256=%s\nconf_sha256=%s\nramread_sha256=%s\n' "$DEVICE" "$sha" \
	"$(sha256sum "$CONF" | cut -c1-64)" "$(sha256sum "$I/bin/glassine-ramread" | cut -c1-64)" > "$OUT/$id.manifest"
[ -z "$BOOT" ] || printf 'role=recovery\nboot_commit=%s\nprotocol=3\n' "$COMMIT" >> "$OUT/$id.manifest"
[ -z "$SCREEN_INFO" ] || printf '%s\n' "$SCREEN_INFO" >> "$OUT/$id.manifest"
chmod 644 "$OUT"/*
echo "ramenv/build.sh: $id.cpio.gz, $(stat -c %s "$OUT/$id.cpio.gz") bytes${BOOT:+ (the recovery)}"
