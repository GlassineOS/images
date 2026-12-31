# The artifacts folder

What a build leaves on the build computer (specs/001-base-build), and what the
workspace's tools and the hub read to send a build to a device. `scripts/materialize`
writes it. This page owns the layout, the build manifest, the base record and the
content manifest, all at `format=1`: a key's meaning never changes within a format, and
readers ignore keys they don't know.

Two identities are kept apart. A **base** is a tree: its id follows from its content,
and within one artifacts folder one tree is one base, made once (a delta applies only to
the exact subvolume it was made against). A **build** is one run for one target: a base,
new or reused, a kernel release, a boot image and the inputs they came from. Every build
has its own record.

## Layout

`scripts/build` writes `artifacts/` in the checkout unless given another folder. Its
work files (`.work-<pid>/`) and run logs (`.logs/<target>/<start>.log`) start with `.`
and are never artifacts.

```
<artifacts>/
├── <target>/
│   ├── bases/<base-id>/
│   │   ├── record                         the base record (below)
│   │   ├── base.manifest                  copy of the base manifest inside the base
│   │   ├── tree.manifest                  the content manifest (below)
│   │   ├── packages                       the installed packages, name=version, sorted by bytes
│   │   ├── base.btrfs.zst                 the full send stream (zstd)
│   │   └── base.from-<parent-id>.btrfs.zst  the delta against its parent, if it has one
│   └── builds/<build-id>/
│       ├── manifest                       the build manifest (below)
│       ├── kernel.manifest                copy of modules/<release>/kernel.manifest
│       ├── boot.manifest                  copy of the boot record
│       └── select                         copy of the target's select record
├── modules/
│   ├── <release>.btrfs.zst                the modules subvolume's full stream
│   └── <release>.manifest                 its content manifest (owner 0:0)
│   └── releases/<build-id>/               a release for the installer (below), on request
│   └── drives/<release name>/             uefi-pc: an installer drive and its SHA256SUMS (scripts/installer-drive)
├── bootimg/<id>.img, <id>.manifest        boot images and their boot records
└── boot/
    ├── dtb/<device>@<id>.dtb, .manifest
    └── initramfs/<commit12>@<id>.cpio.gz, .manifest
```

- **Complete or absent.** Every file is written under a temporary name and renamed once
  complete; a base directory and a build directory are each assembled under a name
  starting with `.` and renamed as a whole. A name starting with `.` or ending in `.tmp`
  is never complete and is never read as an artifact. A base is complete when its
  `record`, `tree.manifest` and full stream are there and each stream's sha256 equals
  the one in its record; a base used as a parent or reused is checked this way first.
- **Streams** each hold one read-only subvolume, named by the base id (by the release
  for modules); they are what `glassine-deploy receive` takes (`--modules` for modules).
  The full stream and the parent plus the delta give the same tree and the same received
  UUID. A base has at most one delta, made with the base. Full streams stay: they are
  the parents of later bases.
- **Modules, boot images, device trees and initramfs** are named by their content
  (release, content ids), shared by every build that uses them and written once: an
  existing name with other bytes fails the build. A complete modules stream for a
  release is reused only when the export's content manifest equals `<release>.manifest`.
- **Parent of a new base:** by default the base of the newest build record of the target
  (by build id), which may be a base that build reused; or one named by its base id.

## Base id

`<yyyymmdd>-<tree16>`:

- `yyyymmdd`: the UTC date of the build that first made the base.
- `tree16`: the first 16 hex digits (lower case) of the sha256 of these bytes: the
  content manifest (`tree.manifest`, exactly as below), followed by the base manifest's
  lines other than its `base=` and `version=` lines, in their order in the base
  manifest, each ended by a newline. With `format=1` that is `format=1\nlocks=<locks>\nneeds=<needs>\nfeatures=<features>\n`.
  So a change of `locks`, `needs` or `features` is another base.

