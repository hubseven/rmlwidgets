-- Data layer for the Strategic Construction Tracker widget: tracked-units/presets storage, file I/O, and unit search.
local WIDGET_NAME = "Strategic Construction Tracker"

local IO_WIDGET_DIR = nil
local TRACKED_UNITS_FILE = nil
local PRESETS_FILE = nil
local ENABLED_PRESETS_FILE = nil
local USER_ADDED_HEADER = "# === USER ADDED ==="

local DEFAULT_TRACKED_UNITS = {
    "armfus", "corfus", "legfus",
    "armafus", "corafus", "legafus",
    "armckfus", "armuwfus",
    "armalab", "coralab", "legalab",
    "armavp", "coravp", "legavp",
    "armaap", "coraap", "legaap",
    "armasy", "corasy", "legasy",
    "armhalab", "corhalab", "leghalab",
    "armsalab", "corsalab", "legsalab",
    "armlrpc", "corlrpc", "leglrpc",
    "armsilo", "corsilo", "legsilo",
    "armshltx", "corshltx", "legshltx",
    "armshltxuw", "corshltxuw", "legshltxuw",
    "corgant",
    "armbrtha", "corint", "legbrtha",
    "armvulc", "corbuzz", "legvulc",
    "armamd", "corfmd", "legamd",
    "armanni", "cordoom", "leganni",
    "cormabm",
    "armthor", "corkrog", "legthor",
    "armstar", "corshw", "legstar",
    "armvang", "corjugg",
    "armemp", "cortron", "legemp",
    "legjamt",
    "armmmkr", "cormmkr", "legmmkr",
    "coruwmmm",
    "armplat", "corplat", "legplat",
    "armasp", "corasp", "legasp",
    "leghive", "legaegis", "leganomaly",
    "armgate", "corgate", "leggate",
    "cortarg",
    "armliche", "corcrw",
    "armadtlas", "armhvytrans", "corvalk", "corhvytrans",
    "armbanth", "corkarg", "armraz", "corsb",
}

local DEFAULT_PRESETS = {
    {name = "NUKES", units = {"armsilo", "corsilo", "legsilo", "armamd", "corfmd", "legamd", "cormabm", "armliche", "corcrw"}},
    {name = "FUSION", units = {"armfus", "corfus", "legfus", "armafus", "corafus", "legafus", "armckfus", "armuwfus"}},
    {name = "T2 LABS", units = {"armalab", "coralab", "legalab", "armavp", "coravp", "legavp", "armaap", "coraap", "legaap", "armasy", "corasy", "legasy", "armhalab", "corhalab", "leghalab", "armsalab", "corsalab", "legsalab"}},
    {name = "ARTILLERY", units = {"armlrpc", "corlrpc", "leglrpc", "armbrtha", "corint", "legbrtha", "armvulc", "corbuzz", "legvulc"}},
    {name = "EXPERIMENTALS", units = {"armshltx", "corshltx", "legshltx", "armshltxuw", "corshltxuw", "legshltxuw", "corgant", "armthor", "corkrog", "legthor", "armstar", "corshw", "legstar", "armvang", "corjugg"}},
    {name = "DEFENSE", units = {"armanni", "cordoom", "leganni", "armemp", "cortron", "legemp", "legjamt", "cortarg"}},
    {name = "ENERGY", units = {"armmmkr", "cormmkr", "legmmkr", "coruwmmm"}},
    {name = "NAVAL", units = {"armplat", "corplat", "legplat", "armasp", "corasp", "legasp"}},
    {name = "LEGION SPECIAL", units = {"leghive", "legaegis", "leganomaly"}},
    {name = "GATES", units = {"armgate", "corgate", "leggate"}},
    {name = "TRANSPORTS", units = {"armadtlas", "armhvytrans", "corvalk", "corhvytrans"}},
    {name = "MISC", units = {"armbanth", "corkarg", "armraz", "corsb"}},
}

local TRACKED_BUILDINGS_LIST = {}
local TRACKED_BUILDINGS = {}

local function RebuildTrackedSet()
    TRACKED_BUILDINGS = {}
    for _, unitName in ipairs(TRACKED_BUILDINGS_LIST) do
        TRACKED_BUILDINGS[unitName] = true
    end
end

