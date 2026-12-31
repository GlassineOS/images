# syntax=docker/dockerfile:1
# check=skip=FromPlatformFlagConstDisallowed
# SPDX-License-Identifier: GPL-2.0-or-later
# The root file system of a GlassineOS base, as a chain of stages (GlassineOS/hub#8):
#
#   alpine → glassine-common → desktop → eink → device-<name> → finish → validation → base-export
#   alpine → glassine-base → reader → device-<name> → finish → …                  (32-bit ARM)
#
# Each stage installs exactly the versions stages/<stage>/lock names, then compares the
# whole installed set with the lock and fails if they differ or if a locked version is
# no longer offered (scripts/apk-stage.sh; scripts/lock.sh refreshes the locks, and only
# a refresh moves a version). The pins never reach /etc/apk/world, which holds the plain
# names of stages/<stage>/packages, so live upgrades move on from the locked versions.
#
#   docker buildx build --platform linux/arm64 -o type=tar,dest=base.tar .
#
# builds the default device's tree. DEVICE picks another device-<name> stage, and
# --platform the architecture: the Note Air's stages are arm64's, the generic UEFI PC's
# (DEVICE=uefi-pc, --platform linux/amd64) x86-64's; a stage locks each architecture it
# builds for apart (lock for arm64, lock.x86_64). The kernel
# and device-tree stages come first and build only when a --target asks for them; base-export
# stays the last stage, so it is what a build without --target makes.
ARG ALPINE=alpine:3.24
ARG DEVICE=onyx-noteair

# ---------------------------------------------------------------------------------------
# Kernel artifacts, to GlassineOS/boot's docs/kernel-artifacts.md, independent of the
# root file system's stages below:
#
#   linux-<soc>-src + firmware-<soc> → kernel-<soc> → kernel-export   modules/<release>/
#   dtb-src → dtb → dtb-export                                         boot/dtb/<device>@<id>.*
#
#   docker buildx build --platform linux/arm64 --target kernel-export -o type=local,dest=out .
#   docker buildx build --platform linux/arm64 --target dtb-export -o type=local,dest=out .
#
# The compiler is the amd64 kernel-build image (GlassineOS/builders), pinned by its amd64
# manifest digest; that reference goes into the release (cfg6). On an arm64 computer it runs
# through QEMU (hence the constant --platform, and the lint check skipped above). The
# kernel compiles in a cache mount, so a small source change rebuilds only what it touches;
# an empty cache gives the same result. The mount's id is KCACHE, a dash and the builder's
# digest, so a new builder starts from an empty mount. The builder is only ever named by
# these two (no combined argument to override), so the mount's id always follows it.
ARG KERNEL_BUILD_IMAGE=ghcr.io/glassineos/kernel-build
ARG KERNEL_BUILD_DIGEST=sha256:ff546bc6cc2071c50738a8881c88997645e10b4e11019eebca86e553ae84f3b3
ARG LINUX=https://github.com/GlassineOS/linux
# Each git input's commit has the branch it follows on the line above it, as
# "# branch: <name>" (the pins, read by scripts/glassine_pins.py).
# branch: glassine/sdm660-7.4
ARG LINUX_SDM660=534ae65b352539dfa33cb449acfd52ddddcefc2f
# the commit device trees build from: a fixed tree ships without a new kernel
# branch: glassine/sdm660-7.4
ARG DTB_COMMIT=534ae65b352539dfa33cb449acfd52ddddcefc2f
ARG KERNEL=sdm660
# The 32-bit ARM kernel of kernel-imx6sl, and its device trees (no tree commit of their
# own yet)
# branch: glassine/imx6sl-7.1
ARG LINUX_IMX6SL=5af880c1d9fb90d668f1f1358e9687195f44c470
ARG LINUX_FIRMWARE=https://gitlab.com/kernel-firmware/linux-firmware/-/raw/20250509
# the radio rules (32-bit ARM's kernel; a PC's come with its firmware packages)
ARG WIRELESS_REGDB=https://git.kernel.org/pub/scm/linux/kernel/git/wens/wireless-regdb.git/plain
ARG WIRELESS_REGDB_TAG=master-2025-10-07
# the license texts of the PC kernel's linux-firmware packages: upstream's repository at
# the tag of the packages' version (kernel-package.sh fails when the two differ) and that
# tag's commit, and the two Raspberry Pi sources Alpine adds to brcm/ and cypress/, at
# the commits its linux-firmware APKBUILD pins
ARG LINUX_FIRMWARE_GIT=https://gitlab.com/kernel-firmware/linux-firmware.git
ARG LINUX_FIRMWARE_TAG=20260519
ARG LINUX_FIRMWARE_TAG_COMMIT=d962a6a309b78778f458dc94713845eee105be14
ARG RPI_BLUEZ_FIRMWARE=https://raw.githubusercontent.com/RPi-Distro/bluez-firmware/cdf61dc691a49ff01a124752bd04194907f0f9cd
ARG RPI_FIRMWARE_NONFREE=https://raw.githubusercontent.com/RPi-Distro/firmware-nonfree/9794282eb9f4a2de1f23b41a738926740e975d83
# GlassineOS/boot: the initramfs and the boot image packer
ARG BOOT=https://github.com/GlassineOS/boot
# branch: main
ARG BOOT_COMMIT=6d88d60225f086d70d39244ae58fca505585ca65
# the same for 32-bit ARM, a pin of its own: moving it moves no other device's images
# branch: main
ARG BOOT_COMMIT_ARMV7=084b9c8dfc0e2e59ef6e6e755a9933f54c9f0788
# GlassineOS/installer: the device descriptions, for what a device stage derives from its
# own (the UEFI PC's keep_updates; a device with a package derives in the package). The
# same commit as scripts/test-pc-release-qemu.installer (the installer the PC release is
# installed with in CI); move both together.
ARG INSTALLER=https://github.com/GlassineOS/installer
# No "# branch:" line: only device-uefi-pc reads it, no export scripts/build makes, so
# it isn't one of the build's git inputs (a base records it as arg.INSTALLER_COMMIT).
# At least 02b4429 (description format 5: keep_updates).
ARG INSTALLER_COMMIT=2ca9eb38d693bc9fb6cbafa521027e97bdabf066
# glassine-readerwrite, the program in an e-reader's memory system: the installer
# repository again, pinned on its own so that the other use of it (above) doesn't move
# branch: main
ARG READERWRITE_COMMIT=9ae267693d3815ef47c9a9784ee3c695e0f28f04
# the Rust toolchain it is built with (the installer's own version), cross-compiling
ARG RUST=rust:1.99-alpine3.24@sha256:44819b27be4c97b0e4d7203bd2e02c4820f97700211b6a37fb4c246a2de59383

# The source at the pinned commit, with a shallow .git (one commit: the build checks it
# is that commit, unchanged). BuildKit's own git source would fetch the whole history
# for a commit id. scripts/git-fetch.sh limits the time of each fetch and tries again on
# network failures, and keeps the repository's objects in a cache mount, so a later
# commit transfers only what it adds.
FROM --platform=linux/amd64 ${KERNEL_BUILD_IMAGE}@${KERNEL_BUILD_DIGEST} AS linux-sdm660-src
ARG LINUX LINUX_SDM660
RUN --mount=type=bind,source=scripts/git-fetch.sh,target=/run/git-fetch.sh \
    --mount=type=cache,id=glassine-src-linux,target=/cache/git,sharing=locked \
    sh /run/git-fetch.sh linux-sdm660-src "$LINUX" "$LINUX_SDM660" /src/linux /cache/git
