-- Test B -- cumulative completed-construction growth (targets suspected
-- leak #1).
--
-- UpdateRMLuiData() (strategic_construction_tracker.lua) keeps every
-- completed tracked building in completedRecordsByTeam until its unit is
-- destroyed, and runs table.sort(teamData.completed_constructions, ...)
-- over that ENTIRE list every single update tick -- even though nothing
-- changed and no unit is actively under construction. A building that
-- completes and simply survives (the common case) never leaves this list,
-- so cost should grow with cumulative match history, not current activity,
-- and never come back down for the rest of the match.
--
-- This test holds concurrent *active* construction at zero throughout (all
-- spawned units are already complete on creation) and only grows the
-- cumulative completed-and-still-alive count, to isolate this mechanism
-- from general concurrent-scale cost (see scale_test.lua) and from the
-- active-construction churn leak (see active_construction_churn_test.lua).
--
-- Expected to FAIL against current code -- that's the point: it's a
-- reproduction test quantifying a known issue, pending a follow-up fix.
--
-- Run from the repo root: lua5.3 tests/perf/completed_growth_test.lua
local Harness = dofile("tests/support/harness.lua")
local A = dofile("tests/support/asserts.lua")
local SpringMock = Harness.SpringMock

A.test("update-cycle cost stays bounded as cumulative completed constructions grow", function()
    local h = Harness.newWidget()
    h.widget:Initialize()
    local defID = _G.UnitDefNames["armfus"].id
    local team = 1

    local nextID = 1
    local function spawnCompleted()
        local id = nextID
        nextID = nextID + 1
        SpringMock.spawnUnit(id, defID, team, 1.0) -- already complete, never destroyed
        h.widget:UnitCreated(id, defID, team, nil)
    end

    local checkpoints = { 200, 2000, 8000 }
    local timings = {}
    local prevCumulative = 0
    for _, cumulative in ipairs(checkpoints) do
        for _ = 1, (cumulative - prevCumulative) do spawnCompleted() end
        prevCumulative = cumulative
        h:tick() -- let this batch transition from active (0 progress ticks) into completed

        local reps = 3
        local t0 = os.clock()
        for _ = 1, reps do h:tick() end
        timings[cumulative] = (os.clock() - t0) / reps

        print(string.format("    cumulative completed=%-6d avg update-cycle ms=%.3f",
            cumulative, timings[cumulative] * 1000))
    end

    -- Concurrent active-construction work is zero throughout this test --
    -- every spawned unit is already complete. If cost were bounded by
    -- current activity (as it should be), the 40x growth in list size from
    -- 200 -> 8000 completed constructions should barely move the per-tick
    -- cost. A modest allowance (6x) is given for legitimate per-tick
    -- iteration over the completed list; anything past that reflects the
    -- unconditional full-list table.sort() re-running every tick.
    local ratio = timings[8000] / math.max(timings[200], 1e-6)
    print(string.format("    ratio time(8000)/time(200) = %.2fx for a 40x cumulative-count increase", ratio))
    A.assertTrue(ratio < 6,
        "update-cycle cost grew " .. tostring(ratio) .. "x from 200->8000 cumulative completed " ..
        "constructions with zero concurrent active work -- consistent with the per-tick " ..
        "table.sort(team.completed_constructions) scanning the whole match history every update")
end)

A.summary()
