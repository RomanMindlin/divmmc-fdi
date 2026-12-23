; TD0 layer: Teledisk images, plain ("TD") only. An image with advanced
; compression ("td") is compressed as a whole and can't be read from the
; middle: it does not mount (Not Ready). tools/td0.py describes the format.
;
; Sector data in a TD0 is stored raw or packed (a repeated 2-byte pattern, or
; runs), so where a track starts is only known by walking the tracks before
; it. No track table is built at mount: a track is looked for when it is
; first wanted, from where the last search stopped (D_DATA), and every
; track met on the way is noted in D_TRK.
;
; The track cache holds what the FDI layer's does: C H R N, flags as FDI's
; (bit 7 deleted, bit N data CRC good) and the offset from tc_base, which
; is here the track header, to the sector's header. Bits 4-5 of the flags
; give how its data is kept (TC_*). Sectors without an ID are left out.
; A sector without data has its ID: Read Sector gives Record Not Found.
;
; Writes: a sector stored raw is written in place, and its header gets the
; new flags and CRC byte. Others can't be (the file is never resized): Write
; Fault. Write Track always ends with Write Fault.

TF_CRC          EQU #02         ; TD0 sector flags: data CRC error
TF_DEL          EQU #04         ;   deleted data mark
TF_NODATA       EQU #30         ;   no data kept (#10: DOS mode, #20: no data field)
TF_NOID         EQU #40         ;   no ID field
TC_RAW          EQU #00         ; track cache flags: data stored raw, its full size
TC_PACKED       EQU #10         ;   anything else with data: decoded when read
TC_NONE         EQU #30         ;   no data

td_store:       DB 0            ; td_track: 1 = fill the track cache
td_k:           DB 0            ; sectors left in the track
td_cls:         DB 0
td_rel:         DW 0            ; sector header, from the track header
td_th:          DS 4            ; track header: sectors, cylinder, head, CRC
td_sh:          DS 6            ; sector header: C H R N flags CRC
td_len:         DW 0            ; data block: length (with the encoding byte),
td_enc:         DB 0            ; encoding
sw_cls:         DB 0            ; sec_where: TC_* of the sector
td_out:         DW 0            ; decoding: next byte of secbuf
td_end:         DW 0            ;   end of the sector in secbuf
td_left:        DW 0            ;   encoded bytes not read yet
td_blk:         DS 4            ;   block header

; ---- mount (from fdi_mount: hdr holds the first 16 bytes of the file)
td_mount:
        ld a,(hdr+9)            ; sides: 1 or 2
        ld (WORK+D_HEADS),a
        dec a
        cp 2
        jp nc,fm_bad
        ld a,K_TD0
        ld (WORK+D_KIND),a
        ld a,MAXTRK / 2
        ld (WORK+D_CYLS),a
        ld hl,WORK+D_TRK        ; no track met yet
        ld de,WORK+D_TRK+1
        ld bc,MAXTRK * 3 - 1
        ld (hl),0
        ldir
        ld hl,12                ; the first track: after the comment, if any
        ld a,(hdr+7)
        rla
        jr nc,tm_first
        ld hl,(hdr+14)          ; its length, after its 10-byte header
        ld de,12 + 10
        add hl,de
tm_first:
        ld (WORK+D_DATA),hl
        ld a,0
        adc a,a
        ld (WORK+D_DATA+2),a
        ld a,DS_READY
        jp fm_end

; ---- the track cache (from track_load: tc_cyl / tc_side are in range,
; tc_n = 0). -> C on a read error
td_load:
        call td_entry
        jr nz,tdl_have
        ld hl,WORK+D_DATA       ; not met yet: walk on, if anything is left
        ld a,(hl)
        inc hl
        or (hl)
        inc hl
        or (hl)
        ret z                   ; no such track: empty (NC)
        ld hl,WORK+D_DATA
        ld de,f_off
        ldi
        ldi
        ldi
        xor a
        ld (td_store),a
        call td_track
        jp c,tl_err
        ld hl,f_off             ; NZ: the next track header
        jr nz,tdl_next
        ld hl,tdl_none          ; Z: the end of the tracks
