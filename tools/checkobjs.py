#!/usr/bin/env python3
"""Checks the object records of every map section against the code that
reads them.

HSGE_LoadObjects (engine/renderer.asm) reads a room's objects from the bytes
after its 64 bytes of room data, until $FF. A record is the object type and
its position, followed by as many bytes as the type's constructor reads (see
PAYLOAD), or $FE and a code address, or a flagged object: type | $80 and a
status flag, then the position and payload. A record that is too short makes
the loader read the following room's data as objects, so this walks every
room's records and requires them to end exactly at the room's $FF.

PAYLOAD is checked against the code: a routine that reads the object data,
or calls, jumps, branches or falls through to one that does, or lists one in
a table, must be in PAYLOAD with the number of bytes it reads. While a
constructor runs, Index is the loader's place in the data, so nothing the
loader calls may change Index except those reads. The runtime skip sizes must
also match every constructor, including the zero-payload area-specific types.

The tables and rooms must be plain .db and .dw data; anything this does not
understand is an error, not something to skip.

Usage: checkobjs.py AREA_DIR... --code SOURCE...
"""

import argparse
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# Bytes each routine reads from the object data after the type and position.
PAYLOAD = {
    "ManualWarpInit": 2,   # destination area/section, warp number
    "InstantWarpInit": 2,  # the same, via ManualWarpInit
    "NPCInit": 3,          # script address, frame
    "ItemInit": 1,         # item variant
}
ITEM_VARIANTS = 8  # ItemPickupScriptPtrs in engine/gbAction.asm

LOADER = "HSGE_LoadObjects"
OBJECT_DATA = re.compile(r"\bHSGE[_.]pObject\b")
CURSOR = "Index"

ROOM_DATA_SIZE = 64
END = 0xFF
CODE = 0xFE

# Statements that emit no bytes of their own, so a table or room may end at
# one. Data after one must start under a label of its own (check_data_runs),
# which also covers what an .incsrc brings in.
NO_BYTES = re.compile(r"(\.(proc|endp|public|extrn|codeseg|dataseg|end|include|incsrc)"
                      r"|[A-Za-z_]\w*\s+EQU)(\s|$)", re.I)

BRANCHES = {"bcc", "bcs", "beq", "bmi", "bne", "bpl", "bvc", "bvs"}
NO_RETURN = {"rts", "rti", "jmp"}
WRITES = {"sta", "stx", "sty", "inc", "dec", "asl", "lsr", "rol", "ror"}
SETS_Y = {"ldy", "dey", "tay"}

errors = []


class CheckError(Exception):
    pass


def error(where, msg):
    errors.append("%s: %s" % (where, msg))


def strip_comment(line):
    return line.split(";", 1)[0].strip()


def split_statements(line):
    """Splits a comment-free source line into its statements."""
    if '"' in line or "'" in line:
        return [line]
    stmts = []
    m = re.match(r"[A-Za-z_]\w*:", line)
    if m:
        stmts.append(m.group(0))
        line = line[m.end():]
    return stmts + [s.strip() for s in line.split(":") if s.strip()]


def parse_value(tok):
    """Returns the value of a .db operand, or None for an expression."""
    if re.fullmatch(r"\$[0-9A-Fa-f]+", tok):
        return int(tok[1:], 16)
    if re.fullmatch(r"%[01]+", tok):
        return int(tok[1:], 2)
    if re.fullmatch(r"[0-9]+", tok):
        return int(tok)
    return None


def parse_statement(stmt, where):
    """Returns a statement's items: ("label", name), ("byte", value or None),
    ("word", operand), ("proc", name), ("endp", text) or ("other", text),
    each followed by where."""
    m = re.fullmatch(r"([A-Za-z_]\w*):", stmt)
    if m:
        return [("label", m.group(1), where)]
    m = re.fullmatch(r"\.(db|dw)\s+(.*)", stmt, re.I)
    if m:
        ops = [op.strip() for op in m.group(2).split(",")]
        if all(ops) and not any(q in m.group(2) for q in "\"'"):
            kind = "byte" if m.group(1).lower() == "db" else "word"
            return [(kind, parse_value(op) if kind == "byte" else op, where) for op in ops]
    m = re.match(r"\.proc\s+([A-Za-z_]\w*)", stmt, re.I)
    if m:
        return [("proc", m.group(1), where)]
    if re.fullmatch(r"\.endp", stmt, re.I):
        return [("endp", stmt, where)]
    return [("other", stmt, where)]


