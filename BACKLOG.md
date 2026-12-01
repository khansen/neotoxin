# NeoToxin backlog

Consolidated gameplay and architecture review findings, 2026-11-26.
Source locations refer to `961ad69`.
All tasks below are open except NT-010, NT-001, NT-002, NT-003, NT-004,
NT-005, NT-006, NT-007 and NT-012, which are done; creating this backlog did
not implement them.

Priorities: **P1** affects ordinary play; **P2** covers rare failures, boundary
conditions, and gameplay decisions; **P3** covers dormant features or optional
cleanup. Priorities are separate from severity.

Evidence: **CONFIRMED** means the behavior was reproduced in FCEUX; entries
distinguish direct tests from inspected reproduction logs. **SUSPECTED** means
a source-supported failure still needs a targeted reproduction. Controlled RAM
tests execute the actual ROM routines; they do not establish how often a player
encounters the condition.

## P1: Ordinary gameplay

### NT-010 — Repair malformed Building item records

- [x] Supply valid item variants in map patches and validate the resulting records.

**Resolution:** Done, by removing the nine malformed item records instead of
supplying variants. Their intended items are unknown, and giving them variants
would invent gameplay and share collection flags with other items; git keeps
them for later design work. The valid variant-0 item in `bdSect22` is unchanged,
and the CD-ROM decision stays with NT-011. `tools/checkobjs.py` now runs in every
build. It walks every patched room's records to its `$FF` using each
constructor's payload length, checks those lengths against the constructors'
code, and rejects item variants outside 0–7. Test scenario 13 presses Up at the
City Ruins starting doorway into Building section 0, takes section 0's door back
to the Ruins' room-0 doorway, and enters section 1 from warp 19. It fails on
the old maps.

**Severity:** bug; game hangs. **Evidence:** CONFIRMED by direct FCEUX tests
loading valid saves into Building sections 0 and 1, plus an inspected FCEUX
reproduction of the normal doorway transition. Highest-priority gameplay fix.
**Sources:** [area/building/bdSect1.patch](area/building/bdSect1.patch), line 15;
[area/building/bdSect2.patch](area/building/bdSect2.patch), line 31;
[engine/gbObj.asm](engine/gbObj.asm), `ItemInit`, line 288;
[area/ruins/rnSect0.inc](area/ruins/rnSect0.inc), warp 0 and room 113's door;
[tools/nga2asm.cpp](tools/nga2asm.cpp), line 140.

**Player reproduction:** Arrive at the City Ruins starting point (warp 0,
room 113, position `$AD`) and press Up. The player is already in a doorway to
Building section 0. The game hangs on a black screen, with `MainRoutine=3`
and the CPU executing in RAM at `$01E6`. City Ruins room 0 also has a door to
section 0, and room 17 has a door to section 1.

`OT_ITEM` records require object type, position, and an item-variant byte.
Several patches supply only type and position. `bdSect1` is section index 0,
and `bdSect2` is index 1; file suffixes are not the runtime section numbers.

This predates the port: the original x816 source contains the same object-record
bytes, and its `ItemInit` reads the same extra variant byte. The converter's NGA
object format supplies only `(type, position)` for non-warps; item and NPC
constructor payloads must be supplied in the hand edits. The current patches
preserve the original omissions. Fix the records rather than redirecting doors
to avoid the broken sections.

In section 0, the sequence `$04,$BC,$FF` makes `ItemInit` consume the terminator
as variant 255. In section 1, `$04,$BA,$04,$1B,$FF` makes the first item consume
the next object's `$04` as its variant, leaving `$1B` to be interpreted as an
object type outside the Building constructor table. Emulator traces confirmed
both parses. After entry, initialization had not completed (`MainRoutine=3`)
and execution was in RAM rather than the game's ROM code.

Audit Building item records and supply the intended variants in the `.patch`
sources, regenerating the `.inc` files through the normal pipeline. Check item
variants against the supported 0–7 range before they index animation or pickup
script tables. Validate the object stream after patches, including constructor
payload lengths and terminators; validating raw converter output alone misses
this defect. Do not assume the malformed record specifies item type 0.

