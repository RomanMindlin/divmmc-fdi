#!/usr/bin/env python3
"""FDI and TD0 images on esxDOS 0.8.9's own Beta Disk emulation (TR-DOS 5.04T).

The card holds esxDOS's SYS/ and BIN/ with the three files that
tools/patch_betadisk.py makes (BETADISK.SYS, VDISK.KO, FDI.KO). Images are
mounted with esxDOS's .vdisk command, as BROWSE and the NMI browser do.

- TR-DOS level: LIST and LOAD ... CODE (byte-exact) from FDI images, a real
  disk, an FDI and a TRD in two drives, and TRD and SCL images as before.
- Loader level: a program in RAM calls TR-DOS's OUT (C),A at 2A53 and its
  INI loop at 3FE5 through #3D2F, as protected loaders do. esxDOS turns those
  into its own routines; FDI.KO answers. Read Sector (1024-byte sectors),
  Read Address and Read Track on the odd image (esx.odd_image).

- BROWSE (the card also gets BROWSE's BIN/): the FDI plugin started
  with ENTER (boot, first BASIC file, Caps Shift for the prompt), a TRD
  through BROWSE's own plugin, and the patched _DSK attaching FDI and SCL.
- TD0 (plain Teledisk, in TD0/ on the card): LIST and LOAD with packed
  sectors, SAVE to sectors stored raw (the card image checked afterwards:
  data, sector CRC bytes), SAVE to packed ones failing, the loader tests
  on esx.odd_td0, a real TD0, and the TD0 plugin and _DSK in BROWSE.

    python3 tests/test_esx.py [test names]
Needs build/esx/ from:  tools/patch_betadisk.py --sys <esxDOS SYS folder>
                        [--browse <BROWSE folder>]   (else BROWSE tests skip)
"""
import os
import struct
import subprocess
import sys
import time
import traceback

TESTS_DIR = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, TESTS_DIR)
sys.path.insert(0, os.path.join(TESTS_DIR, '..', 'tools'))

from esx import (BUILD, esxdos, bank_read, dot, to_trdos, screen, usr,   # noqa: E402
                 make_card, wait_for, odd_image, pattern, real_disk, SkipTest,
                 trdos_catalogue, trdos_file, check_track, TRACK_LEN, BROWSE_DIR,
                 odd_td0, runs)
import fdi                                                               # noqa: E402
import td0                                                               # noqa: E402
from mkfdi import TrdosDisk                                              # noqa: E402

ESX_BUILD = os.path.join(BUILD, 'esx')


def patched():
    out = {}
    for name in ('BETADISK.SYS', 'VDISK.KO', 'FDI.KO'):
        path = os.path.join(ESX_BUILD, name)
        if not os.path.exists(path):
            raise RuntimeError('build/esx/%s missing: run tools/patch_betadisk.py --sys ...'
                               % name)
        out['SYS/' + name] = open(path, 'rb').read()
    for name in ('FDI', 'TD0', '_DSK'):
        plugin = os.path.join(ESX_BUILD, name)
        if os.path.exists(plugin):
            out['BIN/BPLUGINS/' + name] = open(plugin, 'rb').read()
    return out


# ---------------------------------------------------------------- images
def fdi_disk(title='FDITEST'):
    d = TrdosDisk(title)
    d.add('random', pattern(1, 6000), 32768)
    d.add('second', b'hello' * 100, 40000)
    return d


def td0_disk(title='TD0TEST'):
    """random: sectors stored raw; runs: packed as runs; free sectors: as a
    2-byte pattern (in the auto TD0)."""
    d = TrdosDisk(title)
    d.add('random', pattern(1, 6000), 32768)
    d.add('runs', runs(3, 5000), 40000)
    d.add('second', b'hello' * 100, 50000)
    return d


def scl_image(files):
    """files: [(name, kind, start, data)] -> SCL bytes."""
    hdr = b'SINCLAIR' + bytes([len(files)])
    body = b''
    for name, kind, start, data in files:
        nsec = (len(data) + 255) // 256
        hdr += name.encode().ljust(8) + kind.encode() + struct.pack('<HHB', start, len(data), nsec)
        body += data.ljust(nsec * 256, b'\0')
    img = hdr + body
    return img + struct.pack('<I', sum(img))


# ---------------------------------------------------------------- TR-DOS level
def trdos_cmd(zx, *keys):
    for k in keys:
        if isinstance(k, tuple):
            zx.press(*k)
        else:
            zx.type(k)


def wait_prompt(zx, timeout=60):
    end = time.time() + timeout
    while time.time() < end:
        time.sleep(0.7)
        lines = screen(zx)
        if lines and lines[-1].startswith('A>') or lines and lines[-1].startswith('B>'):
            return lines
    raise AssertionError('no TR-DOS prompt; screen:\n' + '\n'.join(screen(zx)))


def trdos_list(zx):
    zx.press('K')                       # LIST
    zx.press('ENTER')
    time.sleep(1)
    return '\n'.join(wait_prompt(zx))


def load_code(zx, name, addr, length, timeout=60):
    zx.write(addr, b'\0' * length)
    zx.press('J')                       # LOAD
    zx.type('"' + name + '"')
    zx.press('CAPS', 'SYM')
    zx.press('I')                       # CODE
    zx.press('ENTER')
    time.sleep(1)
    wait_prompt(zx, timeout)
    return zx.read(addr, length)


