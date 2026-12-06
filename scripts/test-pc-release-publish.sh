#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Host test of scripts/pc-release-publish with a stand-in gh (a directory of "published
# releases"): the tag names the base and the parts (every role's sha256, the pool image's
# too: it is byte-reproducible), the same folder again does nothing, another kernel on the
# same base is another tag, another pool image of the same base id (another btrfs-progs
# laid it out) is another tag, a published tag with other bytes under it fails, a trial is
# refused, and the newest N are kept.
# Needs python3, tar and zstd.   scripts/test-pc-release-publish.sh   exit 0 = all pass
set -eu
P=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/test-pc-release-publish.XXXXXX")
trap 'rm -rf "$T"' EXIT
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }

mkdir -p "$T/bin" "$T/gh"
cat > "$T/bin/gh" <<'GH'
#!/bin/sh
# stand-in: $FAKE_GH/<tag>/{release.json,state,created}; every call logged
echo "gh $*" >> "$FAKE_GH/log"
sub=$1 verb=$2; shift 2
tag=${1:-}
case "$sub $verb" in
"release view") [ -d "$FAKE_GH/$tag" ] || exit 1; cat "$FAKE_GH/$tag/state" ;;
"release download") while [ $# -gt 0 ]; do [ "$1" = -D ] && d=$2; shift; done
	mkdir -p "$d"; cp "$FAKE_GH/$tag/release.json" "$d/" ;;
"release create") mkdir -p "$FAKE_GH/$tag"; echo true > "$FAKE_GH/$tag/state"
	while [ $# -gt 0 ]; do case $1 in */release.json) cp "$1" "$FAKE_GH/$tag/release.json" ;; esac; shift; done
	date +%s%N > "$FAKE_GH/$tag/created" ;;
"release edit") echo false > "$FAKE_GH/$tag/state" ;;
"release delete") rm -rf "$FAKE_GH/$tag" ;;
"release list") for d in "$FAKE_GH"/*/; do [ -f "$d/created" ] || continue
	printf '{"tagName":"%s","isDraft":false,"createdAt":"%s"}\n' "$(basename "$d")" "$(cat "$d/created")"; done |
	python3 -I -c 'import json,sys
print("\n".join(sorted([json.loads(l)["tagName"] for l in sys.stdin], key=lambda t: open(sys.argv[1]+"/"+t+"/created").read(), reverse=True)))' "$FAKE_GH" ;;
*) echo "stand-in gh: $sub $verb" >&2; exit 2 ;;
esac
GH
chmod +x "$T/bin/gh"
# gh release list --jq is applied by gh itself; the stand-in prints the final tag lines
export PATH="$T/bin:$PATH" FAKE_GH="$T/gh" GITHUB_SHA=0123456789abcdef0123456789abcdef01234567 RUNNER_TEMP="$T"

# folder BASE KERNEL BASESHA: a release folder
folder() {
	mkdir -p "$T/$1"
	python3 -I -c 'import json,sys
d,base,kern,bsha=sys.argv[1:]
arts={"base":{"base":base,"sha256":bsha},"kernel":{"sha256":kern,"release":"k-"+kern[:4]},
 "initramfs":{"sha256":"i"*64},"board":{"sha256":"b"*64},"boot-modules":{"sha256":"m"+kern[1:]},
 "splash":{"sha256":"s"*64},"boot-loader":{"sha256":"l"*64,"url":"u"},"recovery":{"sha256":"r"*64}}
json.dump({"target":"uefi-pc","build":"b1","artifacts":arts},open(d+"/release.json","w"))' "$T/$1" "$2" "$3" "$4"
}
pub() { sh "$P/scripts/pc-release-publish" "$@" > "$T/out" 2>&1; }
tags() { ls "$T/gh" | grep '^uefi-pc-' | tr '\n' ' '; }
a=$(printf 'a%.0s' $(seq 64)); b=$(printf 'b%.0s' $(seq 64)); c=$(printf 'c%.0s' $(seq 64)); x=$(printf 'e%.0s' $(seq 64))

folder f1 BASE1 "$a" "$x"
pub "$T/f1" --repo o/r
check "first release: tag = base id + 12 hex digits of the parts" "[ \"\$(tags)\" != '' ] && tags | grep -Eq '^uefi-pc-BASE1-[0-9a-f]{12} \$'"
t1=$(tags | tr -d ' ')
check "published, not left a draft" "[ \"\$(cat $T/gh/$t1/state)\" = false ]"
check "the title names base, kernel and parts" "grep -q 'title GlassineOS PC BASE1, kernel k-aaaa' $T/gh/log || grep -q 'GlassineOS PC BASE1, kernel k-aaaa' $T/gh/log"

: > "$T/gh/log"
pub "$T/f1" --repo o/r
check "the same folder again: nothing to do" "grep -q 'nothing to do' $T/out && ! grep -q 'release create' $T/gh/log && [ \"\$(tags)\" = '$t1 ' ]"

folder f1b BASE1 "$a" "$(printf 'f%.0s' $(seq 64))"
: > "$T/gh/log"
pub "$T/f1b" --repo o/r
check "same base id, another base role sha (another pool image): another tag, published" "! grep -q 'nothing to do' $T/out && grep -q 'release create uefi-pc-BASE1-' $T/gh/log && [ \"\$(tags | wc -w)\" = 2 ]"
t1b=$(tags | tr ' ' '\n' | grep -v "^$t1\$" | grep .)
check "the two tags of one base id differ only in the parts" "[ '$t1' != '$t1b' ] && [ \"\${t1%-*}\" = \"\${t1b%-*}\" ]"
# the pool image is reproducible: the same folder rebuilt (same bytes) is the same release
folder f1c BASE1 "$a" "$x"
: > "$T/gh/log"
pub "$T/f1c" --repo o/r
check "a rebuilt folder with the same bytes (same base sha too): the same release, nothing to do" "grep -q 'nothing to do' $T/out && ! grep -q 'release create' $T/gh/log && [ \"\$(tags | wc -w)\" = 2 ]"
# a published tag whose pool image sha differs under it fails
python3 -I -c 'import json,sys
p=sys.argv[1]; d=json.load(open(p)); d["artifacts"]["base"]["sha256"]="9"*64; json.dump(d,open(p,"w"))' "$T/gh/$t1b/release.json"
rc=0; pub "$T/f1b" --repo o/r || rc=$?
check "a published tag with another pool image under it fails" "[ $rc != 0 ] && grep -q 'never re-used' $T/out"
python3 -I -c 'import json,sys
p=sys.argv[1]; d=json.load(open(p)); d["artifacts"]["base"]["sha256"]=sys.argv[2]; json.dump(d,open(p,"w"))' "$T/gh/$t1b/release.json" "$(printf 'f%.0s' $(seq 64))"

folder f2 BASE1 "$b" "$x"
: > "$T/gh/log"
pub "$T/f2" --repo o/r
check "same base, other kernel: a new tag, published" "[ \"\$(tags | wc -w)\" = 3 ] && grep -q 'release create uefi-pc-BASE1-' $T/gh/log"
t2=$(ls -t "$T/gh" | grep -v log | head -1)
check "the two tags differ" "[ '$t1' != '$t2' ]"

folder f3 BASE2 "$a" "$x"
pub "$T/f3" --repo o/r
check "another base id: another tag" "tags | grep -q 'uefi-pc-BASE2-'"

# a tag whose published release.json has other parts: fails
t3=$(tags | tr ' ' '\n' | grep BASE2)
python3 -I -c 'import json,sys
p=sys.argv[1]; d=json.load(open(p)); d["artifacts"]["kernel"]["sha256"]="9"*64; json.dump(d,open(p,"w"))' "$T/gh/$t3/release.json"
rc=0; pub "$T/f3" --repo o/r || rc=$?
check "a published tag with other parts under it fails" "[ $rc != 0 ] && grep -q 'never re-used' $T/out"

folder f4 BASE3 "$c" "$x"
pub "$T/f4" --repo o/r --keep 2
check "retention: the newest 2 kept" "[ \"\$(tags | wc -w)\" = 2 ]"

folder f5 BASE4 "$c" "$x"
python3 -I -c 'import json,sys
p=sys.argv[1]; d=json.load(open(p)); d["trial"]=True; json.dump(d,open(p,"w"))' "$T/f5/release.json"
rc=0; pub "$T/f5" --repo o/r || rc=$?
check "a trial is refused" "[ $rc != 0 ] && grep -q trial $T/out"

echo "$fails failed"
[ "$fails" = 0 ]