**Acceptance:** Pressing Up immediately at the City Ruins starting doorway must
load Building section 0 successfully. Test the other City Ruins entrances,
entry into both sections from saves, and return warps. All patched item-bearing
rooms parse to their terminators, each item has a valid variant and can be
collected once, and adjacent objects still load correctly. A missing or
out-of-range variant is caught by validation
instead of becoming an animation index or a bogus object. Coordinate the
intended CD-ROM item with NT-011.

### NT-001 — Keep the player inside closed boss doors

- [x] Fix closed-door collision and add tests for both exits.

**Resolution:** Done. A closed door is now a wall in the player's pixel
movement (`SetDoorLimits` in `engine/bgcollision.asm`), so he never enters it,
and the movement code's own world X, room offset and collision-mode updates
apply. The tile probes that decide whether he may start running see the door
too, so he stands at it as at a wall. `BlockPlayer`'s shove is gone. Each
door keeps the player on the side its boss is on, which `LoadBlockingDoor`
records. That also fixes a case found while testing: a player who waited at
Boss 0's left entrance was in the doorway when the doors closed, and the shove
pushed him out beside the exit warp. The door now pushes him into the room.
The checks are skipped while no door is closed (`DoorsActive`).

Test scenario 14 holds against both doors, checking after every frame that
the player is clear of them and still in the fight, and once he has stopped,
that he stands without horizontal speed or acceleration. Boss 0's warps update
before its doors (slots 23 and 21, against 20 and 19), but the check does not
depend on slot order. The scenario also moves a door to the 256-pixel boundary
and walks and pushes the player across it both ways, checking X, room offset
and height. Scenario 5 now leaves through the right door after the boss is
defeated.

**Severity:** bug. **Evidence:** CONFIRMED in inspected FCEUX reproduction logs.
**Source:** [engine/gbAction.asm](engine/gbAction.asm), `BlockPlayer`, line 329.

The door pushes the player back by 1.5 pixels per frame, less than the running
speed of 1.875. Holding toward it still advances the player by approximately
0.375 pixels per frame; after crossing its center, the push helps the player
escape. In the Boss 0 trace, the boss remained at health 10 and action 22
while the player passed the right door: X moved from `$01E1` to `$01E8` in
20 frames, and `MainRoutine` changed from 4 to 2 (warp). The left exit also
triggered a warp at X=`$0008`.

Resolve penetration against the door's edge and prevent velocity/acceleration
from carrying the player through it. Preserve movement away from the door and
normal passage after the door opens. Increasing the shove alone is fragile.

Account for update order: objects run from slot 23 down to the player in slot 0.
Warps can run before doors, and the player's movement runs after the doors.
Moving the player changes world coordinates without automatically refreshing
the screen coordinates used by collision checks. A positional correction alone
must not let inward velocity carry the player back through the door later in
the frame. Use the actual collision ranges and keep world/screen state coherent.

Include complete world-coordinate bookkeeping in the fix: the current shove
changes X's fractional and low bytes without carrying/borrowing into the high
byte or updating the room offset. That boundary failure is **SUSPECTED** and
has not been reproduced at the current door positions.

**Acceptance:** Hold toward each closed Boss 0 door for several seconds; the
player stays inside and no warp starts while the boss is alive. Defeating the
boss still opens the exits. Test synthetic doors near a 256-pixel boundary in
both directions and check world X, room offset, and collision behavior. Cover
warp/door slot ordering and moving away from a closed door.

### NT-002 — Prevent later input checks from overwriting a new jump

- [x] Preserve a new standing jump while applying horizontal input.

**Resolution:** Done. Once `CheckJump` selects jumping from standing,
`PlayerStand` applies horizontal air control and returns before later checks
can replace the action. A new standing jump takes priority over ducking,
ladder input and Up interactions, with facing and acceleration applied on the
same frame. `PlayerRun` still checks ducking, doors and ladders before jumping;
changing the running transition order is a separate follow-up.

Scenario 15 tests stationary and running jumps, A+Left/Right, held and released
A+Down, early release of A, ordinary ducking, and A+Up at a manual doorway.
It uses low- and high-ceiling fixtures, checks gravity and landing, and verifies
that Up alone still enters the door afterward. The old ROM fails the A+Down
case; a mutation that omits initial horizontal control fails A+Left. All 124
existing screen/audio hashes, including the demo replay and attract mode,
are unchanged.

