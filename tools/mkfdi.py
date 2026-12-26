#!/usr/bin/env python3
"""Make TR-DOS disk images, and disks for IS-DOS to format, in FDI format.

    mkfdi.py out.fdi [--title NAME] [--code NAME ADDR FILE]...
    mkfdi.py out.fdi --blank [--title NAME]     empty TR-DOS disk
    mkfdi.py out.fdi --isdos                    disk for IS-DOS's format.com

As a library:
    disk = TrdosDisk(title='TEST')
    disk.add('data', b'...', start=32768, kind='C')
    open('x.fdi', 'wb').write(disk.fdi())

The layout is a normal TR-DOS disk: 80 cylinders, 2 sides, 16 sectors of
256 bytes (R = 1..16), catalogue on track 0, files from logical track 1.
Sector headers are listed in 1,9,2,10,... order, as TR-DOS formats them.

--isdos: 80 cylinders, 2 sides, 5 sectors of 1024 bytes (R = 1, 2, 3, 4, 9),
all zeros. There is no IS-DOS volume on it until format.com has run: FDI.KO
formats a track only into the layout the image already has.
"""
import argparse
import struct

SECTORS = 16
SECSIZE = 256
ISDOS_ORDER = [1, 2, 3, 4, 9]
INTERLEAVE = [1, 9, 2, 10, 3, 11, 4, 12, 5, 13, 6, 14, 7, 15, 8, 16]


class TrdosDisk:
    def __init__(self, title='', cyls=80, heads=2):
        self.cyls, self.heads = cyls, heads
        self.tracks = cyls * heads
        self.data = bytearray(self.tracks * SECTORS * SECSIZE)
        self.files = []
        self.title = title.encode('latin1')[:8].ljust(8)
        self.next = (1, 0)                      # logical track, sector

    def add(self, name, body, start=0, kind='C', length=None):
        """Add a file. kind 'C' (CODE), 'B' (BASIC: start = length of program)."""
        body = bytes(body)
        nsec = (len(body) + SECSIZE - 1) // SECSIZE
        trk, sec = self.next
        first = (trk, sec)
        pos = (trk * SECTORS + sec) * SECSIZE
        self.data[pos:pos + len(body)] = body
        lin = trk * SECTORS + sec + nsec
        self.next = (lin // SECTORS, lin % SECTORS)
        length = len(body) if length is None else length
        self.files.append((name.encode('latin1')[:8].ljust(8), kind.encode(), start, length,
                           nsec, first))

    def sector(self, track, r):
        o = (track * SECTORS + r - 1) * SECSIZE
        return self.data[o:o + SECSIZE]

    def _catalogue(self):
        cat = bytearray(SECTORS * SECSIZE // 2)          # sectors 1-8
        for i, (name, kind, start, length, nsec, (trk, sec)) in enumerate(self.files):
            cat[i * 16:(i + 1) * 16] = name + kind + struct.pack('<HHBBB', start, length,
                                                                 nsec, sec, trk)
        self.data[0:len(cat)] = cat
        info = bytearray(SECSIZE)
        trk, sec = self.next
        used = trk * SECTORS + sec - SECTORS
        free = (self.tracks - 1) * SECTORS - used
        info[0xE1] = sec
        info[0xE2] = trk
        info[0xE3] = 0x16 if self.heads == 2 else 0x18   # 80 cylinders, 2 / 1 sides
        info[0xE4] = len(self.files)
        info[0xE5:0xE7] = struct.pack('<H', free)
        info[0xE7] = 0x10                                # TR-DOS disk
        info[0xEA:0xF3] = b' ' * 9
        info[0xF5:0xFD] = self.title
        self.data[8 * SECSIZE:9 * SECSIZE] = info

    def trd(self):
        """The same disk as a TRD image (sectors in track order)."""
        self._catalogue()
        return bytes(self.data)

    def td0(self, enc='auto', order=INTERLEAVE):
        """The same disk as a plain TD0 image. enc: 'auto' (each sector as
        Teledisk would: a 2-byte pattern, runs or raw, whichever is
        shortest) or 'raw' (every sector raw, so every one can be written)."""
        import td0
        self._catalogue()
        tracks = []
        for c in range(self.cyls):
            for h in range(self.heads):
                secs = []
                for r in order:
                    data = bytes(self.sector(c * self.heads + h, r))
                    secs.append((c, h, r, 1, 0, data, 0 if enc == 'raw' else td0.best(data)))
                tracks.append((c, h, secs))
        return td0.to_td0(tracks, self.heads)

    def fdi(self, order=INTERLEAVE):
        self._catalogue()
        return to_fdi(self.cyls, self.heads,
                      lambda c, h: [(c, h, r, 1, 2, self.sector(c * self.heads + h, r))
                                    for r in order])


def to_fdi(cyls, heads, track_fn, text=b'\0', wp=0):
    """track_fn(c, h) -> list of (C, H, R, N, flags, data). Returns the FDI bytes."""
    tracks = [(c, h, track_fn(c, h)) for c in range(cyls) for h in range(heads)]
    hdr_len = 14 + sum(7 + 7 * len(s) for _, _, s in tracks)
    text_off = hdr_len
    data_off = text_off + len(text)
    head = bytearray(b'FDI' + struct.pack('<BHHHHH', wp, cyls, heads, text_off, data_off, 0))
    body = bytearray()
    for c, h, secs in tracks:
        toff = len(body)
        head += struct.pack('<IHB', toff, 0, len(secs))
        for C, H, R, N, flags, data in secs:
            head += struct.pack('<BBBBBH', C, H, R, N, flags, len(body) - toff)
            body += data
    return bytes(head) + text + bytes(body)


def isdos_blank(cyls=80, heads=2):
    """An empty FDI with IS-DOS's track layout and the IDs format.com writes."""
    head = 14 + cyls * heads * (7 + 7 * len(ISDOS_ORDER))
    # sector data on a 512-byte boundary: FDI.KO then writes a sector as two
    # whole blocks instead of changing parts of three
    return to_fdi(cyls, heads, lambda c, h: [(c, h, r, 3, 8, bytes(1024)) for r in ISDOS_ORDER],
                  text=bytes(-head % 512 or 512))


def main():
    ap = argparse.ArgumentParser(description='Make a TR-DOS or blank IS-DOS FDI image')
    ap.add_argument('out')
    ap.add_argument('--title', default='')
    ap.add_argument('--code', nargs=3, action='append', default=[],
                    metavar=('NAME', 'ADDR', 'FILE'))
    ap.add_argument('--blank', action='store_true', help='an empty TR-DOS disk')
    ap.add_argument('--isdos', action='store_true',
                    help="a blank disk for IS-DOS's format.com (5 x 1024-byte sectors)")
    a = ap.parse_args()
    if a.blank and a.code or a.isdos and (a.blank or a.code or a.title):
        ap.error('--blank takes no --code; --isdos takes no other option')
    if a.isdos:
        open(a.out, 'wb').write(isdos_blank())
        return
    d = TrdosDisk(a.title)
    for name, addr, path in a.code:
        d.add(name, open(path, 'rb').read(), int(addr, 0))
    open(a.out, 'wb').write(d.fdi())


if __name__ == '__main__':
    main()
