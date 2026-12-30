#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""The armv7 QEMU run's computer (test/qemu-recovery-armv7.sh, "deploy"), over the
virtio-serial port, against a recovery whose eMMC has an MBR: what may never be armed
for writing is refused (below sector 38912, the two boot partitions, the boot areas),
the deployments are found by the partitions' identities, select, rollback and reset run
through the real glassine-deploy, DIAG answers, and nothing before the system partition
changes. Then it says nothing more: the recovery's idle time must restart it.
usage: client-armv7.py SOCKET P1 P1N P2 P2N P3 SECTORS   (sectors of 512)
"""
import hashlib, importlib.util, os, sys

spec = importlib.util.spec_from_file_location('cr', os.path.join(os.path.dirname(__file__), 'client-recovery.py'))
cr = importlib.util.module_from_spec(spec)
spec.loader.exec_module(cr)
ask, confirmed, qt, records = cr.ask, cr.confirmed, cr.qt, cr.records
ARM = 5

p1, p1n, p2, p2n, p3, total = map(int, sys.argv[2:8])
s = cr.connect(sys.argv[1])
s.settimeout(900)
st, _, t = ask(s, cr.LIST)
disks = {l.split()[2]: int(l.split()[1]) for l in t.decode().splitlines() if l.startswith('disk ')}
qt(st == 0 and set(disks) == {'mmcblk0', 'mmcblk0boot0', 'mmcblk0boot1'}, f'the disks: the eMMC and its boot areas ({" ".join(sorted(disks))})')
emmc = disks['mmcblk0']


def h(name, first, n):
    st, sha, _ = ask(s, cr.HASH, disks[name], first * 512, n * 512)
    if st:
        raise SystemExit(f'QTEST FAIL HASH {name} {first}: status {st}')
    return sha


def kept():
    return h('mmcblk0', 0, p3), h('mmcblk0boot0', 0, 2048), h('mmcblk0boot1', 0, 2048)


before = kept()
for first, n, disk, word, what in (
        (0, 8, 'mmcblk0', b'below sector 38912', 'the first sectors'),
        (38904, 16, 'mmcblk0', b'below sector 38912', 'across sector 38912'),
        (p1, 8, 'mmcblk0', b'mmcblk0p1, a boot partition', 'boot partition 1'),
        (p2 + p2n - 8, 8, 'mmcblk0', b'mmcblk0p2, a boot partition', 'the end of boot partition 2'),
        (38912, total - 38912, 'mmcblk0', b'a boot partition', 'everything from sector 38912'),
        (0, total, 'mmcblk0', b'below sector 38912', 'the whole eMMC'),
        (0, 8, 'mmcblk0boot0', b'boot area', 'boot area 0'),
        (0, 8, 'mmcblk0boot1', b'boot area', 'boot area 1')):
    st, _, t = ask(s, ARM, payload=f'range {disk} {first * 512} {n * 512}\n'.encode(), version=2)
    qt(st != 0 and word in t, f'ARM of {what} is refused (status {st}: {t.decode().strip()!r})')
st, _, t = ask(s, cr.LIST, version=2)
qt(b'writes off' in t, 'nothing is armed after the refusals')


def status():
    st, _, t = ask(s, cr.STATUS)
    t = t.decode()
    rec = records(t, 'status')
    return st, t, (rec[0] if rec else {}), {d['id']: d for d in records(t, 'deployment')}


st, t, rec, deps = status()
qt(st == 0 and '\nstatus-exit 0\n' in t and rec.get('current') == 'A' and rec.get('previous') == 'B'
   and set(deps) == {'A', 'B', 'C'}, f'STATUS finds the deployments on the MBR partitions (current {rec.get("current")}, {sorted(deps)})')
st, _, t = confirmed(s, b'action select\nid C\n')
_, _, rec, _ = status()
qt(st == 0 and rec.get('candidate') == 'C', f'select C: the candidate ({t.decode().strip()[-100:]!r})')
st, _, t = confirmed(s, b'action rollback\n')
_, _, rec, _ = status()
qt(st == 0 and rec.get('candidate') == 'B', f'rollback: B is the candidate ({t.decode().strip()[-100:]!r})')
st, _, t = confirmed(s, b'action reset\n')
_, _, rec, deps = status()
new = rec.get('candidate', '')
qt(st == 0 and new not in ('', 'A', 'B', 'C') and new in deps and rec.get('current') == 'A',
   f'reset: a new deployment, the candidate ({t.decode().strip()[-160:]!r})')
st, sha, b = ask(s, cr.DIAG)
qt(st == 0 and hashlib.sha256(b).digest() == sha and len(b) > 100, f'DIAG: {len(b)} bytes with their sha256')
st, _, t = ask(s, ARM, payload=f'range mmcblk0 {p3 * 512} 4096\n'.encode(), version=2)
qt(st != 0, f'after a DEPLOY, ARM is refused (status {st})')
qt(kept() == before, 'HASH: the eMMC before the system partition and both boot areas unchanged')
s.close()
sys.exit(1 if cr.fails else 0)
