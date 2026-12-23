;******************************************************************************
;*
;* Disk image plugins for Bob Fossil's BROWSE (esxDOS 0.8.9): the part
;* shared by the .FDI and .TD0 plugins (fdi.asm, td0.asm).
;*
;* Based on BROWSE's trd.asm: Copyright(c) 2020-21 Bob Fossil. All rights
;* reserved. FDI and TD0 changes: this project.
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
; Does what the TRD plugin does, for an image that the FDI support built by
; tools/patch_betadisk.py (VDISK.KO, BETADISK.SYS, FDI.KO, in /SYS) makes
; TR-DOS read:
;   - mounts the image on unit $60 (drive A);
;   - Caps Shift held: TR-DOS prompt (BROWSE's TRD.TAP);
;   - else: a disk with 'boot    B' is started by esxDOS's TR-DOS autoload;
;     otherwise the first BASIC file is run through /tmp/trd_auto.tap.
; The difference is the catalogue: in a TRD it is the first 2048 bytes of
; the file; here the format's own code finds sectors 1-8 of the first track.
;
; Not assembled alone: a format file sets PLUGIN_TEXT (the browser's
; description), includes this file, and then provides
;   _catalogue      the open image (_plugin_file_handle) -> _plugin_trd_buff;
;                   NC: read. C: A = PLUGIN_ERROR, BC = message
;   _err_mount, _err_autostart, _err_file, _err_file_read, _err_not_image
;                   its messages
;   _plugin_code_end  the end of the file, then the work space:
;   _img_got        8 bytes: sectors 1-8 found
;   _plugin_trd_buff  128 * 16 + 1 bytes: the catalogue, then a 0
; and its SAVEBIN.

	OPT --dirbol

DEVICE ZXSPECTRUM48

INCLUDE "plugin.asm"
INCLUDE "../esxdos.asm"

	org PLUGIN_ORG

	jr _plugin_start

_plugin_info:

	defb "BP"			; id
	defb 0				; spare
	defb 0				; spare
	defb 0				; flags
	defb 0				; flags2
	defb PLUGIN_TEXT, $0

_plugin_start:
					; hl - filename
	ld (_plugin_filename), hl

	ld a, $60
	rst ESXDOS_SYS_CALL
	defb $85			; eject the current image

	ld hl, (_plugin_filename)
	ld a, $60			; unit
	ld b, 0
	ld c, ESXDOS_CURRENT_DRIVE	; *
	rst ESXDOS_SYS_CALL
	defb ESXDOS_SYS_DISK_STATUS	; mount the image
	jr nc, _plugin_mounted

	ld bc, _err_mount
	ld a, PLUGIN_ERROR
	ret

_plugin_mounted:

	ld bc, $fefe
	in a, (c)
	and %00000001			; Caps Shift pressed?
	jr nz, _plugin_autostart	; no: autostart
					; yes: TR-DOS prompt
	ld b, ESXDOS_TAPEIN_CLOSE
	rst ESXDOS_SYS_CALL
	defb ESXDOS_SYS_M_TAPEIN

	ld a, ESXDOS_SYSTEM_DRIVE
	ld b, ESXDOS_TAPEIN_OPEN
	ld hl, _plugin_trd_tap
	rst ESXDOS_SYS_CALL
	defb ESXDOS_SYS_M_TAPEIN
	jr c, _plugin_tap_error

	xor a				; 0 = tape
	rst ESXDOS_SYS_CALL
	defb ESXDOS_SYS_AUTOLOAD

_plugin_tap_error:

	ld bc, _err_tap
	ld a, PLUGIN_ERROR
	ret

_plugin_autostart:

	call _plugin_autostart_first	; returns only for TR-DOS's own autostart
	cp PLUGIN_ERROR
	ret z

	ld a, $fd			; FD = TR-DOS
	rst ESXDOS_SYS_CALL
	defb ESXDOS_SYS_AUTOLOAD

	ld bc, _err_autostart
	ld a, PLUGIN_ERROR
	ret

; ---- the catalogue -> _plugin_trd_buff (2048 bytes, then a 0)
_plugin_autostart_first:

	ld hl, (_plugin_filename)
	ld a, ESXDOS_CURRENT_DRIVE
	ld b, ESXDOS_MODE_READ
	rst ESXDOS_SYS_CALL
	defb ESXDOS_SYS_F_OPEN
	jr nc, _img_opened

	ld bc, _err_file
	ld a, PLUGIN_ERROR
	ret

_img_opened:

	ld (_plugin_file_handle), a
	push ix
	call _cat_clear
	call _catalogue
	pop ix
	push af
	push bc
	ld a, (_plugin_file_handle)
	rst ESXDOS_SYS_CALL
	defb ESXDOS_SYS_F_CLOSE
	pop bc
	pop af
	ret c				; A = PLUGIN_ERROR, BC = message

	ld hl, _plugin_trd_buff
	ld bc, 8
	jp _plugin_autostart_find

; the catalogue buffer and the sectors found: none yet
_cat_clear:
	ld hl, _plugin_trd_buff		; sectors missing from the image read as 0
	ld de, _plugin_trd_buff + 1
	ld bc, 128 * 16
	ld (hl), 0
	ldir
	ld hl, _img_got
	ld b, 8
_cat_got_clr:
	ld (hl), 0
	inc hl
	djnz _cat_got_clr
	ret

; not an image of this format. -> C, A, BC set for the browser
_img_not:
	ld bc, _err_not_image
	ld a, PLUGIN_ERROR
	scf
	ret

; BC bytes to HL. -> C on error or a short read (A, BC set for the browser)
_img_read:
	push bc
	ld a, (_plugin_file_handle)
	rst ESXDOS_SYS_CALL
	defb ESXDOS_SYS_F_READ
	pop hl
	jr c, _img_read_err
	or a
	sbc hl, bc
	ret z				; NC
_img_read_err:
	ld bc, _err_file_read
	ld a, PLUGIN_ERROR
	scf
	ret

; ---- from here on as in trd.asm: find 'boot    B', or the first BASIC file

_plugin_autostart_find:

	ld a, (hl)
	and a
	jr z, _plugin_autostart_done	; if 0 we're done

	add hl, bc			; move 8 bytes to get to the extension

	cp 1				; is file deleted?
	jr z, _plugin_autostart_find_next

	ld a, (hl)
	cp $42				; is extension B?
	jr nz, _plugin_autostart_find_next

					; is file 'boot    B'?
	push hl
	sbc hl, bc			; go to start of filename

	ld b, 9				; compare 9 characters
	ld de, _trd_boot_bas

_plugin_autostart_boot_check:

	ld a, (de)
	cp (hl)
	jr nz, _plugin_autostart_boot_end
	inc de
	inc hl
	djnz _plugin_autostart_boot_check

_plugin_autostart_boot_end:

	pop hl
	ld a, b
	and a				; b = 0: the disk has 'boot    B',
	ret z				; so TR-DOS's own autostart

	ld b, 0				; restore bc

	push hl				; skip if we've already got a B file
	ld hl, (_plugin_autostart_filename)
	ld a, h
	or l
	pop hl
	jr nz, _plugin_autostart_find_next

_plugin_autostart_trim:

	xor a
	ld (hl), a			; overwrite with 0
	dec hl
	dec bc
	ld a, (hl)
	cp $20				; remove padding spaces from filename
	jr z, _plugin_autostart_trim

	sbc hl, bc
	ld (_plugin_autostart_filename), hl

	ld c, 8
	add hl, bc

_plugin_autostart_find_next:

	add hl, bc			; move another 8 bytes to next entry
	jr _plugin_autostart_find

_plugin_autostart_done:

	ld hl, (_plugin_autostart_filename)
	ld a, h
	or l
	ret z				; normal autostart if nothing found

	ld a, ESXDOS_SYSTEM_DRIVE	; $
	ld hl, _tmp_path
	ld b, ESXDOS_MODE_WRITE|ESXDOS_MODE_OPEN_CREATE
	rst ESXDOS_SYS_CALL
	defb ESXDOS_SYS_F_OPEN
	jr nc, _plugin_tmp_created

	ld a, PLUGIN_ERROR
	ld bc, _err_tap_create
	ret

_plugin_tmp_created:

	ld (_plugin_file_handle), a

	ld hl, _trd_header_start
	ld b, _trd_parity1 - _trd_header_start
	call _checksum
	ld (_trd_parity1), a

	ld hl, (_plugin_autostart_filename)
	ld de, _trd_filename
	ld b, 8				; AAAAAAAA is 8 characters

_plugin_copy:

	ld a, (hl)
	and a
	jr z, _plugin_copy_zero
	ld (de), a
	inc hl
	inc de
	dec b
	jr _plugin_copy

_plugin_copy_zero:

	ld a, b				; do we need to pad the filename
	and a
	jr z, _plugin_copy_done

	ld a, 0x22			; add closing "
	ld (de), a
	inc de

	ld a, 0x20			; ' '

_plugin_copy_pad:

	ld (de), a			; pad filename with spaces
	inc de
	djnz _plugin_copy_pad

_plugin_copy_done:

	ld hl, _trd_basic_start
	ld b, _trd_parity2 - _trd_basic_start
	call _checksum
	ld (_trd_parity2), a

	ld a, (_plugin_file_handle)
	ld hl, _trd_tap_data
	ld bc, _trd_tap_end - _trd_tap_data
	rst ESXDOS_SYS_CALL		; write tap to "/tmp/trd_auto.tap"
	defb ESXDOS_SYS_F_WRITE
	jr nc, _plugin_ok

	ld bc, _err_io
	jr _plugin_auto_error

_plugin_ok:

	ld a, (_plugin_file_handle)
	rst ESXDOS_SYS_CALL
	defb ESXDOS_SYS_F_CLOSE

	ld a, ESXDOS_SYSTEM_DRIVE	; open the .tap file we just created
	ld hl, _tmp_path
	ld b, ESXDOS_TAPEIN_OPEN
	rst ESXDOS_SYS_CALL
	defb ESXDOS_SYS_M_TAPEIN
	jr nc, _plugin_auto_tap

	ld bc, _err_tap_auto
	ld a, PLUGIN_ERROR
	ret

_plugin_auto_tap:

	xor a				; 0 = tape
	rst ESXDOS_SYS_CALL
	defb ESXDOS_SYS_AUTOLOAD	; auto load the tap

	ld a, PLUGIN_ERROR
	ld bc, _err_tap_autostart
	ret

_plugin_auto_error:

	push bc
	ld a, (_plugin_file_handle)
	rst ESXDOS_SYS_CALL
	defb ESXDOS_SYS_F_CLOSE
	pop bc
	ld a, PLUGIN_ERROR
	ret

	; hl is start address, b is length -> parity byte in a
_checksum:

	xor a

_checksum_loop:

	ld c, (hl)
	xor c
	inc hl
	djnz _checksum_loop
	ret


_plugin_filename:		defw 0
_plugin_autostart_filename:	defw 0
_plugin_file_handle:		defb 0

; /TMP/TRD_AUTO.TAP: 10 RANDOMIZE USR VAL "15619": REM : RUN "name"

_trd_tap_data:

	defw $0013			; header length 17 bytes + flag + checksum
	defb $0				; flag byte (0 for headers, ff for data blocks)

_trd_header_start:

	defb $0				; filetype (Basic) 0
	defb "TRD AUTO  "		; 'Program: '
	defw $001d			; length
	defw $000a			; autostart line
	defw $001d			; variable area

_trd_parity1:

	defb $67			; parity *

	defw $001f			; block_length

_trd_basic_start:

	defb $ff			; Data...
	defw $0a00			; BASIC line number
	defw $0019			; BASIC line length

	defb $f9, $c0, $b0, $22		; RANDOMIZE USR VAL "
	defb "15619", $22, $3a, $ea, $3a, $f7, $22	; 15619": REM : RUN "

_trd_filename:

	defb "AAAAAAAA", $22, $0d	; AAAAAAAA"

_trd_parity2:

	defb $0				; parity *

_trd_tap_end:

_tmp_path:		defb "/tmp/trd_auto.tap", $0
_plugin_trd_tap:	defb "/BIN/BPLUGINS/TRD.TAP", $0
_trd_boot_bas:		defb "boot    B", $0
_err_tap:		defb "Failed to open TRD.TAP!", $0
_err_tap_auto:		defb "Failed to open TRD_AUTO.TAP!", $0
_err_tap_autostart:	defb "Failed to autostart TRD_AUTO.TAP!", $0
_err_tap_create:	defb "Couldn't write /TMP/TRD_AUTO.TAP!", $0
_err_io:		defb "IO error!", $0

; ---- the format's code follows
