#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# The validation stage: what a base must not carry. Reads only.
set -eu
fail=0
no() { echo "validation: $*" >&2; fail=1; }
# plain names only, so live upgrades and package replay work
grep -q '[<>=~]' /etc/apk/world && no "pinned versions in /etc/apk/world: $(grep '[<>=~]' /etc/apk/world | tr '\n' ' ')"
# the package cache is a build cache mount, never part of the tree
[ -z "$(find /var/cache/apk -mindepth 1 -print -quit 2>/dev/null)" ] || no "package cache in the tree"
# each installation makes its own machine ID (GlassineOS/hub#19)
[ ! -s /etc/machine-id ] || no "/etc/machine-id is filled in"
[ ! -e /var/log/apk.log ] || no "apk's build log in the tree"
# no cache or log the build regenerates on every run (FR-021): the system builds its
# font cache at boot (glassine-font-cache)
[ -z "$(find /var/cache/fontconfig /root/.cache/fontconfig -mindepth 1 -print 2>/dev/null | head -n 1)" ] \
	|| no "a font cache in the tree"
# no build day in account rows: a locked password (! or *) has an empty date of last change
d=$(awk -F: '$2 ~ /^[!*]/ && $3 != "" { print $1 }' /etc/shadow 2>/dev/null | tr '\n' ' ')
[ -z "$d" ] || no "locked accounts with a date of last change in /etc/shadow (the build day): $d"
# the package database matches the tree: every file a package installed is there,
# unchanged. apk-tools' own /sbin/apk: the apk on PATH is glassine-deploy's wrapper.
# --system leaves out protected paths (/etc), whose configuration a stage may change.
a=$(/sbin/apk audit --system 2>&1) || no "apk audit failed: $a"
[ -z "$a" ] || no "files that differ from the package database: $(echo "$a" | tr '\n' ' ')"
# and installing the world again changes nothing (from the installed packages alone, no
# index: the tree must satisfy its world on its own)
rc=0; a=$(/sbin/apk add --simulate --no-network --no-progress 2>&1) || rc=$?
o=$(echo "$a" | grep -v -e '^WARNING: opening from cache ' -e '^OK: ' || :)
[ $rc = 0 ] && [ -z "$o" ] || no "installing the world again would change the tree (exit $rc): $(echo "$o" | tr '\n' ' ')"
# the board keys the system reads: never a command line with the developer mode (boot's
# rule for a board's constant command line; a developer boot image adds it for one build)
b=/etc/glassine-bootimg/board.conf
[ ! -e "$b" ] || ! grep '^[[:space:]]*CMDLINE=' "$b" | grep -q 'glassine\.devmode' \
	|| no "$b: CMDLINE carries glassine.devmode"
# a loader record in the raw form (BOOT_FORM=raw): the tools that write it are in the
# tree (glassine-deploy 0.7.2 and later: glassine-boot-raw came with the raw form)
if [ -r "$b" ] && [ "$( (. "$b" >/dev/null 2>&1; printf %s "${BOOT_FORM:-}") )" = raw ]; then
	[ -x /usr/sbin/glassine-boot-raw ] \
		|| no "$b: BOOT_FORM=raw, but the tree has no raw-form writer (glassine-deploy 0.7.2 or later)"
	# and the loader the board's boot loader starts, with the tool that installs it after a
	# healthy mark (glassine-deploy 0.7.3 and later; a board's loader package)
	[ -x /usr/sbin/glassine-loader-update ] \
		|| no "$b: BOOT_FORM=raw, but the tree has no loader update (glassine-deploy 0.7.3 or later)"
	[ -s /usr/share/glassine/loader/loader.efi ] \
		|| no "$b: BOOT_FORM=raw, but the tree carries no loader (/usr/share/glassine/loader/loader.efi)"
fi
# dbus starts system services through a helper that is setuid root for its own group:
# with another group the bus can't start them (the glassine-base stage, Dockerfile)
h=/usr/libexec/dbus-daemon-launch-helper
[ ! -e "$h" ] || [ "$(stat -c %G "$h")" = messagebus ] || no "$h: group $(stat -c %G "$h"), not messagebus"
# kernel modules and firmware updates come with the kernel, outside the base
for d in /lib/modules /lib/firmware/updates; do
	[ -z "$(ls -A "$d" 2>/dev/null)" ] || no "$d isn't empty"