**Severity:** bug. **Evidence:** CONFIRMED with ordinary controller input for
A+left/right; inspected FCEUX reproduction logs also confirm A+Down.
**Source:** [engine/player.asm](engine/player.asm), `PlayerStand`, line 48;
`CheckBeginRun`, line 155.

From a standstill, press A and either direction on the same frame.
`CheckJump` selects the jumping action, but `CheckBeginRun` then selects running.
On the next update the player starts falling after rising only four pixels.
In the tested Power Plant location, jumping alone or after beginning to run
rose 17 pixels to the ceiling instead.

A+Down has a worse outcome: `CheckDuck` changes the action to ducking but keeps
the jump's upward speed of four pixels per frame and zero vertical acceleration.
At the Boss 0 entrance, the player rose 23 pixels to the ceiling while ducking;
after releasing Down, he reached 33 pixels above his starting position with
upward velocity still stored. Continuous ascent in an open, high-ceiling room
is **SUSPECTED**, not reproduced. The ducking/standing handlers do not perform
the normal jumping handler's gravity updates.

Preserve the jump transition while applying horizontal input. Review transition
ordering so a completed action change is not accidentally overwritten later in
the same handler. Simply omitting horizontal processing can introduce a frame
of wrong facing or missing acceleration. Define the intended priority for
simultaneous jump/duck and jump/interaction input rather than leaving a mixed
action and motion state.

**Acceptance:** Test A+left and A+right from rest, a stationary jump, a running
jump, early release of A, A+Down held and then released, and A+Up at an
interaction. Test low and high ceilings. There must be no floating duck/standing
state, and horizontal facing, acceleration, and variable jump height must work.
The recorded demo's six new jump presses follow running input (14–68 frames),
but input bytes alone do not prove compatibility: compare its actual replay
and attract-mode checkpoints after the chosen implementation.

## P2: Rare failures, limits, and gameplay decisions

### NT-003 — Remove an expired health pickup exactly once

- [x] Stop pickup processing after expiry removes the object.

**Resolution:** Done. `HealthItemMain` checks whether the lifetime check
removed the slot before using the collision recorded earlier in the frame.
Expiry wins: contact on that frame grants no health and removes the item only
once. Live pickups still bounce and collect normally, including on the last
blink frame.

Scenario 16 has seven controlled pickup cases: normal and full-health pickup,
collection on the last live frame, expiry with and without contact, a live
timer, and the transition to blinking. It checks health, the count against
active slots, and reuse of each freed slot through the real allocator. The old
ROM fails the expiry-contact count check. All 124 existing screen/audio hashes
are unchanged.

**Severity:** bug. **Evidence:** CONFIRMED in controlled FCEUX tests.
**Source:** [engine/gbAction.asm](engine/gbAction.asm), `HealthItemMain`, line 197;
`CheckHealthItemAlive`, line 233.

On the expiry frame, `CheckHealthItemAlive` removes the item and returns to
`HealthItemMain`. Pickup processing still uses the collision recorded earlier
that frame and can remove it again. With only the player and pickup active,
`ObjCount` changed from 2 to 0 instead of 1. Ordinary pickup and
expiry without player contact both left the correct count of 1.

Return immediately after removal, or explicitly report whether the item is
still active before considering pickup. Decide whether pickup or expiry wins
on that frame; either policy must remove the object only once.

Live items return from `CheckHealthItemAlive` and reach the pickup check through
`HealthItemMain`'s final `jmp`. Any refactor must preserve that live-item path,
return after expiry/removal, and call the bounce routine exactly once.

**Acceptance:** Cover normal pickup, expiry without contact, and first contact
on the expiry frame. The count must equal the number of active slots, health
must follow the chosen policy, and the removed slot must remain reusable.

### NT-004 — Make object allocation fail safely when all slots are occupied

- [x] Give allocation an explicit failure result and handle it at every caller.

**Resolution:** Done. `FindObjSlot` returns carry set and X=`$FF` when full;
`SpawnObject` and `LoadBlockingDoor` return without changing objects or counts.
A failed shot does not change the projectile count or firing pose. Map loading
applies the same three-slot reserve and replacement policy to flagged and
unflagged records, and cannot evict a blocking door. Both skip paths consume
the complete constructor payload. The build checker verifies the runtime skip
table against every area's constructors, so adding a payload cannot silently
leave skipping out of sync.