def t_boot(zx, emu):
    """FDI.KO is in bank 15 and BETADISK's RST #28 handler leads to the switch."""
    assert bank_read(zx, 15, 0x2003, 4) == b'FDKO'
    assert bank_read(zx, 15, 0x3DF9, 1) == b'\x0f'
    assert bank_read(zx, 3, 0x2663, 3) == bytes([0xC3, 0x80, 0x3F])
    assert bank_read(zx, 3, 0x3F80, 2) == bytes([0xE3, 0x32])


def t_fdi_list(zx, emu):
    """LIST of a generated FDI (sectors listed 1,9,2,10,... in each track)."""
    dot(zx, 'vdisk 0 /games/test.fdi')
    to_trdos(zx)
    text = trdos_list(zx)
    assert 'Title: FDITEST' in text, text
    assert 'random  <C> 24  32768 06000' in text, text
    assert 'second  <C>  2  40000 00500' in text, text


def t_fdi_load(zx, emu):
    """LOAD ... CODE from an FDI is byte-exact (the bulk read path)."""
    dot(zx, 'vdisk 0 /games/test.fdi')
    to_trdos(zx)
    got = load_code(zx, 'random', 32768, 6000)
    assert got == pattern(1, 6000), 'data differs at %d' % next(
        i for i in range(6000) if got[i] != pattern(1, 6000)[i])


def t_real_fdi(zx, emu, img=None, path='/games/real.fdi'):
    """A real disk: LIST, and the first two CODE files load byte-exact."""
    img = img or REAL
    dot(zx, 'vdisk 0 ' + path)
    to_trdos(zx)
    text = trdos_list(zx)
    assert 'File Name' in text, text
    n = 0
    for e in trdos_catalogue(img):
        name, kind, start, length = e[0], e[1], e[2], e[3]
        if kind != 'C' or start < 0x6000 or start + length > 0xFE00 or not name.strip():
            continue
        got = load_code(zx, name.rstrip(), start, length)
        assert got == trdos_file(img, e), 'file %r differs' % name
        n += 1
        if n == 2:
            break
    assert n, 'no CODE file to load'


def t_trd(zx, emu):
    """A TRD still goes through esxDOS's own model: LIST and LOAD as before."""
    dot(zx, 'vdisk 0 /games/test.trd')
    to_trdos(zx)
    text = trdos_list(zx)
    assert 'Title: TRDTEST' in text, text
    got = load_code(zx, 'random', 32768, 6000)
    assert got == pattern(1, 6000)


def t_scl(zx, emu):
    """An SCL image (VDISK.KO's fixed test still finds it)."""
    dot(zx, 'vdisk 0 /games/test.scl')
    to_trdos(zx)
    text = trdos_list(zx)
    assert 'sclfile <C>' in text, text
    got = load_code(zx, 'sclfile', 32768, 3000)
    assert got == pattern(7, 3000)


def t_two_drives(zx, emu):
    """FDI in A, TRD in B, then A again: each drive keeps its own image."""
    dot(zx, 'vdisk 0 /games/test.fdi')
    dot(zx, 'vdisk 1 /games/test.trd')
    to_trdos(zx)
    assert 'Title: FDITEST' in trdos_list(zx)
    drive(zx, 'b')
    text = trdos_list(zx)
    assert 'Title: TRDTEST' in text, text
    got = load_code(zx, 'random', 32768, 6000)
    assert got == pattern(1, 6000)
    drive(zx, 'a')
    text = trdos_list(zx)
    assert 'Title: FDITEST' in text, text
    got = load_code(zx, 'second', 40000, 500)
    assert got == b'hello' * 100


def drive(zx, letter):
    zx.press('SYM', 'B')                # *
    zx.type('"%s"\n' % letter)
    time.sleep(1)
    wait_prompt(zx)


def t_fdi_save(zx, emu):
    """SAVE ... CODE to an FDI (the bulk write path, catalogue and sector 9),
    then from drive B back to A (FDI.KO drops its caches and mounts again):
    LIST shows it, it loads byte-exact, the old files are intact."""
    dot(zx, 'vdisk 0 /games/test.fdi')
    dot(zx, 'vdisk 1 /games/test.trd')
    to_trdos(zx)
    data = pattern('save', 3000)
    zx.write(50000, data)
    zx.press('S')                       # SAVE
    zx.type('"saved"')
    zx.press('CAPS', 'SYM')
    zx.press('I')                       # CODE
    zx.type('50000,3000\n')
    time.sleep(1)
    wait_prompt(zx)
    drive(zx, 'b')
    trdos_list(zx)
    drive(zx, 'a')
    text = trdos_list(zx)
    assert 'saved   <C> 12  50000 03000' in text, text
    assert 'Free Sector 2506' in text, text
    assert load_code(zx, 'saved', 50000, 3000) == data
    assert load_code(zx, 'random', 32768, 6000) == pattern(1, 6000)


