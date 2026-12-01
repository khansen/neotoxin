.ifndef FLAGDEF_H
.define FLAGDEF_H

; Bit numbers in the saved StatusFlags array, not bit masks. Keep these
; numbers stable: existing saves and flagged map objects use them directly.
; Flag 0 means "no persistent flag" in OBJ_Flag; do not assign it an object.
; Unlisted bits have no current meaning. Assign new features unused bits,
; rather than reusing an ability or story flag for an unfinished boss.

SF_ZOMBIEINTROSEEN       EQU 1   ; first AcidZombie encounter's cutscene
SF_DOUBLEJUMP            EQU 2   ; enabled on area entry for alpha testing
SF_GOT1STMESSAGE         EQU 7   ; first save-point transmission
SF_BOSS0DEFEATED         EQU 8   ; suppress Boss 0's flagged map object

; The librarian currently checks 15, but items only set 16..23. Preserve
; this mismatch until the CD-ROM quest's intended item is decided (NT-011).
SF_CDROM_LEGACY          EQU 15  ; possession test only; no gameplay setter
SF_ITEMCOLLECTED_BASE    EQU 16  ; OR with item variant 0..7 to get flags 16..23
SF_CDROMDELIVERED        EQU 25  ; librarian's completed-delivery dialogue

.endif  ; !FLAGDEF_H
