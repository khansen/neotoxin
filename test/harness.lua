-- Behaviour test harness for NeoToxin (runs inside FCEUX via --loadlua).
-- Replays deterministic input sessions across Title, Music Player, Select Game,
-- Enter Name, Intro Cutscene, Building, Status Screen, NPC Dialog, Save/Reload,
-- Base, City Ruins (including the 827-frame recorded demo input stream from
-- data/demo.dat), the Boss 0 fight, Title Attract-Mode Demo (two loops),
-- Power Plant, the Boss 1 area, Level-Up, Game Over & Continue, Save Point
-- Terminal, the End Credits Scroller, the Building sections entered from City
-- Ruins, and Boss 0's closed doors, verifying 256x240 screen hashes and the APU
-- sound register writes at each checkpoint. Simultaneous jump inputs also have
-- state assertions under low and high ceilings and at a manual doorway. Health
-- pickups are checked for correct lifetime, removal, health and slot reuse.
-- Controlled ROM tests then check allocation, map-record skipping and defense
-- at its cap, including damage and save/load behavior. XP/level boundaries
-- also have controlled cases, real kills and status-screen tile checks.
--
-- Independent gameplay scenarios start with emu.poweron() rather than
-- emu.softreset(): a soft reset keeps the CPU/PPU phase left behind by the
-- previous scenario, so a change in one scenario could alter the IRQ timing
-- (see hash_gd) of every later one. Battery-backed WRAM survives a power cycle.

emu.speedmode("turbo")

local script_path = debug.getinfo(1, "S").source:sub(2)
local test_dir = script_path:match("^(.*)/[^/]+$") or "."
local root_dir = test_dir:match("^(.*)/[^/]+$") or "."

local LOG_PATH = os.getenv("NEOTOXIN_TEST_LOG") or "/tmp/neotoxin_test.log"
local MODE = os.getenv("NEOTOXIN_TEST_MODE") or "verify" -- "verify" or "record"
local EXPECTED_PATH = test_dir .. "/expected_hashes.txt"
local DEMO_PATH = root_dir .. "/data/demo.dat"
local SHOT_DIR = os.getenv("NEOTOXIN_SHOT_DIR") -- if set, save each checkpoint as <id>.ppm

local out = io.open(LOG_PATH, "w")
local function log(s)
    if out then
        out:write(s .. "\n")
        out:flush()
    end
end

-- One line per checkpoint as it is taken, with the emulated frame number and
-- the wall-clock time, so a run that stalls or slows down shows where.
local progress = io.open(LOG_PATH .. ".progress", "w")
local function note_progress(what)
    if progress then
        progress:write(string.format("%s frame=%d time=%d\n", what, emu.framecount(), os.time()))
        progress:flush()
    end
end
note_progress("start")

local function finish()
    if out then
        out:flush()
        out:close()
        out = nil
    end
    -- Idle until test/run_test.sh sees the final PASS/FAIL line and kills
    -- FCEUX. Exiting from here (os.exit) races FCEUX's GUI thread and crashes.
    while true do
        emu.frameadvance()
    end
end

local report -- compares/records the checkpoints and finishes; defined below

-- Stops the run if a RAM/WRAM state check fails, still reporting the
-- checkpoints taken up to that point.
local function check_state(cond, msg)
    if not cond then
        report(tostring(msg))
    end
end

local function hash_gd(s, mode)
    if not s then return "nil" end
    local h1 = 5381
    local h2 = 0
    local mod1 = 4294967291
    local mod2 = 4294967279
    for y = 0, 239 do
        -- Scanlines 231-232 are never hashed: in Area2D and the status screen
        -- fade, the MMC3 IRQ (IRQCount = 231) runs IRQScreenOff, which turns
        -- rendering off mid-scanline at a dot that depends on IRQ latency,
        -- i.e. on whichever instruction the main loop happened to be
        -- executing. Any change to code timing would otherwise flip a few
        -- pixels there.
        local skip_row = (y == 231 or y == 232)
            or (mode == "title_static" and y >= 175 and y <= 214)
        if not skip_row then
            local row_off = 12 + y * 1024
            for x = 0, 255 do
                -- On title_boot, TitleWaveLoop (114 CPU cycles = 342 PPU dots/scanline)
                -- writes PPUScroll ($2005) mid-scanline around X=115..155 on scanlines 175..214
                -- after a 7-cycle $2002 poll loop, so the exact transition dot within X=110..160
                -- jitters with sub-scanline CPU phase.
                if not (mode == "title_wave" and y >= 175 and y <= 214 and x >= 110 and x <= 160) then
                    local i = row_off + x * 4
                    local r, g, b = s:byte(i + 1, i + 3)
                    local v = r * 65536 + g * 256 + b + 1
                    h1 = (h1 * 33 + v) % mod1
                    h2 = (h2 * 131 + v) % mod2
                end
            end
        end
    end
    return string.format("%08x%08x", h1, h2)
end

-- Writes the screenshot as a binary PPM (P6) image.
local function save_ppm(s, path)
    local f = io.open(path, "wb")
    if not f then
        log("WARN: cannot write " .. path)
        return
    end
    f:write("P6\n256 240\n255\n")
    for y = 0, 239 do
        local row = {}
        local row_off = 12 + y * 1024
        for x = 0, 255 do
            local i = row_off + x * 4
            row[x + 1] = s:sub(i + 1, i + 3)
        end
        f:write(table.concat(row))
    end
    f:close()
end

-- Hash of the writes to the APU's sound registers ($4000-$4013, $4015, $4017;
-- not $4014 sprite DMA or $4016 joypad strobe) since the previous checkpoint,
-- each with the number of frames since that checkpoint, so that a change in
-- timing shows too. FCEUX runs with sound off, so this is what covers the
-- music and sound effect engine. The DMC fetches its sample bytes itself, so
-- a write to $4015 that starts the DMC also adds the bytes it will play.
local apu_h1, apu_h2, apu_frame0 = 5381, 0, 0
local dmc_addr, dmc_len = 0, 0
local dmc_sample_hashes = {}
local function apu_add(v)
    apu_h1 = (apu_h1 * 33 + v) % 4294967291
    apu_h2 = (apu_h2 * 131 + v) % 4294967279
end
-- The samples are at $C000-$FFFF, in the fixed bank, so each one only needs
-- to be hashed once.
local function dmc_sample_hash()
    local key = dmc_addr * 256 + dmc_len
    local h = dmc_sample_hashes[key]
    if not h then
        h = 0
        local start = 0xC000 + dmc_addr * 64
        for i = 0, dmc_len * 16 do
            h = (h * 257 + memory.readbyte(start + i) + 1) % 4294967291
        end
        dmc_sample_hashes[key] = h
    end
    return h
end
memory.registerwrite(0x4000, 0x18, function(addr, size, value)
    if addr == 0x4014 or addr == 0x4016 then
        return
    end
    if addr == 0x4012 then
        dmc_addr = value
    elseif addr == 0x4013 then
        dmc_len = value
    end
    apu_add((emu.framecount() - apu_frame0) * 65536 + (addr - 0x4000) * 256 + value + 1)
    if addr == 0x4015 and value % 32 >= 16 then
        apu_add(dmc_sample_hash())
    end
end)

