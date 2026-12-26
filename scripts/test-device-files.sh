#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Host test of scripts/device-files.c in an Alpine container, on made-up files only:
# a synthetic waveform (written with the offsets the check reads, so it tests the code
# against itself, not against the format), a crafted ELF with a Qualcomm hash segment,
# split-image names in either case, and ordinary files that must pass (the container's
# own binaries, a RIFF file, a file whose offset 4 holds its size but whose header isn't
# a waveform, a .b02 with no .mdt beside it).
#   scripts/test-device-files.sh     exit 0 = all checks pass
set -eu
P=$(cd "$(dirname "$0")/.." && pwd)
docker run --rm -v "$P/scripts":/s:ro alpine:3.24 sh -euc '
apk add -q build-base python3 >/dev/null 2>&1
cc -O2 -Wall -Wextra -static -o /tmp/device-files /s/device-files.c
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
T=/tmp/t; rm -rf $T; mkdir -p $T/usr/lib/a $T/proc/x $T/fw
python3 - "$T" <<"EOF"
import struct, sys
t = sys.argv[1]
def wbf(path, n, modes=8, temps=14):
    d = bytearray(n); d[0:4] = b"\0\0\0\0"; d[4:8] = struct.pack("<I", n); d[0x25] = modes; d[0x26] = temps
    open(path, "wb").write(d)
def elf32(path, flags):
    eh = b"\x7fELF\x01\x01\x01" + b"\0" * 9 + struct.pack("<HHIIIIIHHHHHH", 2, 164, 1, 0, 52, 0, 0, 52, 32, 2, 0, 0, 0)
    ph = struct.pack("<IIIIIIII", 0, 0, 0, 0, 0, 0, 0, 0) + struct.pack("<IIIIIIII", 0, 0x1000, 0, 0, 64, 64, flags, 0x1000)
    open(path, "wb").write(eh + ph + b"\0" * 64)
wbf(t + "/usr/lib/a/panel.bin", 4096)                 # a waveform under another name
wbf(t + "/usr/lib/a/notwbf", 4096, modes=200)        # size at offset 4, not a waveform
elf32(t + "/usr/lib/a/modem", 0x02200000)            # hash segment
elf32(t + "/usr/lib/a/plain32", 0x5)                 # an ordinary ELF32
open(t + "/usr/lib/a/sound.wav", "wb").write(b"RIFF" + struct.pack("<I", 4092) + b"WAVE" + b"\0" * 4084)
open(t + "/fw/adsp.mdt", "wb").write(b"x" * 100)
open(t + "/fw/adsp.b02", "wb").write(b"x" * 100)
open(t + "/fw/lonely.b02", "wb").write(b"x" * 100)    # no .mdt beside it: passes
open(t + "/fw/eink.wbf", "wb").write(b"x" * 10)
open(t + "/fw/MODEM.MDT", "wb").write(b"x" * 100)      # the same names, upper case
open(t + "/fw/MODEM.B03", "wb").write(b"x" * 100)
open(t + "/fw/PANEL.WBF", "wb").write(b"x" * 10)
open(t + "/fw/TZ.MBN", "wb").write(b"x" * 10)
wbf(t + "/proc/x/skipped", 4096)                      # /proc is skipped
# the unit data of an i.MX e-paper reader (the Tolino), planted fakes
def fdt(path, vcom_props, name="vcom"):
    names, st = [], b""
    def prop(k, v):
        nonlocal names
        off = sum(len(x) + 1 for x in names); names.append(k)
        return struct.pack(">III", 3, len(v), off) + v + b"\0" * (-len(v) % 4)
    def begin(n):
        n = n.encode() + b"\0"
        return struct.pack(">I", 1) + n + b"\0" * (-len(n) % 4)
    end = struct.pack(">I", 2)
    st = begin("") + begin("pmic@68") + begin("vcom") + prop("regulator-name", name.encode() + b"\0")
    for k in vcom_props:
        st += prop(k, struct.pack(">I", 1230000))
    st += end + end + end + struct.pack(">I", 9)
    sb = b"".join(x.encode() + b"\0" for x in names)
    head = struct.pack(">10I", 0xd00dfeed, 56 + len(st) + len(sb), 56, 56 + len(st), 40, 17, 16, 0, len(sb), len(st))
    open(path, "wb").write(head + b"\0" * 16 + st + sb)
