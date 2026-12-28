#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# The e-reader memory system's wait for the battery's gauge (ramenv/reader-init), with a
# made-up /sys/class/power_supply: what the init's own functions do, no emulator.
set -eu
cd "$(dirname "$0")/.."
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
bad=0
ok() { if [ "$1" = "$2" ]; then echo "ok $3"; else echo "FAIL $3: found '$1', expected '$2'"; bad=1; fi; }

sed -n '/^gauge_zero() {/,/^}/p; /^gauge_wait() {/,/^}/p' ramenv/reader-init > "$W/functions"
[ "$(grep -c '^gauge_[a-z]*() {' "$W/functions")" = 2 ] || { echo "FAIL the init's functions aren't there"; exit 1; }
SUPPLIES=$W/supplies RAMENV_GAUGE_WAIT=30 said=''
mkdir -p "$SUPPLIES"/usb "$SUPPLIES"/battery
echo USB > "$SUPPLIES/usb/type"; echo Battery > "$SUPPLIES/battery/type"
. "$W/functions"
log() { said=$*; }
slept=0 ready=999
sleep() { slept=$((slept + 1)); [ $slept -lt $ready ] || echo 97 > "$SUPPLIES/battery/capacity"; }
run() { said='' slept=0 ready=$1; gauge_wait; }

echo 80 > "$SUPPLIES/battery/capacity"; run 999
ok "$slept,$said" "0," "a level that is there: no wait"
echo 0 > "$SUPPLIES/battery/capacity"; run 4
ok "$slept,$(cat "$SUPPLIES/battery/capacity")" "4,97" "a gauge that starts late: waits until it has a level"
ok "$said" "waited 4 s for the battery's gauge" "the wait is said in the log"
echo 0 > "$SUPPLIES/battery/capacity"; run 999
ok "$slept,$(cat "$SUPPLIES/battery/capacity")" "30,0" "an empty battery: goes on after 30 s, still 0"
rm "$SUPPLIES/battery/capacity"; run 999
ok "$slept" 0 "a level that can't be read: no wait"
rm -r "$SUPPLIES/battery"; run 999
ok "$slept" 0 "no battery: no wait"
exit $bad
