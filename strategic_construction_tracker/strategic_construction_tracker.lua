if not RmlUi then
    return
end

local widget = widget
local WIDGET_NAME = "Strategic Construction Tracker"
local MODEL_NAME = "strategic_construction_tracker"
-- Case must match BAR's real folder name: LuaUI/RmlWidgets.
local WIDGET_DIR = "LuaUI/RmlWidgets/strategic_construction_tracker"
local RML_PATH = WIDGET_DIR .. "/strategic_construction_tracker.rml"
local UPDATE_FREQUENCY = 30

local IO_PATH_PREFIX = ""
do
    local probeSuffix = WIDGET_DIR .. "/strategic_construction_tracker.rcss"
    local candidates = {"", "../../", "../", "../../../", "../../../../"}
    for _, prefix in ipairs(candidates) do
        local probeFile = io.open(prefix .. probeSuffix, "r")
        if probeFile then
            probeFile:close()
            IO_PATH_PREFIX = prefix
            break
        end
    end
end

local IO_WIDGET_DIR = IO_PATH_PREFIX .. WIDGET_DIR

local TrackedUnitsStore = VFS.Include(WIDGET_DIR .. "/modules/tracked_units_store.lua")
TrackedUnitsStore.Configure(IO_WIDGET_DIR)

function widget:GetInfo()
    return {
        name      = WIDGET_NAME,
        desc      = "Tracks important building construction",
        author    = "H7",
        date      = "2025",
        license   = "GNU GPL, v2 or later",
        layer     = 5,
        enabled   = true,
        handler   = true,
        api       = true,
        allyTeam  = -1,
    }
end

local BUILDCAT_ECONOMY = Spring.I18N and Spring.I18N("ui.buildMenu.category_econ") or "Economy"
local BUILDCAT_COMBAT = Spring.I18N and Spring.I18N("ui.buildMenu.category_combat") or "Combat"
local BUILDCAT_UTILITY = Spring.I18N and Spring.I18N("ui.buildMenu.category_utility") or "Utility"
local BUILDCAT_PRODUCTION = Spring.I18N and Spring.I18N("ui.buildMenu.category_production") or "Build"

local CATEGORY_ICONS = {
    economy = "LuaUI/Images/groupicons/energy.png",
    combat = "LuaUI/Images/groupicons/weapon.png",
    utility = "LuaUI/Images/groupicons/util.png",
    build = "LuaUI/Images/groupicons/builder.png",
}

local UNITGROUP_TO_CATEGORY = {}
local function BuildCategoryMappings()
    UNITGROUP_TO_CATEGORY = {}

    for unitDefID, unitDef in pairs(UnitDefs) do
        if unitDef.customParams and unitDef.customParams.unitgroup then
            local unitgroup = unitDef.customParams.unitgroup

            if not UNITGROUP_TO_CATEGORY[unitgroup] then

                local category = nil

                if unitDef.energyMake and unitDef.energyMake > 0 then
                    category = "economy"
                elseif unitDef.extractsMetal and unitDef.extractsMetal > 0 then
                    category = "economy"
                elseif unitgroup:match("energy") or unitgroup:match("metal") or unitgroup:match("converter") then
                    category = "economy"

                elseif #unitDef.weapons > 0 or unitgroup:match("weapon") or unitgroup:match("defense") or unitgroup:match("nuke") or unitgroup:match("aa") then
                    category = "combat"

                elseif unitDef.isBuilder or unitgroup:match("builder") or unitgroup:match("factory") then
                    category = "build"

                else
                    category = "utility"
                end

                if category then
                    UNITGROUP_TO_CATEGORY[unitgroup] = category
                end
            end
        end
    end
end

local spGetUnitHealth = Spring.GetUnitHealth
local spGetUnitDefID = Spring.GetUnitDefID
local spGetUnitTeam = Spring.GetUnitTeam
local spGetUnitPosition = Spring.GetUnitPosition
local spIsUnitAllied = Spring.IsUnitAllied
local spGetSpectatingState = Spring.GetSpectatingState
local spGetPlayerInfo = Spring.GetPlayerInfo
local spGetAllUnits = Spring.GetAllUnits

local function IsCommander(unitDefID)
    local unitDef = UnitDefs[unitDefID]
    if not unitDef then return false end
    return unitDef.customParams and unitDef.customParams.iscommander == "1"
end

local iconTypes = VFS.Include("gamedata/icontypes.lua")

local isSpectator = false
local fullView = false
local frameCounter = 0
local gameStarted = false

local lastUIHiddenState = nil
local completedConstructionsHistory = {}
local trackedConstructions = {}
local trackedCommanders = {}
local trackCommanders = true

local teamColorCache = {}
local teamNameCache = {}

local completedByTeamAndDef = {}

local completedRecordsByTeam = {}

-- Caches for teamData.completed_constructions/unique_completed, so an
-- Update() tick with no new completions or destructions since the last one
-- reuses last tick's built arrays instead of re-deriving them from
-- completedRecordsByTeam (unbounded by cumulative completed count either
-- way, but still O(current count) per rebuild -- not worth doing when
-- nothing changed). completedDirtyByTeam is set wherever
-- completedRecordsByTeam[teamID] is mutated, and cleared once rebuilt.
local completedDirtyByTeam = {}
local cachedCompletedConstructionsByTeam = {}
local cachedUniqueCompletedByTeam = {}

local commanderRecordByTeam = {}

local knownTeamIDs = {}

local knownIconOrderByTeam = {}
local knownUniqueCompletedOrderByTeam = {}
local knownCompletedOrderByTeam = {}

local knownActiveConstructionOrderByTeam = {}

local activeConstructionRecordsByTeam = {}

local PROGRESS_SQUARES_CACHE = {}
for _i = 0, 10 do
    PROGRESS_SQUARES_CACHE[_i] = {}
    for _j = 1, _i do
        PROGRESS_SQUARES_CACHE[_i][_j] = {is_filled = true}
    end
end

local widgetPosX = 50
local widgetPosY = 100

local document
local dm_handle
local collapsed = false
local manageOpen = false

local activeCategories = {
    economy = true,
    combat = true,
    utility = true,
    build = true,
}

