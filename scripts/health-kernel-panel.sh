#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# A device whose panel the kernel drives (kind=epd, panel=kernel in
# /etc/glassine/display.conf: the Reader) has no panel daemon, but the desktop's health
# check asks for one unless kind=drm, so no deployment would ever be accepted. This adds
# the missing case to the package's file (a configuration file under /etc). Fails when
# the file doesn't look as expected: drop this once the package knows panel=kernel
# (GlassineOS/shell).
set -eu
F=${1:-/etc/glassine-bootimg/health.d/40-glassine-desktop}
[ -f "$F" ] || { echo "health-kernel-panel.sh: no $F" >&2; exit 1; }
[ "$(grep -c '^panel=1; .* = drm \] && panel=$' "$F")" = 1 ] \
	|| { echo "health-kernel-panel.sh: $F: not the line this changes" >&2; exit 1; }
sed -i '/^panel=1; .* = drm \] && panel=$/a\
[ "$(sed -n '\''s/^panel=//p'\'' /etc/glassine/display.conf 2>/dev/null | tail -n 1)" = kernel ] \&\& panel=' "$F"
grep -q '= kernel \] && panel=$' "$F" || { echo "health-kernel-panel.sh: $F: not changed" >&2; exit 1; }