local function WriteDefaultTrackedUnitsFile()
    Spring.CreateDir(IO_WIDGET_DIR)
    local file = io.open(TRACKED_UNITS_FILE, "w")
    if not file then
        Spring.Echo(WIDGET_NAME .. ": ERROR - could not create " .. TRACKED_UNITS_FILE)
        return
    end
    for _, unitName in ipairs(TRACKED_BUILDINGS_LIST) do
        file:write(unitName .. "\n")
    end
    file:write("\n" .. USER_ADDED_HEADER .. "\n")
    file:close()
end

local function LoadTrackedUnitsFromFile()
    local file = io.open(TRACKED_UNITS_FILE, "r")
    if not file then
        Spring.Echo(WIDGET_NAME .. ": tracked_units.txt not found, seeding default list")
        TRACKED_BUILDINGS_LIST = {}
        for _, unitName in ipairs(DEFAULT_TRACKED_UNITS) do
            table.insert(TRACKED_BUILDINGS_LIST, unitName)
        end
        RebuildTrackedSet()
        WriteDefaultTrackedUnitsFile()
        return
    end

    TRACKED_BUILDINGS_LIST = {}
    for line in file:lines() do
        local trimmed = line:match("^%s*(.-)%s*$")
        if trimmed ~= "" and trimmed:sub(1, 1) ~= "#" then
            table.insert(TRACKED_BUILDINGS_LIST, trimmed)
        end
    end
    file:close()

    if #TRACKED_BUILDINGS_LIST == 0 then
        Spring.Echo(WIDGET_NAME .. ": tracked_units.txt had no entries, using default list")
        for _, unitName in ipairs(DEFAULT_TRACKED_UNITS) do
            table.insert(TRACKED_BUILDINGS_LIST, unitName)
        end
    end

    RebuildTrackedSet()
end

local function RemoveUnitLinesFromFile(unitNames)
    local removeSet = {}
    for _, unitName in ipairs(unitNames) do
        removeSet[unitName] = true
    end

    local readFile = io.open(TRACKED_UNITS_FILE, "r")
    if not readFile then
        return
    end

    local keptLines = {}
    for line in readFile:lines() do
        local trimmed = line:match("^%s*(.-)%s*$")
        if not removeSet[trimmed] then
            table.insert(keptLines, line)
        end
    end
    readFile:close()

    Spring.CreateDir(IO_WIDGET_DIR)
    local writeFile = io.open(TRACKED_UNITS_FILE, "w")
    if not writeFile then
        Spring.Echo(WIDGET_NAME .. ": ERROR - could not write " .. TRACKED_UNITS_FILE)
        return
    end
    for _, line in ipairs(keptLines) do
        writeFile:write(line .. "\n")
    end
    writeFile:close()
end

local function AppendUnitLinesToFile(unitNames)
    local readFile = io.open(TRACKED_UNITS_FILE, "r")
    local lines = {}
    local hasUserAddedHeader = false
    if readFile then
        for line in readFile:lines() do
            table.insert(lines, line)
            if line:match("^%s*(.-)%s*$") == USER_ADDED_HEADER then
                hasUserAddedHeader = true
            end
        end
        readFile:close()
    end

    if not hasUserAddedHeader then
        table.insert(lines, "")
        table.insert(lines, USER_ADDED_HEADER)
    end
    for _, unitName in ipairs(unitNames) do
        table.insert(lines, unitName)
    end

    Spring.CreateDir(IO_WIDGET_DIR)
    local writeFile = io.open(TRACKED_UNITS_FILE, "w")
    if not writeFile then
        Spring.Echo(WIDGET_NAME .. ": ERROR - could not write " .. TRACKED_UNITS_FILE)
        return
    end
    for _, line in ipairs(lines) do
        writeFile:write(line .. "\n")
    end
    writeFile:close()
end

local function OverwriteTrackedUnitsFile(unitNames)
    Spring.CreateDir(IO_WIDGET_DIR)
    local writeFile = io.open(TRACKED_UNITS_FILE, "w")
    if not writeFile then
        Spring.Echo(WIDGET_NAME .. ": ERROR - could not write " .. TRACKED_UNITS_FILE)
        return
    end
    for _, unitName in ipairs(unitNames) do
        writeFile:write(unitName .. "\n")
    end
    writeFile:write("\n" .. USER_ADDED_HEADER .. "\n")
    writeFile:close()
end

local PRESETS_LIST = {}
local enabledPresets = {}

