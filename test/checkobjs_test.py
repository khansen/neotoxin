#!/usr/bin/env python3
"""Tests tools/checkobjs.py.

Each case edits a scratch copy of the sources and runs the checker on it.
The checker must fail with the case's message, or pass if it has none. An
edit whose text is no longer in the sources fails the case, so the cases
keep testing something; update them when the sources change.

Usage: checkobjs_test.py AREA_DIR... --code SOURCE...   (the checker's arguments)
"""

import argparse
import concurrent.futures
import os
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CHECKER = "tools/checkobjs.py"

ROOM = "area/building/bdSect2.inc"
DOOR = ".db $02,$AF,$00,$13\n"  # the only record in building_sect2_room2


def sub(path, old, new):
    return ("sub", path, old, new)


def append(path, text):
    return ("append", path, text)


def door_then(records):
    """Adds records after the door in building_sect2_room2."""
    return sub(ROOM, DOOR, DOOR.rstrip("\n") + records + "\n")


def new_constructor(code):
    """Adds FooInit as Building object type 8, after BlockingDoorInit."""
    return [append("area/building/bdObj.inc", ".dw FooInit             ; 08\n"),
            append("engine/gbObj.asm", "\n" + code)]


def declare(name, size):
    return sub(CHECKER, '    "ItemInit": 1,', '    "ItemInit": 1,\n    "%s": %d,' % (name, size))


CALLS_INSTANTWARP = ".proc FooInit\n    jsr     InstantWarpInit\n    rts\n.endp\n"

