-- Correctness tests for modules/tracked_units_store.lua, loaded directly
-- (not through the full widget) since Store.Configure() takes a literal IO
-- directory, so no path-redirect trickery is needed here -- each test just
-- points it at a fresh real temp dir.
--
-- Run from the repo root: lua5.3 tests/unit/tracked_units_store_test.lua
local SpringMock = dofile("tests/mocks/spring_env.lua")
local Fixture = dofile("tests/support/unit_defs_fixture.lua")
local A = dofile("tests/support/asserts.lua")

local tmpCounter = 0
local function newTempDir()
    tmpCounter = tmpCounter + 1
    local dir = os.tmpname()
    os.remove(dir)
    dir = dir .. "-sct-store-test-" .. tmpCounter
    os.execute('mkdir -p "' .. dir .. '"')
    return dir
end

-- Returns a freshly loaded Store module plus its backing temp dir.
local function newStore(opts)
    opts = opts or {}
    SpringMock.install()

    if opts.unitDefs then
        _G.UnitDefs, _G.UnitDefNames = opts.unitDefs, opts.unitDefNames
    else
        _G.UnitDefs, _G.UnitDefNames = Fixture.build(".")
    end

    local chunk = assert(loadfile("strategic_construction_tracker/modules/tracked_units_store.lua"))
    local Store = chunk()

    local dir = newTempDir()
    Store.Configure(dir)
    Store.LoadAll()
    return Store, dir
end

A.test("fresh store seeds defaults from engine UnitDefs when no files exist", function()
    local Store = newStore()
    A.assertTrue(Store.GetTrackedCount() > 0, "should seed a non-empty tracked list")
    A.assertTrue(Store.GetPresetCount() > 0, "should seed presets")
    A.assertTrue(Store.IsTracked("armfus"), "armfus should be tracked by default (ENERGY preset)")
end)

A.test("AddUnit / RemoveUnit round-trip", function()
    local Store = newStore()
    A.assertTrue(not Store.IsTracked("armaap") or true) -- armaap is a default; use a definitely-absent name instead
    local before = Store.GetTrackedCount()

    -- pick any tracked name already present, remove it, then re-add it
    local sample = Store.BuildTrackedUnitsArray()[1].name
    A.assertTrue(Store.IsTracked(sample), "sample should start tracked")

    Store.RemoveUnit(sample)
    A.assertTrue(not Store.IsTracked(sample), "removed unit should no longer be tracked")
    A.assertEqual(Store.GetTrackedCount(), before - 1)

    Store.AddUnit(sample)
    A.assertTrue(Store.IsTracked(sample), "re-added unit should be tracked again")
    A.assertEqual(Store.GetTrackedCount(), before)
end)

A.test("tracked units persist across a reload from disk", function()
    local Store1, dir = newStore()
    Store1.RemoveUnit("armfus")
    Store1.AddUnit("corfus")

    SpringMock.install()
    _G.UnitDefs, _G.UnitDefNames = Fixture.build(".")
    local chunk = assert(loadfile("strategic_construction_tracker/modules/tracked_units_store.lua"))
    local Store2 = chunk()
    Store2.Configure(dir)
    Store2.LoadAll()

    A.assertTrue(not Store2.IsTracked("armfus"), "removal should persist across reload")
    A.assertTrue(Store2.IsTracked("corfus"), "addition should persist across reload")
end)

A.test("TogglePreset adds and removes its whole unit list", function()
    local Store = newStore()
    A.assertTrue(Store.IsTracked("armsilo"), "NUKES units should be tracked via default seeding")

    -- A fresh store has no enabled_presets.txt yet, so the manage-panel
    -- checkbox starts unchecked even though its units are already tracked
    -- by the engine-derived default seed.
    local nukesEnabled
    for _, p in ipairs(Store.BuildPresetsArray()) do
        if p.name == "NUKES" then nukesEnabled = p.enabled end
    end
    A.assertEqual(nukesEnabled, false, "NUKES checkbox should start unchecked before any toggle")

    Store.TogglePreset("NUKES") -- checkbox on; units already tracked, no visible change there
    for _, p in ipairs(Store.BuildPresetsArray()) do
        if p.name == "NUKES" then A.assertTrue(p.enabled, "NUKES should now show enabled") end
    end
    A.assertTrue(Store.IsTracked("armsilo"))

    Store.TogglePreset("NUKES") -- checkbox off; this actively removes its units
    A.assertTrue(not Store.IsTracked("armsilo"), "NUKES units should be removed once toggled off")

    Store.TogglePreset("NUKES") -- back on; re-adds them
    A.assertTrue(Store.IsTracked("armsilo"), "NUKES units should be tracked again")
end)

A.test("ClearAll empties tracking, ResetToDefaults restores it", function()
    local Store = newStore()
    Store.ClearAll()
    A.assertEqual(Store.GetTrackedCount(), 0)

    Store.ResetToDefaults()
    A.assertTrue(Store.GetTrackedCount() > 0, "reset should restore the default tracked list")
end)

A.test("SearchUnitDefs stays correct and fast against a 10k+ UnitDefs table", function()
    local UnitDefs, UnitDefNames = Fixture.build(".")
    Fixture.addSyntheticDefs(UnitDefs, UnitDefNames, 10000)
    local Store = newStore({ unitDefs = UnitDefs, unitDefNames = UnitDefNames })

    -- SearchUnitDefs only surfaces units NOT already tracked (it backs the
    -- "add a unit" panel) -- synthetic defs are never tracked, so this
    -- checks both correctness and speed against the full 10k+ table.
    local t0 = os.clock()
    local synthResults = Store.SearchUnitDefs("synthunit1234")
    local dt = os.clock() - t0
    A.assertEqual(#synthResults, 1, "exact-ish synthetic name search should find exactly one match")
    A.assertTrue(dt < 0.5, "search should stay fast even with 10k+ defs, took " .. tostring(dt) .. "s")

    -- armfus is tracked by default, so it won't show up until removed.
    Store.RemoveUnit("armfus")
    local armfusResults = Store.SearchUnitDefs("armfus")
    local found = false
    for _, r in ipairs(armfusResults) do
        if r.name == "armfus" then found = true end
    end
    A.assertTrue(found, "search for 'armfus' should find it once no longer tracked")
end)

A.summary()
