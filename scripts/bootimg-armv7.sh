#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# scripts/bootimg.sh for a kernel whose image is a zImage (32-bit ARM), for a bootloader
# that knows no device tree: the same packer (GlassineOS/boot's lib/glassine-bootimg-pack
# at the pinned boot commit), which puts the tree behind the image, and the same records.
# Only the image differs, and its release is checked here: the packer's --expect-release
# reads a gzipped Image. A script of its own because bootimg.sh is part of the registry
# keys of the published arm64 boot images. Mounts and environment as bootimg.sh.
set -eu
die() { echo "bootimg-armv7.sh: $*" >&2; exit 1; }
one() { set -- $1; [ $# = 1 ] && [ -e "$1" ] || die "expected one file, found: $*"; echo "$1"; }
val() { sed -n "s/^$1=//p" "$2" | tail -n 1; }
T=/run/target
rel=$(basename "$(one "$(echo /run/modules/*)")")
dtb=$(one "$(echo /run/dtb/"$DEVICE"@*.dtb)")
ird=$(one "$(echo /run/initramfs/*.cpio.gz)")
# <KERNELVERSION>(-rcN)-<flavor>.<cfg6>-g<commit12>, taken apart from the end (the version may hold a -)
x=${rel%-g*}; x=${x%.*}; flavor=${x##*-}
[ "$flavor" = "$(val kernel $T/target)" ] || die "kernel $rel is not the target's kernel-$(val kernel $T/target)"
grep -q '^format=1$' "/run/modules/$rel/kernel.manifest" || die "kernel.manifest: not format 1"
[ "$(val DEVICE $T/board.conf)" = "$DEVICE" ] || die "board.conf DEVICE is not $DEVICE"
# the board.conf this image is packed from (and carries): the target's, or a copy whose
# last line sets the CMDLINE with the extra words (the last CMDLINE line counts)
B=$T/board.conf
set -f; set -- ${CMDLINE_EXTRA-}; extra=$*; set +f
if [ -n "$extra" ]; then
	case $extra in *[!A-Za-z0-9._=,:/+@\ -]*) die "CMDLINE_EXTRA: only letters, digits, spaces and ._=,:/+@- (is: $extra)" ;; esac
	[ -z "$(tail -c 1 "$T/board.conf")" ] || die "board.conf doesn't end with a newline"
	base=$(val CMDLINE "$T/board.conf"); base=${base#\"}; base=${base%\"}
	B=/tmp/board.conf
	{ cat "$T/board.conf"; printf 'CMDLINE="%s %s"\n' "$base" "$extra"; } > "$B"
	echo "bootimg-armv7.sh: CMDLINE_EXTRA: $extra (a trial image)"
fi
dtbid=$(basename "$dtb" .dtb)
irdid=$(basename "$ird" .cpio.gz)
for m in "/run/dtb/$dtbid.manifest" "/run/initramfs/$irdid.manifest"; do
	grep -q '^format=1$' "$m" || die "$m: missing or not format 1"
done
mkdir -p /out/bootimg /out/select
img=/run/modules/$rel/$(val image "/run/modules/$rel/kernel.manifest")
python3 - "$img" "$rel" <<-'EOF' || die "$img is not kernel release $rel"
	import sys, zlib
	image, want = open(sys.argv[1], 'rb').read(), b'Linux version ' + sys.argv[2].encode() + b' '
	i = image.find(b'\x1f\x8b\x08')
	while i >= 0:
	    try:
	        if want in zlib.decompressobj(31).decompress(image[i:]):
	            sys.exit(0)
	    except zlib.error:
	        pass
	    i = image.find(b'\x1f\x8b\x08', i + 1)
	sys.exit(1)
	EOF
r=$(python3 /src/boot/lib/glassine-bootimg-pack "$B" "$img" "$dtb" "$ird" /tmp/boot.img) \
	|| die "the packer refused (exit $?)"
# the packer prints one line: ID=<id16> SIZE=<bytes> SHA=<sha256>
set -- $r
[ $# = 3 ] || die "the packer printed: $r"
ID=${1#ID=}; SIZE=${2#SIZE=}; SHA=${3#SHA=}
echo "$ID" | grep -qx '[0-9a-f]\{16\}' || die "the packer printed no ID: $r"
echo "$SIZE" | grep -qx '[0-9]\{1,\}' || die "the packer printed no SIZE: $r"
echo "$SHA" | grep -qx '[0-9a-f]\{64\}' || die "the packer printed no SHA: $r"
# the bootloader's limits on the header's command line (board.conf), with the words the
# packer added
python3 - /tmp/boot.img "$(val CMDLINE_MAX "$B")" "$(val CMDLINE_MAX_WORDS "$B")" <<-'EOF' || die "the command line is one the bootloader can't take"
	import sys
	c = open(sys.argv[1], 'rb').read(576)[64:576].split(b'\0')[0].decode()
	longest, words = (int(x) if x else 0 for x in sys.argv[2:4])
	bad = [w for w, is_bad in (('longer than CMDLINE_MAX', longest and len(c) > longest),
	                           ('more words than CMDLINE_MAX_WORDS', words and len(c.split()) > words),
	                           ('holds ; $ a quote or a backslash', any(x in c for x in ';$"\'\\'))) if is_bad]
	if bad:
	    sys.exit(f'bootimg-armv7.sh: the command line is {", ".join(bad)}: {c}')
	EOF
mv /tmp/boot.img "/out/bootimg/$ID.img"
cmd=$(val CMDLINE "$B"); cmd=${cmd#\"}; cmd=${cmd%\"}
printf 'format=1\nid=%s\ndevice=%s\nkernel=%s\ndtb=%s\ninitramfs=%s\ncmdline=%s\nboard=%s\nrelease=%s\nsize=%s\nsha256=%s\n' \
	"$ID" "$DEVICE" "$rel" "$dtbid" "$irdid" "$cmd" \
	"$(sha256sum "$B" | cut -c1-64)" "$rel" "$SIZE" "$SHA" > "/out/bootimg/$ID.manifest"
printf 'format=1\ndevice=%s\nkernel=%s\ndtb=%s\ninitramfs=%s\n' "$DEVICE" "$rel" "$dtbid" "$irdid" \
	> "/out/select/$DEVICE"
chmod 644 /out/bootimg/* /out/select/*; find /out -exec touch -h -d @0 {} +
cat "/out/bootimg/$ID.manifest" "/out/select/$DEVICE"
