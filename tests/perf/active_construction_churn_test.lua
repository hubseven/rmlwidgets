-- Test C: does cost grow with total build/destroy churn, even with concurrent count fixed? Should fail (known bug).
-- Run: lua5.3 tests/perf/active_construction_churn_test.lua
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

    -- Concurrent count stays 50 the whole time, so cost should stay near-flat. Allow up to 6x.
    local ratio = timings[6000] / math.max(timings[0], 1e-6)
    print(string.format("    ratio time(6000 churn)/time(0 churn) = %.2fx with concurrent count constant", ratio))
    A.assertTrue(ratio < 6,
        "update-cycle cost grew " .. tostring(ratio) .. "x from 0->6000 cumulative churn events " ..
        "with concurrent active count held constant at " .. CONCURRENT .. " -- consistent with " ..
        "knownActiveConstructionOrderByTeam never shrinking and being rescanned every update")
end)

A.summary()
