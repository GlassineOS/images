#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Builds an e-reader's memory system initramfs (docs/ramenv.md) in the ramenv-armv7 stage
# (32-bit Alpine with stages/ramenv/packages): busybox (static), glassine-readerwrite
# (GlassineOS/installer, built static), the kernel modules of MODULES (reader-modules.sh),
# ramenv/reader-init as init and the device's ramenv.conf.
#
#   build-reader.sh SRC CONF DEVICE MODULES PROGRAM OUTDIR
#
# Writes OUTDIR/<device>@<sha256-16>.cpio.gz and its .manifest. Reproducible: sorted
# entries, owner 0:0, mtime 0, gzip -n.
set -eu
die() { echo "ramenv/build-reader.sh: $*" >&2; exit 1; }
[ $# = 6 ] || die "usage: build-reader.sh SRC CONF DEVICE MODULES PROGRAM OUTDIR"
SRC=$1 CONF=$2 DEVICE=$3 MODULES=$4 PROGRAM=$5 OUT=$6
[ -f "$SRC/reader-init" ] || die "$SRC is not the ramenv directory"
[ -f "$CONF" ] || die "no $CONF: the device has no ramenv/targets/<device>.conf"
[ -s "$MODULES/load.list" ] || die "no $MODULES/load.list"
[ -f "$PROGRAM" ] || die "no program $PROGRAM"
# the contract's program: a build from a source that has no USB side would only restart
for o in --ffs --ready --facts; do
	grep -qF -e "$o" "$PROGRAM" || die "glassine-readerwrite knows no $o: GlassineOS/installer at READERWRITE_COMMIT \
is too old (--build-context readerwrite-src=DIR or readerwrite=DIR gives another)"
done
I=$(mktemp -d)
trap 'rm -rf "$I"' EXIT
mkdir -p "$I/bin" "$I/dev" "$I/proc" "$I/sys" "$I/run" "$I/tmp" "$I/etc/glassine" "$I/lib/modules-ramenv" "$OUT"
mknod -m 600 "$I/dev/console" c 5 1
mknod -m 666 "$I/dev/null" c 1 3
cp /bin/busybox.static "$I/bin/busybox"
for a in sh mount mkdir ls head sleep kill reboot cat blockdev insmod tr sync mv rm ln uname printf; do
	"$I/bin/busybox" --list | grep -qx "$a" || die "busybox.static lacks $a"
done
install -m 755 "$PROGRAM" "$I/bin/glassine-readerwrite"
install -m 755 "$SRC/reader-init" "$I/init"
install -m 644 "$CONF" "$I/etc/glassine/ramenv.conf"
cp "$MODULES/load.list" "$I/lib/modules-ramenv/"
while read -r m; do
	install -m 644 "$MODULES/$m" "$I/lib/modules-ramenv/$m"
done < "$MODULES/load.list"
chmod 644 "$I/lib/modules-ramenv/load.list"
find "$I" -exec touch -h -d @0 {} +
(cd "$I" && find . | LC_ALL=C sort | cpio -o -H newc -R 0:0 --reproducible --quiet | gzip -9n) > "$I.cpio.gz"
sha=$(sha256sum "$I.cpio.gz" | cut -c1-64)
id=$DEVICE@$(printf '%.16s' "$sha")
mv "$I.cpio.gz" "$OUT/$id.cpio.gz"
printf 'format=1\ndevice=%s\nsha256=%s\nconf_sha256=%s\nreaderwrite_sha256=%s\nmodules=%s\n' "$DEVICE" "$sha" \
	"$(sha256sum "$CONF" | cut -c1-64)" "$(sha256sum "$PROGRAM" | cut -c1-64)" \
	"$(tr '\n' ' ' < "$MODULES/load.list" | sed 's/ $//')" > "$OUT/$id.manifest"
chmod 644 "$OUT"/*
echo "ramenv/build-reader.sh: $id.cpio.gz, $(stat -c %s "$OUT/$id.cpio.gz") bytes"
