#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# The kernel modules an e-reader's memory system loads: RAMENV_MODULES of CONF and what
# they depend on (modules.dep), decompressed (busybox reads no zstd), with load.list in
# load order. Never the display driver: the memory system never powers the panel.
#
#   reader-modules.sh MODULES CONF OUTDIR     MODULES holds one <release>/
set -eu
die() { echo "ramenv/reader-modules.sh: $*" >&2; exit 1; }
set -- "$1"/* "$2" "$3"
[ $# = 3 ] && [ -f "$1/modules.dep" ] || die "expected one modules/<release>/ with modules.dep"
M=$1 CONF=$2 OUT=$3
want=$(sed -n 's/^RAMENV_MODULES="\(.*\)"$/\1/p' "$CONF")
[ -n "$want" ] || die "$CONF sets no RAMENV_MODULES"
mkdir -p "$OUT"
: > "$OUT/paths"
for w in $want; do
	# a module's name takes - and _ alike; its line lists what it needs, the last first
	line=$(awk -F: -v w="$w" 'BEGIN { gsub(/-/, "_", w) }
		{ n = $1; sub(/.*\//, "", n); sub(/\.ko.*/, "", n); gsub(/-/, "_", n) }
		n == w { print; exit }' "$M/modules.dep")
	[ -n "$line" ] || die "no module $w in $M"
	deps=''
	for d in ${line#*:}; do deps="$d $deps"; done
	printf '%s\n' $deps "${line%%:*}" >> "$OUT/paths"
done
awk '!seen[$0]++' "$OUT/paths" > "$OUT/order"
: > "$OUT/load.list"
while read -r p; do
	case $p in *mxc_epdc*|*mxc-epdc*) die "$p: the display driver is never in the memory system" ;; esac
	b=${p##*/}; n=${b%%.ko*}.ko
	case $p in
	*.zst) zstd -qdc "$M/$p" > "$OUT/$n" ;;
	*.gz) gzip -dc "$M/$p" > "$OUT/$n" ;;
	*.ko) cp "$M/$p" "$OUT/$n" ;;
	*) die "$p: a module format this doesn't read" ;;
	esac
	echo "$n" >> "$OUT/load.list"
done < "$OUT/order"
rm "$OUT/paths" "$OUT/order"
echo "ramenv/reader-modules.sh: $(tr '\n' ' ' < "$OUT/load.list")"