def check_data_runs(stream):
    """Data outside a .proc must follow a label with nothing but data in
    between: tables and rooms end at the first statement that isn't data, so
    bytes after one (past an .if, say) would go unchecked."""
    in_proc = run = False
    after = None
    for kind, value, where in stream:
        if kind == "proc":
            in_proc = True
        elif kind == "endp":
            in_proc = run = False
            after = value
        elif kind == "label":
            run = True
        elif kind in ("byte", "word"):
            if not in_proc and not run:
                error(where, "data not under a label (it follows `%s`); tables and "
                      "rooms must be data only" % after if after else
                      "data not under a label")
                run = True  # once per run
        else:
            run = False
            after = value


def read_area(area_dir):
    """Reads an area's sources: returns labels, which maps a label to a list
    of (stream, index) for each place it is defined, a stream being a file's
    items (see parse_statement)."""
    labels = {}
    for name in sorted(os.listdir(area_dir)):
        if not name.endswith((".inc", ".asm")):
            continue
        path = os.path.join(area_dir, name)
        rel = os.path.relpath(path, ROOT)
        stream = []
        with open(path) as f:
            for num, raw in enumerate(f, 1):
                where = "%s:%d" % (rel, num)
                for stmt in split_statements(strip_comment(raw)):
                    for item in parse_statement(stmt, where):
                        if item[0] == "label":
                            labels.setdefault(item[1], []).append((stream, len(stream)))
                        stream.append(item)
        check_data_runs(stream)
    return labels


def lookup(labels, name, where):
    places = labels.get(name, [])
    if len(places) != 1:
        raise CheckError("%s: %s %s" % (where, name, "not found" if not places else
                                        "is defined %d times" % len(places)))
    return places[0]


def data_after(labels, name, where):
    """Returns the data items after a label, up to the statement that ends
    them, which must be one that emits no bytes."""
    stream, i = lookup(labels, name, where)
    items = []
    for item in stream[i + 1:]:
        if item[0] not in ("byte", "word"):
            if item[0] == "other" and not NO_BYTES.match(item[1]):
                raise CheckError("%s: `%s` in or after %s; only plain .db and .dw "
                                 "data is accepted there" % (item[2], item[1], name))
            break
        items.append(item)
    return items


def words(labels, name, where):
    items = data_after(labels, name, where)
    for kind, _, item_where in items:
        if kind != "word":
            raise CheckError("%s: %s must be .dw only" % (item_where, name))
    return items


def read_constructors(labels, rel):
    names = [label for label in labels if label.endswith("_objconstructors")]
    if len(names) != 1:
        raise CheckError("%s: expected one *_objconstructors table, found %d"
                         % (rel, len(names)))
    constructors = []
    for _, op, where in words(labels, names[0], rel):
        if not re.fullmatch(r"[A-Za-z_]\w*", op):
            raise CheckError("%s: constructor `%s` is not a routine name" % (where, op))
        constructors.append((op, where))
    return constructors