done
# the deployment's / stays a read-only bind (GlassineOS/boot's docs/boot.md,
# "Deployments layout"): fstab lists / with both bind and ro
awk '!/^[ \t]*#/ && $2 == "/" { n = split($4, o, ","); b = r = 0
	for (i = 1; i <= n; i++) { if (o[i] == "bind") b = 1; if (o[i] == "ro") r = 1 }
	if (b && r) f = 1 } END { exit !f }' /etc/fstab 2>/dev/null \
	|| no "/etc/fstab doesn't list / with bind,ro"
# a writable /tmp in a read-only root: a tmpfs
awk '!/^[ \t]*#/ && $2 == "/tmp" && $3 == "tmpfs" { f = 1 } END { exit !f }' /etc/fstab 2>/dev/null \
	|| no "/etc/fstab doesn't mount a tmpfs on /tmp"
# what glassine-deploy receive needs to take in a base
for c in btrfs zstd; do
	command -v $c >/dev/null || no "$c isn't installed"
done
# nothing only a device may supply: waveforms, signed firmware, any firmware
# (scripts/device-files.c, bind-mounted by the Dockerfile; checks by contents)
if [ -x /run/device-files ]; then
	rc=0; /run/device-files / >&2 || rc=$?
	case $rc in
	0) ;;
	1) no "files only a device may supply (listed above)" ;;
	*) no "the device-file check couldn't read the whole tree (exit $rc, listed above)" ;;
	esac
else
	no "the device-file check is missing"
fi
# a device manager scans the hardware at sysinit (coldplug), so drivers built as modules
# load by their device's modalias
for s in udev udev-trigger; do
	[ -e /etc/runlevels/sysinit/$s ] || no "the device manager isn't enabled: no $s in sysinit"
done
# what a deployment needs to come up and go down: the machine ID before dbus (the base's
# is empty, and dbus refuses to start on an empty one), the first start (on the first
# boot of an installed system it grows the pool, formats userdata and selects the first
# deployment; without the install marker it does nothing), dbus, the accept step after a
# healthy boot, and a shutdown that stops everything, runs the switch, then leaves the
# file systems read-only (glassine-mount-ro: userdata and the system partition, which
# the root's overlay keeps alive past mount-ro); developer mode, which does nothing
# without glassine.devmode=usb on the command line; the reboot with a reason, last in
# the shutdown (glassine-reboot-clean leaves the reason for it)
for s in boot/bootmisc boot/machine-id boot/glassine-first-start default/dbus \
	default/glassine-deploy-accept default/glassine-devmode shutdown/killprocs \
	shutdown/glassine-switch shutdown/mount-ro shutdown/glassine-mount-ro \
	shutdown/glassine-reboot-reason; do
	[ -e /etc/runlevels/$s ] || no "a service a deployment needs isn't enabled: ${s#*/} in ${s%/*}"
done
# no SSH server of its own: developer mode starts one, only with glassine.devmode=usb
for l in /etc/runlevels/*/sshd; do
	[ ! -e "$l" ] || no "the distribution's SSH server is enabled: $l"
done
# a clock provider at boot: syslog needs one
c=0
for s in hwclock swclock osclock; do [ ! -e /etc/runlevels/boot/$s ] || c=1; done
[ $c = 1 ] || no "no clock provider (hwclock, swclock or osclock) in boot"
# network time: a PC's firmware clock can be years off and TLS then fails. Every device
# either runs ntpd in the default runlevel or ships glassine-clock (the Note Air's read-only
# RTC: NTP on every new connection, an offset saved at shutdown)
[ -e /etc/runlevels/default/ntpd ] || [ -x /usr/sbin/glassine-clock ] \
	|| no "no network time: neither ntpd in the default runlevel nor glassine-clock"
# every enabled service has its script
for l in /etc/runlevels/*/*; do
	[ -e "$l" ] || [ ! -L "$l" ] || no "enabled service without a script: $l -> $(readlink "$l")"
done
# every enabled service's account exists (OpenRC's command_user, USER[:GROUP])
for l in /etc/runlevels/*/*; do
	[ -e "$l" ] || continue
	u=$(sed -n 's/^[[:space:]]*command_user="\{0,1\}\([^":]*\).*/\1/p' "$l" | head -n 1)
	[ -z "$u" ] || case $u in *'$'*) ;; *) grep -q "^$u:" /etc/passwd || no "enabled service runs as an account that doesn't exist: ${l##*/} ($u)" ;; esac
