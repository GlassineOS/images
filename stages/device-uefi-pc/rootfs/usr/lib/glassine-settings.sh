# SPDX-License-Identifier: GPL-2.0-or-later
# shellcheck shell=sh
# The language and keyboard layout a PC starts with: the ids the installer offers
# (GlassineOS/installer devices/uefi-pc.toml, choices language and keyboard) and what
# each one sets. Sourced by the glassine-settings service (the installed system) and
# by the installer drive's session (images drive/glassine-drive), so both read one list.
#
#   gs_languages / gs_keyboards   "ID NAME" per line, in the order offered
#   gs_lang ID                    the LANG value of a language id (empty: unknown)
#   gs_keymap ID                  the console keymap file of a keyboard id (empty: unknown)
#   gs_load_keymap ID             loads that keymap on the console now
#   gs_record FILE                the settings record FILE's keys as K=V lines, when it
#                                 is valid (GlassineOS/boot docs/boot-partition.md, "The
#                                 settings record"); nothing otherwise, exit 1

gs_languages() {
	cat <<'L'
en-us English (US)
en-gb English (UK)
de Deutsch
fr Français
es Español
L
}

gs_keyboards() {
	cat <<'K'
en-us English (US)
en-gb English (UK)
de German
fr French (AZERTY)
es Spanish
K
}

gs_lang() {
	case $1 in
	en-us) echo en_US.UTF-8 ;;
	en-gb) echo en_GB.UTF-8 ;;
	de) echo de_DE.UTF-8 ;;
	fr) echo fr_FR.UTF-8 ;;
	es) echo es_ES.UTF-8 ;;
	*) return 1 ;;
	esac
}

# busybox's binary keymaps (kbd-bkeymaps)
gs_keymap() {
	case $1 in
	en-us) _m=us ;;
	en-gb) _m=gb ;;
	de | fr | es) _m=$1 ;;
	*) return 1 ;;
	esac
	echo "/usr/share/bkeymaps/$_m/$_m.bmap.gz"
}

gs_load_keymap() {
	_k=$(gs_keymap "$1") && [ -r "$_k" ] || return 1
	zcat "$_k" | loadkmap
}

gs_record() {
	[ -f "$1" ] || return 1
	_n=$(wc -l < "$1")
	[ "$_n" -ge 2 ] || return 1
	_want=$(tail -n 1 "$1")
	_got=check=$(head -n $((_n - 1)) "$1" | sha256sum | cut -d' ' -f1)
	[ "$_want" = "$_got" ] && [ "$(head -n 1 "$1")" = format=1 ] || return 1
	head -n $((_n - 1)) "$1" | grep '^[a-z][a-z0-9_-]*='
}