def check_room(room, labels, constructors, where):
    data = data_after(labels, room, where)
    pos = 0

    def take(what):
        nonlocal pos
        if pos >= len(data):
            raise CheckError("%s: room %s: %s missing; the records run past the "
                             "room's data" % (data[-1][2] if data else where, room, what))
        kind, value, item_where = data[pos]
        if kind != "byte":
            raise CheckError("%s: room %s: .dw in a room; it must be .db only"
                             % (item_where, room))
        pos += 1
        return value, item_where

    for n in range(ROOM_DATA_SIZE):
        take("room data byte %d" % n)
    while True:
        value, item_where = take("object record or $FF")
        if value == END:
            break
        if value is None:
            raise CheckError("%s: room %s: object type is not a number" % (item_where, room))
        if value == CODE:
            take("code address high byte")
            take("code address low byte")
            continue
        obj_type = value & 0x7F
        if value & 0x80:
            take("status flag of flagged object $%02X" % obj_type)
        if obj_type >= len(constructors):
            raise CheckError("%s: room %s: object type $%02X has no constructor (the "
                             "area has %d)" % (item_where, room, obj_type, len(constructors)))
        constructor = constructors[obj_type][0]
        take("position of %s object" % constructor)
        for n in range(PAYLOAD.get(constructor, 0)):
            arg, arg_where = take("byte %d of %s's %d-byte payload"
                                  % (n + 1, constructor, PAYLOAD[constructor]))
            if constructor == "ItemInit" and (arg is None or arg >= ITEM_VARIANTS):
                raise CheckError("%s: room %s: item variant %s is not 0-%d"
                                 % (arg_where, room, arg, ITEM_VARIANTS - 1))
    if pos < len(data):
        raise CheckError("%s: room %s: data after the $FF that ends its objects"
                         % (data[pos][2], room))


def check_area(area_dir, skip_sizes):
    """Checks an area's rooms; returns (rooms checked, constructors)."""
    rel = os.path.relpath(area_dir, ROOT)
    labels = read_area(area_dir)
    try:
        constructors = read_constructors(labels, rel)
        for obj_type, (name, where) in enumerate(constructors):
            actual = PAYLOAD.get(name, 0)
            skipped = skip_sizes[obj_type] if obj_type < len(skip_sizes) else 0
            if actual != skipped:
                error(where, "type $%02X (%s) reads %d payload bytes, but the loader "
                      "skips %d; update the runtime skip format" %
                      (obj_type, name, actual, skipped))
        maps = [label for label in labels if label.endswith("_maps")]
        if len(maps) != 1:
            raise CheckError("%s: expected one *_maps table, found %d" % (rel, len(maps)))
        # Each section: .db width,height : .dw map,warps : .db 2 bytes
        rows = data_after(labels, maps[0], rel)
        shape = ["byte", "byte", "word", "word", "byte", "byte"]
        if not rows or len(rows) % len(shape):
            raise CheckError("%s: %s is not rows of .db w,h : .dw map,warps : .db x,y"
                             % (rows[0][2] if rows else rel, maps[0]))
    except CheckError as e:
        errors.append(str(e))
        return 0, []
    rooms = 0
    for k in range(0, len(rows), len(shape)):
        row = rows[k:k + len(shape)]
        where = row[0][2]
        try:
            if [item[0] for item in row] != shape or row[0][1] is None or row[1][1] is None:
                raise CheckError("%s: %s row is not .db w,h : .dw map,warps : .db x,y"
                                 % (where, maps[0]))
            width, height, section_map = row[0][1], row[1][1], row[2][1]
            room_list = words(labels, section_map, where)
            # More rooms than the section's size is harmless (plant_sect14 has
            # 4 for 2x1); the engine never indexes past width*height.
            if len(room_list) < width * height:
                raise CheckError("%s: %s has %d rooms, expected %dx%d"
                                 % (where, section_map, len(room_list), width, height))
        except CheckError as e:
            errors.append(str(e))
            continue
        for _, room, room_where in room_list:
            try:
                check_room(room, labels, constructors, room_where)
            except CheckError as e:
                errors.append(str(e))
            rooms += 1
    return rooms, constructors


class Routine:
    def __init__(self, name, where):
        self.name = name
        self.where = where
        self.stmts = []   # (mnemonic or ".db"/".dw", operand, where)
        self.refs = []    # (name mentioned, where)
        self.next = None  # the routine it falls through to
        self.last = None  # its last mnemonic, ".data" or None
        self.end = where  # where its last statement is


