#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Each check is a test followed by `res $? NAME`, on purpose:
# shellcheck disable=SC2319
# The hibernate part of scripts/test-reader-qemu.sh, run in the guest, on the boots with
# qtest.hibernate on the command line. What a hibernate keeps is in this process's memory:
# `glassine-hibernate now` returns in the session that ran it, in the next QEMU. What a
# start that boots afresh does next is in $Q/phase:
#   (none)     hibernate, resume, hibernate again, resume, a normal restart
#   restarted  a fresh session; hibernate (the next start has glassine.noresume)
#   noresume   the image was cancelled; a second deployment, restart into it
#   switched   in the second deployment; hibernate (the host then selects the first)
#   changed    the image was cancelled; hibernate (the host cuts the power mid-write)
#   cut        boots as usual
set -u
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
Q=/home/qtest-hib
UD=/run/glassine/userdata
S=$UD/media/glassine/swap
say() { echo "QTEST $*" > /dev/console; }
res() { if [ "$1" = 0 ]; then say "ok $2"; else say "FAIL $2"; fi; }
st() { glassine-deploy status --porcelain 2>/dev/null | sed -n 2p | tr '\t' '\n' | sed -n "s/^$1=//p"; }
end() { sync; "$1"; sleep 600; }
boot_id() { cat /proc/sys/kernel/random/boot_id; }
# run NAME CMD...: its output on the console, its exit status as a check
run() {
	name=$1; shift
	"$@" > /tmp/qtest.out 2>&1; rc=$?
	while read -r l; do say "info $l"; done < /tmp/qtest.out
	res $rc "$name"
	[ $rc = 0 ] || end poweroff
}
# settled: the start check has ended. It holds the state lock while it writes, or looks for,
# the loader's healthy mark, and a command of this test in that moment is refused as busy
settled() {
	n=0
	while { [ ! -e /run/glassine/healthy ] || pgrep -f /glassine-deploy-accept > /dev/null; } && [ $n -lt 300 ]; do
		sleep 1; n=$((n + 1))
	done
	[ $n -lt 300 ]; res $? "the start check has ended"
}
# the deployment accepted and the swap file made (both happen by themselves)
ready() {
	n=0
	until [ "$(st current)" = "$booted" ] && glassine-hibernate check > /tmp/qtest.check 2>&1; do
		sleep 5; n=$((n + 5))
		[ $n -lt 900 ] || break
	done
	[ "$(st current)" = "$booted" ]; res $? "$booted is accepted"
	settled
	run "glassine-hibernate check: ready" glassine-hibernate check
}
# files: what was written and synced before the first hibernate, and the marker's log
files() {
	[ "$(sha256sum < $Q/data | cut -c1-64)" = "$(cat $Q/data.sha256)" ]; res $? "$1: the person's file is intact"
	awk '$1 != NR { bad = 1 } END { exit bad || NR < 2 }' $Q/marker.log
	res $? "$1: the marker's log has no gap ($(wc -l < $Q/marker.log) lines)"
}
marker() {
	rm -f /run/qtest-marker
	setsid python3 /usr/local/sbin/qtest-marker.py $Q < /dev/null > /dev/console 2>&1 &
	n=0
	until [ -s /run/qtest-marker ]; do
		sleep 1; n=$((n + 1))
		[ $n -lt 300 ] || { say "FAIL the marker process started"; end poweroff; }
	done
	sleep 3
}
# the marker's words: pid, count, the deleted file, hashes asked for, memory
state() { cat /run/qtest-marker; }
# the block the image goes to, and its signature as the eMMC has it
signature() {
	dd if="$(awk -v m=$UD '$2 == m { print $1 }' /proc/mounts)" bs=4096 skip="$1" count=1 iflag=direct 2>/dev/null |
		dd bs=1 skip=4086 count=10 2>/dev/null | tr -d '\000'
}
# hibernate NAME: returns in the resumed session
hibernate() {
	id=$(boot_id) up=$(cut -d. -f1 /proc/uptime)
	sync
	block=$(glassine-hibernate check 2>/dev/null | sed -n 's/.*swap block \([0-9]*\) .*/\1/p')
	# shellcheck disable=SC2046  # the marker's words
	set -- "$1" $(state)
	pid=$2 count=$3 asked=$5
	say "info $1: hibernating at uptime $up s, marker count $count; $(tr '\n' ' ' < /proc/meminfo | sed 's/.*\(MemAvailable: *[0-9]* kB\).*/\1/'), swap: $(sed 1d /proc/swaps | awk '{ print $1 " " $4 " KiB used" }' | tr '\n' ' ')"
	glassine-hibernate now > /dev/console 2>&1
	rc=$?
	res $rc "$1: glassine-hibernate now returned after the resume"
	[ $rc = 0 ] || end poweroff
	[ "$(boot_id)" = "$id" ]; res $? "$1: the same boot id"
	sleep 3
	kill -USR1 "$pid" 2>/dev/null; res $? "$1: the marker process is alive"
	n=0
	# shellcheck disable=SC2046
	until set -- "$1" $(state) && [ "$5" -gt "$asked" ]; do
		sleep 1; n=$((n + 1))
		[ $n -lt 120 ] || break
	done
	[ "$2" = "$pid" ] && [ "$3" -gt "$count" ]; res $? "$1: its counter went on ($count, now $3)"
	[ "$4" = ok ]; res $? "$1: it still reads its deleted file"
	[ "$6" = ok ]; res $? "$1: its 96 MiB of memory are unchanged"
	files "$1"
	[ ! -e $S/hibernate.guard ]; res $? "$1: the guard is gone"
	! grep -q /swap/hibernate /proc/swaps; res $? "$1: the swap file is off again"
	[ "$(signature "$block")" = SWAPSPACE2 ]; res $? "$1: the swap file carries the swap signature again"
}
# cancelled NAME: a fresh boot after a hibernate
cancelled() {
	[ "$(boot_id)" != "$(cat $Q/boot-id)" ]; res $? "$1: a fresh boot, not the hibernated session"
	! pgrep -f qtest-marker.py > /dev/null; res $? "$1: the hibernated session's processes are not there"
	files "$1"
	[ ! -e $S/hibernate.guard ]; res $? "$1: the guard is gone"
	[ "$(signature "$(glassine-hibernate check 2>/dev/null | sed -n 's/.*swap block \([0-9]*\) .*/\1/p')")" = SWAPSPACE2 ]
	res $? "$1: the swap file carries the swap signature"
}
# to_disk PHASE: hibernate where no resume is meant to follow
to_disk() {
	echo "$1" > $Q/phase; boot_id > $Q/boot-id; sync
	marker
	say "info hibernating; the next start boots afresh"
	glassine-hibernate now > /dev/console 2>&1
	say "FAIL glassine-hibernate now returned where the next start boots afresh (exit $?)"
	end poweroff
}

