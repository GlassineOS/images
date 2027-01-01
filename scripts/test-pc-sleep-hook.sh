#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# The PC's sleep hook (stages/device-uefi-pc/rootfs/usr/lib/glassine-pc-sleep) on a
# stand-in for the driver's directory: what it writes to unbind and bind.
set -eu
cd "$(dirname "$0")/.."
H=$PWD/stages/device-uefi-pc/rootfs/usr/lib/glassine-pc-sleep
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export GLASSINE_HID_DRIVER="$T/drv" GLASSINE_RUN="$T/run"
COVER=0003:045E:09B5.0011 OTHER=0018:04F3:2A1C.0005
new() { rm -rf "$T/drv" "$T/run"; mkdir -p "$T/drv" "$T/run"; : > "$T/drv/bind"; : > "$T/drv/unbind"; }
ok() { n=$1; shift; if "$@"; then echo "ok: $n"; else echo "FAILED: $n"; exit 1; fi; }
new; mkdir "$T/drv/$COVER" "$T/drv/$OTHER"
sh "$H" sleep; ok "only the cover's touchpad is taken off" [ "$(cat "$T/drv/unbind")" = "$COVER" ]
rmdir "$T/drv/$COVER"; sh "$H" wake
ok "and comes back" [ "$(cat "$T/drv/bind")" = "$COVER" ]
ok "nothing is kept" [ ! -e "$T/run/glassine-pc-sleep.off" ]
new; sh "$H" hibernate; sh "$H" wake
ok "without a cover nothing is written" [ -z "$(cat "$T/drv/bind" "$T/drv/unbind")" ]
new; mkdir "$T/drv/$COVER"; sh "$H" hibernate; sh "$H" wake
ok "one that has its driver is left alone" [ -z "$(cat "$T/drv/bind")" ]
