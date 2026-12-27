#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The guest half of scripts/test-installer-drive-qemu.sh, run in its container: the
installer drive (specs/004-installer-drive, FR-011) on a virtual PC (QEMU q35, OVMF).

    test-installer-drive-qemu.py --installer DIR --drive FILE --work DIR

It reuses the installer's QEMU harness (DIR/tests/qemu/run.py: the machine, its disks
and firmware) and the PC release test's steps (scripts/test-pc-release-qemu.py: the
console on an installed set, a start of it, the disk's checks):

  1. the drive's session: set.rec of the drive's one recovery image gets the serial
     console and the test hook glassine.drive.test=install:glassine-ci-0 (its check line
     made again; the loader compares no sum for a recovery it finds by itself). The
     machine: the drive as a removable USB stick, a blank 32 GiB NVMe disk (serial
     glassine-ci-0), no network. The firmware starts the drive's loader from its
     removable-media path, the loader the session, and the session's hook checks that the
     installer runs from the drive and refuses a plan onto it, sets the language and
     keyboard de without asking (glassine.drive.test.settings=de,de: the console keymap
     there), plans with them added by glassine-drive, installs on the NVMe disk with them
     as choices and powers off;
  2. the drive afterwards: its boot partition byte for byte as before the start (the
     loader wrote no record), the pool image unchanged, the installation record in
     records/ on its data partition;
  3. the machine from the NVMe disk alone: the firmware's new entry, the release's
     loader, the installed set (with the console added, console_on); boot 1 is the first
     start (grows the pool, formats userdata, selects the first deployment, reboots),
     boot 2 boots that deployment, which the boot-success step accepts before the power
     button is pressed; the boot partition's settings record names de and de, and the
     deployment's /etc has the de console keymap and LANG=de_DE.UTF-8, and the record is
     gone from the boot partition afterwards; boot 3 (a marker script in the upper layer)
     sees the installed system's first-run setup running, still asking for the language and
     the keyboard layout, with the drive's answers selected (glassine-setup --prefill), and
     keeps the Keyboard step as drawn from the installed state.

With --mode window (the default) the hook is glassine.drive.test=window:<serial> and the session
is the live desktop: the checks are those of images spec 004 FR-011: the desktop and the
installer's window (the user, the keyboard layout, no first-run setup, screenshots of the virtual
display that are not blank), the installer's screens pressed through to the install, the install
(the session's own process), then the installed disk's two starts and its first-run setup on
the screen. --mode window-kill kills the window while the install writes and expects it to end
complete anyway (Scenario 3); --mode window-cut cuts the machine itself while the install writes,
starts the drive again and has the window's Resume pressed: the install carries on from its record
and ends complete (Scenario 3). --mode install is the console hook of the second console
(the checks of the console path). Screenshots go to the work folder (*.png).

Every result is a line "QTEST ok|FAIL ..."; exit 0 when none failed.
"""
import argparse, hashlib, importlib.util, json, os, re, shutil, socket, struct, subprocess, sys, time, zlib
from pathlib import Path

GIB = 1 << 30
TEST_SERIAL = 'glassine-ci-0'
# the language and keyboard the session sets without asking and gives the installer (not
# the defaults, so the installed system shows they arrived)
LANGUAGE, KEYBOARD = 'de', 'de'


def load(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


def qmp_shot(sock, ppm):
    """The virtual display saved as a PPM (QMP screendump)."""
    s = socket.socket(socket.AF_UNIX)
    s.settimeout(30)
    s.connect(str(sock))
    f = s.makefile('rw')
    f.readline()
    for m in ({'execute': 'qmp_capabilities'}, {'execute': 'screendump', 'arguments': {'filename': str(ppm)}}):
        f.write(json.dumps(m) + '\n')
        f.flush()
        f.readline()
    s.close()


def ppm_png(ppm, png):
    """Converts a P6 PPM to a PNG; returns (width, height, the share of pixels that aren't the most
    common colour): the screenshot's blankness."""
    d = Path(ppm).read_bytes()
    m = re.match(rb'P6\s+(\d+)\s+(\d+)\s+255\s', d)
    if not m:
        return 0, 0, 0.0
    w, h = int(m.group(1)), int(m.group(2))
    px = d[m.end():m.end() + w * h * 3]
    cols = {}
    step = max(1, (w * h) // 40000)
    for i in range(0, w * h, step):
        c = px[i * 3:i * 3 + 3]
        cols[c] = cols.get(c, 0) + 1
    other = 1 - max(cols.values()) / sum(cols.values())
    raw = b''.join(b'\0' + px[y * w * 3:(y + 1) * w * 3] for y in range(h))
    def chunk(t, b):
        return struct.pack('>I', len(b)) + t + b + struct.pack('>I', zlib.crc32(t + b))
    Path(png).write_bytes(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 2, 0, 0, 0))
                         + chunk(b'IDAT', zlib.compress(raw, 6)) + chunk(b'IEND', b''))
    Path(ppm).unlink()
    return w, h, other


