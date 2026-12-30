# The recovery

The GlassineOS recovery (GlassineOS/boot `specs/008-recovery`) runs from RAM when
GlassineOS doesn't start, or when someone asks for it. It repairs the system with
`glassine-deploy`, the tool the running system uses: start another deployment, roll back,
reset, delete a deployment, and collect what went wrong.

The recovery is the [RAM environment](ramenv.md) plus deployments, resets, diagnostics and a
console. Spec 008 says "the RAM environment is the recovery without its screen, deployments
and resets". So it is built here from the same sources:

- the same device tree and packer, with its own kernel ([below](#the-kernel));
- the same daemon, `glassine-ramread`, compiled with `-DGLASSINE_RECOVERY`;
- the same init;
- the same device config.

Status: built and tested in QEMU (below). First started on a Note Air on 2026-12-29, from
its own partition: picked in the loader's start menu, then restarted into the other
system's recovery (TWRP). No reset, rollback or other operation has been used on a device.

A 32-bit e-reader without UEFI has its own build of it
([below](#a-device-without-uefi-the-imx6sl)); everything else on this page is the arm64
recovery unless it says otherwise.

A person reaches the recovery on its screen (e-ink, touch and the power key; FR-006,
[below](#the-screen)) or through the text menu on the USB serial function; a computer
reaches it over the vendor interface. The tests run the screen in
QEMU, without a panel.

    docker buildx build --platform linux/arm64 --target recovery-export \
        --build-arg DEVICE=onyx-noteair -o type=local,dest=out .

```
alpine → recovery (+ boot-src at BOOT_COMMIT) ──────────────┐
recovery-kernel-export + dtb-export + boot-src ──────────────┴→ recovery-boot → recovery-export
                                                                 recovery/<id>.img, <id>.manifest
```

| Part | What it is |
|---|---|
| `ramenv/glassine-ramread.c` with `-DGLASSINE_RECOVERY` | the core: protocol version 3, the local socket, the deploy partitions' write window |
| `ramenv/init` | the RAM environment's init; with `/etc/glassine/recovery.version` it also does the recovery's part (below) |
| `ramenv/recovery/status`, `describe`, `deploy`, `diag`, `uncount` | the tools the core runs (busybox `sh`): glassine-deploy's state, what an action does, the action, the diagnostics, the loader's start count |
| `ramenv/recovery/menu`, `glassine-rcall.c` | the console: a text menu, and its client of the core |
| `ramenv/recovery/screen/` | the screen: `glassine-rscreen.c` (its client), `font-gen.c` (its type, at build time), `start` (waveform, programs) |
| `ramenv/build.sh --recovery BOOT COMMIT` | the initramfs: the RAM environment's, plus the above, plus glassine-deploy |
| `stages/kernel-sdm660recovery/` | its kernel's configuration ([below](#the-kernel)) |
| `scripts/ramenv-bootimg.sh` (`ROLE=recovery`) | the boot image, packed like the RAM environment's, into `recovery/` |
| `stages/recovery/packages`, `lock` | the locked build tools and the binaries copied in (e2fsprogs, btrfs-progs) |

`glassine-deploy` and its libraries come from GlassineOS/boot at `BOOT_COMMIT`. That is the
pin the boot initramfs uses, so the recovery never runs a glassine-deploy other than the
one the system's boot was built with. The image holds:

- `/sbin/glassine-deploy`;
- `/usr/lib/glassine-boot/glassine-{state,root,accounts,bootpart}.sh`;
- e2fsck, debugfs, dumpe2fs and btrfs, with their libraries and musl's loader.

`/etc/glassine/recovery.version` names the boot commit, the device and a build hash.

The manifest adds `role=recovery`, `boot_commit=` and `protocol=3`. The image has to fit
the same limits as the RAM environment's: `RAMENV_IMAGE_MAX` and `RAMENV_RECOVERY_SIZE`.
On the Note Air the initramfs is about 3.4 MB with the screen (2.8 MB without), against
0.7 MB for the RAM environment's; the boot image stays well inside the 64 MiB `recovery`
partition.

## The kernel

The recovery has its own kernel (GlassineOS/boot spec 008, FR-014), from the system
kernel's source at the same commit (`LINUX_SDM660`), with everything built in: it loads
no modules, its image carries none, and it carries no firmware.

    docker buildx build --platform linux/arm64 --target recovery-kernel-export -o type=local,dest=out .
    scripts/kernel-check --stage kernel-sdm660recovery --partial out
    scripts/kernel-repro.sh --recovery repro     # two builds, the second from scratch: same bytes

Its configuration is the system kernel's with nothing as a module
(`stages/kernel-sdm660recovery/`):

1. the system kernel's defconfig and fragments (`kernel`: the same as
   `stages/kernel-sdm660/kernel`);
2. every option they make a module is left out (`modules=no`: `scripts/kernel.sh` turns
   each `=m` off before anything else is merged; with `CONFIG_MODULES` off, kconfig would
   build each one in);
3. `build.config`: modules off, what the recovery needs built in by name, and what it
   leaves out though the system kernel builds it in.

Built in, and checked by name (`build.config`; the build fails if one is missing, and
`scripts/kernel-check` checks them again in the configuration the kernel carries): the
eMMC (sdhci-msm), ext4, btrfs with crc32c, vfat, device mapper with dm-crypt (xts, the
AES instructions, and the crypto API's user interface for cryptsetup's keyslots), the USB
controller (dwc3 with its qcom glue and the QUSB2 PHY) with the configfs gadget,
FunctionFS and ACM, the display controller with DSI, the panel's link, udmabuf and the
system dma-buf heap (glassine-epdd), the frontlight (lm3630a), the touchscreen (cyttsp5,
with crc-itu-t), the power key (pm8941-pwrkey), evdev, the fuel gauge and charger (the
panel's temperature is the battery's), the qcom watchdog and ramoops. The shared-GPIO
proxy too: a module in the system kernel by its default, built in so the users of a
shared line don't wait for it. Of the system kernel's modules, only those are built in;
the build log lists what is built in beyond the system kernel (those, and what they
select).

Left out, with the system kernel's modules: WiFi, Bluetooth, the modem, the audio DSP and
sound, the cameras and video, every remote processor, and so everything that needs vendor
firmware; also the pen's digitizer (HID over I2C; the screen takes the finger), the
PMIC's ADC and temperature alarms, the hardware RNG and the RPM statistics. Of the board's
enabled device-tree nodes, those are the only ones the system kernel has a driver for and
this one doesn't (the charger's current and voltage readings come from the RRADC, which
is built in). Also left out though the system kernel builds them in: debug information,
hibernation (the recovery never resumes or writes an image of the system), the
firmware helper (a file the recovery doesn't carry fails at once), XFS, F2FS, SquashFS,
exFAT, MD, NBD, binder and netfilter.

The device tree is the system's (`dtb-export`), unchanged. Its GPU node stays: the GPU's
driver asks for its microcode at the display's first open, gets no file, and the display
goes on without it (glassine-epdd draws on the CPU).

Its export is `modules/<release>/` (`Image.gz`, `modules.builtin`,
`modules.builtin.modinfo`, an empty `firmware/` and `kernel.manifest`), with the release
`<KERNELVERSION>-sdm660recovery.<cfg6>-g<commit12>`. The device's
`RECOVERY_KERNEL` (`sdm660recovery`) names its flavor, and the boot image stage refuses a
kernel of another flavor or one with modules. It is not in the registry: only the
recovery's boot image reads it. The `kernel` workflow builds and checks it, and on `main`
builds it again from scratch and compares.

On the Note Air, `Image.gz` is about 10.8 MB and the recovery image about 14.3 MB, of the
64 MiB `recovery` partition.

The RAM environment keeps the system kernel: it is what the installer has run against,
and it needs nothing the system kernel lacks. A release whose `recovery` role is this
image ([below](#one-image-for-install-and-recovery)) starts the recovery's kernel during
an install too.

## One image for install and recovery

The recovery serves the installer's `ram-environment` role unchanged:

- the USB interface is the same (vendor class `ff/47/52`, interface 0, the same
  descriptors);
- versions 1 and 2 of the protocol are answered byte for byte as the RAM environment
  answers them. The unit test `unit.c` passes against both builds, and the QEMU usb run
  replays the RAM environment's whole read and write plan against the recovery.

Two things differ:

- the recovery adds a USB serial function as interface 1 and up (`RECOVERY_USB_SERIAL`);
- its product string is "GlassineOS recovery".

The installer finds the interface by its class, not by its number or name, so neither
change matters to it.

The installer's install writes `abl`, then `recovery`, then starts `recovery` to make the
partition table and write the system. Its `recovery` image can be this image. Its last step,
write-recovery, then has nothing left to write: the recovery is already in place, and is
what an installation is complete with (spec 008, Summary). The installer's
`ram-environment` role and its `recovery` role can become one artifact.
`scripts/pool-image --recovery DIR` takes `recovery-export`'s `DIR/recovery/` as the
release's `recovery` role. Using the same image as `ram-environment` too is the
installer's and the release's change; it isn't made here.

## The recovery's start

`ramenv/init` does what the RAM environment's init does. When the image holds
`/etc/glassine/recovery.version`, it also:

1. finds the partitions named by `RECOVERY_SYSTEM_LABEL` and `RECOVERY_USERDATA_LABEL`.
   There is no udev, so it reads `PARTNAME=` in `/sys/class/block/*/uevent`. It waits up
   to `RAMENV_DISK_WAIT` for a disk to appear, then 5 s more for the labels. A disk
   without them (the stock table, during an install) doesn't hold the start up: the
   recovery serves without `--deploy-part`, STATUS says there is no deployment, and a
   DEPLOY is refused by the tools before any partition is made writable;
2. writes `/etc/glassine/deploy.conf` for glassine-deploy. It names the devices
   themselves (`SYSTEM_DEV=/dev/mmcblk0p50`), `USERDATA_PREFIX` and the mount points under
   `/run/glassine`;
3. starts the daemon with:
   - `--tools /lib/glassine-recovery`;
   - `--socket /run/glassine-recovery.sock`;
   - `--deploy-part` for each partition it found;
   - `--idle` and `--connect-wait` set to `RECOVERY_IDLE`;
   - `--tool-limit RECOVERY_TOOL_LIMIT`;
4. with `RECOVERY_USB_SERIAL=yes`, links an `acm` function into the gadget after the
   vendor function, which stays interface 0 because its Microsoft OS descriptor names
   interface 0;
5. runs the menu on each terminal in `RECOVERY_TTYS` (`ttyGS0`, `console` for
   `/dev/console`, ...), and starts it again when it ends.

Device config keys, in `ramenv/targets/<device>.conf` next to the `RAMENV_*` keys:

| Key | Meaning |
|---|---|
| `RECOVERY_SYSTEM_LABEL`, `RECOVERY_USERDATA_LABEL` | the GPT names of the system partition and userdata (the Note Air: `system_b`, `userdata`, as in boot's `deploy.conf`) |
| `RECOVERY_RECORD_LABEL` | the GPT name of the partition with the loader record in its raw form (the Note Air: `glassine-boot`), or its `PARTUUID=`; empty: no start count is written |
| `RECOVERY_RECORD_OFFSET` | bytes into that partition where a FAT area with the record starts (the Reader: `2097152`); empty: the raw form |
| `RECOVERY_USERDATA_PREFIX` | glassine-deploy's `USERDATA_PREFIX` (`media/glassine`) |
| `RECOVERY_IDLE` | seconds with no request from any client before the normal start (600) |
| `RECOVERY_TOOL_LIMIT` | seconds a glassine-deploy run may take (900) |
| `RECOVERY_LABEL`, `RECOVERY_SIZE` | the GPT name and the bytes of this recovery's own partition (the Note Air: `glassine-recovery`). The boot image stage refuses an image above it |
| `RECOVERY_OTHER_NAME`, `RECOVERY_OTHER_LABEL`, `RECOVERY_OTHER_REASON` | the other system whose recovery this one can hand over to: its name as shown, its recovery's partition, the reboot reason that starts it (the Note Air: `Android`, `recovery`, `recovery`). [Below](#the-other-systems-recovery) |
| `RECOVERY_USB_SERIAL` | `yes`: the menu's USB serial function |
| `RECOVERY_TTYS` | the terminals the menu runs on (the Note Air: `ttyGS0`; it has no other text console) |

How the recovery is started (FR-002) is the RAM environment's way. On the Note Air that
is `fastboot oem reboot-recovery`, a one-shot reboot reason. Two other ways in aren't
built:

- a start from the running system (`reboot recovery`);
- the fallback when the boot's tries run out.

Both belong to the boot loader and the board (see "Left for later").

## Protocol version 3

Version 3 is version 2 plus three operations. The request and response formats are the
RAM environment's ([ramenv.md](ramenv.md#protocol-a-vendor-bulk-interface-not-mass-storage)).
The response carries the request's version.

| Op | Name | Host sends after the request | Payload |
|---|---|---|---|
| 1–3, 5–7 | as in version 2 | | LIST's first line is `glassine-ramread 3` |
| 4 | REBOOT | nothing | as in version 2, and target 2: the other system's recovery ([below](#the-other-systems-recovery)); status 1 when there is none |
| 8 | STATUS | nothing | text (below) |
| 9 | DEPLOY | `length` bytes of text (≤ 4096): the request (below) | text: `exit N`, then glassine-deploy's output; or, with status 9, `confirm TOKEN` and what the action does |
| 10 | DIAG | nothing | the diagnostics file (a gzip'ed tar, ≤ 16 MiB), its sha256 in the header |

New statuses:

- 9: the operation needs a confirmation;
- 10: the tool failed. The payload is `exit N` and its output.

Every other status means what it means in version 2.

- 1 is a DEPLOY text that doesn't parse, or an action this glassine-deploy doesn't
  offer (the payload starts `not offered: `).
- 8 is a DEPLOY once ARM was taken in this start, or an ARM once a DEPLOY ran.

Requests of versions 1 and 2 never see operations 8–10: they are unknown operations
there. A version-4 request is refused with status 1, answered as version 1.

**STATUS** payload, one item per line:

```
glassine-recovery 3
connection computer|local
[writes armed]
[deploy partitions held: restart]
recovery boot=<boot commit> device=<device> build=<hash16>
kernel <uname -r>
machine <device tree model>
compatible <first compatible>
serial <device tree serial-number, or unknown>
emmc-cid <the eMMC's CID, or none>
system <SYSTEM_DEV>
userdata <USERDATA_DEV>
[other-recovery <the other system's name>]
actions select rollback reset reset-full [remove]
status-exit N
<glassine-deploy status --porcelain>
list-exit N
<glassine-deploy list --porcelain>
```

The porcelain is glassine-deploy's own (format 1, GlassineOS/boot `docs/deployments.md`).
The recovery adds no second format. `actions` lists what this glassine-deploy offers: its
usage names the verb.

**DEPLOY** text. Lines are `KEY VALUE`, with one space between key and value. Each key
appears at most once, in any order.

| Key | Value |
|---|---|
| `action` | `select`, `rollback`, `reset`, `reset-full`, `remove`, `pin` |
| `id` | the deployment (`select`, `remove`, `pin` only): `[A-Za-z0-9._-]+`, not starting with a dot or a dash |
| `discard-hibernation` | `yes`: discard a hibernated session on userdata, which glassine-deploy otherwise refuses with exit 4 |
| `confirm` | the token |

The token is the action, then the id, then `discard-hibernation` when that is asked, then
the first 8 hex digits of the sha256 of what `describe` said, one space apart:
`select 20261101-120000 3fa01c2e`, `reset-full 9b0e51d7`, `rollback discard-hibernation
1db382ab`. The hash ties the confirmation to the state the person was shown. If the
state changed in between (another client selected a deployment, say), describe says
something else, the token is another, and the request gets status 9 again with the new
text.

The core runs `describe` (read-only) for every DEPLOY. Both tools get their arguments by
position, `ACTION ID|- yes|no` (`-` for no id, `yes` to discard the hibernation), so an
id can't be taken for a flag. It answers like this:

- an action describe says isn't offered: status 1;
- a describe that fails (no such deployment, no previous one): status 10;
- no token, or a token that isn't exactly the one expected: status 9. The payload is
  `confirm TOKEN` followed by what the action does: what starts next, what is deleted,
  what stays.

Every client shows that text and asks for that token before it resends the request with
`confirm`. That covers FR-012 for USB and the console alike.

With the token, `deploy` runs glassine-deploy's own verb with `--yes`:

| Action | glassine-deploy |
|---|---|
| `select ID` | `select ID --yes` |
| `rollback` | `rollback --yes` |
| `reset` | `reset --now --yes` |
| `reset-full` | `reset --full --now --yes` |
| `remove ID` | `remove ID --yes` (it refuses the current, the previous and the candidate) |
| `pin ID` | none: glassine-deploy has no pin verb, so it is never offered |

`--discard-hibernation` is added with `discard-hibernation yes`. The answer is status 0 for
exit 0, and status 10 otherwise. glassine-deploy's exit codes (3 format, 4 hibernated,
5 space, 6 busy, 8 kernel candidate) are in the payload's first line.

**DIAG** returns one gzip'ed tar. The tool writes it into the recovery's RAM, and the core
answers with it and its sha256. Its contents:

| File | What it is |
|---|---|
| `identity.txt` | STATUS's text |
| `dmesg.txt` | this start's kernel log |
| `pstore/` | the kernel's crash log of the last start (ramoops), from pstore mounted read-only |
| `logs/<id>/` | `/var/log` of the current, candidate, failed and previous deployments, from their switch layers on userdata, read with `debugfs` (no mount) |
| `system.txt` | the command line, the partitions with their names, the kernel's read-only flag of every block device, the mounts |
| `cut.txt` | the files cut to their last 1 MiB, if any |
| `SHA256SUMS` | the sha256 of every file above |

**Pinned bytes.** `unit-recovery.c` pins two requests and one response header, for the
installer's client to pin the same way:

- the version 3 STATUS request, tag 5: `47525251 0300 0800 05000000 00000000 0000000000000000 0000000000000000`;
- its response header, for 42 bytes of text with status 0: `47525253 0300 0800 05000000 0000 0000 2a00000000000000 0000000000000000` followed by 32 zero bytes;
- the DEPLOY request, tag 7, 42 bytes of text: `47525251 0300 0900 07000000 00000000 0000000000000000 2a00000000000000`.

## Clients: the core holds every operation

All three clients send the core the same requests:

- the computer over USB, the vendor interface, protocol version 3;
- the console;
- the screen.

The console is `menu`, a busybox `sh` script that sends each request through
`glassine-rcall` on the local socket. `glassine-rcall` is built from the daemon's source.
So the menu offers exactly the core's operations: STATUS, DEPLOY with the confirmation
the core names, DIAG and REBOOT (FR-004). It asks nothing of the core before the first key,
so a terminal nobody uses doesn't hold the recovery back from its idle restart.
Its `k` prints this start's kernel log, for when the diagnostics can't be read over USB.

The local socket serves versions 1–3 with one exception: ARM, WRITE and DISARM are refused
there with status 2. Their bytes are read and dropped. Writes to disks are USB's only
(FR-011).

The daemon serves one request at a time, whichever connection it came on. Each connection
has its own thread, and one lock covers each request.

## The screen

The third client (FR-006), for a person at the device: `glassine-rscreen`, a static C
program that draws its pages itself and sends each request to the core on the local
socket, as the menu does through `glassine-rcall` (it is built from the daemon's source
too). It offers exactly the menu's operations with the menu's confirmations (FR-004):

| Page | What it does |
|---|---|
| home | the device's identity (machine, the recovery's boot commit and build), the deployment state (starts next, then, last good, failed), or glassine-deploy's own line when there is no deployment |
| deployments | each deployment with its state (LAST GOOD and FAILED filled, STARTS NEXT, PREVIOUS, KEPT), roll back to the previous one, paged when they don't fit |
| deployment | its state, base, date and size; start it next; delete it (when the core offers `remove`) |
| reset | reset system and full reset |
| confirm | the core's text, whole, under WHAT THIS DOES; Cancel first (and focused), then the button that names the action ("Start ID", "Roll back", "Reset system", "Full reset", "Delete ID"). A text that doesn't fit offers Cancel only |
| hibernated | when glassine-deploy says userdata holds a hibernated session (exit 4): discard it and go on (the core describes it again, with its own confirmation) or cancel |
| working, done, failed, refused, cancelled | the operation's result in glassine-deploy's words |
| diagnostics | collected by the core (DIAG), its sha256 checked, the files listed; the person is told the file is in the recovery's memory and that a computer reads it over USB with the GlassineOS installer |
| restart | the normal start, the boot loader, or the other system's recovery where there is one, confirmed; REBOOT |
| idle, restarting | before the core's idle restart: when, and that touching the screen or the power key keeps it up |
| no core | the core doesn't answer; try again |

The core decides. The client never makes a confirmation: on status 9 it shows the text of
that answer and sends back the token from its first line, unchanged, only when the
person chose the confirm button on that page. A tap or a power key press that started
before a page took input (0.3 s after its frame) counts for nothing, so input can't
carry from one page into the next and a confirmation can't be skipped.

Input:

- touch: a tap chooses the button it began and ended on;
- the power key alone: a short press moves to the next button, a hold of 0.8 s chooses
  it (the focused button has a second ring);
- the Home key, on a device that has one: a press chooses the focused button (every
  confirmation starts on Cancel).

When the panel program isn't up yet, or ended, the page is sent again as soon as it
answers.

The e-ink rules: black on white, IBM Plex (the GlassineOS shell's type, rasterized at build
time by `font-gen` into the program, 16 grey levels: 64 px titles, 40 px text, 32 px
notes, 28 px mono labels; Latin-1 and the marks the texts use), no animation. Every text
wraps to the content width; a word longer than a line breaks anywhere. Each page is one whole frame; moving the focus sends only the two
buttons' rectangles. Whether the panel daemon refreshes in full or in part follows from
the area (glassine-epdd does a full GC16 refresh when a frame changes more than half the
panel); the protocol has no flag to ask for a full refresh.

Idle: the core restarts the device `RECOVERY_IDLE` seconds after the last request, from
any client. The screen sends no request on a timer: it keeps the time of its own last
answer, shows the idle page a minute before the end (a third of the idle time when that
is shorter), and the restarting page at the end. Input there sends one LIST, which keeps
the recovery up, and brings the page back. When another client kept the core busy, the
screen brings its page back 30 s after its estimate passed.

The panel: the screen uses glassine-epdd, the system's panel daemon, from the
`glassine-epdd` package, with the device package's adapter `/etc/glassine/epd.conf`
(`RECOVERY_SCREEN_ADAPTER`, fetched at build time; its version and the file's sha256 go
into the manifest). It hands the daemon one memfd frame buffer (BUF), sends FRAME and
waits for DONE (5 s); when the daemon ends it connects again and sends the whole page.
The adapter names the panel's geometry and rotation (the touch coordinates are turned
back by it) and the touchscreen's evdev name.

The waveform: the panel needs the device's own waveform file. It is not in the image
(FR-014: no vendor firmware in the image). The start script reads it from the device data
seed on the partition `RECOVERY_DEVICE_LABEL` (`vendor_b` on the Note Air; GlassineOS/boot
`docs/kernel-artifacts.md`, "Device data") with debugfs, nothing mounted (FR-001): one
partition by that name, no journal waiting for a replay, `glassine/manifest` in format 1,
the file's sha256 as the manifest names it, and the shape of a waveform (its length at
offset 4). It goes into RAM at the adapter's path under `/run/glassine/device/`. The waveform is the only file of the device's the recovery reads for the screen; it is
allowed under FR-014 because it is read at run time, read-only, into memory, and never
part of the image. Without the seed (a stock partition table, while installing) or a
matching waveform there is no screen; the core, USB and the console go on.

`ramenv/init` starts `/lib/glassine-recovery/screen` once the core serves, when the
device's config sets `RECOVERY_SCREEN=epd`. It reads the waveform and runs glassine-epdd
and glassine-rscreen, each again when it ends. The panel's link, the touchscreen and the
power key are built into the kernel.

The device config:

| Key | Note Air |
|---|---|
| `RECOVERY_SCREEN` | `epd` |
| `RECOVERY_SCREEN_ADAPTER` | `device-onyx-noteair` (the package with `etc/glassine/epd.conf`) |
| `RECOVERY_DEVICE_LABEL` | `vendor_b` (checked against the board's `DEVICE_PART`) |

No board in GlassineOS/ui covers the recovery yet. The pages follow the shell's white
e-ink voice (Plex, ink on white, outlined cards, mono labels, pill tags); each needs a
board.

## Read-only, and the deploy partitions' window

Everything [the RAM environment guarantees](ramenv.md#read-only-until-armed) holds:

- every disk and partition is read-only in the kernel from the start;
- nothing is mounted from the disks;
- writes happen only in armed ranges, and never on a boot area.

The recovery adds one window, for a confirmed DEPLOY and, on another partition, for
[the start count](#the-start-count). The partitions given with
`--deploy-part` are the system partition and userdata. While `deploy` runs:

- each of them gets `BLKROSET 0`. Its disk gets `force_ro 0` and `BLKROSET 0` on the
  whole-disk device too, because the kernel counts every partition of a read-only disk
  as read-only (`get_disk_ro`). Nothing in the recovery opens a whole-disk device for
  writing;
- every other partition keeps its own read-only flag, and every other disk stays
  read-only. This is checked before the tool runs.

The writes that happen go through the file systems glassine-deploy mounts itself:

- `select`, `rollback`: the state on the system partition;
- `reset`, `remove`: userdata too.

The window's real exposure is the whole disk that holds those partitions, not just them:
its whole-disk flags are off while the tool runs, so a writer that opened the whole-disk
device then could write anywhere on it. Nothing in the recovery does, and the tools are
the recovery's own.

The flags alone don't end the window. The kernel checks them when a device is opened or
mounted, so a file system still mounted rw would keep writing after them. So the close,
when the tool ends or is stopped, goes in this order:

1. nothing of the tool is left. It runs as the first process of its own PID namespace,
   so when it ends the kernel kills every process it started, also backgrounded,
   daemonised and `setsid` ones, before its end is reported. Without PID namespaces it
   runs in its own process group, which is killed and waited for. That covers fewer
   cases: a `setsid` child escapes the group.
2. every mount made since the window opened (file systems, overlays, binds, wherever
   they are) and every mount of a deploy partition is unmounted, the newest first. A
   lazy unmount (`MNT_DETACH`) is never used: it would hide a file system that is still
   alive.
3. each deploy partition and its disk are proven free: an exclusive open (`O_EXCL`)
   must succeed. It fails while anything holds them (a mounted file system in any mount
   namespace, detached or not, a swap area, a device mapper target).
4. on every served disk, whatever happened above: `BLKROSET 1` on the whole-disk device
   and on every partition, and `force_ro 1`. Each disk's cache is dropped, so READ and
   HASH see what the file systems wrote. Every disk and partition is checked read-only
   again, and the check is logged.

Edges, each failing safe:

- a process of the namespace stuck in the kernel (D state) keeps PID 1's exit from
  completing. The tool then runs into its limit, and the watchdog stops being petted,
  which resets the device;
- mounts are told apart by their mount id. If the tool unmounts one of the baseline
  mounts and the kernel gives its id to a new mount, that mount is taken for a baseline
  one and stays. If it is on a deploy partition, it is unmounted anyway, by device. If
  it holds one some other way (an overlay), the exclusive open in step 3 fails, and the
  close counts as held;
- the baseline keeps at most 512 mounts (the recovery has about a dozen). Mounts past
  that would count as the tool's and be unmounted too. One that can't be unmounted
  makes the close count as held.

If step 2, 3 or 4 fails, the answer says so (status 5 for a tool that exited 0, with a
warning). STATUS says `deploy partitions held: restart`, and DEPLOY and ARM are refused
until a restart.

STATUS, `describe` and DIAG open no window: glassine-deploy reads the system partition
through its own `ro,rescue=nologreplay` mount, and userdata with `debugfs`.

DEPLOY is refused (status 8) once ARM was taken in this start, armed or disarmed: after
an install's writes the partition table may have changed, and the deploy partitions found
at the start may not be what is on the disk now. A restart finds them again. The other
way round, ARM is refused (status 8) once a DEPLOY opened the window in this start,
however that window closed: raw writes and file systems the tool used never meet in one
start. Requests are serialized, so the two kinds of writes never overlap.

The deploy partitions are the partitions with those names on a served disk
(`RAMENV_DISKS`). When two partitions share a name, neither is used. Each must be a
partition of a served disk, not of a boot area, or the window doesn't open.

## The start count

The loader counts the starts that were not marked healthy (`unmarked` in its record;
GlassineOS/boot `docs/boot-partition.md`). At its limit it starts this recovery instead of
the system, whatever is picked in its start menu. So a restart from here puts the count
back to 0 first (boot's spec 010, FR-014), or it would come back here every time.

- It happens right before every restart the recovery makes: the idle one, and one a person
  or a computer asked for, whatever its target.
- The write window (above) is opened for the partition named by `RECOVERY_RECORD_LABEL`
  only, with the same checks and the same close. `ramenv/recovery/uncount` writes
  `unmarked=0` with the boot library's own record write: the slot not in use, read back.
  Every other key stays.
- With `RECOVERY_RECORD_OFFSET` the record is in the FAT area that many bytes into that
  partition (the i.MX6SL Reader). `uncount` mounts it for the write and unmounts it before
  the window closes. When the loader of the second boot partition started this recovery
  (`glassine.boot=PARTUUID=` on the command line), the count is put back there; an identity
  on another disk is ignored.
- A PC's boot partition, a whole FAT partition, is not covered.
- It is left out, and logged, when ranges were armed in this start (the partition table may
  have changed), when an earlier window is still held, or when the idle restart cuts off a
  request that never ended. The restart comes in every case, also when the write fails.
- `uncount` may take 20 s. On the idle restart nothing pets the watchdog meanwhile, so one
  that hangs ends in the watchdog's reset.
- A requested restart (USB, menu or screen) stops the petting as well: one that hangs in the
  kernel ends in the watchdog's reset.

## Idle, watchdog, limits

These are the RAM environment's rules, with these additions:

- **Idle.** With no request from any client for `RECOVERY_IDLE` (600 s), the recovery
  reboots into the normal start. The boot then picks as always: the candidate if it has
  tries, else current (FR-013, SC-004). Nothing but [the start count](#the-start-count) is
  changed on the way. The idle time
  starts again when a tool ends, and the idle reboot doesn't cut into a request that is
  running (it takes the request lock). A request that waits for its client instead
  holds that lock: a payload that stops coming (a USB host paused mid-WRITE, a hung
  local client), or an answer nobody reads. So past twice the idle time, with no tool
  or disk operation running, the recovery reboots anyway. Nothing is written from a
  payload that didn't arrive whole, and the reboot ends any armed range. The RAM
  environment's build has no request lock and is unchanged.
- **The tool limit.** A tool runs in its own PID namespace, with phase "tool": the
  watchdog keeps being petted, and the idle time doesn't count.
  - The tool ends when its first process has ended and its output is closed. Past
    `RECOVERY_TOOL_LIMIT` (900 s from its start, whatever it does with its output) it
    gets SIGTERM, then SIGKILL 20 s later.
  - A tool that still hasn't ended 30 s after that is stuck in the kernel. So is a tool
    whose processes can't all be killed. The petting stops, and the hardware resets the
    device.
- **The local socket.** An ARM, WRITE or DISARM there with a payload above 16 MiB ends
  that connection; a smaller one is read and dropped.
- **The write window** (`BLKROSET`, `force_ro`, unmount) runs under the disk phase and its
  120 s operation limit, like ARM.

## Tests

    scripts/test-recovery.sh                 # unit, the stage build, the screen, the QEMU runs
    scripts/test-recovery.sh --unit-only
    UPDATE=1 scripts/test-recovery.sh        # the screen's pages written over its goldens

- `ramenv/test/unit.c`, compiled for the recovery, passes unchanged. That covers
  versions 1 and 2, including the pinned bytes, all 65536 operation codes under each
  version, and every ARM and WRITE refusal. `scripts/test-ramenv.sh` still builds it
  without the flag.
- `ramenv/test/unit-recovery.c` checks version 3 with stand-in tools:
  - the pinned bytes;
  - LIST;
  - operations 8–10 refused under versions 1 and 2;
  - STATUS;
  - every refusal of a DEPLOY text (too long, NUL, no action, unknown action, missing,
    extra or bad id, an id starting with a dash, unknown or repeated key), each running
    no tool;
  - status 9 without or with a wrong token (also another id's, another action's, and a
    token missing `discard-hibernation`), with the token (its hash computed in the
    test) and describe's text;
  - a token from before the state changed (describe now says something else): status
    9 and a new token;
  - an id named `discard-hibernation` reaching describe as the id;
  - pin not offered;
  - each confirmed action reaching `deploy` with exactly its positional arguments, once;
  - a failing tool (status 10, its exit code);
  - nothing of a tool outlives it: a background child and a `setsid` child stop
    writing when the answer comes; a child that holds the output doesn't hold a
    finished tool's answer; a tool that closes its output and goes on is stopped at the
    limit; output above 256 KiB is cut, the rest intact;
  - ARM refused after a DEPLOY; DEPLOY refused after a window that didn't close, and
    STATUS saying so;
  - DEPLOY refused while armed and after DISARM (an unconfirmed one still says what it
    does);
  - DIAG and its sha256;
  - on the local connection: ARM, WRITE (versions 2 and 3) and DISARM refused and kept in
    step, a 1 TiB WRITE ending the connection, while STATUS, DEPLOY, READ and REBOOT
    work;
  - a bad request under version 2 answered with the RAM environment's text;
  - a WRITE whose payload stalls after 100 bytes, with ranges armed: the idle reboot
    comes after twice the idle time, and nothing was written;
  - a tool stopped at the limit.

  The tools run in a PID namespace there too when the host allows unprivileged user
  namespaces. Without them the `setsid` check is skipped, and the test says so.
- QEMU (`ramenv/test/qemu-recovery.sh`, arm64 virt, the RAM environment test's Debian
  kernel). A pool disk is made without privileges: a GPT with `system_b`
  (btrfs from `mkfs.btrfs --rootdir`, `bases/base1` a read-only subvolume, `state/` naming
  A current and B previous) and `userdata` (ext4 from `mke2fs -d`, deployments A, B and C,
  with a log in A). It is driven by the real glassine-deploy at the pinned boot commit.
  - `usb`: the install case, without the pool (no `system_b`, no `userdata`); the
    composite gadget on `dummy_hcd`.
    - The recovery says there are no such partitions and serves at once.
    - The vendor interface is interface 0.
    - The menu answers over the host's `/dev/ttyACM0` and lists no deployment.
    - A confirmed rollback through `glassine-rcall` is refused (status 10).
    - `client-usb` runs the RAM environment test's whole plan: every disk read whole and
      compared, then the version 2 writes, including a new partition table. The images
      must be the originals plus exactly those bytes.
  - `deploy`: the pool on QEMU's emulated eMMC (`mmcblk0`, with two boot areas), so the
    write window goes through the eMMC's `force_ro` too; version 3 over virtio-serial.
    - STATUS: A current, B previous, C kept, base present.
    - select C: status 9 without the confirmation and with another id's token, then
      done, and STATUS shows C as the candidate with 2 tries.
    - rollback: B is the candidate. select A: no candidate.
    - pin: not offered. select of a missing deployment: status 10.
    - DIAG: sha256, SHA256SUMS, A's log read from userdata, and every disk and partition
      read-only in the kernel after the operations.
    - HASH before and after: vda, vdb and the boot areas unchanged, and the pool disk
      unchanged outside its system partition.
    - remove: A (current) refused by the tool (status 10); C: status 9 without the
      confirmation, then done, and the list holds A and B.
    - The idle restart.
  - `window`: the pool as a virtio disk, with stand-in `describe` and `deploy` tools
    and a 5 s tool limit, against the real daemon and kernel. Each stand-in mounts
    `system_b` or userdata and writes and syncs on: one ignores SIGTERM, one leaves a
    writer in the background and exits, one closes its output first, and one leaves
    an overlay on userdata with a bind, at a mount point with a space. After each answer
    the pool image (hashed on the host) doesn't change for 8 s. The window closed
    cleanly: every mount was unmounted by name, and STATUS doesn't say held. ARM is
    refused after the first DEPLOY. The last stand-in makes userdata a swap area, an
    exclusive holder no unmount ends: status 5 with a warning, STATUS says held, and
    the next DEPLOY is refused until a restart.
  - `console`: the pool as a virtio disk; the menu on a virtio console.
    - rollback: a wrong token cancels, the right one does it.
    - reset: `reset --now` makes a new deployment, the candidate.
    - diagnostics.
    - The idle restart.
  - `screen`: the pool as a virtio disk and a device data seed (a GPT with `vendor_b`:
    ext4 with `glassine/manifest` and a made-up waveform). The production start script
    and client; glassine-epdd replaced by `epd-sink`, which checks the waveform is in
    place and answers FRAME with DONE. `screen-drive` makes a touchscreen and a power key
    with uinput and goes through `ramenv/test/screen/qemu.events`, reading the page and
    its buttons from the client's state file and tapping where they are drawn (the
    adapter's rotation applied):
    - select C cancelled; then five tries to skip its confirmation: taps on the confirm
      button from before the page took input, a finger and the power key held from
      before it until after it, a finger down again that the screen reads together with
      the tap before it, and the power key held from before that tap: the page stays;
    - select C, rollback to B and reset system confirmed by touch;
    - full reset with the power key alone (moved to, chosen, cancelled);
    - diagnostics; restart cancelled;
    - the idle page, the power key bringing the page back, then the idle restart.
    The host checks: the waveform read from the seed, the whole script ran, exactly three
    operations confirmed (`deploy: … confirmed (local connection)`), no reboot asked, the
    idle restart, the seed disk and vda/vdb unchanged.
  - `count-idle`, `count-asked`, `count-bad`, at once: the pool on QEMU's eMMC with a third
    partition, `glassine-boot`, whose record counts 3 unhealthy starts. After the idle
    restart and after a client's reboot, the image differs from what it was by one new
    record with `unmarked=0`. With a record that isn't valid nothing is written, and the
    restart comes all the same.
  - Every run checks the kernel's read-only state of every disk and partition, and that a
    write to each fails.
- The screen, headless (`ramenv/test/screen-headless.sh`, arm64 Alpine with the
  GlassineOS repository): glassine-rscreen built as the image builds it, its pages drawn
  through `--events` scripts (`ramenv/test/screen/*.events`) against `screen-core.py`, a
  stand-in core that speaks version 3 with describe's texts and checks that every
  confirmed DEPLOY carried the token of its status-9 answer. Each page is compared pixel
  for pixel with its golden image `ramenv/test/screen/NAME.png`: every page, the
  hibernation question, the empty device, no core, the idle notice, the power key's
  focus, a deployment id longer than a line (wrapped, clear of its tags; the confirm
  button then says "Start it") and one longer than the screen takes (left out with a
  note, never sent cut), and `glyphs`: every glyph the pages use in each face and size. The goldens depend on the FreeType and font package versions in that container.

Not covered:

- the recovery's kernel: it has not booted anywhere. The QEMU runs boot Debian's arm64
  kernel (`ramenv/test/kit.sh`); the recovery's kernel runs only on the device, and its
  tests are the build's checks (every option `build.config` names, no module, no
  firmware; `scripts/kernel-check --stage kernel-sdm660recovery`) and the boot image
  stage's (flavor, no modules, size). On the device: its UDC, eMMC host and watchdog,
  the panel's link, DSI, touch and the power key binding at boot instead of at a module's
  load, and the boot loader's recovery path;
- a device's real pool and logs, Windows' binding of the composite device; a device's real pool and logs, Windows' binding of the composite device;
- the installer's client against version 3 (only the pinned bytes tie them);
- `reset-full` and `discard-hibernation` against the real glassine-deploy (the unit test
  checks their arguments only), and a hibernated pool;
- pstore contents in DIAG (QEMU has no ramoops);
- the real glassine-deploy stopped at the tool limit (the unit test stops a stand-in);
- a client that stalls mid-request: a request holds the lock while it reads its
  payload and answers, so a stalled client holds up the other connection until the
  idle reboot, at twice the idle time (a local write payload above 16 MiB ends its
  connection at once);
- CI: `scripts/test-ramenv.sh` runs by hand, no workflow runs it (`recovery.yml` runs
  `scripts/test-recovery.sh`);
- the frontlight on the device (its driver is built in, but nothing sets a brightness: the
  page is lit by the room). The panel, the pages on e-ink and touch were tried by a person
  on a Note Air on 2026-12-29 and worked;
- a device data seed made by glassine-deploy (the QEMU seed is made by the test).

## A device without UEFI: the i.MX6SL

The Tolino Vision 3 HD (i.MX6SL, 32-bit ARM, 512 MB, an e-ink panel behind the SoC's
controller, no GPU) runs the same recovery from other parts. Its loader (GlassineOS/boot
`specs/018-loader-below-uefi`) starts it as a kernel set from a FAT area, so it isn't a
boot image:

    docker buildx build --platform linux/arm/v7 --target recovery-export-armv7 \
        --build-arg DEVICE=tolino-vision3hd --build-arg KERNEL=imx6sl -o type=local,dest=out .

| File | Is |
|---|---|
| `recovery/<id>/vmlinuz` | the recovery kernel's zImage, an EFI stub |
| `recovery/<id>/initrd` | the whole initramfs |
| `recovery/<id>/dtb` | the device's tree |
| `recovery/<id>.manifest` | hashes, sizes, the base command line, `glassine-deploy`'s commit |
| `recovery/<id>/recovery.manifest` | the same, for `glassine-bootimg recovery install <id>`, which takes the directory as it is |
| `recovery/<id>.initramfs.manifest` | what the initramfs was built from |

`<id>` is a kernel set's: the first 16 hex digits of the sha256 of the lines kernel
sha256, initramfs sha256, base command line, device tree sha256. There is no `set.rec`:
whoever puts the files on a device writes it, with `glassine.system=`,
`glassine.userdata=` and `glassine.img=` after the base command line, which it takes from
the manifest. The build fails above `RECOVERY_KERNEL_MAX` (4.5 MB) or
`RECOVERY_INITRAMFS_MAX` (3.5 MB).

`RECOVERY_*` keys in `ramenv/targets/tolino-vision3hd.conf` configure it; the installer's
memory system reads the same file and only its `RAMENV_*` keys. What this device needs
in `init`, `glassine-ramread.c` and the screen client sits between `>>glassine-extra` and
`<<glassine-extra` lines. `build.sh` takes those blocks out for a device whose config
doesn't ask for them (no `RECOVERY_WRITE_MIN_SECTOR`), so the Note Air's recovery has
the same bytes as without them. New code goes in `ramenv/epdc/`, outside what the Note
Air's build hashes.

### Its kernel

`stages/kernel-imx6slrecovery/`, from the system kernel's source commit
(`LINUX_IMX6SL`), by `scripts/kernel-arm-recovery.sh`: the system's defconfig with no
modules, XZ, the EFI stub (set here, whether the pinned defconfig has it or not), and
what the recovery needs built in, each line checked. Built in: the eMMC, ext4, btrfs,
vfat, loop, dm-crypt, the chipidea controller with the configfs gadget (FunctionFS, ACM),
the EPDC driver with the TPS65185, the touchscreen (ektf2127), keys, evdev, the battery,
the i.MX2 watchdog (not the power chip's, so `/dev/watchdog0` is one of them only) and
the reboot reasons. `scripts/kernel-check` is for arm64 and doesn't run on it.

### What is never written

The maker's bootloader and its data lie below sector 38912, and both boot partitions
(`mmcblk0p1`, `p2`) hold what starts the system. `glassine-ramread` gets
`--write-min-sector 38912` and `--no-write-part 1`, `2`, and refuses any ARM range that
reaches one of them; a protected partition it can't find refuses every range. The eMMC's
boot areas are refused as on every device. This limits what the computer can arm over
USB. A DEPLOY is `glassine-deploy` itself working on the system and userdata partitions,
with the window [above](#read-only-and-the-deploy-partitions-window).

The disk has an MBR, so the config names the partitions by identity
(`PARTUUID=474c5352-03` system, `-04` userdata), and the init finds them by that.

### The screen on an i.MX EPDC

`glassine-epdd` drives raw panels. Here the panel has a controller with a kernel driver,
so `ramenv/epdc/glassine-epdc-panel.c` serves the same frame socket to
`glassine-rscreen`: it turns the page onto the 1448x1072 panel, drives a new page whole
with GC16 and a moved focus ring as a partial update, and answers once the update is
done. It sets no voltage and writes nothing to the panel's power chip.

`ramenv/epdc/start` runs the running system's `glassine-panel-waveform` (the unit's
waveform from the eMMC into RAM, read-only), then binds the built-in driver again: its
probe at boot found no waveform. Without a waveform, a driver or a card there is no
screen; USB and the console work.

The page is 1072x1448, where the Note Air's is 1404x1872. The client tightens rows and
margins below 1700 rows: the deployments are listed three to a page, and the start page
drops the line about the idle restart. Touch and the power key work as
[above](#the-screen).
A finger or the power key already down when a new page appears is ignored: its press can
have been read together with the tap that left the page before, and lifting it would
choose on the new page, a confirmation included. QEMU showed it. The arm64 client has
the same gap and isn't changed here.

### Its tests

    scripts/test-recovery-armv7.sh      # UPDATE=1: new golden pages

- the guard (`unit-guard.c`) and the panel program without a display (`epdc-panel.py`:
  the turn, full and partial updates);
- the initramfs built for armv7, its size; the core's unit tests as 32-bit ARM;
- the pages at 1072x1448 against `ramenv/test/screen-1072x1448/`;
- the whole initramfs in QEMU (`qemu-recovery-armv7.sh`) on Debian's armmp kernel, with
  an eMMC that has boot areas and the MBR: USB with a write into the system partition,
  the refusals, select, rollback and reset through the real `glassine-deploy`, DIAG, and
  the screen with the image's own start script, waveform tool (on an invented waveform),
  panel program (`--sim`) and client, driven by a made-up touchscreen and power key.

CI: the `reader` job of `recovery.yml`, which also builds the export.

### Not run on a device

On the Note Air, none of it has. On the Tolino it ran from memory only, started by the
maker's boot loader and never installed: the pages, touch, the power and Home keys, USB
transfers up to 8 MiB and the diagnostics worked there. Its start through the GlassineOS
loader, its counter and its deploy actions haven't run on a device. In particular:

- the recovery's kernel, which QEMU can't run: whether it boots as an EFI stub from the
  loader, and everything it drives (eMMC, USB, watchdog, battery);
- the panel: the driver binding again once the waveform is there, the updates, how GC16
  looks on the pages;
- the touchscreen's evdev name (`RECOVERY_SCREEN_TOUCH`) and its axes, and which device
  has the power key;
- the loader starting it (GlassineOS/boot spec 018), and `set.rec` for it.

## The other system's recovery

A device that keeps another system keeps that system's recovery too (on the Note Air,
TWRP for stock Android), and the recovery can restart into it (spec 008, Scenario 5).
Each has a partition of its own. On the Note Air:

| Partition | Holds | Started by |
|---|---|---|
| `glassine-recovery` | this recovery | the GlassineOS loader's answer `boot=recovery` (GlassineOS/boot `docs/handback.md`) |
| `recovery` | the other system's | the reboot reason `recovery`, the boot control block, `fastboot oem reboot-recovery` |

The boot loader reads the reboot reason before it runs the GlassineOS loader, so the
hand-over is a restart with that reason and writes nothing. It is offered only when both
partitions hold a boot image and the two headers differ. In every other case this
recovery was started from `recovery` itself, or there is nothing to start, and the
hand-over would come back here. The console and the screen say what the other recovery is
for and ask before they restart; a computer asks with REBOOT target 2.

Not run on a device. In QEMU: the finding of the partitions, both ways. In the unit and
headless tests: the refusal without one, the pages, the request.

## Left for later

- **The screen's boards.** Designs for its pages in GlassineOS/ui.
- **Pin (FR-007).** glassine-deploy has no pin verb. `pin` is reserved in DEPLOY and
  answered "not offered" until boot defines it.
- **Repair the boot (FR-009).**
- **Starting it (FR-002)**:
  - `reboot recovery` from the running system;
  - the fallback when the boot's tries run out. The Note Air's boot loader starts
    `recovery` only on `oem reboot-recovery`.
- **Encrypted storage (FR-015).** No unlock yet.
- **The recovery's kernel in the registry.** It is built and checked in CI, but not
  published under a key like the system kernel's exports.
