#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# A start of the whole armv7 recovery image (test-recovery-armv7.sh), inside an Alpine
# container of the build computer's own architecture. Mounts: /src the ramenv directory
# (read-only), /out the kit: Image (Debian's 32-bit armmp kernel for a virt machine:
# the recovery's own kernel runs on the device alone), mods/, client-usb,
# recovery.cpio.gz (the production initramfs), epd-sink's neighbour screen-drive.
# The guest boots that initramfs with a test archive appended (later entries win): a
# shim that loads the test kernel's modules and runs the production init; the
# production ramenv.conf with the run's transport and timers after it. The eMMC is
# QEMU's, with two boot areas and an MBR as the Reader's (the disk signature, two boot
# partitions, system, userdata).
#   usb     the FunctionFS gadget and the USB serial on dummy_hcd; client-usb over usbfs
#           reads every disk, arms a range of the system partition, writes it, reads it
#           back; the menu answers on the serial; the client's reboot ends the run.
#   deploy  client-armv7.py over virtio-serial: what is never armed, STATUS, select,
#           rollback, reset, DIAG (the real glassine-deploy, the partitions by PARTUUID).
#   The watchdog is the guest kernel's software one (32-bit Debian has no driver for a
#   QEMU watchdog device).
#   count   the loader's start count back to 0 before the idle restart, in the FAT area of a
#           boot partition: count-first, count-second (glassine.boot= names the second),
#           count-other (it names another disk: the first), count-bad (no valid record).
#   screen  the production screen start script, panel program (--sim: no display) and
#           client, driven by screen-drive (a touchscreen and a power key) through
#           screen/qemu.events. The waveform tool is the image's own, on an invented
#           waveform on the eMMC; only the display's card node is stood in (no EPDC here).
# Prints ok/FAIL lines; exit 0 = all passed.
set -eu
trap 'mkdir -p /out/logs; cp $W/*.log $W/*.client /out/logs/ 2>/dev/null; [ -z "${OWNER:-}" ] || chown -R "$OWNER" /out/logs' EXIT
apk add -q qemu-system-arm python3 sfdisk cpio gzip coreutils btrfs-progs e2fsprogs e2fsprogs-extra dosfstools mtools >/dev/null
W=/tmp/w; rm -rf $W; mkdir -p $W/prod $W/t
fails=0
ok() { echo "ok   $*"; }
bad() { echo "FAIL $*"; fails=$((fails + 1)); }
sha() { sha256sum "$1" | cut -c1-64; }
B=$((2 * 1048576))	# the boot areas in front of the user area in the image
head -c $B /dev/urandom > $W/boot.img

# emmc FILE MIB P3N: a user area of MIB behind the boot areas, the Reader's MBR
emmc() {
	truncate -s ${2}M $W/user.img
	P4=$((49152 + $3))
	printf 'label: dos\nlabel-id: 0x474c5352\nstart=40960,size=4096,type=83\nstart=45056,size=4096,type=83\nstart=49152,size=%s,type=83\nstart=%s,size=%s,type=83\n' \
		"$3" $P4 $(($2 * 2048 - P4)) | sfdisk -q $W/user.img
}
join() { cat $W/boot.img $W/user.img > "$1"; rm $W/user.img; }
put() { dd if="$2" of="$1" bs=1M seek="$3" oflag=seek_bytes conv=notrunc status=none; }

# --- usb's eMMC: the partitions of random bytes, and the write plan -------------------
emmc $W/usb.img 64 40000
head -c 1M /dev/urandom > $W/data.bin
join $W/usb.img
cp $W/usb.img $W/usb.want
dd if=$W/data.bin of=$W/usb.want bs=512 seek=$((B / 512 + 49152)) conv=notrunc status=none
printf 'range mmcblk0 %s 1048576\nwrite mmcblk0 %s /lib/qtest/w/data.bin\n' $((49152 * 512)) $((49152 * 512)) > $W/plan

