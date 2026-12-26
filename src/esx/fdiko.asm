; FDI.KO: the WD1793 model and the FDI and TD0 layers (src/emu) for esxDOS's
; Beta Disk emulation. Loaded into DivMMC RAM bank 15 by the patched BETADISK.SYS.
;
; esxDOS's TR-DOS 5.04T does every controller access with RST #28 + a code
; (one port operation). The hook in bank 3 (betahook.asm) sends each of them
; here first. If the selected drive holds an FDI or TD0 image, the operation runs on
; our model; otherwise, and for writes to the system register #FF (which both
; models must see), it goes back to BETADISK's own model, so TRD and SCL
; images behave exactly as before.
;
; The image is the drive's esxDOS virtual disk (vdisk unit #60 + drive * 8).
; An FDI or TD0 mounted there is a "512-byte block" vdisk: our layers read
; and write it block by block with DISK_READ / DISK_WRITE.

        DEVICE NOSLOT64K
        DEFINE ESX
        INCLUDE "esx.inc"

; buffers: from WORK to #3BFF (the code must end below WORK)
WORK            EQU #3600 - D_SIZE      ; the selected drive's descriptor (esx.inc layout)
blkbuf          EQU #3600       ; one 512-byte block of the image file
secbuf          EQU #3800       ; sector data, up to 1024 bytes
        ASSERT WORK + D_SIZE <= blkbuf
        ASSERT blkbuf + 512 <= secbuf && secbuf + 1024 <= #3C00
; #3C00-#3CFF: more code (wtbulk.asm), below our stack
; #3D00-#3DFF: stacks and esxDOS's per-bank variables
B15_STACK       EQU #3D80       ; our stack, #3D00-#3D7F
SYS_STACK       EQU #3DE0       ; esxDOS calls are made from here: bank 0 uses the
                                ; memory below it while the call runs, like BETADISK

