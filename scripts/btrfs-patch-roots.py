#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-or-later
"""btrfs-patch-roots.py IMAGE NAME=UUID,STRANSID ... : make subvolumes of an unmounted
btrfs image "received".

mkfs.btrfs --rootdir --subvol ro:DIR makes a read-only subvolume with no received UUID.
A pool image needs the received UUID of the stream the subvolume stands for (later bases
arrive as deltas against it, found by that UUID), and only the kernel's receive sets it:
on a mounted file system, with the clock and the transaction counters of the moment. This
sets it offline, so that the image stays byte-reproducible (scripts/pool-image,
docs/artifacts.md "Reproducible base"):

  - in the subvolume's root item: received_uuid, stransid (the stream's transid),
    rtransid (= the item's generation), stime and rtime (= its otime, which mkfs wrote);
  - in the UUID tree: the UUID_KEY_RECEIVED_SUBVOL entry the kernel's receive adds, which
    btrfs-progs' receive uses to find a delta's parent.

NAME is the subvolume's own name (its ROOT_BACKREF), unique in the file system. Only what
mkfs.btrfs writes is handled: one device, crc32c, a UUID tree that is one leaf, the root
tree's blocks in a chunk of any profile (every copy is written). Each block written gets
its checksum again. Anything else is refused, nothing written.
"""
import struct, sys

SB = 0x10000
ROOT_ITEM, ROOT_BACKREF, CHUNK_ITEM = 132, 144, 228
UUID_KEY_RECEIVED = 252
UUID_TREE = 9


def crc32c_table():
    t = []
    for i in range(256):
        c = i
        for _ in range(8):
            c = (c >> 1) ^ 0x82F63B78 if c & 1 else c >> 1
        t.append(c)
    return t


T = crc32c_table()


def crc32c(b):
    c = 0xFFFFFFFF
    for x in b:
        c = T[(c ^ x) & 0xFF] ^ (c >> 8)
    return c ^ 0xFFFFFFFF


class Image:
    def __init__(self, path):
        self.f = open(path, 'r+b')
        self.f.seek(SB)
        sb = self.f.read(4096)
        if sb[64:72] != b'_BHRfS_M':
            raise SystemExit('not a btrfs image')
        if struct.unpack_from('<H', sb, 196)[0] != 0:
            raise SystemExit('checksum type is not crc32c')
        if struct.unpack_from('<Q', sb, 136)[0] != 1:
            raise SystemExit('more than one device')
        self.sb = sb
        self.root, self.chunk_root = struct.unpack_from('<QQ', sb, 80)
        self.nodesize = struct.unpack_from('<I', sb, 148)[0]
        n = struct.unpack_from('<I', sb, 160)[0]
        self.chunks = []
        a = sb[811:811 + n]
        o = 0
        while o < n:
            o += 17
            o = self.add_chunk(struct.unpack_from('<Q', a, o - 8)[0], a, o)
        for k, d in self.items(self.chunk_root):
            if k[1] == CHUNK_ITEM:
                self.add_chunk(k[2], d, 0, add=True)

    def add_chunk(self, logical, d, o, add=True):
        length, = struct.unpack_from('<Q', d, o)
        ns, = struct.unpack_from('<H', d, o + 44)
        st = [struct.unpack_from('<Q', d, o + 48 + 32 * i + 8)[0] for i in range(ns)]
        if not any(c[0] == logical for c in self.chunks):
            self.chunks.append((logical, length, st))
        return o + 48 + 32 * ns

    def phys(self, logical):
        for s, ln, st in self.chunks:
            if s <= logical < s + ln:
                return [p + logical - s for p in st]
        raise SystemExit(f'logical {logical} is in no chunk')

    def read(self, logical):
        self.f.seek(self.phys(logical)[0])
        b = self.f.read(self.nodesize)
        if struct.unpack_from('<I', b, 0)[0] != crc32c(b[32:]):
            raise SystemExit(f'block {logical}: bad checksum')
        if struct.unpack_from('<Q', b, 48)[0] != logical:
            raise SystemExit(f'block {logical}: wrong bytenr')
        return bytearray(b)

    def write(self, logical, b):
        struct.pack_into('<I', b, 0, crc32c(bytes(b[32:])))
        b[4:32] = bytes(28)
        for p in self.phys(logical):
            self.f.seek(p)
            self.f.write(b)

    def leaves(self, logical):
        """(logical, block) of every leaf under the tree block at LOGICAL."""
        b = self.read(logical)
        n, level = struct.unpack_from('<IB', b, 96)
        if level == 0:
            yield logical, b
            return
        for i in range(n):
            ptr, = struct.unpack_from('<Q', b, 101 + 33 * i + 17)
            yield from self.leaves(ptr)

    def items(self, logical):
        for lg, b in self.leaves(logical):
            for i in range(struct.unpack_from('<I', b, 96)[0]):
                o = 101 + 25 * i
                k = struct.unpack_from('<QBQ', b, o)
                off, size = struct.unpack_from('<II', b, o + 17)
                yield k, bytes(b[101 + off:101 + off + size])


