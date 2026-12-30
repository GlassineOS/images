#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# The host test of scripts/kernel-side-ready, with stand-ins for gh and scripts/build.
set -u
cd "$(dirname "$0")/.." || exit 1
t=$(mktemp -d) || exit 1
trap 'rm -rf "$t"' EXIT
fails=0
mkdir "$t/bin"
# each call takes the next line of its list; the last line stays
cat > "$t/next" <<'S'
#!/bin/sh
head -n 1 "$1"
[ "$(wc -l < "$1")" -le 1 ] || sed -i 1d "$1"
S
cat > "$t/bin/gh" <<'S'
#!/bin/sh
echo gh >> "$T/calls"
r=$(sh "$T/next" "$T/runs")
[ "$r" != error ] || exit 1
echo "$r"
S
cat > "$t/build" <<'S'
#!/bin/sh
echo "build $*" >> "$T/calls"
case $(sh "$T/next" "$T/builds") in
  ready) echo 'preflight: kernel key 0123: pull' ;;
  missing) echo 'preflight: kernel key 0123: build here (not published)' ;;
  broken) echo 'preflight: FAIL: x' >&2; exit 3 ;;
esac
S
chmod +x "$t/bin/gh" "$t/build"
# check NAME WAIT_MINUTES RUNS BUILDS EXIT BUILD-CALLS
check() {
  : > "$t/calls"
  printf '%s\n' $3 > "$t/runs"; printf '%s\n' $4 > "$t/builds"
  T=$t PATH="$t/bin:$PATH" BUILD="$t/build" WAIT_STEP=0 WAIT_MINUTES=$2 \
    sh scripts/kernel-side-ready dev --no-parent > "$t/out" 2>&1
  rc=$?; n=$(grep -c '^build dev --no-parent --preflight-only$' "$t/calls")
  if [ "$rc" = "$5" ] && [ "$n" = "$6" ]; then echo "ok    $1"
  else echo "FAIL  $1: exit $rc (want $5), $n preflights (want $6)"; cat "$t/out"; fails=$((fails + 1)); fi
}
check 'published: ready at once' 60 '1' 'ready' 0 1
check 'published while kernel.yml runs: waits, then ready' 60 '1 1 1' 'missing missing ready' 0 3
check 'published as the run ends: ready' 60 '1 0' 'missing ready' 0 2
check 'the run ends without publishing: not ready' 60 '1 0' 'missing' 10 2
check 'no run: not ready, no wait' 60 '0' 'missing' 10 1
check 'one failed request does not end the wait' 60 'error 1 0' 'missing missing ready' 0 3
check 'a broken preflight keeps its status' 60 '1' 'broken' 3 1
check 'without WAIT_MINUTES: one look' 0 '1' 'missing' 10 1
if grep -q '^gh' "$t/calls"; then echo 'FAIL  without WAIT_MINUTES gh is not asked'; fails=$((fails + 1))
else echo 'ok    without WAIT_MINUTES gh is not asked'; fi
echo "$fails failed"
[ "$fails" = 0 ]
