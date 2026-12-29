#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Each check is a test followed by `res $? NAME`, on purpose:
# shellcheck disable=SC2319
# The container half of scripts/test-reader-qemu.sh (as root; never on the host).
# Mounts: /o (the test's work folder), /r (the release folder, ro). Modes:
#
#   kit      debian:trixie, native: a generic 32-bit ARM kernel (Debian's armmp: it has
#            the dummy USB host controller) as /o/kit/Image, /o/kit/krel, the modules the
#            guest needs as /o/kit/mods (uncompressed, load.list in load order) and as a
#            modules/<release> tree (/o/kit/modules.tar)
#   emmc F   the eMMC image F: two 1 MiB boot areas, then a user area of 4 GiB (QEMU
#            wants a power of 2) with the Reader's MBR; in the protected area an invented
#            waveform. With POOL set: the release's images written as the installer does
#   check N  privileged, read-only: the eMMC after boot N of the first start
#   hib W    privileged: the eMMC of the hibernate part (/o/hib.img). state: what a
#            powered-off hibernate left, read without mounting; select: the deployment
#            in /o/dep selected in state/deploy, as a change while the image waits;
#            check: both file systems, and nothing before partition 3 written
#   kern     privileged: the eMMC of the kernel part (/o/kern.img) at its end: boot
#            areas and MBR untouched, both file systems (their journals replayed)
# Environment: POOL, BOOTIMG (under /r), BASE, KREL (check).
set -eu
MIB=1048576
# the user area's partitions (sectors of 512): p1 boot, p2 trial, p3 system, p4 data
P3=172032 P3N=3145728 P4=3317760 END=7733248
B=$((2 * MIB))	# the boot areas in front of the user area in the image
say() { echo "QTEST $*"; }
res() { if [ "$1" = 0 ]; then say "ok $2"; else say "FAIL $2"; fi; }
v() { sed -n "s/^$1=//p" "$2" | head -n 1; }
# the user area's sectors START..START+N of image F
area() { dd if="$1" bs=512 skip=$((B / 512 + $2)) count="$3" status=none; }

case ${1:-} in
kit)
	dpkg --add-architecture armhf
	apt-get update -qq >/dev/null
	apt-get install -y -qq --no-install-recommends kmod xz-utils zstd >/dev/null
	pkg=$(apt-cache depends linux-image-armmp:armhf | sed -n 's/.*Depends: \(linux-image-[0-9][^ :]*\).*/\1/p' | head -n 1)
	[ -n "$pkg" ] || { echo "kit: no linux-image package for armhf" >&2; exit 1; }
	mkdir /tmp/d && cd /tmp/d
	apt-get download -qq "$pkg:armhf"
	dpkg-deb -x ./*.deb /tmp/k
	[ -d /tmp/k/lib/modules ] || { mkdir -p /tmp/k/lib && ln -s ../usr/lib/modules /tmp/k/lib/modules; }
	rel=$(ls /tmp/k/lib/modules)
	depmod -b /tmp/k "$rel"
	mkdir -p /o/kit/mods /o/kit/tree
	cp /tmp/k/boot/vmlinuz-"$rel" /o/kit/Image
	echo "$rel" > /o/kit/krel
	M=/tmp/k/lib/modules/$rel
	for m in sdhci_pci mmc_block ext4 crc32c_generic crc32c btrfs overlay configfs libcomposite usb_f_fs dummy_hcd zram; do
		modprobe -d /tmp/k -S "$rel" --show-depends $m 2>/dev/null | sed -n 's/^insmod \([^ ]*\).*/\1/p' || :
	done | awk '!seen[$0]++' | while read -r k; do
		p=${k#*/lib/modules/"$rel"/}; p=${p%.xz}; p=${p%.zst}
		mkdir -p "/o/kit/tree/${p%/*}"
		case $k in *.xz) xz -dc "$k" ;; *.zst) zstd -qdc "$k" ;; *) cat "$k" ;; esac > "/o/kit/tree/$p"
		cp "/o/kit/tree/$p" "/o/kit/mods/${p##*/}"
		echo "${p##*/}" >> /o/kit/mods/load.list
	done
	cp "$M/modules.order" "$M/modules.builtin" "$M/modules.builtin.modinfo" /o/kit/tree/
	mkdir -p /tmp/dm/lib/modules && cp -R /o/kit/tree /tmp/dm/lib/modules/"$rel" && depmod -b /tmp/dm "$rel"
	tar -C /tmp/dm/lib/modules/"$rel" -cf /o/kit/modules.tar .
	echo "kit: $pkg ($rel): $(tr '\n' ' ' < /o/kit/mods/load.list)"
	;;

