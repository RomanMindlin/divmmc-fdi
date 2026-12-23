#!/usr/bin/env python3
"""FDI reader: geometry summary, and optional dump of all sector data in track order.

Usage: fdi.py image.fdi [out.bin]
"""
import collections
import struct
import sys


def parse(d):
    assert d[:3] == b'FDI', 'not FDI'
    wp, cyls, heads, toff, doff, xlen = struct.unpack_from('<BHHHHH', d, 3)
    p = 14 + xlen
    tracks = []
    for c in range(cyls):
        for h in range(heads):
            trk, _res, ns = struct.unpack_from('<IHB', d, p)
            p += 7
            secs = []
            for _ in range(ns):
                C, H, R, N, fl, so = struct.unpack_from('<BBBBBH', d, p)
                p += 7
                secs.append(dict(C=C, H=H, R=R, N=N, flags=fl, off=doff + trk + so))
            tracks.append((c, h, secs))
    return dict(wp=wp, cyls=cyls, heads=heads, text=toff, data=doff, xlen=xlen,
                hdr_end=p, tracks=tracks)


def main():
    d = open(sys.argv[1], 'rb').read()
    f = parse(d)
    print('size %d  cyl %d  heads %d  wp %d  data@%d  headers end %d  extra %d'
          % (len(d), f['cyls'], f['heads'], f['wp'], f['data'], f['hdr_end'], f['xlen']))
    layouts = collections.Counter()
    oddities = collections.Counter()
    total = 0
    for c, h, secs in f['tracks']:
        lay = (len(secs), tuple(sorted(set(s['N'] for s in secs))))
        layouts[lay] += 1
        for s in secs:
            total += 128 << (s['N'] & 7)
            if s['C'] != c:
                oddities['C!=cyl'] += 1
            if s['H'] != h:
                oddities['H!=head'] += 1
            if s['flags'] & 0x80:
                oddities['deleted'] += 1
            if not s['flags'] & 0x3F:
                oddities['crc/no-data'] += 1
    print('layouts (sectors, sizes N) -> tracks:', dict(layouts))
    print('R order of track 0:', [s['R'] for s in f['tracks'][0][2]])
    print('oddities:', dict(oddities), ' sector data bytes:', total)
    if len(sys.argv) > 2:
        with open(sys.argv[2], 'wb') as o:
            for c, h, secs in f['tracks']:
                for s in sorted(secs, key=lambda s: s['R']):
                    o.write(d[s['off']:s['off'] + (128 << (s['N'] & 7))])


if __name__ == '__main__':
    main()