def t_fdi_format(zx, emu):
    """FORMAT on an FDI drive (esxDOS's own FORMAT: Write Track for every
    track, through FDI.KO's fast path for its byte loop). The new catalogue
    lists; after the emulator ends, the image on the card is still an FDI of
    the same layout with TR-DOS's interleave 1,9,2,10,... in its IDs (head 0
    on both sides, as TR-DOS writes them) and the new system sector. (FORMAT's direct zero writes go nowhere.)"""
    dot(zx, 'vdisk 0 /games/test.fdi')
    to_trdos(zx)
    zx.press('CAPS', 'SYM')
    zx.press('SYM', '0')                # FORMAT
    zx.type('"newdisk"\n')
    time.sleep(2)
    zx.press('F')                       # not TURBO
    end = time.time() + 900
    while 'Other key for TR-DOS' not in '\n'.join(screen(zx)):
        assert time.time() < end, 'FORMAT did not end; screen:\n' + '\n'.join(screen(zx))
        time.sleep(3)
    lines = screen(zx)
    assert '2544/2544' in lines, lines
    zx.press('N')
    wait_prompt(zx)
    text = trdos_list(zx)
    assert 'Title: newdisk' in text and '0 File(s)' in text, text
    assert 'Free Sector 2544' in text, text


def check_formatted(card, before):
    img = open(card, 'rb').read()
    at = FORMAT_AT
    after = img[at:at + len(before)]
    f0, f1 = fdi.parse(before), fdi.parse(after)
    assert (f1['cyls'], f1['heads'], f1['data']) == (f0['cyls'], f0['heads'], f0['data'])
    order = [1, 9, 2, 10, 3, 11, 4, 12, 5, 13, 6, 14, 7, 15, 8, 16]
    for (c, h, s0), (_, _, s1) in zip(f0['tracks'], f1['tracks']):
        assert [s['off'] for s in s1] == [s['off'] for s in s0], 'C%d H%d moved' % (c, h)
        assert [(s['C'], s['H'], s['R'], s['N']) for s in s1] == \
            [(c, 0, r, 1) for r in order], 'C%d H%d: IDs %s' % (c, h, s1[:3])
    sys9 = next(s for s in f1['tracks'][0][2] if s['R'] == 9)
    s9 = after[sys9['off']:sys9['off'] + 256]
    assert s9[0xE1:0xE3] == b'\x00\x01' and s9[0xE3] == 0x16 and s9[0xE7] == 0x10, s9[0xE0:0xF0].hex()
    assert s9[0xF5:0xFD] == b'newdisk ', s9[0xF5:0xFD]
    d = img.find(b'TEST    FDI\x20')      # its directory entry
    size = struct.unpack_from('<I', img, d + 28)[0]
    assert len(before) <= size < len(before) + 512, size
    SIZES.append((len(before), size))


# ---------------------------------------------------------------- loader level
# Started as games start: TR-DOS RUN runs "boot" from drive A, which loads
# "ldr" and calls it. (esxDOS's #3D2F needs this: it expects its own bank
# mapped, as it is after TR-DOS ran a program.) The loader then serves
# requests: Python writes the parameters and sets go; it reads with the
# parameters' drive, which is drive B, the odd FDI.
LOADER = r"""
        DEVICE NOSLOT64K
DOOR    EQU #3D2F               ; PUSH routine : JP #3D2F
OUT_CA  EQU #2A53               ; OUT (C),A : RET
INI_LP  EQU #3FE5               ; IN A,(#FF) : AND #C0 : JR Z : RET M : INI : JR
OUTI_LP EQU #3FCA               ; ... OUTI : JR
SIDE1   EQU #1FF6               ; side 1 in (#5D16), OUT (#FF)
OUT_CD  EQU #20B8               ; OUT (C),D : DJNZ : RET
VERIFY  EQU #208D               ; read sector A, then the list at HL up to a 01
        ORG #8000
        ld a,#AA
        ld (r_done),a           ; running
wait:   ei
        halt
        ld a,(p_go)
        or a
        jr z,wait
        xor a
        ld (p_go),a
        di
        ld a,(p_sys)
        ld c,#FF
        call out_ca
        ld a,#08                ; Restore
        call cmd
        ld a,(p_cyl)
        ld c,#7F
        call out_ca
        ld a,#18                ; Seek
        call cmd
        ld a,(p_cyl)
        ld c,#3F
        call out_ca
        ld a,(p_sec)
        ld c,#5F
        call out_ca
        ld a,(p_cmd)
        cp #F4
        jr z,format
        ld c,#1F
        call out_ca
        ld hl,(p_dest)
        ld bc,#007F
        call ini
result: ld (r_hl),hl
        ld (r_a),a
        ld a,b
        ld (r_b),a
        ld a,1
        ld (r_done),a
        jr wait
cmd:    ld c,#1F                ; send, then wait for INTRQ
        call out_ca
        ld c,#7F
ini:    ld de,INI_LP
        push de
        jp DOOR
out_ca: ld de,OUT_CA
        push de
        jp DOOR
format: ld a,(p_sys)            ; side 1, as IS-DOS's format.com does it
        ld (#5D16),a
        ld de,SIDE1
        call rom
        ld de,OUT_CD
        push de
        ld bc,#011F
        ld d,#F4                ; Write Track
        ld hl,back
        ex (sp),hl
        push hl
        jp DOOR
back:   ld hl,(p_dest)
        ld bc,#007F
        ld de,OUTI_LP
        call rom
        push hl
        push af
        xor a
        ld (#5CD6),a            ; TR-DOS's count of bad sectors
        inc a
        ld b,a                  ; sector 1, one try
        ld hl,7                 ; "no more sectors": 01 in the TR-DOS ROM
        ld de,VERIFY
        call rom
        pop af
        pop hl
        ld bc,(#5CD6 - 1)       ; B = bad sectors
        di
        jp result
rom:    push de
        jp DOOR
        ASSERT $ <= #8100
        ORG #8100
p_sys:  DB #3D
p_cyl:  DB 0
p_sec:  DB 1
p_cmd:  DB #80
p_dest: DW #A000
r_hl:   DW 0
r_b:    DB 0
r_a:    DB 0
r_done: DB 0
p_go:   DB 0
        SAVEBIN "loader.bin",#8000,#110
"""
P_GO, R_DONE = 0x810B, 0x810A


