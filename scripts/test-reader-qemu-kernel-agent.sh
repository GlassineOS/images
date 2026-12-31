#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Each check is a test followed by `res $? NAME`, on purpose:
# shellcheck disable=SC2319
# The kernel part of scripts/test-reader-qemu.sh, run in the guest, on the boots with
# qtest.kernel on the command line: the updater's kernel switch with HANDOFF=bootpart-test.
# The host plays the boot loader and takes each start's kernel from one of the two slots.
# A = the image the installer wrote; B, C, D differ from it in their initramfs, which has
# one more archive with /qtest-mark (and in C an /init that never goes on). $Q/phase says
# what this start does, one value a start (4 is the start after C, which never gets here):
#   1  account, setting, file; B installed (slot 2); reboot-test
#   2  B's trial: accepted, written to slot 1
#   3  B from slot 1; C installed; reboot-test
#   4  C failed, B runs; a normal restart
#   5  still failed, not tried again; D installed; reboot-test
#   6  D's trial, not yet accepted: the host cuts the power
#   7  D failed, B runs
set -u
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
Q=/home/qtest-kernel
SYS=/run/glassine/system
say() { echo "QTEST $*" > /dev/console; }
res() { if [ "$1" = 0 ]; then say "ok $2"; else say "FAIL $2"; fi; }
st() { glassine-deploy status --porcelain 2>/dev/null | sed -n 2p | tr '\t' '\n' | sed -n "s/^$1=//p"; }
bi() { glassine-bootimg status 2>/dev/null | sed -n "s/^$1=//p"; }
img() { sed -n 's/.*glassine\.img=\([0-9a-f]*\).*/\1/p' /proc/cmdline; }
# what the tool and the system said, when something is wrong or a phase ends
tell() {
	tail -n 12 /var/log/glassine-bootimg.log 2>/dev/null | while read -r l; do say "info log: $l"; done
	rc-status --crashed 2>/dev/null | while read -r l; do say "info crashed: $l"; done
}
end() { tell; say "kernel phase $phase done"; sync; "$1"; sleep 600; }
# run NAME CMD...: its output on the console, its exit status as a check
run() {
	name=$1; shift
	"$@" > /tmp/qtest.out 2>&1; rc=$?
	while read -r l; do say "info $l"; done < /tmp/qtest.out
	res $rc "$name"
	[ $rc = 0 ] || end poweroff
}
# the boot-success step accepted the deployment (only an ordinary start has one to do)
accepted() {
	n=0
	while [ "$(st current)" != "$booted" ] && [ $n -lt 600 ]; do sleep 5; n=$((n + 5)); done
	[ "$(st current)" = "$booted" ]; res $? "$booted is accepted"
}
# until_key KEY VALUE: the verdict (glassine-bootimg-promote) comes 120 s after the start.
# It waits on the state file, not on `glassine-bootimg status`: every run of the tool, a
# read-only one too, removes /run/glassine-bootimg.ram on its way out (glassine-kernel.sh,
# gk_main's trap), the copy of the default slot a running accept holds, which then goes
# without a previous image (GlassineOS/boot, seen at 369e28c)
until_key() {
	n=0
	while [ "$(sed -n "s/^$1=//p" $SYS/state/kernel)" != "$2" ] && [ $n -lt 600 ]; do sleep 5; n=$((n + 5)); done
	[ "$(bi "$1")" = "$2" ]
}
kept() {
	[ "$booted" = "$(cat $Q/first)" ]; res $? "$1: the same deployment ($booted)"
	grep -q '^qtestperson:x:4321:' /etc/passwd && grep -q '^qtestperson:' /etc/shadow; res $? "$1: the account is there"
	[ "$(cat /etc/glassine/system-updates 2>/dev/null)" = off ]; res $? "$1: the setting is there"
	[ "$(cat $Q/note 2>/dev/null)" = "a note" ]; res $? "$1: the person's file is there"
}
# runs X: this start's kernel is image X, on an ordinary start
runs() {
	[ "$(img)" = "$(cat "$Q/$1")" ]; res $? "this start runs image $1 ($(img))"
	[ -z "$(cat /run/glassine/kernel-boot)" ]; res $? "an ordinary start, not a trial"
}
# trial X: this start is image X's trial
trial() {
	[ "$(img)" = "$(cat "$Q/$1")" ]; res $? "this start runs the candidate $1 ($(img))"
	[ "$(cat /run/glassine/kernel-boot)" = trial ]; res $? "recognised as the trial"
}
# candidate X: an initramfs like the release's with one more archive (the files of /tmp/mk),
# received into boot/ and installed with the running release
candidate() {
	o=$(cat $Q/ird)
	echo "$1" > /tmp/mk/qtest-mark
	(cd /tmp/mk && find . -mindepth 1 | cpio -o -H newc 2>/dev/null | gzip -9n) > /tmp/extra.gz
	cat "$SYS/boot/initramfs/$o.cpio.gz" /tmp/extra.gz > /tmp/new
	s=$(sha256sum < /tmp/new | cut -c1-64)
	n=${o%@*}@$(printf '%.16s' "$s")
	mv /tmp/new "/tmp/$n.cpio.gz"
	sed "s/^sha256=.*/sha256=$s/" "$SYS/boot/initramfs/$o.manifest" > "/tmp/$n.manifest"
	run "$1: its initramfs is received" glassine-deploy receive "/tmp/$n.cpio.gz" --boot
	run "$1: installed" glassine-bootimg install "$(uname -r)" --initramfs "$n"
	bi candidate_img > "$Q/$1"
	[ -s "$Q/$1" ] && [ "$(cat "$Q/$1")" != "$(img)" ] && [ "$(bi state)" = candidate ]
	res $? "$1: it is the candidate ($(cat "$Q/$1"))"
	say "info candidate $1 $(cat "$Q/$1")"
}
# into the trial: the reboot with the reason the boot loader takes
reboot_test() {
	echo "$1" > $Q/phase; sync
	tell
	say "kernel phase $phase done"
	run "reboot-test" glassine-bootimg reboot-test
	sleep 600
}
# the emulator has no loader of ours: the switch between two partitions, which a boot image
# without the loader uses, is what runs here. The loader's own hand-off is tested where it is
# made (GlassineOS/boot test/bootpart and test/bootarea, GlassineOS/loader)
sed -e 's/^HANDOFF=.*/HANDOFF=bootpart-test/' -e '/^BOOT_PART=/d' -e '/^BOOT_OFFSET=/d' \
	/etc/glassine-bootimg/board.conf > /run/qtest-board.conf
mount --bind /run/qtest-board.conf /etc/glassine-bootimg/board.conf; res $? "the two-partition hand-off is set"
booted=$(cat /run/glassine/booted)
phase=$(cat $Q/phase 2>/dev/null || echo 1)
say "kernel agent: phase $phase, booted $booted, image $(img)"
rm -rf /tmp/mk; mkdir -p /tmp/mk
case $phase in
1)
	mkdir -p $Q
	accepted
	echo "$booted" > $Q/first
	img > $Q/A
	[ "$(bi state)" = none ] && [ -z "$(bi candidate_img)" ]; res $? "no kernel candidate yet"
	ls $SYS/boot/initramfs/*.cpio.gz | sed 's|.*/||; s|\.cpio\.gz$||' > $Q/ird
	run "an account is made" adduser -D -u 4321 qtestperson
	echo off > /etc/glassine/system-updates
	[ -s /etc/glassine/system-updates ]; res $? "a setting is made"
	echo "a note" > $Q/note
	candidate B
	reboot_test 2 ;;