tdl_next:
        ld de,WORK+D_DATA
        ldi
        ldi
        ldi
        jr td_load
tdl_have:
        ld de,f_off             ; HL -> its header's offset
        ldi
        ldi
        ldi
        ld a,1
        ld (td_store),a
        call td_track
        jp c,tl_err
        or a
        ret
tdl_none:       DB 0,0,0

; -> HL = the entry of track tc_cyl / tc_side in D_TRK, NZ if it is known
td_entry:
        ld a,(tc_cyl)
        ld b,a
        ld a,(tc_side)
        ld c,a
        call trk_entry
        ld a,(hl)
        inc hl
        or (hl)
        inc hl
        or (hl)
        dec hl
        dec hl
        ret

; f_off = a track header: read it and its sector headers. f_off -> the next
; track header, tc_base = this one. The track is noted in D_TRK if it has no
; entry yet. With td_store set its sectors go into the track cache.
; -> C: read error. NC + Z: the end of the tracks. NC + NZ: done.
td_track:
        ld hl,f_off
        ld de,tc_base
        ldi
        ldi
        ldi
        ld de,td_th
        ld bc,4
        call file_read
        ret c
        ld a,(td_th)
        inc a
        ret z                   ; 255 sectors: the end
        ld a,(td_th+1)          ; cylinder
        ld hl,WORK+D_CYLS
        cp (hl)
        jr nc,tt_secs
        ld b,a
        ld a,(td_th+2)          ; head (bit 0; bit 7 = FM)
        and 1
        ld c,a
        ld a,(WORK+D_HEADS)
        dec a
        cp c
        jr c,tt_secs            ; side 1 of a 1-sided image
        call trk_entry
        ld a,(hl)
        inc hl
        or (hl)
        inc hl
        or (hl)
        jr nz,tt_secs           ; met before: the first one counts
        dec hl
        dec hl
        ex de,hl
        ld hl,tc_base
        ldi
        ldi
        ldi
tt_secs:
        ld a,(td_th)
        ld (td_k),a
        or a
        jp z,tt_done
tt_sec: ld hl,(f_off)
        ld de,(tc_base)
        or a
        sbc hl,de
        ld (td_rel),hl
        ld de,td_sh
        ld bc,6
        call file_read
        ret c
        ld a,TC_NONE
        ld (td_cls),a
        ld a,(td_sh+4)
        and TF_NODATA
        jr nz,tt_keep
        ld de,td_len            ; length, encoding
        ld bc,3
        call file_read
        ret c
        ld hl,(td_len)          ; past the data: length - 1 more bytes
        dec hl
        push hl
        ld de,(f_off)
        add hl,de
        ld (f_off),hl
        jr nc,tt_skip
        ld hl,f_off+2
        inc (hl)
tt_skip:
        pop de
        ld a,TC_PACKED
        ld (td_cls),a
        ld a,(td_enc)
        or a
        jr nz,tt_keep
        ld a,(td_sh+3)          ; raw: is it the size its N gives (128..1024)?
        cp 4
        jr nc,tt_keep
        call n_size
        or a
        sbc hl,de
        jr nz,tt_keep
        xor a                   ; TC_RAW
        ld (td_cls),a
tt_keep:
        ld a,(td_store)
        or a
        jr z,tt_next
        ld a,(td_sh+4)
        and TF_NOID
        jr nz,tt_next
        ld a,(tc_n)
        cp MAXSEC
        jr nc,tt_next
        inc a
        ld (tc_n),a
        dec a
        call sec_hdr
        ex de,hl
        ld hl,td_sh             ; C H R N
        ldi
        ldi
        ldi
        ldi
        ld a,(td_sh+4)          ; flags: deleted mark, CRC good for N
        ld c,0
        and TF_DEL
        jr z,tt_mark
        ld c,#80
