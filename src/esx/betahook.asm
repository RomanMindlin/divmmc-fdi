; Added to the end of esxDOS's BETADISK.SYS by tools/patch_betadisk.py.
;
; esxDOS loads BETADISK.SYS into DivMMC bank 3 at #2000 (up to 7K) and calls
; #2000 once at boot. Its start-up ends with JP #277C; the patch makes that
; JP oi_init, which:
;   - reads /SYS/FDI.KO (8K) into bank 15, 4K at a time through BD_STAGE;
;   - if that worked, puts the switch (below) at T3 in bank 3 and points
;     BETADISK's RST #28 handler at it;
;   - carries on at #277C.
; Without FDI.KO, BETADISK stays exactly as it was.
;
; The switch: every RST #28 + code (one port operation of TR-DOS 5.04T)
; arrives at T3. It saves what bank 15 must not touch on the caller's stack,
; then switches to bank 15 (FDI.KO's b15_entry). FDI.KO comes back to one of
; two places: "not handled" carries on in BETADISK's own handler, "handled"
; returns to TR-DOS with FDI.KO's results.

        DEVICE NOSLOT64K
        INCLUDE "esx.inc"

        ORG BD_FILE_END
oi_init:
        ld a,BANK_BETA
        ld (CUR_BANK),a
        xor a
        ld (oi_ok),a
        ld hl,ko_path
        call ROM_OPEN
        jp c,oi_out
        ld (oi_h),a
        ld hl,#2000
        ld (oi_dst),hl
        ld b,2
oi_chunk:
        push bc
        ld a,(oi_h)
        ld hl,BD_STAGE
        ld bc,#1000
        rst #08
        DB ESX_F_READ
        pop bc
        jr c,oi_close
        ld a,b
        cp 2
        jr nz,oi_copy
        ld hl,BD_STAGE + KO_MAGIC - #2000
        ld de,ko_magic
        push bc
        ld b,4
oi_magic:
        ld a,(de)
        cp (hl)
        jr nz,oi_bad
        inc hl
        inc de
        djnz oi_magic
        pop bc
oi_copy:
        push bc
        ld a,(TO_BANK)
        push af
        ld a,BANK_FDI
        ld (TO_BANK),a
        ld hl,BD_STAGE
        ld de,(oi_dst)
        ld bc,#1000
        rst #30
        DB ROM_COPY
        pop af
        ld (TO_BANK),a
        ld hl,(oi_dst)
        ld de,#1000
        add hl,de
        ld (oi_dst),hl
        pop bc
        djnz oi_chunk
        ld a,1
        ld (oi_ok),a
        jr oi_close
oi_bad: pop bc
oi_close:
        ld a,(oi_h)
        rst #08
        DB ESX_F_CLOSE
        ld a,(oi_ok)
        or a
        jr z,oi_out
        ld hl,t3_src            ; install the switch
        ld de,T3
        ld bc,T3_END - T3
        ldir
        ld a,#C3                ; BD_RST28: JP T3
        ld (BD_RST28),a
        ld hl,T3
        ld (BD_RST28+1),hl
        ld hl,t4_src            ; and the extra TR-DOS 5.03 entries
        ld de,T4
        ld bc,T4_END - T4
        ldir
        ld a,#C3                ; BD_XLAT: JP T4
        ld (BD_XLAT),a
        ld hl,T4
        ld (BD_XLAT+1),hl
oi_out: jp BD_INIT_CONT

oi_ok:  DB 0
oi_h:   DB 0
oi_dst: DW 0
ko_path:
        DB "/SYS/FDI.KO", 0
ko_magic:
        DB "FDKO"

; ---- the switch, bank 3 side. Entered from BD_RST28 with the stack holding
; the address of the code byte.
t3_src:
        DISP T3
        ex (sp),hl
        ld (BD_ARG),a           ; as BETADISK's handler does
        ld a,(hl)               ; the code
        inc hl
        ex (sp),hl              ; return past it
        ex af,af'               ; AF' = the code and the caller's F
        push af                 ; the caller's AF'
        exx
        push bc
        push de
        push hl                 ; the caller's BC' DE' HL'
        ld hl,8
        add hl,sp
        ld a,(hl)
        inc hl
        ld h,(hl)
        ld l,a                  ; HL' = return address
        ld a,(BD_ARG)           ; A = the caller's A
        ld bc,BANK_FDI << 8 | DIVMMC_CTRL
        ASSERT $ == T3_SW
        out (c),b               ; -> bank 15
; "not handled": BC DE HL as they came, AF' = the code and the caller's F
        pop hl
        pop de
        pop bc
        exx
        pop af
        ex af,af'               ; A = the code
        jp BD_RST28_GO
        ASSERT $ == T3_SW2
        out (c),b               ; (bank 15 runs this to come back here)
; "handled": AF BC DE HL are the results
        pop hl
        pop de
        pop bc
        exx
        ex af,af'
        pop af
        ex af,af'
        ret
        ASSERT $ == T3_END
        ENT

; ---- TR-DOS 5.03 entries esxDOS's TR-DOS 5.04T doesn't have, for IS-DOS.
; IS-DOS checks the TR-DOS version by reading ROM bytes #3F0B and #3F15
; (through #0207, LD A,(HL)), and then calls #1E36, #3E63 and #3F15. esxDOS
; answers ROM reads for 6 addresses only (others: magenta border, HALT) and
; has no #1E36 (red border, HALT). Its disk formatters and doctors also call
; #1FF6 and #20B8, which 5.04T has but BETADISK's table doesn't list. T4 goes in front of BETADISK's lookup of
; a #3D2F target: HL = the TR-DOS 5.03 address -> HL = where it runs.
t4_src:
        DISP T4
t4:     ld de,t4_tab
t4_l:   ld a,(de)
        or a
        jr z,t4_esx             ; not ours: BETADISK's own table
        cp l
        inc de
        ld a,(de)
        inc de
        jr nz,t4_n
        cp h
        jr nz,t4_n
        ld a,(de)
        ld l,a
        inc de
        ld a,(de)
        ld h,a
        ret
t4_n:   inc de
        inc de
        jr t4_l
t4_esx: ld de,BD_XLAT_TAB       ; as BD_XLAT did
        jp BD_XLAT_GO

t4_tab: DW #0207, t4_peek       ; LD A,(HL) : RET NZ
        DW #1D73, t4_peek       ; LD A,(HL) : RET
        DW #1E36, t4_1e36
        DW #1FF6, KO_SIDE1      ; side 1 (format.com and doctor.com)
        DW #208D, t4_verify
        DW #20B8, KO_CMDOUT     ; OUT (C),D : DJNZ : RET (they send Write Track with it)
        DB 0

; LD A,(HL) of the TR-DOS 5.03 ROM: the bytes IS-DOS checks; any other
; address goes to esxDOS's own answer. F is the caller's.
t4_peek:
        push af
        push de
        ld de,t4_rom
t4_pl:  ld a,(de)
        or a
        jr z,t4_pesx
        cp l
        inc de
        ld a,(de)
        inc de
        jr nz,t4_pn
        cp h
        jr z,t4_pgot
t4_pn:  inc de
        jr t4_pl
t4_pgot:
        ld a,(de)
        pop de
        ld (t4_v),a
        pop af
        ld a,(t4_v)
        ret
t4_pesx:
        pop de
        pop af
        jp KO_PEEK
t4_v:   DB 0
t4_rom: DW #3F0B : DB #A0       ; TR-DOS 5.03: not #D5 here ...
        DW #3F15 : DB #D5       ; ... but here, so IS-DOS takes 5.03's entries
        DB 0

; TR-DOS 5.03 #1E36: CALL #3EB2 : LD A,H : OUT (#3F),A : RET
t4_1e36:
        call KO_RDADDR
        ld a,h
        jp KO_OUT3F

; #208D reads sector A, then those listed at HL up to a byte 01. IS-DOS's
; format.com and doctors want one sector only and pass HL = #0007, which is 01
; in the TR-DOS ROM. esxDOS's ROM is there now: the loop would take its bytes
; for sector numbers (about 1000 useless reads per track formatted). The
; sector's data goes to HL as well, so HL must stay in the ROM, where nothing
; is stored: move it on to the first 01 there (#0049 in 0.8.9 for DivMMC).
t4_verify:
        inc h
        dec h                   ; (A and B are the routine's)
        jr nz,t4_vgo
        push af
        ld a,1
t4_vl:  inc hl
        cp (hl)
        jr nz,t4_vl
        pop af
t4_vgo: jp KO_VERIFY
T4_END:
        ENT
        ASSERT T4_END <= T3

hook_end:
        ASSERT hook_end <= BD_STAGE

        SAVEBIN "hook.bin",BD_FILE_END,hook_end - BD_FILE_END
