-- Test-only widget, deployed by perf_test.sh --scenario ffa. Same design as the 1v1/2v2 drivers
-- but for an 8-team free-for-all (every team its own allyteam, no alliances): gives each of 8 AI
-- teams a large mix of economy buildings via `/give`, speeds up simulation, then periodically
-- re-benchmarks with dbg_benchmark and churns (destroys + replaces) a slice of each team's
-- population, across a full simulated 1-hour match.
--
-- Placement is centered on each team's own start position (via Spring.GetTeamStartPosition), same
-- as the 2v2 driver -- see that file for why. PLOT_RADIUS_FRACTION is smaller here since 8 teams
-- share a tighter 4x2 grid of start rects (skirmish_script_ffa.txt) instead of 2v2's two halves.
function widget:GetInfo()
    return {
        name    = "ZZ Perf Bench Driver FFA",
        desc    = "Test-only: gives 8 teams a large building population and tracks dbg_benchmark timing across a simulated 1-hour match",
        author  = "H7",
        date    = "2026",
        license = "GNU GPL, v2 or later",
        layer   = 0,
        enabled = true,
    }
end

-- Same economy-only, no-labs def mix as the 1v1/2v2 drivers (see zz_perf_bench_driver.lua for why:
-- nuke silos and other weapon defs cause a mass exchange within minutes; labs hand the AI unearned
-- instant army-production capacity) -- MINUS the armllt/corllt point-defense turrets 2v2 kept.
-- With 8 mutually-hostile teams packed into quarter-map quadrants instead of 2 sharing a half, even
-- a short-range turret can reach across a quadrant border: a smoke test with turrets included saw
-- teams 3-7 collapse from ~1000 units to single digits within 40 *sim-seconds* of the initial
-- give, not the multi-minute timescale 1v1/2v2 needed to reach a similar outcome. Pure economy
-- only, no exceptions, for FFA's higher density. Alternates Armada/Cortex across the 8 teams.
local ARMADA_DEFS = {
    "armfus", "armsolar", "armmex", "armgate", "armmercury",
}
local CORTEX_DEFS = {
    "corfus", "corsolar", "cormex", "corgate",
}

local TEAMS = {
    { id = 0, defs = ARMADA_DEFS },
    { id = 1, defs = CORTEX_DEFS },
    { id = 2, defs = ARMADA_DEFS },
    { id = 3, defs = CORTEX_DEFS },
    { id = 4, defs = ARMADA_DEFS },
    { id = 5, defs = CORTEX_DEFS },
    { id = 6, defs = ARMADA_DEFS },
    { id = 7, defs = CORTEX_DEFS },
}

