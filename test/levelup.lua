-- NT-005: call the real level-up, damage and save/load routines. The fixture
-- starts in Building with the common player animations available to HurtPlayer.
return function(api)
    local check, log, cpu = api.check, api.log, api.cpu
    local rd, wr = memory.readbyte, memory.writebyte
    local find, call, word, putword, hexword = cpu.find, cpu.call, cpu.word, cpu.putword, cpu.hexword
    local function hex(v) return string.format('%02X', v) end
    local advance = find('CheckLevelAdvance', 'A5 ? 0A A8 B9 ? ? 38 E5 ? B9 ? ? E5 ? 30 ? 60 E6 ? A5 ? 18 69 08 85 ? A5 ? 18 65 ?')
    local level, xp, expfrac, defense = rd(advance + 1), rd(advance + 9), rd(advance + 21), rd(advance + 28)
    local stats = level - 2
    check(defense == stats + 4 and xp == stats + 5 and expfrac == stats + 7,
          'level-up symbols do not match the existing save layout')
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
end
