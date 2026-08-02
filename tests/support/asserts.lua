-- Zero-dependency test registration/assertion helpers (no busted/luarocks
-- available on this machine -- see tests/run_lua_tests.sh header).
local M = {}

local passCount = 0
local failures = {}

function M.assertTrue(cond, msg)
    if not cond then
        error(msg or "expected true, got false", 2)
    end
end

function M.assertEqual(actual, expected, msg)
    if actual ~= expected then
        error(string.format("%s: expected %s, got %s", msg or "assertEqual",
            tostring(expected), tostring(actual)), 2)
    end
end

function M.assertNil(actual, msg)
    if actual ~= nil then
        error(string.format("%s: expected nil, got %s", msg or "assertNil", tostring(actual)), 2)
    end
end

function M.test(name, fn)
    local ok, err = pcall(fn)
    if ok then
        print("  PASS  " .. name)
        passCount = passCount + 1
    else
        print("  FAIL  " .. name .. " -- " .. tostring(err))
        failures[#failures + 1] = name
    end
end

function M.summary()
    print(string.format("%d passed, %d failed", passCount, #failures))
    if #failures > 0 then
        os.exit(1)
    end
end

return M
