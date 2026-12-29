#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Test of the Reader's /usr/libexec/glassine-wifi-chip with a made-up modprobe. It needs
# busybox's inotifyd, so it runs in a container:
#
#   scripts/test-wifi-chip.sh      exit 0 = all passed
if [ "${1:-}" != inside ]; then
	P=$(cd "$(dirname "$0")/.." && pwd)
	exec docker run --rm -v "$P:/src:ro" alpine:3.24 sh /src/scripts/test-wifi-chip.sh inside
fi
S=/src/stages/device-tolino-vision3hd/rootfs/usr/libexec/glassine-wifi-chip
T=$(mktemp -d); mkdir -p "$T/bin" "$T/nm" "$T/mod/brcmfmac"; cd "$T"; export T
cat > bin/modprobe <<'M'
#!/bin/sh
echo "$*" >> $T/calls
case "$*" in "-r"*) [ -e $T/slow ] && { rm $T/slow; sleep 1; printf '[main]\nWirelessEnabled=true\n' > $T/nm/NetworkManager.state; }; rm -rf $T/mod/brcmfmac;; *) mkdir -p $T/mod/brcmfmac;; esac
M
chmod +x bin/modprobe; export PATH=$T/bin:$PATH GLASSINE_NM_STATE=$T/nm GLASSINE_SYS_MODULE=$T/mod GLASSINE_WIFI_WAIT=2
set_to() { printf '[main]\nWirelessEnabled=%s\n' $1 > nm/.x; mv nm/.x nm/NetworkManager.state; }
f=0; is() { if [ "$(cat calls 2>/dev/null | tr '\n' ';')" = "$2" ]; then echo "ok $1"; else echo "FAIL $1: $(cat calls)"; f=1; fi; : > calls; }
sh "$S" & sleep .5; is "no file: on, nothing done" ""
set_to false; sleep 1; is "waits first" ""; sleep 2.2; is "off: unloaded" "-r brcmfmac_wcc brcmfmac;"
echo x > nm/timestamps; set_to false; sleep .5; is "other files, no change" ""
set_to true; sleep .5; is "on: loaded at once" "brcmfmac;"
set_to false; sleep .7; set_to true; sleep 3; is "off and on again: left alone" ""
touch slow; set_to false; sleep 4.5; is "on while unloading: loaded again" "-r brcmfmac_wcc brcmfmac;brcmfmac;"
[ $(pidof inotifyd | wc -w) = 1 ] && echo "ok one watcher" || { echo "FAIL one watcher"; f=1; }
exit $f
