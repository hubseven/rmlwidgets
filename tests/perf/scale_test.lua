-- Test A: does update cost scale okay with more units under construction at once? Run: lua5.3 tests/perf/scale_test.lua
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

    -- 10x more units should cost at most ~20x more time.
    local ratio = timings[10000] / math.max(timings[1000], 1e-6)
    print(string.format("    ratio time(10000)/time(1000) = %.2fx for a 10x count increase", ratio))
    A.assertTrue(ratio < 20, "expected roughly linear scaling, got " .. tostring(ratio) .. "x for a 10x count increase")
end)

A.summary()