local MATCH_TOTAL_UNITS = 10000 -- combined across all teams, matching the reported lag threshold and the 1v1/2v2 baseline
local TEAM_TOTAL_UNITS = math.floor(MATCH_TOTAL_UNITS / #TEAMS)
local BATCH_SIZE = 10 -- units per individual /give call (kept small so any residual overlap within one grid point stays modest)

local TARGET_SPEED = 20 -- engine's default GAME\ModOptions\MaxSpeed ceiling; actual achieved speed is capped by CPU/sim load
local COMMANDER_SAFETY_RADIUS = 700 -- elmos; too close and a given building can kill a commander (checked against every team's commander, not just the plot's own)
local PLOT_RADIUS_FRACTION = 0.08   -- fraction of map width/height for the grid half-extent centered on each team's own start position -- half of 2v2's, since each of the 8 start rects is a quarter of the map instead of a half

local SETUP_FRAME = 2     -- cheat + setspeed as soon as possible
local GIVE_FRAME = 10     -- as soon as cheats + teams are up
local SETTLE_FRAMES = 300 -- ~10s sim time after the give completes, so the widget has processed the full population at least once

-- 7 checkpoints at sim-minutes 0,10,20,30,40,50,60 -- a full simulated 1-hour match, not just a
-- single snapshot, so a cost trend across the match (the known active/completed-growth bugs) shows up.
local CHECKPOINT_INTERVAL_FRAMES = 18000 -- 10 sim-minutes @ 30fps
local NUM_CHECKPOINTS = 7
local BENCH_WINDOW_FRAMES = 900 -- ~30s dbg_benchmark measurement window per checkpoint

-- One churn cycle halfway between each pair of checkpoints, so cumulative churn keeps growing
-- through the match while concurrent population stays ~flat -- never overlapping a bench window.
local CHURN_BATCH_PER_TEAM = math.floor(TEAM_TOTAL_UNITS * 0.1) -- ~10% of a team's tracked population destroyed + replaced per cycle

local cheatAndSpeedSent = false
local giveSent = false
local nextChurnDefIndex = {}
for _, team in ipairs(TEAMS) do nextChurnDefIndex[team.id] = 0 end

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

local function teamUnitCountsString()
    local parts = {}
    for _, team in ipairs(TEAMS) do
        local c = Spring.GetTeamUnitCount and Spring.GetTeamUnitCount(team.id) or -1
        table.insert(parts, "team" .. team.id .. "=" .. tostring(c))
    end
    return table.concat(parts, " ")
end

local function speedString()
    if not Spring.GetGameSpeed then return "?" end
    local wanted, actual = Spring.GetGameSpeed()
    return string.format("wanted=%.1fx actual=%.1fx", wanted or -1, actual or -1)
end

-- All teams' start positions, looked up once GIVE_FRAME arrives (positions are assigned by then).
-- Used so a grid point too close to ANY team's commander is skipped, not just the plot's own --
-- with 8 teams packed onto the map this matters even more than at 2v2.
local allTeamStartPositions = nil
local function getAllTeamStartPositions()
    if allTeamStartPositions then return allTeamStartPositions end
    allTeamStartPositions = {}
    for _, team in ipairs(TEAMS) do
        local x, y, z = Spring.GetTeamStartPosition(team.id)
        if x then
            allTeamStartPositions[team.id] = { x = x, y = y, z = z }
        end
    end
    return allTeamStartPositions
end

-- Gives `totalUnits` units cycling through `defs` (starting after `startDefIndex`), in a grid
-- centered on teamID's own start position, skipping points too close to any team's commander.
-- Returns the last def index used, so callers can continue the rotation across repeated calls.
local function giveSpreadAroundTeam(defs, teamID, totalUnits, startDefIndex)
    local pointsNeeded = math.ceil(totalUnits / BATCH_SIZE)
    -- 1.6x surplus (vs 1v1/2v2's 1.2x): with 8 commanders' exclusion zones overlapping a much
    -- smaller per-team grid, a smoke test saw ~15-23% shortfalls at 1.2x.
    local pointsToGenerate = math.ceil(pointsNeeded * 1.6) + 8

    local cols = math.ceil(math.sqrt(pointsToGenerate))
    local rows = math.ceil(pointsToGenerate / cols)

    local starts = getAllTeamStartPositions()
    local own = starts[teamID]
    local startX = (own and own.x) or Game.mapSizeX / 2
    local startZ = (own and own.z) or Game.mapSizeZ / 2

    local plotRadiusX = Game.mapSizeX * PLOT_RADIUS_FRACTION
    local plotRadiusZ = Game.mapSizeZ * PLOT_RADIUS_FRACTION
    local xMin = math.max(0, startX - plotRadiusX)
    local xMax = math.min(Game.mapSizeX, startX + plotRadiusX)
    local zMin = math.max(0, startZ - plotRadiusZ)
    local zMax = math.min(Game.mapSizeZ, startZ + plotRadiusZ)

    local xStep = (cols > 1) and (xMax - xMin) / (cols - 1) or 0
    local zStep = (rows > 1) and (zMax - zMin) / (rows - 1) or 0

    local safetyRadiusSq = COMMANDER_SAFETY_RADIUS * COMMANDER_SAFETY_RADIUS

    local defIndex = startDefIndex or 0
    local given = 0
    for row = 0, rows - 1 do
        for col = 0, cols - 1 do
            if given >= totalUnits then break end
            local x = xMin + col * xStep
            local z = zMin + row * zStep
            local tooCloseToACommander = false
            for _, pos in pairs(starts) do
                if ((x - pos.x) ^ 2 + (z - pos.z) ^ 2) < safetyRadiusSq then
                    tooCloseToACommander = true
                    break
                end
            end
            if not tooCloseToACommander then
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
            .. " requested units (grid surplus ran out after skipping points near a commander)")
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
local DEF_IDS_CACHE = {}
local function defIDsForCached(defs)
    if not DEF_IDS_CACHE[defs] then
        DEF_IDS_CACHE[defs] = defIDsFor(defs)
    end
    return DEF_IDS_CACHE[defs]
end

-- Destroys up to CHURN_BATCH_PER_TEAM currently-alive tracked units on `teamID` and gives the same
-- number of fresh replacements. Spring.GetTeamUnitsByDefs already returns unsynced callers a
-- shuffled list, so no extra randomization is needed to pick "which" units churn.
local function churnTeam(defs, teamID)
    local alive = Spring.GetTeamUnitsByDefs(teamID, defIDsForCached(defs)) or {}
    if #alive == 0 then
        Spring.Echo("PERF_DRIVER: churn skipped for team " .. teamID .. " -- no live tracked units found")
        return
    end
    local n = math.min(CHURN_BATCH_PER_TEAM, #alive)
    local ids = {}
    for i = 1, n do ids[i] = alive[i] end
    Spring.SendCommands("destroy " .. table.concat(ids, " "))
    nextChurnDefIndex[teamID] = giveSpreadAroundTeam(defs, teamID, n, nextChurnDefIndex[teamID])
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
        Spring.Echo("PERF_DRIVER: giving " .. TEAM_TOTAL_UNITS .. " units to each of " .. #TEAMS
            .. " teams (" .. MATCH_TOTAL_UNITS .. " combined), each centered on its own start position")
        for _, team in ipairs(TEAMS) do
            giveSpreadAroundTeam(team.defs, team.id, TEAM_TOTAL_UNITS)
        end
        giveSent = true
    end

    for _, cp in ipairs(checkpoints) do
        if not cp.started and frame >= cp.startFrame then
            Spring.Echo(string.format(
                "PERF_DRIVER: checkpoint %d/%d (t=%d sim-min) BENCH START -- %s speed(%s)",
                cp.index, NUM_CHECKPOINTS, cp.minuteMark, teamUnitCountsString(), speedString()))
            triggerDbgBenchmark()
            cp.started = true
        elseif cp.started and not cp.stopped and frame >= cp.stopFrame then
            Spring.Echo(string.format(
                "PERF_DRIVER: checkpoint %d/%d (t=%d sim-min) BENCH STOP -- %s speed(%s)",
                cp.index, NUM_CHECKPOINTS, cp.minuteMark, teamUnitCountsString(), speedString()))
            triggerDbgBenchmark()
            cp.stopped = true
        end
    end

    for _, ev in ipairs(churnEvents) do
        if not ev.fired and frame >= ev.frame then
            for _, team in ipairs(TEAMS) do
                churnTeam(team.defs, team.id)
            end
            ev.fired = true
        end
    end

    if frame >= finalQuitFrame then
        Spring.Echo("PERF_DRIVER: final checkpoint complete after simulated " .. checkpoints[NUM_CHECKPOINTS].minuteMark .. " sim-minutes, ending match")
        Spring.SendCommands("quitforce")
    end
end