def basic_num(n):
    return str(n).encode() + b'\x0e\x00\x00' + struct.pack('<H', n) + b'\x00'


def basic_line(num, body):
    body += b'\x0d'
    return struct.pack('>H', num) + struct.pack('<H', len(body)) + body


def boot_disk(name='boot', trd=False, title='LOADER', td0=False):
    """TR-DOS disk (FDI): boot = RANDOMIZE USR 15619: REM : LOAD "ldr" CODE
    : RANDOMIZE USR 32768, and ldr = LOADER. With another name, the BASIC
    file is called that (no boot: BROWSE then runs the first BASIC file)."""
    src = os.path.join(ESX_BUILD, 'loader.asm')
    os.makedirs(ESX_BUILD, exist_ok=True)
    open(src, 'w').write(LOADER)
    subprocess.run(['sjasmplus', '--nologo', '--msg=war', src], cwd=ESX_BUILD, check=True)
    ldr = open(os.path.join(ESX_BUILD, 'loader.bin'), 'rb').read()
    usr = b'\xf9\xc0'                                   # RANDOMIZE USR
    prog = (basic_line(10, usr + basic_num(15619) + b':\xea:\xef"ldr"\xaf')
            + basic_line(20, usr + basic_num(32768)))
    d = TrdosDisk(title)
    d.add(name, prog + b'\x80\xaa' + struct.pack('<H', 10), start=len(prog), kind='B',
          length=len(prog))
    d.add('ldr', ldr, start=0x8000)
    return d.trd() if trd else d.td0() if td0 else d.fdi()


def start_loader(zx, odd='/games/odd.fdi'):
    dot(zx, 'vdisk 0 /games/boot.fdi')
    dot(zx, 'vdisk 1 ' + odd)
    to_trdos(zx)
    zx.press('R')                       # RUN: "boot"
    zx.press('ENTER')
    end = time.time() + 30
    while zx.read(R_DONE, 1) != b'\xaa':
        if time.time() > end:
            raise AssertionError('loader did not start; screen:\n' + '\n'.join(screen(zx)))
        time.sleep(0.5)


def run_loader(zx, cyl, side, sec, cmd, dest=0xA000, timeout=20):
    """-> (HL, B, A) after the INI loop, reading drive B."""
    zx.write(0x8100, bytes([0x2D | (0 if side else 0x10), cyl, sec, cmd])
             + struct.pack('<H', dest))
    zx.write(R_DONE, b'\0')
    zx.write(P_GO, b'\1')
    end = time.time() + timeout
    while time.time() < end:
        r = zx.read(0x8106, 5)
        if r[4] == 1:
            return struct.unpack('<H', r[:2])[0], r[2], r[3]
        time.sleep(0.3)
    raise AssertionError('loader did not finish; screen:\n' + '\n'.join(screen(zx)))


def t_loader_sectors(zx, emu):
    """Read Sector through 2A53 / 3FE5: 1024-byte sectors and 256-byte ones,
    with HL and B as INI leaves them."""
    start_loader(zx)
    _, lay = odd_image()
    for cyl, side, r in ((0, 1, 16), (1, 0, 1), (2, 1, 9), (2, 0, 4), (1, 0, 5)):
        sec = next(s for s in lay[cyl, side] if s[2] == r)
        size = 128 << sec[3]
        zx.write(0xA000, b'\xee' * (size + 16))
        hl, b, a = run_loader(zx, cyl, side, r, 0x80)
        got = zx.read(0xA000, size + 16)
        assert got[:size] == sec[5][:size], 'C%d H%d R%d: data differs' % (cyl, side, r)
        assert got[size:] == b'\xee' * 16, 'C%d H%d R%d: wrote past the sector' % (cyl, side, r)
        assert hl == 0xA000 + size and b == (0x00 - size) & 0xFF, (hex(hl), b)
        assert a == 0x80, 'loop ended with %02X' % a