Boss startup retries when space becomes available, returning player control
while it waits. Boss 0 checks for two free slots before creating either door,
so retries cannot accumulate partial pairs. Restoring control happens only
while the player is idle from the intro; a later retry must preserve any jump
or other action the player has started.

NT-012 below completes the priority-replacement policy by protecting bosses
as well as their doors.

Scenario 17 (`test/objects.lua`) executes the actual ROM routines with controlled
full tables and map records. Its initial 29 cases cover allocation failure, slot
reuse, projectile counts, both skip paths, subsequent records and `$FF`, flagged loading,
priority replacement, and both bosses' door retries. Four added checker mutations
protect the runtime payload lengths. All 124 existing screen/audio hashes and
the jump and pickup cases are unchanged.

**Severity:** bug; potential player-state corruption. **Evidence:** CONFIRMED
in controlled FCEUX tests. On the old ROM, full-table projectile, door and flagged
item creation overwrote slot 0 and raised `ObjCount` from 24 to 25. Capacity skips
lost record alignment for both items and NPCs; collected flagged versions failed
to return from the loader. These tests do not establish normal-play frequency.
**Sources:** [engine/obj.asm](engine/obj.asm), `FindObjSlot`, line 204, and
`SpawnObject`, line 339; [engine/renderer.asm](engine/renderer.asm), flagged-object
loading, line 373, capacity skip, line 337, and flagged skip, line 370;
[engine/enemy.asm](engine/enemy.asm), `LoadBlockingDoor`,
line 331; [area/boss1/b1Action.inc](area/boss1/b1Action.inc), `Boss1Main`, line 158.

When slots 1–23 are occupied, `FindObjSlot` returns X=0, the player's slot.
Unchecked callers can overwrite the player and increment `ObjCount` despite
there being no free slot. Boss 1's wave spawning, flagged map objects, and
blocking-door creation lack the guards present on some other creation paths.
Boss 1 is not currently placed in the maps; reachability through the other
paths has not been established. Do not assume a specific time to failure.

Centralize the capacity contract rather than relying solely on each caller's
count threshold. Failed creation must leave existing objects and counters
unchanged. Define what happens if an essential blocking door cannot be created.
Apply the intended reserve/eviction policy to flagged map objects too; their
current path bypasses the unflagged path's capacity check. Preserve the map
record cursor and flag assignment when skipping or replacing an object.

