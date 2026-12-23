#!/usr/bin/env python3
"""Teledisk (TD0) images: reader, writer, and a summary of an image.

    td0.py image.td0 [out.bin]      geometry, encodings; out.bin: all sector
                                    data in track order (sectors sorted by R)

Only plain images ("TD"); "td" (advanced compression) is reported, not read.

Layout (all little-endian):
  header (12): "TD", volume, check, version, density, drive, stepping
               (bit 7: comment block follows), DOS flag, sides, CRC of 0-9
  comment (if stepping bit 7): CRC, length, 6 bytes date; then length bytes
  per track: sectors (255 = end of image), cylinder, head (bit 0), CRC
    per sector: C, H, R, N, flags, CRC (low byte of the data's CRC)
      flags: 01 duplicate, 02 data CRC error, 04 deleted data mark,
             10 data not kept (DOS mode), 20 no data field, 40 no ID field
      if neither 10 nor 20: length (2, counts the encoding byte), encoding,
      then the data: 0 raw; 1 count (2) + 2-byte pattern, repeated; 2 blocks
      of: 0, n, n raw bytes / k, n, 2k bytes repeated n times.
CRCs: polynomial A097, initial 0, MSB first.
"""
import collections
import struct
import sys

F_CRC, F_DEL, F_SKIP, F_NODATA, F_NOID = 0x02, 0x04, 0x10, 0x20, 0x40


def crc(data, c=0):
    for b in data:
        c ^= b << 8
        for _ in range(8):
            c = ((c << 1) ^ 0xA097) & 0xFFFF if c & 0x8000 else (c << 1) & 0xFFFF
    return c


def decode(enc, body, size):
    """Encoded data -> bytes (up to size; short data is padded with zeros)."""
    out = bytearray()
    if enc == 0:
        out += body[:size]
    elif enc == 1:
        p = 0
        while len(out) < size and p + 4 <= len(body):
            n, = struct.unpack_from('<H', body, p)
            out += body[p + 2:p + 4] * n
            p += 4
    elif enc == 2:
        p = 0
        while len(out) < size and p + 2 <= len(body):
            k, n = body[p], body[p + 1]
            p += 2
            if k == 0:
                out += body[p:p + n]
                p += n
            else:
                out += body[p:p + 2 * k] * n
                p += 2 * k
    else:
        raise ValueError('encoding %d' % enc)
    return bytes(out[:size].ljust(size, b'\0'))


def parse(d):
    """-> dict(sides, comment, tracks=[(cyl, head, offset, [sector])]); a
    sector is dict(C, H, R, N, flags, crc, off = its header's offset,
    enc, raw = encoded bytes, data = decoded bytes or None)."""
    if d[:2] == b'td':
        raise ValueError('advanced compression ("td") is not supported')
    if d[:2] != b'TD':
        raise ValueError('not a TD0 image')
    sides = d[9]
    p = 12
    comment = b''
    if d[7] & 0x80:
        n, = struct.unpack_from('<H', d, 14)
        comment = d[22:22 + n]
        p = 22 + n
    tracks = []
    while p < len(d) and d[p] != 0xFF:
        ns, cyl, head = d[p], d[p + 1], d[p + 2]
        toff = p
        p += 4
        secs = []
        for _ in range(ns):
            C, H, R, N, fl, sc = d[p:p + 6]
            s = dict(C=C, H=H, R=R, N=N, flags=fl, crc=sc, off=p, enc=None, raw=b'', data=None)
            p += 6
            if not fl & (F_SKIP | F_NODATA):
                ln, = struct.unpack_from('<H', d, p)
                s['enc'] = d[p + 2]
                s['raw'] = d[p + 3:p + 2 + ln]
                s['data'] = decode(s['enc'], s['raw'], 128 << N)
                p += 2 + ln
            secs.append(s)
        tracks.append((cyl, head & 1, toff, secs))
    return dict(sides=sides, version=d[4], comment=comment, tracks=tracks, end=p)