WORKDIR /src/linux

# Firmware the sdm660 kernel depends on, from linux-firmware (redistributable; never
# vendor files): the Adreno 5xx CP microcode, whose PFP carries the marker the driver
# needs for its multiple rings and preemption, and the WCN3990's ath10k firmware file
# (firmware-5.bin: the features and interface versions ath10k uses; the WLAN firmware
# itself runs on the modem and comes from the device).
FROM scratch AS firmware-sdm660
ARG LINUX_FIRMWARE
ADD --checksum=sha256:7ab3cd917e1f875f6a8387f8bc5efcf11ce9c88542ef2fc3cbda7d4b7b163286 \
    ${LINUX_FIRMWARE}/qcom/a530_pfp.fw /qcom/a530_pfp.fw
ADD --checksum=sha256:6419f35956ec7307af83723fedfba752520bacd8389eda0d0120e185e4cb1d3f \
    ${LINUX_FIRMWARE}/qcom/a530_pm4.fw /qcom/a530_pm4.fw
ADD --checksum=sha256:be904cd28cb292b80cdb6cf412ab0d9159d431671e987ad433c1f62e0988a9bc \
    ${LINUX_FIRMWARE}/LICENSE.qcom /LICENSE.qcom
ADD --checksum=sha256:fef6539e0127579536bc977be57a90d018b83f2931fedc3a8870fbe38d6c4127 \
    ${LINUX_FIRMWARE}/ath10k/WCN3990/hw1.0/firmware-5.bin /ath10k/WCN3990/hw1.0/firmware-5.bin
ADD --checksum=sha256:337a55102138d7baa143ee4a4c6c91693e0113fece35d380b2a12109e8c23b3f \
    ${LINUX_FIRMWARE}/LICENSE.QualcommAtheros_ath10k /LICENSE.QualcommAtheros_ath10k

# The kernel for SoCs of the sdm660 family: compiled once for every device whose target
# names kernel=sdm660, with the firmware it needs. It names no device tree: those are
# built by the dtb stage and paired with a kernel by a device's select record.
FROM --platform=linux/amd64 ${KERNEL_BUILD_IMAGE}@${KERNEL_BUILD_DIGEST} AS kernel-sdm660
ARG KERNEL_BUILD_IMAGE KERNEL_BUILD_DIGEST LINUX LINUX_SDM660
ARG KCACHE=kernel-sdm660
ARG JOBS
RUN --mount=type=bind,from=linux-sdm660-src,source=/src/linux,target=/src/linux \
    --mount=type=bind,source=stages/kernel-sdm660,target=/run/stage \
    --mount=type=bind,from=firmware-sdm660,target=/run/firmware \
    --mount=type=bind,source=scripts/kernel-features,target=/run/features \
    --mount=type=bind,source=scripts/kernel.sh,target=/run/kernel.sh \
    --mount=type=cache,id=${KCACHE}-${KERNEL_BUILD_DIGEST},target=/cache,sharing=locked \
    REPO=$LINUX COMMIT=$LINUX_SDM660 BUILDER=$KERNEL_BUILD_IMAGE@$KERNEL_BUILD_DIGEST JOBS=$JOBS sh /run/kernel.sh build

# The licenses of the PC kernel's firmware (decision 0016: firmware published for
# redistribution ships with its license). Alpine's linux-firmware subpackages carry the
# firmware but no license file, so they come from upstream at the packages' own tag:
# WHENCE (which license covers which file) and every license file at the top of the
# tree, about 1 MB. One shallow fetch without file contents, then only those files
# (GitLab limits its raw file downloads, so one ADD each would be refused); the tag must
# be the pinned commit. Alpine replaces or adds Raspberry Pi files in brcm/ and cypress/
# (Broadcom, Cypress and Synaptics licenses); their terms are in the Debian copyright
# files of the two sources, at the commits Alpine pins, each by its checksum.
# kernel-package.sh puts them all in the kernel's firmware/. Fetched on the build
# computer's own platform, as boot-src; the files are the same on every platform.
FROM --platform=$BUILDPLATFORM ${ALPINE} AS firmware-licenses-pc
ARG LINUX_FIRMWARE_GIT LINUX_FIRMWARE_TAG LINUX_FIRMWARE_TAG_COMMIT
RUN apk add -q --no-cache git && git init -q /src && cd /src \
    && git sparse-checkout set --no-cone /WHENCE '/LICEN*' \
    && n=1 && until timeout 600 git -c protocol.version=2 fetch -q --depth=1 --filter=blob:none \
            "$LINUX_FIRMWARE_GIT" "refs/tags/$LINUX_FIRMWARE_TAG" \
        && test "$(git rev-parse 'FETCH_HEAD^{commit}')" = "$LINUX_FIRMWARE_TAG_COMMIT" \
        && timeout 600 git -c advice.detachedHead=false checkout -q FETCH_HEAD; do \
        [ "$n" -lt 4 ] || { echo "firmware-licenses-pc: no tag $LINUX_FIRMWARE_TAG at $LINUX_FIRMWARE_TAG_COMMIT from $LINUX_FIRMWARE_GIT" >&2; exit 1; }; \
        sleep $((15 * n)); n=$((n + 1)); done \
    && test "$(git rev-parse HEAD)" = "$LINUX_FIRMWARE_TAG_COMMIT" \
    && mkdir /out && cp WHENCE LICEN* /out/ \
    && echo "firmware-licenses-pc: $(ls /out | wc -l) files from $LINUX_FIRMWARE_TAG"
ARG RPI_BLUEZ_FIRMWARE RPI_FIRMWARE_NONFREE
ADD --checksum=sha256:5f6acad870790f7e23150a30cab85c643f926266bf16e6a63acbde4257b957d4 \
    ${RPI_BLUEZ_FIRMWARE}/debian/copyright /out/copyright.rpi-bluez-firmware
ADD --checksum=sha256:0bbfd2c3ec95c4ec047923243ed647026e1cbe26d18d3e632361c81753506e23 \
    ${RPI_FIRMWARE_NONFREE}/debian/copyright /out/copyright.rpi-firmware-nonfree

# The kernel of a generic x86-64 PC (KERNEL=stable, --platform linux/amd64): Alpine's
# linux-stable, installed as a package at the version stages/kernel-stable/lock.x86_64 names,
# not compiled here, with the linux-firmware packages for common PC hardware and the CPU
# microcode. Its tree is the shape kernel-export's contract gives a device's modules
# subvolume (modules/<release>/: the modules and depmod's files, firmware/ with the
# packages' firmware and its licenses, kernel.manifest), with the EFI-stub image as
# vmlinuz and the early microcode archives in microcode/. From the Alpine image itself
# (the kernel is Alpine's; the alpine stage, with our repository, comes later in this
# file).
FROM ${ALPINE} AS kernel-stable
ARG LOCK=check
RUN --mount=type=bind,source=stages/kernel-stable,target=/run/stage \
    --mount=type=bind,source=scripts/apk-stage.sh,target=/run/apk-stage.sh \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    LOCK=$LOCK sh /run/apk-stage.sh