local checkpoints = {}
local function checkpoint(id)
    local gd = gui.gdscreenshot()
    local mode = nil
    if id == "title_boot" then
        mode = "title_wave"
    elseif id == "title_from_music" or id == "attract_demo_exit" then
        mode = "title_static"
    end
    local hash = hash_gd(gd, mode)
    table.insert(checkpoints, {id = id, hash = hash})
    table.insert(checkpoints, {id = id .. ".apu", hash = string.format("%08x%08x", apu_h1, apu_h2)})
    apu_h1, apu_h2, apu_frame0 = 5381, 0, emu.framecount()
    note_progress(id)
    if SHOT_DIR then
        save_ppm(gd, SHOT_DIR .. "/" .. id .. ".ppm")
    end
end

-- Power-cycles the console, as every scenario after the first starts. FCEUX
-- restarts its frame counter at 0, so the sound hash's frame numbers start
-- again too; otherwise the first checkpoint of a scenario would depend on how
-- many frames the previous one ran.
local function power_on()
    emu.poweron()
    apu_frame0 = 0
end

-- In record mode, writes the checkpoint hashes to test/expected_hashes.txt.
-- Otherwise compares them with that file; a checkpoint listed there but never
-- taken is a failure too. Ends with one PASS:/FAIL: line, which run_test.sh
-- waits for. abort_msg is set when a state check stopped the run early.
report = function(abort_msg)
    if MODE == "record" then
        if abort_msg then
            log("FAIL: " .. abort_msg .. " (nothing recorded)")
            finish()
        end
        local ef = assert(io.open(EXPECTED_PATH, "w"))
        for _, cp in ipairs(checkpoints) do
            ef:write(string.format("%-24s %s\n", cp.id, cp.hash))
            log(string.format("RECORD %-24s %s", cp.id, cp.hash))
        end
        ef:close()
        log(string.format("PASS: recorded %d checkpoints to %s", #checkpoints, EXPECTED_PATH))
        finish()
    end

    local ef = io.open(EXPECTED_PATH, "r")
    if not ef then
        log("FAIL: missing " .. EXPECTED_PATH)
        finish()
    end
    local expected, expected_order = {}, {}
    for line in ef:lines() do
        local id, h = line:match("^(%S+)%s+(%S+)$")
        if id and h then
            expected[id] = h
            table.insert(expected_order, id)
        end
    end
    ef:close()

    local failures, total, taken = 0, 0, {}
    for _, cp in ipairs(checkpoints) do
        local exp = expected[cp.id]
        taken[cp.id] = true
        total = total + 1
        if exp == cp.hash then
            log(string.format("OK   %-24s %s", cp.id, cp.hash))
        else
            log(string.format("FAIL %-24s expected=%s actual=%s", cp.id, tostring(exp), cp.hash))
            failures = failures + 1
        end
    end
    if abort_msg then
        log(string.format("FAIL: %s (stopped after %d checkpoints, %d mismatched)",
                          abort_msg, #checkpoints, failures))
        finish()
    end
    for _, id in ipairs(expected_order) do
        if not taken[id] then
            log(string.format("FAIL %-24s expected=%s but never taken", id, expected[id]))
            failures = failures + 1
            total = total + 1
        end
    end
    if failures == 0 then
        log(string.format("PASS: all %d checkpoints matched", total))
    else
        log(string.format("FAIL: %d/%d checkpoints mismatched or missing", failures, total))
    end
    finish()
end

local function step(n, btns)
    for i = 1, n do
        if btns then
            joypad.set(1, btns)
        else
            joypad.set(1, {})
        end
        emu.frameadvance()
    end
end

local function tap(btn, hold, wait)
    step(hold or 2, {[btn] = true})
    step(wait or 10, nil)
end

local function byte_to_buttons(b)
    return {
        right  = (b % 2 >= 1),
        left   = (b % 4 >= 2),
        down   = (b % 8 >= 4),
        up     = (b % 16 >= 8),
        start  = (b % 32 >= 16),
        select = (b % 64 >= 32),
        B      = (b % 128 >= 64),
        A      = (b % 256 >= 128),
    }
end

local function replay_demo_file(path)
    local f = assert(io.open(path, "rb"))
    local data = f:read("*all")
    f:close()
    local total = 0
    local idx = 1
    while idx <= #data do
        local stat = data:byte(idx)
        if stat == 0xFF then break end
        local count = data:byte(idx + 1) or 0
        local btns = byte_to_buttons(stat)
        for i = 1, count do
            joypad.set(1, btns)
            emu.frameadvance()
            total = total + 1
            if total == 250 then
                checkpoint("demo_replay_f250")
            elseif total == 500 then
                checkpoint("demo_replay_f500")
            end
        end
        idx = idx + 2
    end
    checkpoint("demo_replay_end")
end

-- Helper to write a valid 64-byte save slot into battery-backed WRAM ($6000 + slot * 64)
local function write_wram_slot(slot, area, section, warp, weapon, opts)
    opts = opts or {}
    local exp = opts.exp or 0
    local base = 0x6000 + slot * 64
    for i = 0, 63 do
        memory.writebyte(base + i, 0)
    end
    local hdr = {
        opts.health or 24, -- Health
        32, -- HealthFrac
        opts.level or 0,  -- Level
        24, -- MaxHealth
        opts.defense or 32, -- Defense
        exp % 256, math.floor(exp / 256), -- Experience
        32, -- ExpFrac
        0, 0, 0, 0, -- Hours, Minutes, Seconds, ClockTicks
        area,
        section,
        warp,
        0,  -- WarpType
        weapon or 0, -- ProjectileType
    }
    for i, v in ipairs(hdr) do
        memory.writebyte(base + i - 1, v)
    end
    if opts.flags then
        for idx, val in pairs(opts.flags) do
            memory.writebyte(base + 17 + idx, val)
        end
    end
    memory.writebyte(base + 49, 0x8A) -- 'A'
    local sum = 0
    for i = 0, 58 do
        sum = sum + memory.readbyte(base + i)
    end
    memory.writebyte(base + 60, sum % 256)
    memory.writebyte(base + 61, math.floor(sum / 256))
end

-- Returns true if WRAM save slot `slot` has a valid checksum (sum of bytes 0..58
-- stored as a little-endian word at offset 60, see CalcSaveGameCheckSum).
local function wram_slot_valid(slot)
    local base = 0x6000 + slot * 64
    local sum = 0
    for i = 0, 58 do
        sum = sum + memory.readbyte(base + i)
    end
    return memory.readbyte(base + 60) + memory.readbyte(base + 61) * 256 == sum
end

-- Returns true if bit `flag` of the StatusFlags saved in WRAM slot `slot` is set.
local function wram_slot_flag(slot, flag)
    local v = memory.readbyte(0x6000 + slot * 64 + 17 + math.floor(flag / 8))
    return math.floor(v / 2 ^ (flag % 8)) % 2 == 1
end

-- Locate MainRoutine's zero-page address from GoMainHandler in the fixed PRG
-- bank, so the test does not depend on the RAM layout. GoMainHandler is
-- "lda zp / jsr GoRoutine" followed by a jump table of (addr-1) words, high
-- byte first (TC_SLOT); of the code that dispatches that way, it is the one
-- whose table has an entry for every mr* routine.
local MR_COUNT = 28 -- mrTitleInit .. mrMusicPlayerMain
local function find_main_routine_zp()
    local function is_go_routine(a)
        return a >= 0xC000
           and memory.readbyte(a) == 0x0A      -- asl
           and memory.readbyte(a + 1) == 0xA8  -- tay
           and memory.readbyte(a + 2) == 0xC8  -- iny
           and memory.readbyte(a + 3) == 0x68  -- pla
    end
    local found = {}
    for addr = 0xC000, 0xFFF0 do
        if memory.readbyte(addr) == 0xA5 and memory.readbyte(addr + 2) == 0x20
           and is_go_routine(memory.readbyte(addr + 3) + memory.readbyte(addr + 4) * 256) then
            local entries = 0
            local p = addr + 5
            -- a routine at $8000..$FFFF is stored as $7FFF..$FFFE
            while p < 0xFFFA and memory.readbyte(p) >= 0x7F do
                entries = entries + 1
                p = p + 2
            end
            if entries >= MR_COUNT then
                table.insert(found, memory.readbyte(addr + 1))
            end
        end
    end
    check_state(#found == 1, "expected exactly one GoMainHandler, found " .. #found)
    return found[1]
end
local main_routine_zp = find_main_routine_zp()

-- NT-007: the alpha enables double jump (saved flag 2) for ease of testing.
-- These checks preserve that shortcut, without deciding the final unlock
-- progression. Discover the flag array through GetStatusFlag instead of
-- relying on the current RAM placement.
local SF_DOUBLEJUMP = 2
local status_flags
do
    local cpu = dofile(test_dir .. "/routines.lua")({check = check_state, step = step})
    status_flags = cpu.word(cpu.find("GetStatusFlag",
        "48 4A 4A 4A A8 B9 ? ? 85 ? 68 29 07 A8 A5") + 6)
end
local function check_initial_double_jump(label)
    local flags = memory.readbyte(status_flags)
    check_state(math.floor(flags / 2 ^ SF_DOUBLEJUMP) % 2 == 1,
                label .. ": initial double jump is not enabled")
    log("OK   initial ability: " .. label)
end

-- ============================================================================
-- Scenario 1: Boot, Title Screen & Music Player
-- ============================================================================
step(90)
checkpoint("title_boot")

tap("select", 2, 70)
checkpoint("music_player_open")
tap("right", 2, 30)
checkpoint("music_player_next")
tap("B", 2, 70)
checkpoint("title_from_music")

-- ============================================================================
-- Scenario 2: New Game, Name Entry, Intro Cutscene, Building, Status & NPC
-- ============================================================================
tap("start", 2, 120)
checkpoint("select_game_empty")

tap("start", 2, 70)
checkpoint("enter_name_open")

tap("A", 2, 15)
tap("start", 2, 15)
checkpoint("enter_name_typed")

tap("start", 2, 60)
checkpoint("intro_script_start")

for i = 1, 90 do
    tap("A", 2, 8)
end
step(80)
checkpoint("building_spawn")
check_initial_double_jump("new game")

-- Pause to Status Screen and return
tap("start", 2, 80)
checkpoint("status_screen_open")
tap("start", 2, 80)
checkpoint("status_screen_exit")

-- Walk left to Dr. Norton (NPC 6) and talk
step(16, {left = true})
step(10)
tap("up", 4, 60)
checkpoint("npc6_dialog_open")
for i = 1, 35 do
    tap("A", 2, 8)
end
step(80)
checkpoint("npc6_dialog_done")

-- ============================================================================
-- Scenario 3: Power Cycle, Reload Slot 0 & Play Base Area
-- ============================================================================
power_on()
step(90)
write_wram_slot(1, 0, 0, 0, 0)
write_wram_slot(2, 4, 0, 0, 0)

tap("start", 2, 120)
checkpoint("select_game_slot0")
check_state(not wram_slot_flag(0, SF_DOUBLEJUMP), "clear-ability save fixture is already set")
tap("start", 2, 30)
checkpoint("game_menu_slot0")
tap("start", 2, 120)
checkpoint("base_sect0_spawn")
check_initial_double_jump("load save with ability clear")
check_state(not wram_slot_flag(0, SF_DOUBLEJUMP), "area entry rewrote the old save's ability bit")

-- Walk left into InstantWarp -> Base sect 1
step(20, {left = true})
step(100)
checkpoint("base_sect1_warp")
check_initial_double_jump("area-section transition")

-- Fight enemies going left in Base sect 1
step(40, {left = true})
tap("B", 2, 20)
step(50, {left = true})
tap("B", 2, 20)
step(50, {left = true, A = true})
checkpoint("base_sect1_action")

-- ============================================================================
-- Scenario 4: Load Slot 1 -> City Ruins & Replay 827-Frame Demo Input Stream
-- ============================================================================
power_on()
step(90)
write_wram_slot(1, 0, 0, 0, 0)
write_wram_slot(2, 4, 0, 0, 0)

tap("start", 2, 120)
tap("down", 2, 20)
checkpoint("select_game_slot1")
tap("start", 2, 30)
tap("start", 2, 120)
checkpoint("ruins_spawn")

replay_demo_file(DEMO_PATH)

-- ============================================================================
-- Scenario 5: Load Slot 2 -> Boss 0 (Area 4, Section 0)
-- ============================================================================
power_on()
step(90)
write_wram_slot(1, 0, 0, 0, 0)
write_wram_slot(2, 4, 0, 0, 0)

tap("start", 2, 120)
tap("down", 2, 20)
tap("down", 2, 20)
checkpoint("select_game_slot2")
tap("start", 2, 30)
tap("start", 2, 120)
checkpoint("boss0_spawn")

-- Boss0Init sets up the boss with "lda #12 / sta OBJ_RangeX,x / lda #14 /
-- sta OBJ_RangeY,x / lda #10 / sta OBJ_Health,x / lda #120 / sta
-- OBJ_Var0,x"; find that code in the area's bank for the addresses of the
-- object tables (OBJ_Action is 9 tables, 9 * MAX_OBJECTS bytes, before
-- OBJ_RangeX, and OBJ_WorldXLo and OBJ_WorldXHi are 17 and 18 tables after
-- it), and the boss's slot by those values. The player is slot 0.
local OE_BOSS0MAIN = 22
local OE_WAITANIMEND = 18
local function find_boss0()
    local function rd(a) return memory.readbyte(a) end
    for a = 0x8000, 0xBFE0 do
        if rd(a) == 0xA9 and rd(a + 1) == 12 and rd(a + 2) == 0x9D
           and rd(a + 5) == 0xA9 and rd(a + 6) == 14 and rd(a + 7) == 0x9D
           and rd(a + 10) == 0xA9 and rd(a + 11) == 10 and rd(a + 12) == 0x9D
           and rd(a + 15) == 0xA9 and rd(a + 16) == 120 and rd(a + 17) == 0x9D then
            local range_x = rd(a + 3) + rd(a + 4) * 256
            local health = rd(a + 13) + rd(a + 14) * 256
            local action = range_x - 9 * 24
            local function world_x(s)
                return rd(action + 17 * 24 + s) + rd(action + 18 * 24 + s) * 256
            end
            for slot = 1, 23 do
                if rd(range_x + slot) == 12 and rd(range_x + 24 + slot) == 14
                   and rd(health + slot) == 10 then
                    return {
                        slot = slot,
                        tables = action - 2 * 24, -- OBJ_Type, the first table
                        action = function() return rd(action + slot) end,
                        health = function() return rd(health + slot) end,
                        x = function() return world_x(slot) end,
                        player_x = function() return world_x(0) end,
                    }
                end
            end
        end
    end
    check_state(false, "Boss 0 not found")
end
local boss0 = find_boss0()

-- Walk up to Boss 0, which starts its intro
step(30, {right = true})
tap("B", 2, 20)
step(35, {right = true, A = true})
tap("B", 2, 20)
step(40)
checkpoint("boss0_intro")
for i = 1, 18 do
    tap("A", 2, 8)
end
step(60)
checkpoint("boss0_fight")
check_state(boss0.action() == OE_BOSS0MAIN and boss0.health() == 10,
            "Boss 0 is not fighting after its intro")

-- The boss flies above the player's head, bouncing between the walls. From
-- the middle of the room, turn toward it and fire in mid jump until it is
-- defeated; that takes about 40 jumps (and some damage to the player)
step(15, {right = true})
step(20)
for c = 1, 80 do
    if boss0.health() == 0 then break end
    step(2, {[(boss0.x() < boss0.player_x()) and "left" or "right"] = true})
    step(12, {A = true})
    step(2, {A = true, B = true})
    step(8, {A = true})
    step(24)
end
checkpoint("boss0_defeated")
check_state(boss0.health() == 0 and boss0.action() == OE_WAITANIMEND,
            "Boss 0 was not defeated")
-- it leaves a health item behind
step(240)
checkpoint("boss0_cleared")

-- With the boss defeated its doors open: walk out through the right one, to
-- the next section
local exit_frames = 0
while memory.readbyte(main_routine_zp) == 4 do
    check_state(exit_frames < 600, "Boss 0's right door did not let the player out")
    step(10, {right = true})
    exit_frames = exit_frames + 10
end
step(120)
check_state(memory.readbyte(main_routine_zp) == 4,
            "Expected mrArea2DMain (4) after leaving Boss 0's room, got " .. memory.readbyte(main_routine_zp))
checkpoint("boss0_exit")

-- ============================================================================
-- Scenario 6: Title Screen Attract-Mode Demo (PlayDemo & Second Loop)
-- ============================================================================
power_on()
-- TitleInit sets Timer = $40 (64 ticks * 12 frames = 768 frames);
-- idle until PlayDemo starts and runs in City Ruins
step(1150)
checkpoint("attract_demo_mid")
step(250)
checkpoint("attract_demo_late")
-- Let the first attract demo finish naturally, return to Title Screen,
-- and idle into the second attract loop at the exact same offset as attract_demo_late
step(1711)
checkpoint("attract_demo_loop2")
-- Press Start to interrupt PlayDemo (StopDemo -> TitleInit)
tap("start", 2, 90)
checkpoint("attract_demo_exit")

-- ============================================================================
-- Scenario 7: Power Plant (Area 1, Section 0 & Section 14)
-- ============================================================================
power_on()
step(90)
write_wram_slot(0, 1, 0, 0, 0)

tap("start", 2, 120)
tap("start", 2, 30)
tap("start", 2, 120)
checkpoint("plant_sect0_spawn")

-- Move right and jump in Power Plant section 0
step(35, {right = true})
step(25, {right = true, A = true})
tap("B", 2, 20)
checkpoint("plant_sect0_action")

-- Walk back left into InstantWarp ($A0) -> Power Plant section 14
step(80, {left = true})
step(100)
checkpoint("plant_sect14_warp")

-- ============================================================================
-- Scenario 8: Boss 1 Area (Area 5, Section 1 -> Section 0)
-- ============================================================================
-- The Boss 1 and Boss 2 areas are unfinished: no OT_BOSS1/OT_POWERCORE/
-- OT_WALLEYE object is placed in either Boss 1 section, and neither Boss 2
-- section has any warp, so there is no defined place to spawn in Boss 2.
-- This scenario covers loading and scrolling the Boss 1 area only.
power_on()
step(90)
write_wram_slot(1, 5, 1, 1, 0)

-- Load Slot 1 -> Boss 1 corridor (Area 5, Section 1, Warp 1)
tap("start", 2, 120)
tap("down", 2, 20)
tap("start", 2, 30)
tap("start", 2, 120)
checkpoint("boss1_sect1_spawn")

-- Walk left across corridor into InstantWarp ($80) -> Section 0, room 3
step(140, {left = true})
step(100)
checkpoint("boss1_sect0_warp")

-- Walk left into room 2 (a flip-screen transition), wait for it to finish,
-- and fire
step(90, {left = true})
step(40)
tap("B", 2, 25)
checkpoint("boss1_sect0_room2")

-- ============================================================================
-- Scenario 9: Level-Up Screen (Kill enemy at 100 XP -> AdvanceLevel)
-- ============================================================================
power_on()
step(90)
-- Area 0 (Ruins), Section 0, Warp 18 (room 47, pos $8B; AcidZombie is in the same room at $80).
-- Set weapon = 0 (straight energy bullet, 1 damage/shot), exp = 100, and flag 1 set ($02) so ZombieScript is skipped.
write_wram_slot(0, 0, 0, 18, 0, {exp = 100, flags = {[0] = 0x02}})

tap("start", 2, 120)
tap("start", 2, 30)
tap("start", 2, 120)

-- Turn left towards room 47's AcidZombie ($80) and fire three shots to kill it (3 HP)
step(20, {left = true})
tap("B", 2, 15)
tap("B", 2, 15)
tap("B", 2, 35)
check_state(memory.readbyte(main_routine_zp) == 8, "Expected mrLevelUpMain (8), got " .. memory.readbyte(main_routine_zp))
checkpoint("levelup_screen")

-- Wait for LevelUpMain fanfare timer (13 * 12 = 156 frames) to return to Area2DMain
step(170)
check_state(memory.readbyte(main_routine_zp) == 4, "Expected mrArea2DMain (4), got " .. memory.readbyte(main_routine_zp))
checkpoint("levelup_done")

-- The level-up screen itself shows no numbers; the status screen shows the
-- new Level, Defense and Exp/Next values set by AdvanceLevel
tap("start", 2, 80)
checkpoint("levelup_status")
tap("start", 2, 80)

-- ============================================================================
-- Scenario 10: Game Over & Continue (Die at 1 HP -> GameOver -> Continue)
-- ============================================================================
power_on()
step(90)
write_wram_slot(0, 0, 0, 18, 0, {health = 1, flags = {[0] = 0x02}})

tap("start", 2, 120)
tap("start", 2, 30)
tap("start", 2, 120)

-- Walk left into room 47's AcidZombie at 1 HP to trigger PlayerDead -> GameOverInit
step(95, {left = true})
step(240)
check_state(memory.readbyte(main_routine_zp) == 10, "Expected mrGameOverMain (10), got " .. memory.readbyte(main_routine_zp))
checkpoint("gameover_screen")

-- Toggle cursor to End and back to Continue, then press Start to respawn
tap("down", 2, 20)
checkpoint("gameover_cursor")
tap("up", 2, 20)
tap("start", 2, 120)
check_state(memory.readbyte(main_routine_zp) == 4, "Expected mrArea2DMain (4), got " .. memory.readbyte(main_routine_zp))
checkpoint("gameover_continue")

-- ============================================================================
-- Scenario 11: Saving at a Save Point (building_save0 -> SaveScript -> Reload)
-- ============================================================================
power_on()
step(90)
-- Area 3 (Building), Section 23 ($17 = building_save0), Warp 0 ($A5)
write_wram_slot(0, 3, 23, 0, 0)

tap("start", 2, 120)
tap("start", 2, 30)
tap("start", 2, 120)
checkpoint("save_point_spawn")
check_initial_double_jump("load older save at save point")

-- Switch weapon to ProjectileType 1, then walk right into save terminal ($AA)
tap("select", 2, 10)
step(50, {right = true})
step(80)
-- SaveScript: the first A finishes printing String 3 ("Interfacing with
-- NTX2NES adapter... OK."), the second starts the MultChoice prompt and the
-- third finishes printing it
for i = 1, 3 do
    tap("A", 2, 8)
end
checkpoint("save_point_prompt")

-- Choose "Yes, please" (choice 0) -> SO_SAVE. Flag 7 is not yet set, so the
-- script then sets it, saves again and prints String 10 (the transmission).
tap("A", 2, 8)
check_state(wram_slot_valid(0), "Slot 0 checksum invalid after SaveScript")
check_state(wram_slot_flag(0, 7), "SaveScript did not save StatusFlags flag 7 to slot 0")
check_state(wram_slot_flag(0, SF_DOUBLEJUMP), "SaveScript did not persist the double-jump ability")
log("OK   initial ability: saved at terminal")
tap("A", 2, 8)
checkpoint("save_point_transmission")

-- Page through the rest of String 10 (9 more pages) and return to the area
for i = 1, 19 do
    tap("A", 2, 8)
end
step(80)
checkpoint("save_point_done")

-- Power-cycle and reload Slot 0. The status screen shows the play time and
-- stats that were read back from the save (the slot written above had 00:00:00).
power_on()
step(90)
tap("start", 2, 120)
tap("start", 2, 30)
tap("start", 2, 120)
checkpoint("save_point_reload")
check_initial_double_jump("reload save with ability set")
tap("start", 2, 80)
checkpoint("save_point_reload_status")
tap("start", 2, 80)

-- ============================================================================
-- Scenario 12: End Credits Scroller (mrCreditsInit / mrCreditsMain)
-- ============================================================================
-- Nothing in the game sets mrCreditsInit, so the credits are unreachable in
-- normal play; the test enters them by writing MainRoutine directly.
-- Enter Select Game first so Bank 0 (containing CreditsInit/CreditsMain) is mapped
-- at $8000-$BFFF and IRQCount is 0.
power_on()
step(90)
tap("start", 2, 120)
memory.writebyte(main_routine_zp, 18) -- mrCreditsInit
step(200)
check_state(memory.readbyte(main_routine_zp) == 19, "Expected mrCreditsMain (19), got " .. memory.readbyte(main_routine_zp))
checkpoint("credits_scroll_1")
step(400)
check_state(memory.readbyte(main_routine_zp) == 19, "Expected mrCreditsMain (19), got " .. memory.readbyte(main_routine_zp))
checkpoint("credits_scroll_2")

-- ============================================================================
-- Scenario 13: Building Sections 0 and 1 Through Their City Ruins Doors
-- ============================================================================
-- The City Ruins start (warp 0) is in the doorway to Building section 0, whose
-- own door leads to the Ruins' other door into it (warp 21); warp 19 is in the
-- doorway to section 1. Both sections once hung while loading, because their
-- item records lacked the item variant byte.
local function enter_door(id)
    tap("up", 2, 150)
    check_state(memory.readbyte(main_routine_zp) == 4,
                id .. ": expected mrArea2DMain (4), got " .. memory.readbyte(main_routine_zp))
    checkpoint(id)
end

local function load_ruins_warp(warp)
    power_on()
    step(90)
    write_wram_slot(1, 0, 0, warp, 0)
    tap("start", 2, 120)
    tap("down", 2, 20)
    tap("start", 2, 30)
    tap("start", 2, 120)
end

load_ruins_warp(0)
enter_door("building_sect0_from_ruins")
enter_door("ruins_from_building_sect0")
load_ruins_warp(19)
enter_door("building_sect1_from_ruins")

-- ============================================================================
-- Scenario 14: Boss 0's Closed Doors
-- ============================================================================
-- Boss 0's intro closes a door at each end of its room, at X $18 and $1E8, and
-- until the boss is defeated the player must stay between them: each door is
-- a wall to the player's movement, keeping him on the boss's side of it. A
-- player who waits at the entrance is in the left doorway when it closes, and
-- is pushed into the room.
power_on()
step(90)
write_wram_slot(1, 0, 0, 0, 0)
write_wram_slot(2, 4, 0, 0, 0)
tap("start", 2, 120)
tap("down", 2, 20)
tap("down", 2, 20)
tap("start", 2, 30)
tap("start", 2, 120)

local boss = find_boss0()
-- OBJ tables (engine/obj.h), by their order
local O_TYPE, O_STATE, O_ACTION, O_RANGEX, O_RANGEY, O_MAPOFS, O_VAR0 = 0, 1, 2, 11, 12, 25, 27
local O_SPEEDX, O_SPEEDY, O_SPEEDXFRAC, O_SPEEDYFRAC = 3, 4, 5, 6
local O_ACCELX, O_ACCELY, O_ACCELXFRAC, O_ACCELYFRAC = 7, 8, 9, 10
local O_XLO, O_XHI, O_YLO, O_YHI = 19, 20, 21, 22
local O_MOTION = {O_SPEEDX, O_SPEEDY, O_SPEEDXFRAC, O_SPEEDYFRAC,
                  O_ACCELX, O_ACCELY, O_ACCELXFRAC, O_ACCELYFRAC}
local O_X_MOTION = {O_SPEEDX, O_SPEEDXFRAC, O_ACCELX, O_ACCELXFRAC}
local function obj(t, slot) return memory.readbyte(boss.tables + t * 24 + slot) end
local function set_obj(t, slot, v) memory.writebyte(boss.tables + t * 24 + slot, v) end
local function obj_x(slot) return obj(O_XLO, slot) + obj(O_XHI, slot) * 256 end
local function obj_y(slot) return obj(O_YLO, slot) + obj(O_YHI, slot) * 256 end
local OT_BLOCKINGDOOR, OE_BLOCKINGDOORMAIN, OE_IDLE, MR_SCRIPTMAIN = 7, 14, 16, 25
local OE_PLAYERSTAND = 0
local OE_PLAYERRUN, OE_PLAYERJUMP, OE_PLAYERFALL, OE_PLAYERDUCK = 1, 2, 3, 5

-- Stand at the entrance through the intro, advancing its dialogue
local intro_frames = 0
while not (memory.readbyte(main_routine_zp) == 4 and boss.action() == OE_BOSS0MAIN) do
    check_state(intro_frames < 3000, "Boss 0's fight did not start")
    if memory.readbyte(main_routine_zp) == MR_SCRIPTMAIN and intro_frames % 16 == 0 then
        step(2, {A = true})
    else
        step(2)
    end
    intro_frames = intro_frames + 2
end
local doors = {}
for slot = 1, 23 do
    if obj(O_TYPE, slot) == OT_BLOCKINGDOOR then
        doors[obj_x(slot) < 0x100 and "left" or "right"] = slot
    end
end
check_state(doors.left and doors.right, "Boss 0's doors not found")
-- Reuse this real fight in the later controlled map-loader eviction tests.
local boss_fight_fixture = savestate.create()
savestate.save(boss_fight_fixture)

-- Whether the player is clear of every closed door at his height, on the
-- side its OBJ_Var0 keeps him: 0 for the right, 1 for the left
local function clear_of_doors()
    for _, d in pairs(doors) do
        if obj(O_TYPE, d) == OT_BLOCKINGDOOR and obj(O_ACTION, d) == OE_BLOCKINGDOORMAIN
           and math.abs(obj_y(d) - obj_y(0)) <= obj(O_RANGEY, d) + obj(O_RANGEY, 0) then
            local reach = obj(O_RANGEX, d) + obj(O_RANGEX, 0) + 1
            if obj(O_VAR0, d) == 0 then
                if obj_x(0) < obj_x(d) + reach then return false end
            elseif obj_x(0) > obj_x(d) - reach then
                return false
            end
        end
    end
    return true
end

-- Holds the buttons frame by frame. At the end of every frame the player must
-- be clear of the closed doors, so that no object sees him in a doorway,
-- whichever slot it updates from, and the fight must go on.
local function hold(n, btns, what)
    for i = 1, n do
        step(1, btns)
        check_state(memory.readbyte(main_routine_zp) == 4 and boss.health() > 0,
                    what .. ": the player left Boss 0's fight")
        check_state(clear_of_doors(),
                    string.format("%s: player in a closed doorway at X $%04X", what, obj_x(0)))
    end
end

-- Checks the player is at X from lo to hi (or exactly lo), standing on the
-- floor, with the map offset of the screen that X is on
local function player_at(lo, what, hi)
    local x = obj_x(0)
    check_state(x >= lo and x <= (hi or lo) and obj(O_MAPOFS, 0) == 2 + math.floor(x / 256)
                and obj_y(0) == 0x168,
                string.format("%s: player at X $%04X Y $%04X map offset %d, expected X $%04X-$%04X",
                              what, x, obj_y(0), obj(O_MAPOFS, 0), lo, hi or lo))
end

-- Holds the buttons 30 more frames, with the player stopped by a door at X:
-- as at a wall, he must stand there, without horizontal speed or
-- acceleration, rather than start running into it again
local function standing_at(x, btns, what)
    player_at(x, what)
    for i = 1, 30 do
        hold(1, btns, what)
        player_at(x, what)
        local moving = false
        for _, t in ipairs(O_X_MOTION) do
            moving = moving or obj(t, 0) ~= 0
        end
        check_state(obj(O_ACTION, 0) == OE_PLAYERSTAND and not moving,
                    string.format("%s: player not standing still (action %d, speed $%02X.%02X, "
                                  .. "acceleration $%02X.%02X)", what, obj(O_ACTION, 0),
                                  obj(O_SPEEDX, 0), obj(O_SPEEDXFRAC, 0),
                                  obj(O_ACCELX, 0), obj(O_ACCELXFRAC, 0)))
    end
end

-- The left door closed on the player at X $10; it pushes him past X $25
step(20)
check_state(clear_of_doors() and obj_x(0) <= 0x27,
            string.format("the left door left the player at X $%04X", obj_x(0)))
checkpoint("boss0_door_closes")

-- Keep the boss still, out of the way: it hurts the player only from its
-- action, and its doors stay closed while it is alive
set_obj(O_ACTION, boss.slot, OE_IDLE)
for _, t in ipairs(O_MOTION) do
    set_obj(t, boss.slot, 0)
end

hold(180, {left = true}, "holding left into the left door")
standing_at(0x25, {left = true}, "left door")
checkpoint("boss0_left_door")
hold(300, {right = true}, "holding right into the right door")
standing_at(0x1DB, {right = true}, "right door")
checkpoint("boss0_right_door")
hold(20, {left = true}, "walking away from the right door")
check_state(obj_x(0) < 0x1DB - 10, "the player could not walk away from the right door")

-- The left door moved to the 256-pixel boundary between the room's two
-- screens (map offsets 2 and 3): walking into it, and being pushed out of it
-- across the boundary both ways, must keep the player's X, map offset and
-- height right
local function place_left_door(x, keep_left)
    set_obj(O_XLO, doors.left, x % 256)
    set_obj(O_XHI, doors.left, math.floor(x / 256))
    set_obj(O_MAPOFS, doors.left, 2 + math.floor(x / 256))
    set_obj(O_VAR0, doors.left, keep_left and 1 or 0)
end
place_left_door(0x0F8, false) -- keeps the player at X $105 or more
hold(150, {left = true}, "holding left into a door at X $0F8")
standing_at(0x105, {left = true}, "door at X $0F8")
checkpoint("boss0_door_at_256_right")
place_left_door(0x108, true) -- at X $0FB or less: pushes him back across
step(10)
player_at(0x0F9, "pushed left across X $100", 0x0FB)
hold(60, {right = true}, "holding right into a door at X $108")
standing_at(0x0FB, {right = true}, "door at X $108")
checkpoint("boss0_door_at_256_left")
place_left_door(0x0F8, false) -- and forward across again
step(10)
player_at(0x105, "pushed right across X $100", 0x107)
hold(30, {left = true}, "holding left into a door at X $0F8 again")
standing_at(0x105, {left = true}, "door at X $0F8 again")

-- ============================================================================
-- Scenario 15: Simultaneous Inputs When Starting a Jump
-- ============================================================================
-- Reuse the quiet Boss 0 room (the boss is idle), restoring its left door.
-- The doorway has a low ceiling; the middle of the room has room for a full
-- jump. Save each standing state so every input case starts identically.
-- These are RAM assertions only, after the last screen/audio checkpoint:
-- restoring a savestate also rewinds FCEUX's frame counter.
do
    place_left_door(0x18, false)
    hold(180, {left = true}, "jump fixture: left door")
    step(40)
    player_at(0x25, "low-ceiling jump fixture")
    check_state(obj(O_ACTION, 0) == OE_PLAYERSTAND, "low-ceiling fixture is not standing")
    local low = savestate.create()
    savestate.save(low)

    step(50, {right = true})
    step(40)
    check_state(obj_x(0) > 0x60 and obj_x(0) < 0x120 and obj_y(0) == 0x168
                and obj(O_ACTION, 0) == OE_PLAYERSTAND, "high-ceiling fixture is not standing")
    local high = savestate.create()
    savestate.save(high)

    -- Exercise the ability with real input: exactly one extra jump before landing,
    -- rearmed by landing. Short jumps leave room below the ceiling to retry.
    do
        local floor_y = obj_y(0)
        local function wait_for_fall(label)
            for frame = 1, 90 do
                step(1)
                if obj(O_ACTION, 0) == OE_PLAYERFALL and obj_y(0) < floor_y then return end
            end
            check_state(false, label .. ": did not enter an airborne fall")
        end
        local function jump(label)
            step(1, {A = true})
            check_state(obj(O_ACTION, 0) == OE_PLAYERJUMP and obj(O_SPEEDY, 0) == 0xFC,
                        label .. ": jump was not started")
        end
        check_initial_double_jump("jump fixture")
        jump("first jump"); wait_for_fall("first jump")
        local y = obj_y(0)
        jump("double jump"); step(1)
        check_state(obj_y(0) < y, "double jump did not move upward")
        log("OK   double jump: airborne jump works")
        wait_for_fall("double jump")
        step(1, {A = true})
        check_state(obj(O_ACTION, 0) == OE_PLAYERFALL and obj(O_SPEEDY, 0) < 0x80,
                    "third jump was allowed before landing")
        log("OK   double jump: third jump blocked")
        step(100)
        check_state(obj(O_ACTION, 0) == OE_PLAYERSTAND and obj_y(0) == floor_y,
                    "double-jump fixture did not land")
        jump("jump after landing"); wait_for_fall("jump after landing")
        jump("double jump after landing")
        log("OK   double jump: landing rearms ability")
    end

    local cases = {
        {name = "stationary", buttons = {A = true}, frames = 30},
        {name = "A+Down", buttons = {A = true, down = true}, frames = 30},
        {name = "A+Left", buttons = {A = true, left = true}, frames = 30, direction = "left"},
        {name = "A+Right", buttons = {A = true, right = true}, frames = 30, direction = "right"},
        {name = "A+Down released", buttons = {A = true, down = true}, frames = 1},
        {name = "A released", buttons = {A = true}, frames = 1},
        {name = "running", buttons = {A = true, right = true}, frames = 30, running = true},
    }
    local heights = {}
    for _, fixture in ipairs({{name = "low", state = low}, {name = "high", state = high}}) do
        heights[fixture.name] = {}
        for _, case in ipairs(cases) do
            savestate.load(fixture.state)
            if case.running then
                step(8, {right = true})
                check_state(obj(O_ACTION, 0) == OE_PLAYERRUN, "running-jump fixture is not running")
            end
            local label = fixture.name .. " ceiling, " .. case.name
            local floor_y, start_x = obj_y(0), obj_x(0)
            step(1, case.buttons)
            check_state(obj(O_ACTION, 0) == OE_PLAYERJUMP
                        and obj(O_SPEEDY, 0) == 0xFC and obj(O_SPEEDYFRAC, 0) == 0
                        and obj(O_RANGEY, 0) == 23,
                        label .. ": input overwrote the jump")
            if not case.running then
                check_state(obj_x(0) == start_x and obj_y(0) == floor_y,
                            label .. ": jump moved the player one frame early")
            end
            if case.direction then
                local left = case.direction == "left"
                check_state(obj(O_STATE, 0) % 2 == (left and 1 or 0)
                            and obj(O_ACCELX, 0) == (left and 0xFF or 0)
                            and obj(O_ACCELXFRAC, 0) == (left and 0xD0 or 0x30),
                            label .. ": facing or acceleration was not applied on the first frame")
            end
            local top_y, gravity = floor_y, false
            for frame = 2, 120 do
                step(1, frame <= case.frames and case.buttons or {})
                check_state(memory.readbyte(main_routine_zp) == 4, label .. ": left the room")
                local y, action = obj_y(0), obj(O_ACTION, 0)
                top_y = math.min(top_y, y)
                gravity = gravity or obj(O_ACCELY, 0) ~= 0 or obj(O_ACCELYFRAC, 0) ~= 0
                if y < floor_y then
                    check_state(action == OE_PLAYERJUMP or action == OE_PLAYERFALL,
                                label .. ": airborne in action " .. action)
                end
            end
            check_state(floor_y - top_y > 4 and gravity and obj_y(0) == floor_y
                        and obj(O_ACTION, 0) == OE_PLAYERSTAND and obj(O_RANGEY, 0) == 23,
                        label .. ": jump was cut short or did not land normally")
            heights[fixture.name][case.name] = floor_y - top_y
            log(string.format("OK   jump input: %s (height %d)", label, floor_y - top_y))
        end
    end
    check_state(heights.low.stationary < heights.high.stationary,
                "jump fixtures did not exercise different ceiling heights")
    check_state(heights.high["A released"] < heights.high.stationary,
                "releasing A did not shorten the jump")
    for _, ceiling in ipairs({"low", "high"}) do
        check_state(heights[ceiling]["A+Down"] == heights[ceiling].stationary
                    and heights[ceiling]["A+Down released"] == heights[ceiling]["A released"],
                    ceiling .. " ceiling: Down changed jump height")
    end

    -- Down alone must still duck, and releasing it must restore the player.
    savestate.load(high)
    local floor_y = obj_y(0)
    step(10, {down = true})
    check_state(obj(O_ACTION, 0) == OE_PLAYERDUCK and obj(O_RANGEY, 0) == 17 and obj_y(0) == floor_y + 6,
                "Down alone no longer ducks normally")
    step(2)
    check_state(obj(O_ACTION, 0) == OE_PLAYERSTAND and obj(O_RANGEY, 0) == 23
                and obj_y(0) == floor_y, "releasing Down did not restore standing")
    log("OK   jump input: Down alone still ducks and releases")

    -- City Ruins starts in a manual doorway: A+Up must jump without starting
    -- the warp. Up on its own after landing must still enter Building.
    load_ruins_warp(0)
    check_state(obj(O_ACTION, 0) == OE_PLAYERSTAND, "doorway jump fixture is not standing")
    floor_y = obj_y(0)
    step(1, {A = true, up = true})
    check_state(memory.readbyte(main_routine_zp) == 4 and obj(O_ACTION, 0) == OE_PLAYERJUMP,
                "A+Up started an interaction instead of preserving the jump")
    -- Release A early to stay below the ledge above this doorway, keeping
    -- Up held to check that it does not start an interaction during the jump.
    for frame = 2, 120 do
        step(1, frame <= 30 and {up = true} or {})
        check_state(memory.readbyte(main_routine_zp) == 4, "A+Up entered the doorway")
    end
    check_state(obj_y(0) == floor_y and obj(O_ACTION, 0) == OE_PLAYERSTAND,
                string.format("A+Up did not land normally (Y $%04X, expected $%04X; action %d)",
                              obj_y(0), floor_y, obj(O_ACTION, 0)))
    tap("up", 2, 150)
    check_state(memory.readbyte(main_routine_zp) == 4 and obj_y(0) ~= floor_y,
                "Up alone did not load Building after the jump")
    log("OK   jump input: A+Up jumps; Up alone still enters the door")
end

-- ============================================================================
-- Scenario 16: Health Pickup Lifetime and Removal
-- ============================================================================
-- Controlled RAM cases in the quiet Building section reached above. Allocate
-- a real projectile slot, then give it health-pickup state. Its animation is
-- initialized, and normal movement, collision and action dispatch process it.
-- As in scenario 15, savestates are used only after the final hash checkpoint.
do
    local O_HEALTH, O_BLINK, O_XFRAC, O_YFRAC = 13, 14, 23, 24
    local OT_PROJECTILE, OT_ITEM, OE_HEALTHITEMMAIN = 1, 4, 17
    local rd = memory.readbyte
    local function word(a) return rd(a) + rd(a + 1) * 256 end
    local count_addr, health_addr, max_health_addr
    -- RemoveObject: dec ObjCount; lda #$80; sta OBJ_Type,x; sta OBJ_State,x.
    -- Pickup: lda Health; clc; adc #1; bcs ...; cmp MaxHealth; bcc ...;
    --         lda MaxHealth; sta Health. Locate RAM symbols in the fixed bank.
    for a = 0xC000, 0xFFEF do
        if rd(a) == 0xC6 and rd(a + 2) == 0xA9 and rd(a + 3) == 0x80
           and rd(a + 4) == 0x9D and word(a + 5) == boss.tables
           and rd(a + 7) == 0x9D and word(a + 8) == boss.tables + 24 then
            check_state(not count_addr, "ambiguous RemoveObject signature")
            count_addr = rd(a + 1)
        end
        if rd(a) == 0xA5 and rd(a + 2) == 0x18 and rd(a + 3) == 0x69 and rd(a + 4) == 1
           and rd(a + 5) == 0xB0 and rd(a + 7) == 0xC5 and rd(a + 9) == 0x90
           and rd(a + 11) == 0xA5 and rd(a + 12) == rd(a + 8)
           and rd(a + 13) == 0x85 and rd(a + 14) == rd(a + 1) then
            check_state(not health_addr, "ambiguous health pickup signature")
            health_addr, max_health_addr = rd(a + 1), rd(a + 8)
        end
    end
    check_state(count_addr and health_addr, "health pickup RAM symbols not found")
    local function check_count(expected, label)
        local active = 0
        for slot = 0, 23 do
            if obj(O_TYPE, slot) < 0x80 then active = active + 1 end
        end
        check_state(rd(count_addr) == expected and active == expected,
                    string.format("%s: ObjCount=%d, active slots=%d, expected %d",
                                  label, rd(count_addr), active, expected))
    end
    local function fire(label, before)
        step(1, {B = true})
        local slot
        for s = 1, 23 do
            if obj(O_TYPE, s) == OT_PROJECTILE then
                check_state(not slot, label .. ": more than one projectile")
                slot = s
            end
        end
        check_state(slot, label .. ": projectile was not allocated")
        check_count(before + 1, label .. ": allocation")
        return slot
    end
    local function place_pickup(slot, contact)
        local x, y = obj_x(0) + (contact and 0 or 40), obj_y(0)
        set_obj(O_XLO, slot, x % 256)
        set_obj(O_XHI, slot, math.floor(x / 256))
        set_obj(O_YLO, slot, y % 256)
        set_obj(O_YHI, slot, math.floor(y / 256))
        set_obj(O_MAPOFS, slot, obj(O_MAPOFS, 0) + math.floor(x / 256) - obj(O_XHI, 0))
        set_obj(O_XFRAC, slot, 0)
        set_obj(O_YFRAC, slot, 0)
    end

    step(2)
    check_state(memory.readbyte(main_routine_zp) == 4 and obj(O_ACTION, 0) == OE_PLAYERSTAND,
                "health pickup fixture is not standing in an area")
    local fixture = savestate.create()
    savestate.save(fixture)
    local cases = {
        {name = "normal pickup", life = 10, contact = true},
        {name = "pickup at full health", life = 10, contact = true, full = true},
        {name = "pickup on last live frame", life = 0, blink = 1, contact = true},
        {name = "expiry without contact", life = 0, blink = 1, expires = true},
        {name = "contact on expiry frame", life = 0, blink = 1, expires = true, contact_at_expiry = true},
        {name = "live timer", life = 10, pending = true},
        {name = "start blinking", life = 1, pending = true},
    }
    for _, case in ipairs(cases) do
        savestate.load(fixture)
        local before, maximum = rd(count_addr), rd(max_health_addr)
        local health = case.full and maximum or maximum - 2
        check_count(before, case.name .. ": fixture")
        memory.writebyte(health_addr, health)
        local slot = fire(case.name, before)
        set_obj(O_TYPE, slot, OT_ITEM)
        set_obj(O_ACTION, slot, OE_HEALTHITEMMAIN)
        set_obj(O_STATE, slot, 0x40) -- hidden, but still moved and collision-tested
        set_obj(O_RANGEX, slot, 7)
        set_obj(O_RANGEY, slot, 7)
        set_obj(O_VAR0, slot, 0)
        set_obj(O_HEALTH, slot, case.life)
        set_obj(O_BLINK, slot, case.blink or 0)
        for _, t in ipairs(O_MOTION) do set_obj(t, slot, 0) end
        place_pickup(slot, case.contact)
        step(1)
        if case.expires or case.pending then
            check_count(before + 1, case.name .. ": still alive")
            check_state(obj(O_TYPE, slot) == OT_ITEM and rd(health_addr) == health,
                        case.name .. ": item vanished or healed without contact")
            local blink = case.expires and 0 or (case.life == 1 and 0x4F or 0)
            check_state(obj(O_HEALTH, slot) == math.max(0, case.life - 1)
                        and obj(O_BLINK, slot) == blink, case.name .. ": lifetime changed incorrectly")
            place_pickup(slot, case.pending or case.contact_at_expiry)
            step(1)
        end
        check_count(before, case.name .. ": removal")
        check_state(obj(O_TYPE, slot) >= 0x80, case.name .. ": slot was not freed")
        local expected_health = case.expires and health or math.min(maximum, health + 1)
        check_state(rd(health_addr) == expected_health,
                    case.name .. ": wrong health after pickup or expiry")
        -- The real allocator must be able to use the freed slot again.
        local reused = fire(case.name .. ": reuse", before)
        check_state(reused == slot, case.name .. ": freed slot was not reused")
        log("OK   health pickup: " .. case.name)
    end
end

-- Controlled routine tests run after all screen/audio checkpoints: they stop
-- normal gameplay and use private WRAM scratch. Each suite gets its own helper.
local function run_routine_tests(file)
    local api = {check = check_state, log = log, step = step,
                 tables = boss.tables, main = main_routine_zp,
                 boss_fixture = boss_fight_fixture}
    api.cpu = dofile(test_dir .. "/routines.lua")(api)
    return dofile(test_dir .. "/" .. file)(api)
end

-- Scenario 17: Full object tables and map-record skipping.
run_routine_tests("objects.lua")

-- Scenario 18: Defense, XP/level bounds, damage and save compatibility.
-- Start a fresh Building fixture; do not inherit Scenario 17's synthetic state.
power_on()
step(90)
write_wram_slot(0, 3, 0, 0, 0)
tap("start", 2, 120)
tap("start", 2, 30)
tap("start", 2, 120)
check_state(memory.readbyte(main_routine_zp) == 4, "defense fixture did not load")
local progression = run_routine_tests("levelup.lua")

-- Scenario 19: Real kills and status screens at the progression boundaries.
-- These assert state and PPU tiles, without adding audio hashes after the
-- controlled routine tests have rewound/stopped emulation.
dofile(test_dir .. "/progression.lua")({
    check = check_state, log = log, step = step, tap = tap,
    power_on = power_on, save = write_wram_slot,
    main = main_routine_zp, symbols = progression,
    shot = function(name)
        if SHOT_DIR then save_ppm(gui.gdscreenshot(), SHOT_DIR .. "/" .. name .. ".ppm") end
    end,
})

-- ============================================================================
-- Record or Verify Checkpoints
-- ============================================================================
report(nil)
