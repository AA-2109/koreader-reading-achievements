-- Test runner: lua5.4 tests/run_tests.lua (also LuaJIT / 5.1)
local script_dir = arg and arg[0]
    and string.match(arg[0], "^(.*)/[^/]*$") or "tests"
local plugin_dir = script_dir .. "/../achievements.koplugin"
PLUGIN_DIR = plugin_dir
package.path = plugin_dir .. "/?.lua;" .. script_dir .. "/?.lua;"
    .. package.path

local passed, failed = 0, 0
local failures = {}

function run(name, fn)
    local ok, err = pcall(fn)
    if ok then
        passed = passed + 1
        print("PASS " .. name)
    else
        failed = failed + 1
        failures[#failures + 1] = name .. ": " .. tostring(err)
        print("FAIL " .. name .. " — " .. tostring(err))
    end
end

function assert_eq(got, want, msg)
    if got ~= want then
        error((msg or "assert_eq") .. ": expected " .. tostring(want)
              .. ", got " .. tostring(got), 2)
    end
end

function assert_true(v, msg)
    if not v then error(msg or "expected true, got " .. tostring(v), 2) end
end

function assert_near(got, want, eps, msg)
    if math.abs(got - want) > (eps or 1e-9) then
        error((msg or "assert_near") .. ": expected " .. tostring(want)
              .. ", got " .. tostring(got), 2)
    end
end

local files = { "test_credit", "test_crypto", "test_state",
                "test_unlock",
                "test_i18n", "test_syntax" }
if arg and #arg > 0 then files = arg end
for _, name in ipairs(files) do
    dofile(script_dir .. "/" .. name .. ".lua")
end

print(string.format("\n%d passed, %d failed", passed, failed))
if failed > 0 then
    for _, f in ipairs(failures) do print("  " .. f) end
    os.exit(1)
end
