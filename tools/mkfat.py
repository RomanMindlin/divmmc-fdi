#!/usr/bin/env python3
"""Build a FAT16 or FAT32 SD card image with files in it, without mtools.

    card = FatCard(fat32=False, mbr=True)
    card.add('BETADISK/GAME.FDI', data)
    card.save('card.mmc')

8.3 names only (a long-name entry is written next to each file that asks for
one, to check that readers skip it). fragment=n, run=r leaves n free clusters
after every r clusters of a file, so its chain is in many pieces.
"""
import struct

SECTOR = 512


def short_name(name):
    base, _, ext = name.upper().partition('.')
    assert 1 <= len(base) <= 8 and len(ext) <= 3, name
    return (base.ljust(8) + ext.ljust(3)).encode('ascii')


def lfn_entries(longname, short):
    """Long-name entries (in disk order) for longname belonging to short."""
    csum = 0
    for b in short:
        csum = (((csum & 1) << 7) + (csum >> 1) + b) & 0xFF
    chars = [ord(c) for c in longname] + [0]
    while len(chars) % 13:
        chars.append(0xFFFF)
    parts = [chars[i:i + 13] for i in range(0, len(chars), 13)]
    out = []
    for n, p in enumerate(parts, 1):
        seq = n | (0x40 if n == len(parts) else 0)
        u = b''.join(struct.pack('<H', c) for c in p)
        out.append(bytes([seq]) + u[0:10] + bytes([0x0F, 0, csum]) + u[10:22] + b'\0\0' + u[22:26])
    return out[::-1]


def dir_entry(short, attr, cluster, size):
    return (short + bytes([attr, 0, 0]) + b'\0' * 6 + struct.pack('<H', cluster >> 16)
            + b'\0' * 4 + struct.pack('<HI', cluster & 0xFFFF, size))