def shot(T, sock, cw, name, why, tries=20):
    """A screenshot of the virtual display: saved as NAME.png in the work folder, which must not
    be blank (at least 1 % of its pixels other than the commonest colour). The display lags
    behind the page (the session paints in software; under emulation it takes seconds): a blank
    one is taken again every 3 s, up to `tries` times."""
    ppm = cw / f'{name}.ppm'
    w = h = 0
    other = 0.0
    for i in range(tries):
        try:
            qmp_shot(sock, ppm)
            w, h, other = ppm_png(ppm, cw / f'{name}.png')
        except Exception as e:  # the display, the socket: a failed shot is a failed check
            return T.res(False, f'screenshot {name} ({why}): {e}')
        if w >= 640 and h >= 480 and other >= 0.01:
            break
        time.sleep(3)
    return T.res(w >= 640 and h >= 480 and other >= 0.01, f'screenshot {name}.png ({why}): {w}x{h}, {other * 100:.1f} % of the pixels are not the background')


def range_sha(p, off, size):
    h = hashlib.sha256()
    with open(p, 'rb') as f:
        f.seek(off)
        left = size
        while left:
            b = f.read(min(left, 4 << 20))
            if not b:
                break
            h.update(b)
            left -= len(b)
    return h.hexdigest()


def main():
    ap = argparse.ArgumentParser()
    for a in ('installer', 'drive', 'work'):
        ap.add_argument('--' + a, type=Path, required=True)
    ap.add_argument('--mode', choices=('window', 'window-kill', 'window-cut', 'install'), default='window')
    ap.add_argument('--boot-timeout', type=int, default=900)
    ap.add_argument('--session-timeout', type=int, default=int(os.environ.get('QTEST_SESSION_TIMEOUT', 5400)))
    ap.add_argument('--firmware-timeout', type=int, default=int(os.environ.get('QTEST_FIRMWARE_TIMEOUT', 600)))
    ap.add_argument('--accept-wait', type=int, default=int(os.environ.get('QTEST_ACCEPT_WAIT', 240)))
    args = ap.parse_args()
    sys.dont_write_bytecode = True
    sys.path.insert(0, str(args.installer / 'tests' / 'qemu'))
    import run as R  # the installer's harness
    T = load(Path(__file__).with_name('test-pc-release-qemu.py'), 'pctest')
    res = T.res
    args.R = R
    for c, v in R.OVMF_CANDIDATES:
        if Path(c).exists() and Path(v).exists():
            args.ovmf_code, args.ovmf_vars = Path(c), Path(v)
            break
    else:
        sys.exit('no OVMF')
    print('kvm:', 'yes' if os.access('/dev/kvm', os.R_OK | os.W_OK) else 'no (tcg, slow)', flush=True)
    cw = args.work
    cw.mkdir(parents=True, exist_ok=True)

    # 1. the drive, with the console and the hook in its session's set.rec
    drive = cw / 'drive.img'
    R.run('cp', '--sparse=always', args.drive, drive)
    # a stick is larger than the image: its backup GPT header then isn't at the disk's end
    os.truncate(drive, max(os.path.getsize(drive), 8 * GIB))
    by = {e[6]: e for e in R.gpt(drive)}
    if not res(sorted(by) == ['glassine-drive-data', 'glassine-drive-esp'], f'the drive\'s partitions: {sorted(by)}'):
        return finish(T)
    espp, datap = by['glassine-drive-esp'], by['glassine-drive-data']
    eoff, esize = espp[4] * 512, (espp[5] - espp[4] + 1) * 512
    img = f'{drive}@@{eoff}'
    res(T.fat_get(cw, img, 'glassine/loader.a') is None and T.fat_get(cw, img, 'glassine/loader.b') is None,
        'the drive\'s boot partition has no loader record')
    res(T.fat_get(cw, img, 'EFI/BOOT/BOOTX64.EFI') is not None, 'the loader at the removable-media path')
    ls = subprocess.run(['mdir', '-b', '-i', img, '::/glassine/recovery'], capture_output=True, text=True).stdout.split()
    ids = [Path(x).name for x in ls if Path(x).name not in ('.', '..')]
    if not res(len(ids) == 1, f'one recovery image, the session: {ids}'):
        return finish(T)
    sid = ids[0]
    old = T.fat_get(cw, img, f'glassine/recovery/{sid}/set.rec')
    lines = T.record_lines(old)
    cmd0 = dict(lines)['cmdline']
    res('glassine.drive.test=' not in cmd0, 'the drive as made carries no test hook')
    res(f'glassine.img={sid}' in cmd0.split() and 'glassine.system=PARTUUID=00000000-0000-0000-0000-000000000000' in cmd0.split(),
        f'the session\'s command line: {cmd0}')
    hookword = 'install' if args.mode == 'install' else 'window'
    hook = T.with_console(cmd0) + f' glassine.drive.test={hookword}:{TEST_SERIAL} glassine.drive.test.settings={LANGUAGE},{KEYBOARD}'
    if args.mode == 'window-kill':
        hook += ' glassine.drive.test.kill=window'
    (cw / 'set.rec').write_bytes(T.record_text([(k, hook if k == 'cmdline' else v) for k, v in lines]))
    R.run('mcopy', '-o', '-i', img, cw / 'set.rec', f'::/glassine/recovery/{sid}/set.rec')
    esp_before = range_sha(drive, eoff, esize)

    disk = cw / 'disk0.img'
    R.make_blank(disk, 32 * GIB)
    vars_fd = cw / 'OVMF_VARS.fd'
    shutil.copyfile(args.ovmf_vars, vars_fd)
    cmd = R.qemu_cmd(args, None, None, vars_fd, [('nvme', disk)], drive, None)
    cmd[cmd.index('-m') + 1] = '4096'
    qsock = cw / 'qmp-session.sock'
    cmd += ['-qmp', f'unix:{qsock},server=on,wait=off', '-vga', 'std']
    # OVMF under KVM sometimes finds no file system on the emulated USB stick at its
    # first look ("failed to load ... Not Found", then "No bootable option"), or starts
    # nothing at all: a start that doesn't reach the loader is tried again, then with the
    # stick not removable, and last at the image's own size (which fails the stick-size
    # check); the try that started is reported.
    t0 = time.monotonic()
    cut_text = ''
    tries = [('removable', cmd)] * 2 + [('not removable', [a.replace('removable=on', 'removable=off') for a in cmd]),
                                         ('at the image\'s own size', cmd)]
    for n, (how, c) in enumerate(tries, 1):
        if how == 'at the image\'s own size':
            os.truncate(drive, os.path.getsize(args.drive))  # to tell the stick's size from the rest
        log = cw / ('session.log' if n == 1 else f'session-{n}.log')
        g = R.Guest(c, log)
        try:
            try:
                got = g.until(('LOADER_START', 'No bootable option or device was found'), args.firmware_timeout)
            except RuntimeError:
                got = ['the firmware started nothing within %d s' % args.firmware_timeout]
            if 'LOADER_START' not in got[-1]:
                g.p.kill()
                g.p.wait()
                print(f'    start {n} (the stick {how}): {got[-1].strip()}', flush=True)
                if n < len(tries):
                    continue
                raise RuntimeError('the firmware didn\'t start the loader')
            fatal = ('test hook: no single disk', 'not a test disk', "the session can't start", 'NOTHING_STARTED', 'Kernel panic')
            if args.mode == 'install':
                g.until(('test hook: install on disk',) + fatal, args.session_timeout)
            else:
                # the desktop and the window, shot at the markers the hook and the window print
                seen = []
                for marker, name, why, wait in (
                        ('test hook: the desktop is up', 'session-desktop', 'the live desktop', 12),
                        ('step 2/', 'session-start', 'the installer\'s start screen in the window', 1),
                        ('step 7/', 'session-plan', 'the plan screen', 1),
                        ('step 11/', 'session-confirm', 'the confirm screen', 1),
                        ('steps: done', 'session-install', 'the install running', 8)):
                    got = g.until((marker,) + fatal + ('FAILED',), args.session_timeout)
                    seen += got
                    if marker not in got[-1]:
                        break
                    time.sleep(wait)
                    shot(T, qsock, cw, name, why)
                if args.mode == 'window-cut':
                    # the machine is cut while the install writes (a power loss): QEMU quits at once
                    # (two programs write the lines, so this one can come before "steps: done")
                    if not any('test hook: the install is writing' in x for x in seen):
                        g.until(('test hook: the install is writing',) + fatal, args.session_timeout)
                    time.sleep(25)
                    s_ = socket.socket(socket.AF_UNIX)
                    s_.connect(str(qsock))
                    for m_ in ({'execute': 'qmp_capabilities'}, {'execute': 'quit'}):
                        s_.sendall(json.dumps(m_).encode() + b'\n')
                        time.sleep(1)
                    s_.close()
                    g.p.wait(timeout=60)
                    first = log.read_text(errors='replace')
                    print('QTEST info the machine was cut while the install wrote; starting the drive again', flush=True)
                    # the session after the cut: the same drive and disk; the window's Resume is pressed
                    hook2 = hook + ' glassine.drive.test.resume=1'
                    (cw / 'set.rec').write_bytes(T.record_text([(k, hook2 if k == 'cmdline' else v) for k, v in lines]))
                    R.run('mcopy', '-o', '-i', img, cw / 'set.rec', f'::/glassine/recovery/{sid}/set.rec')
                    esp_before = range_sha(drive, eoff, esize)
                    log = cw / 'session-resume.log'
                    g = R.Guest(cmd, log)
                    g.until(('test hook: the install ended',) + fatal, args.session_timeout)
                    time.sleep(2)
                    shot(T, qsock, cw, 'session-done', 'the resumed install ended, in the window')
                    g.stop(600)
                    cut_text = first
                    break
                got = g.until(('test hook: the install ended',) + fatal, args.session_timeout)
                time.sleep(2)
                shot(T, qsock, cw, 'session-done', 'the end of the install in the window')
            g.stop(600)
        except RuntimeError as e:
            print(f'  the session: {e}', flush=True)
            g.p.kill()
            g.p.wait()
        break
    time.sleep(1)
    print(f'QTEST info the session started on try {n} of {len(tries)} (the stick {how})', flush=True)
    text = log.read_text(errors='replace')
    if args.mode == 'window-cut':
        text = cut_text + '\n' + text
    res(how != 'at the image\'s own size', f'the drive starts from a stick larger than the image (started: the stick {how})')
    for x in text.splitlines():
        if any(k in x for k in ('LOADER_START', 'START recovery', 'NOTHING_STARTED', 'no loader record', 'glassine-drive:', 'efi: EFI v')):
            print('    ' + x.strip(), flush=True)
    print(f'    the session ran {int(time.monotonic() - t0)} s', flush=True)
    res('no loader record: the recovery' in text and f'START recovery {sid}' in text,
        f'the firmware started the drive\'s loader, which started the session {sid} as the recovery found by itself')
    res('glassine-drive: session: release ' in text, 'the session\'s root assembled (base read-only, upper layer in memory)')
    res('test hook: root: overlay overlay rw' in text, 'the session\'s root is the writable overlay (its changes in memory)')
    failed = sorted(set(re.findall(r'ERROR: (\S+) failed to start', text)))
    print(f'QTEST info services that failed to start in the session: {failed or "none"}', flush=True)
    res(not {'machine-id', 'dbus', 'bootmisc'} & set(failed), f'the session\'s machine id, dbus and bootmisc started ({failed})')
    if args.mode == 'install':
        res('test hook: the first console\'s inittab line: yes' in text, 'the first console logs in to the drive\'s shell (inittab)')
        m0 = re.search(r'test hook: a shell on the first console: (\S+) \(cursor (\S*)\)', text)
        res(m0 is not None and m0.group(1) != 'none' and m0.group(2) == '1', f'a shell on the first console, the cursor on ({m0.group(0) if m0 else "none"})')
        ms = re.search(r'test hook: settings (\S+) (\S+): exit (\d+)', text)
        res(ms is not None and ms.groups() == (LANGUAGE, KEYBOARD, '0'), f'the session takes the language and keyboard without asking ({ms.group(0) if ms else "none"})')
        mk = re.search(r'test hook: the session\'s keymap: (\S+) (\S+)', text)
        res(mk is not None and mk.group(2) == 'present' and f'/{KEYBOARD}.bmap.gz' in mk.group(1), f'the session has the console keymap ({mk.group(0) if mk else "none"})')
        mw = re.search(r'test hook: welcome: exit (\d+): (\d+) line', text)
        res(mw is not None and mw.group(1) == '0' and mw.group(2) != '0', f'the greeting names the release ({mw.group(0) if mw else "none"})')
        mp = re.search(r'test hook: glassine-drive plan onto disk (\d+): exit (\d+)', text)
        res(mp is not None and mp.group(2) == '0', f'glassine-drive plan onto the NVMe disk ({mp.group(0) if mp else "none"})')
        mc = re.search(r'test hook: the plan\'s settings: (.*)', text)
        res(mc is not None and f'language = {LANGUAGE};' in mc.group(1) and f'keyboard = {KEYBOARD};' in mc.group(1),
            f'glassine-drive plan gives the installer the session\'s language and keyboard ({mc.group(0) if mc else "none"})')
    else:
        mt = re.search(r'test hook: settings (\S+) (\S+): ', text)
        res(mt is not None and mt.groups() == (LANGUAGE, KEYBOARD), f'the session takes the language and keyboard without asking ({mt.group(0) if mt else "none"})')
        md = re.search(r'test hook: the desktop is up: sway (\d+), shell (\d+), user (\S*)', text)
        res(md is not None and md.group(1) != '0' and md.group(2) != '0' and md.group(3) == 'live', f'the live desktop is up: the compositor and the shell run for the live user ({md.group(0) if md else "none"})')
        mk = re.search(r'test hook: the desktop\'s keyboard layout: (\S+)', text)
        res(mk is not None and mk.group(1) == KEYBOARD, f'the desktop\'s keyboard layout is the chosen one ({mk.group(0) if mk else "none"})')
        mg = re.search(r"test hook: the live user's groups: (.*)", text)
        res(mg is not None and 'wheel' in mg.group(1).split(), f'the live user is in group wheel ({mg.group(1) if mg else "none"})')
        mn = re.search(r'test hook: live may add a connection: exit (\d+)', text)
        res(mn is not None and mn.group(1) == '0', f'polkit lets the live user add a NetworkManager connection ({mn.group(0) if mn else "none"})')
        mr = re.search(r'test hook: live as root without a password: exit (\d+)', text)
        res(mr is not None and mr.group(1) != '0', f'wheel does not make the live user root without a password ({mr.group(0) if mr else "none"})')
        mh = re.search(r'test hook: live runs the installer helper: (\d+) password asks', text)
        res(mh is not None and mh.group(1) == '0', f'the live user runs the installer helper through doas without a password ({mh.group(0) if mh else "none"})')
        ml = re.search(r'test hook: lspci: exit (\d+)', text)
        res(ml is not None and ml.group(1) == '0', f'lspci is in the live system ({ml.group(0) if ml else "none"})')
        res('test hook: the first-run setup ran: no' in text, 'the first-run setup did not run in the live session')
        res('window: steps: done' in text and 'FAILED' not in text, 'the installer\'s screens were pressed through to the install (every step ok)')
        for sc in ('start', 'reach', 'check', 'plan', 'confirm'):
            res(f'(screen {sc})' in text, f'the window showed the {sc} screen')
        res('window: not followed' not in text, 'the window followed no link out of the installer\'s own pages')
        me = re.search(r'test hook: the install ended: (.*)', text)
        res(me is not None and '"outcome": "complete"' in me.group(1), f'the install, run by the session, ended complete ({me.group(1)[:120] if me else "none"})')
        if args.mode == 'window-cut':
            res('test hook: a session after a cut: the install is resumed from its record' in text and 'test hook: the install ended' in text,
                'after the cut the drive started again and the window resumed the install from its record')
        if args.mode == 'window-kill':
            res('test hook: the window was killed' in text, 'the window was killed while the install ran, and the install ended complete anyway')
        m3 = re.match(r'(.*)(0)', 'install ended 0') if me is not None and '"outcome": "complete"' in me.group(1) else None
    m = re.search(r'test hook: the installer runs from disk: (\d+) (\S+)', text)
    res(m is not None and m.group(2) == 'executable', f'the installer names the drive as the disk it runs from ({m.group(0) if m else "none"})')
    m2 = re.search(r'test hook: a plan onto the drive: exit (\d+): (.*)', text)
    res(m2 is not None and m2.group(1) != '0' and 'runs from' in m2.group(2), f'a plan onto the drive is refused ({m2.group(0) if m2 else "none"})')
    if args.mode == 'install':
        m3 = re.search(r'test hook: install on disk (\d+): exit (\d+)', text)
    res(m3 is not None and m3.group(2) == '0', f'the session installed on the NVMe disk ({m3.group(0) if m3 else "no install"})')

    # 2. the drive afterwards
    res(range_sha(drive, eoff, esize) == esp_before, 'the drive\'s boot partition is byte for byte as before the start')
    l = T.loop(drive, datap)
    try:
        os.makedirs('/d', exist_ok=True)
        T.sh('mount', '-t', 'ext4', '-o', 'ro,noload', l, '/d')
        try:
            rels = list(Path('/d/release').iterdir())
            doc = json.loads((rels[0] / 'release.json').read_text())
            b = doc['artifacts']['base']
            res(T.sha(rels[0] / b['file']) == b['sha256'], 'the drive\'s pool image is unchanged')
            recs = sorted(Path('/d/records').glob('*/record.json'))
            res(len(recs) == 1, f'the installation record on the drive: {[str(r.relative_to("/d")) for r in recs]}')
        finally:
            T.sh('umount', '/d')
    finally:
        T.sh('losetup', '-d', l)
    if m3 is None or m3.group(2) != '0':
        return finish(T)

    # 3. the installed disk alone
    t = R.gpt(disk)
    dby = {e[6]: e for e in t}
    if not res(all(p in dby for p in ('glassine-boot', 'glassine-system', 'glassine-userdata')), f'the installed partitions: {[e[6] for e in t]}'):
        return finish(T)
    bootp = dby['glassine-boot']
    sr = T.fat_get(cw, f'{disk}@@{bootp[4] * 512}', 'glassine/settings.rec')
    srl = dict(T.record_lines(sr)) if sr else {}
    res(srl.get('language') == LANGUAGE and srl.get('keyboard') == KEYBOARD, f'the installed boot partition\'s settings record: {srl}')
    lr = T.loader_record(cw, disk, bootp)
    kid = lr.get('default', '')
    n = T.console_on(R, cw, disk, bootp, f'glassine/sets/{kid}', 'default')
    res(n >= 1, f'the console on the installed set {kid}, the loader record made again in {n} slot(s)')
    arts = doc['artifacts']
    krel, base_id = arts['kernel'].get('release', ''), arts['base']['base']
    rc, text = T.boot_set(args, cw, 1, disk, None, None, '', vars_fd)
    res(f'START_KERNEL {kid} ' in text, f'boot 1: from the disk alone, the loader started the installed set {kid}')
    res('first deployment' in text and 'selected' in text, 'boot 1: the first start selected the first deployment')
    res(rc == 0, f'boot 1: rebooted by itself (qemu exit {rc})')
    dep = T.disk_check(1, disk, dby, base_id, krel, None)
    rc, text = T.boot_set(args, cw, 2, disk, None, None, '', vars_fd, until='glassine-deploy-accept: checking', then=args.accept_wait, shot=cw / 'installed.ppm')
    if (cw / 'installed.ppm').exists():
        w, h, other = ppm_png(cw / 'installed.ppm', cw / 'installed-first-run.png')
        res(w >= 640 and other >= 0.01, f'screenshot installed-first-run.png (the installed system after its second start, before the power button): {w}x{h}, {other * 100:.1f} % not background')
    else:
        res(False, 'no screenshot of the installed system')
    res(f'deployment {dep}' in text and 'switch_root' in text, f'boot 2: the initramfs started deployment {dep}')
    res(rc == 0, f'boot 2: powered off by its power button (qemu exit {rc})')
    ma = re.search(r'glassine-settings: language (\S+) \((\S+)\), keyboard (\S+) \((\S+)\) applied', text)
    res(ma is not None and ma.group(1) == LANGUAGE and ma.group(3) == KEYBOARD and ma.group(4).endswith(f'/{KEYBOARD}.bmap.gz'),
        f'boot 2: the chosen language and keyboard applied ({ma.group(0) if ma else "none"})')
    failed = sorted(set(re.findall(r'ERROR: (\S+) failed to start', text)))
    res(not {'glassine-settings', 'loadkmap'} & set(failed), f'boot 2: glassine-settings and loadkmap started ({failed})')
    T.disk_check(2, disk, dby, base_id, krel, dep)
    settings_check(disk, dby['glassine-userdata'], dep, T)
    setup_run(args, cw, disk, dby['glassine-userdata'], dep, vars_fd, T)
    res(T.fat_get(cw, f'{disk}@@{bootp[4] * 512}', 'glassine/settings.rec') is None,
        'after boot 2: the settings record is gone from the boot partition (one-shot), the values kept in /etc')
    return finish(T)


