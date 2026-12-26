; esxDOS 0.8.9 facts used by FDI.KO (bank 15) and by the hook added to
; BETADISK.SYS (bank 3). Found by disassembly; see ESXDOS_PLAN.md.

BANK_BETA       EQU 3           ; BETADISK.SYS + TR-DOS 5.04T overlays
BANK_FDI        EQU 15          ; FDI.KO (unused by esxDOS, its NMI browser and BROWSE)
DIVMMC_CTRL     EQU #E3         ; port: bit 7 CONMEM, bit 6 MAPRAM, bits 0-3 RAM bank

; ---- the selected drive's descriptor (WORK in fdiko.asm)
D_STATE         EQU 0           ; DS_* below
D_WP            EQU 1           ; non-zero: write protected
D_CYLS          EQU 2
D_HEADS         EQU 3
D_DATA          EQU 4           ; 3 bytes: FDI: file offset of the sector data area;
                                ; TD0: next track header not yet indexed (0: none left)
D_KIND          EQU 7           ; K_* below
D_INFO          EQU 8           ; 6 bytes: the vdisk unit's DISK_INFO when mounted
D_TRK           EQU 16          ; 3 bytes per track: header file offset (TD0: 0 if
                                ; not met yet)
MAXTRK          EQU 172
D_SIZE          EQU D_TRK + MAXTRK * 3
DS_NEW          EQU 1           ; not mounted yet
DS_READY        EQU 2           ; mounted
DS_BAD          EQU 3           ; mount failed (not FDI or TD0, read error, too many tracks)
K_FDI           EQU 0
K_TD0           EQU 1           ; Teledisk, plain ("TD"; not "td", advanced compression)

; ---- esxDOS calls: RST #08 + this byte
ESX_DISK_READ   EQU #81         ; A = unit, BCDE = block, HL = buffer
ESX_DISK_WRITE  EQU #82
ESX_DISK_INFO   EQU #84         ; A = unit, HL = 6 bytes: unit, type, size (4)
ESX_F_CLOSE     EQU #9B         ; A = handle
ESX_F_READ      EQU #9D         ; A = handle, HL = buffer, BC = count
ROM_OPEN        EQU #00ED       ; HL = path on the system drive -> A = handle (read)
; RST #30 + 6: copy BC bytes from HL in this bank to DE in bank (TO_BANK)
ROM_COPY        EQU 6

; Every DivMMC bank that runs code keeps its own number at CUR_BANK: an
; esxDOS call made from that bank returns to it.
TO_BANK         EQU #3DF8
CUR_BANK        EQU #3DF9

VDISK_UNIT      EQU #60         ; drive n is unit #60 + n * 8
VDISK_512       EQU 3           ; type: 512-byte blocks, linear (not TRD, not SCL)
VDISK_256       EQU 2           ; type: 256-byte sectors, linear (taken for a TRD)

; ---- BETADISK.SYS (bank 3)
BD_RST28        EQU #2663       ; RST #28 + code: one port operation (through #3DEE)
BD_RST28_GO     EQU #266A       ;   the same, after it has taken the code byte
BD_ARG          EQU #238B       ;   where it keeps the caller's A
BD_CMD          EQU #2387       ; built-in model: last command (its sector loops test it)
BD_UNIT         EQU #238A       ; built-in model: unit of the last sector command
BD_RD_RET       EQU #22D2       ; return address of RST #28 #8E in the read loop (#22D0)
BD_RD2_RET      EQU #233A       ; ... and in the plain INI loop at #2338, where #22C0
                                ; (TR-DOS 5.03 #3FD5, IS-DOS's reads) goes after its first DRQ
BD_FMT_RET      EQU #37B0       ; FORMAT's byte loop (37AC, in its sub-overlay): after RST #28 #8E
BD_FILL_RET     EQU #2D8A       ; the same loop at 2D86, which TR-DOS 5.03's 20B1 becomes
BD_WR_RET       EQU #2267       ; ... in the write loop (#2265)
BD_INIT_JP      EQU #201B       ; JP #277C at the end of BETADISK's start-up
BD_INIT_CONT    EQU #277C
BD_FILE_END     EQU #28B9       ; BETADISK.SYS is 2233 bytes, loaded at #2000
BD_STAGE        EQU #2C00       ; free while BETADISK starts: FDI.KO is read through it

; ---- the switch between bank 3 and bank 15: the same addresses in both
; banks (see betahook.asm and fdiko.asm)
T3              EQU #3F80       ; entry, in bank 3 (TR-DOS never touches 3F80-3FFF)
T3_SW           EQU T3 + 27     ; OUT (C),B: in -> bank 15, back -> "not handled"
T3_SW2          EQU T3_SW + 11  ; OUT (C),B: back -> "handled"
T3_END          EQU T3_SW2 + 10

KO_MAGIC        EQU #2003       ; "FDKO" in FDI.KO

; TR-DOS 5.03 entries that esxDOS's TR-DOS 5.04T lacks (for IS-DOS): T4, in
; bank 3, goes in front of BETADISK's lookup of a #3D2F target (BD_XLAT,
; HL = TR-DOS 5.03 address -> HL = its place in TRDOS54T.KO).
T4              EQU #3F00       ; in bank 3, below T3 (#3E00-#3FFF is free)
BD_XLAT         EQU #2201       ; LD DE,#336F: the start of the lookup
BD_XLAT_GO      EQU #2204       ; ... its loop (DE = table)
BD_XLAT_TAB     EQU #336F
KO_PEEK         EQU #35D8       ; 5.04T's LD A,(HL) for TR-DOS 5.03's #0207 / #1D73
KO_RDADDR       EQU #2B25       ; = TR-DOS 5.03 #3EB2 (track register -> H, Read Address)
KO_OUT3F        EQU #3153       ; = TR-DOS 5.03 #1E3A: OUT (#3F),A : RET
KO_SIDE1        EQU #2D29       ; = TR-DOS 5.03 #1FF6: select side 1
KO_VERIFY       EQU #2D47       ; = TR-DOS 5.03 #208D: read sector A, then the list at HL
KO_CMDOUT       EQU #2D8F       ; = TR-DOS 5.03 #20B8: OUT (C),D : DJNZ #20B1 : RET
