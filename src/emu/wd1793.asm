; WD1793 model, as seen through the Beta 128 interface.
;
; Ports (fdiko.asm passes the low byte):
;   #1F command / status   #3F track   #5F sector   #7F data
;   #FF system register (any port with bit 7 set and low bits 11111):
;       write: bits 0-1 drive, bit 2 reset (0 = held in reset), bit 3 head load,
;              bit 4 side (0 = side 1), bit 6 density
;       read:  bit 7 INTRQ, bit 6 DRQ
;
; Commands finish at once, except transfers, which hold DRQ until the host
; has taken or given every byte. A written sector goes to the image as soon
; as its last byte arrives. Write Track can only reformat a track with the
; layout it already has in the image (same number and sizes of sectors): an
; FDI file is never resized. Anything else ends with Write Fault, and so does
; any Write Track on a TD0 image. In a TD0 only sectors stored raw can be
; written (td0.asm); others end with Write Fault. Read Track
; makes up the raw track from the image's sector list (see rt_start).

MAXCYL          EQU 86          ; the head stops here

; status bits
ST_NOTREADY     EQU #80
ST_WPROT        EQU #40
ST_HEADLD       EQU #20         ; Type I
ST_RECTYPE      EQU #20         ; Type II/III reads: deleted data mark
ST_WRFAULT      EQU #20         ; Type II/III writes: write fault
ST_SEEKERR      EQU #10         ; Type I
ST_RNF          EQU #10         ; Type II/III: record not found
ST_CRCERR       EQU #08
ST_LOSTDATA     EQU #04         ; Type II/III
ST_TRACK0       EQU #04         ; Type I
ST_INDEX        EQU #02         ; Type I
ST_DRQ          EQU #02         ; Type II/III
ST_BUSY         EQU #01

; A real WD1793 drops a byte the host doesn't take within 32 us, and the
; command still ends with INTRQ. Here: this many reads of status or #FF in a
; row while DRQ is pending means the host isn't taking the data.
LOST_POLLS      EQU 32

X_NONE          EQU 0
X_READ          EQU 1           ; Read Sector
X_ADDR          EQU 2           ; Read Address
X_WRITE         EQU 3           ; Write Sector
X_WTRACK        EQU 4           ; Write Track
X_RTRACK        EQU 5           ; Read Track

TRACK_LEN       EQU 6250        ; bytes from index to index (MFM, 300 rpm)

; ---------------------------------------------------------------- registers
r_track:        DB 0
r_sector:       DB 1
r_data:         DB 0
r_cmd:          DB 0
r_sys:          DB #3C          ; drive A, not in reset, head loaded, side 0
st_bits:        DB 0            ; status bits kept between reads (see rd_status)
st_type1:       DB 1            ; 1: status shows the Type I bits
intrq:          DB 0            ; #80 while INTRQ is active
drq:            DB 0            ; #40 while DRQ is active
hld:            DB 0            ; ST_HEADLD when the last Type I command had h set
step_dir:       DB 1            ; +1 in, -1 out
idx_cnt:        DB 0            ; counts status reads: drives the index pulse
head_cyl:       DB 0,0,0,0      ; where each drive's head is
x_kind:         DB X_NONE       ; transfer in progress
x_ptr:          DW 0            ; next byte
x_step:         DB 1            ; added to x_ptr per byte: 0 in a Read Track gap
x_left:         DW 0            ; bytes still to go
x_size:         DW 0            ; sector size of the current sector
x_end:          DB 0            ; status bits for the end of this sector
ra_idx:         DB 0            ; Read Address: next header in the track
polls:          DB 0            ; status / #FF reads since the last data byte
x_hdr:          DW 0            ; Write Sector: the sector's header in tc_sec
x_foff:         DS 3            ; Write Sector: file offset of its data
wt_state:       DB 0            ; Write Track: 0 between fields, 1 ID field, 2 data field
wt_a1:          DB 0            ; sync bytes (F5) just seen
wt_have:        DB 0            ; an ID field is waiting for its data
wt_dam:         DB 0            ; data mark of the data field: FB or F8 (deleted)
wt_idb:         DS 4            ; C H R N of the last ID field
wt_k:           DB 0            ; sectors written so far
wt_fault:       DB 0
wt_dirty:       DB 0            ; a sector header differs from the image's
wt_count:       DW 0            ; bytes of the track so far

; ---------------------------------------------------------------- reads
emu_read:
        bit 7,a
        jr nz,rd_sys
        and #60
        jr z,rd_status
        cp #20
        jr z,rd_track
        cp #40
        jr z,rd_sector
; #7F: data register
        ld a,(drq)
        or a
        jr z,rd_datareg
        xor a
        ld (polls),a
        ld hl,(x_ptr)
        ld a,(x_step)
        ld e,a
        ld d,0
        ld a,(hl)
        add hl,de
        ld (x_ptr),hl
        ld (r_data),a
        ld hl,(x_left)
        dec hl
        ld (x_left),hl
        ld b,a
        ld a,h
        or l
        ld a,b
        ret nz
        push af
        call x_done
        pop af
        ret
rd_datareg:
        ld a,(r_data)
        ret
rd_track:
        ld a,(r_track)
        ret
rd_sector:
        ld a,(r_sector)
        ret
rd_sys:
        ld a,(drq)
        or a
        call nz,poll_count
        ld a,(drq)
        ld b,a
        ld a,(intrq)
        or b
        or #3F
        ret

rd_status:                      ; reading status clears INTRQ
        ld a,(drq)
        or a
        call nz,poll_count
        xor a
        ld (intrq),a
        ld a,(st_type1)
        or a
        jr nz,status_type1
        call drive_ready        ; Not Ready follows the drive in every view
        ld b,0
        jr nc,s2_ready
        ld b,ST_NOTREADY
