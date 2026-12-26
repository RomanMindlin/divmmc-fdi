; Part of the WD1793 model (wd1793.asm: bulk_out), kept apart because the
; space below WORK is full: fdiko.asm puts it at #3C00.

; Write Track from memory (IS-DOS's format.com): the bytes of an ID or data
; field are copied together, and gap bytes up to the next sync byte skipped.
bo_track:
        cp X_WTRACK
        jp nz,bo_byte
        push hl
        ld hl,TRACK_LEN
        ld de,(wt_count)
        or a
        sbc hl,de               ; bytes left in the track
        ld a,(wt_state)
        or a
        jr z,bt_len
        ld de,(x_left)          ; no further than the end of the field
        sbc hl,de
        add hl,de
        jr c,bt_len
        ex de,hl
bt_len: ld b,h
        ld c,l
        pop hl
        push hl
        dec hl
        add hl,bc
        pop hl
        jp c,bo_byte            ; past #FFFF: one at a time
        or a
        jr z,bt_gap
        push bc
        ld de,(x_ptr)
        ldir
        ld (x_ptr),de
        pop de
        push hl
        ld hl,(x_left)
        or a
        sbc hl,de
        ld (x_left),hl
        push de
        call z,wt_fdone
        pop de
bt_took:                        ; DE = bytes taken; the host's HL on the stack
        ld a,(bk_b)
        sub e
        ld (bk_b),a
        call wt_adv
        xor a
        ld (polls),a
        pop hl
        jp bo_loop
bt_gap: ld a,(wt_a1)
        or a
        jp nz,bo_byte           ; a mark may follow the sync bytes
        ld a,#F5
        cp (hl)
        jp z,bo_byte
        ld d,h
        ld e,l
        cpir
        jr nz,bt_end
        dec hl                  ; stop at the sync byte
bt_end: push hl
        or a
        sbc hl,de
        ex de,hl
        jr bt_took
