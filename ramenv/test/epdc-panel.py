#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""glassine-epdc-panel without a display (--sim; test-recovery-armv7.sh): it speaks
glassine-epdd's frame protocol, puts a surface on the panel turned as glassine-rscreen's
touch mapping expects (to_surface), drives a whole frame full and rectangles partial,
answers DONE after the update, and ignores rectangles and buffers that don't fit.
usage: epdc-panel.py PANEL-BINARY   (exit 0 = all passed)
"""
import array, mmap, os, re, socket, struct, subprocess, sys, tempfile, time

HELLO, BUF, FRAME, DONE = 6, 1, 2, 4
# struct glassine_epd_msg (glassine-epd-proto.h), MAXRECT rectangles
src = open(os.path.join(os.path.dirname(__file__), '../epdc/include/glassine/glassine-epd-proto.h')).read()
VERSION = int(re.search(r'#define GLASSINE_EPD_PROTO_VERSION +(\d+)', src).group(1))
head = struct.Struct('<8I')
fails = 0


def check(c, what):
    global fails
    print(('ok   ' if c else 'FAIL ') + what)
    fails += not c


def probe(binary, d):
    """the message's size and field order, from the header itself"""
    c = os.path.join(d, 'p.c')
    open(c, 'w').write('''#include <stdio.h>
#include <stddef.h>
#include <glassine/glassine-epd-proto.h>
int main(void) { struct glassine_epd_msg m; (void)m;
#define O(f) printf(#f " %zu\\n", offsetof(struct glassine_epd_msg, f))
O(type); O(id); O(seq); O(width); O(height); O(stride); O(offset); O(nrect); O(rect);
printf("size %zu\\n", sizeof m); return 0; }''')
    inc = os.path.join(os.path.dirname(os.path.abspath(__file__)), '../epdc/include')
    subprocess.run(['cc', '-I', inc, '-o', c[:-2], c], check=True)
    out = subprocess.run([c[:-2]], check=True, capture_output=True, text=True).stdout
    return {k: int(v) for k, v in (l.split() for l in out.splitlines())}


def main():
    binary = sys.argv[1]
    with tempfile.TemporaryDirectory() as d:
        at = probe(binary, d)

        def msg(rects=(), **f):
            b = bytearray(at['size'])
            f.setdefault('nrect', len(rects))
            for k, v in f.items():
                struct.pack_into('<I', b, at[k], v)
            for i, r in enumerate(rects):
                struct.pack_into('<4i', b, at['rect'] + 16 * i, *r)
            return bytes(b)

        def field(b, k):
            return struct.unpack_from('<I', b, at[k])[0]

        for rot in ('cw', 'ccw', 'none'):
            pw, ph = 96, 64
            sw, sh = (ph, pw) if rot != 'none' else (pw, ph)
            conf, sock, sim = (os.path.join(d, n + rot) for n in ('conf', 'sock', 'sim'))
            open(conf, 'w').write(f'panel_width={pw}\npanel_height={ph}\nrotation={rot}\nbackend=mxc-epdc\n')
            p = subprocess.Popen([binary, '-c', conf, '-s', sock, '--sim', sim], stderr=subprocess.PIPE, text=True)
            try:
                for _ in range(100):
                    if os.path.exists(sock):
                        break
                    time.sleep(0.05)
                s = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
                s.settimeout(5)
                s.connect(sock)
                s.send(msg(type=HELLO, id=VERSION))
                check(field(s.recv(4096), 'type') == HELLO, f'{rot}: HELLO answered')
                fd = os.memfd_create('surface')
                os.ftruncate(fd, sw * sh * 4)
                m = mmap.mmap(fd, sw * sh * 4)

                def paint(u, v, g):
                    m[(v * sw + u) * 4:(v * sw + u) * 4 + 4] = bytes((g, g, g, 255))

                # where rscreen's to_surface puts panel pixel (x, y): the inverse is checked
                def at_panel(u, v):
                    if rot == 'cw':
                        return v, ph - 1 - u
                    if rot == 'ccw':
                        return pw - 1 - v, u
                    return u, v
                marks = {(0, 0): 10, (sw - 1, 0): 50, (0, sh - 1): 90, (5, 7): 130}
                m[:] = b'\xff' * len(m)
                for (u, v), g in marks.items():
                    paint(u, v, g)
                s.sendmsg([msg(type=BUF, width=sw, height=sh, stride=sw * 4)],
                          [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array('i', [fd]))])

                def frame(seq, rects=()):
                    s.send(msg(rects, type=FRAME, id=1, seq=seq))
                    r = s.recv(4096)
                    return field(r, 'type') == DONE and field(r, 'seq') == seq

                def panel():
                    data = open(sim, 'rb').read()
                    return data[data.index(b'255\n') + 4:]

                check(frame(1), f'{rot}: a whole frame is answered with DONE')
                px = panel()
                check(all(px[y * pw + x] == g for (u, v), g in marks.items() for x, y in [at_panel(u, v)]),
                      f'{rot}: every mark where rscreen\'s touch mapping has it')
                check(sum(1 for b in px if b != 255) == len(marks), f'{rot}: nothing else drawn')
                for u in range(3, 13):
                    for v in range(20, 24):
                        paint(u, v, 0)
                paint(30, 40, 0)   # outside the rectangle: must not appear
                check(frame(2, [(3, 20, 10, 4)]), f'{rot}: a rectangle is answered with DONE')
                px = panel()
                dark = {(x, y) for y in range(ph) for x in range(pw) if px[y * pw + x] == 0}
                check(dark == {at_panel(u, v) for u in range(3, 13) for v in range(20, 24)},
                      f'{rot}: the rectangle, and only it, updated')
                check(frame(3, [(-1, 0, 5, 5), (0, 0, sw + 1, 1), (sw, 0, 1, 1), (0, 0, 2**31 - 1, 2**31 - 1)]),
                      f'{rot}: rectangles outside the surface: DONE, no crash')
                s.close()
            finally:
                p.terminate()
                log = p.communicate(timeout=10)[1]
            ups = [l.split('update ')[1] for l in log.splitlines() if 'update ' in l]
            check(len(ups) == 2 and ups[0] == f'0 0 {pw} {ph} full' and ups[1].endswith('partial'),
                  f'{rot}: one full and one partial update ({ups})')
    print(f'epdc-panel: {fails} failed')
    return 1 if fails else 0


sys.exit(main())