s2_ready:
        ld a,(drq)
        or a
        jr z,s2_nodrq
        set 1,b                 ; ST_DRQ
s2_nodrq:
        ld a,(st_bits)
        and #7F
        or b
        ret

status_type1:
        ld hl,idx_cnt
        inc (hl)
        call drive_ready
        ld b,ST_NOTREADY
        jr c,s1_common          ; no image: not ready, and no index pulses
        ld b,0
        ld a,(WORK+D_WP)
        or a
        jr z,s1_index
        ld b,ST_WPROT
s1_index:
        ld a,(idx_cnt)
        and #0F
        jr nz,s1_common
        set 1,b                 ; ST_INDEX for 1 read in 16
s1_common:
        ld a,(hld)
        or b
        ld b,a
        ld a,(st_bits)
        and ST_SEEKERR | ST_CRCERR | ST_BUSY
        or b
        ld b,a
        call cur_cyl
        or a
        ld a,b
        ret nz
        or ST_TRACK0
        ret

; ---------------------------------------------------------------- writes
emu_write:
        bit 7,a
        jr nz,wr_sys
        and #60
        jr z,wr_cmd
        cp #20
        jr z,wr_track
        cp #40
        jr z,wr_sector
        ld a,c                  ; #7F
        ld (r_data),a
        ld a,(drq)
        or a
        ret z
        xor a
        ld (polls),a
        ld a,(x_kind)
        cp X_WTRACK
        jp z,wt_byte
        cp X_WRITE
        ret nz
        ld hl,(x_ptr)
        ld (hl),c
        inc hl
        ld (x_ptr),hl
        ld hl,(x_left)
        dec hl
        ld (x_left),hl
        ld a,h
        or l
        ret nz
        jp x_done
wr_track:
        ld a,c
        ld (r_track),a
        ret
wr_sector:
        ld a,c
        ld (r_sector),a
        ret

wr_sys:
        ld a,(r_sys)
        ld b,a
        ld a,c
        ld (r_sys),a
        bit 2,a
        jr z,wd_reset           ; held in reset
        bit 2,b
        ret nz                  ; was not in reset
        ; leaving reset: the WD1793 runs a Restore
        call cyl_ptr
        ld (hl),0
        xor a
        ld (r_track),a
        ld a,1
        ld (st_type1),a
        ld a,#80
        ld (intrq),a
        ret

wd_reset:
        xor a
        ld (st_bits),a
        ld (intrq),a
        ld (drq),a
        ld (x_kind),a
        inc a
        ld (r_sector),a
        ld (st_type1),a
        ret

; ---------------------------------------------------------------- commands
wr_cmd:
        ld a,c
        and #F0
        cp #D0
        jr z,cmd_force
        ld a,c
        ld (r_cmd),a
        xor a                   ; a new command cuts short a running transfer
        ld (intrq),a
        ld (drq),a
        ld (x_kind),a
        ld (st_bits),a
        bit 7,c
        jr z,cmd_type1
        bit 6,c
        jp z,cmd_type2
        jp cmd_type3

; Force Interrupt: stop what is running. With bit 3 set INTRQ goes active now.
cmd_force:
        xor a
        ld (drq),a
        ld a,(x_kind)
        or a
        jr nz,cf_running
        ld (st_bits),a
        inc a
        ld (st_type1),a
        jr cf_irq
cf_running:
        xor a
        ld (x_kind),a
        ld hl,st_bits
        res 0,(hl)
cf_irq:
        ld a,c
        and 8
        ret z
        ld a,#80
        ld (intrq),a
        ret

; ---- Type I: Restore, Seek, Step, Step-in, Step-out (C = command)
cmd_type1:
        ld a,1
        ld (st_type1),a
        ld a,c
        and 8                   ; h: load head
        add a,a
        add a,a
        ld (hld),a
        call cyl_ptr            ; HL -> head position of the selected drive
        ld a,c
        rrca
        rrca
        rrca
        rrca
        and #0F
        jr z,t1_restore
        dec a
        jr z,t1_seek
        cp 3
        jr c,t1_step            ; Step: same direction as last time
        ld b,1
        cp 5
        jr c,t1_dir             ; Step-in
        ld b,#FF                ; Step-out
t1_dir: ld a,b
        ld (step_dir),a
t1_step:
        ld a,(step_dir)
        ld b,a
        call move_head
        bit 4,c                 ; u: update the track register
        jr z,t1_verify
        ld a,(r_track)
        add a,b
        ld (r_track),a
        jr t1_verify
t1_restore:
        ld (hl),0
        xor a
        ld (r_track),a
        ld a,#FF
        ld (step_dir),a
        jr t1_verify
t1_seek:
        ld a,(r_track)
        ld b,a
        ld a,(r_data)
        ld (r_track),a
        sub b                   ; signed distance
        jr z,t1_verify
        ld b,1
        jp p,t1_seek_in
        ld b,#FF
t1_seek_in:
        push af
        ld a,b
        ld (step_dir),a
        pop af
        call move_head
t1_verify:
        bit 2,c                 ; V: check an ID field on the new track
        jr z,t1_done
        call drive_ready
        jr c,t1_seekerr
        call track_load
        jr c,t1_seekerr
        ld a,(tc_n)
        or a
        jr z,t1_seekerr
        ld b,a
        ld hl,tc_sec
        ld de,7
        ld a,(r_track)
t1_vloop:
        cp (hl)
        jr z,t1_done
        add hl,de
        djnz t1_vloop
