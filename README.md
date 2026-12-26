# FDI and TD0 images on esxDOS 0.8.9 (stock ROM, BROWSE, NMI browser kept)

Adds FDI and plain Teledisk TD0 images (TR-DOS, IS-DOS, protected disks) to
esxDOS's own Beta Disk emulation, without replacing the ROM. Design and
findings: `ESXDOS_PLAN.md`.

esxDOS is not part of this repository. You build from your own copy of the
esxDOS 0.8.9 release; every file taken from it is MD5-checked.

## Build

Installing on a card, step by step, with backup and uninstall: `INSTALL.md`.

    make                          # build/esx/
    make install                  # build/divmmc-fdi.zip: SYS/ and BIN/ to unzip onto the card
    make test                     # tests/test_esx.py (T=t_fdi_load for one test)
    make clean                    # make distclean also removes build/esxdos089

Needs `sjasmplus` on the PATH, `unzip`, and `zip` for `make install`. `make` unpacks:
- esxDOS 0.8.9 from `ESXDOS_ZIP` (default `~/Downloads/esxdos089.zip`) into
  `build/esxdos089/`; set `ESXDOS_DIR` to use an unpacked copy instead;
- BROWSE from `BROWSE_ZIP` (default `~/Downloads/BROWSE_latest.zip`) into
  `build/browse/`; set `BROWSE` to use an unpacked copy, or `BROWSE=` (empty)
  to leave out the BROWSE files.
`make` runs:

    python3 tools/patch_betadisk.py --sys /path/to/esxdos089/SYS [--browse /path/to/BROWSE]

It takes `BETADISK.SYS` and `VDISK.KO` from your esxDOS 0.8.9 and writes to `build/esx/` the three files to copy to
`/SYS/` on the card:

| File | What it is |
|---|---|
| `BETADISK.SYS` | yours, with `src/esx/betahook.asm` added (363 bytes): at boot it loads `FDI.KO` into DivMMC bank 15, points BETADISK's `RST #28` handler (its WD1793 port operations) at a switch in bank 3, and adds the TR-DOS 5.03 entries IS-DOS needs |
| `FDI.KO` | `src/esx/fdiko.asm`: the WD1793 model and the FDI and TD0 layers (`src/emu/`), reading and writing the image through esxDOS's vdisk block calls |
| `VDISK.KO` | yours, with a one-instruction fix: its SCL test never looked at the result of the `SINCLAIR` comparison, so every file that is not a TRD (an FDI or TD0 too) was mounted as an SCL image |

For Bob Fossil's BROWSE, add `--browse /path/to/BROWSE` (its release folder,
with `plugins/`). That also builds, for `/BIN/BPLUGINS/`:

| File | What it is |
|---|---|
| `FDI` | the `.FDI` plugin, `src/browse/fdi.asm` with `src/browse/disk.asm` (GPL v2, based on BROWSE's `trd.asm`): ENTER starts the disk (`boot`, or else its first BASIC file); Caps Shift held while it starts gives the TR-DOS prompt with the disk in drive A |
| `TD0` | the `.TD0` plugin, `src/browse/td0.asm` with `src/browse/disk.asm`: the same, but it reads the catalogue from the image's first track, decoding packed sectors |
| `_DSK` | yours (MD5-checked), patched by `src/browse/dskfdi.asm` so that Caps Shift + U (attach to a unit) takes `.FDI` and `.TD0` as well as `.TRD` and `.SCL` |

## Sources

| File | What it is |
|---|---|
| `src/esx/esx.inc` | esxDOS 0.8.9 and `BETADISK.SYS` addresses and calls (found by disassembly), bank numbers, the drive descriptor layout |
| `src/esx/betahook.asm` | the code added to `BETADISK.SYS` (bank 3): loads `FDI.KO`, the bank switch |
| `src/esx/fdiko.asm` | `FDI.KO` (bank 15): takes each port operation, answers it for a drive with an FDI, otherwise hands it back to BETADISK; vdisk block I/O |
| `src/emu/wd1793.asm` | the WD1793 model: Type I-IV commands, status, DRQ/INTRQ, Read Track, Write Track, bulk transfers for TR-DOS's `INI`/`OUTI`/`OUT (C),D` loops |
| `src/emu/wtbulk.asm` | part of that model: Write Track data taken in bulk (IS-DOS's `format.com`) |
| `src/emu/fdi.asm` | the FDI layer: mount (header, track offsets), track cache, file reads and writes in 512-byte blocks |
| `src/emu/td0.asm` | the TD0 layer: mount, a track index built as tracks are first wanted, the same track cache, packed sectors decoded, raw sectors written in place |
| `src/browse/disk.asm` | the part of the BROWSE plugins that every format shares: mount, TR-DOS prompt, autostart (`boot`, or the first BASIC file through `/tmp/trd_auto.tap`); never assembled alone |
| `src/browse/fdi.asm` | the BROWSE `.FDI` plugin: includes `disk.asm`, adds the FDI catalogue reader |
| `src/browse/td0.asm` | the BROWSE `.TD0` plugin: includes `disk.asm`, adds the TD0 catalogue reader and sector decoder |
| `src/browse/dskfdi.asm` | the patch to BROWSE's `_DSK` |

## Use

Mount an FDI or TD0 as you would a TRD (`.vdisk 0 /games/x.fdi`, or from
BROWSE), then use TR-DOS as usual. Every port operation goes to bank 15
first; a drive that holds an FDI or TD0 is answered there, any other drive
(TRD, SCL) goes on to esxDOS's own model, unchanged. If `FDI.KO` is
missing, BETADISK behaves exactly as before.

Limits:
- FORMAT of an FDI works (same layout, TR-DOS interleave), but takes minutes:
  each block goes through esxDOS's file seek, which walks the cluster chain
  from the start of the file (about 3.5 minutes with 8K clusters, 16 with 2K).
- Write Track (FORMAT) reformats a track only into the layout it already has
  in the image: the same number of sectors with the same sizes. Anything else
  ends with Write Fault, because an FDI file is never resized.
- A write to the last, partial 512-byte block of an image makes the file up
  to 511 bytes longer (zeros); FDI readers ignore them.
- TD0: only plain images (`TD`). Teledisk's "advanced compression" (`td`,
  most TD0 files in circulation) packs the whole file and can't be read
  from the middle: such a disk is Not Ready, and the BROWSE plugin says
  "Not a plain TD0 image!". Unpack it to a plain TD0 or an FDI on a PC.
- TD0: sectors stored raw can be written (in place; the sector header gets
  its new flags and CRC byte). Packed sectors (a repeated pattern, or runs:
  Teledisk packs empty sectors this way) can't grow in place, so writing
  one ends with Write Fault, and so does FORMAT. A sector with no data in
  the image gives Record Not Found; one with no ID can't be found.
- TD0: the start of a track is only known by walking the tracks before it,
  so FDI.KO notes where each track is as it first meets it. The first
  access to a far track after mounting walks there (reading the sector
  headers on the way, not the data). Only the selected drive's
  descriptor is kept, so after a change of drive the walk starts again.
- Protected loaders reach TR-DOS through esxDOS's address table (`#336F` in
  TR-DOS 5.04T), exactly as with TRDs today. A program that calls a TR-DOS
  5.03 entry missing there resets with a red border; one that reads a byte of
  the TR-DOS ROM esxDOS doesn't know stops with a magenta border. The added
  code in bank 3 (T4 in `src/esx/betahook.asm`) supplies what IS-DOS needs
  (two ROM bytes, `#1E36`, and `#1FF6`, `#20B8` and `#208D` for its FORMAT and DOCTOR); others can be added to its tables.

