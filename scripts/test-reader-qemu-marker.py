# SPDX-License-Identifier: GPL-2.0-or-later
# The process that has to live through a hibernate in scripts/test-reader-qemu.sh's
# hibernate part, run in the guest: what it holds exists in its memory only, or through
# its open files. Every half second it counts, appends the count to DIR/marker.log
# (opened once, at the start) and reads a token from a file that is already deleted.
# /run/qtest-marker holds the last state; SIGUSR1 makes it hash its memory again.
import hashlib
import os
import signal
import sys
import time

MIB = 96
blob = os.urandom(MIB << 20)  # doesn't compress: the image holds it
want = hashlib.sha256(blob).digest()
token = os.urandom(32)
with open('/run/qtest-token', 'w+b') as f:
    f.write(token)
    f.flush()
    gone = os.open('/run/qtest-token', os.O_RDONLY)
os.unlink('/run/qtest-token')
log = open(os.path.join(sys.argv[1], 'marker.log'), 'w', buffering=1)
ask = []
signal.signal(signal.SIGUSR1, lambda *a: ask.append(1))
count, asked, memory = 0, 0, 'unasked'
while True:
    count += 1
    log.write(f'{count}\n')
    kept = os.pread(gone, 32, 0) == token
    if ask:
        ask.pop()
        asked += 1
        memory = 'ok' if hashlib.sha256(blob).digest() == want else 'changed'
    with open('/run/qtest-marker.new', 'w') as f:
        f.write(f'{os.getpid()} {count} {"ok" if kept else "lost"} {asked} {memory}\n')
    os.replace('/run/qtest-marker.new', '/run/qtest-marker')
    time.sleep(0.5)
