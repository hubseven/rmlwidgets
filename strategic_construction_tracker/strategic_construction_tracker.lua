-- Beyond All Reason widget: tracks construction and completion of strategic buildings (fusion, T2 labs, nukes, experimentals, etc) across all teams.
if not RmlUi then
    return
end

local widget = widget
local WIDGET_NAME = "Strategic Construction Tracker"
local MODEL_NAME = "strategic_construction_tracker"
local WIDGET_DIR = "luaui/rmlwidgets/strategic_construction_tracker"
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
local spGetMyTeamID = Spring.GetMyTeamID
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
local myTeamID = 0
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

local commanderRecordByTeam = {}

-- Teams that have ever had active or completed constructions. Kept permanently
-- (never removed) so a team's slot in dm_handle.teams never shifts position -
-- RmlUi's data-for matches rows by array index, and reshuffling that index
-- mid-game (e.g. when a team's last building is destroyed) caused it to
-- transiently rebind a stale row to the wrong team's nested data, producing
-- "Could not get value from data variable" spam. Visibility for teams with no
-- current activity is handled in the .rml via data-if, not by removing them here.
local knownTeamIDs = {}

-- Same index-stability problem as knownTeamIDs, but for the nested per-team
-- arrays that are also fed to a data-for: aggregated_icons and unique_completed
-- are rebuilt every update and re-sorted by a value (count) or alphabetically,
-- so a newly-discovered unit type could get inserted in the middle of the
-- array instead of appended, reshuffling the position of every entry after it.
-- These record first-seen order per team ([teamID] = {unitDefID, ...}) so
-- already-placed entries never move; new types are only ever appended.
local knownIconOrderByTeam = {}
local knownUniqueCompletedOrderByTeam = {}

-- Same problem again for active_constructions, keyed by unitID instead of
-- unitDefID since every in-progress construction is its own row. Unlike
-- aggregated_icons/unique_completed, entries here are never dropped from the
-- source map either (see activeConstructionRecordsByTeam below) - a
-- completed/destroyed construction's row is tombstoned (record.removed =
-- true) rather than removed, and hidden via data-if in the .rml, so the
-- source map itself never shrinks and no index ever permanently shifts.
-- The data-if (and the data-attr-* for unit_id/is_completed) live on a
-- child of the data-for element, not on the data-for element itself -
-- putting any per-row binding directly on the same element as data-for
-- races with data-for's own instantiation of a brand-new index and
-- produced "Could not get value from data variable" warnings for
-- active_constructions[N] specifically (the one place in this file where
-- a data-for element also carried its own per-row bindings). Bindings on
-- a child element, evaluated only after data-for has already created the
-- row, don't have that race.
-- (A variant of this that reused one persistent, in-place-mutated array per
-- team - instead of BuildInDiscoveryOrder handing back a fresh table every
-- update - was tried and measured *worse*: it reintroduced a large burst of
-- warnings at the very first update that populates a team's data, which the
-- fresh-table-every-update approach here does not have. Rebuilding fresh
-- every update, even though counterintuitive, is what RmlUi's diffing here
-- seems to actually need.)
local knownActiveConstructionOrderByTeam = {}

-- Persistent per-team, per-unit construction records: [teamID][unitID] = {..,
-- removed = bool}. Mutated in place every update rather than rebuilt, so a
-- unit's entry (and therefore its position via knownActiveConstructionOrderByTeam)
-- is permanent for the life of the widget once created.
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

local function InitializeTrackingTables()
    trackedConstructions = {}
    trackedCommanders = {}

    local allUnits = spGetAllUnits()
    for _, unitID in ipairs(allUnits) do
        local unitDefID = spGetUnitDefID(unitID)
        if unitDefID then
            local unitDef = UnitDefs[unitDefID]
            local unitTeam = spGetUnitTeam(unitID)

            if ShouldTrackUnit(unitID, unitTeam) then
                if unitDef and TrackedUnitsStore.IsTracked(unitDef.name) then
                    trackedConstructions[unitID] = {
                        unitID = unitID,
                        unitDefID = unitDefID,
                        team = unitTeam,
                        buildProgress = 0
                    }
                end

                if trackCommanders and IsCommander(unitDefID) then
                    trackedCommanders[unitTeam] = {
                        unitID = unitID,
                        unitDefID = unitDefID
                    }
                end
            end
        end
    end
end

local function RebuildTrackingTables()
    teamColorCache = {}
    teamNameCache = {}
    completedConstructionsHistory = {}
    completedByTeamAndDef = {}
    completedRecordsByTeam = {}
    commanderRecordByTeam = {}
    knownTeamIDs = {}
    knownIconOrderByTeam = {}
    knownUniqueCompletedOrderByTeam = {}
    knownActiveConstructionOrderByTeam = {}
    activeConstructionRecordsByTeam = {}
    InitializeTrackingTables()