# (name, edits, None if the checker must pass, else part of its error)
CASES = [
    ("unchanged sources", [], None),

    # Object records.
    ("NT-010's section 0 item, without a variant",
     [sub("area/building/bdSect1.inc", ".db $02,$A7,$00,$15\n", ".db $02,$A7,$00,$15,$04,$BC\n")],
     "item variant 255 is not 0-7"),
    ("NT-010's section 1 items, without variants",
     [door_then(",$04,$BA,$04,$1B")],
     "object type $1B has no constructor"),
    ("item variant 9",
     [sub("area/building/bdSect22.inc", ".db $04,$BE,0", ".db $04,$BE,9")],
     "item variant 9 is not 0-7"),
    (".dw after a room's $FF",
     [sub(ROOM, "; building_sect2_room1_objects:\n.db $FF\n",
          "; building_sect2_room1_objects:\n.db $FF\n.dw $0000\n")],
     "room building_sect2_room1: data after the $FF"),

    # Syntax the checker doesn't model.
    (".if around map rows",
     [sub("area/building/bdMaps.inc", ".db 2,2 : .dw building_sect3_map",
          ".if 1\n.db 2,2 : .dw building_sect3_map"),
      append("area/building/bdMaps.inc", ".endif\n")],
     "`.if 1` in or after building_maps"),
    (".if around map rows, hiding a short record",
     [sub("area/building/bdMaps.inc", ".db 2,2 : .dw building_sect2_map",
          ".if 1\n.db 2,2 : .dw building_sect2_map"),
      append("area/building/bdMaps.inc", ".endif\n"),
      door_then(",$04,$BA")],
     "`.if 1` in or after building_maps"),
    (".if in a room",
     [sub(ROOM, DOOR, ".if 0\n" + DOOR + ".endif\n")],
     "`.if 0` in or after building_sect2_room2"),
    (".dsb after the maps table",
     [sub("area/ruins/rnMaps.inc", ".db 13,0\n", ".db 13,0\n.dsb 6\n")],
     "`.dsb 6` in or after ruins_maps"),
    ("map rows from an .incsrc'd file",
     [sub("area/ruins/rnMaps.inc", '.incsrc "area/ruins/rnSect0.inc"',
          '.incsrc "area/ruins/rnMore.inc"\n.incsrc "area/ruins/rnSect0.inc"'),
      append("area/ruins/rnMore.inc",
             ".db 1,1 : .dw ruins_sect0_map, ruins_sect0_warps : .db 13,0\n")],
     "area/ruins/rnMore.inc:1: data not under a label"),
    ("string in a room",
     [door_then(',"AB"')],
     '`.db $02,$AF,$00,$13,"AB"` in or after building_sect2_room2'),
    ("statements split by colons without spaces",
     [sub("area/building/bdMaps.inc",
          ".db 2,2 : .dw building_sect2_map,  building_sect2_warps  : .db 7,0",
          ".db 2,2:.dw building_sect2_map,  building_sect2_warps:.db 7,0")],
     None),

    # Routines that read the object data.
    ("constructor calling InstantWarpInit, not in PAYLOAD",
     new_constructor(CALLS_INSTANTWARP) + [door_then(",$08,$40")],
     "FooInit uses InstantWarpInit"),
    ("constructor calling InstantWarpInit, record too short",
     new_constructor(CALLS_INSTANTWARP) + [declare("FooInit", 2), door_then(",$08,$40")],
     "byte 2 of FooInit's 2-byte payload missing"),
    ("constructor calling InstantWarpInit, wrong PAYLOAD size",
     new_constructor(CALLS_INSTANTWARP) + [declare("FooInit", 1)],
     "FooInit reads 2 object bytes, but PAYLOAD says 1"),
    ("constructor calling InstantWarpInit, declared and complete",
     [sub("area/building/bdObj.inc", ".dw InstantWarpInit", ".dw FooInit"),
      append("engine/gbObj.asm", CALLS_INSTANTWARP),
      declare("FooInit", 2), door_then(",$03,$40,$00,$15")],
     None),
    ("new payload disagrees with runtime skip format",
     new_constructor(CALLS_INSTANTWARP) + [declare("FooInit", 2), door_then(",$08,$40,$00,$15")],
     "type $08 (FooInit) reads 2 payload bytes, but the loader skips 0"),
    ("wrong runtime item skip size",
     [sub("engine/renderer.asm", ".db 0,0,2,2,1,3,0,0", ".db 0,0,2,2,0,3,0,0")],
     "type $04 (ItemInit) reads 1 payload bytes, but the loader skips 0"),
    ("wrong runtime NPC skip size",
     [sub("engine/renderer.asm", ".db 0,0,2,2,1,3,0,0", ".db 0,0,2,2,1,2,0,0")],
     "type $05 (NPCInit) reads 3 payload bytes, but the loader skips 2"),
    ("missing runtime skip entry",
     [sub("engine/renderer.asm", ".db 0,0,2,2,1,3,0,0", ".db 0,0,2,2,1,3,0")],
     "MapObjectPayloadSizes must contain eight literal bytes"),
    ("branch to a reader",
     new_constructor(".proc FooInit\n    lda     #0\n    beq     ManualWarpInit\n    rts\n.endp\n"),
     "FooInit uses ManualWarpInit"),
    ("fall-through into a reader",
     [sub("engine/gbObj.asm", ".proc ManualWarpInit",
          ".proc FooInit\n    lda     #0\n.endp\n.proc ManualWarpInit")],
     "FooInit falls through to ManualWarpInit"),
    ("reader in a GoRoutine table",
     new_constructor(".proc FooInit\n    lda     #0\n    jsr     GoRoutine\n"
                     ".db >(ManualWarpInit-1), <(ManualWarpInit-1)\n.endp\n"),
     "FooInit uses ManualWarpInit"),
    ("jump to a label inside a reader",
     [sub("engine/gbObj.asm",
          "    sta     OBJ_Var0,x\n    iny\n    lda     [HSGE_pObject],y\n    sta     OBJ_Var1,x\n",
          "    sta     OBJ_Var0,x\n    iny\nManualWarpTail:\n    lda     [HSGE_pObject],y\n"
          "    sta     OBJ_Var1,x\n")]
     + new_constructor(".proc FooInit\n    jmp     ManualWarpTail\n.endp\n"),
     "FooInit uses ManualWarpTail"),
    ("another name for the object data pointer",
     [append("engine/hsge.h", "MyPtr EQU HSGE_pObject\n")],
     "MyPtr is another name for the object data pointer"),
    ("copy of the object data pointer",
     new_constructor(".proc FooInit\n    lda     HSGE_pObject\n    sta     Temp\n    rts\n.endp\n"),
     "FooInit reads the object data"),
    ("reader taking one more byte than PAYLOAD",
     [sub("engine/gbObj.asm", "    sta     OBJ_Var1,x\n    iny\n    sty     Index\n",
          "    sta     OBJ_Var1,x\n    iny\n    iny\n    sty     Index\n")],
     "ManualWarpInit reads 3 object bytes, but PAYLOAD says 2"),
    ("reader with a branch",
     [sub("engine/gbObj.asm", "    lda     [HSGE_pObject],y    ; NPC frame #\n    iny\n",
          "    lda     [HSGE_pObject],y    ; NPC frame #\n    beq     +\n    iny\n  + iny\n")],
     "can't tell how many object bytes NPCInit reads"),

    # Index, the loader's place in the data.
    ("constructor changing Index",
     [sub("engine/gbObj.asm", ".proc NeoDoorInit\n", ".proc NeoDoorInit\n    inc     Index\n")],
     "NeoDoorInit changes Index"),
    ("routine a constructor calls changing Index",
     [sub("engine/gbObj.asm", ".proc NeoDoorInit\n", ".proc NeoDoorInit\n    jsr     SetupThing\n"),
      append("engine/gbObj.asm", ".proc SetupThing\n    stx     Index\n    rts\n.endp\n")],
     "SetupThing changes Index"),
    ("label inside a .proc changing Index",
     [sub("engine/player.asm", "SetJumpAnim:\n", "SetJumpAnim:\n    stx     Index\n")],
     "CheckJump changes Index"),
    ("routine the loader calls changing Index",
     [sub("engine/renderer.asm", ".proc LoadObject\n    inc     ObjCount\n",
          ".proc LoadObject\n    inc     ObjCount\n    sta     Index\n")],
     "LoadObject changes Index"),
    ("unknown constructor",
     [append("area/building/bdObj.inc", ".dw NoSuchInit\n")],
     "constructor NoSuchInit not found"),
]


