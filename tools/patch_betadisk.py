#!/usr/bin/env python3
"""Build FDI support for esxDOS 0.8.9's Beta Disk emulation.

    patch_betadisk.py --sys /path/to/esxdos/SYS [--browse /path/to/BROWSE]
                      [--build build/esx]

Output, to copy to /SYS/ on the card:
  BETADISK.SYS  your BETADISK.SYS with src/esx/betahook.asm added at its end
                and its start-up pointed at it
  VDISK.KO      your VDISK.KO with its SCL test fixed: it compared the 8 bytes
                of "SINCLAIR" but never looked at the result, so every file
                that is not a TRD was mounted as an SCL image (an FDI too).
                Now only a real SCL is; any other file is a plain disk of
                512-byte blocks, which FDI.KO reads.
  FDI.KO        the WD1793 model and the FDI and TD0 layers, loaded into
                DivMMC bank 15

With --browse (Bob Fossil's BROWSE folder, which has plugins/src/plugin.asm
and plugins/esxdos.asm), also, to copy to /BIN/BPLUGINS/:
  FDI           the BROWSE plugin for .FDI files (src/browse/fdi.asm with
                the shared src/browse/disk.asm, GPL v2, based on BROWSE's
                trd.asm): ENTER starts the disk as the TRD plugin does, Caps
                Shift held gives the TR-DOS prompt
  TD0           the same for plain Teledisk .TD0 files (src/browse/td0.asm)
  _DSK          your BROWSE's _DSK (Caps Shift + U, attach to a unit) taking
                .FDI and .TD0 as well as .TRD and .SCL (src/browse/dskfdi.asm)

The tool stops if a file is not the 0.8.9 one (MD5) or if any byte it relies
on is not what it expects. No esxDOS bytes are part of this repository: the
patched files are made from your own copies.
"""
import argparse
import hashlib
import os
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(ROOT, 'src', 'esx')

BETADISK_MD5 = '64a7ea5a4690c76bedcaed67874a0505'   # esxDOS 0.8.9
VDISK_MD5 = '7f8f7ed83b6c7ad1eee4aadc27c68f22'
DSK_MD5 = '54a59c3398e9e5c54321717f139a8b67'        # BROWSE's BIN/BPLUGINS/_DSK
DSK_ORG, DSK_SIZE = 0x8000, 0x908
DSK_OLD = bytes.fromhex('11b2880604cd4f812805')   # LD DE,".SCL" / LD B,4 / CALL cmp / JR Z
ORG = 0x2000
MAX_SIZE = 0x1C00               # esxDOS loads at most this much into bank 3

# address -> bytes expected there (checked before patching)
EXPECT = {
    0x201B: bytes.fromhex('c37c27'),            # JP #277C: end of start-up
    0x2663: bytes.fromhex('e3328b237e23e3'),    # RST #28 handler: EX (SP),HL / LD (#238B),A / LD A,(HL) / INC HL / EX (SP),HL
    0x266A: bytes.fromhex('e5f5'),              # ... PUSH HL / PUSH AF (BD_RST28_GO)
    0x22D0: bytes.fromhex('ef8ee6c028fa'),      # read loop: RST #28 #8E / AND #C0 / JR Z
    0x2265: bytes.fromhex('ef8ee6c028fa'),      # write loop
    0x2338: bytes.fromhex('ef8ee6c028faf8efe818f5'),  # plain read loop: ... RET M / INI / JR
    0x22C6: bytes.fromhex('200f'),              # #22C0 goes on at #22D7 after the first DRQ
    0x229B: bytes.fromhex('eff418c6'),          # write: OUTI / JR #2265
    0x22DC: bytes.fromhex('3a8723fe80'),        # LD A,(#2387) / CP #80 (BD_CMD)
    0x22FD: bytes.fromhex('3a8a23'),            # LD A,(#238A) (BD_UNIT)
    0x2087: bytes.fromhex('216326'),            # LD HL,#2663 (RST #28 target)
    0x2201: bytes.fromhex('116f331a13bd'),      # LD DE,#336F / LD A,(DE) / INC DE / CP L (lookup)
    0x21D7: bytes.fromhex('cd0122'),            # CALL #2201
}
TRDOS_MD5 = '2e0ef5b18368c4d432ec983cb34c6616'  # TRDOS54T.KO (esxDOS 0.8.9)
KO_EXPECT = {                                   # TRDOS54T.KO, main overlay at #2713
    0x336F: bytes.fromhex('532a1335'),          # the #3D2F table: #2A53 -> #3513
    0x35D8: bytes.fromhex('d5e5c5eb'),          # LD A,(HL) for #0207 / #1D73
    0x2B25: bytes.fromhex('cd1e2def a6e680'.replace(' ', '')),   # = TR-DOS 5.03 #3EB2
    0x3153: bytes.fromhex('ef9ec9'),            # OUT (#3F),A : RET
    0x2D29: bytes.fromhex('3a165de66f18f3'),    # = #1FF6: LD A,(#5D16) / AND #6F / JR #2D23
    0x2D47: bytes.fromhex('efa2e53e80eff1c5'),  # = #208D: OUT (#5F),A / PUSH HL / LD A,#80 / OUT (#1F),A / PUSH BC
    0x2D8F: bytes.fromhex('efd810f5c9'),        # = #20B8: OUT (C),D / DJNZ #2D88 / RET
}


# VDISK.KO (ORG #2800), SCL test at #2985:
#   L: LD A,(DE) / INC DE / CPI / JP PE,L / LD A,C / OR A / CALL #2969 / RET C
# becomes
#   L: LD A,(DE) / INC DE / CPI / JR NZ,#296C / JP PE,L / CALL #2969 / RET C
# (#296C: SCF / RET = "not SCL"; after 8 equal bytes Z is set and #2969 says SCL)
VDISK_AT = 0x2987 - 0x2800
VDISK_OLD = bytes.fromhex('eda1ea852979b7cd6929d8')
VDISK_NEW = bytes.fromhex('eda120e1ea8529cd6929d8')