**Readers treat a base id as an opaque name.** They never parse, sort or compare its
parts: a time comes from a record's `built`, a tree from its `tree`. A delta finds its
parent by the received UUID, not by name. One reader doesn't follow this yet:
GlassineOS/boot's last-resort bare boot (no current deployment's base on the device)
takes the last base name in sort order (GlassineOS/boot#21). Until that changes, a new
id form must sort after the old ones.

A build whose `tree16` equals that of a complete base of the same target reuses it: no
new subvolume or stream. The base manifest
(`/usr/share/glassine/base.manifest`, GlassineOS/boot's `docs/kernel-artifacts.md`) is
written into the base, mode 0644, owner 0:0, before it is made read-only; it is not
part of the content manifest.

## Image version

A base's `version` in its base manifest is its image version (specs/001-base-build
FR-012a): `YYYY.MM.DD`, the date its id starts with, so it is made with the base and
never changes, and a reused base keeps it. The running system and its start menu name a
base by it (GlassineOS/boot's `glassine-deploy list`, `version`). Bases made on the same
day share a version and differ by id.

## The content manifest

The tar export extracted onto a plain directory as root (numeric owners, extended
attributes and capabilities kept), described by `scripts/tree-manifest.py`. One line
per entry, the tree's root included as `.`:

```
<path> <type> <uid>:<gid> <mode> <size> <what>[ =<first>][ <name>=<value>]...
```

| Field | Value |
|---|---|
| `path` | relative to the root, no leading `./`; the root is `.` |
| `type` | `-` regular file, `d` directory, `l` symlink, `c` character device, `b` block device, `p` FIFO, `s` socket |
| `uid:gid` | numeric |
| `mode` | the permission bits with setuid, setgid and sticky, 4 octal digits |
| `size` | a regular file's size in bytes; `0` for every other type |
| `what` | a regular file's sha256 (64 hex, lower case); `-> <target>` for a symlink, dangling or not; `dev <major>,<minor>` (decimal) for a device node; `-` otherwise |
| `=<first>` | only for an entry that is not a directory and has more than one hard link: the path of the group's first entry in manifest order (the first entry names itself) |
| `<name>=<value>` | every extended attribute (`security.capability` and `user.*` included), sorted by the bytes of the name; the value in lower-case hex |

Lines are sorted by the bytes of the raw path and each ends in a newline. In `path`,
`<target>` and attribute names, every byte outside `0x21`–`0x7e`, and the backslash,
is written as `\xHH` (lower-case hex); everything else as itself. No timestamps.

## The base record

`<target>/bases/<base-id>/record`, `key=value`, first line `format=1`.

| Key | Value |
|---|---|
| `base` | the base id |
| `tree` | the id's full sha256 (64 hex) |
| `parent` | the parent base id, or empty |
| `uuid` | the subvolume's UUID |
| `received_uuid` | the received UUID of the subvolume its streams give (equals `uuid`) |
| `build` | the build that made it |
| `stream_sha256` | sha256 of `base.btrfs.zst` |
| `delta` | the delta's file name (`base.from-<parent>.btrfs.zst`), or empty |
| `delta_sha256` | its sha256, or empty |

## The build manifest

`<target>/builds/<build-id>/manifest`, `key=value`, first line `format=1`. The build id
is the build's UTC start time `YYYYMMDD-HHMMSS`, with `-2`, `-3`, … when that one is
taken. The manifest never enters a base.

| Key | Value |
|---|---|
| `build` | the build id |
| `base` | the base id |
| `target` | the target |
| `tree` | the base id's full sha256 |
| `parent` | the base's parent, or empty |
| `reused` | `yes` when this build reused an existing base, else `no` |
| `uuid`, `received_uuid` | the base subvolume's UUID and received UUID |
| `built` | the build's start, `YYYY-MM-DDTHH:MM:SSZ` |
| `images_commit` | this repository's commit |
| `images_clean` | `yes` when the checkout had no uncommitted changes to tracked files and no untracked files git doesn't ignore (a stage's `COPY` reads those), `no` otherwise, empty when unknown |
| `trial` | `yes` or `no` |
| `trial_reasons` | why it is a trial, space-separated: `local:<input>`, `arg:<NAME>` (differs from the Dockerfile's default; never for the commit of an input marked `local`, which `local:<input>` covers), `dirty`, `clean-unknown` |
| `unmerged` | the inputs whose commits are not on their branch, space-separated; a local checkout's commit that its repository doesn't have (not pushed) is among them |
| `locks` | the base manifest's `locks` |
| `lock.<stage>` | sha256 of the stage's lock for the target's architecture (`stages/<stage>/lock` for arm64, `stages/<stage>/lock.x86_64` for x86-64, `stages/<stage>/lock.armv7` for 32-bit ARM), for every locked stage the base and the boot image are built from |
| `arg.<NAME>` | every build argument in effect: the Dockerfile's defaults with the overrides applied (`DEVICE` is the target) |
| `input.<input>.commit` | a git input's commit; `<input>` is its commit argument (`LINUX_SDM660`, `DTB_COMMIT`, `BOOT_COMMIT`) |
| `input.<input>.tree` | that commit's tree (when no export built here fetched the commit, the tree a pulled export's annotation names, docs/registry.md) |
| `input.<input>.branch` | the branch it follows (the `# branch: <name>` line above the argument in `Dockerfile`) |
| `input.<input>.local` | `yes` when it came from a local checkout, else `no`. A checkout serves every input of its repository: a kernel checkout marks `DTB_COMMIT` too |
| `builder.<image>` | each builder image's digest |
| `export.<export>.key` | the key of each registry export (`kernel-export`, `dtb-export`, `initramfs-export`, `boot-export`), docs/registry.md |
| `export.<export>.from` | where that export came from: `<package>@sha256:<digest>`, the published export pulled under its key (the digest the registry gave for the key, which the pull was checked against), or `built` when it was built on this computer |
| `kernel_release` | the kernel release |
| `bootimg` | the boot image id; empty for a target without a boot image (a PC: its target file's `exports=` has no `boot-export`), whose build record has no `boot.manifest` or `select` beside it |
| `initramfs` | only without a boot image: the initramfs the kernel set takes, `<commit12>@<id>` under `boot/initramfs/` |
| `boot_commit` | the GlassineOS/boot commit the initramfs is built from |
| `stream`, `stream_sha256` | the base's full stream, as a path under `<artifacts>`, and its sha256 |
| `delta`, `delta_sha256` | the base's delta, the same way, or empty |
| `modules_stream`, `modules_stream_sha256` | the modules stream, the same way |

A build is a trial when an input came from a local checkout, a build argument differs
from its `Dockerfile` default, or the checkout had uncommitted changes. A trial can be
sent to a device but is never promoted.

**A developer boot image.** `--build-arg CMDLINE_EXTRA=<words>` appends the words to
the command line of the build's boot image (such as `glassine.devmode=usb`, which a
board's `CMDLINE` never carries): the image is packed from a copy of the target's
`board.conf` whose last line is the longer `CMDLINE`, and its boot record's `cmdline`
and `board` describe that copy. The build record names it (`arg.CMDLINE_EXTRA`,
`trial_reasons` `arg:CMDLINE_EXTRA`). The boot image of a build that isn't a trial
carries no `glassine.devmode`: `scripts/boot-check` fails it otherwise.

**Local checkouts.** `scripts/build --local <NAME>=<DIR>` builds every input of a
repository from a clean checkout of it: the input's commit is the checkout's (`arg.*`
and `input.<input>.commit` name it), `input.<input>.tree` is that commit's tree, and
`input.<input>.local=yes` is what tells the build apart from one of the pinned source.
The records the build makes from that source keep the repository's URL:
`kernel.manifest`'s `source=<repository>@<commit>` is the pinned repository, since a
commit id names the same tree wherever it lies, and a path on the build computer would
mean nothing on another one.

## Promoted builds

`promoted/<target>/<build-id>/manifest` in this repository: the build manifest of a
promoted build, byte for byte. `scripts/promote` writes and stages it; the commit that
adds it is the promotion. A build is promoted at a commit of this repository only when:

- it is not a trial: `trial=no`, no `trial_reasons`, `images_clean=yes`, no input
  `local=yes`;
- its `images_commit` has the same tree as that commit;
- each git input's `tree` is the tree of a commit on its `branch` in its repository
  (the commit itself, or another one with the same files, such as a squash merge).

A promoted record never changes: promoting the same build again finds the same bytes.
Readers find the build's other files (the base, its streams, the modules stream, the
boot image) by the names this record holds, in an artifacts folder that has them.

## Releases

`scripts/pool-image ARTIFACTS TARGET [--build ID] [--ramenv DIR] [--recovery DIR|FILE]
[--boot-loader FILE] [--layout FILE]` turns one build into what GlassineOS/installer reads (its spec 002, FR-019a): a folder with `release.json`
and the files it names. Default place: `<artifacts>/<target>/releases/<build-id>/`
(`--out DIR` for another); it is written under a `.`-name ending in `.tmp` and renamed
when complete, and an existing one is never replaced.

```
releases/<build-id>/
├── release.json
├── base/<base-id>.pool.img          the system partition's first contents (btrfs)
├── kernel/<bootimg-id>.img          the build's boot image, for boot_b
├── ram-environment/<id>.img         with --ramenv: the RAM environment, for recovery
├── boot-loader/<name>               the boot loader the target pins, for its partition
├── partition-layout/<name>          the partition layout the target pins
├── loader-partition/glassine-boot.img  a raw boot partition's first contents
└── recovery/<id>.img                with --recovery: the recovery, for its partition
```

A target may fix the size of its system partition (`SYSTEM_PART_SIZE` in
`targets/<target>/release.conf`); a base that needs more fails.

**The Reader's release** (`tolino-vision3hd`) has three roles: `base` (the system
partition, partition 3, 1536 MiB), `kernel` (the boot image, written to partitions 1
and 2, 32 MiB each) and `ram-environment` (the memory system, docs/ramenv.md). It has no
boot loader, partition layout or recovery: the installer keeps the boot loader and writes
the MBR itself. Partition 4 gets 8 MiB of zeros, and the first start formats it.

    scripts/build tolino-vision3hd --artifacts A
    scripts/registry exports tolino-vision3hd W
    docker buildx build --platform linux/arm/v7 --build-arg DEVICE=tolino-vision3hd \
        --build-arg KERNEL=imx6sl --build-context kernel-export=W/kernel-export \
        --build-context dtb-export-armv7=W/dtb-export \
        --target ramenv-export-armv7 -o type=local,dest=W/ramenv .
    scripts/pool-image --ramenv W/ramenv A tolino-vision3hd

