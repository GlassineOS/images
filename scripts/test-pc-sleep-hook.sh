#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# The PC's sleep hook (stages/device-uefi-pc/rootfs/usr/lib/glassine-pc-sleep) on a
# stand-in for the drivers' directories: what it writes to unbind and bind.
set -eu
cd "$(dirname "$0")/.."
H=$PWD/stages/device-uefi-pc/rootfs/usr/lib/glassine-pc-sleep
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export GLASSINE_HID_DRIVER="$T/drv" GLASSINE_MMC_DRIVER="$T/mmc" GLASSINE_RUN="$T/run"
READER=rtsx_pci_sdmmc.0
COVER=0003:045E:09B5.0011 OTHER=0018:04F3:2A1C.0005
new() {
	rm -rf "$T/drv" "$T/mmc" "$T/run"; mkdir -p "$T/drv" "$T/mmc" "$T/run"
	for f in drv/bind drv/unbind mmc/bind mmc/unbind; do : > "$T/$f"; done
}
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
new; mkdir -p "$T/mmc/$READER/mmc_host/mmc0"; mkdir "$T/drv/$COVER"; sh "$H" sleep
ok "an empty card reader is taken off" [ "$(cat "$T/mmc/unbind")" = "$READER" ]
rm -r "$T/mmc/$READER" "$T/drv/$COVER"; sh "$H" wake
ok "and comes back" [ "$(cat "$T/mmc/bind")" = "$READER" ]
ok "the touchpad to its own driver" [ "$(cat "$T/drv/bind")" = "$COVER" ]
new; mkdir -p "$T/mmc/$READER/mmc_host/mmc0/mmc0:aaaa"; sh "$H" sleep
ok "one with a card in it is left alone" [ -z "$(cat "$T/mmc/unbind")" ]