`HSGE_LoadObjects` already loses that cursor on both of its skip paths, because
neither skips the constructor's payload. With `ObjCount` at 21 or more, the
capacity skip (line 337) passes over an object of type 4 or above by its type
and position only. An item's variant byte or an NPC's three script and frame
bytes are then read as the next record: the same failure as NT-010. A flagged
record whose flag is set (line 370) skips its flag and position but not its
payload. No current flagged record has a payload (the only one is Boss 0's),
and `tools/checkobjs.py` does not reject one. Skipping needs each type's payload
length; keep it consistent with `PAYLOAD` in `tools/checkobjs.py`.

**Acceptance:** Fill all non-player slots and exercise each creation path;
slot 0 stays unchanged, counters remain correct, and execution continues.
Free one slot and verify successful reuse. Skip an item and an NPC both when
capacity is exhausted and as flagged records whose flag is set; each skip must
leave the cursor at the next record, so the following object still loads and
the room's records parse to `$FF`. Complete this before enabling Boss 1 or
adding denser encounters.

### NT-012 — Protect bosses from map-loader eviction

- [x] Exclude bosses from priority replacement before enabling Boss 1.

**Resolution:** Done. Each area header declares a `ProtectedObjType`: 8 for
Boss 0/1/2, `$FF` (none) for the other areas. The map loader skips that type
when choosing a replacement, in addition to its existing protection for
blocking doors. Type 8 remains replaceable in ordinary areas, and Boss 1's
energy waves remain replaceable. The no-candidate path still skips the whole
incoming record, including its payload and any persistent flag.

`ProtectedObjType` protects one type per area; if Boss 1's currently stubbed
power core (type 9) becomes essential to the fight, extend the policy and
tests to protect both boss and core before enabling that encounter.

Scenario 17 adds 19 controlled cases, including a saved state from Scenario
14's real Boss 0 fight, made crowded for this test. They cover ordinary and
flagged incoming warps, replacement and safe skipping, every area's actual
header and constructors, and replacement of a Boss 1 energy wave. The old
ROM fails 11 of these cases; the eight ordinary-area cases pass on both.
All 124 existing screen/audio checkpoints are unchanged, including Boss 0's
normal defeat and exit through its opened door. Builds remain warning-free.

**Severity:** risk; potentially trapped in a boss room. **Evidence:** CONFIRMED
in controlled FCEUX tests. On the old ROM, loading a priority warp replaces
the fighting Boss 0 while `RoomFlags` stays 1; calling both surviving doors'
update routines leaves them closed. These tests artificially fill the table;
they do not establish a normal-play occurrence. Boss 1 is still unused.
**Sources:** [engine/renderer.asm](engine/renderer.asm),
`HSGE_LoadObjects` / `@@HSGE_ObjectOverflow`;
[area/areahdrs.h](area/areahdrs.h), `ProtectedObjType`;
[area/areahdrs.asm](area/areahdrs.asm), area headers;
[engine/obj.asm](engine/obj.asm), `RemoveObject`;
[engine/gbAction.asm](engine/gbAction.asm), `BlockingDoorMain`;
[area/boss1/b1Action.inc](area/boss1/b1Action.inc), `Boss1Main`.

Before this fix, at the map-loader's reserve threshold a priority object
could replace the highest-numbered active object of type 4 or above, except
a blocking door. Bosses use area-specific type 8 and were eligible.
`RemoveObject` does not clear `RoomFlags`, which keeps the doors closed.
Boss 1's repeated wave spawning could create the capacity pressure for a
later warp load to evict the boss. This policy predates NT-004; Boss 1 is not
placed in the maps yet.

Define eviction eligibility without assuming that type 8 means a boss in
every area. Preserve replacement of ordinary objects and the safe skip path
when no eligible object exists.

**Acceptance:** In a controlled crowded boss room, load a priority warp with
the boss in the highest eligible slot. The boss and closed doors must survive;
an ordinary candidate may be replaced, with the count still correct. With no
ordinary candidate, skip the record safely. Defeating the boss must still open
the exits. Reproduce the original eviction before marking this confirmed.

### NT-005 — Prevent defense overflow on level-up

- [x] Define and enforce the maximum defense value.

**Resolution:** Done. Defense saturates at 255 when adding the new level would
carry past the saved byte. Gains below the cap are unchanged, and later
level-ups leave capped defense at 255. The save format still uses one byte;
this does not change XP comparisons or the level limit tracked in NT-006.

Scenario 18 (`test/levelup.lua`) has 13 controlled ROM cases: ordinary and
late-level gains, sums below/at/above the cap, already-capped defense, no
advancement at the current XP threshold, damage at the cap, and save/load in
slots 0 and 7. Eight small hits and one equivalent large hit still apply the
expected fractional damage and hurt reaction. Save tests check the complete
payload, checksum, unused bytes and neighboring slots. The old ROM fails the
20-to-21 transition with defense 7; the fixed ROM produces 255. All 124 existing
screen/audio hashes and the earlier state checks are unchanged.

**Severity:** bug. **Evidence:** CONFIRMED in a controlled FCEUX test.
**Source:** [game/levelup.asm](game/levelup.asm), `CheckLevelAdvance`, line 169.

At level 20, defense is 242 under the current progression. With 45,001 XP,
advancing to level 21 adds 21 and stores the byte result, 7. A level-up therefore
reduces defense. Ordinary play to this level was not reproduced; high XP is a
reachability limitation, not proof that the overflow is impossible.

Prefer saturating defense at its chosen byte limit. Widening it would also
require changes to the damage calculation, display, and existing save format.

**Acceptance:** Exercise the level 19→20 and 20→21 transitions, values near the
cap, and later level-ups. Defense never wraps or decreases. Verify damage
calculation and save/load behavior at the cap.

### NT-006 — Correct XP comparisons and bound level progression

- [x] Use unsigned XP comparison and handle maximum level/XP explicitly.

**Resolution:** Done. Advancement uses unsigned borrow and still requires XP
strictly above the threshold. The 25 thresholds permit levels 0 through 25;
level 25 is final. The table size is checked against `MAX_LEVEL` at assembly
time, and advancement and the status screen guard the index before doubling
it. XP saturates at 65,535 instead of wrapping. At the final level, the status
screen's next-level field reads `MAX`; below the cap, XP already beyond the
next threshold displays zero remaining instead of an underflowed number.

The 64-byte save format is unchanged. After checksum verification, loading
an older save with a level above 25 clamps the RAM copy to 25. It does not
rewrite the stored slot until the player saves. Already-wrapped XP cannot be
recovered; it stays as saved, without triggering the signed-comparison bug.

The progression suite adds 33 controlled cases covering unsigned comparisons,
exact thresholds, out-of-range levels, XP carries and saturation, repeated
rewards at the cap, and save/reload. Read hooks verify that capped advancement
never reads a threshold. Six controller-driven cases cover an actual kill that
reaches level 25, another kill at maximum XP, legacy saves, and inconsistent
level/XP pairs. They check status text, table-read execution, and return to
normal play; the captured screens were also inspected. The old ROM fails the
signed comparisons, rollover, level guards, legacy loads and status checks.
All 124 existing screen/audio hashes and the earlier tests remain unchanged.

**Severity:** bug. **Evidence:** CONFIRMED boundary and comparison failures in
controlled FCEUX tests; unchecked table indexing verified in source.
Full late-game play was not reproduced.
**Sources:** [game/levelup.asm](game/levelup.asm), line 149;
[game/gamedata.asm](game/gamedata.asm), `ExpPtsLevelTable`, line 34;
[screens/statusscreen.asm](screens/statusscreen.asm), next-level display, line 340.

The table has 25 entries, indexed 0–24. A controlled test at level 24 with
65,001 XP advanced to level 25. Both advancement and the status display use
`Level * 2` without a maximum-level guard, so the next lookup uses unrelated
data following the table.

The comparison also uses `bmi` on the high byte of `threshold - XP`, instead of
testing unsigned borrow. At level 18, the threshold is 35,000: setting XP to 0
incorrectly advanced to level 19. Conversely, level 0 at 40,000 XP did not
advance. These inconsistent level/XP states demonstrate the arithmetic defect;
they were not reached through normal progression.

At level 25, the next two bytes are enemy damage data (`$01,$02`), interpreted
as a threshold of 513. With 65,002 XP, the subtraction wraps to `$0417`, so no
level-up occurs. Small totals after XP wraps can trigger spurious advancement:
controlled tests advanced level 25 at XP 514 and level 26 at XP 771. The next
bogus threshold is 770.

Choose the intended final level, stop further threshold reads there, and show
an appropriate status-screen value instead of a bogus next-level requirement.
Use the subtraction's carry/borrow result for the unsigned comparison (`bcc`
preserves the existing strict "threshold < XP" rule). Define XP saturation so
future gains cannot wrap the 16-bit total. Coordinate the level cap with NT-005
and retain save compatibility.

