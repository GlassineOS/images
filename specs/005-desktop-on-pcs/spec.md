# Feature Specification: The desktop on PCs

**Feature branch:** `desktop-stage`
**Created:** 2026-12-05 · **Status:** Draft
**Builds on:** [001-base-build](../001-base-build/spec.md),
[002-base-boot-acceptance](../002-base-boot-acceptance/spec.md) · **Interfaces consumed:**
GlassineOS/shell (the session, the shell, the settings, the first-run setup),
GlassineOS/sway (the compositor), GlassineOS/packages (which recipes are published for
x86-64) · **Interface owned:** the display description a device stage gives the session
(FR-003)

## Context

A GlassineOS system has one desktop: a Wayland session with its compositor, shell, Home
screen, on-screen keyboard, settings and first-run setup. It started on e-ink devices, and
its base was built by one stage that held both the desktop and the e-ink panel's daemons.
A generic x86-64 PC (`device-uefi-pc`) took only the parts every system needs, so an
installed PC starts to a text console.

The desktop needs a screen, not an e-ink panel: it is the same program set on any display.
This specification says what a base carries so that a PC shows the same desktop, and that
an e-ink device is unchanged by it. The first real target is a tablet-class PC with a
touchscreen and a pen (1920×1280, about 220 pixels per inch, Intel graphics); the same
base serves any PC whose display the kernel drives.

## Terms

| Term | Meaning |
|---|---|
| the desktop | the session, the shell and Home, the on-screen keyboard, the settings, the first-run setup, the portals and the audio and Flatpak services they use |
| display description | what the base says about the screen: whether frames go to an e-ink panel's daemon or to a display the kernel drives, and per-output settings |
| first-run setup | the session's own first start on a system without an account (the setup asks what is missing) |

## User scenarios

### Scenario 1 – A PC starts to the desktop (P1)

**Given** a PC installed with a PC release of GlassineOS (spec 004 and the installer's PC
route) that has its first start behind it,
**When** the person starts it,
**Then** the firmware starts GlassineOS, the system is accepted as a deployment (spec 002),
and the display shows the desktop's first screen: the first-run setup while the system has
no account, then the shell and Home once the setup is done. No text console is the
person's interface.

### Scenario 2 – The same desktop as on an e-ink device (P1)

**Given** an e-ink device's system and a PC's system of the same release date,
**When** the person compares the programs that make the desktop,
**Then** they are the same packages from the same recipes (compositor, shell, Home,
keyboard, settings, setup); only what concerns the screen differs: the e-ink device runs
the panel's daemon and draws through it, the PC draws on its display.

### Scenario 3 – Touch and pen where they exist (P2)

**Given** a PC with a touchscreen or a pen,
**When** the person uses them,
**Then** the session takes them as input (touch, gestures, the pen as a tablet tool), the
on-screen keyboard appears in text fields without a hardware keyboard, and the
touchscreen's coordinates cover the display it is part of. A PC without them shows the
same desktop for mouse and keyboard.

### Scenario 4 – A high-density screen is readable (P2)

