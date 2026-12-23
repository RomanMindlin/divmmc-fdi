# Installing FDI and TD0 support on an esxDOS 0.8.9 card

This adds FDI and plain Teledisk TD0 disk images to esxDOS's own TR-DOS
emulation. The esxDOS ROM is not changed: three files in `/SYS/` are
replaced or added, plus, if you use BROWSE, three plugin files. Taking them
away again gives you back the stock esxDOS behaviour.

## What you need

On the Spectrum side:
- a DivMMC (or compatible) running **esxDOS 0.8.9**, the stock
  `ESXMMC.BIN`;
- **at least 128K of DivMMC RAM**. `FDI.KO` lives in DivMMC RAM bank 15.
  On a device with less RAM (32K, or anything that needs BROWSE's
  `No_MMC_Memory` files) bank 15 is not there. With 32K the bank numbers
  wrap and bank 15 is bank 3, where esxDOS's TR-DOS code is. Nothing checks
  for this, so do not install `FDI.KO` on such a device;
- optionally **BROWSE v1.02** by Bob Fossil (`BROWSE_latest.zip`), already
  installed on the card as its manual describes.

To build, on a PC (Linux, or anything with these tools):
- `python3`, `make`, `unzip`;
- `sjasmplus` on the `PATH`;
- the esxDOS 0.8.9 release zip (`esxdos089.zip`), and the BROWSE zip if
  you want the plugins. The build is made from your own copies; no esxDOS
  or BROWSE bytes are part of this repository.

## 1. Build

Put the zips in `~/Downloads` (or say where they are), then:

    make
    make ESXDOS_ZIP=/path/to/esxdos089.zip BROWSE_ZIP=/path/to/BROWSE_latest.zip
    make BROWSE=                  # without the BROWSE files

Already unpacked copies can be given instead: `ESXDOS_DIR=` (the folder
with `ESXMMC.BIN`, `SYS/`, `BIN/`) and `BROWSE=` (BROWSE's release
folder, the one with `plugins/`).