t1_seekerr:
        ld a,ST_SEEKERR
        ld (st_bits),a
t1_done:
        ld a,#80
        ld (intrq),a
        ret

; A = signed steps, HL -> head position: move it, keeping it in 0..MAXCYL
move_head:
        push bc
        push de
        ld e,a
        ld d,0
        bit 7,a
        jr z,mh_pos
        dec d
mh_pos: push hl
        ld l,(hl)
        ld h,0
        add hl,de
        bit 7,h
        jr z,mh_low
        ld hl,0
mh_low: ld de,MAXCYL + 1
        or a
        sbc hl,de
        add hl,de
        jr c,mh_ok
        ld hl,MAXCYL
mh_ok:  ld a,l
        pop hl
        ld (hl),a
        pop de
        pop bc
        ret

; ---- Type II: Read Sector, Write Sector (C = command)
cmd_type2:
        xor a
        ld (st_type1),a
        call drive_ready
        jr c,t2_notready
        ld a,(r_cmd)
        bit 5,a
        jr z,t2_go              ; Read Sector
        ld a,(WORK+D_WP)
        or a
        jr nz,t2_wprot
t2_go:  call track_load
        jr c,t2_rnf
        call sec_find
        jr c,t2_rnf
        ld a,(r_cmd)
        bit 5,a
        jr nz,ws_sector
        call sec_load
        jr c,t2_rnf
        ld hl,secbuf
        ld de,(x_size)
        ld a,X_READ
start_xfer:                     ; HL = data, DE = length, A = kind
        ld (x_kind),a
        ld a,1
        ld (x_step),a
        xor a
        ld (polls),a
        ld (x_ptr),hl
        ld (x_left),de
        ld a,ST_BUSY
        ld (st_bits),a
        ld a,#40
        ld (drq),a
        ret

; Write Sector: HL = the sector's header. Take its data from the host.
ws_sector:
        ld (x_hdr),hl
        call sec_where
        ld a,(WORK+D_KIND)
        or a
        jr z,ws_go
        ld a,(sw_cls)           ; TD0: only a sector stored raw is written
        or a                    ; (in place: the file is never resized)
        jp nz,xd_fault
ws_go:  ld hl,f_off
        ld de,x_foff
        ld bc,3
        ldi
        ldi
        ldi
        xor a
        ld (x_end),a
        ld hl,secbuf
        ld de,(x_size)
        ld a,X_WRITE
        jr start_xfer

t2_notready:
        ld a,ST_NOTREADY
        jr t2_end
t2_wprot:
        ld a,ST_WPROT
        jr t2_end
t2_rnf: ld a,ST_RNF
t2_end: ld (st_bits),a
        xor a
        ld (x_kind),a
        ld (drq),a
        ld a,#80
        ld (intrq),a
        ret

; status or #FF read while DRQ is pending: after LOST_POLLS of them the host
; is taken not to want the data. The command ends with Lost Data and INTRQ.
poll_count:
        ld hl,polls
        inc (hl)
        ld a,(hl)
        cp LOST_POLLS
        ret c
        ld (hl),0
        ld a,(x_kind)
        cp X_WTRACK
        jp z,wt_lost
        ld a,(x_end)
        or ST_LOSTDATA
        jp t2_end

; the host has taken the last byte of a transfer
x_done:
        xor a
        ld (drq),a
        ld a,(x_kind)
        cp X_RTRACK
        jp z,rt_next
        cp X_WRITE
        jr z,xd_write
        cp X_READ
        jr nz,xd_end
        ld a,(x_end)
        and ST_CRCERR           ; a CRC error ends a multi-sector read
        jr nz,xd_end
        ld a,(r_cmd)
        bit 4,a                 ; m: multiple sectors
        jr z,xd_end
        ld hl,r_sector
        inc (hl)
        call sec_find
        jr c,t2_rnf
        call sec_load
        jr c,t2_rnf
        ld hl,secbuf
        ld de,(x_size)
        ld a,X_READ
        jp start_xfer
xd_end: ld a,(x_end)
        jp t2_end

; the host has given the whole sector: write it to the image now
xd_write:
        ld hl,x_foff
        ld de,f_off
        ldi
        ldi
        ldi
        ld de,secbuf
        ld bc,(x_size)
        call file_write
        jr c,xd_fault
        ld a,(WORK+D_KIND)
        or a
        jp nz,td_written
        ld hl,(x_hdr)           ; flags: CRC good for this size, data mark from a0
        inc hl
        inc hl
        inc hl
        ld a,(hl)
        inc hl
        call new_flags
        cp (hl)
        jr z,xd_next
        ld (hl),a
        call hdr_store
        jr c,xd_fault
xd_next:
        ld a,(r_cmd)
        bit 4,a                 ; m: multiple sectors
        jr z,xd_end
        ld hl,r_sector
        inc (hl)
        call sec_find
        jp c,t2_rnf
        jp ws_sector
xd_fault:
        ld a,ST_WRFAULT
        jp t2_end

; A = N, r_cmd's bit 0 = deleted mark (Write Sector a0) -> A = FDI flags
new_flags:
        ld b,a
        ld a,(r_cmd)
        and 1
        rrca                    ; bit 7: deleted
        ld c,a
nf_flags:                       ; A = N, C = #80 for deleted, else 0
        ld a,b
        and 3
        ld b,a
        inc b
        ld a,#80
nf_bit: rlca                    ; -> 1 << N
        djnz nf_bit
        or c
        ret

; Find the sector with C = track register and R = sector register (and H = S
; if side compare is on) in the track cache. -> HL = its header, C if none.
sec_find:
        ld a,(tc_n)
        or a
        scf
        ret z
        ld b,a
        ld hl,tc_sec
