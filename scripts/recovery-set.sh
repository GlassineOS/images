#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# The recovery image of a device whose loader starts it from a FAT area (docs/recovery.md;
# GlassineOS/boot docs/boot-partition.md, "The recovery image"): the files of a kernel set
# with a device tree, and a manifest. Whoever puts them on a device writes set.rec: its
# command line carries that installation's partitions.
#   recovery/<id>/vmlinuz    the recovery kernel's zImage, an EFI stub
#   recovery/<id>/initrd     the recovery's initramfs, whole
#   recovery/<id>/dtb        the device's tree
#   recovery/<id>/recovery.manifest  the same as <id>.manifest: `glassine-bootimg recovery
#                            install` takes the directory <id> as it is
#   recovery/<id>.manifest   <id> as a kernel set's: the first 16 hex digits of the sha256
#                            of the lines kernel_sha256, initrd_sha256, the base command
#                            line, dtb_sha256
# Mounts: /run/modules (the recovery kernel's modules/), /run/dtb, /run/recovery (the
# initramfs and its manifest), /run/ramenv.conf. Environment: DEVICE.
set -eu
die() { echo "recovery-set.sh: $*" >&2; exit 1; }
one() { set -- $1; [ $# = 1 ] && [ -e "$1" ] || die "expected one file, found: $*"; echo "$1"; }
val() { sed -n "s/^$1=//p" "$2" | tail -n 1; }
sha() { sha256sum "$1" | cut -c1-64; }
C=/run/ramenv.conf
rel=$(basename "$(one "$(echo /run/modules/*)")")
dtb=$(one "$(echo /run/dtb/"$DEVICE"@*.dtb)")
ird=$(one "$(echo /run/recovery/"$DEVICE"@*.cpio.gz)")
k=/run/modules/$rel/$(val image "/run/modules/$rel/kernel.manifest")
want=$(val RECOVERY_KERNEL $C)
x=${rel%-g*}; x=${x%.*}; [ "${x##*-}" = "$want" ] || die "kernel $rel is not the recovery's kernel-$want"
[ -z "$(find "/run/modules/$rel" -name '*.ko*' | head -n 1)" ] || die "kernel $rel has modules; the recovery's has none"
[ "$(head -c 2 "$k")" = MZ ] || die "the kernel is not an EFI stub"
cmd=$(val RECOVERY_CMDLINE $C); cmd=${cmd#\"}; cmd=${cmd%\"}
[ -n "$cmd" ] || die "ramenv.conf has no RECOVERY_CMDLINE"
# boot's rules for a base command line: printable words one space apart, no key the
# writer adds
case $cmd in *[!\ -~]*|' '*|*' '|*'  '*) die "RECOVERY_CMDLINE: words separated by single spaces" ;; esac
case " $cmd " in *' glassine.system='*|*' glassine.userdata='*|*' glassine.img='*|*' glassine.deploy.once='*)
	die "RECOVERY_CMDLINE holds a key the writer adds" ;; esac
for f in KERNEL:"$k" INITRAMFS:"$ird"; do
	max=$(val "RECOVERY_${f%%:*}_MAX" $C)
	echo "$max" | grep -qx '[0-9]\{1,\}' || die "ramenv.conf has no RECOVERY_${f%%:*}_MAX (bytes)"
	n=$(stat -c %s "${f#*:}")
	[ "$n" -le "$max" ] || die "${f#*:} is $n bytes, above RECOVERY_${f%%:*}_MAX $max"
done
[ "$(stat -c %s "$dtb")" -le 1048576 ] || die "the device tree is above the loader's 1 MiB"
ks=$(sha "$k") is=$(sha "$ird") ds=$(sha "$dtb")
id=$(printf '%s\n%s\n%s\n%s\n' "$ks" "$is" "$cmd" "$ds" | sha256sum | cut -c1-16)
O=/out/recovery
mkdir -p "$O/$id"
cp "$k" "$O/$id/vmlinuz"
cp "$ird" "$O/$id/initrd"
cp "$dtb" "$O/$id/dtb"
m=$O/$id.manifest
printf 'format=1\nid=%s\ndevice=%s\nrole=recovery\nrelease=%s\nkernel_sha256=%s\nkernel_size=%s\ninitrd_sha256=%s\ninitrd_size=%s\ndtb=%s\ndtb_sha256=%s\ndtb_size=%s\ncmdline=%s\n' \
	"$id" "$DEVICE" "$rel" "$ks" "$(stat -c %s "$k")" "$is" "$(stat -c %s "$ird")" \
	"$(basename "$dtb" .dtb)" "$ds" "$(stat -c %s "$dtb")" "$cmd" > "$m"
r=/run/recovery/$(basename "$ird" .cpio.gz).manifest
grep -E '^(boot_commit|protocol|screen|panel)=' "$r" >> "$m"
cp "$m" "$O/$id/recovery.manifest"
cp "$r" "$O/$id.initramfs.manifest"
chmod -R u=rwX,go=rX /out; find /out -exec touch -h -d @0 {} +
cat "$m"