`scripts/build` on a computer whose builder is a `docker-container` one without the
host's binfmt handlers needs `BUILD_SKIP_EMULATION_CHECK=1`. The memory system needs
another source of `glassine-readerwrite` until its pin moves (docs/ramenv.md).

A target without a boot image (a PC: its target file's `exports=` has no
`boot-export`) needs `--kernel DIR`, its kernel export, and has the parts of a kernel
set (GlassineOS/boot's `docs/boot-partition.md`) in place of the boot image, and no
RAM environment or partition layout:

```
releases/<build-id>/
├── release.json
├── base/<base-id>.pool.img                 base: the glassine-system partition's first contents
├── kernel/<release>/vmlinuz                kernel: the EFI stub (cmdline, release)
├── kernel/<release>/<name>-ucode.img       microcode-<name>: each early microcode archive
├── initramfs/<commit12>@<id>.cpio.gz       initramfs (identity)
├── board/board.conf                        board: targets/<target>/board.conf
├── boot-modules/boot-modules.cpio.gz       boot-modules: boot's build-boot-modules.sh
├── splash/default.gspl                     splash: a plain picture (release.conf SPLASH_*)
└── boot-loader/<name>                      the boot loader the target pins, when it pins one
```

Every file but the board, the boot modules and the splash is checked against what the
build recorded: `vmlinuz` and the microcode against `modules/<release>.manifest`, the
initramfs against its record, and the board against the base's
`/etc/glassine-bootimg/board.conf` (`tree.manifest`), so the kernel set and the booted
system read the same board keys. The boot modules are made from the kernel export by
boot at the layout's commit, in a container of the target's architecture.

| Role (PC) | kind | min_partition_bytes |
|---|---|---|
| `base` | `btrfs-pool-image` | as above |
| `kernel` | `efi-kernel` | spec 002's rule for a boot partition of files: three kernel sets (the kernel and the `initrd` the installer assembles from these parts), two recovery images, two splashes of 32 MiB, all twice, + 8 MiB, a whole MiB. Without a recovery, each recovery image counts as one kernel set |
| `initramfs`, `board`, `microcode-<name>`, `boot-modules`, `splash` | `initramfs`, `board-conf`, `cpio`, `cpio-gz`, `glassine-splash` | none (parts of the boot partition's files) |
| `boot-loader` | `efi-application` | its size |

`kernel` also states `cmdline` (the board's `CMDLINE`) and `release`; `initramfs` states
`identity`. `missing` lists `boot-loader` while the target pins none and `recovery`.

**Pinned roles.** The boot loader and the partition layout aren't built here.
`targets/<target>/release.conf` pins each by URL and SHA-256 (`BOOT_LOADER_URL`,
`BOOT_LOADER_SHA256`, `BOOT_LOADER_PART_SIZE`, the boot loader partition's size;
`LAYOUT_URL`, `LAYOUT_SHA256`). pool-image fetches each before it makes the pool image,
or takes `--boot-loader FILE` / `--layout FILE` instead (offline, or a file built by
hand from the same source), and refuses any file whose SHA-256 isn't the pin's. The file
keeps its URL's name. A target without a pin for a role has no such role in its
releases, and the option for it is refused. For the Onyx Boox Note Air the boot loader
is the `abl.elf` asset of GlassineOS/abl's release
`LA.UM.7.2.c25-12600-sdm660.0-glassine1` (which rebuilds the flashed image byte for
byte), and the layout is GlassineOS/installer's `layouts/onyx-noteair.json` at a pinned
commit (the installer's tests hold it against the device description and the A/B
table).

**The recovery** (`--recovery`) is a recovery-export (`--target recovery-export`):
`DIR/recovery/<id>.img` checked against its `.manifest` (this target, `role=recovery`),
like the RAM environment; or one image FILE, taken as it is.

**The pool image** (role `base`, kind `btrfs-pool-image`) is a whole btrfs file system
that the installer writes as bytes to the start of the system partition (the RAM
environment only writes armed ranges; nothing on the device runs `mkfs` or `receive`
during an install). It is made in a privileged container
(`scripts/pool-image-container.sh`, a loop device on a tmpfs for the scratch file
system, like materialize), and **it is byte-reproducible** (below):

1. A scratch btrfs on a loop device, where the kernel does what only it can: boot's
   `glassine-deploy init POOL --install-marker` on the empty, mounted file system
   (`bases/`, `modules/`, `state/` as boot's `docs/deployments.md` defines it, and the
   install marker `state/install`; the layout is boot's, this repository never writes
   it by hand), the base's full stream received into `bases/<base-id>` and the build's
   modules stream into `modules/<release>` (the release of the boot image in `kernel`).
   The received trees are copied to a plain directory (`rsync -aHAX`), with the base's
   `boot/` files as GlassineOS/boot's `glassine-deploy receive --boot` keeps them (boot's
   `docs/kernel-artifacts.md`, "On the system partition"): the initramfs the release
   boots (a PC: the build's `initramfs`; a target with a boot image: its boot record's
   `initramfs`) and, where the boot record names one, its device tree (`dtb`), each with
   its manifest, under `boot/initramfs/` and `boot/dtb/`. Each is checked first as
   `receive --boot` checks it (the manifest's `sha256` is the file's, the name's id its
   first 16 hex digits, the name's commit12 or device the manifest's). So the first
   kernel update on an installed system finds them. Nothing of this scratch file system
   is in the image.
2. `mkfs.btrfs --rootdir` makes the pool image from that directory in user space:
   `bases/<base-id>` and `modules/<release>` as read-only subvolumes, zstd-compressed, no
   mixed block groups, shrunk (`--shrink`) to what it holds. Its `--rootdir` sizes the
   data chunk by the uncompressed tree, so the image holds some free space inside its
   chunks, which the installed file system uses like any other.
3. `scripts/btrfs-patch-roots.py` gives the two subvolumes their received UUIDs, as
   the kernel's receive would: `received_uuid` (the base record's, so every later base
   arrives as a delta; the modules' from their stream), `stransid` (the stream's),
   `rtransid`, `stime`, `rtime` in the root items, and the UUID tree's
   `UUID_KEY_RECEIVED_SUBVOL` entries that btrfs-progs' receive finds a delta's parent
   by. Offline, on the unmounted image: the kernel's receive would stamp the clock and
   its own counters.
4. Grown by the margin (`btrfs filesystem resize --offline`: `--margin`, 64 MiB), a
   whole MiB, at least 256 MiB (the kernel refuses a smaller btrfs); `btrfs check`, then
   mounted read-only and checked: the layout, the received UUIDs, the boot files, and the
   content manifests of `bases/<base-id>` and `modules/<release>` against the trees the
   scratch file system received (`scripts/tree-manifest.py`: modes, owners, xattrs,
   hard links, contents). The image is not partition-sized: the first start grows the
   file system to the partition (GlassineOS/boot). Every unit installed from one image
   has the same btrfs fsid.

**Reproducible.** The same base id, kernel release, boot commit, margin and
container image give the same `<base-id>.pool.img`, bit for bit
(`scripts/test-pool-image.sh` builds it twice and compares). The kernel can't be made to
do that: it stamps the clock into every inode and root item, lets writeback decide the
extents, and counts inode sequence numbers as it goes. So the file system is made in
user space, and what `mkfs.btrfs` takes from the environment is fixed:

| What varied | How it is fixed |
|---|---|
| file system UUID, device UUID | `mkfs.btrfs -U` / `--device-uuid`, a hash of the base id and the kernel release |
| chunk tree UUID, subvolume UUIDs (no option) | `uuid_generate` replaced by a counter seeded from the same hash (`scripts/pool-image-shim.c`, `LD_PRELOAD` for `mkfs.btrfs` only) |
| creation time of every inode, subvolume and root item | the shim's `time`, `gettimeofday` and `clock_gettime`: `SOURCE_DATE_EPOCH`, midnight UTC of the base id's date (one tree is one base id, a rebuilt tree reuses the base, so it is the same for every build) |
| `atime` and `ctime` of every inode (`mkfs` copies the source's; its `ctime` is when the container copied the tree) | the shim's `stat`, `lstat`, `fstat`, `fstatat`: `SOURCE_DATE_EPOCH`; `mtime` stays the file's own (the stream's) |
| order of the tree walk (inode numbers, which name of a hard-linked file comes first, extent order), from the tmpfs's directory order | the shim's `nftw`, the one `mkfs.btrfs` calls: entries by name |
| directories the build made or moved (`state/`, `boot/`, `bases/`, `modules/`, the subvolumes' top directories: their `mtime` is when they were received) | set to `SOURCE_DATE_EPOCH` |
| `created=` in `state/install` (boot's `init` writes `date -u`) | `date` for that one command is `date -d @SOURCE_DATE_EPOCH` |
| received UUID, `stransid`, `rtransid`, `stime`, `rtime`, UUID tree entries (the kernel's receive) | `scripts/btrfs-patch-roots.py` (above) |

What it depends on: the `btrfs-progs` and `zstd` of the container image
(`MATERIALIZE_IMAGE`, default `alpine:3.24`, which moves with Alpine's 3.24 updates: a
new `btrfs-progs` may lay the file system out differently, and then the same inputs give
another image, once; `scripts/pool-image-container.sh` prints the version), and the
bytes of the streams, the boot files and boot's `init`. The kernel and the host don't
matter for the bytes: the scratch file system only supplies the tree, which the
content-manifest check ties to what the image holds. `min_partition_bytes` is computed
from the superblocks' `bytes_used` of three images made the same way (the layout alone,
with the base, with the modules), not from a mounted file system's `usage`.

The boot that lays the pool out is the build's `boot_commit` (fetched from the
Dockerfile's `BOOT`), so the layout and the initramfs that reads it come from one
commit. `--boot DIR` (a clean checkout) or `--boot-commit SHA` takes another one; the
release is then a trial (`boot:<commit12>`). A boot without the `init` verb fails the
command and leaves nothing.

**release.json**, `release_format` 1. Per role the installer reads `file` (relative to
the folder), `sha256`, `size`, `kind` and `min_partition_bytes`:

| Role | kind | min_partition_bytes |
|---|---|---|
| `base` | `btrfs-pool-image` | spec 002's rule: the base's used bytes as received + `keep_updates` × 64 MiB + the modules' used bytes, × 1.25, at least 1 GiB, a whole MiB; never below the image. `keep_updates` is the device's (installer spec 002 FR-018c, boot spec 007): `KEEP_UPDATES` in the base's `/etc/glassine/deploy.conf`, read as text (the last assignment), the value the installed glassine-deploy reads; missing or not a whole number of 1 or more: 1 |
| `kernel` | `raw-image` | the target's `board.conf` `PART_SIZE` (every later boot image is packed to that limit) |
| `ram-environment` | `raw-image` | its size |
| `boot-loader` | `raw-image` | the pin's `BOOT_LOADER_PART_SIZE`; a larger file is refused |
| `partition-layout` | `gpt-recipe` | its size |
| `loader-partition` | `raw-image` | its size, the partition's: `LOADER_PART_SIZE` in the target's `release.conf` |
| `recovery` | `raw-image` | its size |

A target whose `board.conf` says `BOOT_FORM=raw` (the Note Air: its parent boot loader starts
the GlassineOS loader from the raw partition `glassine-boot`, GlassineOS/boot
`docs/boot-partition.md`) has the role `loader-partition`: what that partition holds before
the first start. `scripts/loader-partition.sh` makes it from the base's own
`/usr/share/glassine/loader` with boot's `glassine-boot-raw`: the region table, the default
splash, the loader, and a loader record with both slots alike, no start counted and the
board's loader keys. It is byte-reproducible. A later loader comes with the base's loader
update; nothing writes this image to an installed system.

Readers ignore the other keys: `target`, `build`, `trial` and `trial_reasons` (the
build's, plus `boot:<commit12>`), `missing` (the roles this folder doesn't supply:
`ram-environment` without `--ramenv`, `recovery` without `--recovery`, `boot-loader` and
`partition-layout` for a target that doesn't pin them), and per role where it came from
(`base`, `received_uuid`, `kernel_release`, `layout_boot_commit`, `bootimg`, `ramenv`,
`recovery`, `url`), and the base's `keep_updates`.

`scripts/test-pool-image.sh` tests it on fixtures: the folder and release.json with all
seven roles (the boot loader from `--boot-loader`, the layout fetched from a `file://`
pin), wrong pinned bytes and an unpinned target's `--boot-loader` refused, the missing
roles of a target without pins, the loader partition read back with boot's own tool, the base's `keep_updates` (none: 1; a base that keeps 16:
its least partition 16 × 64 MiB × 1.25 above its own size), the image read-only (the base read-only with its received UUID, the modules, the marker,
`boot/` with exactly the boot image's device tree and initramfs, a PC's initramfs), an
initramfs or device tree whose manifest doesn't match refused,
and, on a copy grown to `min_partition_bytes`, a delta made by materialize (a base and
its child) received onto the base inside the image.

## Published PC releases

On `main`, boot-qemu's `pc-release` job makes the generic x86-64 UEFI PC's release folder
(`scripts/pc-release`) and tests it (`scripts/test-pc-release-qemu.sh`); the
`pc-release-publish` job then publishes that folder, as it was tested, as a GitHub
Release of this repository (`scripts/pc-release-publish`), together with the installer
drive made from it and tested (`scripts/installer-drive`,
`scripts/test-installer-drive-qemu.sh`; specs/004-installer-drive):

| | |
|---|---|
| tag | `uefi-pc-<base-id>-<parts>`, at the tested commit: the `base` role's `base`, and the first 12 hex digits of the sha256 over the sorted `role sha256` lines of every role, the pool image's included (it is byte-reproducible, see "Reproducible" above: the same tree, kernel and boot give the same tag; the same tree built with another `btrfs-progs` lays the pool image out differently and gets another tag) |
| kind | prerelease (GlassineOS is unreviewed) |
| `release.json` | the folder's, with one more top-level key, `installer_drive` (below): read it to see the roles' sizes and the drive before downloading |
| `uefi-pc-release.tar.zst` | the whole folder under one directory `<tag>/` (tar: names sorted, owner 0:0, time 0; zstd); its `release.json` is the folder's own, without `installer_drive` |
| `glassine-drive-<base-id>.img.xz` | the installer drive's disk image, packed with xz (image writers read it as it is) |
| `SHA256SUMS` | sha256 of the three |

`installer_drive` names the drive for tools. A browser page can't read release assets
(their downloads carry no CORS headers): it takes the asset's `size` and `digest` from
GitHub's release API instead, which name the same bytes:

```json
"installer_drive": {
  "file": "glassine-drive-<base-id>.img.xz",
  "size": 612345678,
  "sha256": "<sha256 of the asset>",
  "image_size": 2593128448,
  "image_sha256": "<sha256 of the image, decompressed>",
  "compression": "xz"
}
```

The image is written to a disk as it is. The release folder can't name the drive in its
own `release.json`, since the drive carries the folder; GlassineOS/installer ignores the
key (it reads only the keys it knows). A release published before the drive was, or a tag
that was already published with the same bytes, has no `installer_drive`: a page takes the
newest release that has the key.

The URL of each is `https://github.com/GlassineOS/images/releases/download/<tag>/<name>`.
After unpacking, `release.json`'s per-role sha256 check every file (docs: "Releases").

- **One tag, one set of bytes.** The tag names every part, so the same base with another
  kernel, initramfs, board, loader, splash or recovery is another release with another
  tag. A tag that is published already is left alone when its `release.json` names the
  same sha256 for every role but `base` (a rebuild of one base id, whose pool image
  differs in bytes only); when they differ under one tag, the job fails rather than
  replace it. A trial is never published. Test: `scripts/test-pc-release-publish.sh`.
- **Whole or not at all.** The release is made as a draft and published only once every
  asset is up; a draft a cancelled run left is deleted first.
- **Size.** GitHub's limit is 2 GiB per asset; the job fails on a larger archive or
  compressed drive (the raw drive image is larger than that; only its compressed form is
  published).
- **Retention.** Only the newest three published `uefi-pc-*` releases are kept; older
  ones are deleted with their tags. A URL holds for as long as its release is among the
  three: readers find the current ones by listing the repository's releases and taking
  the newest whose tag starts with `uefi-pc-`.

The Note Air's release folders are not published as GitHub Releases.

## Channels

What a device updates its system from (GlassineOS/boot `specs/014-base-updates`, FR-001 to
FR-006, which owns the file's format). A **channel** is the signed list of one target's bases,
newest first, one per target and channel name (`stable` for now). `scripts/channel` makes and
reads it, `scripts/channel-publish` publishes it, `scripts/test-channel-publish.sh` tests both.

| | |
|---|---|
| channel files | `channel/<target>/<channel>/channel.json` and `channel.json.minisig` (minisign, detached) on the `pages` branch, served by GitHub Pages. The URL `https://glassineos.github.io/images/channel/<target>/<channel>/channel.json` (`channel/uefi-pc/stable`) never changes. Not GitHub Releases: the organisation enforces immutable releases, so a release's assets can't be replaced. Only the `channel-publish` job writes the branch, one commit per publication. (The first channel of `uefi-pc` was a release `channel-uefi-pc-stable`; while the Pages file does not exist yet, the tools read that one and continue its serial) |
| `channel.json` | `format` 1, `target`, `channel`, `serial`, `published` (UTC), `bases`: newest first, each `base`, `uuid` (the received UUID: the base record's `received_uuid`), `parent` (base id or empty), `delta` and `full` (`url`, `size`, `sha256`; either may be absent). No `kernel` yet |
| base release | `base-<target>-<base-id>`, made by the publisher, assets: `base.from-<parent>.btrfs.zst` (when it has a parent), `record`, `tree.manifest` (the base's files from the artifacts folder). The channel's delta URLs are these assets. Not deleted by the PC release's keep-3 rule (a different tag prefix). Bases published before full streams had their own release also hold `base.btrfs.zst` there; it stays |
| full release | `full-<target>-<base-id>`, asset `base.btrfs.zst`, made by the publisher for the newest base; the channel's `full` URL of the newest base. Deleted whole (with its tag) when a newer base takes over: a published release's assets can't be deleted, the release can |
| key | minisign, no password; the private half is the secret `CHANNEL_MINISIGN_KEY` of the protected environment `channel` (a reviewer approves each run; only `main` may use it). Public halves: `stages/glassine-base/rootfs/usr/share/glassine/keys/channel/<keyid>.pub`, in every base at `/usr/share/glassine/keys/channel/` (several allowed: a new key is added one release before the old one stops signing). The current key id is `890132DB5D1D5B83` |
| target file | every base has `/usr/share/glassine/target`, one line, the `DEVICE` it was built for (`uefi-pc`, `onyx-noteair`): the device reads its channel's name from it |

**The channel key** is the one everything else leans on: a base brings the package keys with
it, so a stolen or lost package key is replaced through the channel (GlassineOS/packages,
README "Signing key"; `keys/` here is what the build trusts, and `scripts/rotate-key` there
changes it). Nothing stands behind the channel key itself, so there should be a spare that devices trust before it is needed.
`scripts/channel-spare-key FILE` makes one: the private half stays offline, the public half
is committed and reaches devices with the next base. When the key in use is lost or stolen:

1. Put the spare into `CHANNEL_MINISIGN_KEY`. The secret takes a key without a password, so
   remove it from a copy first (`minisign -C -W -s COPY`), and delete the copy after.
2. Publish a base with the old `.pub` still in the tree: the job checks the live channel, which
   the old key signed, with the keys in the tree, and signs the new one with the spare.
3. Then delete the old `.pub`, add the public half of the next spare, and publish again. A
   device stops trusting the old key when it runs that base, not before.

**Publication** (boot-qemu on `main`; the same two scripts for every target, each target its
own gate: `uefi-pc` after its PC release was tested and published, `onyx-noteair` as below):

1. The `pc-release` job runs `scripts/channel fetch`: it reads the published channel (the Pages
   URL), checks its signature with the committed keys, and downloads the newest base (full
   stream from the URL the channel names, record, content manifest, its delta) into the
   artifacts folder. That base is the new build's parent (`scripts/pc-release --parent`), so
   the delta is made against exactly the base devices run (FR-005), never against a rebuild.
   No channel yet: no parent.
2. After the QEMU tests, the job runs `scripts/channel-publish --dry-run` with a throwaway
   key (every run, pull requests too): the delta, the format, the signature.
3. On `main`, the `channel-publish` job (environment `channel`) runs `scripts/channel-publish`:
   reads the live channel from the `pages` branch (signature checked), refuses a base whose
   delta is not against its newest base, does nothing when the base is the newest already,
   makes the `serial` the live one + 1, signs, verifies the signature with the committed keys
   (a secret that doesn't match them stops the job), creates the base release and the full
   release and checks that every file the channel names is an asset of that size, commits
   the channel pair to the `pages` branch (both files in one commit, so a device never sees
   a new file with the old signature), waits until the Pages URL serves it, and only then
   deletes what the new channel no longer names: the previous newest base's full release and
   the releases of bases that left the chain, each whole.
   Releases are immutable, so the job is idempotent instead of replacing: a release that exists
   already with the assets the build has (a re-run after a failure) is accepted, and a base
   whose full stream is in its base release already names it there; one with other sizes stops
   the job.

**The Note Air** (`onyx-noteair`, channel `channel/onyx-noteair/stable/`) goes through the same
steps with its own jobs, `noteair-base` and `noteair-channel-publish`, in the same workflow
run. `noteair-base` seeds the build with the channel's newest Note Air base (`scripts/channel
fetch onyx-noteair`), builds with `scripts/build onyx-noteair --parent` (the base's validation
stage, with the device facts of `stages/device-onyx-noteair/expect`, and the kernel-side checks
run as for any build; the kernel, device tree, initramfs and boot image are pulled from the
registry, and a build that would have to compile the kernel stops: on a pull request with a
warning, on `main` as a failure), and makes the dry run. `noteair-channel-publish` runs only after
`boot-qemu` (the shared stages and the deployment lifecycle in QEMU), `first-start` (the
Note Air's device facts and board, first start to accepted deployment) and `noteair-base` passed in
the same run, in the environment `channel`. What no job tests is the Note Air itself: its
kernel, panel and radios do not run in QEMU, so the person who approves the publication is the
device gate (try the base on the device first: `glassine-deploy receive`, `stage`, restart).
A base whose features the device's accepted kernel does not provide is received by the device but
not staged until a kernel that covers it was accepted (GlassineOS/boot spec 014, scenario 9);
the channel carries no kernel sets yet. Every target writes the one `pages` branch: a push that
lost a race to another target's publication is put on top of it and tried again.

**The Tolino** (`tolino-vision3hd`, channel `channel/tolino-vision3hd/stable/`) has the same two
jobs in `.github/workflows/reader.yml`, `tolino-base` and `tolino-channel-publish`; the second
runs only after `qemu` (the Reader's tests in an emulated 32-bit machine) and `tolino-base` passed
in the same run. It is a workflow run of its own, so its approval publishes nothing else. The
approver is the device gate, with the list of specs/006-reader-image, FR-015. Its system partition
(1.5 GB) holds two full bases and no third: a device takes the channel's deltas, and a full stream
only while its two bases share most of their data.

**Retention.** Only the newest base names a full stream in the channel; at the next publication
its full release is deleted whole (a full stream of an older layout, in a base release, can't be
deleted and just stays there unnamed). The delta and `record` of every base stay, so a
device behind by any number of steps still updates by deltas. A base leaves the chain,
with its release, only when it is beyond the newest 12 **and** its release was published more
than 6 months ago (the later of the two rules, FR-003); the chain is cut only at the old end, so it
stays contiguous, and a base whose age is unknown stays. The PC releases' keep-3 rule (above) is
untouched; the channel's streams are not in those releases.