class FatCard:
    def __init__(self, fat32=False, mbr=True, spc=None, size_mb=None):
        self.fat32 = fat32
        self.spc = spc or (1 if fat32 else 4)
        size_mb = size_mb or (40 if fat32 else 24)
        self.start = 2048 if mbr else 0
        self.mbr = mbr
        self.total = size_mb * 2048 - self.start          # sectors in the file system
        self.reserved = 32 if fat32 else 1
        self.root_secs = 0 if fat32 else 32               # 512 entries
        ent = 4 if fat32 else 2
        self.fatsz = 1
        while True:
            clusters = (self.total - self.reserved - 2 * self.fatsz - self.root_secs) // self.spc
            need = ((clusters + 2) * ent + SECTOR - 1) // SECTOR
            if need <= self.fatsz:
                break
            self.fatsz = need
        self.clusters = clusters
        if fat32:
            assert clusters >= 65525, 'too small for FAT32'
        else:
            assert 4085 <= clusters < 65525, 'wrong size for FAT16'
        self.fat_lba = self.start + self.reserved
        self.root_lba = self.fat_lba + 2 * self.fatsz
        self.data_lba = self.root_lba + self.root_secs
        self.fat = [0x0FFFFFF8 if fat32 else 0xFFF8, 0x0FFFFFFF if fat32 else 0xFFFF] + [0] * clusters
        self.next_free = 2
        self.data = {}                                    # cluster -> bytes
        self.dirs = {'': []}                              # path -> list of 32-byte entries
        self.dir_clusters = {}
        if fat32:
            self.dir_clusters[''] = self.alloc(1)[0]
        self.dirs[''].append(dir_entry(b'BETADISK   ', 0x08, 0, 0))     # volume label

    # -------------------------------------------------------------- clusters
    def alloc(self, n, fragment=0, run=1):
        """n clusters; with fragment, leave that many free after every run."""
        chain = []
        for i in range(n):
            while self.fat[self.next_free]:
                self.next_free += 1
            chain.append(self.next_free)
            self.fat[self.next_free] = 1                  # reserved until linked
            self.next_free += 1
            if fragment and (i + 1) % run == 0:
                self.next_free += fragment
        for a, b in zip(chain, chain[1:]):
            self.fat[a] = b
        self.fat[chain[-1]] = 0x0FFFFFFF if self.fat32 else 0xFFFF
        return chain

    def write_chain(self, chain, data):
        cb = self.spc * SECTOR
        for i, c in enumerate(chain):
            self.data[c] = data[i * cb:(i + 1) * cb]

    # -------------------------------------------------------------- tree
    def mkdir(self, path):
        parent, _, name = path.rpartition('/')
        if path in self.dirs:
            return
        if parent:
            self.mkdir(parent)
        c = self.alloc(1)[0]
        self.dir_clusters[path] = c
        self.dirs[path] = [dir_entry(b'.          ', 0x10, c, 0),
                           dir_entry(b'..         ', 0x10, self.dir_clusters.get(parent, 0)
                                     if parent else 0, 0)]
        self.dirs[parent].append(dir_entry(short_name(name), 0x10, c, 0))

    def add(self, path, data, attr=0x20, longname=None, fragment=0, run=1):
        parent, _, name = path.rpartition('/')
        if parent:
            self.mkdir(parent)
        short = short_name(name)
        cluster = 0
        if data:
            cb = self.spc * SECTOR
            chain = self.alloc((len(data) + cb - 1) // cb, fragment, run)
            self.write_chain(chain, data)
            cluster = chain[0]
        if longname:
            self.dirs[parent].extend(lfn_entries(longname, short))
        self.dirs[parent].append(dir_entry(short, attr, cluster, len(data)))

    def raw_entry(self, path, entry):
        """Put any 32-byte entry in a directory (deleted names, labels)."""
        self.mkdir(path)
        self.dirs[path].append(entry)

    # -------------------------------------------------------------- output
    def save(self, path):
        cb = self.spc * SECTOR
        img = bytearray((self.start + self.total) * SECTOR)
        for d, entries in self.dirs.items():
            body = b''.join(entries)
            if d == '' and not self.fat32:
                assert len(body) <= self.root_secs * SECTOR
                img[self.root_lba * SECTOR:self.root_lba * SECTOR + len(body)] = body
                continue
            first = self.dir_clusters[d]                  # grow the directory if needed
            n = max(1, (len(body) + cb - 1) // cb)
            chain = [first]
            if n > 1:
                chain += self.alloc(n - 1)
                self.fat[first] = chain[1]
            self.write_chain(chain, body + b'\0' * (n * cb - len(body)))
        for c, chunk in self.data.items():
            off = (self.data_lba + (c - 2) * self.spc) * SECTOR
            img[off:off + len(chunk)] = chunk
        fmt = '<I' if self.fat32 else '<H'
        fat = b''.join(struct.pack(fmt, v) for v in self.fat)
        for i in range(2):
            off = (self.fat_lba + i * self.fatsz) * SECTOR
            img[off:off + len(fat)] = fat
        img[self.start * SECTOR:self.start * SECTOR + SECTOR] = self.boot()
        if self.fat32:                                    # FSInfo and backup boot sector
            fs = bytearray(SECTOR)
            fs[0:4] = b'RRaA'
            fs[484:488] = b'rrAa'
            fs[488:496] = struct.pack('<II', 0xFFFFFFFF, 0xFFFFFFFF)
            fs[510:512] = b'\x55\xAA'
            img[(self.start + 1) * SECTOR:(self.start + 2) * SECTOR] = fs
            img[(self.start + 6) * SECTOR:(self.start + 7) * SECTOR] = self.boot()
        if self.mbr:
            mbr = bytearray(SECTOR)
            kind = 0x0C if self.fat32 else 0x06
            mbr[446:462] = (bytes([0, 0xFE, 0xFF, 0xFF, kind, 0xFE, 0xFF, 0xFF])
                            + struct.pack('<II', self.start, self.total))
            mbr[510:512] = b'\x55\xAA'
            img[0:SECTOR] = mbr
        with open(path, 'wb') as f:
            f.write(img)
        return path

    def boot(self):
        b = bytearray(SECTOR)
        b[0:3] = b'\xEB\x58\x90' if self.fat32 else b'\xEB\x3C\x90'
        b[3:11] = b'BETATEST'
        small = self.total if self.total < 0x10000 and not self.fat32 else 0
        b[11:36] = struct.pack('<HBHBHHBHHHII', SECTOR, self.spc, self.reserved, 2,
                               0 if self.fat32 else self.root_secs * 16, small, 0xF8,
                               0 if self.fat32 else self.fatsz, 63, 255, self.start,
                               0 if small else self.total)
        if self.fat32:
            b[36:48] = struct.pack('<IHHI', self.fatsz, 0, 0, self.dir_clusters[''])
            b[48:52] = struct.pack('<HH', 1, 6)
            b[64:67] = bytes([0x80, 0, 0x29])
            b[71:82] = b'BETADISK   '
            b[82:90] = b'FAT32   '
        else:
            b[36:39] = bytes([0x80, 0, 0x29])
            b[43:54] = b'BETADISK   '
            b[54:62] = b'FAT16   '
        b[510:512] = b'\x55\xAA'
        return bytes(b)