; #3E00-#3F7F: more buffers (in bank 3 this is where T4 and T3 are: esxDOS
; leaves it alone); the switch follows at T3_SW
tc_hdr          EQU #3E00       ; track cache: 7-byte FDI track header
MAXSEC          EQU 40          ; sector headers kept per track
tc_sec          EQU #3E08       ; track cache: MAXSEC x 7-byte sector headers
hdr             EQU tc_sec + MAXSEC * 7 ; image file header, 16 bytes (FDI 14, TD0 12 + comment's)
        ASSERT tc_hdr + 7 <= tc_sec && hdr + 16 <= T3

        ORG #2000
        jp b15_entry            ; not used: the switch jumps to b15_entry itself
        DB "FDKO"               ; KO_MAGIC
        ASSERT $ == KO_MAGIC + 4
        DB 2                    ; version (2: TD0)

; ---------------------------------------------------------------- the switch
; Arrives from T3_SW with the alternate set active:
;   HL' = return address of the RST #28 (after its code byte)
;   A   = the caller's A, AF' = the code and the caller's F
;   BC, DE, HL = the caller's
; The caller's stack may be in bank 3, so nothing on it is touched here.
c_ret:          DW 0
c_sp:           DW 0
c_a:            DB 0            ; caller's A; result of IN
c_f:            DB 0            ; caller's F (given back unchanged)
c_code:         DB 0            ; must follow c_f
c_bc:           DW 0
c_de:           DW 0
c_hl:           DW 0

b15_entry:
        ld (c_ret),hl
        ld (c_sp),sp
        ld sp,B15_STACK
        exx
        ld (c_a),a
        ld (c_bc),bc
        ld (c_de),de
        ld (c_hl),hl
        ex af,af'
        push af
        pop hl
        ld (c_f),hl             ; c_f = F, c_code = code
        call port_op
        jr c,b15_back

; handled: results in c_*, back to bank 3 at T3_SW2 + 2
        ld a,(c_f)
        ld l,a
        ld a,(c_a)
        ld h,a
        push hl
        ld hl,(c_hl)
        ld de,(c_de)
        ld bc,(c_bc)
        pop af                  ; A = result, F = the caller's
        ld sp,(c_sp)
        exx
        ld bc,BANK_BETA << 8 | DIVMMC_CTRL
        jp T3_SW2

; not handled: everything as it came, back to bank 3 at T3_SW + 2, which
; carries on in BETADISK's own RST #28 handler
b15_back:
        ld hl,(c_f)
        push hl
        pop af
        ex af,af'               ; AF' = the code and the caller's F
        ld hl,(c_hl)
        ld de,(c_de)
        ld bc,(c_bc)
        ld sp,(c_sp)
        exx
        ld bc,BANK_BETA << 8 | DIVMMC_CTRL
        jp T3_SW

; ---------------------------------------------------------------- operations
; -> NC: done here (results in c_*), C: for BETADISK's model
port_op:
        ld a,(c_code)
        cp #8E
        jp z,op_in_sys          ; IN A,(#FF)
        ld e,#3F
        cp #96
        jr z,op_in              ; IN A,(#3F)
        ld e,#5F
        cp #9A
        jr z,op_in              ; IN A,(#5F)
        ld e,#1F
        cp #A6
        jr z,op_in              ; IN A,(#1F)
        ld e,#7F
        cp #EB
        jr z,op_in              ; IN A,(#7F)
        cp #92
        jr z,op_out_a           ; OUT (#7F),A
        ld e,#3F
        cp #9E
        jr z,op_out_a           ; OUT (#3F),A
        ld e,#5F
        cp #A2
        jr z,op_out_a           ; OUT (#5F),A
        ld e,#FF
        cp #EE
        jr z,op_out_a           ; OUT (#FF),A
        ld e,#1F
        cp #F1
        jr z,op_out_a           ; OUT (#1F),A
        cp #CE
        jr z,op_out_ca          ; OUT (C),A
        cp #D8
        jr z,op_out_cd          ; OUT (C),D
        cp #E5
        jr z,op_in_hc           ; IN H,(C)
        cp #E8
        jp z,op_ini             ; INI
        cp #F4
        jp z,op_outi            ; OUTI
        scf
        ret

; E = port
op_in:  push de
        call fdi_sel
        pop de
        ret c
        ld a,e
        call emu_read
        ld (c_a),a
        or a
        ret

op_out_cd:
        call port_c
        ret c
        ld a,(c_de+1)
        jr op_out
op_out_ca:
        call port_c
        ret c
op_out_a:
        ld a,(c_a)
op_out: ld c,a                  ; E = port, C = value
        ld a,e
        inc a
        jr z,op_out_sys
        cp #1F + 1
        jr nz,op_out_go
        push bc
        push de
        call ident_check        ; a command: is it still the same image?
        pop de
        pop bc
op_out_go:
        push bc
        push de
        call fdi_sel
        pop de
        pop bc
        ret c
        ld a,e
        cp #1F
        call z,bd_clear
        ld a,e
        call emu_write
        or a
        ret
op_out_sys:                     ; #FF: both models see it
        ld a,#FF
        call emu_write
        scf
        ret

op_in_hc:                       ; IN H,(C): the value goes to H, A is kept
        call port_c
        ret c
        push de
        call fdi_sel
        pop de
        ret c
        ld a,e
        call emu_read
        ld (c_hl+1),a
        or a
        ret

; INI: (HL) = IN (C), HL++, B--. BETADISK's flags stay as they were, and so
; do ours. Nothing is stored below #4000.
op_ini: call port_c
        ret c
        push de
        call fdi_sel
        pop de
        ret c
        ld a,e
        call emu_read
        ld hl,(c_hl)
        ld c,a
        ld a,h
        cp #40
        jr c,op_ini_rom
        ld (hl),c
op_ini_rom:
        inc hl
        ld (c_hl),hl
        ld hl,c_bc+1
        dec (hl)
        or a
        ret

; OUTI: OUT (C),(HL), HL++, B--. (HL) below #4000 is read in this bank.
op_outi:
        call port_c
        ret c
        push de
        call fdi_sel
        pop de
        ret c
        ld hl,(c_hl)
        ld c,(hl)
        inc hl
        ld (c_hl),hl
        ld hl,c_bc+1
        dec (hl)
        ld a,e
        call emu_write
        or a
        ret

; IN A,(#FF): in BETADISK's sector loops, the bulk transfers
op_in_sys:
        call fdi_sel
        ret c
        ld hl,(c_ret)
        ld de,BD_RD_RET
        or a
        sbc hl,de
        jr z,op_bulk_in
        ld hl,(c_ret)
        ld de,BD_RD2_RET
        or a
        sbc hl,de
        jr z,op_bulk_in
        ld hl,(c_ret)
        ld de,BD_WR_RET
        or a
        sbc hl,de
        jr z,op_bulk_out
        ld hl,(c_ret)
        ld de,BD_FMT_RET
        or a
        sbc hl,de
        jr z,op_bulk_fill
        ld hl,(c_ret)
        ld de,BD_FILL_RET
        or a
        sbc hl,de
        jr z,op_bulk_fill
op_plain_in:
        ld a,#FF
        call emu_read
        ld (c_a),a
        or a
        ret

; FORMAT's byte loop  L: IN A,(#FF) : AND #C0 : JR Z,L : RET M : OUT (C),D :
; DJNZ L : RET  (B = count, 0 = 256). All but the last byte go at once; the
; host's loop then writes the last one itself and returns as it always does
; (B = 1, A = the status). If the track ends first, A has INTRQ: RET M.
op_bulk_fill:
        ld a,(x_kind)
        cp X_WTRACK
        jr z,obf_go
        cp X_WRITE
        jr nz,op_plain_in
obf_go: ld a,(c_bc+1)
        dec a
        jr z,op_plain_in        ; one byte: as it is
        ld b,a
        ld a,(c_de+1)
        ld c,a
        call bulk_fill
        jr nc,obf_end           ; stopped: A = status, B = left
        ld a,1
        ld (bk_b),a
        call bk_status
obf_end:                        ; HL stays the caller's (FORMAT's sector list)
        ld (c_a),a
        ld a,b
        ld (c_bc+1),a
        or a
        ret
op_bulk_in:
        ld hl,(c_hl)
        ld a,(c_bc+1)
        ld b,a
        call bulk_in
        jr op_bulk_end
op_bulk_out:
        ld hl,(c_hl)
        ld a,(c_bc+1)
        ld b,a
        call bulk_out
op_bulk_end:
        ld (c_a),a
        ld (c_hl),hl
        ld a,b
        ld (c_bc+1),a
        or a
        ret

; the caller's C -> E = port; C if it is not a Beta port (BETADISK then does
; a real IN or OUT)
port_c: ld a,(c_bc)
        ld e,a
        cp #1F
        ret z
        cp #3F
        ret z
        cp #5F
        ret z
        cp #7F
        ret z
        cp #FF
        ret z
        scf
        ret

; -> NC if the selected drive holds a usable FDI image
fdi_sel:
        jp drive_ready

; A command is about to start on the selected drive. If its vdisk is no
; longer what WORK was mounted from (another image, or none), mount it again.
ident_check:
        ld a,(r_sys)
        and 3
        ld hl,work_drive
        cp (hl)
        ret nz                  ; not in WORK yet: it is mounted when it gets there
        ld a,(WORK+D_STATE)
        cp DS_NEW
        ret z
        call esx_info
        jr c,ic_new
        ld hl,ibuf
        ld de,WORK+D_INFO
        ld b,6
ic_cmp: ld a,(de)
        cp (hl)
        jr nz,ic_new
        inc hl
        inc de
        djnz ic_cmp
        ret
ic_new: ld a,DS_NEW
        ld (WORK+D_STATE),a
        xor a
        ld (WORK+D_WP),a
        ld (tc_valid),a
        ld (blk_valid),a
        ret

; BETADISK's model must not take our sector commands for its own: its sector
; loops test BD_CMD, and FORMAT writes zeros straight to unit BD_UNIT. Make
; the command 0 and the unit one that does not exist.
bd_tmpl:        DB 0, 0, 0, #FF ; BD_CMD .. BD_UNIT
bd_clear:
        push bc
        push de
        ld a,BANK_BETA
        ld (TO_BANK),a
        ld hl,bd_tmpl
        ld de,BD_CMD
        ld bc,4
        rst #30
        DB ROM_COPY
        pop de
        pop bc
        ret

; ---------------------------------------------------------------- esxDOS
ibuf:           DS 6            ; DISK_INFO result: unit, type, size

; WORK's drive -> A = its vdisk unit
unit_a: ld a,(work_drive)
        add a,a
        add a,a
        add a,a
        or VDISK_UNIT
        ret

; -> ibuf = DISK_INFO of WORK's drive; C if there is no such unit
esx_info:
        ld a,ESX_DISK_INFO
        ld (esx_op),a
        call unit_a
        ld hl,ibuf
        jr esx_call

; for fdi_mount: NC if WORK's drive is a vdisk of 512-byte blocks (as VDISK.KO
; mounts any file that is neither TRD nor SCL), or of 256-byte sectors (a file
; that VDISK.KO took for a TRD: byte #8E7 is #10). The FDI header is checked
; after this. Its DISK_INFO is kept in WORK+D_INFO.
blk_two:        DB 0            ; 1: a block is two 256-byte sectors

esx_unit_check:
        call esx_info
        ret c
        ld hl,ibuf
        ld de,WORK+D_INFO
        ld bc,6
        ldir
        ld a,(ibuf+1)
        and #47                 ; size code, SCL flag
        cp VDISK_512
        jr z,euc_512
        cp VDISK_256
        scf
        ret nz
        ld a,1
        ld (blk_two),a
        or a
        ret
euc_512:
        xor a
        ld (blk_two),a
        ret

; DE = block of the image file -> blkbuf. C on error
esx_block_read:
        ld a,ESX_DISK_READ
        jr esx_block

; blkbuf -> block DE of the image file. C on error
esx_block_write:
        ld a,ESX_DISK_WRITE
esx_block:
        ld (esx_op),a
        ld a,(blk_two)
        or a
        jr nz,eb_two
        ld bc,0
        ld hl,blkbuf
        call unit_a
        jr esx_call
eb_two: ld h,d                  ; sectors 2 * DE and 2 * DE + 1
        ld l,e
        ld bc,0
        add hl,hl
        rl c
        ex de,hl
        push bc
        push de
        ld hl,blkbuf
        call unit_a
        call esx_call
        pop de
        pop bc
        ret c
        inc de
        ld hl,blkbuf + 256
        call unit_a
; RST #08 + (esx_op) on the shallow stack
esx_call:
        ld (ec_sp),sp
        ld sp,SYS_STACK
        rst #08
esx_op: DB 0
        ld sp,(ec_sp)
        ret
ec_sp:  DW 0

; ---------------------------------------------------------------- the model
        INCLUDE "../emu/wd1793.asm"
        INCLUDE "../emu/fdi.asm"
        INCLUDE "../emu/td0.asm"

CODE_END:
        ASSERT CODE_END <= WORK

        ORG #3C00
        INCLUDE "../emu/wtbulk.asm"
        ASSERT $ <= #3D00

; ---- esxDOS's per-bank variables
        ORG TO_BANK
        DB 0
        DB BANK_FDI             ; CUR_BANK

; ---- the switch, bank 15 side: the same addresses as betahook.asm's
        ORG T3_SW
        out (c),b               ; (bank 3 runs this to come here)
        jp b15_entry
        ORG T3_SW2
        out (c),b               ; to bank 3: "handled"

        SAVEBIN "FDI.KO",#2000,#2000