sf_loop:
        ld a,(r_track)
        cp (hl)
        jr nz,sf_next
        inc hl
        inc hl
        ld a,(r_sector)
        cp (hl)
        dec hl
        dec hl
        jr nz,sf_next
        ld a,(r_cmd)
        bit 1,a                 ; C: compare side
        jr z,sf_found
        rrca
        rrca
        rrca
        and 1                   ; S
        inc hl
        cp (hl)
        dec hl
        jr nz,sf_next
sf_found:
        or a
        ret
sf_next:
        ld de,7
        add hl,de
        djnz sf_loop
        scf
        ret

; HL = sector header (C H R N flags offset): load its data into secbuf,
; set x_size and x_end. C on error.
sec_load:
        call sec_where
        call sec_data
        ret c
        ld a,(x_end)            ; a TD0 sector without data
        and ST_RNF
        ret z
        scf
        ret

; the data of the sector sec_where was last given -> secbuf. C on error
sec_data:
        ld a,(WORK+D_KIND)
        or a
        jp nz,td_data
sd_raw: ld de,secbuf
        ld bc,(x_size)
        jp file_read

; HL = sector header -> x_size, x_end (read status) and f_off (its data).
; TD0: also sw_cls (td0.asm)
sec_where:
        inc hl
        inc hl
        inc hl
        ld a,(hl)               ; N
        and 3
        ld b,a
        ld de,128
        jr z,sl_size
sl_shift:
        sla e
        rl d
        djnz sl_shift
sl_size:
        ld (x_size),de
        and 3
        ld b,a
        inc b
        inc hl
        ld a,(hl)               ; flags
        ld c,a
        xor a
        bit 7,c
        jr z,sl_crc
        ld a,ST_RECTYPE         ; deleted data mark
sl_crc: rr c                    ; bit N of the flags: data CRC good for this size
        djnz sl_crc
        jr c,sl_crc_ok
        or ST_CRCERR
sl_crc_ok:
        ld (x_end),a
        inc hl
        ld c,(hl)
        inc hl
        ld b,(hl)               ; BC = offset in the track's data
        ld a,(WORK+D_KIND)
        or a
        call nz,td_where        ; TD0: BC -> the data; no data: RNF
        ld hl,(tc_base)
        add hl,bc
        ld (f_off),hl
        ld a,(tc_base+2)
        adc a,0
        ld (f_off+2),a
        ret

; ---- Type III: Read Address, Read Track, Write Track (C = command)
cmd_type3:
        xor a
        ld (st_type1),a
        call drive_ready
        jp c,t2_notready
        ld a,(r_cmd)
        ld c,a
        bit 5,c
        jr z,t3_addr
        bit 4,c
        jr nz,t3_wtrack
        jp rt_start
t3_addr:
        call track_load
        jp c,t2_rnf
        ld a,(tc_n)
        or a
        jp z,t2_rnf
        ld b,a
        ld a,(ra_idx)
        cp b
        jr c,t3_idx
        xor a
t3_idx: call sec_hdr
        inc a
        ld (ra_idx),a
        ld a,(hl)
        ld (r_sector),a         ; Read Address puts C in the sector register
        call id_field
        xor a
        ld (x_end),a
        ld hl,rabuf
        ld de,6
        ld a,X_ADDR
        jp start_xfer

CRC_A1A1A1FE    EQU #B230       ; CRC-CCITT after the ID address mark
CRC_A1A1A1      EQU #CDB4       ; ... after the sync bytes of any mark