# the kernel's hibernate messages (sizes, times) stay on the console
dmesg -n 7
booted=$(cat /run/glassine/booted)
phase=$(cat $Q/phase 2>/dev/null || echo first)
say "hibernate agent: phase $phase, booted $booted"
case $phase in
first)
	mkdir -p $Q
	head -c 4194304 /dev/urandom > $Q/data
	sha256sum < $Q/data | cut -c1-64 > $Q/data.sha256
	echo "$booted" > $Q/first
	# what this device's configuration and packages have to bring
	. /etc/glassine/deploy.conf
	[ "${HIBERNATE_SIZE_MB:-}" != 0 ] && [ "${HIBERNATE_PICTURE:-yes}" = yes ]
	res $? "deploy.conf: hibernation on, with the session's picture"
	rc-update show default | grep -q glassine-hibernate-setup; res $? "glassine-hibernate-setup is in the default runlevel"
	for t in debugfs dumpe2fs filefrag mkswap; do
		command -v $t > /dev/null; res $? "the system has $t"
	done
	ready
	half=$((($(sed -n 's/^MemTotal: *\([0-9]*\) kB/\1/p' /proc/meminfo) + 2047) / 2048))
	[ "$(stat -c %s $S/hibernate)" = $((half * 1048576)) ]; res $? "the swap file has half the RAM ($half MiB)"
	! filefrag -v $S/hibernate | grep -q unwritten; res $? "every block of the swap file is written"
	say "info userdata: $(df -kP $UD | awk 'NR == 2 { print int($2 / 1024) " MiB, " int($4 / 1024) " MiB free with the swap file" }')"
	marker
	hibernate "first resume"
	hibernate "second hibernate of the session"
	echo restarted > $Q/phase; boot_id > $Q/boot-id
	say "info a normal restart"
	end reboot ;;
restarted)
	ready
	cancelled "after a normal restart"
	to_disk noresume ;;
noresume)
	grep -qw glassine.noresume /proc/cmdline; res $? "this start has glassine.noresume"
	dmesg | grep -q 'hibernated session not resumed: no resume on this boot (noresume); invalidating it'
	res $? "glassine.noresume: the initramfs cancelled the image and said why"
	[ "$booted" = "$(cat $Q/first)" ]; res $? "glassine.noresume: the same deployment boots"
	ready
	cancelled "glassine.noresume"
	echo switched > $Q/phase
	run "a second deployment is made and selected" glassine-deploy reset --now --yes
	end reboot ;;
switched)
	[ "$booted" != "$(cat $Q/first)" ]; res $? "the second deployment runs"
	ready
	to_disk changed ;;
changed)
	[ "$booted" = "$(cat $Q/first)" ]; res $? "the deployment selected meanwhile runs ($booted)"
	dmesg | grep -q "hibernated session not resumed: state/ boots $booted, the session ran .*; invalidating it"
	res $? "changed deployment: the initramfs cancelled the image and said why"
	ready
	cancelled "changed deployment"
	to_disk cut ;;
cut)
	! dmesg | grep -q 'hibernated session\|resuming the hibernated'
	res $? "after the power cut: no image to resume or cancel"
	ready
	cancelled "after the power cut"
	run "after the power cut: userdata is writable" sh -c "echo x > $Q/written && sync && [ -s $Q/written ]"
	say "hibernate test done"
	end poweroff ;;
esac
