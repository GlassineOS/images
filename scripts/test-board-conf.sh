#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Host test of every targets/*/board.conf: it is sourced by sh on the device
# (glassine-bootimg, glassine-loader-mark) and read key by key by the packer and
# scripts/boot-check (shlex), so a value with spaces (BLOCKLIST_ABL_SHA256, a list of
# builds) must be quoted. Checks: sourced with set -eu it prints nothing and runs no
# command; the sh value and the shlex value agree for every key; the block-list
# hand-off's keys are complete; no board names glassine.devmode in CMDLINE.
#   scripts/test-board-conf.sh     exit 0 = all checks pass
set -u
P=$(cd "$(dirname "$0")/.." && pwd)
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
PY=$(mktemp); trap 'rm -f "$PY"' EXIT
cat > "$PY" <<'PYEOF'
import shlex, subprocess, sys
f = sys.argv[1]
kv = {}
for line in open(f):
    line = line.strip()
    if line and not line.startswith("#") and "=" in line:
        k, v = line.split("=", 1)
        kv[k.strip()] = (shlex.split(v) or [""])[0]
bad = []
for k, v in kv.items():
    out = subprocess.run(["sh", "-c", '. "$0"; eval "v=\\$$1"; printf %s "$v"', f, k],
                         capture_output=True, text=True).stdout
    if out != v:
        bad.append((k, out, v))
for b in bad:
    print("differs:", b)
sys.exit(1 if bad else 0)
PYEOF
for f in "$P"/targets/*/board.conf; do
    t=$(basename "$(dirname "$f")")
    check "$t: sourced by sh: no output, no error, exit 0" \
        '[ -z "$(sh -euc ". \"$f\"" 2>&1)" ]'
    check "$t: every key reads the same through sh and through the Python readers (shlex)" \
        'python3 -I "$PY" "$f"'
    check "$t: CMDLINE has no glassine.devmode" \
        '! sh -c ". \"$f\"; printf %s \"\$CMDLINE\"" | grep -q "glassine\.devmode"'
    if [ "$(sh -c ". \"$f\"; printf %s \"\${HANDOFF:-}\"")" = blocklist ]; then
        check "$t: HANDOFF=blocklist: raw boot form, record and abl partitions, a list of 64-hex sha256" \
            'sh -c ". \"$f\"
              [ \"\$BOOT_FORM\" = raw ] && [ -n \"\$BLOCKLIST_RECORD_PART\" ] && [ -n \"\$BLOCKLIST_ABL_PART\" ] && [ -n \"\$BLOCKLIST_ABL_SHA256\" ]
              for h in \$BLOCKLIST_ABL_SHA256; do printf %s \"\$h\" | grep -Eq \"^[0-9a-f]{64}\$\" || exit 1; done"'
    fi
done
[ $fails = 0 ] && echo "0 failed" || echo "$fails failed"
exit $((fails > 0))
