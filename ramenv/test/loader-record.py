#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""A boot partition with a loader record, for the start count's runs of
qemu-recovery.sh and qemu-recovery-armv7.sh (GlassineOS/boot docs/boot-partition.md, "The raw form").

  loader-record.py make IMAGE OFFSET SIZE UNMARKED|bad   writes it into IMAGE at OFFSET
  loader-record.py check BEFORE AFTER OFFSET SIZE        AFTER is BEFORE with one new record:
        the slot that was not in use holds seq + 1 and unmarked=0, every other key and
        every other byte is as it was
  loader-record.py slots A B UNMARKED|bad                the two slots as files (the FAT form)
  loader-record.py slot OLD NEW                          NEW is the record after OLD, as above
  loader-record.py reboot SOCKET                         asks the recovery for the normal start
"""
import hashlib, socket, struct, sys, time, zlib

SLOT, REC = 16384, 65536
T = 4096


def record(seq, unmarked):
    body = (f'format=1\nseq={seq}\nrequest=\nunmarked={unmarked}\nstarted=\nstarted_why=default\n'
            'display=epd-fw\nparent_cmdline=no\nother=android\n').encode()
    r = body + b'check=' + hashlib.sha256(body).hexdigest().encode() + b'\n'
    return r + b'\n' * (SLOT - len(r))


def table(size):
    b = b'GLREGION' + struct.pack('<IIQ', 1, 2, size) + bytes(40)
    for name, off, n in ((b'record', REC, 2 * SLOT), (b'loader', 1 << 20, 1 << 20)):
        e = name.ljust(32, b'\0') + struct.pack('<QQI', off, n, 0)
        b += e + struct.pack('<I', zlib.crc32(e)) + bytes(8)
    b = b.ljust(T - 4, b'\0')
    return b + struct.pack('<I', zlib.crc32(b))


def slot(b):
    head, _, tail = b.rstrip(b'\n').rpartition(b'\n')
    assert tail == b'check=' + hashlib.sha256(head + b'\n').hexdigest().encode(), 'a slot is not valid'
    return dict(l.split('=', 1) for l in head.decode().split('\n'))


def main():
    op, a = sys.argv[1], sys.argv[2:]
    if op == 'make':
        off, size = int(a[1]), int(a[2])
        p = bytearray(size)
        p[:T] = p[size - T:] = table(size)
        if a[3] == 'bad':
            p[REC:REC + 2 * SLOT] = b'x' * (2 * SLOT)
        else:
            p[REC:REC + 2 * SLOT] = record(549, 2) + record(550, a[3])
        with open(a[0], 'r+b') as f:
            f.seek(off)
            f.write(p)
    elif op == 'check':
        off, size = int(a[2]), int(a[3])
        x, y = open(a[0], 'rb').read(), open(a[1], 'rb').read()
        s = off + REC
        assert len(x) == len(y) and x[:s] == y[:s] and x[s + SLOT:] == y[s + SLOT:], 'bytes outside the spare slot changed'
        old, new = slot(x[s + SLOT:s + 2 * SLOT]), slot(y[s:s + SLOT])
        old.update(seq='551', unmarked='0')
        assert new == old, f'the new record: {new}'
    elif op == 'slots':
        bad = a[2] == 'bad'
        for f, seq, n in ((a[0], 549, 2), (a[1], 550, a[2])):
            with open(f, 'wb') as o:
                o.write(b'x' * SLOT if bad else record(seq, n))
    elif op == 'slot':
        old, new = slot(open(a[0], 'rb').read()), slot(open(a[1], 'rb').read())
        old.update(seq='551', unmarked='0')
        assert new == old, f'the new record: {new}'
    elif op == 'reboot':
        c = socket.socket(socket.AF_UNIX)
        for _ in range(300):
            try:
                c.connect(a[0])
                break
            except OSError:
                time.sleep(0.2)
        # a request (docs/ramenv.md); sent again until the recovery answers
        c.settimeout(5)
        for _ in range(60):
            c.sendall(b'GRRQ' + struct.pack('<HHIIQQ', 1, 4, 7, 0, 0, 0))
            try:
                if c.recv(4) == b'GRRS':
                    return
            except socket.timeout:
                pass
        sys.exit('no answer to the reboot')


main()
