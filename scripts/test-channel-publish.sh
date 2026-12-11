#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# Host test of scripts/channel and scripts/channel-publish with a stand-in gh (a directory
# of releases and their assets) and a throwaway minisign key: the channel's format, the
# serial (grows by one, first is 1), the delta against the channel's newest base (a wrong
# parent is refused, a base already newest does nothing), the chain (only the newest
# entry keeps its full stream, the full stream asset of the older one is deleted after
# the new channel is up), trimming by the retention rule (12 publications or 6 months,
# whichever is longer; unknown ages stay), the signature (verifies with the key; a
# tampered file, another key and a secret that doesn't match the committed key all fail),
# --dry-run, and the build job's seed (scripts/channel fetch: checked against the channel,
# the result passes materialize's complete_base).
# Needs python3 and minisign.   scripts/test-channel-publish.sh   exit 0 = all pass
set -eu
P=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d "${TMPDIR:-/tmp}/test-channel-publish.XXXXXX")
trap 'rm -rf "$T"' EXIT
fails=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
command -v minisign >/dev/null || { echo "needs minisign"; exit 1; }

# keys: the one the job signs with, another one, and the key directory the job verifies with
mkdir -p "$T/keys" "$T/other"
minisign -G -W -f -p "$T/k.pub" -s "$T/k.key" >/dev/null
minisign -G -W -f -p "$T/other/k.pub" -s "$T/other.key" >/dev/null
cp "$T/k.pub" "$T/keys/test.pub"

# stand-in gh: $FAKE_GH/<tag>/<asset>, .state (true = draft), .published
mkdir -p "$T/bin" "$T/gh"
cat > "$T/bin/gh" <<'GH'
#!/bin/sh
echo "gh $*" >> "$FAKE_GH.log"
sub=$1 verb=$2; shift 2
tag='' json='' files='' pats='' dest=.
while [ $# -gt 0 ]; do
	case $1 in
	-R|--title|--notes-file|--target|--jq) shift 2 ;;
	--json) json=$2; shift 2 ;;
	-p) pats="$pats $2"; shift 2 ;;
	-D) dest=$2; shift 2 ;;
	-*) shift ;;
	*) if [ -z "$tag" ]; then tag=$1; else files="$files $1"; fi; shift ;;
	esac
