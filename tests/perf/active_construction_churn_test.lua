-- Test C -- cumulative active-construction churn growth (targets suspected
-- leak #2).
--
-- knownActiveConstructionOrderByTeam (via BuildInDiscoveryOrder,
-- strategic_construction_tracker.lua) is keyed per building *instance*
-- (unitID), unlike the icon/unique-completed order arrays which are keyed
-- per building *type* and so stay bounded to the tracked-unit roster. It's
-- scanned in full (a "seen" dedup pass plus a filter pass) every single
-- update tick and never shrinks, even after a building is destroyed -- so
-- cost should grow with the total number of tracked buildings ever
-- constructed over a match, not the number currently under construction.
--
-- This test holds concurrent active-construction count constant (50)
-- throughout, replacing one at a time (destroy + create) to grow only the
-- cumulative distinct-unitID churn count, isolating this mechanism from
-- general concurrent-scale cost (see scale_test.lua) and from the
-- completed-list leak (see completed_growth_test.lua).
--
-- Expected to FAIL against current code -- that's the point: it's a
-- reproduction test quantifying a known issue, pending a follow-up fix.
--
-- Run from the repo root: lua5.3 tests/perf/active_construction_churn_test.lua
local Harness = dofile("tests/support/harness.lua")
local A = dofile("tests/support/asserts.lua")
local SpringMock = Harness.SpringMock

A.test("update-cycle cost stays bounded as cumulative construction churn grows, concurrent count held constant", function()
    local h = Harness.newWidget()
    h.widget:Initialize()
    local defID = _G.UnitDefNames["armfus"].id
    local team = 1
    local CONCURRENT = 50

    local nextID = 1
    local function newInProgressUnit()
        local id = nextID
        nextID = nextID + 1
        SpringMock.spawnUnit(id, defID, team, 0.5) -- mid-construction, never completes
        h.widget:UnitCreated(id, defID, team, nil)
        return id
    end

    local activeIDs = {}
    for i = 1, CONCURRENT do activeIDs[i] = newInProgressUnit() end
    h:tick()

    local churnCount = 0
    local function churnStep()
        local idx = (churnCount % CONCURRENT) + 1
        local oldID = activeIDs[idx]
        SpringMock.destroyUnit(oldID)
        h.widget:UnitDestroyed(oldID, defID, team)
        activeIDs[idx] = newInProgressUnit()
        h:tick() -- widget must see the new unit as active at least once to record it
        churnCount = churnCount + 1
    end

    local checkpoints = { 0, 1500, 6000 }
    local timings = {}
    local prevCumulative = 0
    for _, cumulative in ipairs(checkpoints) do
        for _ = 1, (cumulative - prevCumulative) do churnStep() end
        prevCumulative = cumulative

        local reps = 3
        local t0 = os.clock()
        for _ = 1, reps do h:tick() end
        timings[cumulative] = (os.clock() - t0) / reps

        print(string.format("    cumulative churn=%-6d concurrent active=%d avg update-cycle ms=%.3f",
            cumulative, CONCURRENT, timings[cumulative] * 1000))
    end

    -- Concurrent active-construction count is exactly 50 at every
    -- checkpoint. If cost were bounded by current activity (as it should
    -- be), 6000 cumulative churn events vs. 0 should barely move the
    -- per-tick cost. A modest allowance (6x) is given for legitimate
    -- bookkeeping; anything past that reflects knownActiveConstructionOrderByTeam
    -- growing forever and being rescanned in full every tick.
    local ratio = timings[6000] / math.max(timings[0], 1e-6)
    print(string.format("    ratio time(6000 churn)/time(0 churn) = %.2fx with concurrent count constant", ratio))
    A.assertTrue(ratio < 6,
        "update-cycle cost grew " .. tostring(ratio) .. "x from 0->6000 cumulative churn events " ..
        "with concurrent active count held constant at " .. CONCURRENT .. " -- consistent with " ..
        "knownActiveConstructionOrderByTeam never shrinking and being rescanned every update")
end)

A.summary()