def t_loader_track(zx, emu):
    """Read Address gives an ID of the track; Read Track gives the raw track
    (esx.track_model), both through 3FE5."""
    start_loader(zx)
    _, lay = odd_image()
    zx.write(0xA000, b'\xee' * 16)
    hl, b, a = run_loader(zx, 1, 0, 1, 0xC0)
    got = zx.read(0xA000, 8)
    assert hl == 0xA006 and got[6:] == b'\xee\xee', (hex(hl), got.hex())
    assert got[:4] in [bytes(s[:4]) for s in lay[1, 0]], got.hex()
    for cyl, side in ((0, 0), (1, 0), (2, 1)):
        zx.write(0xA000, b'\xee' * (TRACK_LEN + 16))
        hl, b, a = run_loader(zx, cyl, side, 1, 0xE0)
        got = zx.read(0xA000, TRACK_LEN + 16)
        assert hl == 0xA000 + TRACK_LEN, 'C%d: HL %04X' % (cyl, hl)
        assert got[TRACK_LEN:] == b'\xee' * 16
        check_track(got[:TRACK_LEN], lay[cyl, side], 'C%d H%d' % (cyl, side))


def t_loader_format(zx, emu):
    """Write Track as IS-DOS's format.com and doctor.com do it: #1FF6 (side 1),
    #20B8 (send the command), #3FCA (the track), #208D (verify one sector).
    #1FF6 and #20B8 are T4 entries; without them esxDOS stops with a red border and HALT."""
    start_loader(zx)
    _, lay = odd_image()
    trk = b'\x4e' * 10 + b'\0' * 12
    for r in (1, 2, 3, 4, 9):                       # format.com's track
        trk += (b'\xf5' * 3 + bytes([0xFE, 2, 1, r, 3, 0xF7]) + b'\x4e' * 18 + b'\0' * 12
                + b'\xf5' * 3 + b'\xfb' + bytes([0xE0 + r]) * 1024 + b'\xf7'
                + b'\x4e' * 18 + b'\0' * 12)
    trk += b'\x4e' * (TRACK_LEN + 16 - len(trk))
    zx.write(0xA000, trk)
    before = zx.read(0x4000, 0x1B00)
    # p_sys selects side 0 here: #1FF6 has to change it
    hl, b, a = run_loader(zx, 2, 0, 1, 0xF4)
    assert a & 0x80, 'loop ended with %02X' % a
    # #208D reads the sector to HL too: into the ROM, not on into the screen
    assert zx.read(0x4000, 0x1B00) == before, 'the screen changed'
    assert b == 0, '#208D with HL = 7 read other sectors: %d bad' % b
    assert 0xA000 + TRACK_LEN <= hl <= 0xA000 + TRACK_LEN + 1, hex(hl)
    for r in (1, 9):
        zx.write(0xA000, b'\xee' * 1040)
        run_loader(zx, 2, 1, r, 0x80)
        assert zx.read(0xA000, 1040) == bytes([0xE0 + r]) * 1024 + b'\xee' * 16, 'side 1, R%d' % r
        run_loader(zx, 2, 0, r, 0x80)               # side 0 is as it was
        want = next(s for s in lay[2, 0] if s[2] == r)[5]
        assert zx.read(0xA000, 1024) == want, 'side 0, R%d' % r


# ---------------------------------------------------------------- BROWSE
def browse_launch(zx, folder, letter, caps=False):
    """.browse in folder, find the first file starting with letter, ENTER.
    caps: hold Caps Shift while the plugin starts (TR-DOS prompt)."""
    dot(zx, 'cd ' + folder)
    dot(zx, 'browse', wait=4)
    zx.press('CAPS', 'F')               # find mode
    zx.press(letter)
    time.sleep(0.5)
    zx.press('ENTER', gap=0)
    if caps:
        from zrcp import KEYMAP
        r, b = KEYMAP['CAPS']
        rows = [0x1F] * 8
        rows[r] &= ~(1 << b)
        zx.cmd('set-ui-io-ports ' + ''.join('%02X' % v for v in rows) + '00')
        time.sleep(3)
        zx.cmd('set-ui-io-ports ' + '1F' * 8 + '00')


def wait_loader(zx, timeout=30):
    end = time.time() + timeout
    while zx.read(R_DONE, 1) != b'\xaa':
        if time.time() > end:
            raise AssertionError('the disk did not start; screen:\n' + '\n'.join(screen(zx)))
        time.sleep(0.5)


def need_plugin():
    if not os.path.isdir(os.path.join(BROWSE_DIR, 'BIN')):
        raise SkipTest('no BROWSE in %s (set BROWSE_DIR, or run make)' % BROWSE_DIR)
    if 'BIN/BPLUGINS/FDI' not in patched():
        raise SkipTest('no build/esx/FDI: run tools/patch_betadisk.py with --browse')


def t_browse_boot(zx, emu):
    """BROWSE, ENTER on an FDI with 'boot': TR-DOS runs it (the boot program
    loads and starts the loader from the FDI)."""
    browse_launch(zx, 'games', 'B')
    wait_loader(zx)


def t_browse_basic(zx, emu):
    """An FDI without 'boot': the plugin writes /tmp/trd_auto.tap, which
    runs its first BASIC file ('game'); checked in the card afterwards."""
    browse_launch(zx, 'auto', 'G')
    wait_loader(zx)


def t_browse_prompt(zx, emu):
    """Caps Shift held while the plugin starts: the TR-DOS prompt, with the
    FDI in drive A."""
    browse_launch(zx, 'games', 'B', caps=True)
    wait_prompt(zx)
    text = trdos_list(zx)
    assert 'Title: LOADER' in text and 'ldr     <C>' in text, text


def t_browse_trd(zx, emu):
    """A TRD from BROWSE (its own TRD plugin), with the patched BETADISK."""
    browse_launch(zx, 'xtrd', 'B')
    wait_loader(zx)