tt_mark:
        ld a,(td_sh+3)
        ld b,a
        call nf_flags
        ld c,a
        ld a,(td_sh+4)
        and TF_CRC
        ld a,c
        jr z,tt_crc
        and #80
tt_crc: ld hl,td_cls
        or (hl)
        ld (de),a
        inc de
        ld hl,td_rel
        ldi
        ldi
tt_next:
        ld hl,td_k
        dec (hl)
        jp nz,tt_sec
tt_done:
        or 1                    ; NC, NZ
        ret

; ---- sector data
; from sec_where: HL -> the offset's high byte in the cache, BC = the offset
; -> BC = the offset of the data (past the 6-byte header, length and
; encoding), sw_cls; a sector without data gets Record Not Found and a CRC
; error in x_end
td_where:
        dec hl
        dec hl
        ld a,(hl)
        and TC_NONE
        ld (sw_cls),a
        cp TC_NONE
        jr nz,tw_data
        ld a,(x_end)
        or ST_RNF | ST_CRCERR
        ld (x_end),a
tw_data:
        ld hl,9
        add hl,bc
        ld b,h
        ld c,l
        ret

; from sec_data: f_off, x_size from sec_where -> secbuf. C on error
td_data:
        ld a,(sw_cls)
        or a
        jp z,sd_raw             ; raw: as an FDI's
        call td_zero
        ld a,(sw_cls)
        cp TC_NONE
        ret z                   ; no data: zeros (NC)
; packed: f_off is its data; its length and encoding are just before it
        ld a,3
        call f_back
        ld de,td_len
        ld bc,3
        call file_read
        ret c
        ld hl,(td_len)
        dec hl
        ld (td_left),hl
        ld a,(td_enc)
        or a
        jr z,td_e0
        dec a
        jr z,td_e1
        dec a
        jr z,td_e2
        scf                     ; unknown encoding
        ret

td_e0:  ld bc,(td_left)         ; raw, but not of its N's size
        jr td_lit

; 1: blocks of a count (2 bytes) and a 2-byte pattern, repeated count times
td_e1:  call td_more
        ret z
        ld bc,4
        call td_blk_rd
        ret c
        ld de,(td_blk)
te1_rep:
        ld a,d
        or e
        jr z,td_e1
        ld a,(td_blk+2)
        call td_put
        ret z
        ld a,(td_blk+3)
        call td_put
        ret z
        dec de
        jr te1_rep

; 2: blocks of 0, n and n bytes as they are, or of k, n and 2k bytes
; repeated n times
td_e2:  call td_more
        ret z
        ld bc,2
        call td_blk_rd
        ret c
        ld a,(td_blk+1)
        ld c,a                  ; C = n
        ld a,(td_blk)
        or a
        jr nz,te2_rep
        ld b,a                  ; BC = n
        call td_lit
        ret c
        jr td_e2
te2_rep:
        ld l,a                  ; the pattern: 2k bytes
        ld h,0
        add hl,hl
        ld b,c                  ; B = n
        push bc
        ld b,h
        ld c,l
        ld hl,(td_out)
        push hl                 ; where it starts
        push bc                 ; its length
        call td_lit
        pop de                  ; DE = 2k
        pop hl                  ; HL = the pattern
        pop bc                  ; B = n
        ret c
        call td_full
        ret z
        ld a,b
        or a
        jr z,td_e2
te2_copy:                       ; n - 1 more copies, made from the output
        dec b
        jr z,td_e2
        push de
te2_byte:
        ld a,(hl)
        inc hl
        call td_put
        jr z,te2_full
        dec de
        ld a,d
        or e
        jr nz,te2_byte
        pop de
        jr te2_copy
te2_full:
        pop de
        ret                     ; Z, NC