# --- the pool: a system (btrfs) and a userdata (ext4) with deployments -----------------
R=$W/pool
Bs=$R/sys/bases/base1
mkdir -p $Bs/etc $Bs/usr/share/glassine $Bs/bin $R/sys/modules $R/sys/state
printf 'root:x:0:0:root:/root:/bin/sh\n' > $Bs/etc/passwd
printf 'root:x:0:root\n' > $Bs/etc/group
printf 'root:*:20000:0:::::\n' > $Bs/etc/shadow; chmod 640 $Bs/etc/shadow
echo base1 > $Bs/etc/hostname
echo /etc/hostname > $Bs/usr/share/glassine/migrate.list
printf 'version=1\n' > $R/sys/state/format
printf 'current=A\nprevious=B\ncandidate=\ntries=0\nstaged=\nfailed=\n' > $R/sys/state/deploy
printf 'current=\nprevious=\n' > $R/sys/state/kernel
: > $R/sys/state/.lock
U=$R/ud/media/glassine/deployments
for d in A B C; do
	mkdir -p $U/$d/build $U/$d/switch $U/$d/work
	printf 'base=base1\nkind=install\ncarry=none\nfrom=\ncreated=2026-11-0%s\n' "$(printf %s $d | tr ABC 123)" > $U/$d/meta
done
mkdir -p $U/A/switch/var/log
echo 'the last start of A' > $U/A/switch/var/log/messages
truncate -s 256M $W/sys.img
mkfs.btrfs -q -r $R/sys -u ro:bases/base1 $W/sys.img
truncate -s 64M $W/ud.img
mke2fs -q -t ext4 -d $R/ud $W/ud.img
P3N=524288 TOTAL=$((512 * 2048))
emmc $W/pool.img 512 $P3N
dd if=$W/sys.img of=$W/user.img bs=512 seek=49152 conv=notrunc status=none
dd if=$W/ud.img of=$W/user.img bs=512 seek=$((49152 + P3N)) conv=notrunc status=none
# something in the two boot partitions, to see that nothing changes it
head -c 4M /dev/urandom | dd of=$W/user.img bs=512 seek=40960 conv=notrunc status=none
# an invented waveform where the Reader keeps its own (0x700000 of the user area, behind a
# 16-byte header with the size, here 204800 bytes of random data): the real tool reads it
printf '\377\365\257\377\170\126\064\022\000\040\003\000\000\000\000\000' \
	| dd of=$W/user.img bs=1 seek=$((7340032 - 16)) conv=notrunc status=none
head -c 204800 /dev/urandom | dd of=$W/user.img bs=4096 seek=$((7340032 / 4096)) conv=notrunc status=none
join $W/pool.img

# --- the test archive -----------------------------------------------------------------
(cd $W/prod && zcat /out/recovery.cpio.gz | cpio -id --quiet 2>/dev/null) || :
[ -x $W/prod/init ] && [ -x $W/prod/bin/glassine-ramread ] && [ -x $W/prod/sbin/glassine-epdc-panel ] \
	&& [ -f $W/prod/etc/glassine/recovery.version ] || { echo "FAIL the production initramfs is not the recovery's"; exit 1; }
