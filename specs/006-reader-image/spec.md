# Feature Specification: A Reader image, and its updates

**Feature branch:** `tolino-image`
**Created:** 2026-12-26 · **Status:** Approved 2026-12-26. Built: the base, the kernel
and boot image, the release for the installer (system partition, boot image, memory
system) and the waveform service (scenario 5). Shown only in an emulator, with a generic
kernel: the first start from the installer's layout, the memory system's init with a
stand-in program, the waveform service on an invented image, an update and the way back,
hibernation and resume. Not yet: anything of this on the device, updates from the channel,
the channel.
**Builds on:** [001-base-build](../001-base-build/spec.md),
[002-base-boot-acceptance](../002-base-boot-acceptance/spec.md),
[003-kernel-outputs-registry](../003-kernel-outputs-registry/spec.md) · **Interfaces
consumed:** GlassineOS/boot specs 001 (deployments), 004 (kernel records), 014 (system
updates) and 015 (update room); GlassineOS/packages (which recipes are published for
32-bit ARM); GlassineOS/linux (`glassine/imx6sl-7.1`) · **Decision:** docs record 0016
(a Reader variant, proposed)

## Context

The Tolino Vision 3 HD is an e-reader with one 32-bit ARM core, 512 MB of memory and
4 GB of storage. A kernel of ours has started on it from memory and drawn a picture.
Record 0016 proposes a smaller system for such devices, the Reader.

This specification says how that system is built, released and updated. It adds a target
to what exists: the same stages, locks, checks, deployments and signed update channel as
the Note Air and the PC. It adds no second way to build or update a system.

The definition is prepared before the software has been measured on the device. A
published image waits for those measurements (FR-015), as record 0016 asks.

## Terms

| Term | Meaning |
|---|---|
| Reader | the system for a small e-ink device: a compositor, a reading app, settings, Wi-Fi |
| base | the read-only system a device starts from |
| channel | the signed, published list of a target's bases (boot spec 014) |
| trial start | one start of a new kernel, after which the device goes back to the old one by itself unless the new one was accepted |
| unit data | what belongs to one device only: its panel's waveform, its panel voltage, its serial number |

## User scenarios

### Scenario 1 – The system updates itself (P1)

**Given** a Tolino that runs a published Reader base and has Wi-Fi,
**When** a newer base is published,
**Then** the device downloads the difference, checks the signature and the contents, and
says that an update is ready. The next restart starts it. Books, settings and Wi-Fi
networks are unchanged.

### Scenario 2 – An update that doesn't start (P1)

**Given** an update that fails to start or to become healthy,
**When** the device restarts,
**Then** it starts the previous system without a computer, a cable or a hidden button.

### Scenario 3 – Little room (P1)

**Given** a device with 4 GB of storage that is full of books,
**When** an update arrives,
**Then** the update never deletes a book. If there isn't enough room, it says how much is
missing and leaves the system as it was.

### Scenario 4 – A new kernel (P2)

**Given** an update that needs a newer kernel,
**When** the device can do a trial start,
**Then** the new kernel starts once and is kept only if the system becomes healthy.
**When** it can't, the device keeps its kernel, says that this update waits for one, and
goes on working.

### Scenario 5 – Unit data stays on the unit (P1)

**Given** a published base, boot image or build log,
**When** anyone searches it,
**Then** it holds no waveform, panel voltage, serial number or vendor file. The device
takes its own from its own storage. Without a panel voltage it doesn't power the panel.

### Scenario 6 – Other devices are unchanged (P1)

**Given** the Note Air's and the PC's images,
**When** this target is added,
**Then** their bases hold the same packages and files as before.

### Scenario 7 – The Glassine desktop on a small device (P1)

**Given** a Reader that has just been installed,
**When** the person starts it,
**Then** the first-run setup, the bar, the on-screen keyboard and the settings are the ones
the other devices have, at a size that can be read and tapped on this screen.
**When** the device has no Bluetooth, sound or pen,
**Then** the settings and the bar don't offer them, and what serves only them isn't installed.

### Scenario 8 – Off, and back where one was (P1)

**Given** a Reader with programs running and files open,
**When** it hibernates,
**Then** it powers off completely. The next start brings the same session back: the same
programs with what they held in memory and their open files. This works again and again,
and a normal restart later is a normal restart.

### Scenario 9 – A session that must not come back (P1)

**Given** a hibernated Reader,
**When** it is started with `glassine.noresume`, or another deployment has been selected
since,
**Then** the saved session is discarded, the start says why, the device starts afresh and
nothing the person had saved is lost.

### Scenario 10 – Power lost on the way to sleep (P1)

**Given** a Reader that is writing its session to storage,
**When** the power is lost before it has finished,
**Then** the next start is an ordinary one, with the person's files intact.

## Requirements

### The image

- **FR-001**: 32-bit ARM (`armv7`) is a third architecture of the build, with its own
  locks. A refresh of one architecture never moves another's versions.
- **FR-002**: The Reader is a stage of its own beside the desktop. It holds no Flatpak,
  no browser, no X11 server and none of the desktop's assistant or handwriting models.
