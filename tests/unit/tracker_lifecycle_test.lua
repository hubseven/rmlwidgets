-- Correctness tests for strategic_construction_tracker.lua, driven entirely
-- through the widget's public callback API (widget:Initialize/UnitCreated/
-- UnitDestroyed/GameFrame) against the mocked environment. No production
-- code is modified or inspected beyond what OpenDataModel hands back.
--
-- Run from the repo root: lua5.3 tests/unit/tracker_lifecycle_test.lua
local Harness = dofile("tests/support/harness.lua")
local A = dofile("tests/support/asserts.lua")
local SpringMock = Harness.SpringMock

local function fusID()
    return _G.UnitDefNames["armfus"].id
end

A.test("widget initializes with an empty model", function()
    local h = Harness.newWidget()
    A.assertTrue(h.widget:Initialize())
    local model = h:model()
    A.assertEqual(model.constructions.size, 0)
    A.assertEqual(#model.teams, 0)
end)

A.test("a tracked unit under construction appears as active with live progress", function()
    local h = Harness.newWidget()
    h.widget:Initialize()

    SpringMock.spawnUnit(1, fusID(), 7, 0.25)
    h.widget:UnitCreated(1, fusID(), 7, nil)
    h:tick()

    local model = h:model()
    A.assertEqual(#model.teams, 1)
    A.assertEqual(model.teams[1].id, 7)
    A.assertEqual(model.teams[1].total_count, 1)
    A.assertEqual(model.teams[1].has_active, true)
    local active = model.teams[1].active_constructions[1]
    A.assertEqual(active.progress_percent, 25)
end)

A.test("an untracked unit type is ignored", function()
    local h = Harness.newWidget()
    h.widget:Initialize()

    local UnitDefs, UnitDefNames = Harness.Fixture.build(".")
    Harness.Fixture.addSyntheticDefs(UnitDefs, UnitDefNames, 1)
    local fillerID = UnitDefNames["synthunit1"].id

    SpringMock.spawnUnit(1, fillerID, 7, 0.25)
    h.widget:UnitCreated(1, fillerID, 7, nil)
    h:tick()

    A.assertEqual(h:model().constructions.size, 0, "non-tracked unit types should never be tracked")
end)

A.test("progress crossing 1.0 moves a construction from active to completed", function()
    local h = Harness.newWidget()
    h.widget:Initialize()

    SpringMock.spawnUnit(1, fusID(), 7, 0.9)
    h.widget:UnitCreated(1, fusID(), 7, nil)
    h:tick()
    A.assertEqual(h:model().teams[1].total_count, 1)
    A.assertEqual(h:model().teams[1].completed_count, 0)

    SpringMock.setBuildProgress(1, 1.0)
    h:tick()
    A.assertEqual(h:model().teams[1].total_count, 0, "should no longer be active")
    A.assertEqual(h:model().teams[1].completed_count, 1, "should now be completed")
end)

A.test("destroying an active construction removes it immediately", function()
    local h = Harness.newWidget()
    h.widget:Initialize()

    SpringMock.spawnUnit(1, fusID(), 7, 0.5)
    h.widget:UnitCreated(1, fusID(), 7, nil)
    h:tick()
    A.assertEqual(h:model().teams[1].total_count, 1)

    SpringMock.destroyUnit(1)
    h.widget:UnitDestroyed(1, fusID(), 7)
    h:tick()
    A.assertEqual(h:model().teams[1].total_count, 0, "destroyed active construction should disappear")
end)

A.test("destroying a completed construction removes it", function()
    local h = Harness.newWidget()
    h.widget:Initialize()

    SpringMock.spawnUnit(1, fusID(), 7, 1.0)
    h.widget:UnitCreated(1, fusID(), 7, nil)
    h:tick()
    A.assertEqual(h:model().teams[1].completed_count, 1)

    SpringMock.destroyUnit(1)
    h.widget:UnitDestroyed(1, fusID(), 7)
    h:tick()
    A.assertEqual(h:model().teams[1].completed_count, 0, "destroyed completed construction should disappear")
end)

A.test("teams already seen stay in the model even when idle (index-stability)", function()
    local h = Harness.newWidget()
    h.widget:Initialize()

    SpringMock.spawnUnit(1, fusID(), 7, 0.5)
    h.widget:UnitCreated(1, fusID(), 7, nil)
    h:tick()
    A.assertEqual(#h:model().teams, 1)

    SpringMock.destroyUnit(1)
    h.widget:UnitDestroyed(1, fusID(), 7)
    h:tick()
    A.assertEqual(#h:model().teams, 1, "a team that has ever had activity should stay in dm_handle.teams")
    A.assertEqual(h:model().teams[1].has_active, false)
    A.assertEqual(h:model().teams[1].has_completed, false)
end)

A.test("commander tracking follows the trackCommanders setting", function()
    local h = Harness.newWidget()
    h.widget:Initialize()

    -- Build a synthetic commander unit def.
    local UnitDefs, UnitDefNames = Harness.Fixture.build(".")
    UnitDefs[9999] = {
        id = 9999, name = "synthcom", humanName = "synthcom", isBuilding = false,
        isBuilder = true, metalCost = 5000, energyMake = 0, extractsMetal = 0,
        weapons = {}, iconType = "", radius = 30, customParams = { iscommander = "1" },
    }
    UnitDefNames["synthcom"] = UnitDefs[9999]

    -- widget:Initialize() already ran with the original UnitDefs table; swap
    -- the live global tables so lookups made from here on see the commander def.
    _G.UnitDefs, _G.UnitDefNames = UnitDefs, UnitDefNames

    SpringMock.spawnUnit(1, fusID(), 7, 0.5) -- gives the team an entry to display
    h.widget:UnitCreated(1, fusID(), 7, nil)
    SpringMock.spawnUnit(2, 9999, 7, 1.0)
    h.widget:UnitCreated(2, 9999, 7, nil)
    h:tick()

    A.assertEqual(h:model().teams[1].has_commander, true, "commander tracking is on by default")

    h.widget:ToggleTrackCommanders({})
    A.assertEqual(h:model().teams[1].has_commander, false, "toggling off should drop the commander")

    h.widget:ToggleTrackCommanders({})
    h:tick()
    A.assertEqual(h:model().teams[1].has_commander, true, "toggling back on should resync existing commander units")
end)

A.summary()
