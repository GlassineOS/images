# GlassineOS/images

System images of GlassineOS: the root file systems and boot images a device installs.
The design is [GlassineOS/hub#8](https://github.com/GlassineOS/hub/issues/8), and the
decision is record 0013 in [GlassineOS/docs](https://github.com/GlassineOS/docs).

**Status:** the root file system's stage chain builds, and so do the kernel, device tree,
initramfs and boot image artifacts. It doesn't make a base yet (a Btrfs subvolume and
its send stream). Most of GlassineOS's own software isn't packaged yet either, so the tree isn't a usable system.
The Reader (the Tolino Vision 3 HD, [specs/006](specs/006-reader-image/spec.md)) builds its
tree, kernel, device tree, initramfs and boot image, none of them tried as built on the
device yet. Its panel is drawn by the e-ink daemon over the kernel's driver (`glassine-epdd-controller`);
it can't take kernel updates. A release for the
installer (system partition, boot image, memory system) can be made
([docs/artifacts.md](docs/artifacts.md#releases)); its first start has run only in an
emulator.

## Stages

```
alpine → glassine-common → desktop → eink → device-<name> → finish → validation → base-export
alpine → glassine-common → desktop → device-uefi-pc → finish → validation → base-export   (x86-64)
alpine → glassine-base → reader → device-tolino-vision3hd → finish → validation → base-export   (armv7)
```

Three architectures: the Note Air's chain (and `device-example`) is arm64's, the generic
x86-64 UEFI PC's (`device-uefi-pc`) x86-64's and the Reader's (`device-tolino-vision3hd`)
32-bit ARM's (`armv7`). The same Dockerfile builds them; the architecture is `--platform`
(`linux/arm64`, `linux/amd64`, `linux/arm/v7`), and a stage built for several keeps a
lock for each (below). Where 32-bit ARM needs other steps to make an export, the stage is
`<export>-armv7` (the kernel's is `kernel-imx6sl`), so that a change there moves no other
architecture's registry key.

| Stage | Holds |
|---|---|
| `alpine` | Alpine 3.24 and its repositories, plus ours (`glassine-keys`) |
| `glassine-base` | what every GlassineOS system needs, desktop or Reader: the system, deployments, updates and the network, with its system settings (`scripts/system-config.sh`): `/etc/fstab` for a deployment's read-only root, and OpenRC starting and stopping services in parallel (`rc_parallel="YES"` in `/etc/rc.conf`; a service whose stop writes a partition must `need localmount`) |
| `glassine-common` | what every desktop system needs: `glassine-base`'s packages and files and the desktop's own (sound, Bluetooth, graphics, Flatpak, fonts and icons), installed in one transaction (`scripts/common-stage.sh`). It doesn't build on `glassine-base`: installing in two steps would give the same packages other account numbers than the systems in use have |
| `reader` | a 32-bit e-reader, on `glassine-base`: the compositor (`sway-glassine`), `seatd`, a terminal (`foot`, the only app yet) and fonts; no Flatpak, no X server, no portals, no sound |
| `desktop` | the desktop on any display, whatever its panel or device ([specs/005](specs/005-desktop-on-pcs/spec.md)): the compositor (`sway-glassine`), the keyboard (`wvkbd-glassine`, handwriting and its samples app), the shell, Home screen, settings and first-run setup (`glassine-shell`, `glassine-home`), the terminal, the person's calendars and contacts (`glassine-pim`; `/etc/goa.conf` keeps GNOME Online Accounts, which Evolution Data Server brings when an app installs it, from adding calendar or contact accounts: GlassineOS/pim's account service is the only one), and the session service `glassine-session`, enabled at boot. Which display the session draws on is the device's stage's to say, in `/etc/glassine/display.conf` (`kind=epd` or `kind=drm`; GlassineOS/shell spec 016); without it the session is the e-ink session. The per-output settings of a device go in `/etc/glassine/sway.d/*.conf`, which both sway configurations include |
| `eink` | any e-ink device, on `desktop`: the panel daemons (`glassine-epdd`, `glassine-epdd-desktop`, which the session starts), the keyboard's English suggestions (`glassine-predict-model-en`, until `glassine-predict-judge`, which it needs, builds for x86-64 again), and compressed swap with background-app parking (enabled at boot) |
| `device-onyx-noteair` | the Onyx Boox Note Air's packages and system configuration, and its `targets/onyx-noteair/board.conf` as `/etc/glassine-bootimg/board.conf` (the board keys the booted system reads) |
| `device-uefi-pc` | a generic x86-64 PC that boots by UEFI, on `desktop` (no e-ink; `/etc/glassine/display.conf` says `kind=drm`, so the session starts no panel daemon): the EFI system partition's tools (`dosfstools`), the firmware's boot entries (`efibootmgr`), the power button (busybox's `acpid`, enabled at boot), a start with no text on the console (`quiet` and no `console=`: OpenRC runs through `glassine-rc`, its output in `/var/log/rc.log`, and no getty on the first console, `scripts/quiet-console.sh`), glassine-deploy's `deploy.conf` and `targets/uefi-pc/board.conf` as `/etc/glassine-bootimg/board.conf`, both naming the installer's partitions (`glassine-system`, `glassine-userdata`); the `deploy.conf`'s `KEEP_UPDATES` is derived at the build from the installer's `devices/uefi-pc.toml` (`[data_partition] keep_updates`, `scripts/keep-updates.sh`; `installer-src`, below). Its kernel is `kernel-stable` (below), which also carries the firmware: the base has none |
| `device-tolino-vision3hd` | the Tolino Vision 3 HD, on `reader`: glassine-deploy's `deploy.conf`, the clock from the network (`ntpd`) and `targets/tolino-vision3hd/board.conf` as `/etc/glassine-bootimg/board.conf`. Its kernel is `kernel-imx6sl`, without firmware. A sysinit service (`glassine-panel-waveform`) reads this unit's panel waveform from the eMMC's protected area into RAM before the display driver loads. The panel daemon draws the panel (`glassine-epdd-controller`; `epd.conf`, `input-epd.conf`, KOReader's line in `eink.conf`, `sway.d`). |
| `device-example` | a made-up device for testing: CI checks that it builds on the generic stages unchanged. Never shipped |
| `installer-src` | (a source, not in the tree) GlassineOS/installer at the commit pinned in the Dockerfile (`INSTALLER_COMMIT`): the device descriptions, read by `device-uefi-pc` for its `KEEP_UPDATES`; the same commit as `scripts/test-pc-release-qemu.installer` (the installer CI installs the PC release with), moved together |
| `finish` | removes build leftovers: the machine ID, apk's log |
| `validation` | fails the build on what a base must not carry, including files only a device may supply (waveforms, signed firmware, any firmware; `scripts/device-files.c`, by contents); adds nothing. It reads the final tree, after `finish`, not each stage: a file added in one stage and removed in a later one isn't seen |
| `base-export` | the tree a base is made from |

`scripts/device-files.c` knows a waveform by header offsets that no file in this
repository confirms: the mode and temperature counts agree with what the panel engine
reads, the length at offset 4 rests on one real file checked by hand, and the test
writes its waveform with the same offsets the check reads. Its header comment has the
details.

A stage lives in `stages/<stage>/`:

| File | What |
|---|---|
| `packages` | plain package names, one per line |
| `lock` | the whole installed set after this stage on arm64, as `name=version` |
| `lock.x86_64` | the same on x86-64, for a stage built there (`alpine`, `glassine-common`, `desktop`, `device-uefi-pc`, `initramfs`, `kernel-stable`) |
| `lock.armv7` | the same on 32-bit ARM (`alpine`, `glassine-base`, `reader`, `device-tolino-vision3hd`, `initramfs`) |
| `rootfs/` | files copied over the tree (any stage). None may belong to a package |
| `expect` | a device stage's values its finished tree must hold, `FILE KEY=VALUE` per line (the file read as its programs read it); the validation stage checks them. The Note Air's: the partitions and the userdata reserve in `/etc/glassine/deploy.conf` |
| `kernel-needs` | the kernel features the stage's packages need (names from GlassineOS/boot's `conf/kernel-features`, words, `#` comments). The base manifest's `needs` are these across the build's chain; the build refuses a kernel that doesn't provide them. A kernel's `provides` comes from the same table applied to its `.config` (`glassine-kernel-features derive`), taken from `scripts/kernel-features/`, a copy of boot's table and deriver that `initramfs.sh` checks equals boot's at `BOOT_COMMIT` (copy it when the table changes: only then do the kernels rebuild) |

**What goes where:** behavior goes in packages, which upgrade live. Configuration and
seeds go in a stage's `rootfs/` and change only with a new base. Applications aren't in
any stage, because people install them as live packages. Generic stages carry no device
names.

A new device is a new `device-<name>` stage on top of `eink` (or `desktop`, for a device whose display the kernel drives, or `reader`, for a small 32-bit e-reader),
and nothing above it changes.

## Locks

A stage installs exactly the versions its `lock` names (`scripts/apk-stage.sh`), so a
newer version in a repository changes nothing until the locks are refreshed. The pins
stay out of `/etc/apk/world`: a virtual package holds them during the install, the world
gets the stage's plain names, and the virtual goes, so a live `apk upgrade` moves on as
before. The build then compares everything installed with the lock and fails, saying to
refresh, on any difference (a package the stage pulls in that the lock lacks, a lock
line nothing needs any more). The lock is also an input of its stage, so a refreshed
lock rebuilds that stage and the ones after it.

    scripts/lock.sh                   # rebuild from scratch, rewrite every arm64 lock
    scripts/lock.sh --arch x86_64     # the same for x86-64: every lock.x86_64
    scripts/lock.sh --arch armv7      # and for 32-bit ARM: every lock.armv7

`scripts/apk-stage.sh` reads the lock of the architecture it runs on (`apk --print-arch`):
`lock` on aarch64, `lock.<arch>` elsewhere, and fails naming the file when the stage has
none. Each architecture refreshes on its own, natively (through QEMU elsewhere), so a
refresh of one never moves the other's versions.

A locked version must still be offered. Our repository keeps every version for 30 days
after a newer one replaces it, and every version `main`'s locks name (GlassineOS/packages,
README "Earlier versions"), so our publishes don't break builds. Alpine's repositories
keep only the newest version of each package: when Alpine updates a locked package, the
build fails before installing anything, naming the lock line and the versions offered,
and the locks need a refresh. (Packages the `alpine:3.24` image already carries are
offered from its installed database; if that tag moves to a new point release, the same
applies.) A refresh upgrades those too, so a lock never keeps an outdated version just
because the Alpine image carries it; a check build then installs the newer locked version
over the image's.

The `lock-refresh` workflow refreshes every day, arm64's and armv7's locks on an arm64 runner and
x86-64's on an x86-64 runner (a failed x86-64 refresh leaves its locks as they were and
says so in the pull request; arm64's goes on), and keeps one pull
request (branch `lock-refresh`) with the changed packages: on Mondays for any change, and
on any day when a change brings a fix from Alpine's security database or when a version
the current locks name is no longer offered (the build is broken until it merges). It
can also be started by hand. `scripts/lock-diff.sh` writes the pull request's
description, once per architecture. It pushes and opens the pull request with the token of the
`glassine-lock-refresh` GitHub App (variable `LOCK_REFRESH_APP_CLIENT_ID`, secret
`LOCK_REFRESH_APP_KEY`), so the pull request gets its checks. Without the app it falls
back to the workflow's own token, whose push and pull request start no checks; it then
starts `build`, `boot-qemu` and `safety` on the branch itself (their results show on the
commit and in Actions; closing and reopening the pull request puts them in its checks).

**A distribution's kernel moves its firmware with it.** The x86-64 kernel (`kernel-stable`)
is Alpine's `linux-stable` package, and its release (`uname -r`) names only that package's
version, not the firmware and microcode packages that go in its tree. So a tree would
change under one release if they moved alone, which GlassineOS/boot's
`docs/kernel-artifacts.md` ("A distribution's kernel") forbids. `scripts/lock.sh --arch
x86_64` therefore keeps every `linux-firmware-*`, `amd-ucode` and `intel-ucode` line of
`stages/kernel-stable/lock.x86_64` at its locked version unless `linux-stable` moves in the same
refresh (a new package revision counts: the release carries it); the other packages move
as usual (`scripts/kernel-lock.sh hold`). When `linux-stable` moves, they all move, and
`LINUX_FIRMWARE_TAG` and `LINUX_FIRMWARE_TAG_COMMIT` in the `Dockerfile` follow them:
Alpine's `linux-firmware` version is upstream's tag plus Alpine's revision
(`20260519-r0` is tag `20260519`), and the commit is the tag's, read from upstream
(`scripts/kernel-lock.sh tag`). That step fails, changing nothing, when the version isn't
of that form, upstream has no such tag, or Alpine's APKBUILD has moved the Raspberry Pi
sources (`RPI_BLUEZ_FIRMWARE`, `RPI_FIRMWARE_NONFREE` and their checksums need a hand).
The refresh build only records the packages; the tree is laid out (and the tag checked)
by the check build. The pull request lists the held packages under "Held for the kernel",
with the fixes their newer versions would bring.

Alpine keeps only the newest version of a package, and its `linux-firmware` isn't in our
repository, so a held version is no longer offered as soon as Alpine moves it. The PC's
kernel is therefore published to the registry like the arm64 kernels (target
`uefi-pc`, docs/registry.md): its key holds `lock.x86_64`, so while that lock is
unchanged every build pulls the published export and asks Alpine for nothing. Only a
build of that export from scratch (`--no-registry`, `registry reproduce --all`) fails on
a dropped held version; a refresh that moves `linux-stable` gives a new key, and then every
locked version is offered. While anything is held, the `lock-refresh` workflow keeps
one issue open ("Locks: firmware held for the x86-64 kernel") with the held packages and
the security fixes their newer versions would bring, and closes it once nothing is held.
(Keeping the held versions in GlassineOS/packages doesn't fit: the locked firmware is
about 270 MiB a version, against x86-64's 64 MiB share of that site's 900 MiB.)

`scripts/test-apk-stage.sh` tests the install and the comparison in an Alpine container
on a made-up repository; `scripts/test-kernel-lock.sh` tests the hold, the tag move and
the release check on made-up locks and trees.

## Building

    scripts/build <target>

builds everything a device receives for a target (a directory under `targets/`): it
checks the host first and fails within seconds naming what is missing, builds the base's
tree, takes the kernel, device tree, initramfs and boot image from the registry when they
are published under their keys or builds them (docs/registry.md), checks them, and makes the
base and the build record with `scripts/materialize` (specs/001-base-build). The result
goes to `artifacts/` in the checkout (git-ignored; `--artifacts DIR` for another
folder), laid out as `docs/artifacts.md` defines; each run's log is kept under
`artifacts/.logs/<target>/`. `scripts/build --help` lists the options and the checks;
`scripts/test-build.sh` tests the checks without a build, `scripts/test-registry.sh` the
keys, the fetches and a registry round trip.

    scripts/build <target> --local BOOT_COMMIT=../boot

builds the kernel or `boot` from a clean local checkout instead of the pinned commit: a
trial, which can go to a device but is never promoted.

    scripts/build <target> --build-arg CMDLINE_EXTRA=glassine.devmode=usb

builds a developer boot image: the words are appended to the command line of this one
boot image (the boot record's `cmdline` and the board.conf the image carries say so),
while `targets/<target>/board.conf` stays as it is. A board's own `CMDLINE` never
carries `glassine.devmode` (GlassineOS/boot's rule: it gives anyone with a cable a root
shell), so a device test that needs the developer mode uses this. Setting it makes the
build a trial. `scripts/boot-check` fails a boot image whose command line carries
`glassine.devmode` unless it is told the build's words (`--cmdline-extra`, which
`scripts/build` passes); a build that isn't a trial never sets them.

    scripts/promote <build-id> [--at <commit>]

checks a build that is not a trial against a commit of this repository (default
`origin/main`) and the inputs' branches, and stages its record under `promoted/`
for a commit (`docs/artifacts.md`, "Promoted builds").

One stage on its own:

    docker buildx build --platform linux/arm64 -o type=tar,dest=base.tar .

builds the default device's tree (`--build-arg DEVICE=<name>` for another).

    docker buildx build --platform linux/amd64 --build-arg DEVICE=uefi-pc -o type=tar,dest=base.tar .

builds the x86-64 UEFI PC's. `scripts/build` doesn't build that target: it makes an
Android boot image and a device tree, which a PC has neither of; `scripts/pc-release`
makes a PC's release instead ("A release for the installer" below). How a PC selects
its deployment is GlassineOS/boot's spec 010. `--platform linux/arm/v7 --build-arg DEVICE=tolino-vision3hd` builds the Reader's. On an
amd64 computer, arm64 and armv7 run through QEMU (`docker run --privileged --rm
tonistiigi/binfmt --install arm64` once). Keep to the tar export: image exports drop
`user.*` extended attributes.

## A release for the installer

    scripts/pool-image artifacts onyx-noteair --ramenv out-ramenv --recovery out-recovery

makes `artifacts/onyx-noteair/releases/<build-id>/`: `release.json` and the files it
names, the format GlassineOS/installer reads. The base goes as a **pool image**: a small
btrfs file system laid out by GlassineOS/boot's `glassine-deploy init` with the install
marker, the base received (read-only, with its received UUID, so updates arrive as
deltas) and the kernel's modules, which the installer writes to the system partition as
bytes and the first start grows to the partition. The boot image, the RAM environment
and the recovery go as they are. The boot loader and the partition layout aren't made
here: `targets/<target>/release.conf` pins them by URL and SHA-256 (GlassineOS/abl's
release, GlassineOS/installer's `layouts/`), and pool-image fetches them. Details: `docs/artifacts.md`, "Releases";
`scripts/test-pool-image.sh` tests it.

**The PC's release.** A target without a boot image (`targets/uefi-pc`) gets the parts
of a kernel set instead (GlassineOS/boot's `docs/boot-partition.md`): the kernel's
`vmlinuz`, the initramfs, the board's `board.conf` (whose `CMDLINE` the set starts
with; the base carries the same file), the microcode archives, the boot-modules archive
(boot's `build-boot-modules.sh`) and a plain default splash, beside the pool image.

    scripts/pc-release [--artifacts DIR] [--out DIR]

builds that chain (`scripts/build` doesn't build this target): the base, the kernel from
the registry, the x86-64 initramfs, materialize, then `pool-image --kernel`. The boot
loader is GlassineOS/loader's release asset `glassine-loader-x86_64.efi`, pinned in
`targets/uefi-pc/release.conf`; there is no recovery yet (no PC recovery kernel), which
the release names under `missing`. `scripts/test-pc-release-qemu.sh` (CI: boot-qemu's
`pc-release` job) has GlassineOS/installer, at the commit pinned in
`scripts/test-pc-release-qemu.installer` (bumped by pull request), check it and install
it with `install --pc` on a blank virtual PC (QEMU, OVMF); the disk then starts from the
firmware's boot entry through the loader and the installed kernel set, through the first
start into the first deployment, accepted on its second start.

**Published PC releases.** On `main`, the folder that passed that test is published as
the GitHub Release `uefi-pc-<base-id>-<parts>` of this repository (<parts>: 12 hex digits of a digest over the release's other roles, so another kernel on the same base is another release) (prerelease; boot-qemu's
`pc-release-publish` job, `scripts/pc-release-publish`). Its assets, under fixed names:

    https://github.com/GlassineOS/images/releases/download/<tag>/release.json
    https://github.com/GlassineOS/images/releases/download/<tag>/uefi-pc-release.tar.zst
    https://github.com/GlassineOS/images/releases/download/<tag>/SHA256SUMS

`release.json` is the folder's own; the archive holds the whole folder as
`<tag>/` (`zstd -dc uefi-pc-release.tar.zst | tar -x`, then
`glassine-install install --pc --release-dir <tag>`). The newest three are
kept; to find them, list the releases whose tag starts with `uefi-pc-`
(`gh release list -R GlassineOS/images`, or the REST API's `releases`). Details:
`docs/artifacts.md`, "Published PC releases".

`scripts/test-first-start-qemu.sh` (CI: boot-qemu's `first-start` job) runs the route's
last step in QEMU: a release of the generic reference base, made by pool-image, written
to a virtual `system_b` beside a userdata that holds another system's ext4, booted bare.
The first start must grow the pool to the partition, format userdata (ext4, 4096-byte
blocks, no `orphan_file`, the Note Air's `USERDATA_RESERVE_KIB` free at its end, taken
from `stages/device-onyx-noteair/expect`) and select the first deployment, which boots
and is accepted. Its header says what differs from the device (the kernel, the base).

## Kernel and device trees

(For the x86-64 PC's kernel, see "The x86-64 kernel" below.)

Built apart from the root file system, to the contract in GlassineOS/boot's
`docs/kernel-artifacts.md`. A kernel change doesn't rebuild a base, and a base change
doesn't rebuild the kernel.

```
linux-<soc>-src + firmware-<soc> → kernel-<soc> → kernel-export   modules/<release>/
dtb-src → dtb → dtb-export                                         boot/dtb/<device>@<id>.*
```

| Stage | Makes |
|---|---|
| `linux-sdm660-src` | the kernel source, `GlassineOS/linux` at the commit pinned in the Dockerfile (`LINUX_SDM660`), with a one-commit `.git`; fetched by `scripts/git-fetch.sh` (time limits, tries again on network failures) through a repository kept in a cache mount, so a new commit transfers only what it adds |
| `firmware-sdm660` | firmware the kernel depends on, from `linux-firmware` at pinned checksums: the Adreno 5xx CP microcode and the WCN3990's ath10k `firmware-5.bin`, each with its license. Never vendor files |
| `kernel-sdm660` | one compile for every device whose target names `kernel=sdm660`: `Image.gz`, the stripped modules with depmod's files, `firmware/` and `kernel.manifest` |
| `kernel-export` | `modules/<release>/`, the tree a device receives as its modules subvolume |
| `dtb-src`, `dtb` | one device's tree (`DEVICE`), from `DTB_COMMIT` (the kernel's commit unless set), so a fixed tree ships without a new kernel |
| `dtb-export` | `boot/dtb/<device>@<sha256-16>.dtb` and its `.manifest` |
| `kernel-<soc>recovery`, `recovery-kernel-export` | the recovery's kernel: the same source, the system kernel's configuration with nothing as a module and what the recovery needs built in, no firmware; only the recovery's boot image reads it (docs/recovery.md, "The kernel"; `kernel-imx6slrecovery`: "A device without UEFI") |

The release is `<KERNELVERSION>-<flavor>.<cfg6>-g<commit12>`, with `cfg6` the first six
hex digits of sha256 over the final `.config` followed by the lines `builder=<image>@sha256:…`,
`firmware=` (`kernel.manifest`'s value) and `layout=` (the tree layout version in
`scripts/kernel.sh`), each ended by a newline. The builder is GlassineOS/builders'
`kernel-build`, pinned by its amd64 manifest digest, so the kernel stages run natively on
amd64 and through QEMU elsewhere. A kernel names no device tree; the two are paired by a
device's `select` record.

| File | What |
|---|---|
| `stages/kernel-<soc>/kernel` | the flavor, the source's defconfig and its config fragments (from `kernel/configs/` or `arch/arm64/configs/`, where kbuild finds them) |
| `stages/kernel-<soc>/build.config` | options this build sets over the source's configuration |
| `stages/kernel-<soc>recovery/` | the same for the recovery's kernel; `modules=no` in its `kernel` leaves out every module before its `build.config` is merged |
| `targets/<device>/target` | the device's target description: architecture, SoC, kernel stage, device tree |

Every option the fragments and `build.config` ask for must be in the final configuration,
or the build fails; an option a fragment turns off must exist in the source's Kconfig
files, so a misspelled or renamed one fails too. The kernel compiles in a cache mount
that holds a copy of the source and the objects: a new commit rebuilds only what it
changed, and an empty cache gives the same bytes. The mount is named after the builder's
digest, so a new builder starts from an empty one.

    docker buildx build --platform linux/arm64 --target kernel-export -o type=local,dest=out .
    docker buildx build --platform linux/arm64 --target dtb-export -o type=local,dest=out .
    scripts/kernel-check out              # the release, the manifests, every checksum
    scripts/kernel-check --partial out    # only one of the two exports in out/
    scripts/kernel-repro.sh repro         # two builds, the second from scratch: same bytes

The `kernel` workflow builds and checks these on changes to the kernel side; started by
hand it can also run the reproducibility check.

## The x86-64 kernel

    scripts/registry exports uefi-pc out          # pulled when its key is published, else built
    docker buildx build --platform linux/amd64 --build-arg KERNEL=stable --target kernel-export -o type=local,dest=out .

`kernel-stable` installs Alpine's `linux-stable` as a package, at the version its
`lock.x86_64` names, with the `linux-firmware` subpackages for common PC hardware (GPUs
of AMD and Intel, Wi-Fi and Bluetooth of Intel, Qualcomm Atheros, Realtek, Broadcom,
Cypress and MediaTek, Realtek's Ethernet; `stages/kernel-stable/packages` lists them) and
the CPU microcode (`linux-firmware-amd-ucode`, `amd-ucode`, `intel-ucode`). Decision
0016: firmware published for redistribution, as locked distribution packages, never
committed files. `scripts/kernel-package.sh` lays it out as kernel-export's
`modules/<release>/`: the modules and depmod's files, the image as `vmlinuz` (the EFI
stub), `firmware/`, `microcode/` and `kernel.manifest`.
- **firmware/** is what the packages installed in `/lib/firmware` (about 261 MB, already
  zstd-compressed by Alpine; a package's symlinks become hard links), bound on
  `/lib/firmware/updates` at boot like any kernel's. The packages carry no license
  files, so `firmware-licenses-pc` adds them from upstream at the packages' own tag
  (checked against its pinned commit): `WHENCE` (which license covers which file) and
  every license file at the top of the tree, plus the Debian copyright files of the two
  Raspberry Pi sources Alpine adds to `brcm/` and `cypress/` (pinned by checksum). The build fails when the packages' version isn't
  that tag (`LINUX_FIRMWARE_TAG`), so a lock refresh that moves `linux-firmware` needs
  the new tag's licenses. `kernel.manifest`'s `firmware` lists every file
  (`name@sha256-16`; a space in a name as `%20`, a `%` as `%25`), as a compiled
  kernel's does.
- **microcode/** holds the early microcode archives (`intel-ucode.img`,
  `amd-ucode.img`) and their licenses. The kernel loads microcode only early, from an
  uncompressed archive in front of the initramfs; nothing puts them there yet (the
  loader's job).
- NVIDIA's firmware (nouveau) isn't included yet.

Unlike a kernel compiled here, the release is the package's own (`7.1.5-0-stable`),
`source=` names the package and its version, there is no builder, layout or
configuration hash, and `scripts/kernel-check` (an arm64 compile's checks) doesn't
apply. The release doesn't name the firmware, so the firmware and microcode packages
move only together with `linux-stable` (the lock refresh holds them otherwise; "Locks"
above), and a tree never changes under one release.

**One release, one tree.** `scripts/kernel-release-check KERNEL_DIR` compares the
export's tree (the sha256 of the content manifest of `modules/<release>/`, owners as
0:0, hard links not counted) with every published tree of the same release, and fails,
naming both, when they differ: the registry's `images-kernel:release-<release>`
(docs/registry.md, "Releases"), and with `--artifacts DIR` the artifacts folder's
`modules/<release>.manifest` and the newest release folder of each target (which must
have that manifest when it carries the release). `scripts/build` runs it on every build
(the registry unless `--no-registry`), CI on every kernel export (`kernel` and `build`
workflows), and `scripts/registry publish` refuses a kernel whose release is published
with another tree. It applies to every kernel; a compiled one's release already follows
its firmware (`cfg6`). The x86-64 kernel is published by the `kernel` workflow as the
`uefi-pc` target's only export, with its release tag.

`scripts/test-boot-qemu-x86_64.sh` (CI: boot-qemu's `boot-qemu-x86_64` job, with KVM)
boots the PC's base, this kernel and the initramfs built for x86-64 in
`qemu-system-x86_64` under UEFI firmware (OVMF starts the kernel's EFI stub;
`-kernel`/`-initrd`, no boot loader) through boot's outside-base harness, the same
lifecycle and the same `QTEST DONE` as the arm64 test, and checks that every boot
started under UEFI and loaded all of its boot modules. The kernel set's initramfs is the
release's initramfs, a board archive (the harness's partition names) and the kernel's
boot-modules archive (boot's `build-boot-modules.sh`: `linux-stable` builds its disk and
file system drivers as modules). No stage here assembles a PC's kernel set, so the test
does; on a PC that is the loader's and the installer's (GlassineOS/boot spec 010). Its
header says what else differs from a real PC.

## The registry

CI on `main` publishes the kernel, device-tree, initramfs and boot-image exports to
`ghcr.io/glassineos/images-*`, each under a key computed from every input that can
change its bytes, once a second build from scratch gave the same bytes, and the layer
cache beside them; anyone can read them without a login. `scripts/build` pulls an export
published under its key instead of fetching the kernel's source and compiling, and
builds the others; `--no-registry` builds everything. Names, keys and the image layout:
`docs/registry.md`.

    scripts/registry keys onyx-noteair             # each export's key
    scripts/registry keys onyx-noteair --explain kernel-export   # what went into it
    scripts/registry status onyx-noteair           # published under its key, or why not

## Initramfs and boot image

```
boot-src + alpine → initramfs → initramfs-export           boot/initramfs/<commit12>@<id>.*
kernel-export + dtb-export + initramfs-export + boot-src → boot → boot-export
                                                           bootimg/<id>.*, select/<device>
```

| Stage | Makes |
|---|---|
| `boot-src` | GlassineOS/boot at the commit pinned in the Dockerfile (`BOOT_COMMIT`) |
| `initramfs` | boot's `build-initramfs.sh` in arm64 Alpine, with a locked package set (`stages/initramfs`). No board.conf and no kernel modules in it, so one initramfs serves every device |
| `initramfs-export` | `boot/initramfs/<commit12>@<sha256-16>.cpio.gz` and its `.manifest`: named by boot's commit and the content, since the locked tools also shape the bytes |
| `boot` | one device's boot image, packed by boot's `lib/glassine-bootimg-pack` from the other three exports (a published export given as a build context stands in for building it) |
| `boot-export` | `bootimg/<id>.img`, its boot record `<id>.manifest`, and `select/<device>`: the kernel, device tree and initramfs the device's update installs |

The packer takes every header value from `targets/<device>/board.conf`, the boot section
of the target description (GlassineOS/boot's board.conf, verbatim); no reference image
is read. It adds the board.conf to the ramdisk, refuses a kernel that isn't the release
its directory names, and fails when the image is larger than `PART_SIZE`. A change to the
initramfs repacks without touching a kernel layer, and a kernel change reuses the
initramfs.

    docker buildx build --platform linux/arm64 --target boot-export -o type=local,dest=out .
    scripts/boot-check out                # header values, parts, id, size, boot record

(`boot-check` also needs the kernel, device-tree and initramfs exports in `out`.)

## RAM environment

The Tolino Vision 3 HD has a memory system of its own for the installer
([docs/ramenv.md](docs/ramenv.md#the-e-readers-memory-system)); `scripts/test-reader-qemu.sh`
tests it, the Reader's first start, hibernation and an update in an emulated 32-bit machine.

A boot image that runs from RAM and serves the device's whole storage to a computer over
USB: read-only for the backup before an install, and writable only in the ranges the
installer arms (the partition table and the system's partitions). Built only with
`--target ramenv-export`; [docs/ramenv.md](docs/ramenv.md).

## Recovery

The GlassineOS recovery (GlassineOS/boot spec 008) is the RAM environment plus
glassine-deploy (boot's, at `BOOT_COMMIT`), diagnostics and a text menu on a USB serial
function. It speaks the RAM environment's protocol (versions 1 and 2 unchanged), so it
can stand in for it in an install. Protocol version 3 adds STATUS, DEPLOY (select, roll
back, reset, each confirmed by a token) and DIAG. It boots its own kernel, with everything built
in and no modules (`--target recovery-kernel-export`). Its screen
is the e-ink panel; where the device keeps another system, it can restart into that
system's recovery. Not run on a device yet. Built only with
`--target recovery-export`; tested by `scripts/test-recovery.sh`;
[docs/recovery.md](docs/recovery.md).

The 32-bit e-reader without UEFI (Tolino Vision 3 HD) has its own build, a kernel set for
its loader (`--target recovery-export-armv7`, tested by `scripts/test-recovery-armv7.sh`;
[docs/recovery.md](docs/recovery.md#a-device-without-uefi-the-imx6sl)). Not run on a
device.

## The PC installer drive

    scripts/installer-drive [--out DIR] [RELEASE_DIR]

makes one raw disk image (and its `SHA256SUMS`) that a person writes to a USB stick as it
is ([specs/004-installer-drive](specs/004-installer-drive/spec.md)). Started on a UEFI PC
with Secure Boot off, it runs a GlassineOS live session (the release's base, read-only,
with every change in memory) and installs the release it carries with GlassineOS/installer,
without a network. From a PC release folder (`scripts/pc-release`'s, or a published one
unpacked; without one, pc-release makes it first) and `glassine-install`, built static at
the commit in `scripts/test-pc-release-qemu.installer` (`scripts/installer-build.sh`).

| Partition | What |
|---|---|
| `glassine-drive-esp` (EFI system, FAT32, 128 MiB) | a boot partition (GlassineOS/boot's `boot-partition.md`) with the release's loader at the removable-media path, the session as its only recovery image and no loader record, so the loader writes nothing to the drive |
| `glassine-drive-data` (ext4) | `release/<name>/` (the release folder byte for byte), `installer/` (`glassine-install`, `uefi-pc.toml`, its commit), `records/` (the installer's records and backups), 1 GiB free at least |

The session's `initrd` is the release's microcode, initramfs and boot modules, then the
drive's start archive (`drive/init`, plus `loop.ko` from the pool's modules and the
session's files in `drive/`). It mounts the data partition and the pool image read-only,
makes the root an overlay of the live layer (`live/layer/` on the data partition: the
installer window and what it needs from Alpine 3.24 and the GlassineOS repository, packages
locked in `drive/live-lock.x86_64`, built at the drive's build on the release's own base and
never part of the release) over the base, with every change in memory, and takes every
`glassine-*` service but `glassine-font-cache` out of the runlevels. The first console
(`drive/session-shell`) asks for the language and the keyboard layout (the console takes the
layout at once), then `glassine-drive live` makes the temporary account `live` (in memory,
no password), writes its keyboard layout and `LANG`, the marker `/run/glassine/no-setup`
(GlassineOS/shell spec 017: no first-run setup), the helper's configuration
(`/etc/glassine-installer/helper.conf`) and a doas rule for the one helper, and starts the
real desktop (`glassine-session`: sway-glassine and glassine-shell) for that account. Its
first window is the installer's window (`glassine-install-window` from the package
`glassine-installer-window`, GlassineOS/installer spec 006), fullscreen, showing the
installer's screens from `installer/site/` on the data partition (built from the pinned
installer commit with its toolchain image: `scripts/installer-build.sh`); it is also an app
of the desktop. The window installs through `glassine-install-helper` (root), which runs
`glassine-install install --pc --events` as a process of its own, so the install outlives
the window, and mounts the data partition read-write for the run only. The second console
(`drive/session-shell2`) has the greeting (a developer preview) and `glassine-drive`. Its
command line names no system partition or
userdata (the nil identity), so no boot tool in the session finds one. In the session,
`glassine-drive inspect`, `plan` and `install` run the installer's commands; `plan` and
`install` add `--developer` (the installer's PC steps are untried on real PCs) and the
session's language and keyboard as `--choice language=` and `--choice keyboard=`, unless
given; `glassine-drive settings [LANG KBD]` changes them. `install` mounts the data
partition read-write for the record and the backup only, and the installer asks for its
confirmation. The installer writes the two choices to the installed boot partition's
settings record; the PC's base applies them once per system at start (the
`glassine-settings` service of `stages/device-uefi-pc`: `/etc/conf.d/loadkmap`,
`/etc/profile.d/glassine-locale.sh`) and, in the deployment's boot, removes the record
from the boot partition. The installer refuses the drive as a target: it runs from the drive's data
partition, so its inspection names that disk. `LIVE_EXTRA_REPO=DIR scripts/installer-drive` adds an
apk repository folder for a package not published yet (development).

`scripts/test-installer-drive-qemu.sh [--mode window|window-kill|install] (--drive IMAGE | RELEASE_DIR)`
(CI: boot-qemu's `pc-release` job, after the release test; `window`, `window-kill` and `window-cut`) starts the
drive as a USB stick on a virtual PC (QEMU q35, OVMF, a virtual display) with a blank NVMe disk.
**The test hooks**, for this test only: it writes `glassine.drive.test=window:<serial>` (or
`install:<serial>`, the console hook) and `glassine.drive.test.settings=de,de` (and the
serial console) into the session's `set.rec` on its copy of the drive; with `window` the
session skips the questions, sets German and the German layout, starts the live desktop,
has the window's controls pressed by their ids (`window/automation.js` of the installer,
`drive/steps-install.json`) up to the install on the disk with that serial, and powers off when
the install ended; the test takes screenshots of the virtual display (`.out/test-installer-drive-qemu/shots/`,
CI artifact `installer-drive-shots`). With `window-kill` the window is killed while the
install writes; with `window-cut` the machine is cut while it writes, the drive starts again
(`glassine.drive.test.resume=1`) and the window's Resume is pressed. The `install` hook does the console checks (the second console's shell,
the greeting, a plan, `glassine-drive install`), answering the confirmation itself. They act only on a disk
whose serial begins with `glassine-ci-`, and no drive as made carries them. The disk then
starts alone through its firmware entry, the first start and the first deployment's
accept, the deployment's `/etc` holds the German keymap and `LANG=de_DE.UTF-8`, and the
settings record is gone from the boot partition; a third start (a marker script in the deployment's upper layer) sees the installed system's first-run setup running, still asking for the language and the keyboard layout with the drive's two answers selected (`glassine-setup --prefill`, GlassineOS/shell spec 018), and keeps the Keyboard step as the real system draws it (`installed-setup-keyboard.png`). On `main`, the tested drive is published with its PC release as
`glassine-drive-<base-id>.img.xz`, named in the published `release.json` under `installer_drive`
(docs/artifacts.md, "Published PC releases").

## License

GPL-2.0-or-later (`LICENSE`). Images contain software under many licenses; each
package carries its own.
