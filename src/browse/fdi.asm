;******************************************************************************
;*
;* .FDI plugin for Bob Fossil's BROWSE (esxDOS 0.8.9).
;*
;* Based on BROWSE's trd.asm: Copyright(c) 2020-21 Bob Fossil. All rights
;* reserved. FDI changes: this project.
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
; The plugin itself is disk.asm; this is the FDI catalogue: sectors 1-8 of
; the first track (cylinder 0, side 0), found through the image's sector
; list.
;
; Assemble with sjasmplus -I <BROWSE>/plugins/src (plugin.asm, ../esxdos.asm).

	DEFINE PLUGIN_TEXT ".FDI file plugin"

	INCLUDE "disk.asm"

FDI_HDR_LEN	equ 14			; "FDI", wp, cyls, heads, text, data, extra
FDI_MAX_SECS	equ 255

; -> NC: catalogue read. C: A = PLUGIN_ERROR, BC = message
_catalogue:

	ld hl, _fdi_hdr			; header
	ld bc, FDI_HDR_LEN
	call _img_read
	ret c
	ld hl, _fdi_hdr
	ld de, _fdi_magic
	ld b, 3
_fdi_magic_cmp:
	ld a, (de)
	cp (hl)
	jp nz, _img_not
	inc hl
	inc de
	djnz _fdi_magic_cmp

	ld hl, (_fdi_hdr + 12)		; track headers after the extra bytes
	ld de, FDI_HDR_LEN
	add hl, de
	ex de, hl
	ld bc, 0
	call _fdi_seek
	ret c
	ld hl, _fdi_trk			; first track: offset (4), 2 spare, count
	ld bc, 7
	call _img_read
	ret c
	ld a, (_fdi_trk + 6)
	or a
	ret z				; no sectors: an empty catalogue
	ld l, a
	ld h, 0
	ld d, h
	ld e, l
	add hl, hl
	add hl, hl
	add hl, hl
	sbc hl, de			; * 7 (C is clear)
	ld b, h
	ld c, l
	ld hl, _fdi_secs		; C H R N flags offset(2) each
	call _img_read
	ret c

	ld a, (_fdi_trk + 6)
	ld b, a
	ld ix, _fdi_secs
_fdi_sec_loop:
	push bc
	ld a, (ix + 2)			; R
	dec a
	cp 8
	jr nc, _fdi_sec_next		; not 1-8
	ld c, a
	ld a, (ix + 3)
	and 3
	cp 1
	jr nz, _fdi_sec_next		; not 256 bytes
	ld a, c
	ld hl, _img_got			; the first sector with that number
	ld e, a
	ld d, 0
	add hl, de
	ld a, (hl)
	or a
	jr nz, _fdi_sec_next
	ld (hl), 1
	push bc
	ld hl, (_fdi_trk)		; data + track offset + sector offset
	ld de, (_fdi_hdr + 10)
	add hl, de
	ex de, hl
	ld hl, (_fdi_trk + 2)
	ld bc, 0
	adc hl, bc
	push hl
	ld l, (ix + 5)
	ld h, (ix + 6)
	add hl, de
	ex de, hl
	pop hl
	adc hl, bc
	ld b, h
	ld c, l				; BCDE = file offset
	call _fdi_seek
	pop hl				; L = R-1
	jr c, _fdi_sec_fail
	ld h, l				; HL = buffer + R-1 sectors
	ld l, 0
	ld de, _plugin_trd_buff
	add hl, de
	ld bc, 256
	call _img_read
	jr c, _fdi_sec_fail
_fdi_sec_next:
	ld de, 7
	add ix, de
	pop bc
	djnz _fdi_sec_loop
	or a
	ret

_fdi_sec_fail:				; A, BC: the error for the browser
	pop hl
	scf
	ret

; to file offset BCDE. -> C on error
_fdi_seek:
	ld a, (_plugin_file_handle)
	ld l, ESXDOS_SEEK_SET
	rst ESXDOS_SYS_CALL
	defb ESXDOS_SYS_F_SEEK
	ret nc
	ld bc, _err_file_read
	ld a, PLUGIN_ERROR
	ret

_fdi_magic:		defb "FDI"

_err_mount:		defb "Failed to mount .FDI file!", $0
_err_autostart:		defb "Failed to start .FDI file!", $0
_err_file:		defb "Failed to open FDI!", $0
_err_file_read:		defb "Failed to read from .FDI!", $0
_err_not_image:		defb "Not an FDI image!", $0

_plugin_code_end:

; ---- work space (not in the file)
_fdi_hdr:		defs FDI_HDR_LEN
_fdi_trk:		defs 7
_fdi_secs:		defs FDI_MAX_SECS * 7
_img_got:		defs 8			; sectors 1-8 found
_plugin_trd_buff:	defs 128 * 16 + 1	; the catalogue, then a 0

	ASSERT $ <= PLUGIN_ORG + 8192

	SAVEBIN "FDI", PLUGIN_ORG, _plugin_code_end - PLUGIN_ORG
