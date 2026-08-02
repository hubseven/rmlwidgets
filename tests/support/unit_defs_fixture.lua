-- Builds a synthetic UnitDefs/UnitDefNames table from this repo's own
-- tracked_units.txt/presets.txt, so tests exercise real production unit
-- names and the same customParams.unitgroup/techlevel category-mapping
-- logic as strategic_construction_tracker.lua's BuildCategoryMappings.
local Fixture = {}

local function readNames(path)
    local names = {}
    local f = io.open(path, "r")
    if not f then return names end
    for line in f:lines() do
        local trimmed = line:match("^%s*(.-)%s*$")
        if trimmed ~= "" and trimmed:sub(1, 1) ~= "#" then
            names[#names + 1] = trimmed
        end
    end
    f:close()
    return names
end

-- name -> preset header it appears under in presets.txt
local function readPresetGroups(path)
    local groups = {}
    local f = io.open(path, "r")
    if not f then return groups end
    local current = nil
    for line in f:lines() do
        local trimmed = line:match("^%s*(.-)%s*$")
        local header = trimmed:match("^#%s*===%s*(.-)%s*===%s*$")
        if header then
            current = header
        elseif trimmed ~= "" and trimmed:sub(1, 1) ~= "#" and current then
            groups[trimmed] = current
        end
    end
    f:close()
    return groups
end

local PRESET_TO_UNITGROUP = {
    NUKES = "nuke",
    ["ANTI-NUKE"] = "antinuke",
    ENERGY = "energy",
    METAL = "metal",
    ["T2 LABS"] = "buildert2",
    ["T3 LABS"] = "buildert3",
    EXPERIMENTALS = "weapon",
    DEFENSE = "weapon",
    AA = "aa",
    GATES = "util",
    NAVAL = "util",
}

-- Returns UnitDefs, UnitDefNames, orderedTrackedNames
function Fixture.build(repoRoot)
    local names = readNames(repoRoot .. "/strategic_construction_tracker/tracked_units.txt")
    local groups = readPresetGroups(repoRoot .. "/strategic_construction_tracker/presets.txt")

    local UnitDefs = {}
    local UnitDefNames = {}
    local nextID = 1000

    for _, name in ipairs(names) do
        local preset = groups[name]
        local unitgroup = preset and PRESET_TO_UNITGROUP[preset] or "util"
        local id = nextID
        nextID = nextID + 1
        local def = {
            id = id,
            name = name,
            humanName = name,
            isBuilding = true,
            isBuilder = false,
            metalCost = 1000,
            energyMake = 0,
            extractsMetal = 0,
            weapons = {},
            iconType = "",
            radius = 50,
            customParams = { unitgroup = unitgroup, techlevel = "2" },
        }
        UnitDefs[id] = def
        UnitDefNames[name] = def
    end

    return UnitDefs, UnitDefNames, names
end

-- Adds `count` extra, non-tracked synthetic defs (unrelated names) in place,
-- for search/index scale tests that need a large overall UnitDefs table.
function Fixture.addSyntheticDefs(UnitDefs, UnitDefNames, count, prefix)
    prefix = prefix or "synthunit"
    local base = 500000
    for i = 1, count do
        local name = prefix .. i
        local id = base + i
        local def = {
            id = id,
            name = name,
            humanName = name,
            isBuilding = false,
            isBuilder = false,
            metalCost = 100,
            energyMake = 0,
            extractsMetal = 0,
            weapons = {},
            iconType = "",
            radius = 10,
            customParams = {},
        }
        UnitDefs[id] = def
        UnitDefNames[name] = def
    end
end

return Fixture
