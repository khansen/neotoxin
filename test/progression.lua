-- Controller-driven NT-006 checks. Each fixture loads a valid save through the
-- normal menus; the two kill cases reuse Scenario 9's AcidZombie encounter.
return function(api)
    local check, log, step, tap, symbols = api.check, api.log, api.step, api.tap, api.symbols
    local rd = memory.readbyte
    local function xp() return rd(symbols.xp) + 256 * rd(symbols.xp + 1) end
    local function text_at(address, text)
        for i = 1, #text do
            local c = text:byte(i)
            local tile = c >= 48 and c <= 57 and (0x80 + c - 48) or (0x8A + c - 65)
            check(ppu.readbyte(address + i - 1) == tile,
                  string.format('status text at $%04X is not %s', address, text))
        end
    end
    for _, case in ipairs({
        {name = 'final_level', level = 24, xp = 65000, kill = true, advances = true,
         expected_level = 25, expected_xp = 65002, next = 'MAX'},
        {name = 'capped_kill', level = 25, xp = 65535, kill = true,
         expected_level = 25, expected_xp = 65535, next = 'MAX'},
        {name = 'legacy_level', level = 26, xp = 771,
         expected_level = 25, expected_xp = 771, next = 'MAX'},
        {name = 'legacy_wrapped', level = 255, xp = 0,
         expected_level = 25, expected_xp = 0, next = 'MAX'},
        {name = 'xp_ahead', level = 0, xp = 40000,
         expected_level = 0, expected_xp = 40000, next = '0'},
        {name = 'xp_behind', level = 18, xp = 0,
         expected_level = 18, expected_xp = 0, next = '35000'},
    }) do
        api.power_on(); step(90)
        api.save(0, case.kill and 0 or 3, 0, case.kill and 18 or 0, 0,
                 {level = case.level, exp = case.xp, defense = 255, flags = {[0] = 2}})
        tap('start', 2, 120); tap('start', 2, 30); tap('start', 2, 120)
        check(rd(api.main) == 4 and rd(symbols.level) == math.min(case.level, 25),
              case.name .. ': loaded level is not bounded')
        if case.kill then
            step(20, {left = true})
            tap('B', 2, 15); tap('B', 2, 15); tap('B', 2, 35)
            check(rd(api.main) == (case.advances and 8 or 4),
                  case.name .. ': wrong main routine after killing the enemy')
            step(170)
        end
        check(rd(symbols.level) == case.expected_level and xp() == case.expected_xp,
              case.name .. ': wrong level/XP after the encounter')
        local reads = 0
        for _, address in ipairs(symbols.status_reads) do
            memory.registerexec(address, function() reads = reads + 1 end)
        end
        tap('start', 2, 80)
        for _, address in ipairs(symbols.status_reads) do memory.registerexec(address, nil) end
        check(rd(api.main) == 6, case.name .. ': status screen did not open')
        check(reads == (case.expected_level == 25 and 0 or 2),
              case.name .. ': status screen read an invalid threshold')
        text_at(0x220E, tostring(case.expected_level))
        text_at(0x226C, tostring(case.expected_xp))
        text_at(0x21AF, '255')
        text_at(0x22AC, case.next)
        api.shot('progression_' .. case.name)
        tap('start', 2, 80)
        check(rd(api.main) == 4 and rd(symbols.level) == case.expected_level,
              case.name .. ': failed to resume gameplay')
        log('OK   progression screen: ' .. case.name)
    end
    log('OK   6 progression gameplay cases')
end
