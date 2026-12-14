-- Syntax-check every plugin Lua file (compile only; main/_meta
-- require KOReader and are never executed here).
local files = { "_meta.lua", "main.lua", "core.lua", "i18n.lua" }
for _, name in ipairs(files) do
    run("syntax: " .. name, function()
        local chunk, err = loadfile(PLUGIN_DIR .. "/" .. name)
        assert_true(chunk ~= nil, tostring(err))
    end)
end