def encode(data, enc):
    """bytes -> encoded body for encoding enc (0, 1 or 2)."""
    if enc == 0:
        return bytes(data)
    if enc == 1:
        assert len(data) % 2 == 0 and data == data[:2] * (len(data) // 2), 'not a 2-byte pattern'
        return struct.pack('<H', len(data) // 2) + data[:2]
    out = bytearray()           # 2: runs of a repeated byte pair, else raw blocks
    i, lit = 0, bytearray()
    while i < len(data):
        pair = data[i:i + 2]
        n = 1
        while n < 255 and data[i + 2 * n:i + 2 * n + 2] == pair and len(pair) == 2:
            n += 1
        if n >= 3:
            if lit:
                out += bytes([0, len(lit)]) + lit
                lit = bytearray()
            out += bytes([1, n]) + pair
            i += 2 * n
        else:
            lit += data[i:i + 1]
            i += 1
            if len(lit) == 255:
                out += bytes([0, 255]) + lit
                lit = bytearray()
    if lit:
        out += bytes([0, len(lit)]) + lit
    return bytes(out)


def best(data):
    """The encoding Teledisk would choose for data: the shortest."""
    if len(data) % 2 == 0 and data == data[:2] * (len(data) // 2):
        return 1
    return 2 if len(encode(data, 2)) < len(data) else 0


def to_td0(tracks, sides, comment=None):
    """tracks: [(cyl, head, [(C, H, R, N, flags, data, enc)])]; flags are
    TD0 flags; data None for a sector without data. -> TD0 bytes."""
    hdr = bytearray(b'TD\x00\x00\x15\x00\x03' + bytes([0x80 if comment is not None else 0])
                    + b'\x00' + bytes([sides]))
    hdr += struct.pack('<H', crc(hdr))
    out = bytearray(hdr)
    if comment is not None:
        blk = struct.pack('<H', len(comment)) + bytes([96, 0, 1, 0, 0, 0]) + comment
        out += struct.pack('<H', crc(blk)) + blk
    for cyl, head, secs in tracks:
        th = bytes([len(secs), cyl, head])
        out += th + bytes([crc(th) & 0xFF])
        for C, H, R, N, flags, data, enc in secs:
            if data is None:
                out += bytes([C, H, R, N, flags | F_NODATA, 0])
                continue
            body = encode(data, enc)
            out += bytes([C, H, R, N, flags, crc(data) & 0xFF])
            out += struct.pack('<H', len(body) + 1) + bytes([enc]) + body
    out += b'\xff'
    return bytes(out)


def main():
    d = open(sys.argv[1], 'rb').read()
    f = parse(d)
    cyls = max((c for c, _, _, _ in f['tracks']), default=-1) + 1
    print('size %d  version %02X  sides %d  cylinders %d  tracks %d  comment %d bytes'
          % (len(d), f['version'], f['sides'], cyls, len(f['tracks']), len(f['comment'])))
    layouts, encs, odd = collections.Counter(), collections.Counter(), collections.Counter()
    for c, h, _, secs in f['tracks']:
        layouts[(len(secs), tuple(sorted(set(s['N'] for s in secs))))] += 1
        for s in secs:
            encs[s['enc']] += 1
            for bit, name in ((F_CRC, 'crc'), (F_DEL, 'deleted'), (F_SKIP, 'not kept'),
                              (F_NODATA, 'no data'), (F_NOID, 'no ID'), (1, 'duplicate')):
                if s['flags'] & bit:
                    odd[name] += 1
            if s['data'] is not None and s['enc'] == 0 and len(s['raw']) != 128 << s['N']:
                odd['raw size differs'] += 1
            if s['data'] is not None and crc(s['data']) & 0xFF != s['crc']:
                odd['sector CRC byte'] += 1
            if s['C'] != c:
                odd['C!=cyl'] += 1
    print('layouts (sectors, sizes N) -> tracks:', dict(layouts))
    print('encodings -> sectors:', dict(encs))
    print('oddities:', dict(odd))
    if len(sys.argv) > 2:
        with open(sys.argv[2], 'wb') as o:
            for _, _, _, secs in f['tracks']:
                for s in sorted(secs, key=lambda s: s['R']):
                    if s['data'] is not None:
                        o.write(s['data'])


if __name__ == '__main__':
    main()