def main(argv):
    if len(argv) < 3:
        raise SystemExit(__doc__)
    img = Image(argv[1])
    want = {}
    for a in argv[2:]:
        name, _, rest = a.partition('=')
        u, _, st = rest.partition(',')
        h = u.replace('-', '')
        if len(h) != 32 or not st.isdigit():
            raise SystemExit(f'{a}: NAME=UUID,STRANSID')
        want[name.encode()] = (bytes.fromhex(h), int(st))
    # the subvolume ids, by name
    ids = {}
    for k, d in img.items(img.root):
        if k[1] == ROOT_BACKREF:
            nl, = struct.unpack_from('<H', d, 16)
            nm = d[18:18 + nl]
            if nm in want:
                if nm in ids:
                    raise SystemExit(f'{nm!r}: more than one subvolume of that name')
                ids[nm] = k[0]
    for nm in want:
        if nm not in ids:
            raise SystemExit(f'{nm!r}: no such subvolume')
    # the root items, patched in their leaves; the UUID tree's root from its own item
    uuid_root = None
    todo = []
    for lg, b in img.leaves(img.root):
        for i in range(struct.unpack_from('<I', b, 96)[0]):
            o = 101 + 25 * i
            k = struct.unpack_from('<QBQ', b, o)
            off, size = struct.unpack_from('<II', b, o + 17)
            if k[1] == ROOT_ITEM and k[0] == UUID_TREE:
                uuid_root, = struct.unpack_from('<Q', b, 101 + off + 176)
            for nm, sid in ids.items():
                if k[1] == ROOT_ITEM and k[0] == sid:
                    if size != 439:
                        raise SystemExit(f'root item of {nm!r} is {size} bytes, not 439')
                    todo.append((lg, b, 101 + off, nm, sid))
    if uuid_root is None:
        raise SystemExit('no UUID tree')
    for lg, b, d, nm, sid in todo:
        u, st = want[nm]
        gen, = struct.unpack_from('<Q', b, d + 160)
        otime = bytes(b[d + 339:d + 351])
        b[d + 279:d + 295] = u                       # received_uuid
        struct.pack_into('<Q', b, d + 311, st)       # stransid
        struct.pack_into('<Q', b, d + 319, gen)      # rtransid
        b[d + 351:d + 363] = otime                   # stime
        b[d + 363:d + 375] = otime                   # rtime
    written = {}
    for lg, b, *_ in todo:
        written[lg] = b
    for lg, b in written.items():
        img.write(lg, b)
    # the UUID tree: one leaf; the received entries, in key order
    b = img.read(uuid_root)
    n, level = struct.unpack_from('<IB', b, 96)
    if level != 0:
        raise SystemExit('the UUID tree is not one leaf')
    items = []
    for i in range(n):
        o = 101 + 25 * i
        k = struct.unpack_from('<QBQ', b, o)
        off, size = struct.unpack_from('<II', b, o + 17)
        items.append((k, bytes(b[101 + off:101 + off + size])))
    for nm, sid in ids.items():
        u, _ = want[nm]
        k = (struct.unpack_from('<Q', u, 0)[0], UUID_KEY_RECEIVED, struct.unpack_from('<Q', u, 8)[0])
        if any(x[0] == k for x in items):
            raise SystemExit(f'{nm!r}: the UUID tree has {k} already')
        items.append((k, struct.pack('<Q', sid)))
    items.sort(key=lambda x: x[0])
    need = 101 + 25 * len(items) + sum(len(d) for _, d in items)
    if need > img.nodesize:
        raise SystemExit('the UUID tree leaf is full')
    blk = bytearray(b[:101])
    struct.pack_into('<I', blk, 96, len(items))
    blk += bytes(img.nodesize - 101)
    end = img.nodesize - 101
    for i, (k, d) in enumerate(items):
        end -= len(d)
        blk[101 + end:101 + end + len(d)] = d
        struct.pack_into('<QBQII', blk, 101 + 25 * i, k[0], k[1], k[2], end, len(d))
    img.write(uuid_root, blk)
    img.f.close()


main(sys.argv)
