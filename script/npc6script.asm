.incsrc "script.h"

.include "game/flagdef.h"

LoadPic 11
ScreenOn
FadeIn
GoTrue SF_CDROMDELIVERED, @@AlreadyDelivered
GoTrue SF_CDROM_LEGACY, @@HasCDRom
PrintX 6 ; "Help me"
Jump @@Leave

@@HasCDRom:
PlaySFX 2
SetTrue SF_CDROMDELIVERED
PrintX 7 ; "Thank you"
Jump @@Leave

@@AlreadyDelivered:
PrintX 9 ; "Beat it, punk"

@@Leave:
FadeOut
ReturnToArea