def read_code(paths):
    """Returns the routines in the sources, by name: a routine is a .proc or
    the code or data after a label outside one."""
    routines = {}
    for path in paths:
        rel = os.path.relpath(path, ROOT)
        current = prev = None
        in_proc = False

        def start(name, where):
            nonlocal current, prev
            r = Routine(name, where)
            if prev and prev.last not in NO_RETURN and prev.last != ".data":
                prev.next = name
            routines.setdefault(name, []).append(r)
            current = prev = r

        with open(path) as f:
            for num, raw in enumerate(f, 1):
                where = "%s:%d" % (rel, num)
                line = re.sub(r"^([+-]+(\s+|$)|@@\w+:\s*)", "", strip_comment(raw))
                for stmt in split_statements(line):
                    m = re.fullmatch(r"([A-Za-z_]\w*):", stmt)
                    if m:
                        if in_proc:
                            # Other routines can use a label in a .proc (e.g.
                            # SetJumpAnim in CheckJump); count it as the .proc.
                            routines.setdefault(m.group(1), []).append(current)
                        else:
                            start(m.group(1), where)
                        continue
                    m = re.match(r"\.proc\s+([A-Za-z_]\w*)", stmt, re.I)
                    if m:
                        start(m.group(1), where)
                        in_proc = True
                        continue
                    if re.fullmatch(r"\.endp", stmt, re.I):
                        in_proc = False
                        current = None
                        continue
                    m = re.fullmatch(r"([A-Za-z_]\w*)\s+EQU\s+(.*)", stmt, re.I)
                    if m:
                        if OBJECT_DATA.search(m.group(2)) and m.group(1) != "HSGE_pObject":
                            error(where, "%s is another name for the object data "
                                  "pointer; use HSGE_pObject" % m.group(1))
                        continue
                    m = re.match(r"(\.?\w+)\s*(.*)", stmt)
                    op, operand = (m.group(1).lower(), m.group(2)) if m else ("", stmt)
                    if op.startswith(".") and op not in (".db", ".dw"):
                        continue
                    if current is None:
                        if OBJECT_DATA.search(stmt):
                            error(where, "the object data pointer is used outside a routine")
                        continue
                    current.stmts.append((op, operand, where))
                    current.refs += [(name, where) for name in re.findall(r"[A-Za-z_]\w*", operand)]
                    current.last = ".data" if op.startswith(".") else op
                    current.end = where
    return routines


def edges(r):
    """Returns (routine, how r reaches it) for each name r mentions and the
    routine it falls through to."""
    out = [(ref, "uses %s at %s" % (ref, where)) for ref, where in r.refs]
    if r.next:
        out.append((r.next, "falls through to %s after %s" % (r.next, r.end)))
    return out


def bytes_read(r):
    """The number of object bytes r reads itself: the INYs between its
    LDY Index and STY Index."""
    reads = [i for i, (_, operand, _) in enumerate(r.stmts) if OBJECT_DATA.search(operand)]
    if not reads:
        return 0
    ldy = [i for i, (op, operand, _) in enumerate(r.stmts) if op == "ldy" and operand == CURSOR]
    sty = [i for i, (op, operand, _) in enumerate(r.stmts) if op == "sty" and operand == CURSOR]
    body = range(ldy[0] + 1, sty[0]) if len(ldy) == len(sty) == 1 else range(0)
    if (not body or any(i not in body for i in reads)
            or any(r.stmts[i][0] in SETS_Y | BRANCHES | NO_RETURN | {"jsr"} for i in body)):
        raise CheckError("%s: can't tell how many object bytes %s reads; it must "
                         "read them between one `ldy %s` and one `sty %s`, moving Y "
                         "only with iny, without calls or branches"
                         % (r.where, r.name, CURSOR, CURSOR))
    return sum(1 for i in body if r.stmts[i][0] == "iny")


