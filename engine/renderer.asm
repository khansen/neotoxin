.include "game.h"
.include "engine/hsge.h"
.include "engine/obj.h"
.include "engine/gbObj.h"
.include "engine/attribtable.h"
.include "game/flags.h"
.include "engine/nametable.h"
.include "common/ppu.h"
.include "engine/renderer.h"
.include "engine/scroller.h"
.include "engine/warp.h"

.dataseg zeropage

ObjMapOfs       .byte
HSGE            .hsge_state

.codeseg

.public ObjMapOfs
.public HSGE
.public HSGE_DeleteFarObjects
.public ExecObjConstr
.public LoadObject
.public HSGE_RenderScreen
.public HSGE_LoadObjects
.public HSGE_CheckScreenWrite

; HSGE_CheckScreenWrite
; =====================

.proc HSGE_CheckScreenWrite
    lda     HSGE_QueueSize
    beq     @@HSGE_NoScrollWrite
    lda     HSGE_ScrollQueue    ; get top item
    sta     HSGE_QueueItem
    ; dequeue
    lda     HSGE_ScrollQueue+1
    sta     HSGE_ScrollQueue
    lda     HSGE_ScrollQueue+2
    sta     HSGE_ScrollQueue+1
    lda     #0
    sta     HSGE_ScrollQueue+2
    dec     HSGE_QueueSize
    ; process request
    lda     HSGE_QueueItem
    lsr
    bcc     +
    jmp     @@HSGE_WriteScreenRight
  + lsr
    bcc     +
    jmp     HSGE_WriteScreenLeft
  + lsr
    bcc     +
    jmp     HSGE_WriteScreenDown
  + jmp     HSGE_WriteScreenUp
    @@HSGE_NoScrollWrite:
    rts

; WriteScreenRight
; ================

    @@HSGE_WriteScreenRight:
    ldy     HSGE_MapOfs
    iny
    sty     Temp4
    tya
    jsr     HSGE_SetRoomPtr
    jsr     HSGE_CalcRoomOfs
    jsr     HSGE_WriteNameTableCol
    lda     HSGE_QueueItem
    and     #%00010000  ; update attribute table as well?
    beq     +
    lda     Temp4
    jsr     HSGE_SetRoomPtr
    jsr     HSGE_WriteAttribTableCol
  + inc     HSGE_RoomCol
    lda     HSGE_RoomCol
    and     #31     ; check for wrap
    sta     HSGE_RoomCol
    bne     +
    inc     HSGE_MapOfs
  + rts
.endp

;;;;;;;;;;;;;;;;;; TEMP
; WriteScreenRightX
; =================

.proc HSGE_WriteScreenRightX
    ldy     HSGE_MapOfs
    iny
    sty     Temp4
    tya
    jsr     HSGE_SetRoomPtr
    jsr     HSGE_CalcRoomOfs
    jsr     HSGE_WriteNameTableCol
    lda     HSGE_QueueItem
    and     #%00010000  ; update attribute table as well?
    beq     +
    lda     Temp4
    jsr     HSGE_SetRoomPtr
    jsr     HSGE_WriteAttribTableCol
  + inc     HSGE_RoomCol
    lda     HSGE_RoomCol
    and     #31     ; check for wrap
    sta     HSGE_RoomCol
    bne     +
    ; horizontal room wrap
    inc     HSGE_MapOfs
  + rts
;;;;;;;;;;;;;;;;;; TEMP

; HSGE_WriteScreenLeft
; ====================

    HSGE_WriteScreenLeft:
    dec     HSGE_RoomCol
    lda     HSGE_RoomCol
    and     #31
    sta     HSGE_RoomCol
    eor     #31     ; check for wrap
    bne     +
    ; horizontal room wrap
    dec     HSGE_MapOfs
  + lda     HSGE_MapOfs
    sta     Temp4
    jsr     HSGE_SetRoomPtr
    jsr     HSGE_CalcRoomOfs
    jsr     HSGE_WriteNameTableCol
    lda     HSGE_QueueItem
    and     #%00100000  ; update attribute table as well?
    beq     +
    lda     Temp4
    jsr     HSGE_SetRoomPtr
    jsr     HSGE_WriteAttribTableCol
  + rts

