"""Start ZEsarUX with the stock esxDOS 0.8.9 in its DivMMC, booting from a
FAT16 card image built with tools/mkfat.py.

    with esxdos(files={'GAMES/TEST.TRD': trd}) as (zx, emu):
        dot(zx, 'vdisk 0 /games/test.trd')
        to_trdos(zx)

esxDOS is not part of this repository. The harness takes it from
$ESXDOS_DIR (a folder with ESXMMC.BIN, SYS/ and BIN/) or from the release
zip at $ESXDOS_ZIP (default ~/Downloads/esxdos089.zip), unpacked once into
build/esxdos089/. BROWSE comes from $BROWSE_DIR (default build/browse/,
which make unpacks) when asked for.
"""
import contextlib
import glob
import hashlib
import os
import random
import struct
import sys
import time
import zipfile

TESTS = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(TESTS)
BUILD = os.path.join(ROOT, 'build')
sys.path.insert(0, os.path.join(ROOT, 'tools'))

from zrcp import Emulator          # noqa: E402
from mkfat import FatCard          # noqa: E402
from mkfdi import to_fdi           # noqa: E402
import fdi                         # noqa: E402
import td0                         # noqa: E402

ESXMMC_MD5 = 'fa50b0258e52b8d72bd83cc2fb6e1013'     # v0.8.9-DivMMC
BROWSE_DIR = os.environ.get('BROWSE_DIR') or os.path.join(BUILD, 'browse')

# DivMMC RAM banks as esxDOS uses them (see ESXDOS_PLAN.md)
BANK_SYS = 0            # ESXDOS.SYS, KO overlays at #2800
BANK_BETA = 3           # BETADISK.SYS + TR-DOS 5.04T overlays


class SkipTest(Exception):
    pass


def screen(zx):
    return [l.rstrip() for l in zx.ocr().splitlines() if l.strip()]


def wait_for(zx, text, timeout=10.0):
    end = time.time() + timeout
    while time.time() < end:
        lines = screen(zx)
        if any(text in l for l in lines):
            return lines
        time.sleep(0.3)
    raise AssertionError('screen never showed %r; last screen:\n%s'
                         % (text, '\n'.join(screen(zx))))


# ---------------------------------------------------------------- images
def crc16(data, c=0xFFFF):
    for b in data:
        c ^= b << 8
        for _ in range(8):
            c = ((c << 1) ^ 0x1021) & 0xFFFF if c & 0x8000 else (c << 1) & 0xFFFF
    return c


def pattern(seed, n):
    r = random.Random(repr(seed))
    return bytes(r.randrange(256) for _ in range(n))


def odd_image():
    """3 cylinders x 2 sides with unusual sectors. Returns (fdi bytes, layout)."""
    layout = {}

    def track(c, h):
        if c == 0:
            secs = [(0, h, r, 1, 0x02, pattern((c, h, r), 256)) for r in range(1, 17)]
        elif c == 1 and h == 0:
            secs = [(1, 0, 1, 3, 0x08, pattern('big', 1024)),     # 1024 bytes
                    (1, 0, 2, 1, 0x00, pattern('crc', 256)),      # CRC error
                    (1, 0, 3, 1, 0x82, pattern('del', 256)),      # deleted mark
                    (5, 0, 4, 1, 0x02, pattern('c5', 256)),       # C = 5 on cylinder 1
                    (1, 1, 5, 1, 0x02, pattern('h1', 256))]       # H = 1 on side 0
        elif c == 1:
            secs = []                                             # empty track
        else:
            secs = [(2, h, r, 3, 0x08, pattern((c, h, r), 1024)) for r in (1, 2, 3, 4, 9)]
        layout[c, h] = secs
        return secs
    return to_fdi(3, 2, track), layout


