#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# scripts/ramenv-bootimg.sh for a 32-bit ARM e-reader: the kernel's zImage with the
# device tree appended and the memory system's initramfs as the ramdisk, packed by
# GlassineOS/boot's lib/glassine-bootimg-pack at BOOT_COMMIT_ARMV7 with the target's
# board.conf (its addresses and command line limits), only the command line being
# RAMENV_CMDLINE. Started over USB (fastboot boot), never written to a partition.
# Mounts: /run/modules, /run/dtb, /run/ramenv, /run/target, /run/ramenv.conf, /src/boot.
# Writes /out/ramenv/<id>.img and <id>.manifest.
set -eu
die() { echo "ramenv-bootimg-armv7.sh: $*" >&2; exit 1; }
one() { set -- $1; [ $# = 1 ] && [ -e "$1" ] || die "expected one file, found: $*"; echo "$1"; }
val() { sed -n "s/^$1=//p" "$2" | tail -n 1; }
T=/run/target C=/run/ramenv.conf
rel=$(basename "$(one "$(echo /run/modules/*)")")
dtb=$(one "$(echo /run/dtb/"$DEVICE"@*.dtb)")
ird=$(one "$(echo /run/ramenv/"$DEVICE"@*.cpio.gz)")
[ "$(val DEVICE $T/board.conf)" = "$DEVICE" ] || die "board.conf DEVICE is not $DEVICE"
x=${rel%-g*}; x=${x%.*}; flavor=${x##*-}
[ "$flavor" = "$(val kernel $T/target)" ] || die "kernel $rel is not the target's kernel-$(val kernel $T/target)"
cmd=$(val RAMENV_CMDLINE $C); cmd=${cmd#\"}; cmd=${cmd%\"}
[ -n "$cmd" ] || die "ramenv.conf has no RAMENV_CMDLINE"
case $cmd in *[!A-Za-z0-9._=,:/+@\ -]*) die "RAMENV_CMDLINE: only letters, digits, spaces and ._=,:/+@- (is: $cmd)" ;; esac
for k in RAMENV_IMAGE_MAX RAMENV_KERNEL_MAX; do
	val $k $C | grep -qx '[0-9]\{1,\}' || die "ramenv.conf has no $k (bytes)"
done
[ -z "$(tail -c 1 $T/board.conf)" ] || die "board.conf doesn't end with a newline"
B=/tmp/board.conf
{ cat $T/board.conf; printf 'CMDLINE="%s"\n' "$cmd"; } > $B
r=$(python3 /src/boot/lib/glassine-bootimg-pack --expect-release "$rel" $B \
	"/run/modules/$rel/$(val image "/run/modules/$rel/kernel.manifest")" "$dtb" "$ird" /tmp/ramenv.img) \
	|| die "the packer refused (exit $?)"
set -- $r
[ $# = 3 ] || die "the packer printed: $r"
ID=${1#ID=}; SIZE=${2#SIZE=}; SHA=${3#SHA=}
echo "$ID" | grep -qx '[0-9a-f]\{16\}' || die "the packer printed no ID: $r"
[ "$SIZE" = "$(stat -c %s /tmp/ramenv.img)" ] || die "the packer's SIZE isn't the file's"
[ "$SIZE" -le "$(val RAMENV_IMAGE_MAX $C)" ] || die "the image is $SIZE bytes, above RAMENV_IMAGE_MAX"
# the header's kernel_size (offset 8): the zImage with the tree appended
ksize=$(($(od -An -tu4 -j8 -N4 /tmp/ramenv.img)))
[ $ksize -le "$(val RAMENV_KERNEL_MAX $C)" ] || die "the kernel and tree are $ksize bytes, above RAMENV_KERNEL_MAX"
mkdir -p /out/ramenv
mv /tmp/ramenv.img "/out/ramenv/$ID.img"
printf 'format=1\nid=%s\ndevice=%s\nkernel=%s\ndtb=%s\nramenv=%s\ncmdline=%s\nboard=%s\nramenv_conf=%s\nkernel_size=%s\nsize=%s\nsha256=%s\n' \
	"$ID" "$DEVICE" "$rel" "$(basename "$dtb" .dtb)" "$(basename "$ird" .cpio.gz)" "$cmd" \
	"$(sha256sum $B | cut -c1-64)" "$(sha256sum $C | cut -c1-64)" "$ksize" "$SIZE" "$SHA" > "/out/ramenv/$ID.manifest"
cp "/run/ramenv/$(basename "$ird" .cpio.gz).manifest" "/out/ramenv/$(basename "$ird" .cpio.gz).initramfs.manifest"
chmod 644 /out/ramenv/*; find /out -exec touch -h -d @0 {} +
cat "/out/ramenv/$ID.manifest"
