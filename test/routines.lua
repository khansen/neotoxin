-- Direct 6502 routine tests. Run after all screen/audio checkpoints: these
-- calls disable NMI/IRQ, replace the CPU stack and use $67F0-$68FF in WRAM.
-- Locators require a unique ROM signature and fail loudly after code changes.
return function(api)
    local check, step = api.check, api.step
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
                check(not result, 'ambiguous routine test signature: ' .. name)
                result = p
            end
        end
        check(result, 'routine test signature not found: ' .. name)
        return result
    end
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
        check(rd(0x67FF) == 0xA5, string.format('ROM routine $%04X did not return', address))
        check(rd(0x67F4) == 0xFF, 'ROM routine unbalanced the stack')
        calls = calls + 1
        return {a = rd(0x67F0), x = rd(0x67F1), y = rd(0x67F2), carry = rd(0x67F3) % 2}
    end
    return {word = word, putword = putword, hexword = hexword, find = find,
            call = call, calls = function() return calls end}
end
