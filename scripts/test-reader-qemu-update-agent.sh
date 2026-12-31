#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Each check is a test followed by `res $? NAME`, on purpose:
# shellcheck disable=SC2319
# The update in scripts/test-reader-qemu.sh, run in the guest: does nothing until the
# host has put a second base in /home/qtest. Then, one start each:
#   1  an account, a setting and a file are made; the base is received and staged
#   2  the new system runs with all three and is accepted; back to the one before
#   3  the first system runs again with all three
set -u
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
Q=/home/qtest
[ -d $Q ] || exit 0
say() { echo "QTEST $*" > /dev/console; }
res() { if [ "$1" = 0 ]; then say "ok $2"; else say "FAIL $2"; fi; }
st() { glassine-deploy status --porcelain 2>/dev/null | sed -n 2p | tr '\t' '\n' | sed -n "s/^$1=//p"; }
end() { sync; "$1"; sleep 600; }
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
accepted() {
	n=0
	while [ "$(st current)" != "$booted" ] && [ $n -lt 600 ]; do sleep 5; n=$((n + 5)); done
	[ "$(st current)" = "$booted" ]; res $? "$booted accepted"
	settled
}
kept() {
	grep -q '^qtestperson:x:4321:' /etc/passwd && grep -q '^qtestperson:' /etc/shadow; res $? "$1: the account is there"
	[ "$(cat /etc/glassine/system-updates 2>/dev/null)" = off ]; res $? "$1: the setting is there"
	[ "$(cat $Q/note 2>/dev/null)" = "a note" ]; res $? "$1: the person's file is there"
}
booted=$(cat /run/glassine/booted)
new=/usr/share/glassine/qtest-second-base
phase=$(cat $Q/phase 2>/dev/null || echo 1)
say "update agent: phase $phase, booted $booted"
case $phase in
1)
	accepted
	[ ! -e $new ]; res $? "the first base runs"
	run "an account is made" adduser -D -u 4321 qtestperson
	echo off > /etc/glassine/system-updates
	[ -s /etc/glassine/system-updates ]; res $? "a setting is made"
	echo "a note" > $Q/note
	echo "$booted" > $Q/first
	run "the second base is received" glassine-deploy receive $Q/base.btrfs.zst --sha256 "$(cat $Q/sha256)"
	run "a deployment on it is staged" glassine-deploy stage "$(cat $Q/base)" --now --yes
	echo 2 > $Q/phase
	end reboot ;;
2)
	[ "$booted" != "$(cat $Q/first)" ] && [ -e $new ]; res $? "the second base runs"
	kept "after the update"
	accepted
	run "back to the deployment before" glassine-deploy rollback --yes
	echo 3 > $Q/phase
	end reboot ;;
3)
	[ "$booted" = "$(cat $Q/first)" ] && [ ! -e $new ]; res $? "the first deployment runs again"
	kept "after going back"
	accepted
	say "update test done"
	end poweroff ;;
esac