def check(path, md5_want):
    data = open(path, 'rb').read()
    md5 = hashlib.md5(data).hexdigest()
    if md5 != md5_want:
        sys.exit('%s: MD5 %s, not the version this tool knows (%s)' % (path, md5, md5_want))
    return data


def asm(src, build, sym):
    subprocess.run(['sjasmplus', '--nologo', '--msg=war', '--sym=' + sym, src],
                   cwd=build, check=True)


def symbols(path):
    syms = {}
    for line in open(path):
        if ': EQU ' in line:
            k, v = line.split(': EQU ')
            syms[k.strip()] = int(v.strip(), 16)
    return syms


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--sys', required=True,
                    help="esxDOS 0.8.9's SYS folder (BETADISK.SYS, VDISK.KO)")
    ap.add_argument('--browse', help="BROWSE's folder: also build its FDI plugin")
    ap.add_argument('--build', default=os.path.join(ROOT, 'build', 'esx'))
    a = ap.parse_args()
    a.build = os.path.abspath(a.build)  # sjasmplus runs in it
    if a.browse:
        inc = os.path.join(os.path.abspath(a.browse), 'plugins', 'src')
        for f in (os.path.join(inc, 'plugin.asm'), os.path.join(inc, '..', 'esxdos.asm')):
            if not os.path.exists(f):
                sys.exit('--browse: %s not found' % f)
        dsk = bytearray(check(os.path.join(a.browse, 'BIN', 'BPLUGINS', '_DSK'), DSK_MD5))
        if len(dsk) != DSK_SIZE or dsk[0x70:0x7A] != DSK_OLD:
            sys.exit('_DSK: not as expected')

    orig = check(os.path.join(a.sys, 'BETADISK.SYS'), BETADISK_MD5)
    vdisk = bytearray(check(os.path.join(a.sys, 'VDISK.KO'), VDISK_MD5))
    ko = check(os.path.join(a.sys, 'TRDOS54T.KO'), TRDOS_MD5)
    for addr, want in KO_EXPECT.items():
        if ko[addr - 0x2713:addr - 0x2713 + len(want)] != want:
            sys.exit('TRDOS54T.KO at %04X: not as expected' % addr)
    if vdisk[VDISK_AT:VDISK_AT + len(VDISK_OLD)] != VDISK_OLD:
        sys.exit('VDISK.KO: SCL test not as expected')
    vdisk[VDISK_AT:VDISK_AT + len(VDISK_NEW)] = VDISK_NEW
    for addr, want in EXPECT.items():
        got = orig[addr - ORG:addr - ORG + len(want)]
        if got != want:
            sys.exit('BETADISK.SYS at %04X: %s, expected %s' % (addr, got.hex(), want.hex()))

    os.makedirs(a.build, exist_ok=True)
    asm(os.path.join(SRC, 'fdiko.asm'), a.build, os.path.join(a.build, 'fdiko.sym'))
    asm(os.path.join(SRC, 'betahook.asm'), a.build, os.path.join(a.build, 'hook.sym'))
    hook = open(os.path.join(a.build, 'hook.bin'), 'rb').read()
    syms = symbols(os.path.join(a.build, 'hook.sym'))
    if syms['oi_init'] != ORG + len(orig):
        sys.exit('betahook.asm must start at the end of BETADISK.SYS (%04X)' % (ORG + len(orig)))

    out = bytearray(orig) + hook
    if len(out) > MAX_SIZE:
        sys.exit('patched BETADISK.SYS is %d bytes, more than esxDOS loads (%d)'
                 % (len(out), MAX_SIZE))
    jp = 0x201B - ORG
    out[jp:jp + 3] = bytes([0xC3, syms['oi_init'] & 0xFF, syms['oi_init'] >> 8])
    with open(os.path.join(a.build, 'BETADISK.SYS'), 'wb') as f:
        f.write(out)

    with open(os.path.join(a.build, 'VDISK.KO'), 'wb') as f:
        f.write(vdisk)

    fdiko = open(os.path.join(a.build, 'FDI.KO'), 'rb').read()
    assert len(fdiko) == 0x2000
    print('BETADISK.SYS: %d bytes (%d added), VDISK.KO, FDI.KO: %d bytes, in %s'
          % (len(out), len(hook), len(fdiko), a.build))
    if a.browse:
        for name in ('FDI', 'TD0'):
            subprocess.run(['sjasmplus', '--nologo', '--msg=war', '-I' + inc,
                            '--sym=' + os.path.join(a.build, name.lower() + 'plug.sym'),
                            os.path.join(ROOT, 'src', 'browse', name.lower() + '.asm')],
                           cwd=a.build, check=True)
            print('%s (BROWSE plugin): %d bytes'
                  % (name, os.path.getsize(os.path.join(a.build, name))))
        asm(os.path.join(ROOT, 'src', 'browse', 'dskfdi.asm'), a.build,
            os.path.join(a.build, 'dskfdi.sym'))
        jp = open(os.path.join(a.build, 'dsk_jp.bin'), 'rb').read()
        ext = open(os.path.join(a.build, 'dsk_ext.bin'), 'rb').read()
        dsk[0x70:0x7A] = jp
        dsk += ext
        with open(os.path.join(a.build, '_DSK'), 'wb') as f:
            f.write(dsk)
        print('_DSK: %d bytes (%d added)' % (len(dsk), len(ext)))


if __name__ == '__main__':
    main()
