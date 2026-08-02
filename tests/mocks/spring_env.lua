-- Minimal fake Spring/RmlUi/VFS/gl environment so the widget's real .lua
-- files can be loaded and driven outside the BAR engine. Only implements
-- what strategic_construction_tracker.lua and tracked_units_store.lua
-- actually call. Runs under system Lua 5.3 (the engine embeds a Lua 5.1
-- fork with no standalone binary on this machine) -- fine for the
-- algorithmic/structural issues these tests target, not a source of
-- version-quirk false positives/negatives here.
local M = {}

local realOpen = io.open
local state

local function newState()
    return {
        units = {},
        teamColors = {},
        configStrings = {},
        spectating = false,
        fullView = false,
        gameFrame = 1,
        guiHidden = false,
        gameSeconds = 0,
        lastDataModel = nil,
        ioRedirectFrom = nil,
        ioRedirectTo = nil,
        echoLog = {},
    }
end

local function redirectPath(path)
    if not state.ioRedirectTo or type(path) ~= "string" then
        return path
    end
    local idx = path:find(state.ioRedirectFrom, 1, true)
    if not idx then
        return path
    end
    return state.ioRedirectTo .. path:sub(idx + #state.ioRedirectFrom)
end

-- Installs all mocked globals. Call once per process before loading any
-- widget file; call M.reset() between independent widget instances within
-- the same process.
function M.install()
    state = newState()

    io.open = function(path, mode)
        return realOpen(redirectPath(path), mode)
    end

    _G.Spring = {}
    local Spring = _G.Spring

    function Spring.GetUnitHealth(unitID)
        local u = state.units[unitID]
        if not u then return nil end
        return u.health, u.maxHealth, 0, 0, u.buildProgress
    end

    function Spring.GetUnitDefID(unitID)
        local u = state.units[unitID]
        return u and u.defID or nil
    end

    function Spring.GetUnitTeam(unitID)
        local u = state.units[unitID]
        return u and u.team or nil
    end

    function Spring.GetUnitPosition(unitID)
        local u = state.units[unitID]
        if not u then return nil end
        return u.x, u.y, u.z
    end

    function Spring.IsUnitAllied(unitID)
        return state.units[unitID] ~= nil
    end

    function Spring.GetSpectatingState()
        return state.spectating, state.fullView
    end

    function Spring.GetPlayerInfo(playerID)
        return nil
    end

    function Spring.GetPlayerList()
        return {}
    end

    function Spring.GetAllUnits()
        local list = {}
        for unitID in pairs(state.units) do
            list[#list + 1] = unitID
        end
        return list
    end

    function Spring.GetConfigString(key, default)
        local v = state.configStrings[key]
        if v == nil then return default end
        return v
    end

    function Spring.SetConfigString(key, value)
        state.configStrings[key] = value
    end

    function Spring.GetGameFrame()
        return state.gameFrame
    end

    function Spring.IsGUIHidden()
        return state.guiHidden
    end

    function Spring.GetGameSpeed()
        return 1, 1, false
    end

    function Spring.GetGameSeconds()
        return state.gameSeconds
    end

    function Spring.GetTeamColor(teamID)
        local c = state.teamColors[teamID] or { 0.5, 0.5, 0.5 }
        return c[1], c[2], c[3]
    end

    function Spring.ValidUnitID(unitID)
        return state.units[unitID] ~= nil
    end

    function Spring.SelectUnitArray(units) end

    function Spring.SetCameraTarget(x, y, z, t) end

    function Spring.CreateDir(path)
        os.execute('mkdir -p "' .. redirectPath(path) .. '"')
    end

    function Spring.Echo(...)
        local parts = {}
        for i = 1, select("#", ...) do
            parts[#parts + 1] = tostring((select(i, ...)))
        end
        state.echoLog[#state.echoLog + 1] = table.concat(parts, " ")
    end

    function Spring.WorldToScreenCoords(x, y, z)
        return 0, 0, 0
    end

    Spring.I18N = nil

    _G.RmlUi = {}
    function _G.RmlUi.GetContext(name)
        local ctx = {}
        function ctx:OpenDataModel(modelName, initial)
            state.lastDataModel = initial
            return initial
        end
        function ctx:LoadDocument(path, widgetTable)
            return {
                GetElementById = function() return nil end,
                Show = function() end,
                Hide = function() end,
                ReloadStyleSheet = function() end,
            }
        end
        function ctx:RemoveDataModel(modelName) end
        return ctx
    end

    _G.VFS = {}
    function _G.VFS.Include(path)
        if path == "gamedata/icontypes.lua" then
            return {}
        end
        local idx = path:find("strategic_construction_tracker/", 1, true)
        if idx then
            local suffix = path:sub(idx + #"strategic_construction_tracker/")
            local fullPath = M.repoRoot .. "/strategic_construction_tracker/" .. suffix
            local chunk = assert(loadfile(fullPath))
            return chunk()
        end
        error("VFS.Include: unmocked path " .. tostring(path))
    end

    _G.gl = setmetatable({}, { __index = function() return function() end end })
    _G.GL = setmetatable({}, { __index = function() return 0 end })
    _G.WG = {}
end

-- Point every access to a "luaui/rmlwidgets/strategic_construction_tracker"
-- relative path (real or probed-prefix form) at toDir instead, so
-- widget:Initialize's on-disk probing and tracked_units_store.lua's file
-- I/O never touch this repo's actual files.
function M.setIORedirect(toDir)
    state.ioRedirectFrom = "luaui/rmlwidgets/strategic_construction_tracker"
    state.ioRedirectTo = toDir
end

function M.reset()
    local ioFrom, ioTo = state and state.ioRedirectFrom, state and state.ioRedirectTo
    state = newState()
    state.ioRedirectFrom, state.ioRedirectTo = ioFrom, ioTo
end

function M.spawnUnit(unitID, defID, teamID, buildProgress)
    state.units[unitID] = {
        defID = defID,
        team = teamID,
        buildProgress = buildProgress == nil and 1.0 or buildProgress,
        health = 1,
        maxHealth = 1,
        x = 0, y = 0, z = 0,
    }
end

function M.setBuildProgress(unitID, progress)
    local u = state.units[unitID]
    if u then u.buildProgress = progress end
end

function M.destroyUnit(unitID)
    state.units[unitID] = nil
end

function M.getLastDataModel()
    return state.lastDataModel
end

function M.getEchoLog()
    return state.echoLog
end

return M