SETUP_SCRIPT = r"""#!/bin/sh
# test-installer-drive-qemu's setup run (GlassineOS/shell spec 018): markers on the console
# about the installed system's first-run setup, from a background job (a local.d script
# must return)
setsid sh -c '
say() { echo "qtest-setup: $*" > /dev/console; }
n=0
while [ $n -lt 480 ]; do
    pidof glassine-setup >/dev/null 2>&1 && break
    sleep 2; n=$((n + 2))
done
sleep 20
say "setup after $n s: $(pidof glassine-setup >/dev/null 2>&1 && echo up || echo down) needs=$(tr "\n" , < /run/glassine-setup.needs 2>/dev/null)"
for l in $(/usr/bin/glassine-setup --prefill 2>/dev/null); do say "prefill: $l"; done
/usr/bin/glassine-setup --render /etc/qtest-setup-keyboard.png --step keyboard --theme white >/dev/null 2>&1
say "render: exit $?"
say "done"
' </dev/null >/dev/null 2>&1 &
"""


def setup_run(args, cw, disk, datap, dep, vars_fd, T):
    """The installed system's first-run setup (shell spec 018): a start of the installed disk
    with a marker script in its upper layer. The setup is running, still asks for the
    language and the keyboard layout, and has the session's answers (the drive's language and
    layout) selected; the keyboard step as the real system draws it is kept as a picture."""
    res = T.res
    T.upper(disk, datap, dep, {'etc/local.d/qtest-setup.start': (SETUP_SCRIPT.encode(), 0o755),
                               'etc/runlevels/default/local': ('->', '/etc/init.d/local')})
    ppm = cw / 'setup.ppm'
    try:
        rc, text = T.boot_set(args, cw, 3, disk, None, None, '', vars_fd, until='qtest-setup: done', then=3, shot=ppm)
    finally:
        png = None
        l = T.loop(disk, datap)
        try:
            os.makedirs('/u', exist_ok=True)
            T.sh('mount', '-t', 'ext4', '-o', 'ro,noload', l, '/u')
            try:
                f = Path(f'/u/media/glassine/deployments/{dep}/switch/etc/qtest-setup-keyboard.png')
                if f.is_file():
                    png = f.read_bytes()
            finally:
                T.sh('umount', '/u')
        finally:
            T.sh('losetup', '-d', l)
        T.upper(disk, datap, dep, drop=('etc/local.d/qtest-setup.start', 'etc/qtest-setup-keyboard.png'))
    marks = [x.split('qtest-setup:', 1)[1].strip() for x in text.splitlines() if 'qtest-setup:' in x]
    for m in marks:
        print('    setup: ' + m, flush=True)
    sess = next((m for m in marks if m.startswith('setup after')), '')
    res('qtest-setup: done' in text, 'installed system: the setup marker script ran to its end')
    res('up needs=' in sess and 'system' in sess, f'installed system: the first-run setup is running and still asks the system steps ({sess})')
    pre = dict(m[len('prefill: '):].split('=', 1) for m in marks if m.startswith('prefill: ') and '=' in m)
    res(pre.get('language') == LANGUAGE and pre.get('layout') == KEYBOARD,
        f'installed system: the setup opens with the drive\'s language and layout selected ({pre.get("language")}, {pre.get("layout")})')
    res('keyboard' in pre.get('steps', '').split(',') and 'location' in pre.get('steps', '').split(','),
        f'installed system: the Location and Keyboard steps are still shown ({pre.get("steps")})')
    res(png is not None and png[:8] == b'\x89PNG\r\n\x1a\n', 'installed system: the Keyboard step drawn from the installed state (installed-setup-keyboard.png)')
    if png:
        (cw / 'installed-setup-keyboard.png').write_bytes(png)
    if ppm.exists():
        w, h, other = ppm_png(ppm, cw / 'installed-setup.png')
        res(w >= 640 and other >= 0.01, f'screenshot installed-setup.png (the installed system\'s first-run setup on the screen): {w}x{h}, {other * 100:.1f} % not background')