The build checks the MD5 of every file it takes from esxDOS and BROWSE, and
stops if one is not the expected release ("not the version this tool
knows"). The output is in `build/esx/`:

| File | Goes to | What it is |
|---|---|---|
| `BETADISK.SYS` | `/SYS/` | esxDOS's, with a small hook added: at boot it loads `FDI.KO` |
| `VDISK.KO` | `/SYS/` | esxDOS's, with its SCL test fixed so FDI and TD0 files mount as disks |
| `FDI.KO` | `/SYS/` | new: the disk controller model and the FDI and TD0 readers |
| `FDI` | `/BIN/BPLUGINS/` | new BROWSE plugin: ENTER on an `.FDI` starts it |
| `TD0` | `/BIN/BPLUGINS/` | new BROWSE plugin: the same for `.TD0` |
| `_DSK` | `/BIN/BPLUGINS/` | BROWSE's, patched: Caps Shift + U also attaches `.FDI` and `.TD0` |

## 2. Back up the card's files

Unpacking the zip overwrites `BETADISK.SYS`, `VDISK.KO` and `_DSK` on the card
without keeping the old ones. Keep copies first, for example:

    CARD=/media/sd
    mkdir -p ~/esxdos-backup
    cp $CARD/SYS/BETADISK.SYS $CARD/SYS/VDISK.KO ~/esxdos-backup/
    cp $CARD/BIN/BPLUGINS/_DSK ~/esxdos-backup/      # if BROWSE is installed

(The originals are also in the esxDOS and BROWSE zips.)

## 3. Copy the files

    make install

This makes `build/divmmc-fdi.zip` with the files laid out as on the card: the
three `/SYS/` files in `SYS/`, and, if the BROWSE files were built, `FDI`,
`TD0` and `_DSK` in `BIN/BPLUGINS/`. With the card mounted on the PC, unzip it
into the card's root folder (the one that contains `SYS`), for example:

    unzip -o build/divmmc-fdi.zip -d /media/sd

To copy by hand instead, put each file from `build/esx/` where the table
above says. File names on the card
are upper case as built.

Unmount the card properly before taking it out.

## 4. Check it works

Put an FDI or TD0 image on the card, start the Spectrum, and at the BASIC
prompt:

    .vdisk 0 /games/game.fdi
    RANDOMIZE USR 15616

`RANDOMIZE USR 15616` enters TR-DOS. At the `A>` prompt, `LIST` shows the
disk's catalogue. `RUN` starts its `boot` file.

With BROWSE: `.browse` (or the NMI button, if BROWSE's `NMI.SYS` is
installed), select an `.FDI` or `.TD0` file, and press ENTER. The disk
starts as a TRD does. Hold Caps Shift while it starts to get the TR-DOS
prompt with the disk in drive A instead. Caps Shift + U attaches the
selected image to a drive (0-3) without starting it.

TRD and SCL images keep working exactly as before. TR-DOS commands, and
games that load through TR-DOS, work on FDI and TD0 drives as on TRD ones.

## Updating

Build again and repeat step 3. Only the files from `build/esx/` change, so
the backup from step 2 stays valid.

## Uninstalling

- Delete `/SYS/FDI.KO`. On its own this already turns the feature off:
  without `FDI.KO`, the patched `BETADISK.SYS` behaves exactly like the
  original.
- Put back the original `/SYS/BETADISK.SYS` and `/SYS/VDISK.KO` from your
  backup (or from the esxDOS zip). Note: the original `VDISK.KO` mounts
  every file that is not a TRD as an SCL image, FDI and TD0 included.
- For BROWSE: delete `/BIN/BPLUGINS/FDI` and `/BIN/BPLUGINS/TD0`, and put
  back the original `/BIN/BPLUGINS/_DSK`.

## Limits worth knowing

- **TD0: plain images only.** Most TD0 files in circulation use Teledisk's
  "advanced compression" (the file starts with `td` instead of `TD`).
  Those can't be read from the card: the drive reports Not Ready, and
  BROWSE says "Not a plain TD0 image!". Convert them to plain TD0 or to FDI
  on a PC first. `python3 tools/td0.py image.td0` tells you which kind
  you have.
- **Writing to a TD0** works only for sectors stored raw. Teledisk packs
  empty sectors, so saving onto free space of a real TD0 usually ends with
  a disk error. The image is not changed when that happens. FORMAT of a TD0
  always fails.
- **FDI**: SAVE works. FORMAT works but takes minutes (about 3.5 with 8K
  clusters, longer with smaller ones), and only into the layout the image
  already has.
- The first access to a far track of a TD0 after it is mounted (or after
  switching drives) is slower: the track's position is found by walking
  the image from the start.

## Troubleshooting

| What you see | Why, and what to do |
|---|---|
| The build stops: "MD5 …, not the version this tool knows" | Your esxDOS or BROWSE file is not the release this was made for. Use esxDOS 0.8.9 and BROWSE v1.02. |
| The build stops: "sjasmplus: not found" | Install sjasmplus and put it on the `PATH`. |
| Nothing changed after unzipping | The zip must go into the card's root folder (the one that contains `SYS`), not into a subfolder. |
| An FDI lists as an SCL disk, or garbage | The card still has the original `VDISK.KO`: copy the built one. |
| FDI and TD0 images don't work, TRDs do | `FDI.KO` is missing from `/SYS/` (without it everything goes to esxDOS's own TRD model), or `BETADISK.SYS` is still the original. Copy all three `/SYS/` files, from the same build. |
| A TD0 is not ready, FDIs work | It is a compressed (`td`) TD0. See Limits. |
| BROWSE: ENTER on `.FDI`/`.TD0` does nothing, or Caps Shift + U refuses it | The `FDI`/`TD0` plugin or the patched `_DSK` is missing from `/BIN/BPLUGINS/`. |
| A game resets with a red border | It calls a TR-DOS 5.03 routine that esxDOS's TR-DOS does not have. The same game fails as a TRD too. |
| A game stops with a magenta border | It reads a TR-DOS ROM byte esxDOS does not know. See "Limits" in `README.md`. |

More detail on how it works, and the tests, is in `README.md`.
