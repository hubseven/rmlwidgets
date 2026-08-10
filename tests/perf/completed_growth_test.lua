-- Test B: does cost grow with total completed buildings, even with zero active work? Should fail (known bug).
-- Run: lua5.3 tests/perf/completed_growth_test.lua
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

    -- No active work here, so cost should stay near-flat. Allow up to 6x.
    local ratio = timings[8000] / math.max(timings[200], 1e-6)
    print(string.format("    ratio time(8000)/time(200) = %.2fx for a 40x cumulative-count increase", ratio))
    A.assertTrue(ratio < 6,
        "update-cycle cost grew " .. tostring(ratio) .. "x from 200->8000 cumulative completed " ..
        "constructions with zero concurrent active work -- consistent with the per-tick " ..
        "table.sort(team.completed_constructions) scanning the whole match history every update")
end)

A.summary()