## Tools

- `tools/patch_betadisk.py`: the build;
- `tools/mkfdi.py`: makes TR-DOS disks in FDI format with known contents
  (`--blank` for an empty 80-track, 2-sided disk), or with `--isdos` a blank
  disk for IS-DOS's `format.com` to format (80 tracks, 2 sides, 5 sectors of
  1024 bytes, aligned to 512-byte blocks of the file so that writes are quicker);
- `tools/fdi.py`: prints an FDI image's geometry, and can dump all its sector data;
- `tools/td0.py`: the same for plain TD0 images (encodings, flags, CRC
  bytes checked); also the reader and writer the tests use. `mkfdi.py`'s
  `TrdosDisk.td0()` writes its disks as TD0;
- `tools/mkfat.py`: makes FAT16/FAT32 card images with files in them (for the
  tests; it needs no mtools).

## Tests (ZEsarUX 13, headless, remote protocol)

    python3 tests/test_esx.py
    python3 tests/test_esx.py t_fdi_load      # one test

`test_esx.py` boots the stock esxDOS 0.8.9 ROM (`ESXMMC.BIN`) from a card
with esxDOS's `SYS/` and `BIN/` and the files from `tools/patch_betadisk.py`
(built with BROWSE for the BROWSE tests). `make test` passes it the esxDOS
and BROWSE folders (`ESXDOS_DIR`, `BROWSE_DIR`) and the IS-DOS image
(`ESX_ISDOS_FDI`, from the Makefile's `ISDOS_FDI`). Run directly, it takes
esxDOS from `$ESXDOS_DIR` or unpacks it from `$ESXDOS_ZIP`, and BROWSE from
`$BROWSE_DIR` or `build/browse/`. It covers:
- FDI.KO in bank 15 and the switch installed;
- IS-DOS from BROWSE (`isdos-classic.fdi`, see `ISDOS_FDI` in the Makefile):
  its file manager comes up and opens a folder;
- BROWSE: ENTER on an FDI with `boot` and on one without (through
  `/tmp/trd_auto.tap`), Caps Shift for the TR-DOS prompt, a TRD through
  BROWSE's own plugin, and Caps Shift + U attaching an FDI and an SCL;
- `LIST`, `LOAD ... CODE` (byte-exact), `SAVE`, then `LOAD` after the
  caches are dropped, and `FORMAT` (the card image is checked afterwards);
- a real FDI; an FDI and a TRD in two drives; TRD and SCL as before;
- loader style, started from a TR-DOS `boot` as games are: a program sends
  commands through 2A53 and reads through 3FE5 via `#3D2F` (esxDOS's
  translated routines): 1024-byte sectors, Read Address, Read Track, drive B, and Write Track the way
  IS-DOS's `format.com` does it;
- TD0 (images in `TD0/` on the card): LIST and LOAD through packed
  sectors, SAVE to raw sectors (the image on the card checked afterwards:
  size, data, CRC bytes), SAVE to packed sectors failing without changing
  the image, the loader tests on a TD0 with packed, short, deleted,
  CRC-error, data-less and ID-less sectors and tracks out of order, a real
  TD0, and the TD0 plugin (boot, first BASIC file) and `_DSK` in BROWSE.

The real images default to files under `~/zxfiles` (FDI) and `~/yd/zx`
(TD0); set `BETADISK_REAL_FDI` or `BETADISK_REAL_TD0` to use others. Tests
whose image is missing are skipped.

`tests/esx.py` is the harness (card image, emulator start, keyboard, bank
reads, and the image and Read Track models the tests check against);
`tests/zrcp.py` talks to ZEsarUX's remote protocol.