testcpio() {	# testcpio RUN CONF-LINES
	T=$W/t/$1; rm -rf $T; mkdir -p $T/lib/qtest $T/etc/glassine
	cp $W/prod/init $T/init.ramenv
	cp /out/mods/* $T/lib/qtest/
	{ cat $W/prod/etc/glassine/ramenv.conf; printf '%s\n' "$2"; } > $T/etc/glassine/ramenv.conf
	cat > $T/init <<'END'
#!/bin/busybox sh
B=/bin/busybox
$B mkdir -p /proc /sys /dev /run
$B mount -t proc proc /proc; $B mount -t sysfs sysfs /sys; $B mount -t devtmpfs devtmpfs /dev
# (the CPU's crypto extensions aren't there in this guest: those modules may fail)
for m in $($B cat /lib/qtest/load-recovery.list); do
	$B insmod /lib/qtest/$m || case $m in *-ce.ko) ;; *) echo "QTEST FAIL insmod $m" ;; esac
done
[ -x /lib/qtest/check.sh ] && /lib/qtest/check.sh > /dev/console 2>&1 &
if [ -x /lib/qtest/screen-drive ]; then
	$B mkdir -p /dev/dri; : > /dev/dri/card0
	/lib/qtest/screen-drive /lib/qtest/screen.events /run/glassine-rscreen.state /etc/glassine/epd.conf > /dev/console 2>&1 &
fi
( for i in $($B seq 60); do
	for p in /sys/class/virtio-ports/*; do
		[ "$($B cat $p/name 2>/dev/null)" = glassine.ramread ] && { $B ln -s ${p##*/} /dev/ramread-stream; exit 0; }
	done
	$B sleep 0.5
done ) &
exec /init.ramenv
END
	chmod 755 $T/init
}
pack() {	# pack RUN
	T=$W/t/$1
	(cd $T && find . | LC_ALL=C sort | cpio -o -H newc -R 0:0 --quiet | gzip -n) > $W/t/$1.cpio.gz
	cat /out/recovery.cpio.gz $W/t/$1.cpio.gz > $W/t/$1.initrd
}
qemu() {	# qemu RUN EMMC [extra args]: the guest, its console to $W/RUN.log
	r=$1 img=$2; shift 2
	timeout 1800 qemu-system-arm -M virt,highmem=off -cpu cortex-a15 -smp 2 -m 512 -nographic -no-reboot \
		-kernel /out/Image -initrd $W/t/$r.initrd \
		-append "console=ttyAMA0 loglevel=6 panic=5 rdinit=/init${WORDS:+ $WORDS}" \
		-device sdhci-pci -drive if=none,id=emmc,file=$img,format=raw \
		-device emmc,drive=emmc,boot-partition-size=1048576 -nic none "$@" > $W/$r.log 2>&1
}
qtest() {
	grep -a '^QTEST info' $W/$1.log | sed 's/\r$//; s/^QTEST //' || :
	grep -a '^QTEST \(ok\|FAIL\)' $W/$1.log | sed 's/\r$//; s/^QTEST //' > $W/$1.q || :
	while read -r l; do case $l in ok*) echo "$l [$1]" ;; *) echo "$l [$1]"; fails=$((fails + 1)) ;; esac; done < $W/$1.q
}
has() {	# has RUN PATTERN WHAT
	grep -aq -- "$2" $W/$1.log && ok "$1: $3" || bad "$1: $3"
}

# --- usb ------------------------------------------------------------------------------
testcpio usb 'RAMENV_UDC=dummy_udc.0
RECOVERY_IDLE=300
QTEST_NO_VIRTIO=1'
mkdir -p $T/lib/qtest/w
cp $W/plan $W/data.bin $T/lib/qtest/w/
cp /out/client-usb /src/test/check.sh $T/lib/qtest/
chmod 755 $T/lib/qtest/check.sh $T/lib/qtest/client-usb
pack usb
if qemu usb $W/usb.img; then ok "usb: the guest ended by itself"; else bad "usb: qemu exit (timeout or failure)"; fi
qtest usb
has usb 'glassine-ramread: watchdog /dev/watchdog0 armed, 60 s' "the watchdog armed with the reader's 60 s"
has usb 'glassine-ramenv: system partition: mmcblk0p3 .*userdata: mmcblk0p4' "the partitions found by their identities"
has usb 'glassine-ramread: reboot (normal) asked by the computer' "the client's reboot ended it"
cmp -s $W/usb.img $W/usb.want && ok "usb: the eMMC = the original plus exactly the planned write (cmp)" \
	|| bad "usb: the eMMC is not the original plus the planned write ($(cmp $W/usb.img $W/usb.want 2>&1 | head -n 1))"