local function SeedDefaultPresets()
    PRESETS_LIST = {}
    for _, preset in ipairs(DEFAULT_PRESETS) do
        local units = {}
        for _, unitName in ipairs(preset.units) do
            table.insert(units, unitName)
        end
        table.insert(PRESETS_LIST, {name = preset.name, units = units})
    end
end

local function LoadPresets()
    PRESETS_LIST = {}
    local file = io.open(PRESETS_FILE, "r")
    if not file then
        Spring.Echo(WIDGET_NAME .. ": presets.txt not found, seeding default presets")
        SeedDefaultPresets()
        return
    end

    local current = nil
    for line in file:lines() do
        local trimmed = line:match("^%s*(.-)%s*$")
        local headerName = trimmed:match("^#%s*===%s*(.-)%s*===%s*$")
        if headerName then
            current = {name = headerName, units = {}}
            table.insert(PRESETS_LIST, current)
        elseif trimmed ~= "" and trimmed:sub(1, 1) ~= "#" and current then
            table.insert(current.units, trimmed)
        end
    end
    file:close()

    if #PRESETS_LIST == 0 then
        Spring.Echo(WIDGET_NAME .. ": presets.txt had no entries, seeding default presets")
        SeedDefaultPresets()
    end
end

local function LoadEnabledPresets()
    enabledPresets = {}
    local file = io.open(ENABLED_PRESETS_FILE, "r")
    if not file then
        return
    end
    for line in file:lines() do
        local trimmed = line:match("^%s*(.-)%s*$")
        if trimmed ~= "" then
            enabledPresets[trimmed] = true
        end
    end
    file:close()
end

local function SaveEnabledPresets()
    Spring.CreateDir(IO_WIDGET_DIR)
    local file = io.open(ENABLED_PRESETS_FILE, "w")
    if not file then
        Spring.Echo(WIDGET_NAME .. ": ERROR - could not write " .. ENABLED_PRESETS_FILE)
        return
    end
    for presetName in pairs(enabledPresets) do
        file:write(presetName .. "\n")
    end
    file:close()
end

local function FindPreset(presetName)
    for _, preset in ipairs(PRESETS_LIST) do
        if preset.name == presetName then
            return preset
        end
    end
    return nil
end

local UNIT_DISPLAY_NAME_CACHE = {}

local function GetUnitDisplayName(unitDefID)
    local cached = UNIT_DISPLAY_NAME_CACHE[unitDefID]
    if cached then
        return cached
    end

    local unitDef = UnitDefs[unitDefID]
    if not unitDef then
        return "Unknown"
    end

    local result
    if unitDef.name then
        local displayName = Spring.I18N and Spring.I18N('units.names.' .. unitDef.name)
        if displayName and displayName ~= "" and displayName ~= ('units.names.' .. unitDef.name) then
            result = displayName
        end
    end
    result = result or unitDef.humanName or unitDef.name or "Unknown"

    UNIT_DISPLAY_NAME_CACHE[unitDefID] = result
    return result
end

local function GetDisplayNameForUnitName(unitName)
    local unitDef = UnitDefNames[unitName]
    if not unitDef then
        return unitName
    end
    return GetUnitDisplayName(unitDef.id)
end

local function GetUnitDefIDForUnitName(unitName)
    local unitDef = UnitDefNames[unitName]
    return unitDef and unitDef.id or 0
end

local MAX_SEARCH_RESULTS = 20

local UNIT_SEARCH_INDEX = {}

local function BuildUnitSearchIndex()
    UNIT_SEARCH_INDEX = {}
    for unitDefID, unitDef in pairs(UnitDefs) do
        if unitDef.name then
            local displayName = GetUnitDisplayName(unitDefID)
            table.insert(UNIT_SEARCH_INDEX, {
                id = unitDefID,
                name = unitDef.name,
                lowerName = unitDef.name:lower(),
                displayName = displayName,
                lowerDisplayName = displayName:lower()
            })
        end
    end
end

local Store = {}

Store.GetUnitDisplayName = GetUnitDisplayName

function Store.Configure(ioWidgetDir)
    IO_WIDGET_DIR = ioWidgetDir
    TRACKED_UNITS_FILE = IO_WIDGET_DIR .. "/tracked_units.txt"
    PRESETS_FILE = IO_WIDGET_DIR .. "/presets.txt"
    ENABLED_PRESETS_FILE = IO_WIDGET_DIR .. "/enabled_presets.txt"