**Acceptance:** Cover the final threshold, subsequent kills, opening the status
screen at the cap, save/reload, XP near 65,535, and already-wrapped/inconsistent
save states. Test both sides of the unsigned comparison across `$8000` and
differences exceeding 32,767. No out-of-range reads, spurious level-ups, or XP
rollover. Explicitly decide whether reaching a threshold exactly should advance;
the current intended strict comparison requires exceeding it.

### NT-007 — Document alpha double jump and reconcile flag definitions

- [x] Document the alpha testing policy and reconcile flag definitions.

**Resolution:** Done for the alpha. Double jump is enabled from the start
for ease of testing. This does not settle the finished game's unlock
progression, which remains a separate design decision. Every area entry
continues to set flag 2, including when loading an older save with that bit
clear; the stored save changes only when the player saves again. Landing
restores one extra jump, usable while falling. This preserves the current
alpha gameplay, save layout and all saved flag numbers.

`game/flagdef.h` now describes the flags actually used and is shared by the
engine, scripts and Boss 0's map record. The speculative unused boss/item
assignments are removed. The librarian's possession test keeps legacy flag
15 under an explicit legacy name; its mismatch with item flags remains
NT-011. The standalone librarian script depends on the shared header, and
the generated Boss 0 map reproduces its named flag from the patch.

The normal and DEMOREC ROMs are byte-identical to before this change. All
124 screen/audio checkpoints, including demo playback and attract mode,
are unchanged. Added state assertions cover new games, loading saves with
the bit clear/set, area-section changes and saving/reloading through the
terminal. Three real-input checks exercise the extra jump, rejection of a
third jump and rearming on landing. Wrong-bit mutations in area entry and
the player's ability check fail these assertions.

