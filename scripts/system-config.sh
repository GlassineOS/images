#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# The system settings every GlassineOS base has, in files a package owns (so a RUN, not
# rootfs/). Run by the glassine-base and glassine-common stages.
set -eu
# A base boots as a deployment (GlassineOS/boot's docs/boot.md, "Deployments layout"):
# its `/` is a read-only bind of the deployment's overlay, and OpenRC remounts `/`
# read-write unless fstab says otherwise. `bind,ro` keeps that bind read-only and leaves
# the read-write binds below it (/etc, /var) alone. alpine-baselayout owns the file (a
# protected configuration file, so apk never replaces it).
# /tmp is a tmpfs: `/` is read-only, and only /etc, /var, /usr/local and /opt are bound
# writable, so without it nothing could write a temporary file.
printf '%s\n' 'overlay / overlay bind,ro 0 0' 'tmpfs /tmp tmpfs nosuid,nodev,mode=1777 0 0' > /etc/fstab
# OpenRC starts and stops services in parallel: on the Note Air a restart reaches the
# new system's shell ~10 s sooner and a cold start ~6.5 s sooner than one by one, with
# the same services up. openrc owns the file (protected); fails if the setting is not
# where openrc's rc.conf keeps it.
sed -i 's/^#rc_parallel="NO"$/rc_parallel="YES"/' /etc/rc.conf
grep -qx 'rc_parallel="YES"' /etc/rc.conf
# busybox-openrc's klogd service runs as the account klogd. busybox 1.37.0-r32 (Alpine,
# 2026-12-01) makes it itself; r31 and before did not, so make it only where it's missing
# (the same system account either way: -S, no home, nologin, group klogd)
getent group klogd >/dev/null || addgroup -S klogd
getent passwd klogd >/dev/null || adduser -S -D -H -h /dev/null -s /sbin/nologin -G klogd -g klogd klogd
