#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Each check is a test followed by `res $? NAME`, on purpose:
# shellcheck disable=SC2319
# The Reader's own checks in scripts/test-reader-qemu.sh, run in the guest before
# scripts/test-first-start-qemu-agent.sh: the panel's waveform (an invented one in the
# emulated eMMC) is where the display driver would ask for it.
set -u
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
say() { echo "QTEST $*" > /dev/console; }
res() { if [ "$1" = 0 ]; then say "ok $2"; else say "FAIL $2"; fi; }
f=/run/glassine/device/imx/epdc/epdc.fw
[ -f $f ] && [ "$(sha256sum < $f | cut -c1-64)" = "$(cat /etc/glassine/qtest-waveform.sha256)" ]
res $? "the waveform from the eMMC's protected area is at $f"
[ "$(stat -c %a $f 2>/dev/null)" = 600 ] && [ "$(stat -c %a /run/glassine/device)" = 700 ]; res $? "mode 0600 under a 0700 directory"
[ "$(cat /sys/module/firmware_class/parameters/path)" = /run/glassine/device ]; res $? "the firmware path is /run/glassine/device"
! grep -q '^mxc_epdc' /proc/modules; res $? "no display driver in the emulator"
# the base's own health check: nothing of it runs without a display, but it must not ask
# for a panel daemon, which the Reader has none of
why=$(sh /etc/glassine/qtest-health 2>&1)
say "info the desktop's health check without a display: $why"
[ -n "$why" ] && ! echo "$why" | grep -qE 'glassine-epdd|panel-link'
res $? "the desktop's health check asks for no panel daemon"
