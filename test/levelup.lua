-- NT-005/NT-006: call the real progression, damage and save/load routines. The fixture
-- starts in Building with the common player animations available to HurtPlayer.
return function(api)
    local check, log, cpu = api.check, api.log, api.cpu
    local rd, wr = memory.readbyte, memory.writebyte
    local find, call, word, putword, hexword = cpu.find, cpu.call, cpu.word, cpu.putword, cpu.hexword
    local function hex(v) return string.format('%02X', v) end
    local kill = find('enemy XP call chain', 'BC ' .. hexword(api.tables) ..
                      ' B9 ? ? 20 ? ? 20 ? ? 20 ? ? 20 ? ? A9 ? 20')
    local adjust, add, advance = word(kill + 7), word(kill + 10), word(kill + 13)
    local level, xp = rd(advance + 1), rd(add + 2)
    local stats = level - 2
    check(xp == stats + 5, 'level/XP symbols do not match the existing save layout')
    -- Remaining fields follow the unchanged save_stats layout.
    local expfrac, defense = stats + 7, stats + 4
    local HEALTH, HEALTH_FRAC, MAX_HEALTH = stats, stats + 1, stats + 3
    local MR_AREA, MR_LEVELUP = 4, 7
    local T, N = api.tables, 24
    local TYPE, ACTION, BLINK = 0, 2, 14
    local PLAYER_STAND, PLAYER_HURT = 0, 7
    local function set(field, slot, value) wr(T + field * N + slot, value) end

    local hit = find('CheckPlayerHit', '20 ? ? 90 ? BC ' .. hexword(T) ..
                     ' B9 ? ? A8 A9 00 85 ? A5 ' .. hex(HEALTH_FRAC) .. ' 38 E9 20')
    local collisions = find('CheckIfCollided', 'A4 ? 88 30 ? D9 ? ? D0 ? 60')
    local coll_count, coll_types = rd(collisions + 1), word(collisions + 6)
    local ppu_index = rd(find('SetHealthPal', 'A6 ? A9 3F 9D ? ? E8 A9 15 9D ? ? E8 A9 02') + 1)
    local saveptr = find('SetSavePtr', 'A5 ? 0A 0A 0A 0A 0A 0A 85 ? A9 00 2A 09 60 85 ? 60')
    local slot_number, data_ptr = rd(saveptr + 1), rd(saveptr + 9)
    local info = find('SaveGameInfo', '11 ' .. hexword(stats) .. ' 20 ? ? 0A ? ? 00')
    local save_prefix = '20 ' .. hexword(saveptr) .. ' A2 00 86 ? BD ' .. hexword(info) ..
        ' F0 ? 85 ? BD ' .. hexword(info + 1) .. ' 85 ? BD ' .. hexword(info + 2) ..
        ' 85 ? A0 00 84 ? A4 ? E6 ? B1 '
    local write_save = find('WriteSaveGame', save_prefix .. '? A4 ? E6 ? 91 ' .. hex(data_ptr))
    local load_save = find('LoadSaveGame', save_prefix .. hex(data_ptr) .. ' A4 ? E6 ? 91 ?')
    local blocks = {{stats, 17}, {word(info + 4), 32}, {word(info + 7), 10}}
    local fixture = savestate.create()
    savestate.save(fixture)
    local cases = 0
    local function pass(name) cases = cases + 1; log('OK   defense: ' .. name) end

    for _, case in ipairs({
        {name = 'ordinary level-up', level = 0, xp = 101, defense = 32, expected = 33},
        {name = 'level 19 to 20', level = 19, xp = 40001, defense = 222, expected = 242},
        {name = 'level 20 to 21', level = 20, xp = 45001, defense = 242, expected = 255},
        {name = 'just below cap', level = 20, xp = 45001, defense = 233, expected = 254},
        {name = 'exactly at cap', level = 20, xp = 45001, defense = 234, expected = 255},
        {name = 'one past cap', level = 20, xp = 45001, defense = 235, expected = 255},
        {name = 'already capped', level = 21, xp = 50001, defense = 255, expected = 255},
        {name = 'later level-up', level = 23, xp = 60001, defense = 255, expected = 255},
        {name = 'threshold not exceeded', level = 20, xp = 45000, defense = 242, expected = 242, stays = true},
    }) do
        savestate.load(fixture)
        wr(level, case.level); putword(xp, case.xp); wr(defense, case.defense)
        wr(expfrac, 32); wr(api.main, MR_AREA)
        call(advance)
        check(rd(defense) == case.expected,
              case.name .. ': defense=' .. rd(defense) .. ', expected ' .. case.expected)
        check(rd(level) == case.level + (case.stays and 0 or 1)
              and rd(expfrac) == (case.stays and 32 or 40)
              and rd(api.main) == (case.stays and MR_AREA or MR_LEVELUP)
              and word(xp) == case.xp, case.name .. ': unrelated progression changed')
        pass(case.name)
    end

    local function damage(enemy_type)
        set(TYPE, 1, enemy_type)
        set(ACTION, 0, PLAYER_STAND); set(BLINK, 0, 0)
        wr(coll_count, 1); wr(coll_types, 0) -- enemy collided with the player
        wr(ppu_index, 0) -- no NMI flush in a direct routine call
        call(hit, 0, 1)
        check(rd(T + ACTION * N) == PLAYER_HURT and rd(T + BLINK * N) == 75,
              'capped defense bypassed the normal hurt reaction')
    end
    savestate.load(fixture)
    wr(defense, 255); wr(HEALTH, 24); wr(MAX_HEALTH, 24); wr(HEALTH_FRAC, 255)
    for i = 1, 8 do
        damage(8) -- EnemyDamageTable[0] = 1
        check(rd(HEALTH) == (i < 8 and 24 or 23), 'wrong health during small hits at cap')
        check(rd(HEALTH_FRAC) == (i < 8 and 255 - i * 32 or 254),
              'wrong fractional damage during small hits at cap')
        check(rd(defense) == 255, 'damage changed defense')
    end
    pass('eight small hits at cap')
    savestate.load(fixture)
    wr(defense, 255); wr(HEALTH, 24); wr(MAX_HEALTH, 24); wr(HEALTH_FRAC, 255)
    damage(22) -- EnemyDamageTable[14] = 8
    check(rd(HEALTH) == 23 and rd(HEALTH_FRAC) == 254 and rd(defense) == 255,
          'large hit at cap differs from eight small hits')
    pass('large hit at cap')

    for _, slot in ipairs({0, 7}) do
        savestate.load(fixture)
        wr(level, 20); putword(xp, 45001); wr(defense, 242)
        call(advance) -- save a value produced by the fix, not a synthetic cap
        check(rd(defense) == 255, 'save fixture did not reach defense cap')
        wr(slot_number, slot)
        local base, payload, previous = 0x6000 + slot * 64, {}, {}
        for _, block in ipairs(blocks) do
            for i = 0, block[2] - 1 do payload[#payload + 1] = rd(block[1] + i) end
        end
        for i = 0, 63 do wr(base + i, 0xA5) end
        for i = 0, 511 do previous[i] = rd(0x6000 + i) end
        call(write_save)
        local sum = 0
        for i, b in ipairs(payload) do
            check(rd(base + i - 1) == b, 'save changed payload byte ' .. (i - 1))
            sum = sum + b
        end
        check(rd(base + 4) == 255 and word(base + 60) == sum,
              'capped defense or checksum has the wrong save encoding')
        for i = 0, 511 do
            local offset = i - slot * 64
            if offset < 0 or offset > 63 or offset == 59 or offset >= 62 then
                check(rd(0x6000 + i) == previous[i], 'save changed another slot or an unused byte')
            end
        end
        for _, block in ipairs(blocks) do
            for i = 0, block[2] - 1 do wr(block[1] + i, 0x5A) end
        end
        call(load_save) -- the game verifies the original 64-byte format's checksum
        local pos = 1
        for _, block in ipairs(blocks) do
            for i = 0, block[2] - 1 do
                check(rd(block[1] + i) == payload[pos], 'load changed payload byte ' .. (pos - 1))
                pos = pos + 1
            end
        end
        check(rd(defense) == 255 and rd(level) == 21, 'load did not restore capped defense')
        pass('save/load at cap, slot ' .. slot)
    end
    log(string.format('OK   %d defense cases (%d ROM calls)', cases, cpu.calls()))

    -- NT-006: exercise unsigned arithmetic and guard the ROM table reads.
    local threshold_read = find('advancement threshold read',
        '0A A8 B9 ? ? 38 E5 ' .. hex(xp) .. ' B9 ? ? E5 ' .. hex(xp + 1), advance, advance + 48)
    local thresholds = word(threshold_read + 3)
    check(word(thresholds + 48) == 65000, 'final XP threshold changed')
    local xp_cases = 0
    local function xp_pass(name) xp_cases = xp_cases + 1; log('OK   progression: ' .. name) end
    local function check_advance_reads(expected_level)
        local reads = {}
        memory.registerread(thresholds, 256, function(address) reads[#reads + 1] = address end)
        call(advance)
        memory.registerread(thresholds, 256, nil)
        if expected_level >= 25 then
            check(#reads == 0, 'capped/invalid level read the threshold table')
        else
            check(#reads == 2 and reads[1] == thresholds + 2 * expected_level
                  and reads[2] == thresholds + 2 * expected_level + 1,
                  'advancement read outside the selected threshold')
        end
    end
    for _, case in ipairs({
        {0, 100, false}, {0, 101, true}, {0, 32767, true}, {0, 32768, true},
        {0, 40000, true}, {18, 0, false}, {18, 32767, false}, {18, 32768, false},
        {18, 35000, false}, {18, 35001, true}, {24, 65000, false}, {24, 65001, true},
        {25, 65535, false}, {25, 514, false}, {26, 771, false},
        {128, 65535, false}, {255, 65535, false},
    }) do
        savestate.load(fixture)
        wr(level, case[1]); putword(xp, case[2]); wr(defense, 255)
        wr(expfrac, 32); wr(api.main, MR_AREA)
        check_advance_reads(case[1])
        check(rd(level) == case[1] + (case[3] and 1 or 0)
              and rd(api.main) == (case[3] and MR_LEVELUP or MR_AREA)
              and rd(expfrac) == (case[3] and 40 or 32),
              string.format('wrong advancement at level %d, XP %d', case[1], case[2]))
        check(word(xp) == case[2] and rd(defense) == 255, 'advancement changed XP or capped defense')
        xp_pass(string.format('level %d, XP %d', case[1], case[2]))
    end
    for _, case in ipairs({
        {0, 0}, {0, 255}, {255, 1}, {32767, 1}, {65280, 255},
        {65534, 1}, {65534, 2}, {65535, 0}, {65535, 1}, {65535, 255}, {65500, 255},
    }) do
        savestate.load(fixture)
        putword(xp, case[1]); wr(level, 25); wr(expfrac, 32); wr(defense, 255)
        local result = call(add, case[2], 9, 17)
        check(word(xp) == math.min(65535, case[1] + case[2]),
              string.format('XP %d + %d became %d', case[1], case[2], word(xp)))
        check(result.x == 9 and result.y == 17 and rd(level) == 25
              and rd(expfrac) == 32 and rd(defense) == 255, 'XP addition changed unrelated state')
        xp_pass(string.format('XP %d + %d', case[1], case[2]))
    end
    savestate.load(fixture)
    wr(level, 25); putword(xp, 65530); wr(expfrac, 32); wr(defense, 255); wr(api.main, MR_AREA)
    for i = 1, 10 do
        -- Same three calls as an enemy kill; each raw reward is 50 XP.
        local gain = call(adjust, 50, 1)
        call(add, gain.a, 1)
        check_advance_reads(25)
        check(word(xp) == 65535 and rd(level) == 25 and rd(defense) == 255
              and rd(api.main) == MR_AREA, 'continued kills wrapped XP or advanced past the cap')
    end
    xp_pass('ten rewards at the cap')

    for _, case in ipairs({{25, 65535}, {26, 771}, {255, 0}, {18, 0}}) do
        savestate.load(fixture)
        wr(level, case[1]); putword(xp, case[2]); wr(defense, 255); wr(expfrac, 32)
        wr(slot_number, 2)
        call(write_save)
        local saved = {}
        for i = 0, 63 do saved[i] = rd(0x6080 + i) end
        wr(level, 0); putword(xp, 0); wr(defense, 0)
        call(load_save)
        local expected_level = math.min(case[1], 25)
        check(rd(level) == expected_level and word(xp) == case[2] and rd(defense) == 255,
              'legacy/capped save did not load with a bounded level')
        for i = 0, 63 do
            check(rd(0x6080 + i) == saved[i], 'loading normalized the stored save before an explicit save')
        end
        wr(api.main, MR_AREA)
        check_advance_reads(expected_level)
        check(rd(level) == expected_level and rd(api.main) == MR_AREA,
              'wrapped/inconsistent XP triggered a spurious level-up after loading')
        call(write_save); wr(level, 0); call(load_save)
        check(rd(level) == expected_level and word(xp) == case[2], 'normalized save did not round-trip')
        xp_pass(string.format('save/reload level %d, XP %d', case[1], case[2]))
    end
    log(string.format('OK   %d XP/level cases', xp_cases))
    -- The gameplay status tests count execution of each table-read instruction
    -- (rather than reads of adjacent data used by other engine routines).
    local status_read = find('status threshold read', '0A A8 B9 ' .. hexword(thresholds) ..
        ' 38 E5 ' .. hex(xp) .. ' 85 ? B9 ' .. hexword(thresholds + 1) .. ' E5 ' .. hex(xp + 1) .. ' 85 ?')
    return {level = level, xp = xp, defense = defense, status_reads = {status_read + 2, status_read + 10}}
end