def check_code(routines, constructors):
    """Checks PAYLOAD against the routines; constructors lists (name, where)
    from every area."""
    def counts(name):
        return name != LOADER and not name.endswith("_objconstructors")

    # Routines that read the object data, directly or through another.
    reader = {}
    for name, rs in routines.items():
        for r in rs:
            for op, operand, where in r.stmts:
                if counts(name) and OBJECT_DATA.search(operand):
                    reader[name] = "reads the object data at %s" % where
    changed = True
    while changed:
        changed = False
        for name, rs in routines.items():
            if name in reader or not counts(name):
                continue
            for r in rs:
                how = next((how for ref, how in edges(r) if ref in reader), None)
                if how:
                    reader[name] = "%s, which reads the object data" % how
                    changed = True
                    break
    for name in sorted(reader):
        if name not in PAYLOAD:
            error(routines[name][0].where, "%s %s; add it to PAYLOAD in "
                  "tools/checkobjs.py with the number of bytes it reads"
                  % (name, reader[name]))
    checked = set()
    for name, size in PAYLOAD.items():
        rs = routines.get(name, [])
        if len(rs) != 1:
            error("tools/checkobjs.py", "PAYLOAD routine %s %s" % (name, "not found" if not rs
                                                                 else "is defined %d times" % len(rs)))
            continue
        r = rs[0]
        try:
            found = bytes_read(r) + sum(PAYLOAD.get(ref, 0) for ref, _ in edges(r) if ref in reader)
        except CheckError as e:
            errors.append(str(e))
            continue
        checked.add(name)
        if found != size:
            error(r.where, "%s reads %d object bytes, but PAYLOAD says %d" % (name, found, size))

    # Index is the loader's place in the data while it runs, so only the
    # reads above may change it in anything the loader calls.
    via = {}  # Routine -> how the loader reaches it, last step first
    todo = []

    def reach(name, path):
        for r in routines.get(name, []):
            if r not in via and counts(r.name):
                via[r] = path
                todo.append(r)

    for name, where in constructors:
        if name not in routines:
            error(where, "constructor %s not found in the --code sources" % name)
        reach(name, ["%s is the constructor at %s" % (name, where)])
    for r in routines.get(LOADER, []):
        for ref, how in edges(r):
            reach(ref, ["%s %s" % (LOADER, how)])
    while todo:
        r = todo.pop()
        for op, operand, where in r.stmts:
            if (op in WRITES and operand == CURSOR
                    and not (r.name in checked and op == "sty")):
                error(where, "%s changes %s, the loader's place in the object data "
                      "(%s)" % (r.name, CURSOR, "; ".join(via[r])))
        for ref, how in edges(r):
            reach(ref, ["%s %s" % (r.name, how)] + via[r])


def main():
    parser = argparse.ArgumentParser(description=__doc__.strip().splitlines()[0])
    parser.add_argument("areas", nargs="+", metavar="AREA_DIR")
    parser.add_argument("--code", nargs="+", required=True, metavar="SOURCE",
                        help="every assembly source and header linked into the game")
    args = parser.parse_args()
    routines = read_code([os.path.abspath(p) for p in args.code])
    sizes = routines.get("MapObjectPayloadSizes", [])
    skip_sizes = []
    if len(sizes) == 1:
        for op, operand, where in sizes[0].stmts:
            if op != ".db":
                error(where, "MapObjectPayloadSizes must contain only literal .db bytes")
            else:
                skip_sizes.extend(parse_value(v.strip()) for v in operand.split(","))
    if len(skip_sizes) != 8 or any(n is None or not 0 <= n <= 255 for n in skip_sizes):
        error("engine/renderer.asm", "MapObjectPayloadSizes must contain eight literal bytes")
        skip_sizes = [0] * 8
    rooms = 0
    constructors = []
    for d in args.areas:
        n, c = check_area(os.path.abspath(d.rstrip("/")), skip_sizes)
        rooms += n
        constructors += c
    check_code(routines, constructors)
    for e in dict.fromkeys(errors):
        print(e, file=sys.stderr)
    if errors:
        sys.exit(1)
    print("checkobjs: %d rooms OK" % rooms)


if __name__ == "__main__":
    main()
