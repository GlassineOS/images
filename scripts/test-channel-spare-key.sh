#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Host test of scripts/channel-spare-key on a copy of the tree's keys, with a made-up
# password: a channel the spare signs verifies with the tree's keys.
# Needs python3 and minisign.   scripts/test-channel-spare-key.sh   exit 0 = all pass
set -eu
P=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
fails=0
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
D=stages/glassine-base/rootfs/usr/share/glassine/keys/channel
mkdir -p "$T/tree/scripts" "$T/tree/$D" "$T/off"
cp "$P/scripts/channel-spare-key" "$P/scripts/channel" "$T/tree/scripts/"; cp "$P/$D"/*.pub "$T/tree/$D/"
n=$(ls "$T/tree/$D" | wc -l)
spare() { printf 'pw\npw\n' | sh "$T/tree/scripts/channel-spare-key" "$1" > "$T/o" 2>&1; }
ok "a private key inside the checkout: refused" "! spare $T/tree/spare.key && [ ! -e $T/tree/spare.key ]"
ok "makes a spare" "spare $T/off/spare.key"
ok "the private half is only its owner's" "[ \"\$(stat -c %a $T/off/spare.key)\" = 600 ]"
ok "one more public key, readable, named by its id" "[ \"\$(ls $T/tree/$D | wc -l)\" = $((n + 1)) ] && for f in $T/tree/$D/*.pub; do head -n 1 \$f | grep -q \"\$(basename \$f .pub)\$\" && [ \"\$(stat -c %a \$f)\" = 644 ] || exit 1; done"
ok "an Ed25519 key, the only kind the devices' minisign knows" "for f in $T/tree/$D/*.pub; do sed -n 2p \$f | grep -q '^RW' || exit 1; done"
ok "again: the private key is not overwritten" "! spare $T/off/spare.key"
echo '{}' > "$T/c"; cp "$T/off/spare.key" "$T/copy"
ok "the password comes off a copy, as docs/artifacts.md says" "printf 'pw\n' | minisign -C -W -s $T/copy > $T/o 2>&1"
ok "what it signs verifies with the tree's keys" "minisign -S -s $T/copy -m $T/c -x $T/c.sig < /dev/null > $T/o 2>&1 && python3 -I $T/tree/scripts/channel verify $T/c $T/c.sig --keys $T/tree/$D"
ok "... and not with the keys from before" "! python3 -I $T/tree/scripts/channel verify $T/c $T/c.sig --keys $P/$D"
[ "$fails" = 0 ] && echo "all checks pass" || { echo "$fails failed"; cat "$T/o"; exit 1; }
