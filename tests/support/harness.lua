-- Loads the real widget files and drives them through widget:* callbacks. Assumes cwd is repo root.
local REPO_ROOT = "."

local SpringMock = dofile(REPO_ROOT .. "/tests/mocks/spring_env.lua")
local Fixture = dofile(REPO_ROOT .. "/tests/support/unit_defs_fixture.lua")

SpringMock.repoRoot = REPO_ROOT

local Harness = {}
Harness.SpringMock = SpringMock
Harness.Fixture = Fixture

-- Matches the widget's own UPDATE_FREQUENCY. Kept in sync by hand.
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

-- opts.unitDefs/unitDefNames override the fixture; opts.extraSyntheticDefs adds N filler defs.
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