# A lock refresh (LOCK=refresh) only records what the stage installed: the newest
# packages, whose firmware may not be the licenses' tag yet (scripts/lock.sh moves the
# tag afterwards, scripts/kernel-lock.sh), so the tree is laid out only on a check build.
ARG LINUX_FIRMWARE_TAG
RUN --mount=type=bind,source=scripts/kernel-package.sh,target=/run/kernel-package.sh \
    --mount=type=bind,source=scripts/kernel-features,target=/run/features \
    --mount=type=bind,from=firmware-licenses-pc,source=/out,target=/run/firmware-licenses \
    if [ "$LOCK" = refresh ]; then mkdir -p /out; \
    else FIRMWARE_TAG=$LINUX_FIRMWARE_TAG sh /run/kernel-package.sh linux-stable /boot/vmlinuz-stable; fi

# ---------------------------------------------------------------------------------------
# 32-bit ARM (targets whose arch is armv7). The same registry exports under the same
# names; where the stage differs from the arm64 one it is <export>-armv7, which
# scripts/glassine_pins.py picks by the target's architecture (export_stage):
#
#   linux-imx6sl-src + firmware-imx6sl → kernel-imx6sl → kernel-export (KERNEL=imx6sl)
#   linux-imx6sl-src → dtb-armv7 → dtb-export-armv7
#   initramfs-armv7 → initramfs-export-armv7
#   kernel-export + dtb-export-armv7 + initramfs-export-armv7 → boot-armv7 → boot-export-armv7
FROM --platform=linux/amd64 ${KERNEL_BUILD_IMAGE}@${KERNEL_BUILD_DIGEST} AS linux-imx6sl-src
ARG LINUX LINUX_IMX6SL
RUN --mount=type=bind,source=scripts/git-fetch.sh,target=/run/git-fetch.sh \
    --mount=type=cache,id=glassine-src-linux,target=/cache/git,sharing=locked \
    sh /run/git-fetch.sh linux-imx6sl-src "$LINUX" "$LINUX_IMX6SL" /src/linux /cache/git
WORKDIR /src/linux