**Severity:** risk / gameplay decision, not an established design bug.
**Evidence:** CONFIRMED in FCEUX: loading a valid save with flag 2 clear
produced status byte `$04` after area entry. This is deliberate alpha testing
behavior.
**Sources:** [engine/area2d.asm](engine/area2d.asm), `Area2DInit`, line 69;
[engine/player.asm](engine/player.asm), `PlayerFall`, line 543;
[game/flagdef.h](game/flagdef.h), line 7.

Every area initialization sets status flag 2, and falling checks flag 2 to allow
double jump. Before this fix, the unused flag-definition header called bit 2
`SF_BOSS1DEFEATED`, contradicting the implementation.
The item pickup scripts are placeholders, so simply removing the assignment
does not establish a working acquisition path.

The old header was not included anywhere, and its mismatch extended beyond
bit 2. The shared definitions now preserve the actual consumers/producers:

| Flag | Shared name | Current use |
|---|---|---|
| 1 | `SF_ZOMBIEINTROSEEN` | First zombie cutscene |
| 2 | `SF_DOUBLEJUMP` | Double-jump permission; enabled for alpha testing |
| 7 | `SF_GOT1STMESSAGE` | First save-point transmission |
| 8 | `SF_BOSS0DEFEATED` | Boss 0 defeated / suppress its map object |
| 15 | `SF_CDROM_LEGACY` | Librarian possession test; no gameplay setter |
| 16–23 | `SF_ITEMCOLLECTED_BASE` OR variant | Item types 0–7 collected |
| 25 | `SF_CDROMDELIVERED` | CD delivered to librarian |

Future boss completion flags must use unassigned bits, rather than sharing
an ability or story flag. Changing double jump into an acquired ability
would need a separate acquisition path and compatibility decision.

**Acceptance:** New game, loading a save with the flag clear/set, area changes,
and save/reload preserve the alpha testing policy. Future boss completion
flags do not share unrelated ability bits. Check attract-mode and recorded
demo behavior if availability changes.

### NT-011 — Reconcile the librarian's possession flag with the CD-ROM item

- [ ] Identify the intended CD-ROM variant and align pickup and dialogue flags.

**Severity:** bug. **Evidence:** CONFIRMED in FCEUX with controlled save flags,
supported by a source audit. Talking to the librarian with flag 16 set left
delivery flag 25 clear; with flag 15 set, delivery flag 25 became set. Normal
item pickups, explicit script/code flag setters, and valid map-object flags
never set flag 15. A full collect-and-deliver walkthrough has not been performed;
the identity of the intended quest item remains a design question.
**Sources:** [script/npc6script.asm](script/npc6script.asm), lines 3–16;
[engine/gbObj.asm](engine/gbObj.asm), lines 291–296;
[engine/gbAction.asm](engine/gbAction.asm), `ItemMain`, line 64;
[engine/ngsl.asm](engine/ngsl.asm), item pickup scripts, line 681;
[area/building/bdSect22.inc](area/building/bdSect22.inc), line 56.

The librarian tests flag 15 for possession and sets flag 25 on delivery.
Collecting an ordinary item sets `16 | variant`: valid variants 0–7 set flags
16–23, not 15. No normal gameplay path supplies flag 15, so the librarian's
"Thank you" branch is unreachable from a fresh game. The original script has
the same mismatch.

There is a valid item record beside the librarian in the starting Building
room (`bdSect22`, runtime section 21, room 4): `$04,$BE,0`, followed by NPC 6
at `$A4`. This item has variant 0 and sets flag 16 when collected. It is a
concrete candidate for the quest item, independently of NT-010's broken rooms.
All eight current pickup scripts print the same CD-ROM message, so the text
alone does not establish the intended variant.

Choose the intended item and a shared possession-flag definition used by both
pickup and dialogue. Audit existing saved flags and decide whether compatibility
handling is needed; do not blindly renumber flags or substitute 16 for 15.
Keep the possession and delivered flags distinct.

**Acceptance:** With no CD-ROM, the librarian requests it. Collecting the intended
item enables delivery; delivery sets its completion flag; subsequent visits take
the already-delivered branch. Save/reload at each stage preserves the result,
and unrelated items do not satisfy the quest. Cover relevant old flag states.

## P3: Dormant features and optional cleanup

