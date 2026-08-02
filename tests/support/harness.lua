-- Loads the real widget files into the mocked environment and drives them
-- purely through their public widget:* callback API -- no production code
-- is modified or peeked into directly. Assumes the process cwd is the repo
-- root (tests/run_lua_tests.sh and every test file cd there first).
local REPO_ROOT = "."

local SpringMock = dofile(REPO_ROOT .. "/tests/mocks/spring_env.lua")
local Fixture = dofile(REPO_ROOT .. "/tests/support/unit_defs_fixture.lua")

SpringMock.repoRoot = REPO_ROOT

local Harness = {}
Harness.SpringMock = SpringMock
Harness.Fixture = Fixture

-- Full update-tick cadence: strategic_construction_tracker.lua's
-- UPDATE_FREQUENCY local (GameFrame calls per UpdateRMLuiData refresh at
-- normal game speed). Kept in sync by hand since it's not exported.
Harness.UPDATE_FREQUENCY = 30

local tmpDirCounter = 0
local function makeTempDir()
    tmpDirCounter = tmpDirCounter + 1
    local dir = os.tmpname()
    os.remove(dir)
    dir = dir .. "-sct-test-" .. tmpDirCounter
    os.execute('mkdir -p "' .. dir .. '"')
    return dir
end

-- opts:
--   unitDefs, unitDefNames: override the default real-tracked-units fixture
--   extraSyntheticDefs: number of extra non-tracked defs to add
function Harness.newWidget(opts)
    opts = opts or {}

    SpringMock.install()

    local ioDir = makeTempDir()
    local placeholder = assert(io.open(ioDir .. "/strategic_construction_tracker.rcss", "w"))
    placeholder:close()
    SpringMock.setIORedirect(ioDir)

    if opts.unitDefs then
        _G.UnitDefs, _G.UnitDefNames = opts.unitDefs, opts.unitDefNames
    else
        _G.UnitDefs, _G.UnitDefNames = Fixture.build(REPO_ROOT)
    end

    if opts.extraSyntheticDefs and opts.extraSyntheticDefs > 0 then
        Fixture.addSyntheticDefs(_G.UnitDefs, _G.UnitDefNames, opts.extraSyntheticDefs)
    end

    _G.widget = {}
    local chunk = assert(loadfile(REPO_ROOT .. "/strategic_construction_tracker/strategic_construction_tracker.lua"))
    chunk()
    local w = _G.widget

    return {
        widget = w,
        ioDir = ioDir,
        tick = function(self, frames)
            frames = frames or Harness.UPDATE_FREQUENCY
            for _ = 1, frames do
                w:GameFrame()
            end
        end,
        model = function(self)
            return SpringMock.getLastDataModel()
        end,
    }
end

return Harness