def settings_check(disk, datap, dep, T):
    """The installed system's /etc (deployment dep's upper layer on userdata): the console
    keymap and the language chosen in the session, once applied."""
    res = T.res
    l = T.loop(disk, datap)
    try:
        os.makedirs('/u', exist_ok=True)
        T.sh('mount', '-t', 'ext4', '-o', 'ro,noload', l, '/u')
        try:
            etc = Path(f'/u/media/glassine/deployments/{dep}/switch/etc')
            def text(rel):
                f = etc / rel
                return f.read_text() if f.is_file() else ''
            km, loc, done = text('conf.d/loadkmap'), text('profile.d/glassine-locale.sh'), text('glassine/settings-applied')
            res(f'KEYMAP="/usr/share/bkeymaps/{KEYBOARD}/{KEYBOARD}.bmap.gz"' in km, f'the installed /etc/conf.d/loadkmap: {km.strip()!r}')
            res('export LANG=de_DE.UTF-8' in loc, f'the installed /etc/profile.d/glassine-locale.sh: {loc.strip()!r}')
            res(done == f'language={LANGUAGE}\nkeyboard={KEYBOARD}\n', f'the installed /etc/glassine/settings-applied: {done!r}')
        finally:
            T.sh('umount', '/u')
    finally:
        T.sh('losetup', '-d', l)


def finish(T):
    for p in Path(sys.argv[sys.argv.index('--work') + 1]).glob('*.img'):
        p.unlink()
    print(f'test-installer-drive-qemu: {len(T.FAILS)} failed' + ''.join(f'\n  {f}' for f in T.FAILS), flush=True)
    sys.exit(1 if T.FAILS else 0)


if __name__ == '__main__':
    main()