r = t + "/reader"
import os
os.mkdir(r)
open(r + "/waveform.bin", "wb").write(bytes.fromhex("fff5afff78563412") + b"\0" * 100)
open(r + "/hwcfg.bin", "wb").write(b"HW CONFIG v2.0" + b"\0" * 100)
open(r + "/emmc.img.panel.json", "w").write("{}")
open(r + "/epdc_ED060XX.fw", "wb").write(b"x" * 10)
fdt(r + "/with-vcom.dtb", ["regulator-min-microvolt", "regulator-max-microvolt"])
fdt(r + "/published.dtb", [])                        # names no voltage: passes
fdt(r + "/other-regulator.dtb", ["regulator-min-microvolt"], name="v3p3")
EOF
cp /bin/busybox $T/usr/lib/a/
mkdir -p $T/lib/firmware/qcom $T/usr/lib/firmware; echo x > $T/lib/firmware/qcom/a530_pm4.fw; echo x > $T/usr/lib/firmware/cam.fw
ln -s /tmp/t/usr/lib/a/panel.bin $T/usr/lib/a/link              # a plain name: not followed
ln -s /nonexistent/blob $T/lib/firmware/linkfw                   # by place, dangling
ln -s /somewhere/else/x.mbn $T/usr/lib/a/link.mbn                # by name, dangling
out=$(/tmp/device-files $T) && rc=0 || rc=$?
echo "$out"
check "found: exit 1" "[ $rc = 1 ]"
check "a waveform by its header" "echo \"\$out\" | grep -qx \"/usr/lib/a/panel.bin: an E Ink waveform (WBF header)\""
check "a signed image by its hash segment" "echo \"\$out\" | grep -q \"^/usr/lib/a/modem: a signed Qualcomm image\""
check "split image names (.mdt, .bNN next to it, .wbf)" "echo \"\$out\" | grep -q \"^/fw/adsp.mdt:\" && echo \"\$out\" | grep -q \"^/fw/adsp.b02:\" && echo \"\$out\" | grep -q \"^/fw/eink.wbf:\""
check "the same names in upper case (.MDT, .B03 next to it, .WBF, .MBN)" "[ \"\$(echo \"\$out\" | grep -c -e ^/fw/MODEM.MDT: -e ^/fw/MODEM.B03: -e ^/fw/PANEL.WBF: -e ^/fw/TZ.MBN:)\" = 4 ]"
check "ordinary files pass (busybox, ELF32, RIFF, size field only, lone .b02)" "! echo \"\$out\" | grep -q -e busybox -e plain32 -e sound.wav -e notwbf -e lonely"
check "anything under /lib/firmware and /usr/lib/firmware" "echo \"\$out\" | grep -q \"^/lib/firmware/qcom/a530_pm4.fw: firmware in the base\" && echo \"\$out\" | grep -q \"^/usr/lib/firmware/cam.fw:\""
check "a reader'"'"'s unit data: waveform, hardware block, panel values, waveform firmware, a tree with VCOM" "[ \"\$(echo \"\$out\" | grep -c -e ^/reader/waveform.bin: -e ^/reader/hwcfg.bin: -e ^/reader/emmc.img.panel.json: -e ^/reader/epdc_ED060XX.fw: -e ^/reader/with-vcom.dtb:)\" = 5 ]"
check "a device tree without a VCOM voltage passes" "! echo \"\$out\" | grep -q -e published.dtb -e other-regulator.dtb"
check "/proc skipped, symlinks not followed" "! echo \"\$out\" | grep -q -e /proc/ -e /link:"
check "symlinks count by place and name (under /lib/firmware, *.mbn), dangling or not" "echo \"\$out\" | grep -qx \"/lib/firmware/linkfw: firmware in the base (it goes with the kernel or comes from the device seed) (a symlink)\" && echo \"\$out\" | grep -qx \"/usr/lib/a/link.mbn: a firmware image name (.mdt/.mbn) (a symlink)\""
out2=$(/tmp/device-files $T/) && rc2=0 || rc2=$?
check "ROOT with a trailing slash: the same findings, firmware included" "[ $rc2 = 1 ] && [ \"\$out2\" = \"\$out\" ] && echo \"\$out2\" | grep -q \"^/lib/firmware/qcom/a530_pm4.fw:\""
# a waveform in a file and in a directory that a non-root user cannot read: an error
# (exit 2, each named on stderr), not "none found". Root reads them anyway.
U=/tmp/u; rm -rf $U; mkdir -p $U/d; cp $T/usr/lib/a/panel.bin $U/f; cp $T/usr/lib/a/panel.bin $U/d/w; chmod 000 $U/f $U/d
if [ "$(id -u)" = 0 ] && su -s /bin/sh nobody -c true 2>/dev/null; then
	uout=$(su -s /bin/sh nobody -c "/tmp/device-files $U" 2>/tmp/uerr) && urc=0 || urc=$?
	cat /tmp/uerr
	check "unreadable file and directory: exit 2, both on stderr, nothing on stdout" "[ $urc = 2 ] && [ -z \"\$uout\" ] && grep -q \"^device-files: $U/f:\" /tmp/uerr && grep -q \"^device-files: $U/d:\" /tmp/uerr"
	check "the same tree read as root: found" "/tmp/device-files $U >/dev/null; [ \$? = 1 ]"
else
	echo "skipped: unreadable entries (needs root in the container to run the check as nobody)"
fi
rm -rf $U /tmp/uerr
rm -rf $T/usr/lib/a/panel.bin $T/usr/lib/a/modem $T/fw $T/usr/lib/a/link $T/usr/lib/a/link.mbn $T/reader $T/lib/firmware $T/usr/lib/firmware
# what is left: busybox, plain32, sound.wav and notwbf, and the waveform under /proc,
# which passes only because /proc is skipped (the lone .b02 went with /fw)
check "a clean tree: exit 0" "/tmp/device-files $T >/dev/null"
rm -rf $T
check "the container itself is clean (a real Alpine tree)" "/tmp/device-files / >/dev/null"
check "usage: exit 2" "/tmp/device-files >/dev/null 2>&1; [ \$? = 2 ]"
echo "$fails failed"; [ $fails = 0 ]'