emmc)
	F=${2:?emmc FILE}
	rm -f "${F:?}"
	truncate -s $((B + 4096 * MIB)) "$F"
	# the MBR: disk signature 0x474c5352 and the four partitions
	le() { printf '%b' "$(printf '\\0%o\\0%o\\0%o\\0%o' $(($1 & 255)) $(($1 >> 8 & 255)) $(($1 >> 16 & 255)) $(($1 >> 24 & 255)))"; }
	entry() { printf '%b' '\0\0\0\0\0203\0\0\0'; le "$1"; le "$2"; }
	{ le $((0x474c5352)); printf '%b' '\0\0'; entry 40960 65536; entry 106496 65536; entry $P3 $P3N
	  entry $P4 $((END - P4)); printf '%b' '\0125\0252'; } | dd of="$F" bs=1 seek=$((B + 440)) conv=notrunc status=none
	# boot area 0: random bytes, to see that nothing changes them
	head -c $MIB /dev/urandom | dd of="$F" bs=1M conv=notrunc status=none
	# the protected area at 0x700000: an invented waveform behind its header
	yes 'an invented waveform' | head -c $MIB | dd of="$F" bs=1M seek=$((B / MIB + 7)) conv=notrunc iflag=fullblock status=none
	{ printf '%b' '\0377\0365\0257\0377\0170\0126\0064\0022'; le 204801; le 0; } \
		| dd of="$F" bs=1 seek=$((B + 7340032 - 16)) conv=notrunc status=none
	if [ -n "${POOL:-}" ]; then
		for s in 40960 106496; do dd if="/r/$BOOTIMG" of="$F" bs=512 seek=$((B / 512 + s)) conv=notrunc status=none; done
		dd if="/r/$POOL" of="$F" bs=1M seek=$(((B + P3 * 512) / MIB)) conv=notrunc status=none
		# p4: 8 MiB of zeros, as the installer writes (the image is zeros there already)
		{
			echo "low=$(head -c $((B + 40960 * 512)) "$F" | sha256sum | cut -c1-64)"
			echo "boot=$(area "$F" 40960 131072 | sha256sum | cut -c1-64)"
			echo "mbr=$(area "$F" 0 1 | sha256sum | cut -c1-64)"
		} > "$F.info"
	fi
	echo "emmc: $(stat -c %s "$F") bytes"
	;;

# the second base (STREAM, below /o) into /home/qtest on partition 4
put)
	F=/o/emmc.img
	apk add -q --no-progress losetup >/dev/null
	for i in $(seq 0 31); do [ -e /dev/loop$i ] || mknod /dev/loop$i b 7 $i; done
	l=$(losetup -f --show -o $((B + P4 * 512)) --sizelimit $(((END - P4) * 512)) $F)
	mkdir -p /u && mount -t ext4 "$l" /u
	d=/u/media/glassine/home/qtest
	mkdir -p $d && cp "/o/$STREAM" $d/base.btrfs.zst
	sha256sum < $d/base.btrfs.zst | cut -c1-64 > $d/sha256
	echo "$BASE2" > $d/base
	umount /u; losetup -d "$l"
	echo "put: $BASE2"
	;;

check)
	N=$2 F=/o/emmc.img
	apk add -q --no-progress btrfs-progs e2fsprogs e2fsprogs-extra losetup >/dev/null
	# every check reports, also after one fails
	set +e
	for i in $(seq 0 31); do [ -e /dev/loop$i ] || mknod /dev/loop$i b 7 $i; done
	part() { losetup -f --show -r -o $((B + $1 * 512)) --sizelimit $(($2 * 512)) $F; }
	[ "$(head -c $((B + 40960 * 512)) $F | sha256sum | cut -c1-64)" = "$(v low $F.info)" ]
	res $? "after boot $N: the boot areas and everything before partition 1 are untouched"
	[ "$(area $F 40960 131072 | sha256sum | cut -c1-64)" = "$(v boot $F.info)" ]; res $? "after boot $N: partitions 1 and 2 are untouched"
	[ "$(area $F 0 1 | sha256sum | cut -c1-64)" = "$(v mbr $F.info)" ]; res $? "after boot $N: the MBR is untouched"
	l=$(part $P3 $P3N)
	tb=$(btrfs inspect-internal dump-super "$l" | awk '$1 == "total_bytes" { print $2; exit }')
	[ "$tb" = $((P3N * 512)) ]; res $? "after boot $N: the pool fills the system partition ($tb bytes)"
	if btrfs check --readonly "$l" > /tmp/c 2>&1; then say "ok after boot $N: the system partition (btrfs) is clean"
	else sed 's/^/    /' /tmp/c; say "FAIL after boot $N: the system partition (btrfs) is clean"; fi
	mkdir -p /s && mount -t btrfs -o ro "$l" /s
	[ ! -e /s/state/install ]; res $? "after boot $N: the install marker is gone"
	cand=$(v candidate /s/state/deploy) cur=$(v current /s/state/deploy)
	echo "    state/deploy: $(tr '\n' ' ' < /s/state/deploy)"
	[ "$(v current /s/state/kernel)" = "$KREL" ]; res $? "after boot $N: state/kernel names the running kernel"
	if [ "$N" = 1 ]; then
		[ -n "$cand" ] && [ -z "$cur" ] && [ "$(v tries /s/state/deploy)" = 2 ]; res $? "after boot 1: a candidate deployment ($cand) with 2 tries"
		dep=$cand
	else
		[ -n "$cur" ] && [ -z "$cand" ] && [ "$cur" = "$(cat /o/dep)" ]; res $? "after boot 2: the deployment $cur is current"
		dep=$cur
	fi
	umount /s; losetup -d "$l"
	l=$(part $P4 $((END - P4)))
	[ "$(dumpe2fs -h "$l" 2>/dev/null | sed -n 's/^Block size: *//p')" = 4096 ]; res $? "after boot $N: partition 4 is ext4 with 4096-byte blocks"
	if e2fsck -fn "$l" > /tmp/c 2>&1; then say "ok after boot $N: partition 4 (ext4) is clean"
	else sed 's/^/    /' /tmp/c; say "FAIL after boot $N: partition 4 (ext4) is clean"; fi
	mkdir -p /u && mount -t ext4 -o ro,noload "$l" /u
	m=/u/media/glassine/deployments/$dep/meta
	[ "$(v kind "$m")" = install ] && [ "$(v base "$m")" = "$BASE" ]; res $? "after boot $N: deployment $dep: the first start's, on base $BASE"
	umount /u; losetup -d "$l"
	[ "$N" != 1 ] || echo "$dep" > /o/dep
	;;