2)
	trial B
	kept "in the trial"
	until_key current_img "$(cat $Q/B)"; res $? "the trial is accepted: image B is the current one"
	[ "$(bi state)" = none ] && [ -z "$(bi candidate_img)$(bi requested)$(bi writing)" ]; res $? "nothing left pending"
	[ "$(bi previous_img)" = "$(cat $Q/A)" ]; res $? "image A is the previous one"
	echo 3 > $Q/phase
	end reboot ;;
3)
	runs B
	kept "after the switch"
	printf '#!/bin/busybox sh\necho "QTEST info this initramfs hangs here"\nwhile :; do /bin/busybox sleep 3600; done\n' > /tmp/mk/init
	chmod 755 /tmp/mk/init
	candidate C
	reboot_test 4 ;;
4)
	runs B
	until_key failed_img "$(cat $Q/C)"; res $? "image C is said to have failed"
	[ "$(bi state)" = failed ] && [ -z "$(bi candidate_img)$(bi requested)" ]; res $? "no candidate and nothing requested"
	grep -q 'failed its trial (no-boot)' /run/glassine-bootimg.notice; res $? "the notice says so: $(cat /run/glassine-bootimg.notice 2>/dev/null)"
	[ "$(bi current_img)" = "$(cat $Q/B)" ]; res $? "image B stays the current one"
	kept "after the failed trial"
	echo 5 > $Q/phase
	end reboot ;;
5)
	runs B
	sleep 30
	[ "$(bi state)" = failed ] && [ "$(bi failed_img)" = "$(cat $Q/C)" ] && [ -z "$(bi candidate_img)$(bi requested)" ]
	res $? "a restart later: still failed, not tried again"
	candidate D
	reboot_test 6 ;;
6)
	trial D
	kept "in the second trial"
	[ "$(bi state)" = trial ] && [ "$(bi current_img)" = "$(cat $Q/B)" ]; res $? "not accepted yet: image B is still the current one"
	echo 7 > $Q/phase; sync
	tell
	say "kernel phase $phase done: cut the power now"
	sleep 600 ;;
7)
	runs B
	until_key failed_img "$(cat $Q/D)"; res $? "the trial cut by the power loss counts as failed"
	[ "$(bi state)" = failed ] && [ -z "$(bi candidate_img)$(bi requested)" ] && [ "$(bi current_img)" = "$(cat $Q/B)" ]
	res $? "no candidate, image B stays the current one"
	kept "after the power loss"
	say "kernel test done"
	end poweroff ;;
esac
