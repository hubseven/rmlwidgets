-- Test-only widget, deployed by perf_test.sh. Gives both AI teams a large mix of buildings via
-- `/give`, speeds up simulation, then periodically re-benchmarks with dbg_benchmark and churns
-- (destroys + replaces) a slice of the tracked population, across a full simulated 1-hour match.
function widget:GetInfo()
    return {
        name    = "ZZ Perf Bench Driver",
        desc    = "Test-only: gives a large building population and tracks dbg_benchmark timing across a simulated 1-hour match",
        author  = "H7",
        date    = "2026",
        license = "GNU GPL, v2 or later",
        layer   = 0,
        enabled = true,
    }
end

-- Mix of real tracked building types: pure economy plus one short-range point-defense turret per
-- faction. Two things were deliberately cut after live-fire runs ended the match early:
--  1. Weapon/superweapon defs (armsilo/corsilo nuke silos, armamd/corfmd missile defense,
--     armanni anti-nuke, corpun heavy turret, corscreamer artillery). Giving 500 instantly-complete
--     nuke silos per side is harmless for a ~30s snapshot, but over a multi-minute run the missiles
--     finish arming and both sides launch a mass nuke exchange that wipes a commander and ends the
--     match within ~6-7 sim-minutes ("BARb has been dismantled", then BAR's autoquit).
--  2. Labs (armalab/armhalab/coralab/corhalab). These are production buildings, not static
--     population: handing a side 700+ *instant, already-built* labs is an unearned mass
--     army-production spike unlike anything in normal play, and one side used it to steamroll the
--     other by t=10 sim-min (team1 fell from ~5450 to 27 units, ending the match via autoquit
--     again). Dropping labs from the gift still lets each AI build its own production at a natural
--     pace off the free economy, rather than instantly weaponizing it.
-- armllt/corllt are short-range point-defense turrets: safe to include since their range can't
-- reach the enemy's half of the map, unlike corpun/corscreamer above.
-- team0 is Armada, team1 is Cortex.
local ARMADA_DEFS = {
    "armfus", "armsolar", "armmex", "armgate", "armmercury", "armllt",
}
local CORTEX_DEFS = {
    "corfus", "corsolar", "cormex", "corgate", "corllt",
}
local TEAM_TOTAL_UNITS = 5000 -- per team => 10000 combined, matching the reported lag threshold
local BATCH_SIZE = 10         -- units per individual /give call (kept small so any residual overlap within one grid point stays modest)

local TARGET_SPEED = 20 -- engine's default GAME\ModOptions\MaxSpeed ceiling; actual achieved speed is capped by CPU/sim load
local COMMANDER_SAFETY_RADIUS = 700 -- elmos; too close and a given building can kill the commander

local SETUP_FRAME = 2   -- cheat + setspeed as soon as possible
local GIVE_FRAME = 10   -- as soon as cheats + teams are up
local SETTLE_FRAMES = 300 -- ~10s sim time after the give completes, so the widget has processed the full population at least once

-- 7 checkpoints at sim-minutes 0,10,20,30,40,50,60 -- a full simulated 1-hour match, not just a
-- single snapshot, so a cost trend across the match (the known active/completed-growth bugs) shows up.
local CHECKPOINT_INTERVAL_FRAMES = 18000 -- 10 sim-minutes @ 30fps
local NUM_CHECKPOINTS = 7
local BENCH_WINDOW_FRAMES = 900 -- ~30s dbg_benchmark measurement window per checkpoint

-- One churn cycle halfway between each pair of checkpoints, so cumulative churn keeps growing
-- through the match while concurrent population stays ~flat -- never overlapping a bench window.
local CHURN_BATCH_PER_TEAM = 250 -- ~5% of a team's tracked population destroyed + replaced per cycle

local cheatAndSpeedSent = false
local giveSent = false
local nextChurnDefIndex = { [0] = 0, [1] = 0 } -- rotates which def churn replacements use, per team

local checkpoints = {}
for i = 1, NUM_CHECKPOINTS do
    local startFrame = SETTLE_FRAMES + (i - 1) * CHECKPOINT_INTERVAL_FRAMES
    checkpoints[i] = {
        index = i,
        minuteMark = (i - 1) * 10,
        startFrame = startFrame,
        stopFrame = startFrame + BENCH_WINDOW_FRAMES,
        started = false,
        stopped = false,
    }
end

local churnEvents = {}
for i = 1, NUM_CHECKPOINTS - 1 do
    churnEvents[i] = {
        frame = checkpoints[i].startFrame + math.floor(CHECKPOINT_INTERVAL_FRAMES / 2),
        fired = false,
    }
end

local finalQuitFrame = checkpoints[NUM_CHECKPOINTS].stopFrame + 30

local function teamUnitCounts()
    local c0 = Spring.GetTeamUnitCount and Spring.GetTeamUnitCount(0) or -1
    local c1 = Spring.GetTeamUnitCount and Spring.GetTeamUnitCount(1) or -1
    return c0, c1
end

local function speedString()
    if not Spring.GetGameSpeed then return "?" end
    local wanted, actual = Spring.GetGameSpeed()
    return string.format("wanted=%.1fx actual=%.1fx", wanted or -1, actual or -1)
end

-- Gives `totalUnits` units cycling through `defs` (starting after `startDefIndex`), in a grid
-- pattern over the team's map area, skipping points too close to its commander. Returns the last
-- def index used, so callers can continue the rotation across repeated calls.
local function giveSpread(defs, teamID, xMinFrac, xMaxFrac, totalUnits, startDefIndex)
    local pointsNeeded = math.ceil(totalUnits / BATCH_SIZE)
    local pointsToGenerate = math.ceil(pointsNeeded * 1.2) + 8

    local cols = math.ceil(math.sqrt(pointsToGenerate))
    local rows = math.ceil(pointsToGenerate / cols)

    local xMin, xMax = Game.mapSizeX * xMinFrac, Game.mapSizeX * xMaxFrac
    local zMin, zMax = Game.mapSizeZ * 0.05, Game.mapSizeZ * 0.95
    local xStep = (cols > 1) and (xMax - xMin) / (cols - 1) or 0
    local zStep = (rows > 1) and (zMax - zMin) / (rows - 1) or 0

    local startX, startY, startZ = Spring.GetTeamStartPosition(teamID)
    local safetyRadiusSq = COMMANDER_SAFETY_RADIUS * COMMANDER_SAFETY_RADIUS

    local defIndex = startDefIndex or 0
    local given = 0
    for row = 0, rows - 1 do
        for col = 0, cols - 1 do
            if given >= totalUnits then break end
            local x = xMin + col * xStep
            local z = zMin + row * zStep
            local tooCloseToCommander = startX and (((x - startX) ^ 2 + (z - startZ) ^ 2) < safetyRadiusSq)
            if not tooCloseToCommander then
                local y = Spring.GetGroundHeight(x, z) or 0
                defIndex = (defIndex % #defs) + 1
                Spring.SendCommands("give " .. BATCH_SIZE .. " " .. defs[defIndex] .. " " .. teamID
                    .. " @" .. math.floor(x) .. "," .. math.floor(y) .. "," .. math.floor(z))
                given = given + BATCH_SIZE
            end
        end
        if given >= totalUnits then break end
    end

    if given < totalUnits then
        Spring.Echo("PERF_DRIVER: WARNING -- team " .. teamID .. " only placed " .. given .. "/" .. totalUnits
            .. " requested units (grid surplus ran out after skipping points near the commander)")
    end
    return defIndex
end

local function triggerDbgBenchmark()
    -- Minimal args: we only want the timing stats, not dbg_benchmark's own spawning.
    Spring.SendCommands("luarules benchmark armfus armfus 1 1")
end

local function defIDsFor(defs)
    local ids = {}
    for i, name in ipairs(defs) do
        ids[i] = UnitDefNames[name].id
    end
    return ids
end
local ARMADA_DEF_IDS = defIDsFor(ARMADA_DEFS)
local CORTEX_DEF_IDS = defIDsFor(CORTEX_DEFS)

-- Destroys up to CHURN_BATCH_PER_TEAM currently-alive tracked units on `teamID` and gives the same
-- number of fresh replacements. Spring.GetTeamUnitsByDefs already returns unsynced callers a
-- shuffled list, so no extra randomization is needed to pick "which" units churn.
local function churnTeam(defs, defIDs, teamID, xMinFrac, xMaxFrac)
    local alive = Spring.GetTeamUnitsByDefs(teamID, defIDs) or {}
    if #alive == 0 then
        Spring.Echo("PERF_DRIVER: churn skipped for team " .. teamID .. " -- no live tracked units found")
        return
    end
    local n = math.min(CHURN_BATCH_PER_TEAM, #alive)
    local ids = {}
    for i = 1, n do ids[i] = alive[i] end
    Spring.SendCommands("destroy " .. table.concat(ids, " "))
    nextChurnDefIndex[teamID] = giveSpread(defs, teamID, xMinFrac, xMaxFrac, n, nextChurnDefIndex[teamID])
    Spring.Echo("PERF_DRIVER: churned " .. n .. " units on team " .. teamID .. " (destroyed + replaced)")
end

function widget:GameFrame(frame)
    if not cheatAndSpeedSent and frame >= SETUP_FRAME then
        Spring.SendCommands("cheat")
        Spring.SendCommands("setspeed " .. TARGET_SPEED)
        Spring.Echo("PERF_DRIVER: requested game speed " .. TARGET_SPEED .. "x (actual speed is capped by CPU/sim load; " .. speedString() .. ")")
        cheatAndSpeedSent = true
    end

    if not giveSent and frame >= GIVE_FRAME then
        Spring.Echo("PERF_DRIVER: giving " .. TEAM_TOTAL_UNITS .. " units (" .. #ARMADA_DEFS
            .. " Armada economy building types) to team 0, and " .. TEAM_TOTAL_UNITS .. " units ("
            .. #CORTEX_DEFS .. " Cortex types) to team 1, spread across each team's half of the map")
        -- team0 gets the left half of the map, team1 the right half.
        giveSpread(ARMADA_DEFS, 0, 0.05, 0.45, TEAM_TOTAL_UNITS)
        giveSpread(CORTEX_DEFS, 1, 0.55, 0.95, TEAM_TOTAL_UNITS)
        giveSent = true
    end

    for _, cp in ipairs(checkpoints) do
        if not cp.started and frame >= cp.startFrame then
            local c0, c1 = teamUnitCounts()
            Spring.Echo(string.format(
                "PERF_DRIVER: checkpoint %d/%d (t=%d sim-min) BENCH START -- team0=%d team1=%d speed(%s)",
                cp.index, NUM_CHECKPOINTS, cp.minuteMark, c0, c1, speedString()))
            triggerDbgBenchmark()
            cp.started = true
        elseif cp.started and not cp.stopped and frame >= cp.stopFrame then
            local c0, c1 = teamUnitCounts()
            Spring.Echo(string.format(
                "PERF_DRIVER: checkpoint %d/%d (t=%d sim-min) BENCH STOP -- team0=%d team1=%d speed(%s)",
                cp.index, NUM_CHECKPOINTS, cp.minuteMark, c0, c1, speedString()))
            triggerDbgBenchmark()
            cp.stopped = true
        end
    end

    for _, ev in ipairs(churnEvents) do
        if not ev.fired and frame >= ev.frame then
            churnTeam(ARMADA_DEFS, ARMADA_DEF_IDS, 0, 0.05, 0.45)
            churnTeam(CORTEX_DEFS, CORTEX_DEF_IDS, 1, 0.55, 0.95)
            ev.fired = true
        end
    end

    if frame >= finalQuitFrame then
        Spring.Echo("PERF_DRIVER: final checkpoint complete after simulated " .. checkpoints[NUM_CHECKPOINTS].minuteMark .. " sim-minutes, ending match")
        Spring.SendCommands("quitforce")
    end
end