end

function Store.LoadAll()
    LoadTrackedUnitsFromFile()
    LoadPresets()
    LoadEnabledPresets()
    BuildUnitSearchIndex()
end

function Store.GetTrackedCount()
    return #TRACKED_BUILDINGS_LIST
end

function Store.GetPresetCount()
    return #PRESETS_LIST
end

function Store.IsTracked(unitName)
    return TRACKED_BUILDINGS[unitName] == true
end

function Store.AddUnit(unitName)
    if TRACKED_BUILDINGS[unitName] then
        return false
    end
    table.insert(TRACKED_BUILDINGS_LIST, unitName)
    RebuildTrackedSet()
    AppendUnitLinesToFile({unitName})
    return true
end

function Store.RemoveUnit(unitName)
    if not TRACKED_BUILDINGS[unitName] then
        return false
    end
    for i, name in ipairs(TRACKED_BUILDINGS_LIST) do
        if name == unitName then
            table.remove(TRACKED_BUILDINGS_LIST, i)
            break
        end
    end
    RebuildTrackedSet()
    RemoveUnitLinesFromFile({unitName})
    return true
end

function Store.TogglePreset(presetName)
    local preset = FindPreset(presetName)
    if not preset then
        return false
    end

    if enabledPresets[presetName] then
        enabledPresets[presetName] = nil
        local removeNames = {}
        for _, unitName in ipairs(preset.units) do
            if TRACKED_BUILDINGS[unitName] then
                table.insert(removeNames, unitName)
            end
        end
        for _, unitName in ipairs(removeNames) do
            for i, name in ipairs(TRACKED_BUILDINGS_LIST) do
                if name == unitName then
                    table.remove(TRACKED_BUILDINGS_LIST, i)
                    break
                end
            end
        end
        RebuildTrackedSet()
        RemoveUnitLinesFromFile(preset.units)
    else
        enabledPresets[presetName] = true
        local addNames = {}
        for _, unitName in ipairs(preset.units) do
            if not TRACKED_BUILDINGS[unitName] then
                table.insert(TRACKED_BUILDINGS_LIST, unitName)
                table.insert(addNames, unitName)
            end
        end
        RebuildTrackedSet()
        AppendUnitLinesToFile(addNames)
    end

    SaveEnabledPresets()
    return true
end

function Store.ClearAll()
    TRACKED_BUILDINGS_LIST = {}
    RebuildTrackedSet()
    OverwriteTrackedUnitsFile({})
    enabledPresets = {}
    SaveEnabledPresets()
end

function Store.ResetToDefaults()
    TRACKED_BUILDINGS_LIST = {}
    for _, unitName in ipairs(DEFAULT_TRACKED_UNITS) do
        table.insert(TRACKED_BUILDINGS_LIST, unitName)
    end
    RebuildTrackedSet()
    OverwriteTrackedUnitsFile(TRACKED_BUILDINGS_LIST)

    enabledPresets = {}
    for _, preset in ipairs(PRESETS_LIST) do
        enabledPresets[preset.name] = true
    end
    SaveEnabledPresets()
end

function Store.BuildTrackedUnitsArray()
    local result = {}
    for _, unitName in ipairs(TRACKED_BUILDINGS_LIST) do
        table.insert(result, {
            name = unitName,
            display_name = GetDisplayNameForUnitName(unitName),
            unit_def_id = GetUnitDefIDForUnitName(unitName)
        })
    end
    return result
end

function Store.BuildPresetsArray()
    local result = {}
    for _, preset in ipairs(PRESETS_LIST) do
        table.insert(result, {
            name = preset.name,
            enabled = enabledPresets[preset.name] == true
        })
    end
    return result
end

function Store.SearchUnitDefs(query)
    local results = {}
    if not query or query == "" then
        return results
    end

    local lowerQuery = query:lower()
    for _, entry in ipairs(UNIT_SEARCH_INDEX) do
        if not TRACKED_BUILDINGS[entry.name] then
            if entry.lowerName:find(lowerQuery, 1, true) or entry.lowerDisplayName:find(lowerQuery, 1, true) then
                table.insert(results, {name = entry.name, display_name = entry.displayName, unit_def_id = entry.id})
                if #results >= MAX_SEARCH_RESULTS then
                    break
                end
            end
        end
    end

    table.sort(results, function(a, b) return a.display_name < b.display_name end)

    return results
end

return Store