done
d=$FAKE_GH/$tag
case "$sub $verb" in
"release view") [ -d "$d" ] || exit 1
	case $json in
	isDraft) cat "$d/.state" ;;
	publishedAt) cat "$d/.published" ;;
	assets) for f in "$d"/*; do [ -f "$f" ] && echo "$(basename "$f") $(stat -c %s "$f")"; done; : ;;
	esac ;;
"release download") [ -d "$d" ] || exit 1; mkdir -p "$dest"; for p in $pats; do cp "$d/$p" "$dest/"; done ;;
"release create") mkdir -p "$d"; echo false > "$d/.state"; echo "${FAKE_NOW:-2026-12-01T00:00:00Z}" > "$d/.published"
	for f in $files; do [ -f "$f" ] && cp -L "$f" "$d/"; done
	case " $* " in *" --draft "*) echo true > "$d/.state" ;; esac ;;
"release upload") for f in $files; do cp -L "$f" "$d/$(basename "$f")"; done ;;
"release edit") echo false > "$d/.state" ;;
"release delete") rm -rf "$d" ;;
"release delete-asset") rm -f "$d/$(echo $files | cut -d' ' -f1)" ;;
*) echo "stand-in gh: $sub $verb" >&2; exit 2 ;;
esac
GH
chmod +x "$T/bin/gh"
export PATH="$T/bin:$PATH" FAKE_GH="$T/gh" CHANNEL_SKIP_PUBLIC_CHECK=1 GITHUB_REPOSITORY=o/r

# an artifacts folder with one base and one build: art ID PARENT [BUILD]
art() {
	a=$T/art; id=$1 parent=$2 bid=${3:-20261201-000000}
	d=$a/t1/bases/$id; mkdir -p "$d" "$a/t1/builds/$bid"
	head -c 3000 /dev/urandom > "$d/base.btrfs.zst"; echo "tree of $id" > "$d/tree.manifest"
	s=$(sha256sum "$d/base.btrfs.zst" | cut -c1-64); delta='' dsha=''
	if [ -n "$parent" ]; then
		delta=base.from-$parent.btrfs.zst; head -c 700 /dev/urandom > "$d/$delta"
		dsha=$(sha256sum "$d/$delta" | cut -c1-64)
	fi
	printf 'format=1\nbase=%s\ntree=%064d\nparent=%s\nuuid=uu-%s\nreceived_uuid=uu-%s\nbuild=%s\nstream_sha256=%s\ndelta=%s\ndelta_sha256=%s\n' \
		"$id" 0 "$parent" "$id" "$id" "$bid" "$s" "$delta" "$dsha" > "$d/record"
	printf 'format=1\nbuild=%s\nbase=%s\ntarget=t1\nreceived_uuid=uu-%s\ntrial=no\n' "$bid" "$id" "$id" > "$a/t1/builds/$bid/manifest"
}
pub() { sh "$P/scripts/channel-publish" "$T/art" t1 --key-file "${KEY:-$T/k.key}" --keys "$T/keys" --repo o/r "$@" > "$T/out" 2>&1; }
jq_() { python3 -I -c 'import json,sys
c=json.load(open(sys.argv[1])); v=eval(sys.argv[2]); print(*v) if isinstance(v,tuple) else print(v)' "$T/gh/channel-t1-stable/channel.json" "$1"; }

export CHANNEL_NOW=2026-12-01T10:00:00Z
art A ''
pub --dry-run
check "dry run: signed, verified, nothing uploaded" "grep -q 'dry-run' $T/out && [ ! -e $T/gh/channel-t1-stable ] && ! grep -q 'release create' $T/gh.log"

pub
check "first publication: channel and base release exist" "[ -f $T/gh/channel-t1-stable/channel.json ] && [ -f $T/gh/base-t1-A/base.btrfs.zst ] && [ -f $T/gh/base-t1-A/record ] && [ -f $T/gh/base-t1-A/tree.manifest ]"
check "serial 1, format 1, target and channel" "[ \"\$(jq_ 'c[\"serial\"],c[\"format\"],c[\"target\"],c[\"channel\"]')\" = '1 1 t1 stable' ]"
check "first base: no delta, a full stream, empty parent, the received UUID" "[ \"\$(jq_ '\"delta\" in c[\"bases\"][0], \"full\" in c[\"bases\"][0], repr(c[\"bases\"][0][\"parent\"]), c[\"bases\"][0][\"uuid\"]')\" = \"False True '' uu-A\" ]"
check "published time as given" "[ \"\$(jq_ 'c[\"published\"]')\" = 2026-12-01T10:00:00Z ]"
check "the full stream's url is the base release's asset, size and sha256 are the file's" "[ \"\$(jq_ 'c[\"bases\"][0][\"full\"][\"url\"]')\" = https://github.com/o/r/releases/download/base-t1-A/base.btrfs.zst ] && [ \"\$(jq_ 'c[\"bases\"][0][\"full\"][\"sha256\"]')\" = \"\$(sha256sum $T/gh/base-t1-A/base.btrfs.zst | cut -c1-64)\" ] && [ \"\$(jq_ 'c[\"bases\"][0][\"full\"][\"size\"]')\" = 3000 ]"
check "signature verifies with the committed-style key dir" "python3 -I $P/scripts/channel verify $T/gh/channel-t1-stable/channel.json $T/gh/channel-t1-stable/channel.json.minisig --keys $T/keys"
check "base release published, not a draft" "[ \"\$(cat $T/gh/base-t1-A/.state)\" = false ]"

# same base again: nothing to do, serial stays
: > "$T/gh.log"
pub
check "the newest base again: nothing to publish, no write" "grep -q 'nothing to publish' $T/out && [ \"\$(jq_ 'c[\"serial\"]')\" = 1 ] && ! grep -q 'upload\|create\|delete' $T/gh.log"

# B on top of A
export CHANNEL_NOW=2026-12-02T10:00:00Z
art B A 20261202-000000
pub
check "second publication: serial 2, B newest with delta and full, A behind it" "[ \"\$(jq_ 'c[\"serial\"], [b[\"base\"] for b in c[\"bases\"]]')\" = \"2 ['B', 'A']\" ] && [ \"\$(jq_ '\"delta\" in c[\"bases\"][0], \"full\" in c[\"bases\"][0], c[\"bases\"][0][\"parent\"]')\" = 'True True A' ]"
check "A keeps no full stream: not in the channel, its asset deleted; its record stays" "[ \"\$(jq_ '\"full\" in c[\"bases\"][1]')\" = False ] && [ ! -e $T/gh/base-t1-A/base.btrfs.zst ] && [ -f $T/gh/base-t1-A/record ]"
check "B's delta url and size" "[ \"\$(jq_ 'c[\"bases\"][0][\"delta\"][\"url\"]')\" = https://github.com/o/r/releases/download/base-t1-B/base.from-A.btrfs.zst ] && [ \"\$(jq_ 'c[\"bases\"][0][\"delta\"][\"size\"]')\" = 700 ]"
check "every stream the channel names exists with that size" "python3 -I -c '
import json,os,sys
c=json.load(open(sys.argv[1]))
for b in c[\"bases\"]:
    for k in (\"delta\",\"full\"):
        if k in b:
            u=b[k][\"url\"].split(\"/download/\")[1]
            assert os.path.getsize(sys.argv[2]+\"/\"+u)==b[k][\"size\"], u
' $T/gh/channel-t1-stable/channel.json $T/gh"
check "the channel's drops came after its upload" "[ \$(grep -n 'upload channel-t1-stable' $T/gh.log | tail -1 | cut -d: -f1) -lt \$(grep -n 'delete-asset base-t1-A' $T/gh.log | cut -d: -f1) ]"

# a base whose delta is against another base: refused, nothing changed
export CHANNEL_NOW=2026-12-03T10:00:00Z
art C A 20261203-000000
cp "$T/gh/channel-t1-stable/channel.json" "$T/before.json"
rc=0; pub || rc=$?
check "a delta against another base than the channel's newest is refused" "[ $rc != 0 ] && grep -q 'FR-005' $T/out && cmp -s $T/before.json $T/gh/channel-t1-stable/channel.json && [ ! -d $T/gh/base-t1-C ]"
art D ''
rc=0; pub || rc=$?
check "a base without a delta (no parent) when the channel has bases is refused" "[ $rc != 0 ] && [ ! -d $T/gh/base-t1-D ]"
rm -rf "$T/art/t1/bases/D" "$T/art/t1/bases/C" "$T/art/t1/builds/20261203-000000"

# a secret that is not the committed key's: nothing is uploaded
art C B 20261203-000000
: > "$T/gh.log"
rc=0; KEY=$T/other.key pub || rc=$?
check "another key than the committed one: stops before any upload" "[ $rc != 0 ] && grep -q 'does the secret match' $T/out && [ ! -d $T/gh/base-t1-C ] && ! grep -q 'upload\|create' $T/gh.log"

pub
check "third publication: serial 3, C B A, only C has a full stream" "[ \"\$(jq_ 'c[\"serial\"], [b[\"base\"] for b in c[\"bases\"]], [\"full\" in b for b in c[\"bases\"]]')\" = \"3 ['C', 'B', 'A'] [True, False, False]\" ]"
check "the full streams of A and B are gone, their deltas stay" "[ ! -e $T/gh/base-t1-B/base.btrfs.zst ] && [ -f $T/gh/base-t1-B/base.from-A.btrfs.zst ] && [ -f $T/gh/base-t1-C/base.btrfs.zst ]"
check "the channel the job reads on its next run has a valid signature" "python3 -I $P/scripts/channel verify $T/gh/channel-t1-stable/channel.json $T/gh/channel-t1-stable/channel.json.minisig --keys $T/keys"
# tampered channel, other key
cp "$T/gh/channel-t1-stable/channel.json" "$T/tamper.json"; sed -i 's/"serial": 3/"serial": 9/' "$T/tamper.json"
rc=0; python3 -I "$P/scripts/channel" verify "$T/tamper.json" "$T/gh/channel-t1-stable/channel.json.minisig" --keys "$T/keys" || rc=$?
check "a tampered channel.json fails the signature" "[ $rc != 0 ]"
rc=0; python3 -I "$P/scripts/channel" verify "$T/gh/channel-t1-stable/channel.json" "$T/gh/channel-t1-stable/channel.json.minisig" --keys "$T/other" || rc=$?
check "another key does not verify it" "[ $rc != 0 ]"
cp "$T/other/k.pub" "$T/keys/second.pub"
check "several keys in the directory: any one verifies (key rotation)" "python3 -I $P/scripts/channel verify $T/gh/channel-t1-stable/channel.json $T/gh/channel-t1-stable/channel.json.minisig --keys $T/keys"
rm "$T/keys/second.pub"

# ---- retention: scripts/channel update on its own ----------------------------
# a channel of 6 entries e5..e0 (e5 newest), --min-pubs 2, --min-months 6, now 2026-12-01
python3 -I - "$T" <<'PY'
import json, sys
t = sys.argv[1]
bases = []
for i in range(5, -1, -1):
    b = {"base": f"e{i}", "uuid": f"uu-e{i}", "parent": f"e{i-1}" if i else "",
         "delta": {"url": f"u/e{i}", "size": 1, "sha256": "a" * 64}}
    if i == 5:
        b["full"] = {"url": "u/f", "size": 1, "sha256": "b" * 64}
    bases.append(b)
json.dump({"format": 1, "target": "t1", "channel": "stable", "serial": 7, "published": "2026-11-30T00:00:00Z", "bases": bases}, open(t + "/prev6.json", "w"))
# ages: e4, e3 young; e2 old; e1 unknown; e0 old
json.dump({"e5": "2026-11-30T00:00:00Z", "e4": "2026-10-01T00:00:00Z", "e3": "2026-06-10T00:00:00Z",
           "e2": "2026-05-30T00:00:00Z", "e0": "2025-01-01T00:00:00Z"}, open(t + "/ages.json", "w"))
PY
art E5 e5 20261204-000000
upd() { python3 -I "$P/scripts/channel" update t1 --artifacts "$T/art" --out "$T/o" --build 20261204-000000 --prev "$T/prev6.json" --now 2026-12-01T00:00:00Z "$@" > "$T/uout" 2>&1; }
upd --ages "$T/ages.json" --min-pubs 2 --min-months 6
check "retention: the oldest-first cut is at the first old entry beyond the minimum (e2): e2, e1, e0 go" "[ \"\$(python3 -I -c 'import json; print([b[\"base\"] for b in json.load(open(\"$T/o/channel.json\"))[\"bases\"]])')\" = \"['E5', 'e5', 'e4', 'e3']\" ] && grep -q 'drop-release base-t1-e2' $T/o/plan && grep -q 'drop-release base-t1-e0' $T/o/plan && grep -q 'drop-release base-t1-e1' $T/o/plan && ! grep -q 'drop-release base-t1-e3' $T/o/plan"
check "retention: the full stream of e5 is dropped, entries beyond are not listed twice" "grep -q 'drop-full base-t1-e5' $T/o/plan && ! grep -q 'drop-full base-t1-e2' $T/o/plan"
upd --ages "$T/ages.json" --min-pubs 12 --min-months 6
check "retention: fewer than 12 entries are never trimmed, however old" "[ \"\$(python3 -I -c 'import json; print(len(json.load(open(\"$T/o/channel.json\"))[\"bases\"]))')\" = 7 ] && ! grep -q drop-release $T/o/plan"
python3 -I -c 'import json; json.dump({"e0":"2025-01-01T00:00:00Z","e1":"2025-01-01T00:00:00Z"}, open("'$T'/ages2.json","w"))'
upd --ages "$T/ages2.json" --min-pubs 2 --min-months 6
check "retention: an entry of unknown age stays; so does everything newer than a young one" "[ \"\$(python3 -I -c 'import json; print(len(json.load(open(\"$T/o/channel.json\"))[\"bases\"]))')\" = 5 ] && grep -q 'drop-release base-t1-e1' $T/o/plan && ! grep -q 'drop-release base-t1-e2' $T/o/plan"
check "serial grows from the previous (7 -> 8)" "[ \"\$(python3 -I -c 'import json; print(json.load(open(\"$T/o/channel.json\"))[\"serial\"])')\" = 8 ]"

# ---- the build job's seed: scripts/channel fetch ------------------------------
# a channel published at file:// (releases/download layout = $T/gh), signed with the key
# (the same chain published again with its URLs at file://, which urllib reads like https)
DL=file://$T/gh
rm -rf "$T/gh" "$T/art"; export CHANNEL_DOWNLOAD_BASE=$DL
art A ''; CHANNEL_NOW=2026-12-01T10:00:00Z pub
art B A 20261202-000000; CHANNEL_NOW=2026-12-02T10:00:00Z pub
art C B 20261203-000000; CHANNEL_NOW=2026-12-03T10:00:00Z pub
fetch() { python3 -I "$P/scripts/channel" fetch t1 --artifacts "$T/seed" --keys "$T/keys" --download-base "$DL" > "$T/fout" 2>&1; }
rm -rf "$T/seed"
fetch
check "fetch: the newest base (C) is the parent" "[ \"\$(tail -n 1 $T/fout)\" = parent=C ]"
check "fetch: record, content manifest and full stream are in place" "[ -f $T/seed/t1/bases/C/record ] && [ -f $T/seed/t1/bases/C/tree.manifest ] && [ -f $T/seed/t1/bases/C/base.btrfs.zst ] && [ -f $T/seed/t1/bases/C/base.from-B.btrfs.zst ]"
check "fetch: what it made passes materialize's complete_base" "python3 -I -c '
import importlib.machinery, importlib.util, sys
sys.path.insert(0, sys.argv[1] + \"/scripts\")
l = importlib.machinery.SourceFileLoader(\"materialize\", sys.argv[1] + \"/scripts/materialize\")
s = importlib.util.spec_from_loader(\"materialize\", l); m = importlib.util.module_from_spec(s); l.exec_module(m)
m.complete_base(sys.argv[2], \"t1\", \"C\")' $P $T/seed"
fetch
check "fetch again: not downloaded again, same parent" "grep -q 'not downloaded again' $T/fout && [ \"\$(tail -n 1 $T/fout)\" = parent=C ]"
rm -rf "$T/seed"
# a stream with a flipped byte
cp "$T/gh/base-t1-C/base.btrfs.zst" "$T/good.zst"
printf 'X' | dd of="$T/gh/base-t1-C/base.btrfs.zst" bs=1 seek=10 conv=notrunc 2>/dev/null
rc=0; fetch || rc=$?
check "fetch: a stream that is not the channel's sha256 is refused, nothing left behind" "[ $rc != 0 ] && grep -q 'differ from the channel' $T/fout && [ -z \"\$(ls $T/seed/t1/bases 2>/dev/null)\" ]"
cp "$T/good.zst" "$T/gh/base-t1-C/base.btrfs.zst"
# a tampered channel
cp "$T/gh/channel-t1-stable/channel.json" "$T/chan.good"
sed -i 's/"serial": 3/"serial": 4/' "$T/gh/channel-t1-stable/channel.json"
rc=0; fetch || rc=$?
check "fetch: a channel that does not verify is refused" "[ $rc != 0 ] && grep -q 'signature' $T/fout && [ -z \"\$(ls $T/seed/t1/bases 2>/dev/null)\" ]"
cp "$T/chan.good" "$T/gh/channel-t1-stable/channel.json"
# no channel at all
rc=0; python3 -I "$P/scripts/channel" fetch t1 --artifacts "$T/seed2" --keys "$T/keys" --download-base "file://$T/nowhere" > "$T/fout" 2>&1 || rc=$?
check "fetch: no channel yet: no parent, no failure" "[ $rc = 0 ] && [ \"\$(tail -n 1 $T/fout)\" = parent= ]"
# the published tag is for the target
rc=0; python3 -I "$P/scripts/channel" fetch t2 --artifacts "$T/seed3" --keys "$T/keys" --download-base "file://$T/nowhere" > "$T/fout" 2>&1 || rc=$?
check "fetch: another target has its own channel" "[ $rc = 0 ] && [ \"\$(tail -n 1 $T/fout)\" = parent= ]"

echo "$fails failed"
[ "$fails" = 0 ]
