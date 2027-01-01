#!/bin/sh
# The PC's power button hook for acpid (stages/device-uefi-pc/rootfs/etc/acpi, named in acpid.conf): who
# has the button. pidof and poweroff are stand-ins; nothing of the machine is used.
set -eu
cd "$(dirname "$0")/.."
H=$PWD/stages/device-uefi-pc/rootfs/etc/acpi/glassine-power-key
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir "$T/bin"; n=0
printf '#!/bin/sh\necho off >> "%s/off"\n' "$T" > "$T/bin/poweroff"
printf '#!/bin/sh\n[ "$1" = glassine-powerd ] && [ -e "%s/runs" ]\n' "$T" > "$T/bin/pidof"
chmod +x "$T/bin/poweroff" "$T/bin/pidof"
supply() { mkdir -p "$T/ps/$1"; echo "$2" > "$T/ps/$1/type"; [ -z "${3:-}" ] || echo "$3" > "$T/ps/$1/scope"; }
check() {           # check WHAT off|on
	rm -f "$T/off"
	PATH="$T/bin:$PATH" GLASSINE_POWER_SUPPLY="$T/ps" sh "$H"
	if [ -e "$T/off" ]; then got=off; else got=on; fi
	[ "$got" = "$2" ] || { echo "FAIL $1: $got, not $2" >&2; exit 1; }
	echo "ok   $1"; n=$((n + 1))
}
[ -x "$H" ]
mkdir "$T/ps"; : > "$T/runs"
check "a desktop PC shuts down" off
supply AC Mains; supply hid-pen Battery Device
check "a pen's battery doesn't count" off
supply BAT1 Battery
check "a PC with a battery: glassine-powerd's button" on
rm "$T/runs"
check "without glassine-powerd it shuts down" off
echo "$n checks passed"
