#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Host test of a PC's silent start (scripts/quiet-console.sh and
# stages/device-uefi-pc/rootfs/usr/lib/glassine-rc), in an Alpine container with the real
# alpine-baselayout-data inittab and openrc rc.conf:
#   - the inittab: OpenRC's four lines go through glassine-rc, tty1 has no getty, the
#     other lines are unchanged (tty2 to tty6, the restart action a package adds), a
#     second run changes nothing, a foreign inittab is refused, rc_logger is YES;
#   - glassine-rc with a stand-in for /sbin/openrc and a made-up /proc/cmdline: nothing on
#     the console for `quiet`; the output for no `quiet` and for `quiet console=ttyS0`;
#     the arguments reach openrc in every case.
#   scripts/test-quiet-console.sh     exit 0 = all checks pass
set -eu
P=$(cd "$(dirname "$0")/.." && pwd)
docker run --rm --privileged -v "$P":/p:ro alpine:3.24 sh -euc '
apk add -q --no-cache openrc >/dev/null
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
cp /etc/inittab /tmp/inittab; cp /etc/rc.conf /tmp/rc.conf
echo "::restart:/usr/lib/glassine-boot/soft-start" >> /tmp/inittab
sh /p/scripts/quiet-console.sh /tmp/inittab /tmp/rc.conf
check "sysinit line through glassine-rc" "grep -qx \"::sysinit:/usr/lib/glassine-rc sysinit\" /tmp/inittab"
check "boot line through glassine-rc" "grep -qx \"::sysinit:/usr/lib/glassine-rc boot\" /tmp/inittab"
check "default line through glassine-rc" "grep -qx \"::wait:/usr/lib/glassine-rc default\" /tmp/inittab"
check "shutdown line through glassine-rc" "grep -qx \"::shutdown:/usr/lib/glassine-rc shutdown\" /tmp/inittab"
check "no bare /sbin/openrc left" "! grep -q /sbin/openrc /tmp/inittab"
check "no getty on tty1" "! grep -q \"^tty1:\" /tmp/inittab"
check "tty2..tty6 keep their getty" "[ \$(grep -c \"^tty[2-6]::respawn:/sbin/getty 38400 tty[2-6]\$\" /tmp/inittab) = 5 ]"
check "the restart action stays" "grep -qx \"::restart:/usr/lib/glassine-boot/soft-start\" /tmp/inittab"
check "ctrlaltdel stays" "grep -q \"^::ctrlaltdel:\" /tmp/inittab"
check "rc_logger=YES" "grep -qx \"rc_logger=\\\"YES\\\"\" /tmp/rc.conf"
cp /tmp/inittab /tmp/inittab.1; cp /tmp/rc.conf /tmp/rc.conf.1
sh /p/scripts/quiet-console.sh /tmp/inittab /tmp/rc.conf
check "a second run changes nothing" "cmp -s /tmp/inittab /tmp/inittab.1 && cmp -s /tmp/rc.conf /tmp/rc.conf.1"
printf "::sysinit:/bin/true\ntty1::respawn:/sbin/getty 38400 tty1\n" > /tmp/foreign
check "an inittab that is not alpine-baselayout is refused" "! sh /p/scripts/quiet-console.sh /tmp/foreign /tmp/rc.conf 2>/dev/null"

# glassine-rc, with an openrc that says what it is and was given
install -m 755 /p/stages/device-uefi-pc/rootfs/usr/lib/glassine-rc /usr/lib/glassine-rc
mv /sbin/openrc /sbin/openrc.real
printf "#!/bin/sh\necho \"openrc says: \$*\"\necho \"openrc error\" >&2\n" > /sbin/openrc; chmod 755 /sbin/openrc
run() { printf "%s\n" "$1" > /tmp/cmdline; mount --bind /tmp/cmdline /proc/cmdline; /usr/lib/glassine-rc default 2>&1; umount /proc/cmdline; }
o=$(run "panic=10 quiet loglevel=1 vt.global_cursor_default=0 glassine.img=abc")
check "quiet: nothing on the console" "[ -z \"\$o\" ]"
o=$(run "panic=10 loglevel=7")
check "no quiet: the output, with its argument" "[ \"\$o\" = \"openrc says: default
openrc error\" ]"
o=$(run "panic=10 quiet console=ttyS0 loglevel=7")
check "quiet and console=: the output" "[ \"\$o\" = \"openrc says: default
openrc error\" ]"
o=$(run "quiet loglevel=3 myconsole=1 noquiet")
check "console= and quiet are whole words (myconsole=, noquiet): quiet holds" "[ -z \"\$o\" ]"
mv /sbin/openrc.real /sbin/openrc
[ $fails = 0 ] || { echo "$fails check(s) failed"; exit 1; }
echo "all checks pass"
'
