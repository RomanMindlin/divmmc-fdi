# FDI and TD0 images on esxDOS 0.8.9: build, test, install.
#
#   make                      build/esx/: BETADISK.SYS, FDI.KO, VDISK.KO (+ FDI, TD0, _DSK)
#   make test                 run tests/test_esx.py (all tests)
#   make test T=t_fdi_load    run one test (or several, space-separated)
#   make install              build/divmmc-fdi.zip: SYS/ and BIN/BPLUGINS/ as on the card
#   make clean                remove the build output and test card images
#   make distclean            remove build/ entirely (also the unpacked esxDOS)
#
# esxDOS 0.8.9 and BROWSE are not part of this repository. By default they are
# unpacked from ESXDOS_ZIP into build/esxdos089/ and from BROWSE_ZIP into
# build/browse/. Set ESXDOS_DIR (a folder with ESXMMC.BIN, SYS/ and BIN/) or
# BROWSE (BROWSE's release folder, with plugins/) to use unpacked copies.
# BROWSE= (empty) builds without the BROWSE plugin files.
# ISDOS_FDI: the IS-DOS disk for the IS-DOS test (skipped if it is missing).

ESXDOS_ZIP ?= $(HOME)/Downloads/esxdos089.zip
ESXDOS_DEFAULT := $(CURDIR)/build/esxdos089
ESXDOS_DIR ?= $(ESXDOS_DEFAULT)
BROWSE_ZIP ?= $(HOME)/Downloads/BROWSE_latest.zip
BROWSE_DEFAULT := $(CURDIR)/build/browse
BROWSE     ?= $(BROWSE_DEFAULT)
ISDOS_FDI  ?= $(HOME)/yd/zx/sources/disasm/Classic_2000_2000/isdos-classic.fdi
PYTHON     ?= python3
T          ?=

OUT := build/esx
ZIP := build/divmmc-fdi.zip
STAGE := build/zip

CORE   := $(OUT)/BETADISK.SYS $(OUT)/FDI.KO $(OUT)/VDISK.KO
PLUGIN := $(if $(BROWSE),$(OUT)/FDI $(OUT)/TD0 $(OUT)/_DSK)

SOURCES := tools/patch_betadisk.py \
           src/esx/esx.inc src/esx/betahook.asm src/esx/fdiko.asm \
           src/emu/wd1793.asm src/emu/wtbulk.asm src/emu/fdi.asm src/emu/td0.asm \
           $(if $(BROWSE),src/browse/disk.asm src/browse/fdi.asm \
             src/browse/td0.asm src/browse/dskfdi.asm)

# Their files are MD5-checked by the script; these stand for all of them.
ESXDOS_SYS := $(ESXDOS_DIR)/SYS/BETADISK.SYS
BROWSE_DSK := $(if $(BROWSE),$(BROWSE)/BIN/BPLUGINS/_DSK)

export ESXDOS_DIR
export BROWSE_DIR := $(abspath $(BROWSE))
export ESX_ISDOS_FDI := $(ISDOS_FDI)

.PHONY: all test install clean distclean

all: $(CORE) $(PLUGIN)

# One run of the script writes every output.
$(CORE) $(PLUGIN) &: $(SOURCES) $(ESXDOS_SYS) $(BROWSE_DSK)
	$(PYTHON) tools/patch_betadisk.py --sys $(ESXDOS_DIR)/SYS \
		$(if $(BROWSE),--browse $(BROWSE)) --build $(OUT)

# Unpack the esxDOS release (only when ESXDOS_DIR is the default).
$(ESXDOS_DEFAULT)/SYS/BETADISK.SYS: | $(ESXDOS_ZIP)
	rm -rf $(ESXDOS_DEFAULT)
	mkdir -p $(ESXDOS_DEFAULT)
	unzip -q $(ESXDOS_ZIP) -d $(ESXDOS_DEFAULT)
	touch $@

$(ESXDOS_ZIP):
	@echo "esxDOS 0.8.9 not found: set ESXDOS_ZIP or ESXDOS_DIR" >&2; exit 1

# Unpack the BROWSE release (only when BROWSE is the default). Its zip has one
# top folder (the version number), which becomes build/browse.
$(BROWSE_DEFAULT)/BIN/BPLUGINS/_DSK: | $(BROWSE_ZIP)
	rm -rf $(BROWSE_DEFAULT) $(BROWSE_DEFAULT).tmp
	mkdir -p $(BROWSE_DEFAULT).tmp
	unzip -q $(BROWSE_ZIP) -d $(BROWSE_DEFAULT).tmp
	d=$(BROWSE_DEFAULT).tmp; [ -d $$d/plugins ] || d=$$(ls -d $$d/*/ | head -1); \
		mv $$d $(BROWSE_DEFAULT)
	rm -rf $(BROWSE_DEFAULT).tmp
	touch $@

$(BROWSE_ZIP):
	@echo "BROWSE not found: set BROWSE_ZIP, BROWSE, or BROWSE= to build without it" >&2; exit 1

test: all
	$(PYTHON) tests/test_esx.py $(T)

install: $(ZIP)

# The card's layout: the core files in SYS/, the BROWSE plugins in BIN/BPLUGINS/.
$(ZIP): $(CORE) $(PLUGIN)
	rm -rf $(STAGE) $@
	mkdir -p $(STAGE)/SYS
	cp $(CORE) $(STAGE)/SYS/
	$(if $(BROWSE),mkdir -p $(STAGE)/BIN/BPLUGINS && cp $(PLUGIN) $(STAGE)/BIN/BPLUGINS/)
	cd $(STAGE) && zip -qrX $(abspath $@) SYS $(if $(BROWSE),BIN)
	rm -rf $(STAGE)
	@echo "$@: unzip it into the root of the esxDOS card"

clean:
	rm -rf $(OUT) $(STAGE) $(ZIP) build/*.mmc

distclean:
	rm -rf build