def attach(zx, unit):
    zx.press('CAPS', 'U')               # _DSK: attach the selected image
    time.sleep(1.5)
    zx.press(unit)
    zx.press('ENTER')
    time.sleep(1.5)


def t_browse_attach(zx, emu):
    """Caps Shift + U (the patched _DSK): BOOT.FDI to unit 1, then TEST.SCL
    (the SCL test, moved by the patch) to unit 0. TR-DOS lists both
    drives and loads from the FDI."""
    dot(zx, 'cd games')
    dot(zx, 'browse', wait=4)
    zx.press('CAPS', 'F')               # find mode: first name with B
    zx.press('B')
    time.sleep(0.5)
    zx.press('CAPS', 'SPACE')           # leave find mode
    time.sleep(0.5)
    attach(zx, '1')
    for _ in range(2):                  # last entry (TEST.TRD); the first press
        zx.press('CAPS', 'A')           # may only clear the status message
        time.sleep(0.7)
    zx.press('CAPS', '7')               # up: TEST.SCL
    time.sleep(0.7)
    attach(zx, '0')
    zx.press('CAPS', 'SPACE')           # BREAK: leave BROWSE
    time.sleep(2)
    to_trdos(zx)
    text = trdos_list(zx)
    assert 'sclfile <C>' in text, text
    drive(zx, 'b')
    text = trdos_list(zx)
    assert 'Title: LOADER' in text, text
    got = load_code(zx, 'ldr', 0x8000, 0x110)
    assert got[:2] == b'\x3e\xaa', got[:4].hex()


# ---------------------------------------------------------------- TD0
def t_td0_list(zx, emu):
    """LIST of a TD0 (catalogue sectors packed: runs, 2-byte pattern)."""
    dot(zx, 'vdisk 0 /td0/test.td0')
    to_trdos(zx)
    text = trdos_list(zx)
    assert 'Title: TD0TEST' in text, text
    assert 'random  <C> 24  32768 06000' in text, text
    assert 'runs    <C> 20  40000 05000' in text, text
    assert 'second  <C>  2  50000 00500' in text, text


def t_td0_load(zx, emu):
    """LOAD ... CODE from a TD0 is byte-exact: raw sectors, runs, raw again."""
    dot(zx, 'vdisk 0 /td0/test.td0')
    to_trdos(zx)
    assert load_code(zx, 'random', 32768, 6000) == pattern(1, 6000)
    assert load_code(zx, 'runs', 40000, 5000) == runs(3, 5000)
    assert load_code(zx, 'second', 50000, 500) == b'hello' * 100


def t_td0_save(zx, emu):
    """SAVE ... CODE to a TD0 whose sectors are all stored raw, then from
    drive B back to A (mounted again): LIST shows it, it loads byte-exact.
    Afterwards (check_td0_saved) the image on the card has the same size,
    the file's data and each sector's CRC byte."""
    dot(zx, 'vdisk 0 /td0/raw.td0')
    dot(zx, 'vdisk 1 /games/test.trd')
    to_trdos(zx)
    data = pattern('save', 3000)
    zx.write(50000, data)
    save_code(zx, 'saved', 50000, 3000)
    wait_prompt(zx)
    drive(zx, 'b')
    trdos_list(zx)
    drive(zx, 'a')
    text = trdos_list(zx)
    assert 'saved   <C> 12  50000 03000' in text, text
    assert 'Free Sector 2486' in text, text
    assert load_code(zx, 'saved', 50000, 3000) == data
    assert load_code(zx, 'runs', 40000, 5000) == runs(3, 5000)


def save_code(zx, name, addr, length):
    zx.press('S')                       # SAVE
    zx.type('"%s"' % name)
    zx.press('CAPS', 'SYM')
    zx.press('I')                       # CODE
    zx.type('%d,%d\n' % (addr, length))
    time.sleep(1)


def check_td0_saved(card, before):
    img = open(card, 'rb').read()
    after = img[TD0_AT:TD0_AT + len(before)]
    f = td0.parse(after)
    assert f['end'] == td0.parse(before)['end'], 'image size changed'
    for _, _, _, secs in f['tracks']:
        for sec in secs:
            assert sec['enc'] == 0 and not sec['flags'] & (td0.F_CRC | td0.F_DEL), sec['flags']
            assert td0.crc(sec['data']) & 0xFF == sec['crc'], 'C%d R%d: CRC byte' % (sec['C'], sec['R'])
    e = next(e for e in trdos_catalogue(after) if e[0] == 'saved   ')
    assert trdos_file(after, e) == pattern('save', 3000)


def t_td0_save_packed(zx, emu):
    """SAVE to a TD0 whose free sectors are packed: they can't be written in
    place, so the write ends with Write Fault; TR-DOS reports a disk error.
    The image is not changed (checked afterwards)."""
    dot(zx, 'vdisk 0 /td0/test.td0')
    to_trdos(zx)
    zx.write(50000, pattern('save', 3000))
    save_code(zx, 'saved', 50000, 3000)
    end = time.time() + 30
    while True:
        text = '\n'.join(screen(zx))
        if 'rror' in text or 'Retry' in text:
            break
        assert time.time() < end, 'no disk error; screen:\n' + text
        time.sleep(1)


