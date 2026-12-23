; Patch for BROWSE's _DSK plugin (Caps Shift + U: attach a disk image to a
; unit), applied by tools/patch_betadisk.py --browse to your own copy.
;
; _DSK accepts ".TRD", and ".SCL" after checking the esxDOS version. Its SCL
; test (#8070-#8079) becomes JP dsk_ext, added at the end of the file
; (#8908): ".SCL" as before, then ".FDI" and ".TD0", attached like a TRD
; (the vdisk mount gives them to FDI.KO). Anything else: _DSK's own error.

        DEVICE NOSLOT64K

DSK_END         EQU #8908       ; _DSK's file ends here
DSK_CMP         EQU #814F       ; B bytes (DE) = (HL)? -> Z
DSK_SCL_OK      EQU #807F       ; ".SCL": the esxDOS version check
DSK_ATTACH      EQU #808B       ; ".TRD": ask for the unit and mount
DSK_FAIL        EQU #808F       ; A = error, BC = message: back to BROWSE
DSK_ERR_TYPE    EQU #8850       ; "File is not a supported disk image!"
DSK_DOT_SCL     EQU #88B2

        ORG #8070
        jp dsk_ext
        DS 7, 0                 ; (never reached)

        ORG DSK_END
dsk_ext:
        push hl                 ; HL = the '.' in the file name
        ld de,DSK_DOT_SCL
        ld b,4
        call DSK_CMP
        pop hl
        jp z,DSK_SCL_OK
        push hl
        ld de,dot_fdi
        ld b,4
        call DSK_CMP
        pop hl
        jp z,DSK_ATTACH
        ld de,dot_td0
        ld b,4
        call DSK_CMP
        jp z,DSK_ATTACH
        ld bc,DSK_ERR_TYPE
        jp DSK_FAIL
dot_fdi:
        DB ".FDI", 0
dot_td0:
        DB ".TD0", 0
dsk_end:

        SAVEBIN "dsk_jp.bin", #8070, 10
        SAVEBIN "dsk_ext.bin", DSK_END, dsk_end - DSK_END
