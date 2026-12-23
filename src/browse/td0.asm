;******************************************************************************
;*
;* .TD0 plugin for Bob Fossil's BROWSE (esxDOS 0.8.9).
;*
;* Based on BROWSE's trd.asm: Copyright(c) 2020-21 Bob Fossil. All rights
;* reserved. TD0 changes: this project.
;*
;* This program is free software; you can redistribute it and/or modify it
;* under the terms of version 2 of the GNU General Public License as
;* published by the Free Software Foundation.
;*
;* This program is distributed in the hope that it will be useful, but WITHOUT
;* ANY WARRANTY; without even the implied warranty of MERCHANTABILITY or
;* FITNESS FOR A PARTICULAR PURPOSE. See the GNU General Public License for
;* more details.
;*
;******************************************************************************
;
; The plugin itself is disk.asm; this is the catalogue of a plain Teledisk
; image ("TD"; "td", advanced compression, is refused): sectors 1-8 of the
; first track, decoded where they are packed.
;
; Assemble with sjasmplus -I <BROWSE>/plugins/src (plugin.asm, ../esxdos.asm).

	DEFINE PLUGIN_TEXT ".TD0 file plugin"

	INCLUDE "disk.asm"

TD0_HDR_LEN	equ 12			; "TD", ..., stepping (7), ..., sides, CRC
TD0_RAW_MAX	equ 512			; a catalogue sector's encoded data, at most

; The first track: its header (sectors, cylinder, head, CRC), then per
; sector C H R N flags CRC and, if it has data (flags $30 clear), its
; length (2, with the encoding byte), encoding and data.
; -> NC: catalogue read. C: A = PLUGIN_ERROR, BC = message
_catalogue:

	ld hl, _td0_hdr			; header
	ld bc, TD0_HDR_LEN
	call _img_read
	ret c
	ld hl, (_td0_hdr)
	ld de, $4454			; "TD" ("td": advanced compression)
	or a
	sbc hl, de
	jp nz, _img_not
	ld a, (_td0_hdr + 7)
	rla
	jr nc, _td0_track		; no comment block
	ld hl, _td0_hdr			; CRC, length, date
	ld bc, 10
	call _img_read
	ret c
	ld de, (_td0_hdr + 2)
	call _td0_skip
	ret c
_td0_track:
	ld hl, _td0_trk
	ld bc, 4
	call _img_read
	ret c
	ld a, (_td0_trk)
	inc a
	ret z				; no tracks: an empty catalogue
	dec a
	ret z				; no sectors
	ld b, a
_td0_sec_loop:
	push bc
	ld hl, _td0_sec			; C H R N flags CRC
	ld bc, 6
	call _img_read
	jr c, _td0_fail
	ld a, (_td0_sec + 4)
	and $30
	jr nz, _td0_next		; no data
	ld hl, _td0_sec + 6		; length, encoding
	ld bc, 3
	call _img_read
	jr c, _td0_fail
	ld de, (_td0_sec + 6)
	dec de				; DE = encoded bytes
	ld a, (_td0_sec + 4)
	and $40
	jr nz, _td0_pass		; no ID
	ld a, (_td0_sec + 3)
	cp 1
	jr nz, _td0_pass		; not 256 bytes
	ld a, (_td0_sec + 2)		; R
	dec a
	cp 8
	jr nc, _td0_pass		; not 1-8
	ld c, a
	ld b, 0
	ld hl, _img_got			; the first sector with that number
	add hl, bc
	ld a, (hl)
	or a
	jr nz, _td0_pass
	ld (hl), 1
	ld h, c				; HL = buffer + R-1 sectors
	ld l, b
	ld bc, _plugin_trd_buff
	add hl, bc
	call _td0_data
	jr c, _td0_fail
	jr _td0_next
_td0_pass:
	call _td0_skip
	jr c, _td0_fail
_td0_next:
	pop bc
	djnz _td0_sec_loop
	or a
	ret

_td0_fail:				; A, BC: the error for the browser
	pop hl
	scf
	ret

; DE bytes on in the file. -> C on error (A, BC set for the browser)
_td0_skip:
	ld bc, 0
	ld a, (_plugin_file_handle)
	ld l, ESXDOS_SEEK_FWD
	rst ESXDOS_SYS_CALL
	defb ESXDOS_SYS_F_SEEK
	ret nc
	ld bc, _err_file_read
	ld a, PLUGIN_ERROR
	ret

