#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Each check is a test followed by `res $? NAME`, on purpose:
# shellcheck disable=SC2319
# A stand-in for glassine-readerwrite in the emulator (scripts/test-reader-qemu.sh):
#   glassine-readerwrite --ffs DIR --ready FILE --facts FILE DEVICE
#   glassine-readerwrite --facts FILE DEVICE
# It reports what the memory system's init gave it (QTEST lines on stderr, the console)
# and ends as standin=ok|fail|usb on the kernel command line says.
say() { echo "QTEST $*" >&2; }
res() { if [ "$1" = 0 ]; then say "ok $2"; else say "FAIL $2"; fi; }
mode=ok
for w in $(cat /proc/cmdline); do case $w in standin=*) mode=${w#standin=} ;; esac; done
ffs='' ready='' facts=''
while [ $# -gt 1 ]; do
	case $1 in
	--ffs) ffs=$2; shift 2 ;;
	--ready) ready=$2; shift 2 ;;
	--facts) facts=$2; shift 2 ;;
	--idle) shift 2 ;;
	*) say "FAIL standin: unknown argument $1"; exit 64 ;;
	esac
done
disk=$1
say "info standin $mode on $disk"

# the storage, read-only in the kernel
n=0 bad=''
for d in "$disk" "$disk"p* "$disk"boot0 "$disk"boot1; do
	[ -b "$d" ] || continue
	n=$((n + 1))
	[ "$(blockdev --getro "$d")" = 1 ] || bad="$bad $d"
	echo x | dd of="$d" bs=512 count=1 conv=fsync 2>/dev/null && bad="$bad $d(written)"
done
[ $n -ge 7 ] && [ -z "$bad" ]; res $? "the disk, its partitions and boot areas are read-only and take no write ($n devices$bad)"
! grep -qE ' (ext4|btrfs|vfat) ' /proc/mounts; res $? "nothing of the storage is mounted"
! grep -q '^mxc_epdc' /proc/modules; res $? "no display driver is loaded"

facts_ok() {
	[ "$(wc -l < "$facts")" = 5 ] && [ "$(wc -c < "$facts")" -le 4096 ] && [ "$(head -n 1 "$facts")" = format=1 ] \
		&& grep -q '^model=.' "$facts" && grep -qxE 'battery=([0-9]{1,3}|unknown)' "$facts" \
		&& grep -qxE 'charging=(yes|no|unknown)' "$facts" && grep -qxE 'panel-power=(ok|missing)' "$facts"
}
facts_ok; res $? "the facts file is in the contract's form ($(tr '\n' ' ' < "$facts"))"
# no power chip in the emulator
grep -qx 'panel-power=missing' "$facts" && grep -qx 'battery=unknown' "$facts"; res $? "no power chip: battery unknown, panel power missing"

case $mode in
ok)
	i=$(ls -i "$facts" | awk '{ print $1 }')
	sleep 12
	[ "$(ls -i "$facts" | awk '{ print $1 }')" != "$i" ] && facts_ok; res $? "the facts file is written again within 12 s"
	exit 0 ;;
fail) exit 1 ;;
usb)
	[ -n "$ffs" ] && [ -e "$ffs/ep0" ]; res $? "--ffs names the FunctionFS instance"
	# FunctionFS descriptors (v2, full and high speed): one interface ff/47/57, bulk IN
	# and OUT; no strings
	intf='\x09\x04\x00\x00\x02\xff\x47\x57\x00'
	fs="$intf"'\x07\x05\x81\x02\x40\x00\x00\x07\x05\x02\x02\x40\x00\x00'
	hs="$intf"'\x07\x05\x81\x02\x00\x02\x00\x07\x05\x02\x02\x00\x02\x00'
	exec 3<> "$ffs/ep0"
	printf '\x03\x00\x00\x00\x42\x00\x00\x00\x03\x00\x00\x00\x03\x00\x00\x00\x03\x00\x00\x00'"$fs$hs" >&3
	res $? "the descriptors are written"
	printf '\x02\x00\x00\x00\x10\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00' >&3
	res $? "the strings are written"
	: > "$ready"
	d='' t=0
	while [ -z "$d" ] && [ $t -lt 60 ]; do
		for u in /sys/bus/usb/devices/*; do
			[ "$(cat "$u/idVendor" 2>/dev/null):$(cat "$u/idProduct" 2>/dev/null)" = 1d6b:0104 ] && d=$u
		done
		sleep 1; t=$((t + 1))
	done
	[ -n "$d" ]; res $? "init bound the gadget: a host sees 1d6b:0104"
	sleep 2
	i=$(echo "$d"/*:1.0)
	[ "$(cat "$i/bInterfaceClass" "$i/bInterfaceSubClass" "$i/bInterfaceProtocol" 2>/dev/null | tr '\n' ' ')" = "ff 47 57 " ]
	res $? "one interface, ff/47/57"
	[ "$(cat "$d/product")" = "GlassineOS e-reader installer" ] && [ ! -e "$d/serial" ]; res $? "the product string, no serial number"
	exit 3 ;;
*) say "FAIL standin: mode $mode"; exit 64 ;;
esac