# --- deploy ---------------------------------------------------------------------------
testcpio deploy 'RAMENV_TRANSPORT=stream
RAMENV_STREAM=/dev/ramread-stream
RECOVERY_IDLE=30
RECOVERY_SCREEN=
RECOVERY_TTYS='
pack deploy
cp $W/pool.img $W/d.img
qemu deploy $W/d.img -device virtio-serial-pci -chardev socket,id=rr,path=$W/rr.sock,server=on,wait=off \
	-device virtserialport,chardev=rr,name=glassine.ramread &
qpid=$!
c=0; python3 /src/test/client-armv7.py $W/rr.sock 40960 4096 45056 4096 49152 $TOTAL > $W/deploy.client 2>&1 || c=$?
sed 's/^QTEST //' $W/deploy.client | while read -r l; do echo "$l [deploy]"; done
! grep -q '^QTEST FAIL' $W/deploy.client || fails=$((fails + 1))
[ $c = 0 ] || bad "deploy: the client exited $c ($(tail -n 1 $W/deploy.client))"
if wait $qpid; then ok "deploy: the guest ended by itself"; else bad "deploy: qemu exit (timeout or failure)"; fi
has deploy 'glassine-ramread: no request for [0-9]* s: rebooting' "the idle time restarted it"
# the eMMC up to the system partition, byte for byte (the boot areas and partitions)
cmp -s -n $((B + 49152 * 512)) $W/pool.img $W/d.img && ok "deploy: nothing before the system partition changed (cmp)" \
	|| bad "deploy: something before the system partition changed"

# --- count ----------------------------------------------------------------------------
AO=1048576 AL=1048576	# the FAT area: the partitions here are 2 MiB
for n in count-first count-second count-other count-bad; do
	emmc $W/$n.img 64 40000
	for p in 40960 45056; do
		mkfs.vfat -C $W/fat.img $((AL / 1024)) > /dev/null
		mmd -i $W/fat.img ::glassine
		python3 /src/test/loader-record.py slots $W/slot.a $W/slot.b $([ $n = count-bad ] && echo bad || echo 3)
		mcopy -i $W/fat.img $W/slot.a ::glassine/loader.a; mcopy -i $W/fat.img $W/slot.b ::glassine/loader.b
		dd if=$W/fat.img of=$W/user.img bs=512 seek=$((p + AO / 512)) conv=notrunc status=none; rm $W/fat.img
	done
	join $W/$n.img; cp $W/$n.img $W/$n.was
	testcpio $n "RAMENV_TRANSPORT=stream
RAMENV_STREAM=/dev/ramread-stream
RECOVERY_IDLE=20
RECOVERY_SCREEN=
RECOVERY_TTYS=
RECOVERY_RECORD_OFFSET=$AO"
	pack $n
done
for n in count-first count-second count-other count-bad; do
	w=; [ $n != count-second ] || w=glassine.boot=PARTUUID=474c5352-02
	[ $n != count-other ] || w=glassine.boot=PARTUUID=11223344-02
	( WORDS=$w; qemu $n $W/$n.img -device virtio-serial-pci -chardev socket,id=rr,path=$W/$n.sock,server=on,wait=off \
		-device virtserialport,chardev=rr,name=glassine.ramread && echo 0 > $W/$n.rc ) &