- **FR-003**: What every system needs is split from what only the desktop needs, so the
  Reader doesn't inherit Flatpak, the portals or the audio services. The desktop's stage
  takes over what moves, so no other base changes (Scenario 6).
- **FR-004**: The e-ink daemon is the one the Note Air uses, with the Tolino's back end
  (GlassineOS/epd spec 001). There is no second daemon.
- **FR-005**: The device's stage holds only what this device needs. No generic stage
  names it.
- **FR-006**: The kernel is built from GlassineOS/linux at a pinned commit and published
  in the registry like the other kernels. The device tree and the initial system travel
  inside its boot image, because the bootloader knows neither.
- **FR-007**: The build fails on unit data and vendor files, with this device's file
  kinds added to the check.

- **FR-017**: The Reader uses the shared shell, settings and first-run setup. There is no
  second shell. What only some devices need (Bluetooth, sound, media control, pen) is
  optional in the shared package, and leaving it out changes no other device (Scenario 6).
- **FR-018**: The bar and the settings show only what the device has, decided from the
  device itself or its own settings, never from a device's name in shared code.
- **FR-019**: The memory of the session is measured on the device with the bar, the
  settings and a book open together, before the storage layout is fixed. If the settings
  don't fit beside a book, that is shown to the person and decided, not hidden.

### The storage

- **FR-008**: Installing replaces the vendor's system. The bootloader and the unit data
  stay where they are, and the installer saves the unit data before it changes anything.
- **FR-009**: The system partition holds two bases and the download of a third. Its size
  comes from a measured base, not an estimate. The rest is the person's.
- **FR-010**: Books are on the person's partition, which no update writes to beyond the
  update room of boot spec 015.

### Hibernation

- **FR-020**: Hibernation is on. The session is saved to a swap file of half the RAM on the
  person's partition, which the system makes by itself after a start. That room is not
  available for books.
- **FR-021**: Saving, resuming and discarding are GlassineOS/boot's (`glassine-hibernate`
  and the initramfs's resume step, as on other devices). This target only turns it on; the
  base and the initramfs carry the tools they need.
- **FR-022**: No picture is prepared for the next start: the panel keeps what it showed
  without power, nothing draws before the session is back, and the device has no splash
  store.
- **FR-023**: The kernel is built with hibernation, and its drivers set their hardware up
  again after a resume. Without the former, hibernating is refused and nothing changes.

### Updates

- **FR-011**: The target has its own signed channel, made and published by the same
  programs as the others. Each publication is approved by a person.
- **FR-012**: A device receives, checks and stages an update within its memory, while
  the reading app is open. This is measured on the device.
- **FR-013**: Kernel updates stay off until a trial start has been shown on the device,
  including its return after a kernel that hangs early. Until then a base that needs
  another kernel isn't staged (boot spec 014, scenario 9). *Shown on 2026-12-29: a kernel
  that stops at its first instruction, started once from the second partition. The device
  stays still until the power button is held for about 15 seconds; then it starts the
  installed kernel by itself (with the charger connected; without it isn't tried).*
- **FR-014**: An update never writes the bootloader.

### Release

- **FR-015**: Nothing is published in the channel until these have run on the device:
  the compositor, touch, a reading app, Wi-Fi, suspend, and one update with a rollback.
- **FR-016**: Every pull request builds the target and checks its tree. What only an
  emulator has tested is reported as such.

## Order of work

1. Packages for 32-bit ARM: only the recipes the Reader installs.
2. The architecture, the stages, the target and its locks. Result: a base that builds.
3. The kernel and boot image from the registry.
4. The deployment lifecycle in an emulated 32-bit machine: update, failed start,
   rollback.
5. The same on the device, started from memory. Then the trial start.
6. The channel, after FR-015.

## Open questions

- **Trial start.** Answered: a bit in a register that outlives a restart starts the second
  partition once, and the bootloader clears it before it loads the kernel (FR-013). A
  kernel that hangs before our watchdog runs needs the power button.
- **The bootloader's view of the storage.** Which partitions it needs, by number or by
  position, decides the layout. It is read from the bootloader before the layout is
  written.

- **Room for the session.** The swap file takes 256 MiB of the person's partition of about
  2 GB, which SC-003 didn't count. Either SC-003 gives way, or the file is made smaller.

## Out of scope

- Keeping the vendor's system beside ours; pen input; the desktop on this device.
- Installing (GlassineOS/installer gets its own specification).

## Success criteria

- **SC-001**: The Note Air's and the PC's package lists are the same before and after.
- **SC-002**: On the device, an update from one published base to the next needs no cable,
  and a deliberately broken one returns to the previous system without help.
- **SC-003**: Two bases and an update fit on the 4 GB device with at least 2 GB left for
  books.
- **SC-004**: A search of every published file for this unit's data finds nothing.
- **SC-005**: On the device, a hibernated session is back after the next start with screen,
  touch, light and Wi-Fi working. The emulator shows the storage and software side only
  (Scenarios 8 to 10): none of the device's drivers or its power chip runs there.