end

-- Re-syncs trackedConstructions with the tracked-units store without touching
-- completed-construction history or commander records, so editing the tracked
-- list mid-game doesn't wipe stats already shown for other teams.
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
                local unitDef = UnitDefs[unitDefID]
                local unitTeam = spGetUnitTeam(unitID)

                if unitDef and TrackedUnitsStore.IsTracked(unitDef.name) and ShouldTrackUnit(unitID, unitTeam) then
                    trackedConstructions[unitID] = {
                        unitID = unitID,
                        unitDefID = unitDefID,
                        team = unitTeam,
                        buildProgress = 0
                    }
                end
            end
        end
    end
end

-- Re-syncs commander tracking with the trackCommanders setting, without touching
-- construction tracking or completed-construction history.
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
            if ShouldTrackUnit(unitID, unitTeam) then
                trackedCommanders[unitTeam] = {
                    unitID = unitID,
                    unitDefID = unitDefID
                }
            end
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

    myTeamID = Spring.GetMyTeamID()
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

function widget:SelectConstruction(event)
    local element = event.current_element
    if not element then
        return false
    end

    if element:GetAttribute("data-is-dead") == "true" then
        local x = tonumber(element:GetAttribute("data-pos-x"))
        local y = tonumber(element:GetAttribute("data-pos-y"))
        local z = tonumber(element:GetAttribute("data-pos-z"))
        if x and y and z then
            Spring.SetCameraTarget(x, y, z, 1)
            return true
        end
        return false
    end

    local unitID = tonumber(element:GetAttribute("data-unit-id"))
    local unitDefID = tonumber(element:GetAttribute("data-unit-def-id"))
    local teamID = tonumber(element:GetAttribute("data-team-id"))
    local isCompleted = element:GetAttribute("data-is-completed") == "true"

    if isCompleted and not unitID then

        if unitDefID and teamID then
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

            if count > 0 then
                local centerX, centerY, centerZ = sumX / count, sumY / count, sumZ / count
                Spring.SelectUnitArray(validUnitIDs)
                Spring.SetCameraTarget(centerX, centerY, centerZ, 1)
                return true
            end
        end
    elseif unitID and Spring.ValidUnitID(unitID) then
        local x, y, z = Spring.GetUnitPosition(unitID)
        Spring.SelectUnitArray({unitID})
        if x then
            Spring.SetCameraTarget(x, y, z, 1)
        end
        return true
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

function GetCurrentConstructions()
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

                    trackedConstructions[unitID] = nil
                end
            end
        end
    end

    return activeConstructions
end

function ShouldTrackUnit(unitID, unitTeam)
    if isSpectator and fullView then
        return true
    else
        return spIsUnitAllied(unitID)
    end
end

function GetTeamDisplayName(teamID)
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

-- Builds a display array from dataMap (keyed by unit_def_id) in a stable,
-- append-only order: entries already recorded in orderByTeam[teamID] keep
-- their position forever, and newly-discovered keys are appended at the end.
-- This avoids the array reshuffling that comes from re-sorting by a value
-- (count, name) every update, which corrupts RmlUi's index-based data-for
-- row bindings for nested arrays - see the knownIconOrderByTeam comment.
local function BuildInDiscoveryOrder(orderByTeam, teamID, dataMap)
    local order = orderByTeam[teamID]
    if not order then
        order = {}
        orderByTeam[teamID] = order
    end

    local seen = {}
    for _, key in ipairs(order) do
        seen[key] = true
    end
    for key in pairs(dataMap) do
        if not seen[key] then
            table.insert(order, key)
            seen[key] = true
        end
    end

    local result = {}
    for _, key in ipairs(order) do
        if dataMap[key] then
            table.insert(result, dataMap[key])
        end
    end
    return result
end