; WriteScreenDown
; ===============

    HSGE_WriteScreenDown:
    ldy     HSGE_MapOfs
    lda     HSGE_RoomRow
    cmp     #2
    bcc     +
    tya
    clc
    adc     MapWidth
    tay
  + sty     Temp4
    tya
    jsr     HSGE_SetRoomPtr
    lda     HSGE_RoomCol
    lsr
    lsr
    sta     Temp
    lda     HSGE_RoomRow
    clc
    adc     #30
    cmp     #32
    bcc     +
    sbc     #32
  + sta     HSGE_TempRow
    and     #$FC
    asl
    ora     Temp
    sta     HSGE_RoomOfs
    lda     HSGE_ScreenTable
    eor     #1
    tay
    jsr     HSGE_WriteNameTableRow
    lda     HSGE_QueueItem
    and     #%01000000  ; update attribute table as well?
    beq     +
    lda     Temp4
    jsr     HSGE_SetRoomPtr
    lda     HSGE_ScreenTable
    eor     #1
    tay
    jsr     HSGE_WriteAttribTableRow
  + inc     HSGE_RoomRow
    lda     HSGE_RoomRow
    and     #31
    sta     HSGE_RoomRow
    bne     +
    ; vertical room wrap
    lda     HSGE_MapOfs
    clc
    adc     MapWidth
    sta     HSGE_MapOfs
  + inc     HSGE_ScreenRow
    lda     HSGE_ScreenRow
    cmp     #30
    bne     +
    lda     #0
    sta     HSGE_ScreenRow
    lda     HSGE_ScreenTable
    eor     #1
    sta     HSGE_ScreenTable
  + rts

; WriteScreenUp
; =============

    HSGE_WriteScreenUp:
    dec     HSGE_RoomRow
    ; check for wrap
    lda     HSGE_RoomRow
    and     #31
    sta     HSGE_RoomRow
    eor     #31
    bne     +
    ; vertical room wrap
    lda     HSGE_MapOfs
    sec
    sbc     MapWidth
    sta     HSGE_MapOfs
  + lda     HSGE_MapOfs
    sta     Temp4
    jsr     HSGE_SetRoomPtr
    jsr     HSGE_CalcRoomOfs
    dec     HSGE_ScreenRow
    lda     HSGE_ScreenRow
    cmp     #255
    bne     +
    ; vertical screen wrap
    lda     #29
    sta     HSGE_ScreenRow
    lda     HSGE_ScreenTable
    eor     #1
    sta     HSGE_ScreenTable
  + lda     HSGE_RoomRow
    sta     HSGE_TempRow
    ldy     HSGE_ScreenTable
    jsr     HSGE_WriteNameTableRow
    lda     HSGE_QueueItem
    and     #%10000000  ; update attribute table as well?
    beq     +
    lda     Temp4
    jsr     HSGE_SetRoomPtr
    ldy     HSGE_ScreenTable
    jsr     HSGE_WriteAttribTableRow
  + rts
.endp

; HSGE_RenderScreen
; =================

.proc HSGE_RenderScreen
    lda     #32
  - pha
    ldy     #%00000001
    lda     HSGE_RoomCol
    lsr
    bcc     +
    ldy     #%00010001
  + sty     HSGE_QueueItem
    jsr     HSGE_WriteScreenRightX
    jsr     CheckPPUWrite
    pla
    sec
    sbc     #1
    bne     -
 -- rts
.endp

;-----------------------------------------------------------------------------

; HSGE_DeleteFarObjects
; =====================
; Deletes objects that are too far away from the current world view.
; In: A = map pos X
;     Y = map pos Y

.proc HSGE_DeleteFarObjects
    cmp     MapWidth
    bcs     --
    cpy     MapHeight
    bcs     --
    sta     ObjPageX
    sty     ObjPageY
    ldx     #MAX_OBJECTS-1
  - ldy     OBJ_Type,x
    bmi     +
    lda     ObjPageX
    cmp     OBJ_WorldXHi,x
    bne     +
    lda     ObjPageY
    cmp     OBJ_WorldYHi,x
    bne     +
    jsr     RemoveObject
  + dex
    bne     -
  - rts
.endp

; HSGE_LoadObjects
; ================
; A = Map pos X
; Y = Map pos Y

