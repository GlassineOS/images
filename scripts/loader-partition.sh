#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# loader-partition.sh BOOT BOARD LOADER_DIR SIZE OUT: the first contents of the raw boot
# partition (glassine-boot) of a device whose parent boot loader starts the GlassineOS
# loader from it: a file OUT of SIZE bytes, written to the partition once, by the
# installer (docs/artifacts.md "Releases"; GlassineOS/boot docs/boot-partition.md "The
# raw form"). It holds
#   - the region table and the emptied regions, by boot's `glassine-boot-raw init`
#   - the default splash and the loader (LOADER_DIR/splash-default.gspl, loader.efi: the
#     base's, so an installed system's loader update finds its own bytes)
#   - the loader record, both slots alike: no start counted, no request, no set (the
#     parent's baseline is the default), and the board's loader keys
# The same inputs give the same bytes: nothing in it is a time or random. Runs in
# pool-image's container (busybox, as root); BOOT is a GlassineOS/boot checkout, BOARD the
# target's board.conf.
set -eu
[ $# = 5 ] || { echo "usage: loader-partition.sh BOOT BOARD LOADER_DIR SIZE OUT" >&2; exit 2; }
BOOT=$1 BOARD=$2 DIR=$3 SIZE=$4 OUT=$5
die() { echo "loader-partition: FAIL: $*" >&2; exit 1; }
[ -f "$BOOT/sbin/glassine-boot-raw" ] || die "$BOOT has no sbin/glassine-boot-raw"
[ -s "$DIR/loader.efi" ] || die "no loader.efi in the base (its loader package)"
LOADER_DISPLAY='' LOADER_TOUCH='' LOADER_PARENT_CMDLINE='' LOADER_PARENT_SETS='' LOADER_OTHER='' BOOT_FORM=''
# shellcheck source=/dev/null
. "$BOARD"
[ "$BOOT_FORM" = raw ] || die "$BOARD: BOOT_FORM is not raw"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
raw() {
	GLASSINE_BI_LIB=$BOOT/lib GLASSINE_BI_BOARD=$BOARD GLASSINE_BI_TMP=$T sh "$BOOT/sbin/glassine-boot-raw" "$@"
}

rm -f "$OUT"; truncate -s "$SIZE" "$OUT"
raw init "$OUT" || die "the region table was not written"
[ ! -e "$DIR/splash-default.gspl" ] || raw splash-default "$OUT" "$DIR/splash-default.gspl" || die "the splash was not written"
raw loader "$OUT" "$DIR/loader.efi" || die "the loader was not written"

# the record: 16384 bytes a slot, the text and its check line, then newlines
SLOT=16384
cat > "$T/rec" <<EOF
format=1
seq=1
default=
default_rec=
previous=
previous_rec=
trial=
trial_rec=
recovery=
recovery_rec=
request=
unmarked=0
started=
started_why=
display=$LOADER_DISPLAY
touch=$LOADER_TOUCH
parent_cmdline=$LOADER_PARENT_CMDLINE
parent_sets=$LOADER_PARENT_SETS
other=$LOADER_OTHER
deploys=0
EOF
echo "check=$(sha256sum < "$T/rec" | cut -d' ' -f1)" >> "$T/rec"
n=$(wc -c < "$T/rec"); [ "$n" -le $SLOT ] || die "the record is $n bytes"
{ cat "$T/rec"; head -c $((SLOT - n)) /dev/zero | tr '\000' '\n'; } > "$T/slot"
# shellcheck disable=SC2046  # the table's fields: NAME OFFSET SIZE FLAGS
set -- $(raw table "$OUT" | sed -n 's/^region record //p')
[ $# = 3 ] && [ "$2" -ge $((2 * SLOT)) ] || die "no region record of two slots in the table"
for s in 0 1; do
	dd if="$T/slot" of="$OUT" bs=$SLOT seek=$(($1 / SLOT + s)) conv=notrunc 2>/dev/null || die "writing the record failed"
done

# read back, each item as its reader takes it
[ "$(raw table "$OUT" | head -n 1)" = copy=primary ] || die "the region table doesn't read back"
raw read "$OUT" record | cmp -s - "$T/rec" || die "the record doesn't read back"
raw read "$OUT" loader | cmp -s - "$DIR/loader.efi" || die "the loader doesn't read back"
[ ! -e "$DIR/splash-default.gspl" ] || raw read "$OUT" splash-default | cmp -s - "$DIR/splash-default.gspl" || die "the splash doesn't read back"
[ "$(wc -c < "$OUT")" = "$SIZE" ] || die "$OUT is not $SIZE bytes"
echo "loader-partition: $SIZE bytes, loader $(wc -c < "$DIR/loader.efi") bytes, display=$LOADER_DISPLAY touch=$LOADER_TOUCH other=$LOADER_OTHER"