def copy_sources(paths, dest):
    for path in paths:
        target = os.path.join(dest, path)
        os.makedirs(os.path.dirname(target), exist_ok=True)
        with open(os.path.join(ROOT, path)) as src, open(target, "w") as out:
            out.write(src.read())


def apply(edit, dest):
    path = os.path.join(dest, edit[1])
    if edit[0] == "append":
        with open(path, "a") as f:
            f.write(edit[2])
        return None
    with open(path) as f:
        text = f.read()
    if text.count(edit[2]) != 1:
        return "%s: the text to edit occurs %d times, not once: %r" % (
            edit[1], text.count(edit[2]), edit[2])
    with open(path, "w") as f:
        f.write(text.replace(edit[2], edit[3]))
    return None


def run_case(edits, expected, sources, checker_args):
    with tempfile.TemporaryDirectory() as dest:
        copy_sources(sources, dest)
        for edit in edits:
            problem = apply(edit, dest)
            if problem:
                return problem
        result = subprocess.run([sys.executable, CHECKER] + checker_args, cwd=dest,
                                capture_output=True, text=True)
    output = (result.stdout + result.stderr).strip()
    if expected is None:
        return None if result.returncode == 0 else "expected to pass, got:\n" + output
    if result.returncode == 0:
        return "expected an error containing %r, but it passed" % expected
    if expected not in output:
        return "expected an error containing %r, got:\n%s" % (expected, output)
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__.strip().splitlines()[0])
    parser.add_argument("areas", nargs="+", metavar="AREA_DIR")
    parser.add_argument("--code", nargs="+", required=True, metavar="SOURCE")
    args = parser.parse_args()
    sources = set(args.code) | {CHECKER}
    for area in args.areas:
        sources |= {os.path.join(area, name) for name in os.listdir(os.path.join(ROOT, area))
                    if name.endswith((".inc", ".asm"))}
    sources = sorted(os.path.normpath(p) for p in sources)
    checker_args = args.areas + ["--code"] + args.code
    with concurrent.futures.ThreadPoolExecutor(os.cpu_count()) as pool:
        problems = list(pool.map(lambda case: run_case(case[1], case[2], sources, checker_args),
                                 CASES))
    failed = 0
    for (name, _, _), problem in zip(CASES, problems):
        if problem:
            failed += 1
            print("FAIL %s: %s" % (name, problem))
    if failed:
        print("FAIL: %d of %d checkobjs cases" % (failed, len(CASES)))
        sys.exit(1)
    print("PASS: all %d checkobjs cases" % len(CASES))


if __name__ == "__main__":
    main()