done
wait
fat() { dd if=$W/$1 of=$2 bs=512 skip=$((B / 512 + $3 + AO / 512)) count=$((AL / 512)) status=none; }
for n in count-first count-second count-other count-bad; do
	[ "$(cat $W/$n.rc 2>/dev/null)" = 0 ] && ok "$n: restarted by itself" || bad "$n: qemu exit (timeout or failure)"
	qtest $n
	if grep -aq 'deploy: every disk read-only again' $W/$n.log && ! grep -aq 'every disk read-only again (FAILED\|still held' $W/$n.log
	then ok "$n: the window closed again"; else bad "$n: the window"; fi
	P=40960; [ $n != count-second ] || P=45056
	S=$((B + P * 512 + AO))
	if cmp -s -n $S $W/$n.img $W/$n.was && cmp -s $W/$n.img $W/$n.was $((S + AL)) $((S + AL))
	then ok "$n: nothing outside that FAT area changed (cmp)"; else bad "$n: something outside the FAT area changed"; fi
	fat $n.img $W/fat.new $P; fat $n.was $W/fat.old $P
	fsck.fat -n $W/fat.new > $W/fsck.log 2>&1 && ok "$n: the file system is clean" || bad "$n: fsck.fat: $(tail -n 2 $W/fsck.log)"
	for s in a b; do for v in old new; do rm -f $W/$v.$s; mcopy -i $W/fat.$v ::glassine/loader.$s $W/$v.$s; done; done
	if [ $n = count-bad ]; then
		grep -aq 'before the restart: .*(exit 1)' $W/$n.log && cmp -s $W/old.a $W/new.a && cmp -s $W/old.b $W/new.b \
			&& ok "$n: said, the slots as they were, restarted all the same" || bad "$n: the record that isn't valid"
	else
		has $n 'before the restart: the start count is 0 (was 3) (exit 0)' "the log says 3 -> 0"
		cmp -s $W/old.b $W/new.b && python3 /src/test/loader-record.py slot $W/old.b $W/new.a \
			&& ok "$n: one new record with unmarked=0 in the slot not in use" || bad "$n: the record"
	fi
done

# --- screen ---------------------------------------------------------------------------
testcpio screen 'RAMENV_TRANSPORT=stream
RAMENV_STREAM=/dev/ramread-stream
RECOVERY_IDLE=60
RECOVERY_SCREEN_STATE=/run/glassine-rscreen.state'
mkdir -p $T/sbin
cp /out/screen-drive $T/lib/qtest/screen-drive
# the waveform is where the Reader's tool puts it
sed 's|/run/glassine/device/waveform.wbf|/run/glassine/device/imx/epdc/epdc.fw|' /src/test/screen/qemu.events > $T/lib/qtest/screen.events
cp $W/prod/sbin/glassine-epdc-panel $T/sbin/glassine-epdc-panel.real
printf '#!/bin/sh\nexec /sbin/glassine-epdc-panel.real --sim /run/panel.pgm "$@"\n' > $T/sbin/glassine-epdc-panel
chmod 755 $T/sbin/glassine-epdc-panel $T/lib/qtest/screen-drive
pack screen
cp $W/pool.img $W/s.img
if qemu screen $W/s.img -device virtio-serial-pci -chardev socket,id=rr,path=$W/rs.sock,server=on,wait=off \
	-device virtserialport,chardev=rr,name=glassine.ramread
then ok "screen: the guest ended by itself"; else bad "screen: qemu exit (timeout or failure)"; fi
qtest screen
has screen 'glassine-epdc-panel: update 0 0 1448 1072 full' "a page drove the whole panel"
has screen 'glassine-epdc-panel: update [0-9 ]* partial' "a rectangle drove part of it"
has screen 'QTEST info screen-drive: the script ended (0 failed)' "screen-drive ran its whole script"
n=$(grep -ac 'glassine-ramread: deploy: .* confirmed (local connection)' $W/screen.log || :)
for a in select rollback reset; do
	has screen "glassine-ramread: deploy: $a [^ ]* \?[0-9a-f]\{8\} confirmed (local connection)" "$a confirmed on the screen"
done
[ "$n" = 3 ] && ok "screen: exactly 3 operations confirmed (cancels, early taps and holds confirmed nothing)" \
	|| bad "screen: $n operations confirmed, 3 expected"
has screen 'glassine-ramread: no request for [0-9]* s: rebooting' "the idle time restarted it"

echo "qemu-recovery-armv7: $fails failed"
[ $fails = 0 ]