; ---- Write Track (format). The host's bytes are read as the WD1793 would
; write them: F5 = sync (A1), F7 = CRC, FE after sync = ID field (C H R N),
; FB / F8 after sync = data field of the last ID. Sector k of the stream
; goes in place of sector k of the image's track.
t3_wtrack:
        ld a,(WORK+D_WP)
        or a
        jp nz,t2_wprot
        call track_load
        ld a,ST_WRFAULT
        jp c,t2_end
        xor a
        ld (wt_state),a
        ld (wt_a1),a
        ld (wt_have),a
        ld (wt_k),a
        ld (wt_dirty),a
        ld (x_end),a
        ld a,(WORK+D_KIND)      ; TD0: never (its sectors can't be resized):
        ld (wt_fault),a         ; the track is taken, then Write Fault
        ld hl,0
        ld (wt_count),hl
        ld hl,secbuf
        ld de,0
        ld a,X_WTRACK
        jp start_xfer

wt_byte:                        ; C = byte from the host
        ld a,(wt_state)
        or a
        jr nz,wt_store
        ld a,c
        cp #F5
        jr nz,wt_mark
        ld (wt_a1),a
        jr wt_counted
wt_mark:
        ld hl,wt_a1             ; marks count only right after sync bytes
        ld a,(hl)
        ld (hl),0
        or a
        jr z,wt_counted
        ld a,c
        cp #FE
        jr nz,wt_dmark
        ld hl,wt_idb
        ld de,4
        ld a,1
        jr wt_field
wt_dmark:
        cp #FB
        jr z,wt_dstart
        cp #F8
        jr nz,wt_counted
wt_dstart:
        ld (wt_dam),a
        ld hl,wt_have
        ld a,(hl)
        ld (hl),0
        or a
        jr z,wt_counted         ; no ID field before it
        ld a,(wt_idb+3)
        call n_size
        ex de,hl
        ld hl,secbuf
        ld a,2
wt_field:                       ; HL = buffer, DE = length, A = state
        ld (wt_state),a
        ld (x_ptr),hl
        ld (x_left),de
        jr wt_counted
wt_store:
        ld hl,(x_ptr)
        ld (hl),c
        inc hl
        ld (x_ptr),hl
        ld hl,(x_left)
        dec hl
        ld (x_left),hl
        ld a,h
        or l
        call z,wt_fdone
wt_counted:
        ld hl,(wt_count)
        inc hl
        ld (wt_count),hl
        ld de,TRACK_LEN
        or a
        sbc hl,de
        ret c
        jp wt_finish

; a field is complete: an ID field waits for its data; a data field is written
wt_fdone:
        ld hl,wt_state
        ld a,(hl)
        ld (hl),0
        dec a
        jp nz,wt_commit
        inc a
        ld (wt_have),a
        ret

; wr_n copies of byte C into the track (FORMAT's fill loop): runs of gap
; bytes only move the count, runs inside a field fill it; sync bytes and marks
; go one at a time. Stops early if the track ends; wr_n = copies not taken.
wr_n:           DW 0

wt_run:
        ld a,(x_kind)
        cp X_WTRACK
        ret nz                  ; the track has ended
        ld a,(wt_state)
        or a
        jr nz,wr_field
        ld a,c
        cp #F5
        jr z,wr_one
        ld a,(wt_a1)
        or a
        jr nz,wr_one            ; a mark may follow the sync bytes
        call wr_take            ; gap bytes: DE = how many
        jr wr_count
wr_field:
        call wr_take
        ld hl,(x_left)          ; no further than the end of the field
        or a
        sbc hl,de
        jr nc,wr_fit
        ld de,(x_left)
wr_fit: ld hl,(x_ptr)
        push de
        push bc
        ld (hl),c               ; fill: first byte, then LDIR copies it on
        ld b,d
        ld c,e
        dec bc
        ld d,h
        ld e,l
        inc de
        ld a,b
        or c
        jr z,wr_one_byte
        ldir
wr_one_byte:
        pop bc
        pop de
        ld hl,(x_ptr)
        add hl,de
        ld (x_ptr),hl
        ld hl,(x_left)
        or a
        sbc hl,de
        ld (x_left),hl
        ld a,h
        or l
        jr nz,wr_count
        push bc
        push de
        call wt_fdone
        pop de
        pop bc
wr_count:                       ; DE bytes taken: count them, end the track if full
        call wt_adv
        jr wr_next
wr_one: push bc
        call wt_byte            ; one byte, counted
        pop bc
        ld de,1
wr_next:
        ld hl,(wr_n)
        or a
        sbc hl,de
        ld (wr_n),hl
        ld a,h
        or l
        jp nz,wt_run
        ret

wt_adv: push bc                 ; DE more bytes of the track; at its end, finish
        push de
        ld hl,(wt_count)
        add hl,de
        ld (wt_count),hl
        ld de,TRACK_LEN
        or a
        sbc hl,de
        call nc,wt_finish
        pop de
        pop bc
        ret

wr_take:                        ; -> DE = min(wr_n, bytes left in the track)
        ld hl,TRACK_LEN
        ld de,(wt_count)
        or a
        sbc hl,de
        ld de,(wr_n)
        push hl
        or a
        sbc hl,de
        pop hl
        ret nc
        ex de,hl
        ret

wt_lost:                        ; the host stopped giving bytes
        ld a,ST_LOSTDATA
        ld (x_end),a
wt_finish:                      ; at the index pulse: store the new IDs
        ld a,(wt_k)
        or a
        jr z,wf_none
        ld a,(wt_dirty)
        or a
        jr z,wf_count           ; the same IDs as before: nothing to store
        call hdr_store
        jr nc,wf_count
        ld a,1
        ld (wt_fault),a
wf_count:
        ld a,(wt_k)
wf_none:
        ld hl,tc_n
        cp (hl)
        jr z,wf_status
        ld a,1                  ; not the image's layout
        ld (wt_fault),a
wf_status:
        ld a,(wt_fault)
        or a
        ld a,(x_end)
        jp z,t2_end
        or ST_WRFAULT
        jp t2_end

; a data field is complete: put it and its ID in place of sector wt_k
wt_commit:
        ld a,(wt_fault)
        or a
        ret nz                  ; after a fault nothing more is written
        ld a,(wt_k)
        ld hl,tc_n
        cp (hl)
        jr nc,wc_fault          ; more sectors than the track has
        call sec_hdr
        inc a
        ld (wt_k),a
        inc hl
        inc hl
        inc hl
        ld a,(wt_idb+3)         ; the size must stay the same
        xor (hl)
        and 3
        jr nz,wc_fault
        dec hl
        dec hl
        dec hl
        ex de,hl
        ld hl,wt_idb
        ld b,4
wc_id:  ld c,(hl)               ; C H R N; DE -> flags
        call wc_put
        inc hl
        inc de
        djnz wc_id
        ld a,(wt_dam)
        cp #F8
        ld c,#80
        jr z,wc_del
        ld c,0
wc_del: ld a,(wt_idb+3)
        ld b,a
        call nf_flags
        ld c,a
        call wc_put
        ex de,hl
        inc hl
        ld c,(hl)
        inc hl
        ld b,(hl)               ; BC = offset in the track's data
        ld hl,(tc_base)
        add hl,bc
        ld (f_off),hl
        ld a,(tc_base+2)
        adc a,0
        ld (f_off+2),a
        ld a,(wt_idb+3)
        call n_size
        ld b,h
        ld c,l
        ld de,secbuf
        call file_write
        ret nc
wc_fault:
        ld a,1
        ld (wt_fault),a
        ret
wc_put: ld a,(de)               ; (DE) = C, noting a change
        cp c
        ret z
        ld a,c
        ld (de),a
        ld a,1
        ld (wt_dirty),a
        ret

; ---- Read Track: the track from index pulse to index pulse, made up from the
; image's sector list in the standard MFM layout:
;   gap 4a (80 x 4E), 12 x 00, index mark (C2 C2 C2 FC), gap 1 (50 x 4E);
;   per sector: 12 x 00, A1 A1 A1 FE C H R N CRC, gap 2 (22 x 4E), 12 x 00,
;   A1 A1 A1 FB (F8 if deleted), the data, its CRC, gap 3;
;   gap 4b (4E) up to TRACK_LEN.
; Sync bytes read as A1 / C2, as an emulated controller gives them. Both CRCs
; are real; a sector whose CRC is bad in the image gets a wrong data CRC.
; Gap 3 shares out what is left of TRACK_LEN. A track whose fields don't fit
; comes out longer, with no gap 3 or 4b. A missing track is gaps only.
; The track is a list of runs (rt_tab): bytes copied, or one byte repeated
; (x_step = 0). Each sector's data is read from the image as its fields start.
RT_PRE          EQU 80 + 12 + 4 + 50            ; up to the first sector
RT_SEC          EQU 12 + 10 + 22 + 12 + 4 + 2   ; a sector's fields, less data and gap 3

rt_ph:          DW 0            ; next entry of rt_tab
rt_k:           DB 0            ; next sector
rt_4e:          DB #4E
rt_00:          DB #00
rt_iam:         DB #C2,#C2,#C2,#FC
rt_id:          DB #A1,#A1,#A1,#FE
rabuf:          DS 6            ; C H R N and the ID CRC (also Read Address's result)
rt_dam:         DB #A1,#A1,#A1,#FB
rt_dcrc:        DS 2

rt_tab:                         ; length, bytes, step
        DW 80, rt_4e : DB 0     ; gap 4a
        DW 12, rt_00 : DB 0
        DW 4, rt_iam : DB 1     ; index mark
        DW 50, rt_4e : DB 0     ; gap 1
rt_sec: DW 12, rt_00 : DB 0     ; each sector
        DW 10, rt_id : DB 1     ; ID field
        DW 22, rt_4e : DB 0     ; gap 2
        DW 12, rt_00 : DB 0
        DW 4, rt_dam : DB 1     ; data mark
rt_dlen:
        DW 0, secbuf : DB 1     ; data
        DW 2, rt_dcrc : DB 1
rt_g3:  DW 0, rt_4e : DB 0      ; gap 3
rt_g4:  DW 0, rt_4e : DB 0      ; gap 4b
rt_end:

rt_start:
        call track_load         ; on a read error the track is empty (tc_n = 0)
        ld hl,0                 ; HL = bytes in the sectors' fields
        ld de,tc_sec+3
        ld a,(tc_n)
        or a
        jr z,rt_sumd
        ld b,a
rt_sum: push bc
        push hl
        ld a,(de)               ; N
        call n_size
        ld bc,RT_SEC
        add hl,bc
        pop bc
        add hl,bc
        ex de,hl
        ld bc,7
        add hl,bc
        ex de,hl
        pop bc
        djnz rt_sum
rt_sumd:
        ex de,hl
        ld hl,TRACK_LEN - RT_PRE
        or a
        sbc hl,de               ; HL = bytes left for gaps 3 and 4b
        jr nc,rt_fits
        ld hl,0
rt_fits:
        ld de,0
        ld a,(tc_n)
        or a
        jr z,rt_gaps
        call div8               ; HL = gap 3, A = the rest
        ex de,hl
        ld l,a
        ld h,0
rt_gaps:
        ld (rt_g3),de
        ld (rt_g4),hl
        xor a
        ld (rt_k),a
        ld (x_end),a
        ld hl,rt_tab
        ld (rt_ph),hl
        ; on into rt_next: start the first run

; a run has ended (x_done): start the next one, or end the command at the
; index pulse
rt_next:
        ld hl,(rt_ph)
        ld de,rt_sec
        or a
        sbc hl,de
        add hl,de
        jr nz,rn_entry
        ld a,(rt_k)             ; a sector starts here, if any are left
        ld hl,tc_n
        cp (hl)
        ld hl,rt_g4
        jr nc,rn_entry
        call rt_sector
        jp c,t2_rnf             ; read error
        ld hl,rt_sec
rn_entry:
        ld de,rt_end
        or a
        sbc hl,de
        add hl,de
        jr nz,rn_run
        xor a
        jp t2_end
rn_run: ld e,(hl)
        inc hl
        ld d,(hl)               ; DE = length
        inc hl
        ld c,(hl)
        inc hl
        ld b,(hl)               ; BC = bytes
        inc hl
        ld a,(hl)               ; step
        inc hl
        push af
        push de
        ld de,rt_g4             ; after gap 3: the next sector, or gap 4b
        or a
        sbc hl,de
        add hl,de
        jr nz,rn_ph
        ld hl,rt_sec
rn_ph:  ld (rt_ph),hl
        pop de
        ld h,b
        ld l,c
        ld a,d
        or e
        jr nz,rn_go
        pop af
        jr rt_next              ; an empty gap
rn_go:  ld a,X_RTRACK
        call start_xfer
        pop af
        ld (x_step),a
        ret

; sector rt_k: its ID field into rt_id, its data into secbuf, its data mark
; and data CRC. -> C on a read error.
rt_sector:
        call sec_hdr
        inc a
        ld (rt_k),a
        push hl
        call id_field
        pop hl
        call sec_where          ; x_size, f_off; x_end: deleted, CRC error
        ld a,(x_end)
        and ST_RECTYPE
        ld a,#FB
        jr z,rs_dam
        ld a,#F8
rs_dam: ld (rt_dam+3),a
        call sec_data           ; (a TD0 sector without data: zeros, bad CRC)
        ret c
        ld hl,CRC_A1A1A1
        ld a,(rt_dam+3)
        call crc_byte
        ld de,secbuf
        ld bc,(x_size)
        call crc_run
        ld a,(x_end)
        and ST_CRCERR
        jr z,rs_crc
        ld a,h                  ; bad in the image: make it so here
        cpl
        ld h,a
rs_crc: ld de,rt_dcrc
        call crc_put
        ld hl,(x_size)
        ld (rt_dlen),hl
        xor a                   ; Read Track checks no CRC; NC
        ld (x_end),a
        ret

; HL / A -> HL = quotient, A = remainder (A < 128)
div8:   ld c,a
        xor a
        ld b,16
dv_loop:
        add hl,hl
        rla
        cp c
        jr c,dv_next
        sub c
        inc l
dv_next:
        djnz dv_loop
        ret


n_size:                         ; A = N -> HL = 128 << N
        and 3
        ld hl,128
        ret z
        ld b,a
ns_loop:
        add hl,hl
        djnz ns_loop
        ret

; HL = CRC, A = next byte -> HL (CRC-CCITT, MSB first; changes B and C).
; Byte at a time: x = hi ^ byte, x ^= x >> 4,
; CRC = (CRC << 8) ^ (x << 12) ^ (x << 5) ^ x
crc_byte:
        xor h
        ld b,a
        rrca
        rrca
        rrca
        rrca
        and #0F
        xor b
        ld b,a                  ; x
        rlca
        rlca
        rlca
        rlca
        and #F0
        xor l
        ld h,a                  ; (CRC << 8) ^ (x << 12): high byte
        ld a,b
        rrca
        rrca
        rrca
        ld c,a
        and #1F
        xor h
        ld h,a                  ; ^ (x << 5): high byte
        ld a,c
        and #E0
        xor b
        ld l,a                  ; low byte: (x << 5) ^ x
        ret

; HL = CRC, DE -> BC bytes (BC > 0) -> HL, DE after them
crc_run:
        ld a,(de)
        inc de
        push bc
        call crc_byte
        pop bc
        dec bc
        ld a,b
        or c
        jr nz,crc_run
        ret

; HL = sector header -> rabuf = its C H R N and their CRC
id_field:
        ld de,rabuf
        push de
        ld bc,4
        ldir
        pop de
        ld hl,CRC_A1A1A1FE
        ld c,4                  ; B = 0 after LDIR
        call crc_run
crc_put:                        ; HL = CRC -> (DE), high byte first
        ld a,h
        ld (de),a
        inc de
        ld a,l
        ld (de),a
        ret

; A = index in the track cache -> HL = its sector header (A kept, DE changed)
sec_hdr:
        ld l,a
        ld h,0
        ld d,h
        ld e,l
        add hl,hl
        add hl,hl
        add hl,hl
        or a
        sbc hl,de
        ld de,tc_sec
        add hl,de
        ret

; ---------------------------------------------------------------- bulk transfers
; BETADISK moves sector data with two loops (IN A,(#FF) is RST #28 #8E there):
;   L: IN A,(#FF) : AND #C0 : JR Z,L : RET M : INI  : JR L     (#22D0, #2338)
;   L: IN A,(#FF) : AND #C0 : JR Z,L : RET M : OUTI : JR L     (#2265)
; fdiko.asm calls these at the IN. While DRQ is up and INTRQ is not, they
; move the bytes the loop would move, with the same effect on HL and B (and on
; memory: nothing is written below #4000, as with a real Beta 128; bytes OUTI
; would read from below #4000 are left to the host's OUTI). Then they
; return what the IN reads, and the host's AND / JR Z / RET M end the loop.
; Sector data and Read Address results go in one LDIR; anything else (Write
; Track) byte by byte through the model.
; HL = host address, B = host's B -> A = #FF value, HL and B advanced.
bk_b:           DB 0            ; the host's B while a bulk transfer runs

bulk_in:
        ld a,b
        ld (bk_b),a
bi_loop:
        call bk_ready
        jp nz,bk_status
        ld a,(x_kind)
        cp X_READ
        jr z,bi_fast
        cp X_ADDR
        jr z,bi_fast
        cp X_RTRACK
        jr nz,bi_byte
        ld a,(x_step)
        or a
        jr z,bi_run             ; Read Track: one byte repeated
bi_fast:
        call bk_span            ; BC = bytes left in this sector
        jr nc,bi_ram
        call bk_rom             ; all below #4000: nothing is stored there
        jr c,bi_byte            ; partly in ROM, partly in RAM: the slow way
        add hl,bc
        push hl
        ld hl,(x_ptr)
        add hl,bc
        ld (x_ptr),hl
        jr bi_moved
bi_ram: ex de,hl
        ld hl,(x_ptr)
        ldir
        ld (x_ptr),hl
        push de
bi_moved:
        dec hl
        ld a,(hl)
        ld (r_data),a
        pop hl
bi_counted:
        call bk_count
        push hl
        call x_done             ; may start the next sector of a multi-sector read
        pop hl
        jr bi_loop
bi_byte:
        push hl
        ld a,#7F
        call emu_read
        pop hl
        ld c,a
        ld a,h
        cp #40
        jr c,bi_rom
        ld (hl),c
bi_rom: inc hl
        ld a,(bk_b)
        dec a
        ld (bk_b),a
        jr bi_loop
bi_run: call bk_span            ; BC = bytes left in the run
        jr nc,bi_fill
        call bk_rom
        jr c,bi_byte
        add hl,bc               ; all below #4000: only counted
        jr bi_filled
bi_fill:
        ld de,(x_ptr)
        ld a,(de)
        ld (hl),a
        ld d,h
        ld e,l
        inc de
        dec bc
        ld a,b
        or c
        jr z,bi_one
        ldir
bi_one: ex de,hl
bi_filled:
        ld de,(x_ptr)
        ld a,(de)
        ld (r_data),a
        jr bi_counted

bulk_out:
        ld a,b
        ld (bk_b),a
bo_loop:
        call bk_ready
        jp nz,bk_status
        ld a,h
        cp #40                  ; below #4000 (bank 15 is mapped there now):
        jp c,bk_status          ; the host's own OUTI reads it, as before
        ld a,(x_kind)
        cp X_WRITE
        jp nz,bo_track          ; (wtbulk.asm)
        call bk_span
        jr c,bo_byte
        ld de,(x_ptr)
        ldir                    ; host memory -> sector buffer
        ld (x_ptr),de
        dec de
        ld a,(de)
        ld (r_data),a
        call bk_count
        push hl
        call x_done             ; writes the sector; may start the next one
        pop hl
        jr bo_loop
bo_byte:
        ld c,(hl)               ; OUTI: B--, OUT (C),(HL), HL++
        ld a,(bk_b)
        dec a
        ld (bk_b),a
        push hl
        ld a,#7F
        call emu_write
        pop hl
        inc hl
        jr bo_loop

; FORMAT writes its track with  L: IN A,(#FF) : AND #C0 : JR Z,L : RET M :
; OUT (C),D : DJNZ L : RET  (#2D86, #37AC). C = byte (the host's D), B = count (0 = 256)
; -> C flag: all written, B = 0. NC: stopped (INTRQ, or no DRQ), A = what IN
; A,(#FF) reads, B = count left.
bk_fill:        DB 0

bulk_fill:
        ld a,b
        ld (bk_b),a
        ld a,c
        ld (bk_fill),a
bf_loop:
        call bk_ready
        jr nz,bf_stop
        ld a,(x_kind)
        cp X_WTRACK
        jr z,bf_track
        ld a,(bk_fill)
        ld c,a
        ld a,#7F
        call emu_write
        ld hl,bk_b
        dec (hl)
        jr nz,bf_loop
        ld b,0
        scf
        ret
bf_stop:
        call bk_status
        or a
        ret
bf_track:                       ; Write Track: the whole run at once
        ld a,(bk_b)
        ld l,a
        ld h,0
        or a
        jr nz,bt_n
        inc h                   ; 0 = 256
bt_n:   ld (wr_n),hl
        ld a,(bk_fill)
        ld c,a
        ld (r_data),a
        xor a
        ld (polls),a
        call wt_run
        ld a,(wr_n)             ; the host's B: copies not taken (mod 256)
        ld (bk_b),a
        ld hl,(wr_n)
        ld a,h
        or l
        jr nz,bf_loop           ; the track ended first: INTRQ
        ld b,0
        scf
        ret

bk_status:                      ; -> A = what IN A,(#FF) reads now, B = host's B
        push hl
        ld a,#FF
        call emu_read
        pop hl
        ld c,a
        ld a,(bk_b)
        ld b,a
        ld a,c
        ret

bk_ready:                       ; Z if DRQ is up and INTRQ is not
        ld a,(intrq)
        or a
        jr nz,br_no
        ld a,(drq)
        or a
        jr z,br_no
        cp a
        ret
br_no:  or 1
        ret

; -> BC = bytes left in the transfer; C if they don't all fit in RAM from HL
bk_span:
        ld bc,(x_left)
        ld a,b
        or c
        scf
        ret z
        ld a,h
        cp #40
        ret c                   ; ROM area
        push hl
        dec hl
        add hl,bc               ; C if the last byte would be past #FFFF
        pop hl
        ret

; -> NC if the whole transfer (BC bytes) at HL lies below #4000
bk_rom:
        ld a,b
        or c
        scf
        ret z                   ; nothing to move: the byte path decides
        ld a,h
        cp #40
        ccf
        ret c                   ; starts in RAM (it wraps past #FFFF)
        push hl
        add hl,bc               ; from below #4000 with BC <= 1024: no wrap
        ld a,h
        cp #40
        jr c,br_in              ; ends below #4000
        jr nz,br_out
        ld a,l
        or a
        jr nz,br_out            ; HL + BC = #4000 exactly: last byte at #3FFF
br_in:  pop hl
        or a
        ret
br_out: pop hl
        scf
        ret

; the whole transfer has been moved: B -= its length (mod 256), as INI/OUTI do
bk_count:
        ld a,(x_left)
        ld c,a
        ld a,(bk_b)
        sub c
        ld (bk_b),a
        ld bc,0
        ld (x_left),bc
        xor a
        ld (polls),a
        ret

; ---------------------------------------------------------------- helpers
cyl_ptr:                        ; -> HL = head position of the selected drive
        ld a,(r_sys)
        and 3
        ld e,a
        ld d,0
        ld hl,head_cyl
        add hl,de
        ret

cur_cyl:                        ; -> A = head position of the selected drive
        push hl
        push de
        call cyl_ptr
        ld a,(hl)
        pop de
        pop hl
        ret

cur_side:                       ; -> A = selected side (0/1); bit 4 is inverted
        ld a,(r_sys)
        rrca
        rrca
        rrca
        rrca
        and 1
        xor 1
        ret
