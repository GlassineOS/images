#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# glassine-preload ends by itself: OpenRC must not count it as crashed, or the health check
# refuses a new kernel (glassine-bootimg's "crashed:"). In a container with OpenRC.
set -eu
P=$(cd "$(dirname "$0")/.." && pwd)/stages/device-tolino-vision3hd/rootfs
docker run --rm --init -v "$P:/p:ro" "alpine:${ALPINE:-3.24}" sh -euc '
	apk add -q openrc
	mkdir -p /run/openrc /usr/libexec; touch /run/openrc/softlevel
	cp /p/etc/init.d/glassine-preload /etc/init.d/
	cp /p/usr/libexec/glassine-preload /usr/libexec/
	# OpenRC passes only what it is told to
	echo "rc_env_allow=\"GLASSINE_PRELOAD_WAIT\"" >> /etc/rc.conf; export GLASSINE_PRELOAD_WAIT=2
	rc-service glassine-preload start
	pgrep -f "libexec/[g]lassine-preload" >/dev/null || { echo "FAIL it does not run"; exit 1; }
	for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -f "libexec/[g]lassine-preload" >/dev/null || break; sleep 1; done
	pgrep -f "libexec/[g]lassine-preload" >/dev/null && { echo "FAIL it does not end"; exit 1; }
	s=$(rc-service glassine-preload status 2>&1) || true
	case $s in *started*) echo "ok   ended by itself, not crashed" ;; *) echo "FAIL $s"; exit 1 ;; esac'
