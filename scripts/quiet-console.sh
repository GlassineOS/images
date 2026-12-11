#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# What a PC's base changes in the base's init configuration so a start shows no text
# (device-uefi-pc stage; the Dockerfile runs it, scripts/test-quiet-console.sh tests it):
#   - /etc/inittab (alpine-baselayout-data's, a protected file, so not a stage rootfs/
#     file): OpenRC's four lines go through /usr/lib/glassine-rc (silent on a quiet
#     command line), and the first console gets no getty (the desktop's screen). The
#     other lines stay as they are, including a restart action a package added.
#   - /etc/rc.conf (openrc's): rc_logger="YES", so a silent run is still in /var/log/rc.log.
#   quiet-console.sh [INITTAB [RC_CONF]]
# Fails, changing nothing it can't finish, when a line isn't where alpine-baselayout and
# openrc keep it.
set -eu
I=${1:-/etc/inittab}
R=${2:-/etc/rc.conf}
sed -i -e '/^tty1::respawn:/d' \
	-e 's|^::sysinit:/sbin/openrc |::sysinit:/usr/lib/glassine-rc |' \
	-e 's|^::wait:/sbin/openrc |::wait:/usr/lib/glassine-rc |' \
	-e 's|^::shutdown:/sbin/openrc |::shutdown:/usr/lib/glassine-rc |' "$I"
[ "$(grep -c '^::[a-z]*:/usr/lib/glassine-rc ' "$I")" = 4 ] \
	&& ! grep -q '^tty1::' "$I" && ! grep -q '/sbin/openrc' "$I" \
	|| { echo "quiet-console.sh: $I: not the inittab alpine-baselayout ships" >&2; exit 1; }
sed -i 's/^#rc_logger="NO"$/rc_logger="YES"/' "$R"
grep -qx 'rc_logger="YES"' "$R" || { echo "quiet-console.sh: $R: no rc_logger line" >&2; exit 1; }