.proc HSGE_LoadObjects
    cmp     MapWidth
    bcs     -
    cpy     MapHeight
    bcs     -
    sta     ObjPageX
    sty     ObjPageY
    jsr     OBJ_CalcMapOfs
    sta     ObjMapOfs
    asl
    tay
    lda     [pMap],y
    sta     HSGE_pObject
    iny
    lda     [pMap],y
    sta     HSGE_pObject+1
    ldy     #64                 ; object data begins after room data
    sty     Index
    @@HSGE_LoadOneObj:
    ldy     Index
    lda     [HSGE_pObject],y
    bmi     @@HSGE_ObjSpecial
    sta     Temp2
    lda     #0
    sta     Temp3           ; no persistent flag on an ordinary object
@@HSGE_Allocate:
    lda     ObjCount
    cmp     #21             ; reserve three slots for dynamic objects
    bcs     @@HSGE_ObjectOverflow
    jsr     FindObjSlot
    bcs     @@HSGE_ObjectOverflow
@@HSGE_FoundNewSlot:
    lda     Temp3
    sta     OBJ_Flag,x
    ldy     Index           ; points at type, or at flag for a flagged record
    iny
    lda     [HSGE_pObject],y
    iny
    sty     Index
    ldy     Temp2
    jsr     LoadObject
    jmp     @@HSGE_LoadOneObj
@@HSGE_SkipObject:
    ; Skip position AND constructor payload, for both kinds of record.
    lda     Index
    clc
    adc     #2
    ldx     Temp2
    cpx     #8
    bcs     +               ; area-specific constructors have no payload
    clc
    adc     MapObjectPayloadSizes,x
  + sta     Index
    jmp     @@HSGE_LoadOneObj
@@HSGE_ObjectOverflow:
    lda     Temp2
    cmp     #4
    bcs     @@HSGE_SkipObject
    ; Priority objects can replace ordinary objects, never a door or the
    ; area's protected type. Type 8 is a boss only in the boss areas.
    ldx     #MAX_OBJECTS-1
  - lda     OBJ_Type,x
    bmi     +
    cmp     #OT_BLOCKINGDOOR
    beq     +
    cmp     ah_ProtectedObjType
    beq     +
    cmp     #4
    bcc     +
    jsr     RemoveObject
    jmp     @@HSGE_FoundNewSlot
  + dex
    bne     -
    jmp     @@HSGE_SkipObject ; still consume the record if no victim exists
@@HSGE_ObjSpecial:
    cmp     #$FE
    beq     @@HSGE_RunObjCode
    bcc     @@HSGE_CheckObjFlag
    rts                     ; $FF terminator
@@HSGE_CheckObjFlag:
    and     #$7F
    sta     Temp2
    iny
    lda     [HSGE_pObject],y
    sta     Temp3
    sty     Index
    jsr     GetStatusFlag
    bne     @@HSGE_SkipObject
    jmp     @@HSGE_Allocate
@@HSGE_RunObjCode:
    iny
    lda     [HSGE_pObject],y
    sta     pCode+1
    iny
    lda     [HSGE_pObject],y
    sta     pCode
    iny
    sty     Index
    jsr     GoCodePtr
    jmp     @@HSGE_LoadOneObj
.endp

; Bytes after the position, indexed by the eight common object types.
; tools/checkobjs.py checks this against every area's constructors. Types >=8
; currently read no payload; extending that format also needs a skip-path update.
MapObjectPayloadSizes:
.db 0,0,2,2,1,3,0,0

; LoadObject
; ==========
; A = Position: $YX
; Y = Object type

.proc LoadObject
    inc     ObjCount
; set starting position
    pha
    and     #$F0
    sta     OBJ_WorldYLo,x
    pla
    and     #$0F
    asl
    asl
    asl
    asl
    sta     OBJ_WorldXLo,x
    lda     ObjPageX
    sta     OBJ_WorldXHi,x
    lda     ObjPageY
    sta     OBJ_WorldYHi,x
    lda     ObjMapOfs
    sta     OBJ_MapOfs,x
;
    tya
    sta     OBJ_Type,x
.endp
.proc ExecObjConstr
; execute object constructor
    asl
    tay
    lda     [ah_pObjConstructors],y
    sta     pCode
    iny
    lda     [ah_pObjConstructors],y
    sta     pCode+1
    jmp     [pCode]
.endp

.end