def t_td0_loader_sectors(zx, emu):
    """Read Sector through 2A53 / 3FE5 on esx.odd_td0: raw and packed
    sectors of 256 and 1024 bytes, a raw one shorter than its N (padded with
    zeros), a deleted one, one with a CRC error. A sector without data and
    one without ID give nothing (Record Not Found)."""
    start_loader(zx, '/td0/odd.td0')
    _, lay = odd_td0()
    for cyl, side, r in ((0, 1, 16), (0, 0, 2), (0, 0, 1), (1, 0, 1), (2, 1, 9), (2, 0, 3),
                         (1, 0, 5), (1, 0, 3), (1, 0, 2), (2, 1, 1)):
        sec = next(s for s in lay[cyl, side] if s[2] == r)
        size = 128 << sec[3]
        zx.write(0xA000, b'\xee' * (size + 16))
        hl, b, a = run_loader(zx, cyl, side, r, 0x80)
        got = zx.read(0xA000, size + 16)
        assert got[:size] == sec[5][:size], 'C%d H%d R%d: data differs' % (cyl, side, r)
        assert got[size:] == b'\xee' * 16, 'C%d H%d R%d: wrote past the sector' % (cyl, side, r)
        assert hl == 0xA000 + size and b == (0x00 - size) & 0xFF, (hex(hl), b)
        assert a == 0x80, 'loop ended with %02X' % a
    for r in (6, 7):
        zx.write(0xA000, b'\xee' * 16)
        hl, b, a = run_loader(zx, 1, 0, r, 0x80)
        assert hl == 0xA000 and zx.read(0xA000, 16) == b'\xee' * 16, 'R%d: HL %04X' % (r, hl)


def t_td0_loader_track(zx, emu):
    """Read Address and Read Track on esx.odd_td0 (its tracks are stored
    out of order: 0, 2, 1); the sector without data reads as zeros with a
    bad CRC, the one without ID is not there."""
    start_loader(zx, '/td0/odd.td0')
    _, lay = odd_td0()
    zx.write(0xA000, b'\xee' * 16)
    hl, b, a = run_loader(zx, 1, 0, 1, 0xC0)
    got = zx.read(0xA000, 8)
    assert hl == 0xA006 and got[6:] == b'\xee\xee', (hex(hl), got.hex())
    assert got[:4] in [bytes(s[:4]) for s in lay[1, 0]], got.hex()
    for cyl, side in ((1, 0), (0, 1), (2, 1), (1, 1)):
        zx.write(0xA000, b'\xee' * (TRACK_LEN + 16))
        hl, b, a = run_loader(zx, cyl, side, 1, 0xE0)
        got = zx.read(0xA000, TRACK_LEN + 16)
        assert hl == 0xA000 + TRACK_LEN, 'C%d: HL %04X' % (cyl, hl)
        assert got[TRACK_LEN:] == b'\xee' * 16
        check_track(got[:TRACK_LEN], lay[cyl, side], 'C%d H%d' % (cyl, side))


def t_real_td0(zx, emu):
    """A real TD0 (raw, pattern and run sectors, one sector without ID):
    LIST, and the first two CODE files load byte-exact."""
    t_real_fdi(zx, emu, REAL_TD0, '/td0/real.td0')


def t_browse_td0_boot(zx, emu):
    """BROWSE, ENTER on a TD0 with 'boot' (the TD0 plugin): TR-DOS runs it."""
    browse_launch(zx, 'td0', 'B')
    wait_loader(zx)


def t_browse_td0_basic(zx, emu):
    """A TD0 without 'boot': the TD0 plugin finds its first BASIC file in
    the catalogue (packed sectors) and runs it through /tmp/trd_auto.tap."""
    browse_launch(zx, 'td0auto', 'G')
    wait_loader(zx)


def t_browse_td0_attach(zx, emu):
    """Caps Shift + U on BOOT.TD0 (the patched _DSK): attached to unit 1,
    TR-DOS lists it and loads from it."""
    dot(zx, 'cd td0')
    dot(zx, 'browse', wait=4)
    zx.press('CAPS', 'F')               # find mode: first name with B
    zx.press('B')
    time.sleep(0.5)
    zx.press('CAPS', 'SPACE')           # leave find mode
    time.sleep(0.5)
    attach(zx, '1')
    zx.press('CAPS', 'SPACE')           # BREAK: leave BROWSE
    time.sleep(2)
    to_trdos(zx)
    drive(zx, 'b')
    text = trdos_list(zx)
    assert 'Title: LOADTD0' in text, text
    got = load_code(zx, 'ldr', 0x8000, 0x110)
    assert got[:2] == b'\x3e\xaa', got[:4].hex()


ISDOS_FDI = os.environ.get('ESX_ISDOS_FDI') or os.path.expanduser(
    '~/yd/zx/sources/disasm/Classic_2000_2000/isdos-classic.fdi')


