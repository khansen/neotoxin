.ifndef FLAGS_H
.define FLAGS_H

.include "game/flagdef.h"

; Exported symbols.
.extrn SetStatusFlag:proc
.extrn ResetStatusFlag:proc
.extrn GetStatusFlag:proc

.endif  ; !FLAGS_H
