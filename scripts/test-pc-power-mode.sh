#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# The PC's power modes (stages/device-uefi-pc, glassine-ddr) against a made-up /sys.
set -u
T=$(cd "$(dirname "$0")/.." && pwd)/stages/device-uefi-pc/rootfs/usr/sbin/glassine-ddr
D=$(mktemp -d); trap 'rm -rf "$D"' EXIT
export GLASSINE_RAPL="$D/rapl" GLASSINE_CPUS="$D/cpu" GLASSINE_DDR_SAVED="$D/etc/ddr" GLASSINE_POWER_RUN="$D/run" GLASSINE_NMI_WATCHDOG="$D/nmi"
bad=0
ok() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: got '$2', want '$3'"; bad=1; fi; }
# pc RATED LONG SHORT: a fresh start of a PC with these firmware values (uW)
pc() {
	rm -rf "$D"/*; mkdir -p "$D/rapl" "$D/run" "$D/cpu/cpu0/cpufreq" "$D/cpu/cpu1/cpufreq"
	echo long_term > "$D/rapl/constraint_0_name"; echo short_term > "$D/rapl/constraint_1_name"
	echo "$1" > "$D/rapl/constraint_0_max_power_uw"
	echo "$2" > "$D/rapl/constraint_0_power_limit_uw"; echo "$3" > "$D/rapl/constraint_1_power_limit_uw"
	for c in 0 1; do echo balance_performance > "$D/cpu/cpu$c/cpufreq/energy_performance_preference"; done
}
now() { echo "$(cat "$D/rapl/constraint_0_power_limit_uw") $(cat "$D/rapl/constraint_1_power_limit_uw") $(cat "$D/cpu/cpu1/cpufreq/energy_performance_preference")"; }

pc 5000000 15000000 24000000
sh "$T" >/dev/null; ok "fanless, nothing saved: balanced" "$(now)" "7000000 10000000 balance_performance"
ok "it says what it applied" "$(cat "$D/run/glassine-power-mode")" "processor balanced"
[ -e "$D/etc/ddr" ]; ok "nothing saved by applying" $? 1
echo 1 > "$D/nmi"; sh "$T" >/dev/null; ok "the lockup detector is off" "$(cat "$D/nmi")" 0
err=$(GLASSINE_NMI_WATCHDOG=/dev/full sh "$T" 2>&1 >/dev/null); ok "a kernel that refuses that: no failure" "$? $err" "0 "
sh "$T" saver >/dev/null; ok "saver" "$(now)" "5000000 7000000 power"
sh "$T" performance >/dev/null; ok "performance: the firmware's own again" "$(now)" "15000000 24000000 balance_performance"
ok "saved" "$(cat "$D/etc/ddr")" performance
echo nonsense > "$D/etc/ddr"; sh "$T" >/dev/null; ok "an unknown word: balanced" "$(cat "$D/run/glassine-power-mode")" "processor balanced"
sh "$T" turbo 2>/dev/null; ok "an unknown level is refused" $? 2
ok "no panel options" "$(sh "$T" epdd-opts)" ""
pc 65000000 65000000 90000000
sh "$T" balanced >/dev/null; ok "desktop, balanced: untouched" "$(now)" "65000000 90000000 balance_performance"
sh "$T" saver >/dev/null; ok "desktop at its rating, saver: only the preference" "$(now)" "65000000 90000000 power"
pc 15000000 25000000 40000000
sh "$T" balanced >/dev/null; ok "laptop with a fan, balanced: untouched" "$(now)" "25000000 40000000 balance_performance"
sh "$T" saver >/dev/null; ok "laptop with a fan, saver: its rating" "$(now)" "15000000 21000000 power"
pc 5000000 6000000 8000000
sh "$T" balanced >/dev/null; ok "never above the firmware" "$(now)" "6000000 8000000 balance_performance"
pc 0 15000000 24000000
sh "$T" saver >/dev/null; ok "no rating known: only the preference" "$(now)" "15000000 24000000 power"
pc 5000000 15000000 24000000; rm -rf "$D/rapl"
sh "$T" saver >/dev/null; ok "no power limits: the preference" "$(cat "$D/cpu/cpu0/cpufreq/energy_performance_preference")" power
rm -rf "$D/cpu" "$D/run"/*
sh "$T" saver 2>/dev/null >&2; ok "neither: refused" $? 1
[ -e "$D/run/glassine-power-mode" ]; ok "neither: no modes offered" $? 1
H=${T%/usr/sbin/glassine-ddr}/etc/glassine/hibernate.d/50-power-mode
printf '#!/bin/sh\necho set >> "%s/calls"\n' "$D" > "$D/ddr"; chmod 755 "$D/ddr"
for a in pre "post failed"; do GLASSINE_DDR="$D/ddr" sh "$H" $a; done
[ -e "$D/calls" ]; ok "a hibernation that didn't happen: nothing to set" $? 1
GLASSINE_DDR="$D/ddr" sh "$H" post resumed; ok "after a hibernation the mode is set again" "$(cat "$D/calls")" set
exit $bad