def t_browse_isdos(zx, emu):
    """IS-DOS (5 x 1024-byte sectors, no TR-DOS catalogue) from BROWSE. Its
    boot reads TR-DOS ROM bytes #3F0B / #3F15 to pick the TR-DOS version and
    calls TR-DOS 5.03's #1E36, which esxDOS's TR-DOS lacks (magenta border
    and HALT before the T4 entries). Its file manager appears (green menu
    bar on the top line), then ENTER opens the BOOT folder."""
    browse_launch(zx, 'games', 'I')
    end = time.time() + 90
    while True:
        bar = zx.read(0x5800 + 32, 32)              # the menu bar: green paper
        if sum(1 for a in bar if (a >> 3) & 7 == 4) == 32:
            break
        assert time.time() < end, 'no IS-DOS screen; PC %04X' % zx.regs()['PC']
        time.sleep(2)
    time.sleep(3)
    before = zx.read(0x4000, 0x1800)
    zx.press('ENTER')                               # open the BOOT folder
    time.sleep(10)
    assert zx.read(0x5800 + 32, 32) == bar, 'IS-DOS screen gone'
    assert zx.read(0x4000, 0x1800) != before, 'the folder did not open'


BROWSE_TESTS = (t_browse_boot, t_browse_basic, t_browse_prompt, t_browse_trd, t_browse_attach,
                t_browse_isdos, t_browse_td0_boot, t_browse_td0_basic, t_browse_td0_attach)

TESTS = [t_boot, t_fdi_list, t_fdi_load, t_fdi_save, t_fdi_format, t_real_fdi, t_trd, t_scl, t_two_drives,
         t_loader_sectors, t_loader_track, t_loader_format,
         t_td0_list, t_td0_load, t_td0_save, t_td0_save_packed, t_td0_loader_sectors,
         t_td0_loader_track, t_real_td0] + list(BROWSE_TESTS)
REAL = None
REAL_TD0 = None
FORMAT_AT = None
TD0_AT = None
SIZES = []


def card_files():
    trd = fdi_disk('TRDTEST')
    files = {'GAMES/TEST.FDI': fdi_disk().fdi(),
             'GAMES/TEST.TRD': trd.trd(),
             'GAMES/TEST.SCL': scl_image([('sclfile', 'C', 32768, pattern(7, 3000))]),
             'GAMES/ODD.FDI': odd_image()[0],
             'GAMES/BOOT.FDI': boot_disk(),
             'AUTO/GAME.FDI': boot_disk('game'),
             'XTRD/BOOT.TRD': boot_disk(trd=True, title='LOADTRD'),
             'TD0/TEST.TD0': td0_disk().td0(),
             'TD0/RAW.TD0': td0_disk('RAWTD0').td0('raw'),
             'TD0/ODD.TD0': odd_td0()[0],
             'TD0/BOOT.TD0': boot_disk(title='LOADTD0', td0=True),
             'TD0AUTO/GAME.TD0': boot_disk('game', td0=True)}
    if REAL:
        files['GAMES/REAL.FDI'] = REAL
    if REAL_TD0:
        files['TD0/REAL.TD0'] = REAL_TD0
    return files


def main(names):
    global REAL, REAL_TD0
    try:
        REAL = real_disk()
    except SkipTest:
        REAL = None
    try:
        REAL_TD0 = real_disk('td0')
    except SkipTest:
        REAL_TD0 = None
    failed = 0
    for t in TESTS:
        if names and t.__name__ not in names:
            continue
        if t is t_real_fdi and not REAL:
            print('SKIP', t.__name__, '(no real FDI)')
            continue
        if t is t_real_td0 and not REAL_TD0:
            print('SKIP', t.__name__, '(no real TD0)')
            continue
        try:
            if t in BROWSE_TESTS:
                need_plugin()
            if t is t_browse_isdos and not os.path.exists(ISDOS_FDI):
                raise SkipTest('no IS-DOS image (set ESX_ISDOS_FDI)')
            files = card_files()
            if t is t_browse_isdos:
                files['GAMES/ISDOS.FDI'] = open(ISDOS_FDI, 'rb').read()
            card = make_card(files, replace=patched(), browse=t in BROWSE_TESTS)
            if t is t_fdi_format:
                global FORMAT_AT
                before = files['GAMES/TEST.FDI']
                FORMAT_AT = open(card, 'rb').read().find(before)
                assert FORMAT_AT > 0
            if t in (t_td0_save, t_td0_save_packed):
                global TD0_AT
                before = files['TD0/RAW.TD0' if t is t_td0_save else 'TD0/TEST.TD0']
                TD0_AT = open(card, 'rb').read().find(before)
                assert TD0_AT > 0
            with esxdos(card=card, exit_after=1500) as (zx, emu):
                t(zx, emu)
            if t is t_td0_save:
                check_td0_saved(card, before)
            if t is t_td0_save_packed:
                assert open(card, 'rb').read()[TD0_AT:TD0_AT + len(before)] == before, \
                    'the TD0 changed'
            if t is t_fdi_format:
                check_formatted(card, before)
                print('     image %d bytes, %d after FORMAT' % SIZES[-1])
            if t is t_browse_basic:
                assert b'TRD AUTO' in open(card, 'rb').read() and \
                    b'\xf7"game"    \x0d' in open(card, 'rb').read(), 'no /tmp/trd_auto.tap'
            print('PASS', t.__name__)
        except SkipTest as e:
            print('SKIP', t.__name__, '(%s)' % e)
        except Exception:
            failed += 1
            print('FAIL', t.__name__)
            traceback.print_exc(limit=4)
    print('%d failed' % failed)
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