done
# the first-run setup's account (the desktop stage makes it): where the session can run the
# setup, the locked system account it runs as exists, the same on every device
if [ -x /usr/sbin/glassine-session ] && [ -x /usr/bin/glassine-setup ]; then
	u=$(awk -F: '$1 == "glassine-setup" { print $3 ":" $6 ":" $7 }' /etc/passwd)
	[ -n "$u" ] || no "no glassine-setup account, the first-run setup cannot run"
	[ -z "$u" ] || [ "${u%%:*}" -lt 1000 ] || no "glassine-setup is not a system account (uid ${u%%:*})"
	[ -z "$u" ] || [ "${u#*:}" = "/var/lib/glassine/setup-home:/bin/sh" ] || no "glassine-setup: home and shell are ${u#*:}"
	[ -z "$u" ] || grep -q '^glassine-setup:[!*]' /etc/shadow || no "glassine-setup is not locked"
fi
# a switch carries what this list names (GlassineOS/boot docs/deployments.md)
[ -s /usr/share/glassine/migrate.list ] || no "no migrate list (/usr/share/glassine/migrate.list)"
# system updates (GlassineOS/boot spec 014): the target the base is built for, one line, and
# at least one public channel key (named <keyid>.pub, minisign's)
[ "$(wc -l 2>/dev/null < /usr/share/glassine/target)" = 1 ] && grep -Eq '^[a-z0-9][a-z0-9-]*$' /usr/share/glassine/target \
	|| no "/usr/share/glassine/target is not one line naming a target"
ls /usr/share/glassine/keys/channel/*.pub >/dev/null 2>&1 || no "no channel key (/usr/share/glassine/keys/channel/*.pub)"
# the device's partitions agree: glassine-deploy's system and data partitions
# (deploy.conf), when it names them by partition label, are the ones the initramfs
# mounts (board.conf)
b=/etc/glassine-bootimg/board.conf d=/etc/glassine/deploy.conf
if [ -r "$b" ] && [ -r "$d" ]; then
	for pair in SYSTEM_DEV:ROOT_PART USERDATA_DEV:USERDATA_PART; do
		dk=${pair%:*} bk=${pair#*:}
		bv=$( (. "$b" >/dev/null 2>&1; eval "printf %s \"\${$bk:-}\"") )
		dv=$( (. "$d" >/dev/null 2>&1; eval "printf %s \"\${$dk:-}\"") )
		case $dv in /dev/disk/by-partlabel/*)
			[ -z "$bv" ] || [ "${dv#/dev/disk/by-partlabel/}" = "$bv" ] \
				|| no "$d: $dk=$dv, but $b has $bk=$bv" ;;
		esac
	done
fi
# the device's own expectations (stages/device-<name>/expect, mounted by the validation
# stage when the device has one): FILE KEY=VALUE, FILE read as its programs read it
e=/run/device-stage/expect
if [ -r "$e" ]; then
	while read -r f kv; do
		case $f in ''|'#'*) continue ;; esac
		k=${kv%%=*} want=${kv#*=}
		case $kv in [A-Za-z_]*=*) ;; *) no "$e: not FILE KEY=VALUE: $f $kv"; continue ;; esac
		case $k in *[!A-Za-z0-9_]*) no "$e: $k is not a variable name"; continue ;; esac
		[ -r "$f" ] || { no "$f is missing ($e wants $k=$want)"; continue; }
		got=$( (. "$f" >/dev/null 2>&1; eval "printf %s \"\${$k:-}\"") )
		[ "$got" = "$want" ] || no "$f: $k is '$got', the device wants '$want' ($e)"
	done < "$e"
fi
# a display the kernel drives carries no panel daemon, not even as a dependency of
# something (spec 005 FR-002)
if [ "$( (. /etc/glassine/display.conf >/dev/null 2>&1; printf %s "${kind:-}") )" = drm ]; then
	grep -qx 'P:glassine-epdd.*' /lib/apk/db/installed 2>/dev/null \
		&& no "/etc/glassine/display.conf says kind=drm, but a panel daemon (glassine-epdd*) is installed"
fi
exit $fail
