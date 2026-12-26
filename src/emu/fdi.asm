; FDI layer: the selected drive's image, its track headers and file reads.
; TD0 images (td0.asm) use the same track cache and file reads.
;
; The image is the drive's esxDOS virtual disk: the file is read and written
; in 512-byte blocks through the drive's vdisk unit (esx_block_read /
; esx_block_write, in fdiko.asm). Only the selected drive has a descriptor,
; WORK (layout in esx.inc): a drive is mounted again whenever it becomes the
; selected one (esx_unit_check checks the unit first).

work_drive:     DB #FF          ; drive whose descriptor is in WORK
tc_valid:       DB 0            ; track cache holds tc_cyl / tc_side
tc_cyl:         DB 0
tc_side:        DB 0
tc_n:           DB 0            ; sector headers in the cache
tc_base:        DS 3            ; file offset of the track's sector data
blk_valid:      DB 0            ; blkbuf holds file block blk_idx of work_drive
blk_idx:        DW 0
fio_dir:        DB 0            ; 0 read, 1 write
f_off:          DS 3            ; file offset for file_read (advances)
fr_dst:         DW 0
fr_cnt:         DW 0
m_ptr:          DW 0            ; mount: next track table entry
m_cnt:          DB 0            ; mount: tracks left

; -> NC if the selected drive holds a mounted image, C if not
drive_ready:
        ld a,(r_sys)
        and 3
        ld hl,work_drive
        cp (hl)
        call nz,drive_switch
        ld a,(WORK+D_STATE)
        cp DS_NEW
        call z,fdi_mount
        ld a,(WORK+D_STATE)
        cp DS_READY
        ret z
        scf
        ret

; A = drive: bring its descriptor into WORK
drive_switch:
        ld (work_drive),a
        ld a,DS_NEW             ; mount it again
        ld (WORK+D_STATE),a
        xor a
        ld (WORK+D_WP),a
        ld (tc_valid),a
        ld (blk_valid),a
        ret

; ---- mount: check the header and note where every track header is
fdi_mount:
        xor a
        ld (blk_valid),a
        ld (WORK+D_KIND),a      ; K_FDI
        call esx_unit_check     ; a vdisk with 512-byte blocks, or not ours
        jp c,fm_bad
        ld hl,0
        ld (f_off),hl
        xor a
        ld (f_off+2),a
        ld de,hdr
        ld bc,16
        call file_read
        jp c,fm_bad
        ld hl,(hdr)
        ld de,#4454             ; "TD"
        or a
        sbc hl,de
        jp z,td_mount           ; a Teledisk image
        ld hl,hdr
        ld a,(hl)
        cp 'F'
        jp nz,fm_bad
        inc hl
        ld a,(hl)
        cp 'D'
        jp nz,fm_bad
        inc hl
        ld a,(hl)
        cp 'I'
        jp nz,fm_bad
        ld a,(hdr+3)            ; write protected in the header, or the file
        ld hl,WORK+D_WP         ; is read-only
        or (hl)
        ld (hl),a
        ld a,(hdr+5)            ; cylinders, high byte
        or a
        jp nz,fm_bad
        ld a,(hdr+7)            ; heads, high byte
        or a
        jp nz,fm_bad
        ld a,(hdr+6)
        ld (WORK+D_HEADS),a
        dec a
        cp 2
        jr nc,fm_bad            ; heads must be 1 or 2
        ld a,(hdr+4)
        ld (WORK+D_CYLS),a
        ld b,a
        ld a,(hdr+6)
        cp 2
        ld a,b
        jr nz,fm_one
        add a,a
        jr c,fm_bad