local selectedUnitsToHighlight = {}

local hoverMenuScrollPositions = {}

-- Forward-declared: defined further down, but widget:ToggleCategoryFilter and
-- widget:ToggleTrackCommanders (below) close over this local before its
-- definition is reached, so it must already be in scope here.
local UpdateRMLuiData

local function ShouldTrackUnit(unitID, unitTeam)
    if isSpectator and fullView then
        return true
    else
        return spIsUnitAllied(unitID)
    end
end

local function LoadPosition()
    local configString = Spring.GetConfigString("StrategicConstructionTracker_Position", "")
    if configString and configString ~= "" then
        local x, y = configString:match("^(%d+),(%d+)$")
        if x and y then

            if tonumber(x) ~= 0 or tonumber(y) ~= 0 then
                widgetPosX = tonumber(x)
                widgetPosY = tonumber(y)
            end
        end
    end
end

local function SavePosition()
    local configString = widgetPosX .. "," .. widgetPosY
    Spring.SetConfigString("StrategicConstructionTracker_Position", configString)
end

local function LoadCollapsedState()
    local configString = Spring.GetConfigString("StrategicConstructionTracker_Collapsed", "false")
    collapsed = (configString == "true")
end

local function SaveCollapsedState()
    Spring.SetConfigString("StrategicConstructionTracker_Collapsed", tostring(collapsed))
end

local function LoadTrackCommandersSetting()
    local configString = Spring.GetConfigString("StrategicConstructionTracker_TrackCommanders", "true")
    trackCommanders = (configString ~= "false")
end

local function SaveTrackCommandersSetting()
    Spring.SetConfigString("StrategicConstructionTracker_TrackCommanders", tostring(trackCommanders))
end

local function LoadCategoryFilters()
    local configString = Spring.GetConfigString("StrategicConstructionTracker_Filters", "economy,combat,utility,build")
    activeCategories = {economy = false, combat = false, utility = false, build = false}
    for category in configString:gmatch("[^,]+") do
        activeCategories[category] = true
    end
end

local function SaveCategoryFilters()
    local filters = {}
    for category, active in pairs(activeCategories) do
        if active then
            table.insert(filters, category)
        end
    end
    Spring.SetConfigString("StrategicConstructionTracker_Filters", table.concat(filters, ","))
end

local function UpdateDocumentPosition()
    if document then
        local panel = document:GetElementById("strategic-panel")
        if panel then
            panel.style.left = widgetPosX .. "px"
            panel.style.top = widgetPosY .. "px"
        end
    end
end

local function BuildCategoriesArray(includeProgress)
    local categories = {
        {id = "economy", name = BUILDCAT_ECONOMY, icon = CATEGORY_ICONS.economy, active = activeCategories.economy, count = 0, progress = 0},
        {id = "combat", name = BUILDCAT_COMBAT, icon = CATEGORY_ICONS.combat, active = activeCategories.combat, count = 0, progress = 0},
        {id = "utility", name = BUILDCAT_UTILITY, icon = CATEGORY_ICONS.utility, active = activeCategories.utility, count = 0, progress = 0},
        {id = "build", name = BUILDCAT_PRODUCTION, icon = CATEGORY_ICONS.build, active = activeCategories.build, count = 0, progress = 0},
    }

    if includeProgress then
        for i, cat in ipairs(categories) do
            cat.count = includeProgress[cat.id].count or 0
            cat.progress = includeProgress[cat.id].progress or 0
        end
    end

    return categories
end

-- Starts tracking unitID's construction progress if it's a tracked building
-- type, allied/spectated appropriately, and not already tracked. Shared by
-- every place a unit can enter tracking: initial scan, re-sync after the
-- tracked-units list changes, and live UnitCreated events.
local function TryTrackConstruction(unitID, unitDefID, unitTeam, unitDef)
    unitDef = unitDef or UnitDefs[unitDefID]
    if unitDef and TrackedUnitsStore.IsTracked(unitDef.name) and ShouldTrackUnit(unitID, unitTeam) then
        trackedConstructions[unitID] = {
            unitID = unitID,
            unitDefID = unitDefID,
            team = unitTeam,
            buildProgress = 0
        }
    end
end

-- Same as TryTrackConstruction, but for the trackCommanders setting: records
-- unitID as unitTeam's tracked commander if commander-tracking is enabled,
-- unitID is a commander, and it's allied/spectated appropriately.
local function TryTrackCommander(unitID, unitDefID, unitTeam)
    if trackCommanders and IsCommander(unitDefID) and ShouldTrackUnit(unitID, unitTeam) then
        trackedCommanders[unitTeam] = {
            unitID = unitID,
            unitDefID = unitDefID
        }
    end
end

local function InitializeTrackingTables()
    trackedConstructions = {}
    trackedCommanders = {}

    local allUnits = spGetAllUnits()
    for _, unitID in ipairs(allUnits) do
        local unitDefID = spGetUnitDefID(unitID)
        if unitDefID then
            local unitDef = UnitDefs[unitDefID]
            local unitTeam = spGetUnitTeam(unitID)

            TryTrackConstruction(unitID, unitDefID, unitTeam, unitDef)
            TryTrackCommander(unitID, unitDefID, unitTeam)
        end
    end
end

local function RebuildTrackingTables()
    teamColorCache = {}
    teamNameCache = {}
    completedConstructionsHistory = {}
    completedByTeamAndDef = {}
    completedRecordsByTeam = {}
    completedDirtyByTeam = {}
    cachedCompletedConstructionsByTeam = {}
    cachedUniqueCompletedByTeam = {}
    commanderRecordByTeam = {}
    knownTeamIDs = {}
    knownIconOrderByTeam = {}
    knownUniqueCompletedOrderByTeam = {}
    knownCompletedOrderByTeam = {}
    knownActiveConstructionOrderByTeam = {}
    activeConstructionRecordsByTeam = {}
    InitializeTrackingTables()
end