def runs(seed, size):
    """Sector data with runs in it (Teledisk packs it as encoding 2)."""
    d = pattern(seed, 37) + b'\0' * 61 + b'ab' * 30 + pattern((seed, 2), 5) + b'\xe5' * 90
    return (d * (size // len(d) + 1))[:size]


def odd_td0():
    """odd_image's kind of disk as a plain TD0, with what only a TD0 has:
    packed sectors (2-byte pattern, runs), a raw sector shorter than its N,
    a sector without data and one without ID, tracks out of order. Returns
    (td0 bytes, layout as the model sees it: [(C, H, R, N, FDI flags, data)]
    per (cyl, side); the sector without data reads as zeros with a bad CRC
    in Read Track, the one without ID is not there)."""
    def flags(n, tf):
        return (0x80 if tf & td0.F_DEL else 0) | (0 if tf & td0.F_CRC else 1 << n)
    enc_of = {0: 0, 1: 1, 2: 2}
    tracks, layout = [], {}

    def add(c, h, secs):
        tracks.append((c, h, secs))
        lay = []
        for C, H, R, N, tf, data, enc in secs:
            if tf & td0.F_NOID:
                continue
            size = 128 << N
            if data is None:
                lay.append((C, H, R, N, 0, b'\0' * size))
            else:
                lay.append((C, H, R, N, flags(N, tf), td0.decode(enc, td0.encode(data, enc), size)))
        layout[c, h] = lay

    for h in (0, 1):
        secs = []
        for r in range(1, 17):
            if r % 4 == 2:
                secs.append((0, h, r, 1, 0, bytes([0xE5, r]) * 128, 1))
            elif r % 4 == 0:
                secs.append((0, h, r, 1, 0, runs((h, r), 256), 2))
            else:
                secs.append((0, h, r, 1, 0, pattern((0, h, r), 256), 0))
        add(0, h, secs)
    add(2, 0, [(2, 0, 1, 3, 0, pattern((2, 0, 1), 1024), 0),
               (2, 0, 2, 3, 0, runs('c2r2', 1024), 2),
               (2, 0, 3, 3, 0, b'\x12\x34' * 512, 1),
               (2, 0, 4, 3, 0, pattern((2, 0, 4), 1024), 0),
               (2, 0, 9, 3, 0, runs('c2r9', 1024), 2)])
    add(2, 1, [(2, 1, r, 3, 0, runs((2, 1, r), 1024), 2) for r in (1, 2, 3, 4)]
        + [(2, 1, 9, 3, 0, pattern('short', 600), 0)])         # raw, 600 of 1024
    add(1, 0, [(1, 0, 1, 3, 0, runs('big', 1024), 2),            # 1024 bytes
               (1, 0, 2, 1, td0.F_CRC, pattern('crc', 256), 0),   # CRC error
               (1, 0, 3, 1, td0.F_DEL, b'\xde\x1e' * 128, 1),    # deleted mark
               (5, 0, 4, 1, 0, pattern('c5', 256), 0),            # C = 5 on cylinder 1
               (1, 1, 5, 1, 0, runs('h1', 256), 2),               # H = 1 on side 0
               (1, 0, 7, 1, td0.F_NOID, pattern('noid', 256), 0),  # no ID field
               (1, 0, 6, 1, 0, None, 0)])                         # no data field
    add(1, 1, [])                                                 # empty track
    return td0.to_td0(tracks, 2, comment=b'odd TD0'), layout


def disk_sectors(img):
    """-> {(cyl, head): {R: data}} of an FDI or a plain TD0 (the first
    sector with each R; sectors without data or ID are left out)."""
    out = {}
    if img[:2] == b'TD':
        for c, h, _, secs in td0.parse(img)['tracks']:
            d = out.setdefault((c, h), {})
            for s in secs:
                if s['data'] is not None and not s['flags'] & td0.F_NOID:
                    d.setdefault(s['R'], s['data'])
    else:
        for c, h, secs in fdi.parse(img)['tracks']:
            d = out.setdefault((c, h), {})
            for s in secs:
                d.setdefault(s['R'], img[s['off']:s['off'] + (128 << (s['N'] & 3))])
    return out


def trdos_catalogue(img):
    """[(name, kind, start, length, sectors, first sector, first track)] of a
    TR-DOS FDI or TD0."""
    t0 = disk_sectors(img)[0, 0]
    cat = b''.join(t0[r][:256] for r in range(1, 9))
    out = []
    for i in range(128):
        e = cat[i * 16:i * 16 + 16]
        if e[0] == 0:
            break
        out.append((e[:8].decode('latin1'), chr(e[8])) + struct.unpack('<HHBBB', e[9:]))
    return out


def trdos_file(img, entry):
    secs = disk_sectors(img)
    tracks = sorted(secs)
    _, _, start, length, nsec, sec, trk = entry
    data = b''
    for i in range(nsec):
        lin = trk * 16 + sec + i
        data += secs[tracks[lin // 16]][lin % 16 + 1][:256]
    return data[:length]


def real_disk(kind='fdi'):
    """A real disk image: BETADISK_REAL_FDI / BETADISK_REAL_TD0, or Stalker."""
    if kind == 'fdi':
        path = os.environ.get('BETADISK_REAL_FDI') or next(iter(glob.glob(
            os.path.expanduser('~/zxfiles/**/Stalker (1997)*.fdi'), recursive=True)), None)
    else:
        path = os.environ.get('BETADISK_REAL_TD0') or next(iter(glob.glob(
            os.path.expanduser('~/yd/zx/**/STALKER.TD0'), recursive=True)), None)
    if not path:
        raise SkipTest('no real %s found (set BETADISK_REAL_%s)' % (kind.upper(), kind.upper()))
    return open(path, 'rb').read()


# ---------------------------------------------------------------- Read Track
TRACK_LEN = 6250


def track_model(secs):
    """secs: [(C, H, R, N, flags, data)] -> the bytes Read Track gives."""
    out = bytearray(b'\x4e' * 80 + b'\0' * 12 + b'\xc2\xc2\xc2\xfc' + b'\x4e' * 50)
    sizes = [128 << (s[3] & 3) for s in secs]
    left = max(0, TRACK_LEN - len(out) - sum(62 + n for n in sizes))
    g3 = left // len(secs) if secs else 0
    for (c, h, r, n, flags, data), size in zip(secs, sizes):
        idf = bytes([0xA1, 0xA1, 0xA1, 0xFE, c, h, r, n])
        dam = bytes([0xA1, 0xA1, 0xA1, 0xF8 if flags & 0x80 else 0xFB])
        dcrc = crc16(dam + data[:size])
        if not flags & (1 << (n & 3)):
            dcrc ^= 0xFF00
        out += (b'\0' * 12 + idf + struct.pack('>H', crc16(idf)) + b'\x4e' * 22 + b'\0' * 12
                + dam + data[:size] + struct.pack('>H', dcrc) + b'\x4e' * g3)
    out += b'\x4e' * (TRACK_LEN - len(out))
    return bytes(out)


def parse_track(t):
    """Independent of track_model: -> [(C, H, R, N, deleted, data, data CRC good)]."""
    found = []
    i = 0
    while True:
        i = t.find(b'\xa1\xa1\xa1\xfe', i)
        if i < 0:
            return found
        idf = t[i:i + 8]
        assert crc16(idf + t[i + 8:i + 10]) == 0, 'ID CRC at %d' % i
        c, h, r, n = idf[4:]
        j = t.find(b'\xa1\xa1\xa1', i + 10)
        assert j >= 0 and t[j + 3] in (0xFB, 0xF8), 'no data mark after ID at %d' % i
        assert 0 < j - (i + 10) <= 43, 'data mark too far from its ID'
        size = 128 << (n & 3)
        data = t[j + 4:j + 4 + size]
        good = crc16(t[j:j + 4 + size + 2]) == 0
        found.append((c, h, r, n, t[j + 3] == 0xF8, data, good))
        i = j + 4 + size + 2


def check_track(got, secs, what):
    want = track_model(secs)
    assert len(got) == len(want)
    if got != want:
        k = next(i for i in range(len(want)) if got[i] != want[i])
        raise AssertionError('%s: first difference at %d: %s / %s'
                             % (what, k, got[k:k + 8].hex(), want[k:k + 8].hex()))
    p = parse_track(got)
    assert len(p) == len(secs), '%s: %d sectors parsed' % (what, len(p))
    for (c, h, r, n, flags, data), q in zip(secs, p):
        size = 128 << (n & 3)
        assert q[:4] == (c, h, r, n), (what, q[:4])
        assert q[4] == bool(flags & 0x80), '%s R%d: data mark' % (what, r)
        assert q[5] == data[:size], '%s R%d: data' % (what, r)
        assert q[6] == bool(flags & (1 << (n & 3))), '%s R%d: CRC' % (what, r)


# ---------------------------------------------------------------- emulator
def esx_dir():
    d = os.environ.get('ESXDOS_DIR')
    if d:
        return d
    d = os.path.join(BUILD, 'esxdos089')
    if not os.path.exists(os.path.join(d, 'ESXMMC.BIN')):
        zpath = os.environ.get('ESXDOS_ZIP', os.path.expanduser('~/Downloads/esxdos089.zip'))
        if not os.path.exists(zpath):
            raise RuntimeError('esxDOS 0.8.9 not found: set ESXDOS_DIR or ESXDOS_ZIP')
        with zipfile.ZipFile(zpath) as z:
            for n in z.namelist():
                # only plain relative names: never write outside d
                if n.endswith('/') or n.startswith('/') or '..' in n.split('/'):
                    continue
                dst = os.path.join(d, n)
                os.makedirs(os.path.dirname(dst), exist_ok=True)
                with open(dst, 'wb') as f:
                    f.write(z.read(n))
    rom = open(os.path.join(d, 'ESXMMC.BIN'), 'rb').read()
    if hashlib.md5(rom).hexdigest() != ESXMMC_MD5:
        raise RuntimeError('ESXMMC.BIN is not esxDOS 0.8.9 (MD5 differs)')
    return d


def _tree(top):
    """(card path, file path) for every file under top, upper case."""
    for dirpath, _dirs, names in os.walk(top):
        for n in sorted(names):
            full = os.path.join(dirpath, n)
            yield os.path.relpath(full, top).replace(os.sep, '/').upper(), full


def make_card(files=None, browse=False, path=None, replace=None, spc=16):
    """Card image with esxDOS's SYS/ and BIN/, an empty TMP/, BROWSE's BIN/
    (if browse), then files (card path -> bytes). replace: card path ->
    bytes that take the place of a file from the esxDOS or BROWSE folders.
    spc: sectors per cluster. 16 (8K) is nearer real cards than FAT16's
    usual 2K, and esxDOS's vdisk seeks along the cluster chain from the start
    of the file for every block."""
    d = esx_dir()
    content = {}
    for sub in ('SYS', 'BIN'):
        for name, full in _tree(os.path.join(d, sub)):
            content[sub + '/' + name] = full
    if browse:
        for name, full in _tree(os.path.join(BROWSE_DIR, 'BIN')):
            content['BIN/' + name] = full
    for k, v in (replace or {}).items():
        content[k.upper()] = v
    card = FatCard(fat32=False, mbr=True, size_mb=64, spc=spc)
    card.mkdir('TMP')
    for name in sorted(content):
        v = content[name]
        card.add(name, v if isinstance(v, (bytes, bytearray)) else open(v, 'rb').read())
    for name, data in (files or {}).items():
        card.add(name.upper(), data)
    path = path or os.path.join(BUILD, 'esx.mmc')
    os.makedirs(os.path.dirname(path), exist_ok=True)
    card.save(path)
    return path


@contextlib.contextmanager
def esxdos(files=None, browse=False, machine='Pentagon', exit_after=600, speed=100,
           replace=None, card=None):
    """Boot esxDOS; yields (zx, emu) at the 48K BASIC prompt."""
    card = card or make_card(files, browse, replace=replace)
    extra = ['--enable-mmc', '--mmc-file', card, '--enable-divmmc',
             '--divmmc-rom', os.path.join(esx_dir(), 'ESXMMC.BIN')]
    if speed != 100:
        extra += ['--cpuspeed', str(speed)]
    emu = Emulator(machine=machine, extra=extra, exit_after=exit_after)
    with emu as zx:
        zx.key_time = min(1.0, 2.5 * 100 / speed)
        wait_for(zx, '1982', 15)
        time.sleep(0.5)
        yield zx, emu


def bank_read(zx, bank, addr, n):
    """Read DivMMC RAM bank `bank` as seen at addr (2000-3FFF)."""
    zx.zone(3)
    try:
        return zx.read(bank * 0x2000 + addr - 0x2000, n)
    finally:
        zx.zone(-1)


def bank_write(zx, bank, addr, data):
    zx.zone(3)
    try:
        zx.write(bank * 0x2000 + addr - 0x2000, data)
    finally:
        zx.zone(-1)


def dot(zx, command, wait=1.5):
    """Type a dot command at the 48K BASIC K cursor: dot(zx, 'vdisk 0 /a.trd')."""
    zx.type('.' + command + '\n')
    time.sleep(wait)


def usr(zx, addr):
    """RANDOMIZE USR addr at the 48K BASIC K cursor."""
    zx.press('T')                   # RANDOMIZE
    zx.press('CAPS', 'SYM')         # extended mode
    zx.press('L')                   # USR
    zx.type(str(addr) + '\n')


def to_trdos(zx):
    """Enter TR-DOS from 48K BASIC; returns at the A> prompt."""
    usr(zx, 15616)
    return wait_for(zx, 'A>', 10)


def trdos_list(zx):
    """LIST at the TR-DOS prompt; returns the screen lines."""
    zx.press('K')                   # LIST
    zx.press('ENTER')
    return wait_for(zx, 'File Name', 15)
