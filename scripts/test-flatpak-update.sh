#!/bin/sh
# Host test of the hourly Flatpak job (stages/glassine-common/rootfs/etc/periodic/hourly/
# glassine-flatpak-update): the policy word, the interval, the network check, and what
# each mode runs. flatpak and nm-online are stand-ins that log their command line.
set -u
cd "$(dirname "$0")/.."
JOB=$PWD/stages/glassine-common/rootfs/etc/periodic/hourly/glassine-flatpak-update
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/state"
cat > "$T/bin/flatpak" <<'EOT'
#!/bin/sh
echo "$*" >> "$T/ran"
case "$1" in
	remotes) echo flathub ;;
	remote-ls) printf 'org.example.One\norg.example.Two\norg.example.One\n' ;;
	update|uninstall) exit ${FP_FAIL:-0} ;;
esac
EOT
printf '#!/bin/sh\n[ -z "${NO_NET:-}" ]\n' > "$T/bin/nm-online"
chmod +x "$T/bin/"*
export T PATH="$T/bin:$PATH" GLASSINE_FLATPAK_UPDATES_CONF="$T/conf" GLASSINE_FLATPAK_STATE="$T/state" \
	GLASSINE_FLATPAK_PENDING="$T/lib/pending" GLASSINE_FLATPAK_LOG="$T/log"
F=0
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; F=$((F+1)); fi; }
fresh() { rm -f "$T/ran" "$T/state/.glassine-last-update" "$T/conf" "$T/log"; [ -z "${1:-}" ] || printf '%s\n' "$1" > "$T/conf"; unset NO_NET FP_FAIL; }
ran() { grep -q "$1" "$T/ran" 2>/dev/null; }

fresh;     sh "$JOB"
ok "no file: automatic (update, clean up, stamp)" "ran '^update --system' && ran '^uninstall --system --unused' && [ -f $T/state/.glassine-last-update ]"
fresh automatic; sh "$JOB"
ok "automatic: updates" "ran '^update --system'"
fresh garbage;   sh "$JOB"
ok "an unknown word is automatic" "ran '^update --system'"
fresh off;       sh "$JOB"
ok "off: nothing runs, no stamp" "[ ! -e $T/ran ] && [ ! -e $T/state/.glassine-last-update ]"
mkdir -p "$T/lib"; echo stale > "$T/lib/pending"; sh "$JOB"
ok "off: a stale pending list goes" "[ ! -e $T/lib/pending ]"
fresh notify;    sh "$JOB"
ok "notify: nothing installed or removed" "ran '^remote-ls --system --updates' && ! ran '^update' && ! ran '^uninstall'"
ok "notify: the list is sorted, without duplicates" "[ \"\$(cat $T/lib/pending)\" = 'org.example.One
org.example.Two' ] && [ ! -e $T/lib/pending.new ]"
ok "notify: stamped" "[ -f $T/state/.glassine-last-update ]"
echo notify > "$T/conf"; sed -i 's/^/ /' "$T/conf"; rm -f "$T/state/.glassine-last-update" "$T/ran"; sh "$JOB"
ok "the word may have blanks around it" "ran '^remote-ls'"
fresh automatic; echo old > "$T/lib/pending"; sh "$JOB"
ok "automatic: a notify list is cleared after a good update" "[ ! -e $T/lib/pending ]"
touch "$T/state/.glassine-last-update"; rm -f "$T/ran"; sh "$JOB"
ok "inside the interval: nothing runs" "! ran '^update'"
touch -d '21 hours ago' "$T/state/.glassine-last-update"; sh "$JOB"
ok "past the interval: runs again" "ran '^update'"
fresh automatic; NO_NET=1 sh "$JOB"
ok "no network: nothing runs" "! ran '^update'"
fresh automatic; FP_FAIL=1 sh "$JOB"
ok "a failed update: no stamp (tries again next hour)" "[ ! -e $T/state/.glassine-last-update ]"
echo "$F failed"; [ "$F" = 0 ]