local function SyncTrackedConstructionsWithStore()
    for unitID, data in pairs(trackedConstructions) do
        local unitDef = UnitDefs[data.unitDefID]
        if not unitDef or not TrackedUnitsStore.IsTracked(unitDef.name) then
            trackedConstructions[unitID] = nil
        end
    end

    local allUnits = spGetAllUnits()
    for _, unitID in ipairs(allUnits) do
        if not trackedConstructions[unitID] then
            local unitDefID = spGetUnitDefID(unitID)
            if unitDefID then
                local unitTeam = spGetUnitTeam(unitID)
                TryTrackConstruction(unitID, unitDefID, unitTeam)
            end
        end
    end
end

local function SyncCommanderTrackingWithSetting()
    if not trackCommanders then
        trackedCommanders = {}
        commanderRecordByTeam = {}
        return
    end

    trackedCommanders = {}
    local allUnits = spGetAllUnits()
    for _, unitID in ipairs(allUnits) do
        local unitDefID = spGetUnitDefID(unitID)
        if unitDefID and IsCommander(unitDefID) then
            local unitTeam = spGetUnitTeam(unitID)
            TryTrackCommander(unitID, unitDefID, unitTeam)
        end
    end
end

function widget:Initialize()
    Spring.Echo(WIDGET_NAME .. ": Initializing widget...")

    TrackedUnitsStore.LoadAll()
    Spring.Echo(WIDGET_NAME .. ": Loaded " .. TrackedUnitsStore.GetTrackedCount() .. " tracked units, " ..
        TrackedUnitsStore.GetPresetCount() .. " presets")

    BuildCategoryMappings()
    local count = 0
    for _ in pairs(UNITGROUP_TO_CATEGORY) do count = count + 1 end
    Spring.Echo(WIDGET_NAME .. ": Mapped " .. count .. " unitgroups to categories")

    LoadPosition()
    LoadCollapsedState()
    LoadCategoryFilters()
    LoadTrackCommandersSetting()

    local spec, fullV = Spring.GetSpectatingState()
    isSpectator = spec
    fullView = fullV

    widget.forceGameFrame = true

    widget.rmlContext = RmlUi.GetContext("shared")
    if not widget.rmlContext then
        Spring.Echo(WIDGET_NAME .. ": ERROR - Failed to get RML context")
        return false
    end

    local initialTrackedUnits = TrackedUnitsStore.BuildTrackedUnitsArray()
    local initialModel = {
        collapsed = collapsed,
        collapse_symbol = collapsed and "+" or "−",
        teams = {},
        constructions = {size = 0},
        categories = BuildCategoriesArray(),
        manage_open = manageOpen,
        unit_search_query = "",
        unit_search_results = {},
        unit_search_has_results = false,
        tracked_units = initialTrackedUnits,
        tracked_units_count = #initialTrackedUnits,
        presets = TrackedUnitsStore.BuildPresetsArray(),
        track_commanders = trackCommanders
    }

    dm_handle = widget.rmlContext:OpenDataModel(MODEL_NAME, initialModel)
    if not dm_handle then
        Spring.Echo(WIDGET_NAME .. ": ERROR - Failed to create data model '" .. MODEL_NAME .. "'")
        return false
    end

    Spring.Echo(WIDGET_NAME .. ": Data model created successfully")

    document = widget.rmlContext:LoadDocument(RML_PATH, widget)
    if not document then
        Spring.Echo(WIDGET_NAME .. ": ERROR - Failed to load document: " .. RML_PATH)
        widget:Shutdown()
        return false
    end

    document:ReloadStyleSheet()

    local gameFrame = Spring.GetGameFrame()
    if gameFrame and gameFrame > 0 then
        gameStarted = true
        if not Spring.IsGUIHidden() then
            document:Show()
        end
    end

    UpdateDocumentPosition()
    InitializeTrackingTables()

    Spring.Echo(WIDGET_NAME .. ": Widget initialized successfully")

    return true
end

function widget:GameStart()
    gameStarted = true
    if document and not Spring.IsGUIHidden() then
        document:Show()
    end
end

function widget:Update()
    if not document or not gameStarted then
        return
    end

    local isHidden = Spring.IsGUIHidden()
    local isInMenu = false
    if WG then

        isInMenu = ((WG.PauseScreen and WG.PauseScreen.IsActive and WG.PauseScreen.IsActive())
            or (WG.Chili and WG.Chili.Screen0 and WG.Chili.Screen0.focusedControl)) == true
    end

    local shouldHide = (isHidden == true) or isInMenu

    if shouldHide ~= lastUIHiddenState then
        lastUIHiddenState = shouldHide
        if shouldHide then
            document:Hide()
        else
            document:Show()
        end
    end
end

function widget:OnDragEnd(event)
    if document then
        local panel = document:GetElementById("strategic-panel")
        if panel then
            local absLeft = panel.absolute_left
            local absTop = panel.absolute_top

            if absLeft and absTop then
                widgetPosX = math.floor(absLeft)
                widgetPosY = math.floor(absTop)
                SavePosition()
            end
        end
    end
end

function widget:ToggleCollapsed(event)
    collapsed = not collapsed
    if dm_handle then
        dm_handle.collapsed = collapsed
        dm_handle.collapse_symbol = collapsed and "+" or "-"
    end
    SaveCollapsedState()
    return true
end

function widget:ToggleCategoryFilter(event)
    local element = event.current_element
    if not element then
        return false
    end

    local categoryId = element:GetAttribute("data-category")
    if not categoryId then
        return false
    end

    activeCategories[categoryId] = not activeCategories[categoryId]

    SaveCategoryFilters()
    UpdateRMLuiData()
    return true
end

local function SetTrackedUnitsModel(units)
    dm_handle.tracked_units = units
    dm_handle.tracked_units_count = #units
end