function UpdateRMLuiData()
    if not dm_handle then return end

    SaveHoverMenuScrollPositions()

    dm_handle.collapsed = collapsed
    dm_handle.collapse_symbol = collapsed and "+" or "−"

    local activeConstructions = GetCurrentConstructions()

    UpdateCommanderRecords()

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

    dm_handle.categories = BuildCategoriesArray(categoryData)

    local teamGroups = {}
    local totalConstructions = 0

    -- Tombstone every existing record before re-scanning this frame's active
    -- constructions below; anything still genuinely active gets removed = false
    -- restored a few lines down, anything absent (completed/destroyed since
    -- last update) stays tombstoned - see activeConstructionRecordsByTeam above.
    for _, teamRecords in pairs(activeConstructionRecordsByTeam) do
        for _, record in pairs(teamRecords) do
            record.removed = true
        end
    end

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
            record.removed = false

            teamGroups[data.team].total_progress = teamGroups[data.team].total_progress + data.buildProgress
        end
    end

    for teamID, records in pairs(completedRecordsByTeam) do
        if not teamGroups[teamID] then
            teamGroups[teamID] = CreateTeamGroup(teamID)
        end

        for _, record in pairs(records) do
            table.insert(teamGroups[teamID].completed_constructions, record)
        end
    end

    for teamID in pairs(commanderRecordByTeam) do
        if not teamGroups[teamID] then
            teamGroups[teamID] = CreateTeamGroup(teamID)
        end
    end

    -- Always include every team that has ever qualified for the list, even if it
    -- currently has nothing active or completed (e.g. its only building was just
    -- destroyed). This keeps dm_handle.teams a stable, append-only array so a
    -- team's row never changes index - see the knownTeamIDs comment above.
    for teamID in pairs(knownTeamIDs) do
        if not teamGroups[teamID] then
            teamGroups[teamID] = CreateTeamGroup(teamID)
        end
    end

    for teamID, teamData in pairs(teamGroups) do
        -- activeConstructionRecordsByTeam entries are tombstoned, never deleted
        -- (see above), so this array only ever grows - it also includes
        -- completed/destroyed rows, hidden client-side via data-if on
        -- construction.removed. activeCount below must therefore be counted,
        -- not taken from the array length.
        teamData.active_constructions = BuildInDiscoveryOrder(knownActiveConstructionOrderByTeam, teamID, activeConstructionRecordsByTeam[teamID] or {})

        local activeCount = 0
        for _, construction in ipairs(teamData.active_constructions) do
            if not construction.removed then
                activeCount = activeCount + 1
            end
        end
        local completedCount = #teamData.completed_constructions

        teamData.total_count = activeCount
        teamData.completed_count = completedCount
        teamData.has_active = activeCount > 0
        teamData.has_completed = completedCount > 0

        if teamData.has_active or teamData.has_completed then
            knownTeamIDs[teamID] = true
        end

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
            if not construction.removed then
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
        end

        teamData.aggregated_icons = BuildInDiscoveryOrder(knownIconOrderByTeam, teamID, iconMap)

        table.sort(teamData.completed_constructions, function(a, b)
            return a.completion_time > b.completion_time
        end)

        local uniqueCompletedMap = {}
        for _, completed in ipairs(teamData.completed_constructions) do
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

        teamData.unique_completed = BuildInDiscoveryOrder(knownUniqueCompletedOrderByTeam, teamID, uniqueCompletedMap)
    end

    -- A team's commander is only ever shown alongside its own tracked construction
    -- activity (see teamData.has_commander below) - a commander alone should never
    -- pull an otherwise-idle team into the list. Iterate knownTeamIDs (not
    -- teamGroups directly) since teamGroups also holds commander-only entries
    -- from the seeding loop above, which must stay excluded. teamGroups is
    -- guaranteed to have an entry for every knownTeamIDs member by this point.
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
    myTeamID = spGetMyTeamID()

    RebuildTrackingTables()
end

function widget:UnitCreated(unitID, unitDefID, unitTeam, builderID)
    local unitDef = UnitDefs[unitDefID]

    if unitDef and TrackedUnitsStore.IsTracked(unitDef.name) then
        if ShouldTrackUnit(unitID, unitTeam) then
            trackedConstructions[unitID] = {
                unitID = unitID,
                unitDefID = unitDefID,
                team = unitTeam,
                buildProgress = 0
            }
        end
    end

    if trackCommanders and IsCommander(unitDefID) then
        if ShouldTrackUnit(unitID, unitTeam) then
            trackedCommanders[unitTeam] = {
                unitID = unitID,
                unitDefID = unitDefID
            }
        end
    end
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

function widget:DrawScreen()
    if Spring.IsGUIHidden() or next(selectedUnitsToHighlight) == nil then
        return
    end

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

    if teamColor and unitCount > 0 and #screenPositions > 0 then
        local avgSx, avgSy = 0, 0
        for _, pos in ipairs(screenPositions) do
            avgSx = avgSx + pos.sx
            avgSy = avgSy + pos.sy
        end
        avgSx = avgSx / #screenPositions
        avgSy = avgSy / #screenPositions

        local billboardOffsetY = 200
        avgSy = avgSy + billboardOffsetY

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

        gl.LineWidth(1)
    end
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
    teamColorCache = {}
    teamNameCache = {}
    knownTeamIDs = {}
    knownIconOrderByTeam = {}
    knownUniqueCompletedOrderByTeam = {}
    knownActiveConstructionOrderByTeam = {}
    activeConstructionRecordsByTeam = {}

    Spring.Echo(WIDGET_NAME .. ": Shutdown complete")
end