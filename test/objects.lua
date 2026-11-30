-- Controlled NT-004 tests, run after the screen/audio scenarios. Each call
-- executes the ROM routine on the emulated 6502, with NMI/IRQ disabled and a
-- private WRAM trampoline. Savestates isolate the fixtures from one another.
-- Routine signatures are checked for uniqueness; a code-layout change must
-- update these locators rather than accidentally exercising another routine.
return function(api)
    local check, log, step = api.check, api.log, api.step
    local rd, wr = memory.readbyte, memory.writebyte
    local function word(p) return rd(p) + 256 * rd(p + 1) end
    local function putword(p, v) wr(p, v % 256); wr(p + 1, math.floor(v / 256)) end
    local function hexword(v) return string.format('%02X %02X', v % 256, math.floor(v / 256)) end
    local function find(name, text, first, last)
        local bytes = {}
        for token in text:gmatch('%S+') do bytes[#bytes + 1] = tonumber(token, 16) or false end
        local result
        for p = first or 0xC000, (last or 0xFFFF) - #bytes + 1 do
            local matches = true
            for i, v in ipairs(bytes) do
                if v and rd(p + i - 1) ~= v then matches = false; break end
            end
            if matches then
                check(not result, 'ambiguous object test signature: ' .. name)
                result = p
            end
        end
        check(result, 'object test signature not found: ' .. name)
        return result
    end
    local T, N = api.tables, 24
    local TYPE, STATE, ACTION, FLAG = 0, 1, 2, 16
    local OE_PLAYERSTAND, OE_PLAYERJUMP, OE_IDLE = 0, 2, 16
    local OE_BOSS0STARTUP, OE_BOSS0MAIN = 21, 22
    local OE_BOSS1STARTUP, OE_BOSS1MAIN = 22, 23
    local SAVED_PLAYER_ACTION = 0x7FFE
    local OT_PROJECTILE, OT_MANUALWARP, OT_ITEM, OT_NPC, OT_DOOR = 1, 2, 4, 5, 7
    local function obj(t, slot) return rd(T + t * N + slot) end
    local function set(t, slot, value) wr(T + t * N + slot, value) end
    local alloc = find('FindObjSlot', '48 A2 17 BD ' .. hexword(T) .. ' 30 ? CA D0')
    local spawn_tail = find('SpawnObject body', 'E6 ? 98 9D ' .. hexword(T) .. ' 68 48 A8 20')
    local spawn = spawn_tail - (rd(spawn_tail - 2) == 0xB0 and 7 or 5)
    check(rd(spawn) == 0x8A and word(spawn + 3) == alloc, 'SpawnObject entry not found')
    local door = find('LoadBlockingDoor', '48 29 0F 85 ? 68 4A 4A 4A 4A 85 ? 8A 48 20 ' .. hexword(alloc))
    local loader = find('HSGE_LoadObjects', 'C5 ? B0 ? C4 ? B0 ? 85 ? 84 ? 20 ? ? 85 ? 0A A8 B1 ? 85 ? C8 B1 ? 85 ? A0 40 84 ?')
    local width, height, map, index = rd(loader + 1), rd(loader + 5), rd(loader + 20), rd(loader + 31)
    local fire = find('CheckFire', 'A9 40 25 ? F0 ? A5 ? C9 03 B0 ? A5 ? C9 17 B0')
    local joy_first, projectiles, count = rd(fire + 3), rd(fire + 7), rd(fire + 13)
    local flags = word(find('GetStatusFlag', '48 4A 4A 4A A8 B9 ? ? 85 ? 68 29 07 A8 A5') + 6)
    local boss0_body = find('Boss0Startup doors', 'A9 10 A0 61 20 ' .. hexword(door) ..
                           ' A9 11 A0 6E 20 ' .. hexword(door), 0x8000, 0xBFFF)
    local boss0_start = boss0_body
    if rd(boss0_body - 10) == 0x20 and rd(boss0_body - 7) == 0xC9
            and rd(boss0_body - 6) == 2 then boss0_start = boss0_body - 10 end
    local boss1_start = find('Boss1Startup', 'A9 11 A0 8E 20 ' .. hexword(door), 0x8000, 0xBFFF)
    -- The last gameplay scenario leaves the Building bank mapped. Boss 0/1 and
    -- their startup routines share that bank, and all three use common doors.
    local fixture = savestate.create()
    savestate.save(fixture)
    local calls = 0
    local function call(address, a, x, y)
        -- Reset the stack for each direct call and save registers/flags at $67F0.
        local code = {0x78, 0xA2, 0xFF, 0x9A, 0xA9, 0, 0x8D, 0, 0x20,
                      0x8D, 1, 0x20, 0x8D, 0, 0xE0,
                      0xA9, a or 0, 0xA2, x or 0, 0xA0, y or 0,
                      0x20, address % 256, math.floor(address / 256),
                      0x08, 0x8D, 0xF0, 0x67, 0x8E, 0xF1, 0x67, 0x8C, 0xF2, 0x67,
                      0x68, 0x8D, 0xF3, 0x67, 0xBA, 0x8E, 0xF4, 0x67,
                      0xA9, 0xA5, 0x8D, 0xFF, 0x67}
        local stop = 0x6800 + #code
        code[#code + 1] = 0x4C; code[#code + 1] = stop % 256
        code[#code + 1] = math.floor(stop / 256)
        for i, b in ipairs(code) do wr(0x6800 + i - 1, b) end
        wr(0x67FF, 0)
        memory.setregister('pc', 0x6800)
        step(1)
        check(rd(0x67FF) == 0xA5, string.format('object routine $%04X did not return', address))
        check(rd(0x67F4) == 0xFF, 'object routine unbalanced the stack')
        calls = calls + 1
        return {a = rd(0x67F0), x = rd(0x67F1), y = rd(0x67F2), carry = rd(0x67F3) % 2}
    end
    local function reset(occupied)
        savestate.load(fixture)
        for slot = 1, N - 1 do
            for field = 0, 30 do set(field, slot, 0) end
            set(TYPE, slot, slot < occupied and 3 or 0x80)
            set(STATE, slot, slot < occupied and 0x40 or 0x80)
        end
        wr(count, occupied); wr(projectiles, 0)
        wr(flags + 10, 0) -- synthetic persistent flag 80
    end
    local function snapshot()
        local b = {}
        for i = 0, 31 * N - 1 do b[i] = rd(T + i) end
        return b
    end
    local function unchanged(before, except)
        for i = 0, 31 * N - 1 do
            check(i % N == except or rd(T + i) == before[i],
                  'object changed unexpectedly: slot ' .. (i % N) .. ', field ' .. math.floor(i / N))
        end
    end
    local function count_is(expected)
        local active = 0
        for slot = 0, N - 1 do if obj(TYPE, slot) < 0x80 then active = active + 1 end end
        check(rd(count) == expected and active == expected,
              'object count differs: stored ' .. rd(count) .. ', active ' .. active .. ', expected ' .. expected)
    end
    local cases = 0
    local function pass(name) cases = cases + 1; log('OK   object allocation: ' .. name) end

    reset(24)
    local before = snapshot()
    local result = call(alloc, 0x5A, 9, 0xA6)
    check(result.carry == 1 and result.x == 0xFF and result.a == 0x5A and result.y == 0xA6,
          'full allocator did not report failure while preserving A/Y')
    unchanged(before); count_is(24); pass('full allocator')
    for _, slot in ipairs({1, 12, 23}) do
        reset(24); set(TYPE, slot, 0x80); wr(count, 23)
        before = snapshot(); result = call(alloc, 0x5A, 9, 0xA6)
        check(result.carry == 0 and result.x == slot and result.a == 0x5A and result.y == 0xA6,
              'allocator did not find free slot ' .. slot)
        unchanged(before); count_is(23)
    end
    pass('free slots at both ends and middle')

    for _, t in ipairs({OT_PROJECTILE, 8, 10}) do
        reset(24); before = snapshot(); result = call(spawn, 0, 9, t)
        check(result.carry == 1 and result.x == 9, 'full spawn lost failure or caller X')
        unchanged(before); count_is(24); check(rd(projectiles) == 0, 'failed spawn changed projectile count')
    end
    pass('full projectile and enemy spawns')
    reset(24); wr(count, 1); before = snapshot()
    wr(joy_first, 0x40); call(fire)
    unchanged(before)
    check(rd(count) == 1 and rd(projectiles) == 0, 'failed shot changed a counter')
    pass('failed shot with stale count')
    reset(23); before = snapshot(); wr(joy_first, 0x40); call(fire)
    -- CheckFire intentionally reserves one slot at ObjCount=23.
    unchanged(before); count_is(23); check(rd(projectiles) == 0, 'shot consumed reserved slot')
    pass('projectile reserve')
    reset(22); wr(joy_first, 0x40); call(fire)
    count_is(23); check(rd(projectiles) == 1 and obj(TYPE, 23) == OT_PROJECTILE, 'successful shot was not counted')
    pass('successful shot')
    reset(24); before = snapshot(); result = call(door, 0x11, 9, 0x6E)
    check(result.carry == 1 and result.x == 9, 'full door spawn lost failure or caller X')
    unchanged(before); count_is(24); pass('full door spawn')
    set(TYPE, 23, 0x80); wr(count, 23)
    result = call(spawn, 0, 0, OT_PROJECTILE)
    check(result.carry == 0 and result.x == 0 and obj(TYPE, 23) == OT_PROJECTILE, 'freed slot was not reused')
    count_is(24); unchanged(before, 23); pass('reuse after allocation failure')

    -- These are valid records, including $FE callbacks as sentinels. Seeing the
    -- callback AND the final Index verifies that skipped payload bytes were not
    -- mistaken for another object or an early $FF terminator.
    local function records(bytes)
        putword(map, 0x6900); putword(0x6900, 0x6A00)
        wr(width, 1); wr(height, 1)
        for i = 0, 255 do wr(0x6A00 + i, 0) end
        local data = {}
        for _, b in ipairs(bytes) do data[#data + 1] = b end
        for _, b in ipairs({0xFE, 0x6B, 0, 0xFF}) do data[#data + 1] = b end
        for i, b in ipairs(data) do wr(0x6A40 + i - 1, b) end
        -- Callback increments a marker and returns without touching Index.
        for i, b in ipairs({0xEE, 0xFE, 0x67, 0x60}) do wr(0x6B00 + i - 1, b) end
        wr(0x67FE, 0)
        call(loader, 0, 0, 0)
        check(rd(0x67FE) == 1 and rd(index) == 64 + #data - 1,
              'loader lost record alignment (marker=' .. rd(0x67FE) .. ', Index=' .. rd(index) .. ')')
    end
    for _, flagged in ipairs({false, true}) do
        for _, t in ipairs({OT_ITEM, OT_NPC}) do
            reset(21); before = snapshot()
            local data = flagged and {t + 0x80, 80, 0x45} or {t, 0x45}
            local payload = t == OT_ITEM and {0} or {0x40, 0x6B, 6}
            for _, b in ipairs(payload) do data[#data + 1] = b end
            records(data); unchanged(before); count_is(21)
            pass((flagged and 'flagged ' or '') .. 'capacity skip, type ' .. t)
        end
    end
    for _, t in ipairs({2, 3, OT_ITEM, OT_NPC}) do
        reset(1); wr(flags + 10, 1); before = snapshot()
        local data = {t + 0x80, 80, 0x45}
        local payload = t == OT_ITEM and {0} or (t == OT_NPC and {0x40, 0x6B, 6} or {0, 0})
        for _, b in ipairs(payload) do data[#data + 1] = b end
        records(data); unchanged(before); count_is(1); pass('collected flag skip, type ' .. t)
    end
    reset(24); before = snapshot(); records({OT_MANUALWARP, 0x45, 0, 0})
    unchanged(before); count_is(24); pass('full table with no eviction candidate')
    reset(21); set(TYPE, 20, OT_DOOR); before = snapshot()
    records({OT_MANUALWARP, 0x45, 0, 0})
    unchanged(before); count_is(21); pass('priority load preserves a boss door')
    for _, flagged in ipairs({false, true}) do
        reset(21); set(TYPE, 20, OT_ITEM); before = snapshot()
        local data = flagged and {0x82, 80, 0x45, 0, 0} or {2, 0x45, 0, 0}
        records(data); count_is(21); unchanged(before, 20)
        check(obj(TYPE, 20) == OT_MANUALWARP and obj(FLAG, 20) == (flagged and 80 or 0),
              'priority replacement has wrong type or flag')
        pass((flagged and 'flagged ' or '') .. 'priority eviction')
    end
    reset(1); records({0x82, 80, 0x45, 0, 0}); count_is(2)
    check(obj(TYPE, 23) == OT_MANUALWARP and obj(FLAG, 23) == 80, 'unset flag did not load normally')
    pass('unset flag loads normally')

    reset(1); wr(flags + 10, 1)
    records({0x84, 80, 0x45, 0, 0x85, 80, 0x45, 0x40, 0x6B, 6,
             OT_MANUALWARP, 0x45, 0, 0})
    count_is(2); check(obj(TYPE, 23) == OT_MANUALWARP, 'following warp did not load')
    pass('load after two collected records')
    reset(21); set(TYPE, 20, OT_ITEM)
    records({OT_ITEM, 0x45, 0, OT_NPC, 0x45, 0x40, 0x6B, 6,
             OT_MANUALWARP, 0x45, 0, 0})
    count_is(21); check(obj(TYPE, 20) == OT_MANUALWARP, 'following priority warp did not load')
    pass('load after two capacity skips')
    reset(24); before = snapshot(); records({0x84, 80, 0x45, 0})
    unchanged(before); count_is(24); pass('flagged record in a completely full table')

    -- Boss 0 must acquire both doors before beginning, without accumulating
    -- duplicate doors on retries. A shortage leaves player control enabled.
    for _, occupied in ipairs({24, 23}) do
        reset(occupied); set(ACTION, 9, OE_BOSS0STARTUP) -- OE_BOSS0STARTUP
        wr(SAVED_PLAYER_ACTION, OE_PLAYERSTAND) -- SavedPlayerAction (ProgramControl normally writes this)
        set(ACTION, 0, OE_IDLE)
        before = snapshot(); before[ACTION * N] = OE_PLAYERSTAND
        call(boss0_start, 0, 9)
        unchanged(before); count_is(occupied)
        check(obj(ACTION, 9) == OE_BOSS0STARTUP, 'Boss 0 started without both doors')
        pass('Boss 0 waits with ' .. (24 - occupied) .. ' free slots')
    end
    reset(23); set(ACTION, 9, OE_BOSS0STARTUP); wr(SAVED_PLAYER_ACTION, OE_PLAYERSTAND)
    set(ACTION, 0, OE_PLAYERJUMP)
    before = snapshot(); call(boss0_start, 0, 9); unchanged(before)
    set(TYPE, 22, 0x80); wr(count, 22)
    call(boss0_start, 0, 9)
    count_is(24)
    check(obj(TYPE, 22) == OT_DOOR and obj(TYPE, 23) == OT_DOOR and obj(ACTION, 9) == OE_BOSS0MAIN
          and obj(ACTION, 0) == OE_PLAYERJUMP,
          'Boss 0 retry did not create exactly two doors and begin')
    pass('Boss 0 retries after space is freed')
    reset(24); set(ACTION, 9, OE_BOSS1STARTUP); wr(SAVED_PLAYER_ACTION, OE_PLAYERSTAND)
    set(ACTION, 0, OE_IDLE)
    before = snapshot(); before[ACTION * N] = OE_PLAYERSTAND
    call(boss1_start, 0, 9)
    unchanged(before); count_is(24); pass('Boss 1 waits for its door')
    set(ACTION, 0, OE_PLAYERJUMP)
    before = snapshot(); call(boss1_start, 0, 9); unchanged(before)
    set(TYPE, 23, 0x80); wr(count, 23); call(boss1_start, 0, 9)
    count_is(24); check(obj(TYPE, 23) == OT_DOOR and obj(ACTION, 9) == OE_BOSS1MAIN
                       and obj(ACTION, 0) == OE_PLAYERJUMP, 'Boss 1 did not retry')
    pass('Boss 1 retries after space is freed')
    log(string.format('OK   %d object allocation cases (%d ROM calls)', cases, calls))
end
