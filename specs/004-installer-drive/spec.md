# Feature Specification: The PC installer drive

**Feature branch:** `installer-drive`
**Created:** 2026-11-27 · **Status:** Draft
**Builds on:** the PC's release (`scripts/pc-release`, [docs/artifacts.md](../../docs/artifacts.md)
"Releases", "Published PC releases") · **Interfaces consumed:** GlassineOS/boot
[docs/boot-partition.md](https://github.com/GlassineOS/boot/blob/main/docs/boot-partition.md)
(the layout, the recovery image, a kernel set's `initrd` and `set.rec`) and
[docs/boot.md](https://github.com/GlassineOS/boot/blob/main/docs/boot.md) (the boot-modules
archive) at the release's boot commit; GlassineOS/loader (the release's `boot-loader`);
GlassineOS/installer `glassine-install`, the installer window (installer spec 006) and
`devices/uefi-pc.toml` at the pinned `INSTALLER_COMMIT`; GlassineOS/shell (the desktop
session and its switch for the first-run setup) · **Interface owned:** the drive image and its entry in a published
PC release (below) · **Decisions:**
[0014](https://docs.glassine.org/decisions/0014-installation-and-provisioning/),
[0015](https://docs.glassine.org/decisions/0015-installer-stack/)

## Context

On a PC, GlassineOS is installed from removable media started on that PC: the installer
runs inside a GlassineOS live session, which also lets a person try GlassineOS before
installing it (decision 0015; installer spec 001, Scenario 5 and FR-017). The installer
drive is that medium: one disk image a person writes to a USB stick or another removable
disk as it is. It holds a PC release, the session that runs it and the installer, so an
install needs no network.

The drive has no settings of its own and nothing to prepare before it starts. The session
asks for the language and the keyboard layout first, on the PC, and hands them to the
installer as its choices; everything else an installation needs to know (a network, the
disk to install on, whether another system is kept) is the installer's to ask, under its
own rules (installer spec 001).

The drive is a developer preview: the installer's PC steps have run in QEMU only, never on
a real PC. The installer refuses such untried steps to people unless a developer asks for
them; the drive is made for developers trying it, so its install asks for them itself and
says so on its first screen.

The session is the real GlassineOS desktop: the release's base, read-only, with every
change kept in memory, started as it is on an installed PC (the same compositor, shell and
Home screen, spec 005) for a temporary live user. The installer's screens open in a window
on top of it (installer spec 006); the person can try the desktop and install from the
same session. The programs only the live session needs (the installer window and what it
draws with) are not part of the release: the drive carries them as a layer of their own,
so an installed PC doesn't.

## User scenarios

### Scenario 1 – Try GlassineOS (P1)

**Given** a PC that starts from UEFI with Secure Boot off, and the drive image written to
a USB stick,
**When** the person starts the PC from the stick (the firmware's boot menu, or the
stick first in the boot order),
**Then** the firmware starts the GlassineOS loader from the stick's removable-media path,
the loader starts the session, and the first console asks for the language and the
keyboard layout (the console takes the layout at once). The GlassineOS desktop then
appears, as on an installed PC, for a temporary live user with no password: no first-run
setup is asked, the desktop is in the chosen language and has the chosen keyboard layout,
and the installer's window is open on top of it. The person can set the window aside and
use the desktop; the desktop lists the installer among its apps, which opens it again.
No disk of the PC is written, and nothing on the drive changes while the session runs.

### Scenario 2 – Install from the window (P1)

**Given** the installer's window in the running session,
**When** the person goes through its screens (what this PC is, what an installation would
keep, back up and replace, the plan) and confirms the plan,
**Then** the installer installs the drive's release from the drive's own release folder
(no network), keeps its installation record and backup on the drive, and shows the
progress and the end in the window. Nothing is written to any disk of the PC before that
confirmation: the screens before it only read. The PC then starts GlassineOS from the disk
it was installed on alone, in the language and with the keyboard layout chosen at the
session's start, and asks its first-run setup (the person's account).

### Scenario 3 – The window goes away during an install (P1)

**Given** an installation that is writing,
**When** the window is closed or ends abnormally,
**Then** the installation goes on to its end, and the window opened again shows where it
is; when the session itself ends (a power cut), the installer's record on the drive is the
way on: the session started again offers to carry on from it.

### Scenario 4 – The drive is never a target (P1)

**Given** the running session,
**When** the installer inspects the PC (in its window, or on a console),
**Then** it names the drive as the disk it runs from, and a plan that would write to the
drive is refused.

### Scenario 5 – Secure Boot on (P2)

**Given** a PC whose firmware enforces Secure Boot,
**When** the person starts it from the drive,
**Then** the firmware doesn't start the drive's loader (it isn't signed), so no GlassineOS
code runs and nothing on the PC changes; the firmware says why in its own words, or goes
on to its next boot entry. Where the drive is offered (its release's notes, a download
page), it says that the drive starts only with Secure Boot off and that it is switched
off in the firmware's set-up.

### Scenario 6 – Find and check the newest drive (P2)

**Given** a web page or a tool that knows only this repository,
**When** it lists the published PC releases,
**Then** the newest one carries the drive image as an asset of its own, whose size and
SHA-256 the release's listing gives (and, for tools, its `release.json`), so the page can
offer it and the download can be checked before it is written to a stick.

### Scenario 7 – A console for developers (P3)

**Given** the running session,
**When** a developer switches to the second console,
**Then** it is logged in with the greeting and the session's commands (`glassine-drive`):
the installer's read-only commands on this PC, the install, and the two questions again.

## Requirements

### The image

- **FR-001**: One command makes the drive from a finished PC release folder (the folder
  `scripts/pc-release` makes, or a published PC release unpacked) and the installer at
  the pinned commit. It never builds or changes the base, and it checks every file of
  the release against `release.json` before it uses it.
- **FR-002**: The result is a raw disk image with a GUID partition table and 512-byte
  sectors, and a `SHA256SUMS` file beside it naming the image. Its partitions, in this
  order:
  1. `glassine-drive-esp`: type EFI system partition, FAT32, 128 MiB, laid out as boot's
     `boot-partition.md` gives a boot partition: the release's loader at the
     removable-media path, the session as the partition's only recovery image, the
     release's default splash, and no loader record (FR-004).
  2. `glassine-drive-data`: type Linux file system, ext4, label `glassine-drive`. It
     holds the release folder byte for byte under `release/<name>/`, the static
     `glassine-install`, the installer's `uefi-pc.toml` and its commit under
     `installer/`, and an empty `records/` for the installer's records and backups, with
     at least 1 GiB free.
- **FR-003**: No partition of the drive carries a name GlassineOS gives its own
  installation (`glassine-boot`, `glassine-system`, `glassine-userdata`), so no tool takes
  the drive for an installation. The disk's, the partitions' and the file systems'
  identities are derived from the release's `release.json`, so drives made from one
  release carry the same identities.

### The session

- **FR-004**: The drive's boot partition has no loader record, so the loader starts the
  recovery image it finds by itself and writes nothing to the drive (loader spec 001
  FR-008, FR-013, FR-019). That recovery image is the session: the release's kernel, and
  an `initrd` of the release's microcode archives, its initramfs, its boot-modules
  archive and the drive's own start archive, last. Its command line is the board's
  `CMDLINE`, `glassine.drive=UUID=<the data file system's UUID>`, the identity keys with
  the nil identity (`glassine.system=PARTUUID=00000000-0000-0000-0000-000000000000`, the
  same for `glassine.userdata=`) and `glassine.img=<id>`: no boot tool in the session
  finds a system partition or a userdata on any disk.
- **FR-005**: The start archive mounts the data partition read-only, the release's pool
  image read-only through a read-only loop device, and makes the root an overlay of the
  release's base with its upper layer in memory; the kernel's modules and firmware come
  from the pool's modules subvolume, as on an installed system. The drive's mounts are
  under `/run/glassine-drive/`. Nothing is written to the drive while the session runs,
  except by the install (FR-008) and the kernel's replay of the data file system's
  journal when an install was cut off. A start that fails says why on the console and stays
  in a shell there.
- **FR-005a**: The root's lowest layers are the release's base and, above it, the live
  layer: a read-only tree on the data partition with the installer window and every
  program and library it needs that the base lacks. It is made at the drive's build from
  the release's own base (so its packages agree with the base's), from a list of packages
  locked to exact versions for x86-64 (`drive/live-lock.x86_64`, refreshed like a stage's
  lock), and it is never part of the release or of the installed system. It costs the
  session no memory beyond what is loaded from it. The drive's build reports its size and
  the drive's total size.
- **FR-006**: In the session none of GlassineOS's boot, deployment, update, hibernation
  or restart services runs: every OpenRC service of the base whose name starts with
  `glassine-` is taken out of the runlevels in the memory layer, except the ones named in
  one list: `glassine-font-cache` and the ones the desktop session needs (the session
  itself). The drive's own service `glassine-drive` is added. The base carries the console
  keymaps of the layouts the installer offers. A service the base adds later stays out
  until the list names it. The base's file system table line that locks a deployment's
  root read-only is left out in the memory layer: the session's root stays writable, its
  changes in memory.
- **FR-006a**: The desktop runs for a temporary live user: an account made in the memory
  layer, with no password, in the groups the desktop needs, whose home is in memory. It
  exists on no disk. The first-run setup doesn't run: the desktop session has a switch for
  it, which the drive's start sets, and the desktop is the same programs as on an
  installed PC. The desktop session starts only after the first console's questions, with
  their answers: the language (as `LANG`) and the keyboard layout (the compositor's
  layout and the on-screen keyboard's).

- **FR-007**: The first console logs in as root by itself and asks first for the language
  and then for the keyboard layout, each from the short list the installer offers
  (installer spec 001 FR-012d; Enter takes the default, English (US) and the US layout);
  the console takes the chosen layout at once. Then the desktop starts (FR-006a). The
  second console is logged in by itself too, with the greeting and the command
  `glassine-drive`: the release, the installer, one line saying that the drive is a
  developer preview untried on real PCs whose install writes to the chosen disk, and the
  subcommands `status`, `inspect` and `plan` (the installer's read-only commands on this
  PC), `install`, and `settings` (the two questions again, or both values given without
  asking), with how a disk is chosen and an example. The options of `inspect`, `plan` and
  `install` go to `glassine-install`.
- **FR-007a**: When the desktop is up, the installer's window opens on top of it, filling
  the display, and shows the installer's screens (installer spec 006). The window is also
  an app of the desktop (it has its own entry in the app list), so it can be opened again
  after it is closed. It takes the session's language and keyboard layout as the
  installer's choices `language` and `keyboard`.

### The install

- **FR-008**: The install, started from the installer's window or by `glassine-drive
  install`, runs `glassine-install install --pc` from the drive's data partition (so the
  installer knows the disk it runs from by its program), with the drive's release folder
  and the installer's `uefi-pc.toml`. For that run only, the data partition is mounted
  read-write, and the installation record (with its inputs and kept files) and the backup
  go to `records/<time>/` on it; afterwards it is read-only again. The window starts the
  run only when the person confirms the plan on its confirm screen, and the installer's
  confirmation is that act (the window gives the core the plan it showed and the text of
  the control; the core refuses a plan other than that one). The run is the session's own
  process, not the window's: closing the window doesn't stop it (Scenario 3). A run cut
  off is carried on from its record (`resume`), offered by the window. `plan` and
  `install` ask the installer for its untried steps (`--developer`) and give it the
  session's language and keyboard as the choices `language` and `keyboard`, unless the
  person's options give them; nothing else is added. What the installer asks, plans,
  refuses and needs confirmed is its own (installer spec 001). A backup larger than the drive's free space is the installer's
  case of a backup that doesn't fit where the person chose.
- **FR-008a**: A PC's base starts with the language and keyboard layout the installer
  wrote to the installed boot partition's settings record (boot `docs/boot-partition.md`,
  "The settings record"): once per system, before the console's keymap is loaded, it
  sets the console keymap of that layout and that language for its shells; the person's
  later changes there are kept. Once both are kept in the system's own configuration on
  its data partition, it removes the record from the boot partition; a removal that
  fails is done at a later start, and a record found after they were applied is
  removed, never applied again. A missing or invalid record, or an id it doesn't know,
  leaves English (US) and the US layout, and never stops a start.
- **FR-009**: The installer refuses the drive as a target and as the place of a backup of
  a disk it writes (installer spec 001, edge cases; its inspection names the disk holding
  the running program). The session adds no way around it.

### Publishing

- **FR-010**: Where a PC release is published (docs/artifacts.md, "Published PC
  releases"), the drive made from that release folder is published with it, after it
  passed the test of FR-011: the image packed with xz, which common image writers read as
  it is, as its own asset `glassine-drive-<base-id>.img.xz` (the release's base id), listed
  in the release's `SHA256SUMS`; the release's notes give its unpacked size and sha256. The published
  `release.json` is the folder's with one more top-level key, `installer_drive`: the
  asset's `file`, `size` and `sha256`, the image's `image_size` and `image_sha256`, and
  `compression` (`xz`). The release folder's own `release.json` doesn't name the drive
  (the drive carries the folder).

### Testing

- **FR-011**: A QEMU test (OVMF, no Secure Boot, a virtual display and input devices)
  starts the drive image as a USB stick with a second, blank NVMe disk. It sees the
  session reach the desktop and the installer's window (named markers the session writes,
  and screenshots of the virtual display, saved as CI artifacts, that are not blank), has
  the installer's screens driven through their controls as a person would, from the start
  screen to the confirmed plan and the end of the install on the blank disk, then starts
  the machine from that disk alone through its new firmware boot entry, sees the first
  start select the first deployment and the next start boot it, and sees the installed
  system reach its first-run setup (a screenshot, not blank). In the session it also checks
  that the installer names the drive as the disk it runs from and refuses a plan onto it,
  and afterwards that the drive's boot partition is byte for byte as made and the record
  is on the data partition. It installs with a language and a keyboard layout that aren't
  the defaults, and checks that the session's desktop has that layout, that the plan names
  both, and that the installed system starts with both (its console keymap and its
  language) while the record is gone from its boot partition. A second run kills the
  window while the install writes, and checks that the install ends complete anyway
  (Scenario 3); a third cuts the session itself and checks that the record carries on to
  a complete install. A hang of the guest times out.
- **FR-012**: The test hooks, for the test only: the kernel command-line word
  `glassine.drive.test=install:<serial>` makes the session, at its start, run the checks
  of FR-011 (the second console's shell, the greeting, the plan) and install from the
  console on the disk with that serial number, answering the installer's confirmation
  itself, print the outcome on the console and power the machine off; the word
  `glassine.drive.test=window:<serial>` makes the session, once the window is up, press
  the window's controls by their names (the installer's own list of screens and their
  controls, in order) up to and including the confirm control, on the disk with that
  serial number, and report each step on the console. With either, the first console
  doesn't ask: the word `glassine.drive.test.settings=<language>,<keyboard>` gives the
  session's language and keyboard (none: the defaults), the plan takes them from the
  session and the install gets them as choices. They act only on a disk whose serial
  number begins with `glassine-ci-` (QEMU's disks in the test). The words are on no drive
  as made: the test writes them into the session's `set.rec` (with its check line), as it
  adds the serial console.

## Contracts

| Contract | Owned / consumed | Version | Spec location |
|---|---|---|---|
| The drive image (partitions, names, contents) | owned | this spec | FR-002 |
| `installer_drive` in a published `release.json` | owned | this spec | FR-010 |
| Boot partition layout, recovery image, kernel set | consumed (`boot`) | the release's `layout_boot_commit` | `docs/boot-partition.md` |
| The loader | consumed (`loader`) | the release's `boot-loader` | loader spec 001 |
| `glassine-install install --pc`, `inspect`, `plan`, `uefi-pc.toml` | consumed (`installer`) | `INSTALLER_COMMIT` | installer spec 001, README |
| The installer window and the screens it shows | consumed (`installer`) | `INSTALLER_COMMIT` | installer spec 006 |
| The desktop session and its first-run setup switch | consumed (`shell`) | the pinned package version | shell README, "Runtime interfaces" |
| The choices `language` and `keyboard` and their ids | consumed (`installer`) | `INSTALLER_COMMIT` | installer spec 001 FR-012d, `uefi-pc.toml` |
| The settings record on an installed boot partition | consumed (`boot`) | `format=1` | boot `docs/boot-partition.md`, "The settings record" |

## Device scope and risk

PCs only, x86-64, UEFI with Secure Boot off. Tested in QEMU with OVMF only, never on a
real PC. The session writes to a disk of the PC only through `glassine-install install`,
after the installer's confirmation. The drive's loader record is never written; a
firmware that refuses to start the loader leaves the PC as it was.

## Out of scope

- The installer window on other systems (the Windows wrapper is undecided, decision 0015).
- Settings or answers on the drive made before it starts; unattended installs.
- Growing the data partition to the size of the stick.
- Downloading a newer release in the session; arm64 PCs.

## Success criteria

- **SC-001**: A drive made from a PC release passes the test of FR-011 before it is
  published.
- **SC-002**: A drive made twice from the same release carries the same identities
  (FR-003).
- **SC-003**: The live session reaches the desktop and the installer's window in the
  QEMU test, with screenshots that are not blank, and the whole install from the window
  passes the test of FR-011 before a drive is published.
- **SC-004**: The size of the live layer, and the drive's size with and without it, is
  reported with each build (FR-005a); the installed system carries none of it.