; BC bytes from the file to td_out, as many as fit in the sector (the rest is
; never needed: the sector is then complete). -> C on error
td_lit: ld hl,(td_left)
        or a
        sbc hl,bc
        ld (td_left),hl
        ld hl,(td_end)
        ld de,(td_out)
        or a
        sbc hl,de               ; HL = room
        sbc hl,bc
        add hl,bc
        jr nc,tl_fits
        ld b,h
        ld c,l
tl_fits:
        ld a,b
        or c
        ret z                   ; NC
        ld hl,(td_out)
        add hl,bc
        ld (td_out),hl
        jp file_read            ; DE = where they go

; BC bytes of a block header -> td_blk. -> C on error
td_blk_rd:
        ld hl,(td_left)
        or a
        sbc hl,bc
        ld (td_left),hl
        ld de,td_blk
        jp file_read

; -> Z (NC) when the sector is complete or the encoded data has ended
td_more:
        call td_full
        ret z
        ld hl,(td_left)
        dec hl
        ld a,h
        cpl
        and #80                 ; Z if td_left was 0 or less
        ret

; A -> the next byte of the sector. -> Z (NC) when the sector is complete.
; Keeps BC, DE, HL.
td_put: push hl
        ld hl,(td_out)
        ld (hl),a
        inc hl
        ld (td_out),hl
        pop hl
td_full:                        ; -> Z (NC) when the sector is complete
        push hl
        push de
        ld hl,(td_out)
        ld de,(td_end)
        or a
        sbc hl,de
        pop de
        pop hl
        ret

; secbuf = x_size zeros; td_out at its start, td_end at its end. NC
td_zero:
        ld hl,secbuf
        ld (td_out),hl
        ld bc,(x_size)
        add hl,bc
        ld (td_end),hl
        ld hl,secbuf
        ld d,h
        ld e,l
        inc de
        dec bc
        ld (hl),0
        ldir
        or a
        ret

; f_off -= A
f_back: ld hl,(f_off)
        ld e,a
        ld d,0
        or a
        sbc hl,de
        ld (f_off),hl
        ret nc
        ld hl,f_off+2
        dec (hl)
        ret

; ---- a raw sector has been written (from xd_write; x_foff = its data,
; x_hdr = its entry in the cache): its header gets the new flags (deleted
; mark from a0, no CRC error) and the low byte of the data's CRC; so does the
; cache (as FDI flags, TC_RAW). Then on as for an FDI.
td_written:
        ld hl,x_foff            ; the header's flags and CRC: data - 5
        ld de,f_off
        ldi
        ldi
        ldi
        ld a,5
        call f_back
        ld de,td_sh
        ld bc,2
        call file_read
        jp c,xd_fault
        ld a,2
        call f_back
        ld a,(r_cmd)            ; a0 -> TF_DEL
        and 1
        rlca
        rlca
        ld c,a
        ld a,(td_sh)
        and ~(TF_CRC | TF_DEL) & #FF
        or c
        ld (td_sh),a
        ld hl,0
        ld de,secbuf
        ld bc,(x_size)
        call crc_td
        ld a,l
        ld (td_sh+1),a
        ld de,td_sh
        ld bc,2
        call file_write
        jp c,xd_fault
        ld hl,(x_hdr)
        inc hl
        inc hl
        inc hl
        ld a,(hl)               ; N
        inc hl
        call new_flags
        ld (hl),a
        jp xd_next

; HL = CRC, DE -> BC bytes (BC > 0) -> HL: Teledisk's CRC (polynomial A097,
; MSB first)
crc_td: ld a,(de)
        inc de
        xor h
        ld h,a
        push bc
        ld b,8
ct_bit: add hl,hl
        jr nc,ct_next
        ld a,h
        xor #A0
        ld h,a
        ld a,l
        xor #97
        ld l,a
ct_next:
        djnz ct_bit
        pop bc
        dec bc
        ld a,b
        or c
        jr nz,crc_td
        ret