; DE encoded bytes from the file -> the 256-byte sector at HL. -> C on error
_td0_data:

	ld (_td0_dst), hl
	ld bc, 256
	add hl, bc
	ld (_td0_end), hl
	ld hl, TD0_RAW_MAX
	or a
	sbc hl, de
	jr c, _td0_too_big
	ld b, d
	ld c, e
	ld (_td0_left), bc
	ld hl, _td0_raw
	call _img_read
	ret c
	ld hl, _td0_raw
	call _td0_decode
	or a
	ret
_td0_too_big:
	ld bc, _err_file_read
	ld a, PLUGIN_ERROR
	scf
	ret

; HL = the encoded data (_td0_left bytes) -> the sector (_td0_dst up to
; _td0_end; what the data does not fill stays 0)
_td0_decode:

	ld a, (_td0_sec + 8)		; encoding
	or a
	jr z, _td0_e0
	dec a
	jr z, _td0_e1
	dec a
	ret nz				; unknown: zeros
_td0_e2:				; blocks: 0, n, n bytes / k, n, 2k bytes n times
	ld bc, 2
	call _td0_need
	ret c
	ld a, (hl)			; k
	inc hl
	ld c, (hl)			; n
	inc hl
	or a
	jr nz, _td0_e2_rep
	ld b, a				; BC = n
	call _td0_need
	ret c
	call _td0_copy
	jr _td0_e2
_td0_e2_rep:
	ld e, a
	ld d, 0
	ld a, c
	ld (_td0_n), a
	ex de, hl
	add hl, hl
	ld b, h
	ld c, l				; BC = 2k
	ex de, hl
	call _td0_need
	ret c
_td0_e2_copy:
	ld a, (_td0_n)
	or a
	jr z, _td0_e2_done
	dec a
	ld (_td0_n), a
	push hl
	push bc
	call _td0_copy
	pop bc
	pop hl
	jr _td0_e2_copy
_td0_e2_done:
	add hl, bc			; past the pattern
	jr _td0_e2

_td0_e1:				; blocks: count (2), 2-byte pattern
	ld bc, 4
	call _td0_need
	ret c
	ld c, (hl)
	inc hl
	ld b, (hl)
	inc hl
_td0_e1_rep:
	ld a, b
	or c
	jr z, _td0_e1_next
	push bc
	push hl
	ld bc, 2
	call _td0_copy
	pop hl
	pop bc
	dec bc
	jr _td0_e1_rep
_td0_e1_next:
	inc hl
	inc hl
	jr _td0_e1

_td0_e0:				; raw
	ld bc, (_td0_left)
				; on into _td0_copy

; BC bytes from HL (which advances) into the sector, as far as it goes
_td0_copy:
	ld a, b
	or c
	ret z
	ld a, (hl)
	inc hl
	push hl
	ld hl, (_td0_dst)
	ld de, (_td0_end)
	or a
	sbc hl, de
	jr nc, _td0_copy_full
	add hl, de
	ld (hl), a
	inc hl
	ld (_td0_dst), hl
_td0_copy_full:
	pop hl
	dec bc
	jr _td0_copy

; -> C if fewer than BC encoded bytes are left; else they are taken
_td0_need:
	push hl
	ld hl, (_td0_left)
	or a
	sbc hl, bc
	jr c, _td0_need_end
	ld (_td0_left), hl
_td0_need_end:
	pop hl
	ret

_err_mount:		defb "Failed to mount .TD0 file!", $0
_err_autostart:		defb "Failed to start .TD0 file!", $0
_err_file:		defb "Failed to open TD0!", $0
_err_file_read:		defb "Failed to read from .TD0!", $0
_err_not_image:		defb "Not a plain TD0 image!", $0

_plugin_code_end:

; ---- work space (not in the file)
_td0_hdr:		defs TD0_HDR_LEN	; also the comment block's first 10
_td0_trk:		defs 4			; sectors, cylinder, head, CRC
_td0_sec:		defs 9			; C H R N flags CRC, length (2), encoding
_td0_dst:		defw 0			; next byte of the sector
_td0_end:		defw 0			; its end
_td0_left:		defw 0			; encoded bytes not decoded yet
_td0_n:			defb 0
_td0_raw:		defs TD0_RAW_MAX	; a sector's encoded data
_img_got:		defs 8			; sectors 1-8 found
_plugin_trd_buff:	defs 128 * 16 + 1	; the catalogue, then a 0

	ASSERT $ <= PLUGIN_ORG + 8192

	SAVEBIN "TD0", PLUGIN_ORG, _plugin_code_end - PLUGIN_ORG