### NT-008 — Repair ladder motion before adding ladder maps

- [ ] Reset motion consistently when grabbing a ladder and handle room crossings.

**Severity:** risk. **Evidence:** SUSPECTED; no targeted ladder reproduction
recorded here. The map review reports no current use of ladder tiles.
**Source:** [engine/player.asm](engine/player.asm), `CheckLadder`, line 200,
and `PlayerLadder`, line 645.

Grabbing a ladder clears only the whole byte of horizontal speed, leaving the
fractional speed and horizontal acceleration intact. The climb-down entry and
climb-off adjustments add/subtract `$1F` from Y's low byte without updating the
high byte or room offset. These can produce sideways drift or incorrect room
coordinates once ladders are used.

Define ladder entry/exit motion completely, including gravity and fractional
components. Apply vertical coordinate changes with full carry/borrow and room
bookkeeping. Keep this separate from finishing the currently unfinished areas.

**Acceptance:** In a synthetic ladder test area, grab ladders while moving left,
right, and falling; remain stationary without input; climb both directions;
exit from the top; and cross 256-pixel room boundaries without drift or wrapping
to the wrong room.

### NT-009 — Consolidate duplicated renderer code and audit redundant branches

- [ ] Remove proven redundancy without changing flags or timing-dependent behavior.

**Severity:** nit. **Evidence:** Source-level redundancy verified;
no associated gameplay failure demonstrated.
**Sources:** [engine/renderer.asm](engine/renderer.asm), lines 62 and 89;
[engine/player.asm](engine/player.asm), line 680;
[engine/gbAction.asm](engine/gbAction.asm), `ItemMain`, line 58.

The two right-column renderer implementations have the same 20-instruction
sequence after ignoring labels/comments. Give screen initialization and queued
updates a shared routine with a clear scope. Also examine the ladder branch to
the immediately following instruction and the item's equivalent branch.
Trace flag consumers before removing comparisons or loads: an apparently
useless branch does not prove all preceding instructions are useless.

**Acceptance:** Both renderer callers use the shared implementation, scrolling
and area initialization remain correct, and flags/cycle-sensitive callers are
accounted for. Run the existing regression suite; investigate any changed
checkpoints before updating expectations. This cleanup is optional and should
follow the gameplay fixes.

## Validation for implementation work

For each fix, retain a focused reproduction that fails before and passes after.
Use state assertions for doors, object counts, and stats, rather than relying
only on screen hashes. Build normal and `DEMOREC` configurations without warnings
and run the existing regression suite (112 checkpoints since NT-010).

Busy frames run close to the CPU budget. While NT-001's door checks ran in
every frame (about 300 cycles), a few dozen cycles more made frame 679 of the
City Ruins demo replay (scenario 4) finish after its NMI, which then skipped
that frame's sprite and sound updates. The demo, attract-mode and game-over
hashes changed although the game logic had not. Keep per-frame work out of
frames that do not need it. When unrelated hashes change, check for a skipped
NMI (`FrameCount` not advancing) before suspecting logic. Review intentional screen/audio
changes before recording new hashes. Keep unrelated fixes separate.

## Review notes and exclusions

- Already fixed: runaway running speed and sound-hash frame origins across power
  cycles (`961ad69` and `d52cc81`). These are not open tasks.
- `RND` has eight call sites: two in `bsAction.inc`, one in `bsObj.inc`, three
  in `rnAction.inc`, one in `rnObj.inc`, and one in `b1Action.inc`. It affects
  active enemies, not only the unplaced Boss 1. No RNG defect was demonstrated;
  replacing it merely because its comment says "BAD!" would change behavior
  and could change demo playback.
- The carry-preserving macro-pointer adjustment is not a demonstrated bug.
  The converter's 128-macro limit makes its high-index path unnecessary for
  generated maps, but removing it is not a priority.
- The architectural description and deterministic asset generators do not by
  themselves prove ownership or permission for every asset/contribution. This
  backlog makes no new licensing conclusion.
- Boss 1/Boss 2 being unfinished, unreachable credits, and historical text are
  accepted project limitations, not new defects to fix here.
- This is a consolidated task list, not a claim that the entire game is bug-free.
  The focused gameplay reviews were not exhaustive sound, script, renderer,
  scroller, or menu audits. An architecture review does not replace behavioral
  tests.