**Given** a PC whose display is 1920×1280 at about 220 pixels per inch,
**When** the desktop shows,
**Then** it is drawn at a scale that makes text and touch targets a usable size (the
shell's interface size gives a factor between 1.5 and 2 for such a display), from the
size the display reports; where a display reports none or a wrong one, the device's stage
can say how its outputs are set up (FR-003). No number for a particular PC is in a
generic stage.

### Scenario 5 – An e-ink device is unchanged (P1)

**Given** the Note Air's base built before and after this change,
**When** their package lists and file lists are compared,
**Then** they are the same.

## Requirements

### The stages

- **FR-001**: The base's stages are `alpine`, `glassine-common`, `desktop`, then
  either `eink` (the display of an e-ink device) or nothing (a PC), then the device stage.
  `desktop` holds the desktop of the Terms, built on `glassine-common`; it names no panel,
  no daemon of a panel, no device and no personal choice. `eink` holds only what an e-ink panel needs: its daemons, its
  output configuration and what only an e-ink device runs. A package belongs to
  `desktop` only if it works on a display the kernel drives; it belongs to `eink` if it
  cannot run without a panel daemon.
- **FR-002**: `device-uefi-pc` builds on `desktop`. Everything else it carries stays its
  own. No stage of the PC's chain carries a panel's daemon, and nothing in the desktop
  needs one at install or at run time.
- **FR-003**: What the session needs to know about the screen comes from the stage of the
  device or the display kind, as files the desktop's own packages read: which kind of
  display the session draws on, and the compositor's configuration for the outputs of
  that device (scale, transform). A stage supplies them in `rootfs/` and they belong to no
  package. Without the description the session behaves as it does on an e-ink device,
  so a device that gives none is unchanged.
- **FR-004**: The e-ink device's base is the same packages and files in the same versions
  as before this change (Scenario 5). The chain's order changes the layer in which a
  package is installed, not the finished tree.

### The session on a PC

- **FR-005**: With a display description of the kind "display the kernel drives", the
  session starts without any panel daemon, and the compositor draws on the kernel's
  display (GPU rendering where the display has it, software rendering otherwise, as the
  session already falls back from GPU to software rendering on e-ink devices).
- **FR-006**: The deployment's health check (spec 002, boot's health scripts) judges the
  desktop by the compositor, the window model and the shell (or the first-run setup) being
  up and stable; it asks for a panel's daemon only where the display description says an
  e-ink panel is in use.
- **FR-007**: The first-run setup, the shell and Home, the settings, the on-screen
  keyboard and the notification and portal services are the programs of an e-ink device,
  not copies: they start and work on the PC. The settings' pages for an e-ink panel's
  tuning have nothing to change there (hiding them is the settings' own business).

### Packages

- **FR-008**: Every package `desktop` and `device-uefi-pc` install is published for
  x86-64 in GlassineOS's package repository, built from the same recipe as for arm64,
  with locks for both architectures (`lock`, `lock.x86_64`). A package of `desktop` never
  depends, even through a dependency, on one that is published for arm64 only.

### Testing

- **FR-009**: The PC's QEMU acceptance (spec 002's lifecycle, on the PC release, OVMF
  and a virtual display) reaches the desktop: after the first start and the acceptance, the
  session's compositor and the first-run setup are running (named by markers the session
  writes to its log, read from the disk afterwards), and a screenshot of the virtual
  display, saved as a CI artifact, is not blank. A hang of the guest times out.
- **FR-010**: The Note Air's chain still builds and its acceptance test still passes.

## Contracts

| Contract | Owned / consumed | Version | Spec location |
|---|---|---|---|
| Display description (`/etc/glassine/display.conf`, `/etc/glassine/sway.d/*.conf`) | owned here, read by GlassineOS/shell | this spec | FR-003 |
| Session, shell, settings, setup | consumed (`shell`) | the pinned package version | shell specs |
| Compositor with an output for displays the kernel drives | consumed (`sway`) | the pinned package version | `sway` GLASSINE.md |
| Recipes published for x86-64 | consumed (`packages`) | `arches/x86_64` | packages README |

## Device scope and risk

PCs: x86-64, UEFI, a display the kernel drives (Intel, AMD, virtual). Tested in QEMU with
OVMF; a real PC is the first real target (a tablet-class PC) and is tried by hand. The
e-ink device's tree must not change; its panel and its daemons are not tested here.
No firmware, kernel or per-vendor driver is added by this feature.

## Out of scope

- A device stage for a particular PC (its touch, pen, sensor and sound quirks).
- The installer drive's session (spec 004): it stays a console session.
- Secure Boot, hibernation and sleep on PCs.
- The greeter or lock screen for several accounts.

## Success criteria

- **SC-001**: The PC release's QEMU test reaches the first-run setup on the virtual
  display and its screenshot is not blank.
- **SC-002**: The Note Air's final tree has the same package list and file list before and
  after this change.
- **SC-003**: The PC base's size is reported with the change (the installer's partition
  minimum derives from the base size).