kern)
	F=/o/kern.img
	apk add -q --no-progress btrfs-progs e2fsprogs losetup >/dev/null
	set +e
	for i in $(seq 0 31); do [ -e /dev/loop$i ] || mknod /dev/loop$i b 7 $i; done
	part() { losetup -f --show -r -o $((B + $1 * 512)) --sizelimit $(($2 * 512)) $F; }
	[ "$(head -c $((B + 40960 * 512)) $F | sha256sum | cut -c1-64)" = "$(v low /o/emmc.img.info)" ]
	res $? "after the kernel switches: the boot areas and everything before partition 1 are untouched"
	[ "$(area $F 0 1 | sha256sum | cut -c1-64)" = "$(v mbr /o/emmc.img.info)" ]
	res $? "after the kernel switches: the MBR is untouched"
	l=$(part $P3 $P3N)
	btrfs check --readonly "$l" > /tmp/c 2>&1; res $? "after the kernel switches: the system partition (btrfs) is clean"
	losetup -d "$l"
	l=$(part $P4 $((END - P4)))
	e2fsck -fn "$l" > /tmp/c 2>&1; res $? "after the kernel switches: partition 4 (ext4) is clean"
	losetup -d "$l"
	;;
hib)
	W=$2 F=/o/hib.img
	apk add -q --no-progress btrfs-progs e2fsprogs e2fsprogs-extra losetup >/dev/null
	for i in $(seq 0 31); do [ -e /dev/loop$i ] || mknod /dev/loop$i b 7 $i; done
	part() { losetup -f --show $3 -o $((B + $1 * 512)) --sizelimit $(($2 * 512)) $F; }
	case $W in
	state)
		l=$(part $P4 $((END - P4)) -r)
		f=/media/glassine/swap/hibernate
		b=$(debugfs -R "bmap $f 0" "$l" 2>/dev/null)
		g=no; [ -z "$(debugfs -R "cat $f.guard" "$l" 2>/dev/null)" ] || g=yes
		s=$(dd if="$l" bs=1 skip=$((b * 4096 + 4086)) count=10 status=none | tr -d '\000')
		losetup -d "$l"
		echo "sig=$s guard=$g"
		;;
	select)
		l=$(part $P3 $P3N '')
		mkdir -p /s && mount -t btrfs "$l" /s
		sed -i "s/^candidate=.*/candidate=$(cat /o/dep)/; s/^tries=.*/tries=2/" /s/state/deploy
		grep -q '^candidate=' /s/state/deploy || echo "candidate=$(cat /o/dep)" >> /s/state/deploy
		grep -q '^tries=' /s/state/deploy || echo tries=2 >> /s/state/deploy
		echo "    state/deploy while powered off: $(tr '\n' ' ' < /s/state/deploy)"
		umount /s; losetup -d "$l"
		;;
	check)
		set +e
		[ "$(head -c $((B + 40960 * 512)) $F | sha256sum | cut -c1-64)" = "$(v low /o/emmc.img.info)" ] &&
			[ "$(area $F 40960 131072 | sha256sum | cut -c1-64)" = "$(v boot /o/emmc.img.info)" ] &&
			[ "$(area $F 0 1 | sha256sum | cut -c1-64)" = "$(v mbr /o/emmc.img.info)" ]
		res $? "after the hibernates: boot areas, MBR and partitions 1 and 2 untouched"
		l=$(part $P3 $P3N -r)
		btrfs check --readonly "$l" > /tmp/c 2>&1; res $? "after the hibernates: the system partition (btrfs) is clean"
		losetup -d "$l"
		l=$(part $P4 $((END - P4)) -r)
		e2fsck -fn "$l" > /tmp/c 2>&1; res $? "after the hibernates: partition 4 (ext4) is clean"
		losetup -d "$l"
		;;
	esac
	;;
*)
	echo "usage: $0 kit|emmc FILE|put|check N|hib state|select|check|kern" >&2; exit 2 ;;
esac
