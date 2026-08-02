-- Test A -- concurrent scale.
--
-- Baseline: how does one full update cycle cost as a function of units
-- CONCURRENTLY under construction at once, with zero completion/churn
-- history behind them? This isolates "is raw concurrent scale fine" from
-- the cumulative-history growth tested in completed_growth_test.lua and
-- active_construction_churn_test.lua -- if this test passes but those fail,
-- it confirms the defect is specifically about unbounded history, not
-- concurrent unit count.
--
-- Run from the repo root: lua5.3 tests/perf/scale_test.lua
local Harness = dofile("tests/support/harness.lua")
local A = dofile("tests/support/asserts.lua")
local SpringMock = Harness.SpringMock

local function measure(n)
    local h = Harness.newWidget()
    h.widget:Initialize()
    local defID = _G.UnitDefNames["armfus"].id

    for i = 1, n do
        SpringMock.spawnUnit(i, defID, (i % 8), 0.5) -- mid-construction, never completes
        h.widget:UnitCreated(i, defID, (i % 8), nil)
    end
    h:tick() -- let them register as active once before timing

    local reps = 3
    local t0 = os.clock()
    for _ = 1, reps do h:tick() end
    return (os.clock() - t0) / reps
end

A.test("update-cycle cost scales ~linearly with concurrent active-construction count", function()
    local counts = { 100, 1000, 5000, 10000 }
    local timings = {}
    for _, n in ipairs(counts) do
        timings[n] = measure(n)
        print(string.format("    concurrent=%-6d avg update-cycle ms=%.3f", n, timings[n] * 1000))
    end

    -- Generous bound: a 10x concurrent-count increase should cost at most
    -- ~20x more time. Catches an O(n^2) regression while tolerating normal
    -- O(n) / O(n log n) constant-factor noise on a shared dev machine.
    local ratio = timings[10000] / math.max(timings[1000], 1e-6)
    print(string.format("    ratio time(10000)/time(1000) = %.2fx for a 10x count increase", ratio))
    A.assertTrue(ratio < 20, "expected roughly linear scaling, got " .. tostring(ratio) .. "x for a 10x count increase")
end)

A.summary()