local function SetSearchResultsModel(results)
    dm_handle.unit_search_results = results
    dm_handle.unit_search_has_results = (#results > 0)
end

function widget:ToggleManagePanel(event)
    manageOpen = not manageOpen
    dm_handle.manage_open = manageOpen
    if manageOpen then
        SetTrackedUnitsModel(TrackedUnitsStore.BuildTrackedUnitsArray())
        dm_handle.presets = TrackedUnitsStore.BuildPresetsArray()
    else
        dm_handle.unit_search_query = ""
        SetSearchResultsModel({})
    end
    return true
end

function widget:ToggleTrackCommanders(event)
    trackCommanders = not trackCommanders
    dm_handle.track_commanders = trackCommanders
    SaveTrackCommandersSetting()
    SyncCommanderTrackingWithSetting()
    UpdateRMLuiData()
    return true
end

function widget:ManageModalBackdropClick(event)
    if event.target_element and event.current_element and event.target_element ~= event.current_element then
        return true
    end
    return widget:ToggleManagePanel(event)
end

function widget:OnUnitSearchChange(event)
    local element = event.current_element
    local query = element and element:GetAttribute("value") or ""
    dm_handle.unit_search_query = query
    SetSearchResultsModel(TrackedUnitsStore.SearchUnitDefs(query))
    return true
end

function widget:AddTrackedUnitFromSearch(event)
    local element = event.current_element
    if not element then
        return false
    end

    local unitName = element:GetAttribute("data-unit-name")
    if not unitName or unitName == "" then
        return false
    end

    TrackedUnitsStore.AddUnit(unitName)
    SyncTrackedConstructionsWithStore()
    dm_handle.unit_search_query = ""
    SetSearchResultsModel({})
    SetTrackedUnitsModel(TrackedUnitsStore.BuildTrackedUnitsArray())
    return true
end

function widget:RemoveTrackedUnitClick(event)
    local element = event.current_element
    if not element then
        return false
    end

    local unitName = element:GetAttribute("data-unit-name")
    if not unitName or unitName == "" then
        return false
    end

    TrackedUnitsStore.RemoveUnit(unitName)
    SyncTrackedConstructionsWithStore()
    SetTrackedUnitsModel(TrackedUnitsStore.BuildTrackedUnitsArray())
    return true
end

function widget:TogglePresetClick(event)
    local element = event.current_element
    if not element then
        return false
    end

    local presetName = element:GetAttribute("data-preset-name")
    if not presetName or presetName == "" then
        return false
    end

    TrackedUnitsStore.TogglePreset(presetName)
    SyncTrackedConstructionsWithStore()
    SetTrackedUnitsModel(TrackedUnitsStore.BuildTrackedUnitsArray())
    dm_handle.presets = TrackedUnitsStore.BuildPresetsArray()
    return true
end

function widget:ClearAllTrackedUnitsClick(event)
    TrackedUnitsStore.ClearAll()
    SyncTrackedConstructionsWithStore()
    SetTrackedUnitsModel(TrackedUnitsStore.BuildTrackedUnitsArray())
    dm_handle.presets = TrackedUnitsStore.BuildPresetsArray()
    return true
end

function widget:ResetToDefaultsClick(event)
    TrackedUnitsStore.ResetToDefaults()
    SyncTrackedConstructionsWithStore()
    SetTrackedUnitsModel(TrackedUnitsStore.BuildTrackedUnitsArray())
    dm_handle.presets = TrackedUnitsStore.BuildPresetsArray()
    return true
end

local function GetUnitCategory(unitDefID)
    local unitDef = UnitDefs[unitDefID]
    if not unitDef or not unitDef.customParams then
        return nil
    end

    local unitgroup = unitDef.customParams.unitgroup
    if not unitgroup then
        return nil
    end

    return UNITGROUP_TO_CATEGORY[unitgroup]
end

local function FocusCameraOnDeadCommander(element)
    local x = tonumber(element:GetAttribute("data-pos-x"))
    local y = tonumber(element:GetAttribute("data-pos-y"))
    local z = tonumber(element:GetAttribute("data-pos-z"))
    if x and y and z then
        Spring.SetCameraTarget(x, y, z, 1)
        return true
    end
    return false
end

-- Selects and highlights every currently-valid unit of unitDefID completed
-- by teamID, and centers the camera on their average position. Returns
-- false (selecting nothing) if none of the recorded units are still valid.
local function SelectCompletedConstructionGroup(unitDefID, teamID)
    selectedUnitsToHighlight = {}
    local validUnitIDs = {}
    local sumX, sumY, sumZ = 0, 0, 0
    local count = 0
    local unitList = completedByTeamAndDef[teamID] and completedByTeamAndDef[teamID][unitDefID]
    if unitList then
        local unitDef = UnitDefs[unitDefID]
        local r, g, b = Spring.GetTeamColor(teamID)
        local unitName = TrackedUnitsStore.GetUnitDisplayName(unitDefID) or "Unknown"
        for _, checkUnitID in ipairs(unitList) do
            if Spring.ValidUnitID(checkUnitID) then
                table.insert(validUnitIDs, checkUnitID)
                local x, y, z = Spring.GetUnitPosition(checkUnitID)
                if x then
                    selectedUnitsToHighlight[checkUnitID] = {
                        x = x,
                        y = y,
                        z = z,
                        radius = unitDef and unitDef.radius or 50,
                        teamColor = {r, g, b},
                        unitName = unitName
                    }
                    sumX, sumY, sumZ = sumX + x, sumY + y, sumZ + z
                    count = count + 1
                end
            end
        end
    end

    if count == 0 then
        return false
    end

    local centerX, centerY, centerZ = sumX / count, sumY / count, sumZ / count
    Spring.SelectUnitArray(validUnitIDs)
    Spring.SetCameraTarget(centerX, centerY, centerZ, 1)
    return true
end

local function SelectLiveUnit(unitID)
    local x, y, z = Spring.GetUnitPosition(unitID)
    Spring.SelectUnitArray({unitID})
    if x then
        Spring.SetCameraTarget(x, y, z, 1)
    end
    return true
end

function widget:SelectConstruction(event)
    local element = event.current_element
    if not element then
        return false
    end

    if element:GetAttribute("data-is-dead") == "true" then
        return FocusCameraOnDeadCommander(element)
    end

    local unitID = tonumber(element:GetAttribute("data-unit-id"))
    local unitDefID = tonumber(element:GetAttribute("data-unit-def-id"))
    local teamID = tonumber(element:GetAttribute("data-team-id"))
    local isCompleted = element:GetAttribute("data-is-completed") == "true"

    if isCompleted and not unitID then
        if unitDefID and teamID then
            return SelectCompletedConstructionGroup(unitDefID, teamID)
        end
    elseif unitID and Spring.ValidUnitID(unitID) then
        return SelectLiveUnit(unitID)
    end

    return false
end

local function UpdateCommanderRecords()
    for teamID, data in pairs(trackedCommanders) do
        if Spring.ValidUnitID(data.unitID) then
            local health, maxHealth = spGetUnitHealth(data.unitID)

            if health and maxHealth and maxHealth > 0 then
                local x, y, z = spGetUnitPosition(data.unitID)
                commanderRecordByTeam[teamID] = {
                    unit_id = data.unitID,
                    unit_def_id = data.unitDefID,
                    health_percent = health / maxHealth,
                    is_dead = false,
                    pos_x = x,
                    pos_y = y,
                    pos_z = z
                }
            end
        end
    end
end

local function GetCurrentConstructions()
    local activeConstructions = {}

    for unitID, data in pairs(trackedConstructions) do
        if Spring.ValidUnitID(unitID) then
            local _, _, _, _, buildProgress = spGetUnitHealth(unitID)

            if buildProgress then

                if not data.x then
                    data.x, data.y, data.z = spGetUnitPosition(unitID)
                end

                if buildProgress < 1.0 then
                    data.buildProgress = buildProgress
                    table.insert(activeConstructions, {
                        unitID = data.unitID,
                        unitDefID = data.unitDefID,
                        team = data.team,
                        buildProgress = buildProgress
                    })
                else

                    local tID = data.team
                    local dID = data.unitDefID
                    local completionTime = Spring.GetGameSeconds()
                    completedConstructionsHistory[unitID] = completionTime

                    if not completedByTeamAndDef[tID] then completedByTeamAndDef[tID] = {} end
                    if not completedByTeamAndDef[tID][dID] then completedByTeamAndDef[tID][dID] = {} end
                    table.insert(completedByTeamAndDef[tID][dID], unitID)

                    if not completedRecordsByTeam[tID] then completedRecordsByTeam[tID] = {} end
                    completedRecordsByTeam[tID][unitID] = {
                        unit_id = unitID,
                        unit_name = TrackedUnitsStore.GetUnitDisplayName(dID),
                        unit_def_id = dID,
                        completion_time = completionTime,
                        pos_x = data.x,
                        pos_y = data.y,
                        pos_z = data.z
                    }
                    completedDirtyByTeam[tID] = true

                    trackedConstructions[unitID] = nil
                end
            end
        end
    end

    return activeConstructions
end

local function GetTeamDisplayName(teamID)
    if teamNameCache[teamID] then return teamNameCache[teamID] end
    local playerList = Spring.GetPlayerList()
    for _, playerID in ipairs(playerList) do
        local playerName, _, isSpec, playerTeam = spGetPlayerInfo(playerID)
        if playerTeam == teamID and playerName and not isSpec then
            teamNameCache[teamID] = playerName
            return playerName
        end
    end
    local name = "Team " .. teamID
    teamNameCache[teamID] = name
    return name
end

local function GetTeamColorString(teamID)
    if teamColorCache[teamID] then return teamColorCache[teamID] end
    local r, g, b = Spring.GetTeamColor(teamID)
    local colorStr = string.format("rgb(%d,%d,%d)", math.floor(r * 255), math.floor(g * 255), math.floor(b * 255))
    teamColorCache[teamID] = colorStr
    return colorStr
end

local function SaveHoverMenuScrollPositions()
    if not document then return end

    if dm_handle and dm_handle.teams then
        for _, team in ipairs(dm_handle.teams) do
            local hoverMenu = document:GetElementById("hover-menu-" .. team.id)
            if hoverMenu then
                hoverMenuScrollPositions[team.id] = hoverMenu.scroll_top
            end
        end
    end
end

local function RestoreHoverMenuScrollPositions()
    if not document then return end

    for teamID, scrollTop in pairs(hoverMenuScrollPositions) do
        local hoverMenu = document:GetElementById("hover-menu-" .. teamID)
        if hoverMenu then
            hoverMenu.scroll_top = scrollTop
        end
    end
end

local function CreateTeamGroup(teamID)
    local teamColor = GetTeamColorString(teamID)
    return {
        id = teamID,
        name = GetTeamDisplayName(teamID),
        accent_color = teamColor,
        active_constructions = {},
        completed_constructions = {},
        total_count = 0,
        avg_progress = 0,
        total_progress = 0
    }
end

-- Rebuilds orderByTeam[teamID] in place, dropping any key whose source data is
-- gone (completed/destroyed) before folding in newly-discovered keys, so the
-- list stays bounded by the current count instead of growing with every key
-- ever seen across the match. New keys are appended (stable discovery order)
-- unless prependNew is set, in which case they go first -- used for the
-- completed-constructions list, where a newly-completed batch always has the
-- newest completion_time and this avoids an every-tick full re-sort to get
-- newest-first order.
local function BuildInDiscoveryOrder(orderByTeam, teamID, dataMap, prependNew)
    local order = orderByTeam[teamID]
    if not order then
        order = {}
        orderByTeam[teamID] = order
    end

    local kept = {}
    local seen = {}
    for _, key in ipairs(order) do
        if dataMap[key] and not seen[key] then
            table.insert(kept, key)
            seen[key] = true
        end
    end

    local newKeys = {}
    for key in pairs(dataMap) do
        if not seen[key] then
            table.insert(newKeys, key)
            seen[key] = true
        end
    end

    local rebuilt
    if prependNew then
        rebuilt = newKeys
        for _, key in ipairs(kept) do table.insert(rebuilt, key) end
    else
        rebuilt = kept
        for _, key in ipairs(newKeys) do table.insert(rebuilt, key) end
    end
    orderByTeam[teamID] = rebuilt

    local result = {}
    for _, key in ipairs(rebuilt) do
        table.insert(result, dataMap[key])
    end
    return result
end

-- Aggregates this frame's active-construction count/average progress per
-- category, in the shape BuildCategoriesArray expects.
local function BuildCategoryProgressData(activeConstructions)
    local categoryCounts = {
        economy = 0,
        combat = 0,
        utility = 0,
        build = 0,
    }

    local categoryProgress = {
        economy = {total = 0, count = 0},
        combat = {total = 0, count = 0},
        utility = {total = 0, count = 0},
        build = {total = 0, count = 0},
    }

    for _, data in ipairs(activeConstructions) do
        local unitCategory = GetUnitCategory(data.unitDefID)
        if unitCategory and categoryCounts[unitCategory] then
            categoryCounts[unitCategory] = categoryCounts[unitCategory] + 1
            categoryProgress[unitCategory].total = categoryProgress[unitCategory].total + (data.buildProgress or 0)
            categoryProgress[unitCategory].count = categoryProgress[unitCategory].count + 1
        end
    end

    local categoryData = {}
    for category, stats in pairs(categoryProgress) do
        categoryData[category] = {
            count = categoryCounts[category],
            progress = stats.count > 0 and (stats.total / stats.count) or 0
        }
    end
    return categoryData
end

-- Refreshes activeConstructionRecordsByTeam in place from this frame's active
-- constructions: a mark-and-sweep that deletes any record not refreshed this
-- frame (completed or destroyed), so the table stays bounded by current
-- active count instead of growing with every construction ever started.
-- Seeds a CreateTeamGroup entry in teamGroups for every team with a
-- filtered-in active construction this frame. Returns the total
-- active-construction count shown in the header.
local function UpdateActiveConstructionRecords(activeConstructions, teamGroups)
    local seenThisFrame = {}

    local totalConstructions = 0

    for _, data in ipairs(activeConstructions) do
        local unitCategory = GetUnitCategory(data.unitDefID)
        if not unitCategory or activeCategories[unitCategory] then
            totalConstructions = totalConstructions + 1

            local unitDef = UnitDefs[data.unitDefID]
            local unitName = TrackedUnitsStore.GetUnitDisplayName(data.unitDefID)
            local iconTypeName = unitDef and unitDef.iconType or ""
            local iconData = iconTypes and iconTypes[iconTypeName]
            local iconPath = iconData and iconData.bitmap or ""
            local progressPercent = math.floor(data.buildProgress * 100)

            if not teamGroups[data.team] then
                teamGroups[data.team] = CreateTeamGroup(data.team)
            end

            local teamRecords = activeConstructionRecordsByTeam[data.team]
            if not teamRecords then
                teamRecords = {}
                activeConstructionRecordsByTeam[data.team] = teamRecords
            end

            local record = teamRecords[data.unitID]
            if not record then
                record = {}
                teamRecords[data.unitID] = record
            end
            record.unit_id = data.unitID or 0
            record.unit_name = unitName or "Unknown"
            record.unit_def_id = data.unitDefID or 0
            record.icon_path = iconPath or ""
            record.progress_percent = progressPercent or 0
            record.progress_squares = PROGRESS_SQUARES_CACHE[math.floor(progressPercent / 10)]
            record.is_completed = false

            if not seenThisFrame[data.team] then seenThisFrame[data.team] = {} end
            seenThisFrame[data.team][data.unitID] = true

            teamGroups[data.team].total_progress = teamGroups[data.team].total_progress + data.buildProgress
        end
    end

    for teamID, teamRecords in pairs(activeConstructionRecordsByTeam) do
        local seen = seenThisFrame[teamID]
        for unitID in pairs(teamRecords) do
            if not (seen and seen[unitID]) then
                teamRecords[unitID] = nil
            end
        end
    end

    return totalConstructions
end

-- Seeds a CreateTeamGroup entry in teamGroups for every team that has
-- completed constructions, a tracked commander, or has ever qualified for
-- the list (knownTeamIDs) - even with no active constructions this frame.
-- completed_constructions itself is filled in later by
-- FinalizeCompletedConstructions.
local function SeedRemainingTeamGroups(teamGroups)
    for teamID in pairs(completedRecordsByTeam) do
        if not teamGroups[teamID] then
            teamGroups[teamID] = CreateTeamGroup(teamID)
        end
    end

    for teamID in pairs(commanderRecordByTeam) do
        if not teamGroups[teamID] then
            teamGroups[teamID] = CreateTeamGroup(teamID)
        end
    end

    for teamID in pairs(knownTeamIDs) do
        if not teamGroups[teamID] then
            teamGroups[teamID] = CreateTeamGroup(teamID)
        end
    end
end

-- Finalizes teamData.active_constructions/total_count/has_active from
-- activeConstructionRecordsByTeam, in the stable discovery order
-- BuildInDiscoveryOrder maintains. Registers teamID in knownTeamIDs if it
-- has any activity this frame. Returns the active count for callers that
-- need it (avg progress).
local function FinalizeTeamActivity(teamID, teamData)
    teamData.active_constructions = BuildInDiscoveryOrder(knownActiveConstructionOrderByTeam, teamID, activeConstructionRecordsByTeam[teamID] or {})

    local activeCount = #teamData.active_constructions
    local completedCount = #teamData.completed_constructions

    teamData.total_count = activeCount
    teamData.completed_count = completedCount
    teamData.has_active = activeCount > 0
    teamData.has_completed = completedCount > 0

    if teamData.has_active or teamData.has_completed then
        knownTeamIDs[teamID] = true
    end

    return activeCount
end

-- Copies teamID's tracked-commander snapshot (health/position/dead state)
-- onto teamData, or zeroes it out if the team has no tracked commander.
local function FinalizeCommanderInfo(teamID, teamData)
    local commanderInfo = commanderRecordByTeam[teamID]
    if commanderInfo then
        teamData.has_commander = true
        teamData.commander_id = commanderInfo.unit_id
        teamData.commander_def_id = commanderInfo.unit_def_id
        teamData.commander_health = commanderInfo.health_percent
        teamData.commander_is_dead = commanderInfo.is_dead
        teamData.commander_pos_x = commanderInfo.pos_x or 0
        teamData.commander_pos_y = commanderInfo.pos_y or 0
        teamData.commander_pos_z = commanderInfo.pos_z or 0
    else
        teamData.has_commander = false
        teamData.commander_id = 0
        teamData.commander_def_id = 0
        teamData.commander_health = 0
        teamData.commander_is_dead = false
    end
end

-- Computes teamData's average active-construction progress (bar + squares)
-- and the per-unit-type icon counts shown in the collapsed team row.
local function FinalizeProgressAndIcons(teamID, teamData, activeCount)
    if activeCount > 0 then
        teamData.avg_progress = teamData.total_progress / activeCount
        teamData.avg_progress_percent = math.floor(teamData.avg_progress * 100)
    else
        teamData.avg_progress = 0
        teamData.avg_progress_percent = 0
    end

    teamData.avg_progress_squares = PROGRESS_SQUARES_CACHE[math.floor(teamData.avg_progress_percent / 10)]

    local iconMap = {}
    for _, construction in ipairs(teamData.active_constructions) do
        local key = construction.unit_def_id or 0
        if key ~= 0 and not iconMap[key] then
            iconMap[key] = {
                unit_def_id = construction.unit_def_id or 0,
                icon_path = construction.icon_path or "",
                count = 0
            }
        end
        if key ~= 0 then
            iconMap[key].count = iconMap[key].count + 1
        end
    end

    teamData.aggregated_icons = BuildInDiscoveryOrder(knownIconOrderByTeam, teamID, iconMap)
end

-- Assigns teamData.completed_constructions/unique_completed from the cache,
-- rebuilding first if completedRecordsByTeam[teamID] changed since the last
-- rebuild (completedDirtyByTeam). completed_constructions is kept
-- newest-first via knownCompletedOrderByTeam's prepend-new-keys order --
-- new completions always have the newest completion_time, so prepending
-- keeps it correctly ordered without ever sorting. Skipping the rebuild
-- entirely on an unchanged tick is what keeps update-cycle cost independent
-- of total cumulative completed count, not just the ordering trick alone.
local function FinalizeCompletedConstructions(teamID, teamData)
    if completedDirtyByTeam[teamID] or not cachedCompletedConstructionsByTeam[teamID] then
        local completedConstructions = BuildInDiscoveryOrder(knownCompletedOrderByTeam, teamID, completedRecordsByTeam[teamID] or {}, true)

        local uniqueCompletedMap = {}
        for _, completed in ipairs(completedConstructions) do
            local key = completed.unit_def_id or 0
            if key ~= 0 and not uniqueCompletedMap[key] then
                uniqueCompletedMap[key] = {
                    unit_def_id = completed.unit_def_id or 0,
                    unit_name = completed.unit_name or "Unknown",
                    count = 0
                }
            end
            if key ~= 0 then
                uniqueCompletedMap[key].count = uniqueCompletedMap[key].count + 1
            end
        end

        cachedCompletedConstructionsByTeam[teamID] = completedConstructions
        cachedUniqueCompletedByTeam[teamID] = BuildInDiscoveryOrder(knownUniqueCompletedOrderByTeam, teamID, uniqueCompletedMap)
        completedDirtyByTeam[teamID] = false
    end

    teamData.completed_constructions = cachedCompletedConstructionsByTeam[teamID]
    teamData.unique_completed = cachedUniqueCompletedByTeam[teamID]
end

local function FinalizeTeamGroup(teamID, teamData)
    FinalizeCompletedConstructions(teamID, teamData)
    local activeCount = FinalizeTeamActivity(teamID, teamData)
    FinalizeCommanderInfo(teamID, teamData)
    FinalizeProgressAndIcons(teamID, teamData, activeCount)
end

function UpdateRMLuiData()
    if not dm_handle then return end

    SaveHoverMenuScrollPositions()

    dm_handle.collapsed = collapsed
    dm_handle.collapse_symbol = collapsed and "+" or "−"

    local activeConstructions = GetCurrentConstructions()

    UpdateCommanderRecords()

    dm_handle.categories = BuildCategoriesArray(BuildCategoryProgressData(activeConstructions))

    local teamGroups = {}
    local totalConstructions = UpdateActiveConstructionRecords(activeConstructions, teamGroups)
    SeedRemainingTeamGroups(teamGroups)

    for teamID, teamData in pairs(teamGroups) do
        FinalizeTeamGroup(teamID, teamData)
    end

    local teamsArray = {}
    for teamID in pairs(knownTeamIDs) do
        table.insert(teamsArray, teamGroups[teamID])
    end

    table.sort(teamsArray, function(a, b)
        return a.id < b.id
    end)

    dm_handle.teams = teamsArray
    dm_handle.constructions = {size = totalConstructions}

    RestoreHoverMenuScrollPositions()
end

function widget:PlayerChanged(playerID)
    local spec, fullV = spGetSpectatingState()
    isSpectator = spec
    fullView = fullV

    RebuildTrackingTables()
end

function widget:UnitCreated(unitID, unitDefID, unitTeam, builderID)
    TryTrackConstruction(unitID, unitDefID, unitTeam)
    TryTrackCommander(unitID, unitDefID, unitTeam)
end

function widget:UnitDestroyed(unitID, unitDefID, unitTeam)
    if trackedConstructions[unitID] then
        trackedConstructions[unitID] = nil
    end

    if trackedCommanders[unitTeam] and trackedCommanders[unitTeam].unitID == unitID then
        trackedCommanders[unitTeam] = nil
        if commanderRecordByTeam[unitTeam] then
            commanderRecordByTeam[unitTeam].is_dead = true
        end
    end

    if completedConstructionsHistory[unitID] then
        completedConstructionsHistory[unitID] = nil

        local defsByTeam = completedByTeamAndDef[unitTeam]
        if defsByTeam then
            local list = defsByTeam[unitDefID]
            if list then
                for i, id in ipairs(list) do
                    if id == unitID then table.remove(list, i) break end
                end
            end
        end

        if completedRecordsByTeam[unitTeam] then
            completedRecordsByTeam[unitTeam][unitID] = nil
            completedDirtyByTeam[unitTeam] = true
        end
    end

    if selectedUnitsToHighlight[unitID] then
        selectedUnitsToHighlight[unitID] = nil
    end
end

function widget:GameFrame()
    frameCounter = frameCounter + 1
    local threshold = UPDATE_FREQUENCY
    if Spring.GetGameSpeed then
        local _, simSpeedFactor = Spring.GetGameSpeed()
        if simSpeedFactor and simSpeedFactor > 1 then
            threshold = UPDATE_FREQUENCY * simSpeedFactor
        end
    end
    if frameCounter >= threshold then
        frameCounter = 0
        UpdateRMLuiData()
    end
end

function widget:SelectionChanged(selectedUnits)
    if next(selectedUnitsToHighlight) == nil then return end
    local selectionSet = {}
    for _, unitID in ipairs(selectedUnits) do
        selectionSet[unitID] = true
    end
    for unitID in pairs(selectedUnitsToHighlight) do
        if selectionSet[unitID] then return end
    end
    selectedUnitsToHighlight = {}
end

-- Gathers screen-space positions for every currently-selected highlighted
-- unit that's still valid and on-screen (sz < 1). Returns nil if there's
-- nothing drawable this frame (e.g. everything highlighted died or is
-- off-screen).
local function GatherHighlightRenderData()
    local teamColor = nil
    local unitName = ""
    local unitCount = 0
    local units = {}
    local screenPositions = {}

    for unitID, highlight in pairs(selectedUnitsToHighlight) do
        if Spring.ValidUnitID(unitID) then
            local x, y, z = Spring.GetUnitPosition(unitID)
            if x then
                teamColor = highlight.teamColor
                unitName = highlight.unitName
                unitCount = unitCount + 1

                local sx, sy, sz = Spring.WorldToScreenCoords(x, y, z)
                if sz and sz < 1 then
                    table.insert(units, {x = x, y = y, z = z, sx = sx, sy = sy})
                    table.insert(screenPositions, {sx = sx, sy = sy})
                end
            end
        end
    end

    if not teamColor or unitCount == 0 or #screenPositions == 0 then
        return nil
    end

    return teamColor, unitName, unitCount, units, screenPositions
end

-- Draws the lines from the label anchor to each highlighted unit, plus a
-- circle marker around each unit.
local function DrawHighlightConnectorsAndCircles(units, avgSx, avgSy, teamColor)
    gl.LineWidth(2)
    gl.Color(teamColor[1], teamColor[2], teamColor[3], 0.5)
    for _, unit in ipairs(units) do
        gl.BeginEnd(GL.LINES, function()
            gl.Vertex(avgSx, avgSy)
            gl.Vertex(unit.sx, unit.sy)
        end)
    end

    gl.LineWidth(2)
    gl.Color(teamColor[1], teamColor[2], teamColor[3], 0.8)
    for _, unit in ipairs(units) do
        local radius = 8
        gl.BeginEnd(GL.LINE_LOOP, function()
            for i = 0, 15 do
                local angle = (i / 16) * math.pi * 2
                gl.Vertex(unit.sx + math.cos(angle) * radius, unit.sy + math.sin(angle) * radius)
            end
        end)
    end
end

-- Draws the unit-name/quantity label panel centered at (avgSx, avgSy).
local function DrawHighlightInfoPanel(avgSx, avgSy, teamColor, unitName, unitCount)
    local fontSize = 18
    local quantityText = tostring(unitCount)
    local padding = 30

    local nameWidth = #unitName * fontSize * 0.6
    local qtyWidth = #quantityText * (fontSize + 4) * 0.6
    local panelWidth = math.max(nameWidth, qtyWidth) + padding * 2
    panelWidth = math.max(panelWidth, 180)
    local panelHeight = 95

    local px = avgSx - panelWidth/2
    local py = avgSy - panelHeight/2

    gl.Color(0.0, 0.0, 0.0, 0.9)
    gl.Rect(px, py, px + panelWidth, py + panelHeight)

    local borderWidth = 4
    gl.Color(teamColor[1], teamColor[2], teamColor[3], 0.95)
    gl.Rect(px, py, px + borderWidth, py + panelHeight)

    gl.Color(1, 1, 1, 1)
    gl.Text(unitName, avgSx, avgSy + 18, fontSize, "cvO")

    local qtySize = fontSize + 6
    gl.Color(teamColor[1] * 1.2, teamColor[2] * 1.2, teamColor[3] * 1.2, 1.0)
    gl.Text(quantityText, avgSx, avgSy - 20, qtySize, "cvO")
end

function widget:DrawScreen()
    if Spring.IsGUIHidden() or next(selectedUnitsToHighlight) == nil then
        return
    end

    local teamColor, unitName, unitCount, units, screenPositions = GatherHighlightRenderData()
    if not teamColor then
        return
    end

    local avgSx, avgSy = 0, 0
    for _, pos in ipairs(screenPositions) do
        avgSx = avgSx + pos.sx
        avgSy = avgSy + pos.sy
    end
    avgSx = avgSx / #screenPositions
    avgSy = avgSy / #screenPositions

    local billboardOffsetY = 200
    avgSy = avgSy + billboardOffsetY

    DrawHighlightConnectorsAndCircles(units, avgSx, avgSy, teamColor)
    DrawHighlightInfoPanel(avgSx, avgSy, teamColor, unitName, unitCount)

    gl.LineWidth(1)
end

function widget:Shutdown()
    Spring.Echo(WIDGET_NAME .. ": Shutting down widget...")

    if widget.rmlContext and dm_handle then
        widget.rmlContext:RemoveDataModel(MODEL_NAME)
        dm_handle = nil
    end

    if document then
        document:Close()
        document = nil
    end

    widget.rmlContext = nil
    completedConstructionsHistory = {}
    completedByTeamAndDef = {}
    completedRecordsByTeam = {}
    completedDirtyByTeam = {}
    cachedCompletedConstructionsByTeam = {}
    cachedUniqueCompletedByTeam = {}
    teamColorCache = {}
    teamNameCache = {}
    knownTeamIDs = {}
    knownIconOrderByTeam = {}
    knownUniqueCompletedOrderByTeam = {}
    knownCompletedOrderByTeam = {}
    knownActiveConstructionOrderByTeam = {}
    activeConstructionRecordsByTeam = {}

    Spring.Echo(WIDGET_NAME .. ": Shutdown complete")
end