# The kernel-build image has no 32-bit ARM compiler. It comes from Debian at the snapshot
# the builder image itself was made from, so it matches the image's gcc and two builds
# install the same one (the compiler and linker versions are in .config, so in cfg6).
# GlassineOS/builders should take it over.
FROM --platform=linux/amd64 ${KERNEL_BUILD_IMAGE}@${KERNEL_BUILD_DIGEST} AS kernel-build-armv7
ARG ARM_SNAPSHOT=20261104T212339Z
RUN printf 'Types: deb\nURIs: http://snapshot.debian.org/archive/debian/%s\nSuites: trixie\nComponents: main\nSigned-By: /usr/share/keyrings/debian-archive-keyring.pgp\nCheck-Valid-Until: no\n' \
        "$ARM_SNAPSHOT" > /etc/apt/sources.list.d/debian.sources \
    && n=1 && until apt-get -q update -o Acquire::Retries=3 \
        && apt-get -q install -y -o Acquire::Retries=3 --no-install-recommends gcc-arm-linux-gnueabihf; do \
        [ "$n" -lt 4 ] || exit 1; sleep $((15 * n)); n=$((n + 1)); done \
    && rm -rf /var/lib/apt/lists/*

# Firmware the imx6sl kernel needs, from linux-firmware (redistributable; never vendor
# files) and wireless-regdb: the BCM43362's, under the names its driver asks for, and the
# radio rules. The board settings are the ones linux-firmware gives the Tolino Shine 2 HD;
# the Vision 3 HD's own differ in four values (antenna gain, a detection threshold, spur
# avoidance, an id). Networks were found with them on the device on 2026-12-26; range and
# speed weren't measured. The panel controller's waveform belongs to the unit: not here.
FROM scratch AS firmware-imx6sl
ARG LINUX_FIRMWARE WIRELESS_REGDB WIRELESS_REGDB_TAG
ADD --checksum=sha256:24e9c2eb18628f855e8d9453cdef2cf66ba06ee0dcfa9c664adce144e7ca2c5f \
    ${LINUX_FIRMWARE}/cypress/cyfmac43362-sdio.bin /brcm/brcmfmac43362-sdio.bin
ADD --checksum=sha256:e23ece8361347bddf9cd1045df570ce35b9aaa2427508814a1547bd145911944 \
    ${LINUX_FIRMWARE}/brcm/brcmfmac43362-sdio.WC121.txt /brcm/brcmfmac43362-sdio.kobo,tolino-vision3hd.txt
ADD --checksum=sha256:ae0db6cc4db33941148df0f67de53e76a77b1b5a46b3165edb7040aa2750015f \
    ${LINUX_FIRMWARE}/LICENCE.cypress /LICENCE.cypress
ADD --checksum=sha256:b16056fc91b82a0e3e8de8f86c2dac98201aa9dc3cbd33e8d38f1b087fcec30d \
    ${LINUX_FIRMWARE}/LICENCE.broadcom_bcm43xx /LICENCE.broadcom_bcm43xx
ADD --checksum=sha256:5560f4f0fdac7d1bb2adf8d4d083f39e3bee5ba55192feadadc091df55a813eb \
    ${WIRELESS_REGDB}/regulatory.db?h=${WIRELESS_REGDB_TAG} /regulatory.db
ADD --checksum=sha256:5dd27969661bed1e021ce435f535a53f201705bda14c2dba0db6353d1cdc6fff \
    ${WIRELESS_REGDB}/regulatory.db.p7s?h=${WIRELESS_REGDB_TAG} /regulatory.db.p7s
ADD --checksum=sha256:678b0df753c86198fc496d1f1033429bbd57f101472132ee7eaaf9f5e0a7fae1 \
    ${WIRELESS_REGDB}/LICENSE?h=${WIRELESS_REGDB_TAG} /LICENSE.wireless-regdb

FROM kernel-build-armv7 AS kernel-imx6sl
ARG KERNEL_BUILD_IMAGE KERNEL_BUILD_DIGEST LINUX LINUX_IMX6SL
ARG KCACHE=kernel-imx6sl
ARG JOBS
RUN --mount=type=bind,from=linux-imx6sl-src,source=/src/linux,target=/src/linux \
    --mount=type=bind,source=stages/kernel-imx6sl,target=/run/stage \
    --mount=type=bind,from=firmware-imx6sl,target=/run/firmware \
    --mount=type=bind,source=scripts/kernel-features,target=/run/features \
    --mount=type=bind,source=scripts/kernel-arm.sh,target=/run/kernel-arm.sh \
    --mount=type=cache,id=${KCACHE}-${KERNEL_BUILD_DIGEST},target=/cache,sharing=locked \
    REPO=$LINUX COMMIT=$LINUX_IMX6SL BUILDER=$KERNEL_BUILD_IMAGE@$KERNEL_BUILD_DIGEST JOBS=$JOBS sh /run/kernel-arm.sh build

# The 32-bit recovery's kernel (docs/recovery.md): kernel-imx6sl's source and commit,
# everything built in, no modules, no firmware, the zImage an EFI stub. Its own script
# and cache mount, so kernel-imx6sl's key and objects stay as they are.
FROM kernel-build-armv7 AS kernel-imx6slrecovery
ARG KERNEL_BUILD_IMAGE KERNEL_BUILD_DIGEST LINUX LINUX_IMX6SL
ARG RKCACHE=kernel-imx6slrecovery
ARG JOBS
RUN --mount=type=bind,from=linux-imx6sl-src,source=/src/linux,target=/src/linux \
    --mount=type=bind,source=stages/kernel-imx6slrecovery,target=/run/stage \
    --mount=type=bind,source=scripts/kernel-features,target=/run/features \
    --mount=type=bind,source=scripts/kernel-arm-recovery.sh,target=/run/kernel.sh \
    --mount=type=cache,id=${RKCACHE}-${KERNEL_BUILD_DIGEST},target=/cache,sharing=locked \
    REPO=$LINUX COMMIT=$LINUX_IMX6SL BUILDER=$KERNEL_BUILD_IMAGE@$KERNEL_BUILD_DIGEST JOBS=$JOBS sh /run/kernel.sh build

FROM kernel-${KERNEL} AS kernel
FROM scratch AS kernel-export
COPY --from=kernel /out/ /

# The recovery's kernel (docs/recovery.md; GlassineOS/boot spec 008, FR-014): the same
# source and commit, the system kernel's configuration with nothing as a module and what
# the recovery needs built in (stages/kernel-<KERNEL>recovery), and no firmware. Its
# export is modules/<release>/ with Image.gz, modules.builtin and kernel.manifest, read
# only by the recovery's boot image. Its own cache mount (RKCACHE), so the two kernels
# don't evict each other's objects.
FROM --platform=linux/amd64 ${KERNEL_BUILD_IMAGE}@${KERNEL_BUILD_DIGEST} AS kernel-sdm660recovery
ARG KERNEL_BUILD_IMAGE KERNEL_BUILD_DIGEST LINUX LINUX_SDM660
ARG RKCACHE=kernel-sdm660recovery
ARG JOBS
RUN --mount=type=bind,from=linux-sdm660-src,source=/src/linux,target=/src/linux \
    --mount=type=bind,source=stages/kernel-sdm660recovery,target=/run/stage \
    --mount=type=tmpfs,target=/run/firmware \
    --mount=type=bind,source=scripts/kernel-features,target=/run/features \
    --mount=type=bind,source=scripts/kernel.sh,target=/run/kernel.sh \
    --mount=type=cache,id=${RKCACHE}-${KERNEL_BUILD_DIGEST},target=/cache,sharing=locked \
    REPO=$LINUX COMMIT=$LINUX_SDM660 BUILDER=$KERNEL_BUILD_IMAGE@$KERNEL_BUILD_DIGEST JOBS=$JOBS sh /run/kernel.sh build

FROM kernel-${KERNEL}recovery AS recovery-kernel
FROM scratch AS recovery-kernel-export
COPY --from=recovery-kernel /out/ /

# One device's tree, from DTB_COMMIT: the kernel's source, moved to that commit if it
# differs (a fixed tree ships without a new kernel).
FROM linux-sdm660-src AS dtb-src
ARG LINUX DTB_COMMIT
RUN --mount=type=bind,source=scripts/git-fetch.sh,target=/run/git-fetch.sh \
    --mount=type=cache,id=glassine-src-linux,target=/cache/git,sharing=locked \
    if [ "$(git rev-parse HEAD)" != "$DTB_COMMIT" ]; then \
        sh /run/git-fetch.sh dtb-src "$LINUX" "$DTB_COMMIT" /src/linux /cache/git; fi \
    && test "$(git rev-parse HEAD)" = "$DTB_COMMIT"

FROM --platform=linux/amd64 ${KERNEL_BUILD_IMAGE}@${KERNEL_BUILD_DIGEST} AS dtb
ARG LINUX DTB_COMMIT DEVICE JOBS
RUN --mount=type=bind,from=dtb-src,source=/src/linux,target=/src/linux \
    --mount=type=bind,source=targets/${DEVICE}/target,target=/run/target/target \
    --mount=type=bind,source=scripts/kernel.sh,target=/run/kernel.sh \
    REPO=$LINUX COMMIT=$DTB_COMMIT DEVICE=$DEVICE JOBS=$JOBS sh /run/kernel.sh dtb

FROM scratch AS dtb-export
COPY --from=dtb /out/ /
# ---------------------------------------------------------------------------------------
# 32-bit ARM's device tree and its export (the kernel's stages are above, before
# `kernel`, which names them).
# The device's tree as the source has it: the screen off and no VCOM voltage. A unit's own
# value is put in on the unit, never here.
FROM kernel-build-armv7 AS dtb-armv7
ARG LINUX LINUX_IMX6SL DEVICE KERNEL JOBS
RUN --mount=type=bind,from=linux-imx6sl-src,source=/src/linux,target=/src/linux \
    --mount=type=bind,source=stages/kernel-${KERNEL},target=/run/stage \
    --mount=type=bind,source=targets/${DEVICE}/target,target=/run/target/target \
    --mount=type=bind,source=scripts/kernel-arm.sh,target=/run/kernel-arm.sh \
    REPO=$LINUX COMMIT=$LINUX_IMX6SL DEVICE=$DEVICE JOBS=$JOBS sh /run/kernel-arm.sh dtb

FROM scratch AS dtb-export-armv7
COPY --from=dtb-armv7 /out/ /

# ---------------------------------------------------------------------------------------

# Alpine, its repositories, and ours (the key, the line, then glassine-keys, which owns
# both from here on and moves them along on an Alpine release change).
FROM ${ALPINE} AS alpine
ARG LOCK=check
# the whole folder: two keys while one takes over from the other (docs/artifacts.md)
COPY keys/ /etc/apk/keys/
RUN echo https://pkgs.glassine.org/alpine/v3.24/glassine >> /etc/apk/repositories
RUN --mount=type=bind,source=stages/alpine,target=/run/stage \
    --mount=type=bind,source=scripts/apk-stage.sh,target=/run/apk-stage.sh \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    LOCK=$LOCK sh /run/apk-stage.sh

# What every GlassineOS system has, desktop or Reader: the system, deployments, updates
# and the network (stages/glassine-base). The Reader builds on this stage; the desktop's
# own common stage below installs the same list with its own in one transaction.
FROM alpine AS glassine-base
ARG LOCK=check
RUN --mount=type=bind,source=stages/glassine-base,target=/run/stage \
    --mount=type=bind,source=scripts/apk-stage.sh,target=/run/apk-stage.sh \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    LOCK=$LOCK sh /run/apk-stage.sh
# dbus's launch helper (the package dbus-daemon-launch-helper) is setuid root for the group
# messagebus. apk looks that group up while it unpacks, and in this smaller transaction it
# can do so before dbus's own script has made the group: the file is then group root and
# the system bus can't start services (scripts/validate.sh checks). Unpacked again, it gets
# the group.
RUN --mount=type=cache,target=/var/cache/apk,sharing=locked \
    [ "$(stat -c %G /usr/libexec/dbus-daemon-launch-helper)" = messagebus ] \
    || apk fix -q --cache-dir /var/cache/apk dbus-daemon-launch-helper
RUN --mount=type=bind,source=scripts/system-config.sh,target=/run/system-config.sh \
    sh /run/system-config.sh
COPY stages/glassine-base/rootfs/ /

# What every desktop system has, whatever its display or device.
FROM alpine AS glassine-common
ARG LOCK=check
RUN --mount=type=bind,source=stages/glassine-base,target=/run/base \
    --mount=type=bind,source=stages/glassine-common,target=/run/common \
    --mount=type=tmpfs,target=/run/stage \
    --mount=type=bind,source=scripts/common-stage.sh,target=/run/common-stage.sh \
    --mount=type=bind,source=scripts/apk-stage.sh,target=/run/apk-stage.sh \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    LOCK=$LOCK sh /run/common-stage.sh
RUN --mount=type=bind,source=scripts/system-config.sh,target=/run/system-config.sh \
    sh /run/system-config.sh
COPY stages/glassine-base/rootfs/ /
COPY stages/glassine-common/rootfs/ /

# The desktop on any display: compositor, shell, Home, keyboard, settings, first-run setup,
# calendars and contacts, and the session started at boot. Nothing of a panel, a device or
# a display kind: which display the session draws on is the device stage's description
# (/etc/glassine/display.conf), and without one the session is the e-ink session.
FROM glassine-common AS desktop
ARG LOCK=check
RUN --mount=type=bind,source=stages/desktop,target=/run/stage \
    --mount=type=bind,source=scripts/apk-stage.sh,target=/run/apk-stage.sh \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    LOCK=$LOCK sh /run/apk-stage.sh
COPY stages/desktop/rootfs/ /
# The first-run setup's account (glassine-session runs the setup while there is no desktop
# user), the same on every device: the locked system account glassine-setup, which creates
# the person's account through doas. It is in /etc/passwd, which no package owns, so it is
# made here, not by a package, and only where it is missing (a system account: a deployment
# switch takes system accounts from the new base, so an existing machine gets this one
# without a clash, GlassineOS/boot docs/deployments.md "Account merge"). Each step may
# be run again: the account, its groups and its home are only made where missing.
RUN getent passwd glassine-setup >/dev/null || adduser -S -D -h /var/lib/glassine/setup-home -s /bin/sh -g "first-run setup" glassine-setup; \
    for g in input video audio seat; do id -nG glassine-setup | tr ' ' '\n' | grep -qx "$g" || addgroup glassine-setup $g; done; \
    install -d -o glassine-setup -m 700 /var/lib/glassine/setup-home

# Any e-ink device: the panel daemons the desktop's session starts (kind=epd, the default).
FROM desktop AS eink
ARG LOCK=check
RUN --mount=type=bind,source=stages/eink,target=/run/stage \
    --mount=type=bind,source=scripts/apk-stage.sh,target=/run/apk-stage.sh \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    LOCK=$LOCK sh /run/apk-stage.sh
COPY stages/eink/rootfs/ /

# Onyx Boox Note Air: its packages and system configuration only. The copied files must
# not belong to a package (apk-stage.sh checks), so a live upgrade never fights them.
FROM eink AS device-onyx-noteair
ARG LOCK=check
RUN --mount=type=bind,source=stages/device-onyx-noteair,target=/run/stage \
    --mount=type=bind,source=scripts/apk-stage.sh,target=/run/apk-stage.sh \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    LOCK=$LOCK sh /run/apk-stage.sh
COPY stages/device-onyx-noteair/rootfs/ /
# the board keys the booted system reads (GlassineOS/boot: glassine-bootimg, the
# developer mode's DEVMODE_*): the target's board.conf, the same file every boot image
# carries as /etc/glassine-boot/board.conf
COPY --chmod=644 targets/onyx-noteair/board.conf /etc/glassine-bootimg/board.conf

# A made-up device that tests the chain: it must build on the generic stages unchanged.
FROM eink AS device-example
ARG LOCK=check
RUN --mount=type=bind,source=stages/device-example,target=/run/stage \
    --mount=type=bind,source=scripts/apk-stage.sh,target=/run/apk-stage.sh \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    LOCK=$LOCK sh /run/apk-stage.sh
COPY stages/device-example/rootfs/ /

# GlassineOS/installer at INSTALLER_COMMIT, fetched on the build computer's own platform,
# as boot-src: only the device descriptions are read, and only by the stages that need
# them (a Note Air build never fetches it)
FROM --platform=$BUILDPLATFORM ${ALPINE} AS installer-src
ARG INSTALLER INSTALLER_COMMIT
RUN --mount=type=bind,source=scripts/git-fetch.sh,target=/run/git-fetch.sh \
    apk add -q --no-cache git \
    && sh /run/git-fetch.sh installer-src "$INSTALLER" "$INSTALLER_COMMIT" /src/installer
WORKDIR /src/installer

# A generic x86-64 PC that boots by UEFI (--platform linux/amd64): what every such PC
# needs and its display, an ordinary one the kernel drives: the desktop, no panel and no
# vendor. On desktop, not on eink.
FROM desktop AS device-uefi-pc
ARG LOCK=check
RUN --mount=type=bind,source=stages/device-uefi-pc,target=/run/stage \
    --mount=type=bind,source=scripts/apk-stage.sh,target=/run/apk-stage.sh \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    LOCK=$LOCK sh /run/apk-stage.sh
COPY stages/device-uefi-pc/rootfs/ /
# A quiet start (the board's `quiet`, no console=): the splash stays until the desktop
# draws, so nothing may write to the console in between. The base's inittab (alpine-
# baselayout-data owns it, a protected file, hence a RUN, not rootfs/) runs OpenRC
# straight on the console and puts a login prompt on the first one: OpenRC goes through
# glassine-rc (rootfs/usr/lib, silent when the command line says quiet and has no
# console=; rc_logger keeps the output in /var/log/rc.log), and the first console gets
# no getty (the desktop is on it; tty2 to tty6 keep theirs, out of sight, for a keyboard
# and ctrl-alt-F2); scripts/quiet-console.sh, which fails if a line isn't where
# alpine-baselayout keeps it.
RUN --mount=type=bind,source=scripts/quiet-console.sh,target=/run/quiet-console.sh \
    sh /run/quiet-console.sh
# how many earlier deployments it keeps (GlassineOS/boot spec 007): KEEP_UPDATES derived
# from its description's [data_partition] keep_updates (installer's devices/uefi-pc.toml,
# FR-002: never by hand), appended to the deploy.conf above
RUN --mount=type=bind,from=installer-src,source=/src/installer/devices/uefi-pc.toml,target=/run/uefi-pc.toml \
    --mount=type=bind,source=scripts/keep-updates.sh,target=/run/keep-updates.sh \
    sh /run/keep-updates.sh /run/uefi-pc.toml /etc/glassine/deploy.conf
# the board keys the booted system reads: the target's board.conf, the same file a PC
# release names as its board role (the kernel set's board archive and command line)
COPY --chmod=644 targets/uefi-pc/board.conf /etc/glassine-bootimg/board.conf

# The Reader, for a small e-ink device (spec 006): on glassine-base, not on the desktop.
FROM glassine-base AS reader
ARG LOCK=check
RUN --mount=type=bind,source=stages/reader,target=/run/stage \
    --mount=type=bind,source=scripts/apk-stage.sh,target=/run/apk-stage.sh \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    LOCK=$LOCK sh /run/apk-stage.sh
COPY stages/reader/rootfs/ /
# the first-run setup's account, as the desktop stage makes it (see there)
RUN getent passwd glassine-setup >/dev/null || adduser -S -D -h /var/lib/glassine/setup-home -s /bin/sh -g "first-run setup" glassine-setup; \
    for g in input video audio seat; do id -nG glassine-setup | tr ' ' '\n' | grep -qx "$g" || addgroup glassine-setup $g; done; \
    install -d -o glassine-setup -m 700 /var/lib/glassine/setup-home

# Tolino Vision 3 HD (i.MX6SL, --platform linux/arm/v7): on reader.
FROM reader AS device-tolino-vision3hd
ARG LOCK=check
RUN --mount=type=bind,source=stages/device-tolino-vision3hd,target=/run/stage \
    --mount=type=bind,source=scripts/apk-stage.sh,target=/run/apk-stage.sh \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    LOCK=$LOCK sh /run/apk-stage.sh
COPY stages/device-tolino-vision3hd/rootfs/ /
# the board keys the booted system reads: the target's board.conf, the same file the
# boot image carries
COPY --chmod=644 targets/tolino-vision3hd/board.conf /etc/glassine-bootimg/board.conf

# ---------------------------------------------------------------------------------------
# The initramfs and the boot image (GlassineOS/boot's docs/kernel-artifacts.md):
#
#   boot-src + alpine → initramfs → initramfs-export          boot/initramfs/<commit12>@<id>.*
#   kernel-export + dtb-export + initramfs-export + boot-src → boot → boot-export
#                                                             bootimg/<id>.*, select/<device>
#
# The initramfs is GlassineOS/boot's build-initramfs.sh at BOOT_COMMIT, built in arm64
# Alpine with a locked package set (stages/initramfs). The boot image packs with boot's
# lib/glassine-bootimg-pack and the device's targets/<device>/board.conf: no reference
# image. A change to the initramfs repacks without touching a kernel layer.

# GlassineOS/boot at BOOT_COMMIT, fetched on the build computer's own platform (no
# emulation on either kind of runner); git here is a fetch tool, not part of any output,
# and the stage gives the same files on every platform (docs/registry.md counts on it).
FROM --platform=$BUILDPLATFORM ${ALPINE} AS boot-src
ARG BOOT BOOT_COMMIT
RUN --mount=type=bind,source=scripts/git-fetch.sh,target=/run/git-fetch.sh \
    apk add -q --no-cache git \
    && sh /run/git-fetch.sh boot-src "$BOOT" "$BOOT_COMMIT" /src/boot
WORKDIR /src/boot

FROM --platform=$BUILDPLATFORM ${ALPINE} AS boot-src-armv7
ARG BOOT BOOT_COMMIT_ARMV7
RUN --mount=type=bind,source=scripts/git-fetch.sh,target=/run/git-fetch.sh \
    apk add -q --no-cache git \
    && sh /run/git-fetch.sh boot-src-armv7 "$BOOT" "$BOOT_COMMIT_ARMV7" /src/boot
WORKDIR /src/boot

FROM alpine AS initramfs
ARG LOCK=check
RUN --mount=type=bind,source=stages/initramfs,target=/run/stage \
    --mount=type=bind,source=scripts/apk-stage.sh,target=/run/apk-stage.sh \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    LOCK=$LOCK sh /run/apk-stage.sh
# declared after the tools, so a new boot commit doesn't reinstall them
ARG BOOT_COMMIT
RUN --mount=type=bind,from=boot-src,source=/src/boot,target=/src/boot \
    --mount=type=bind,source=scripts/kernel-features,target=/run/features \
    --mount=type=bind,source=scripts/initramfs.sh,target=/run/initramfs.sh \
    COMMIT=$BOOT_COMMIT sh /run/initramfs.sh

FROM scratch AS initramfs-export
COPY --from=initramfs /out/ /

# 32-bit ARM's initramfs: the same script, its own pin and stages, so that a change for
# one architecture moves no other's registry key (docs/registry.md). The tools come from
# stages/initramfs, with its lock.armv7.
FROM alpine AS initramfs-armv7
ARG LOCK=check
RUN --mount=type=bind,source=stages/initramfs,target=/run/stage \
    --mount=type=bind,source=scripts/apk-stage.sh,target=/run/apk-stage.sh \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    LOCK=$LOCK sh /run/apk-stage.sh
ARG BOOT_COMMIT_ARMV7
RUN --mount=type=bind,from=boot-src-armv7,source=/src/boot,target=/src/boot \
    --mount=type=bind,source=scripts/kernel-features,target=/run/features \
    --mount=type=bind,source=scripts/initramfs.sh,target=/run/initramfs.sh \
    COMMIT=$BOOT_COMMIT_ARMV7 sh /run/initramfs.sh

FROM scratch AS initramfs-export-armv7
COPY --from=initramfs-armv7 /out/ /

# One device's boot image and its select record (which kernel, device tree and initramfs
# the device boots). Fails when the image doesn't fit the board's PART_SIZE, or the
# kernel isn't the release its directory names (--expect-release). It reads the other
# exports, not their stages, so a published export given as a build context
# (--build-context kernel-export=docker-image://...) stands in for building it.
# CMDLINE_EXTRA: words appended to the board's command line for one build (a developer
# image, such as glassine.devmode=usb for a device test); setting it makes the build a
# trial, and the board's own CMDLINE never carries them.
FROM --platform=linux/amd64 ${KERNEL_BUILD_IMAGE}@${KERNEL_BUILD_DIGEST} AS boot
ARG DEVICE CMDLINE_EXTRA
RUN --mount=type=bind,from=kernel-export,source=/modules,target=/run/modules \
    --mount=type=bind,from=dtb-export,source=/boot/dtb,target=/run/dtb \
    --mount=type=bind,from=initramfs-export,source=/boot/initramfs,target=/run/initramfs \
    --mount=type=bind,from=boot-src,source=/src/boot,target=/src/boot \
    --mount=type=bind,source=targets/${DEVICE},target=/run/target \
    --mount=type=bind,source=scripts/bootimg.sh,target=/run/bootimg.sh \
    DEVICE=$DEVICE CMDLINE_EXTRA="$CMDLINE_EXTRA" sh /run/bootimg.sh

FROM scratch AS boot-export
COPY --from=boot /out/ /

# boot-export for 32-bit ARM: the tree appended to the zImage, the initramfs as the
# ramdisk (scripts/bootimg-armv7.sh).
FROM --platform=linux/amd64 ${KERNEL_BUILD_IMAGE}@${KERNEL_BUILD_DIGEST} AS boot-armv7
ARG DEVICE CMDLINE_EXTRA
RUN --mount=type=bind,from=kernel-export,source=/modules,target=/run/modules \
    --mount=type=bind,from=dtb-export-armv7,source=/boot/dtb,target=/run/dtb \
    --mount=type=bind,from=initramfs-export-armv7,source=/boot/initramfs,target=/run/initramfs \
    --mount=type=bind,from=boot-src-armv7,source=/src/boot,target=/src/boot \
    --mount=type=bind,source=targets/${DEVICE},target=/run/target \
    --mount=type=bind,source=scripts/bootimg-armv7.sh,target=/run/bootimg.sh \
    DEVICE=$DEVICE CMDLINE_EXTRA="$CMDLINE_EXTRA" sh /run/bootimg.sh

FROM scratch AS boot-export-armv7
COPY --from=boot-armv7 /out/ /

# ---------------------------------------------------------------------------------------
# The RAM environment (docs/ramenv.md): what the installer writes to the recovery
# partition (or starts once with fastboot boot) to read the whole disk for the backup,
# and to write the partitions it arms (read-only until then).
#
#   alpine → ramenv                                               (its initramfs)
#   kernel-export + dtb-export + ramenv + boot-src → ramenv-boot → ramenv-export
#                                                                 ramenv/<id>.img
#
#   docker buildx build --platform linux/arm64 --target ramenv-export -o type=local,dest=out .
#
# The device's own kernel and device tree, packed the way its boot image is (boot's
# packer, the target's board.conf), with this initramfs and its own command line. The
# device's facts (which disks, the USB controller, the command line) come from the
# device's ramenv/targets/<device>.conf (kept out of targets/<device>/, which the boot
# stage mounts whole: a ramenv change must not move boot-export's key); these stages
# name no device. Built only for --target
# ramenv-export, and nothing in it is a boot update (no select record).
FROM alpine AS ramenv
ARG LOCK=check
RUN --mount=type=bind,source=stages/ramenv,target=/run/stage \
    --mount=type=bind,source=scripts/apk-stage.sh,target=/run/apk-stage.sh \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    LOCK=$LOCK sh /run/apk-stage.sh
ARG DEVICE
RUN --mount=type=bind,source=ramenv,target=/src/ramenv \
    --mount=type=bind,source=ramenv/targets/${DEVICE}.conf,target=/run/ramenv.conf \
    sh /src/ramenv/build.sh /src/ramenv /run/ramenv.conf "$DEVICE" /out/ramenv

FROM --platform=linux/amd64 ${KERNEL_BUILD_IMAGE}@${KERNEL_BUILD_DIGEST} AS ramenv-boot
ARG DEVICE
RUN --mount=type=bind,from=kernel-export,source=/modules,target=/run/modules \
    --mount=type=bind,from=dtb-export,source=/boot/dtb,target=/run/dtb \
    --mount=type=bind,from=ramenv,source=/out/ramenv,target=/run/ramenv \
    --mount=type=bind,from=boot-src,source=/src/boot,target=/src/boot \
    --mount=type=bind,source=targets/${DEVICE},target=/run/target \
    --mount=type=bind,source=ramenv/targets/${DEVICE}.conf,target=/run/ramenv.conf \
    --mount=type=bind,source=scripts/ramenv-bootimg.sh,target=/run/ramenv-bootimg.sh \
    DEVICE=$DEVICE sh /run/ramenv-bootimg.sh

FROM scratch AS ramenv-export
COPY --from=ramenv-boot /out/ /

# The memory system of a 32-bit e-reader (docs/ramenv.md, "The e-reader's memory
# system"): started over USB by the installer, it serves the eMMC to it through
# glassine-readerwrite (GlassineOS/installer). Its own stages and scripts, so that
# nothing above changes:
#
#   readerwrite-src → readerwrite-build → readerwrite
#   kernel-export → ramenv-modules-armv7
#   alpine → ramenv-armv7                                    (its tools, lock.armv7)
#   ramenv-armv7 + readerwrite + ramenv-modules-armv7 → ramenv-initramfs-armv7
#   kernel-export + dtb-export-armv7 + ramenv-initramfs-armv7 + boot-src-armv7
#       → ramenv-boot-armv7 → ramenv-export-armv7
#
#   docker buildx build --platform linux/arm/v7 --target ramenv-export-armv7 \
#       --build-arg DEVICE=tolino-vision3hd --build-arg KERNEL=imx6sl -o type=local,dest=out .
#
# Another source for the program: --build-context readerwrite-src=DIR (the checkout at
# DIR/src/installer), or the built program: --build-context readerwrite=DIR
# (DIR/glassine-readerwrite), which the tests use for their stand-in.
FROM --platform=$BUILDPLATFORM ${ALPINE} AS readerwrite-src
ARG INSTALLER READERWRITE_COMMIT
RUN --mount=type=bind,source=scripts/git-fetch.sh,target=/run/git-fetch.sh \
    apk add -q --no-cache git \
    && sh /run/git-fetch.sh readerwrite-src "$INSTALLER" "$READERWRITE_COMMIT" /src/installer
WORKDIR /src/installer

FROM --platform=$BUILDPLATFORM ${RUST} AS readerwrite-build
RUN rustup target add armv7-unknown-linux-musleabihf
# static, linked by the toolchain's own linker with its own musl; the versions are
# Cargo.lock's
RUN --mount=type=bind,from=readerwrite-src,source=/src/installer,target=/src/installer \
    cd /src/installer \
    && CARGO_TARGET_DIR=/tmp/target CARGO_TARGET_ARMV7_UNKNOWN_LINUX_MUSLEABIHF_LINKER=rust-lld \
       CARGO_PROFILE_RELEASE_STRIP=symbols RUSTFLAGS="--remap-path-prefix=/usr/local/cargo=/cargo" \
       cargo build --release --locked --target armv7-unknown-linux-musleabihf -p glassine-installer-readerwrite \
    && mkdir /out && cp /tmp/target/armv7-unknown-linux-musleabihf/release/glassine-readerwrite /out/

FROM scratch AS readerwrite
COPY --from=readerwrite-build /out/ /

FROM --platform=$BUILDPLATFORM ${ALPINE} AS ramenv-modules-armv7
ARG DEVICE
RUN --mount=type=bind,from=kernel-export,source=/modules,target=/run/modules \
    --mount=type=bind,source=ramenv/targets/${DEVICE}.conf,target=/run/ramenv.conf \
    --mount=type=bind,source=ramenv/reader-modules.sh,target=/run/reader-modules.sh \
    apk add -q --no-cache zstd && sh /run/reader-modules.sh /run/modules /run/ramenv.conf /out

# the build tools of stages/ramenv, with its lock.armv7
FROM alpine AS ramenv-armv7
ARG LOCK=check
RUN --mount=type=bind,source=stages/ramenv,target=/run/stage \
    --mount=type=bind,source=scripts/apk-stage.sh,target=/run/apk-stage.sh \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    LOCK=$LOCK sh /run/apk-stage.sh

FROM ramenv-armv7 AS ramenv-initramfs-armv7
ARG DEVICE
RUN --mount=type=bind,source=ramenv,target=/src/ramenv \
    --mount=type=bind,source=ramenv/targets/${DEVICE}.conf,target=/run/ramenv.conf \
    --mount=type=bind,from=ramenv-modules-armv7,source=/out,target=/run/modules \
    --mount=type=bind,from=readerwrite,target=/run/program \
    sh /src/ramenv/build-reader.sh /src/ramenv /run/ramenv.conf "$DEVICE" /run/modules \
       /run/program/glassine-readerwrite /out/ramenv

FROM --platform=linux/amd64 ${KERNEL_BUILD_IMAGE}@${KERNEL_BUILD_DIGEST} AS ramenv-boot-armv7
ARG DEVICE
RUN --mount=type=bind,from=kernel-export,source=/modules,target=/run/modules \
    --mount=type=bind,from=dtb-export-armv7,source=/boot/dtb,target=/run/dtb \
    --mount=type=bind,from=ramenv-initramfs-armv7,source=/out/ramenv,target=/run/ramenv \
    --mount=type=bind,from=boot-src-armv7,source=/src/boot,target=/src/boot \
    --mount=type=bind,source=targets/${DEVICE},target=/run/target \
    --mount=type=bind,source=ramenv/targets/${DEVICE}.conf,target=/run/ramenv.conf \
    --mount=type=bind,source=scripts/ramenv-bootimg-armv7.sh,target=/run/ramenv-bootimg.sh \
    DEVICE=$DEVICE sh /run/ramenv-bootimg.sh

FROM scratch AS ramenv-export-armv7
COPY --from=ramenv-boot-armv7 /out/ /

# The recovery (docs/recovery.md): the RAM environment plus glassine-deploy (boot at
# BOOT_COMMIT, the commit the boot initramfs is built from), its tools and the console's
# menu; its reader speaks protocol version 3 (versions 1 and 2 as the RAM environment).
# Packed the same way, from the same device config, into recovery/.
#
#   alpine → recovery + boot-src ─────────────────────────────────┐
#   recovery-kernel-export + dtb-export + boot-src → recovery-boot → recovery-export
#                                                                  recovery/<id>.img
#
#   docker buildx build --platform linux/arm64 --target recovery-export -o type=local,dest=out .
FROM alpine AS recovery
ARG LOCK=check
RUN --mount=type=bind,source=stages/recovery,target=/run/stage \
    --mount=type=bind,source=scripts/apk-stage.sh,target=/run/apk-stage.sh \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    LOCK=$LOCK sh /run/apk-stage.sh
ARG DEVICE BOOT_COMMIT
RUN --mount=type=bind,source=ramenv,target=/src/ramenv \
    --mount=type=bind,source=ramenv/targets/${DEVICE}.conf,target=/run/ramenv.conf \
    --mount=type=bind,from=boot-src,source=/src/boot,target=/src/boot \
    sh /src/ramenv/build.sh --recovery /src/boot "$BOOT_COMMIT" /src/ramenv /run/ramenv.conf "$DEVICE" /out/recovery

FROM --platform=linux/amd64 ${KERNEL_BUILD_IMAGE}@${KERNEL_BUILD_DIGEST} AS recovery-boot
ARG DEVICE
RUN --mount=type=bind,from=recovery-kernel-export,source=/modules,target=/run/modules \
    --mount=type=bind,from=dtb-export,source=/boot/dtb,target=/run/dtb \
    --mount=type=bind,from=recovery,source=/out/recovery,target=/run/ramenv \
    --mount=type=bind,from=boot-src,source=/src/boot,target=/src/boot \
    --mount=type=bind,source=targets/${DEVICE},target=/run/target \
    --mount=type=bind,source=ramenv/targets/${DEVICE}.conf,target=/run/ramenv.conf \
    --mount=type=bind,source=scripts/ramenv-bootimg.sh,target=/run/ramenv-bootimg.sh \
    DEVICE=$DEVICE ROLE=recovery sh /run/ramenv-bootimg.sh

FROM scratch AS recovery-export
COPY --from=recovery-boot /out/ /
# The recovery of a 32-bit e-reader without UEFI (docs/recovery.md, "A device without
# UEFI: the i.MX6SL"): the same sources, built in 32-bit Alpine with its own lock, with
# glassine-deploy at BOOT_COMMIT_ARMV7 (the commit that device's boot initramfs is built
# from), and the panel's adapter and waveform tool of the device stage's rootfs. Its
# export isn't a boot image: the loader starts it from a FAT area, as a kernel set.
#
#   alpine → recovery-armv7 (tools) + boot-src-armv7 → recovery-initramfs-armv7 ─┐
#   recovery-kernel-export + dtb-export-armv7 ──────────────────────────────────┴→ recovery-set-armv7
#                                                        → recovery-export-armv7
#
#   docker buildx build --platform linux/arm/v7 --target recovery-export-armv7 \
#       --build-arg DEVICE=tolino-vision3hd --build-arg KERNEL=imx6sl -o type=local,dest=out .
FROM alpine AS recovery-armv7
ARG LOCK=check
RUN --mount=type=bind,source=stages/recovery/packages.armv7,target=/run/stage/packages \
    --mount=type=bind,source=stages/recovery/lock.armv7,target=/run/stage/lock.armv7 \
    --mount=type=bind,source=scripts/apk-stage.sh,target=/run/apk-stage.sh \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    LOCK=$LOCK sh /run/apk-stage.sh

FROM recovery-armv7 AS recovery-initramfs-armv7
ARG DEVICE BOOT_COMMIT_ARMV7
RUN --mount=type=bind,source=ramenv,target=/src/ramenv \
    --mount=type=bind,source=ramenv/targets/${DEVICE}.conf,target=/run/ramenv.conf \
    --mount=type=bind,source=stages/device-${DEVICE}/rootfs,target=/run/device \
    --mount=type=bind,from=boot-src-armv7,source=/src/boot,target=/src/boot \
    RECOVERY_DEVICE_ROOTFS=/run/device sh /src/ramenv/build.sh --recovery /src/boot "$BOOT_COMMIT_ARMV7" \
       /src/ramenv /run/ramenv.conf "$DEVICE" /out/recovery

FROM --platform=linux/amd64 ${KERNEL_BUILD_IMAGE}@${KERNEL_BUILD_DIGEST} AS recovery-set-armv7
ARG DEVICE
RUN --mount=type=bind,from=recovery-kernel-export,source=/modules,target=/run/modules \
    --mount=type=bind,from=dtb-export-armv7,source=/boot/dtb,target=/run/dtb \
    --mount=type=bind,from=recovery-initramfs-armv7,source=/out/recovery,target=/run/recovery \
    --mount=type=bind,source=ramenv/targets/${DEVICE}.conf,target=/run/ramenv.conf \
    --mount=type=bind,source=scripts/recovery-set.sh,target=/run/recovery-set.sh \
    DEVICE=$DEVICE sh /run/recovery-set.sh

FROM scratch AS recovery-export-armv7
COPY --from=recovery-set-armv7 /out/ /
# ---------------------------------------------------------------------------------------

# Build leftovers out, so two builds of the same inputs give the same tree: the machine
# ID (dbus writes one at install time; each installation makes its own,
# GlassineOS/hub#19), apk's log of this build, fontconfig's cache (it records file times;
# the system builds its own at boot, glassine-font-cache) and the build day that adding
# a system account writes into its shadow row (its password is locked, so the date of
# its last change means nothing).
# /usr/share/glassine/target: the target this base is built for (GlassineOS/boot spec 014:
# the device reads it from the base it runs to find its channel).
FROM device-${DEVICE} AS finish
ARG DEVICE
RUN printf '%s\n' "$DEVICE" > /usr/share/glassine/target \
    && : > /etc/machine-id && rm -f /var/log/apk.log \
    && rm -rf /var/cache/fontconfig/* /var/cache/fontconfig/.[!.]* \
    && for f in /etc/shadow /etc/shadow-; do \
        [ ! -e "$f" ] || sed -i 's/^\([^:]*:[!*][^:]*\):[0-9][0-9]*:/\1::/' "$f"; done

# What a base must not carry. Reads only, adds nothing. /etc/resolv.conf and /etc/hosts
# are mounted into every RUN, so their absence is checked on the exported tree.
# The device-file check (scripts/device-files.c), built static apart from the tree so
# that validation adds nothing to it.
FROM ${ALPINE} AS device-files
RUN --mount=type=bind,source=scripts/device-files.c,target=/src/device-files.c \
    --mount=type=cache,target=/var/cache/apk,sharing=locked \
    apk add build-base && cc -O2 -static -o /device-files /src/device-files.c

# The device's stage directory is mounted for its expectations (stages/device-<name>/expect,
# when it has one: values its finished tree must hold).
FROM finish AS validation
ARG DEVICE
RUN --mount=type=bind,source=scripts/validate.sh,target=/run/validate.sh \
    --mount=type=bind,from=device-files,source=/device-files,target=/run/device-files \
    --mount=type=bind,source=stages/device-${DEVICE},target=/run/device-stage \
    sh /run/validate.sh

# The tree a base is made from.
FROM validation AS base-export