fm_one: or a
        jr z,fm_bad
        cp MAXTRK + 1
        jr nc,fm_bad
        ld (m_cnt),a
        ld hl,(hdr+10)          ; sector data area
        ld (WORK+D_DATA),hl
        xor a
        ld (WORK+D_DATA+2),a
        ld hl,(hdr+12)          ; extra header bytes
        ld de,14
        add hl,de
        ld (f_off),hl
        ld a,0
        adc a,a
        ld (f_off+2),a
        ld hl,WORK+D_TRK
        ld (m_ptr),hl
fm_track:
        ld hl,(m_ptr)           ; note this track header's file offset
        ld de,f_off
        ex de,hl
        ldi
        ldi
        ldi
        ld (m_ptr),de
        ld de,tc_hdr
        ld bc,7
        call file_read
        jr c,fm_bad
        ld a,(tc_hdr+6)         ; sectors: skip 7 bytes each
        ld l,a
        ld h,0
        ld d,h
        ld e,l
        add hl,hl
        add hl,hl
        add hl,hl
        or a
        sbc hl,de
        ld de,(f_off)
        add hl,de
        ld (f_off),hl
        jr nc,fm_next
        ld hl,f_off+2
        inc (hl)
fm_next:
        ld hl,m_cnt
        dec (hl)
        jr nz,fm_track
        ld a,DS_READY
        jr fm_end
fm_bad: ld a,DS_BAD
fm_end: ld (WORK+D_STATE),a
        xor a
        ld (tc_valid),a
        ret

; ---- track cache: headers of the selected drive's current cylinder and side
; -> C on read error. An empty or missing track gives tc_n = 0.
track_load:
        call cur_cyl
        ld b,a
        call cur_side
        ld c,a
        ld a,(tc_valid)
        or a
        jr z,tl_load
        ld a,(tc_cyl)
        cp b
        jr nz,tl_load
        ld a,(tc_side)
        cp c
        ret z                   ; NC
tl_load:
        ld a,b
        ld (tc_cyl),a
        ld a,c
        ld (tc_side),a
        xor a
        ld (tc_n),a
        ld (ra_idx),a
        inc a
        ld (tc_valid),a
        ld a,b
        ld hl,WORK+D_CYLS
        cp (hl)
        jr nc,tl_empty
        ld a,c
        ld hl,WORK+D_HEADS
        cp (hl)
        jr nc,tl_empty
        ld a,(WORK+D_KIND)
        or a
        jp nz,td_load
        call trk_entry
        ld de,f_off
        ldi
        ldi
        ldi
        ld de,tc_hdr
        ld bc,7
        call file_read
        jr c,tl_err
        ld a,(tc_hdr+6)
        cp MAXSEC + 1
        jr c,tl_n
        ld a,MAXSEC
tl_n:   ld (tc_n),a
        or a
        ret z                   ; NC
        ld hl,(tc_hdr)          ; sector data = data area + track offset
        ld de,(WORK+D_DATA)
        add hl,de
        ld (tc_base),hl
        ld a,(tc_hdr+2)
        ld e,a
        ld a,(WORK+D_DATA+2)
        adc a,e
        ld (tc_base+2),a
        ld a,(tc_n)
        ld l,a
        ld h,0
        ld d,h
        ld e,l
        add hl,hl
        add hl,hl
        add hl,hl
        or a
        sbc hl,de
        ld b,h
        ld c,l
        ld de,tc_sec
        call file_read
        ret nc
tl_err: xor a
        ld (tc_valid),a
        ld (tc_n),a
        scf
        ret
tl_empty:
        or a
        ret

; B = cylinder, C = side -> HL = its entry in the track table (file offset of
; its header)
trk_entry:
        ld l,b                  ; track = cylinder * heads + side
        ld h,0
        ld a,(WORK+D_HEADS)
        cp 2
        jr nz,te_one
        add hl,hl
te_one: ld e,c
        ld d,0
        add hl,de
        ld d,h                  ; x3
        ld e,l
        add hl,hl
        add hl,de
        ld de,WORK+D_TRK
        add hl,de
        ret

