#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
# The desktop's common stage installs what every system needs (stages/glassine-base:
# /run/base) together with what only the desktop needs (stages/glassine-common:
# /run/common) in one apk transaction, with glassine-common's lock as the whole set.
# One transaction, not a stage on top of glassine-base: apk runs the packages' account
# scripts in the order of the transaction, so two transactions give the system accounts
# other user and group IDs (and dbus's launch helper the wrong group), and an installed
# system's files in /var would change their owners with the next base.
# /run/stage is a tmpfs, put together here for scripts/apk-stage.sh.
set -eu
cp /run/common/lock* /run/stage/
cat /run/base/packages /run/common/packages > /run/stage/packages
mkdir /run/stage/rootfs
cp -R /run/base/rootfs/. /run/common/rootfs/. /run/stage/rootfs/
sh /run/apk-stage.sh