; write the cached sector headers (tc_sec) back to the track's header in the
; file. -> C on error
hdr_store:
        ld a,(tc_cyl)
        ld b,a
        ld a,(tc_side)
        ld c,a
        call trk_entry
        ld de,f_off
        ldi
        ldi
        ldi
        ld hl,f_off             ; the sector list follows the 7-byte track header
        ld a,7
        call add24a
        ld a,(tc_n)
        ld l,a
        ld h,0
        ld d,h
        ld e,l
        add hl,hl
        add hl,hl
        add hl,hl
        or a
        sbc hl,de
        ld b,h
        ld c,l
        ld de,tc_sec
        jr file_write

add24a:                         ; (HL) += A, 3 bytes
        add a,(hl)
        ld (hl),a
        inc hl
        ld a,(hl)
        adc a,0
        ld (hl),a
        inc hl
        ld a,(hl)
        adc a,0
        ld (hl),a
        ret

; ---- file_read: BC bytes from file offset f_off (which advances) to DE.
; ---- file_write: BC bytes from DE to file offset f_off; every block it
; touches is read (unless all of it is replaced), changed and written back at once. -> C on error.
file_write:
        ld a,1
        jr fio
file_read:
        xor a
fio:    ld (fio_dir),a
        ld (fr_dst),de
        ld (fr_cnt),bc
fr_loop:
        ld hl,(fr_cnt)
        ld a,h
        or l
        ret z                   ; NC
        ld hl,(f_off+1)         ; block = offset >> 9
        srl h
        rr l
        ld a,(fio_dir)          ; writing all 512 bytes of a block: no need to
        or a                    ; read it first
        jr z,fr_load
        ld a,(f_off+1)
        and 1
        ld b,a
        ld a,(f_off)
        or b
        jr nz,fr_load
        ld a,(fr_cnt+1)
        cp 2
        jr c,fr_load
        ld (blk_idx),hl
        ld (blk_valid),a        ; (blk_store clears it on an error)
        jr fr_have
fr_load:
        call blk_load
        ret c
fr_have:
        ld a,(f_off+1)          ; BC = offset in the block
        and 1
        ld b,a
        ld a,(f_off)
        ld c,a
        ld hl,blkbuf
        add hl,bc
        push hl
        ld hl,512
        or a
        sbc hl,bc               ; bytes left in this block
        ld bc,(fr_cnt)
        or a
        sbc hl,bc
        add hl,bc
        jr c,fr_part            ; fewer than wanted
        ld h,b
        ld l,c
fr_part:
        ld b,h
        ld c,l                  ; BC = bytes from this block
        ld hl,(fr_cnt)
        or a
        sbc hl,bc
        ld (fr_cnt),hl
        ld hl,(f_off)
        add hl,bc
        ld (f_off),hl
        jr nc,fr_copy
        ld hl,f_off+2
        inc (hl)
fr_copy:
        pop hl
        ld de,(fr_dst)
        ld a,(fio_dir)
        or a
        jr nz,fw_copy
        ldir
        ld (fr_dst),de
        jr fr_loop
fw_copy:
        ex de,hl
        ldir
        ld (fr_dst),hl
        call blk_store
        jp nc,fr_loop
        ret

; write blkbuf back to its block of the image. -> C on error (blkbuf is then forgotten)
blk_store:
        ld de,(blk_idx)
        call esx_block_write
        ret nc
        xor a
        ld (blk_valid),a
        scf
        ret

; HL = block number in the file: read it into blkbuf (unless it is there).
; -> C on error.
blk_load:
        ld a,(blk_valid)
        or a
        jr z,bl_map
        ld de,(blk_idx)
        push hl
        sbc hl,de
        pop hl
        ret z                   ; NC
bl_map: ld (blk_idx),hl
        xor a
        ld (blk_valid),a
        ex de,hl
        call esx_block_read
        ret c
        ld a,1
        ld (blk_valid),a
        or a
        ret
