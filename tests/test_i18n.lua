local i18n = require("i18n")

run("i18n: every key used in main.lua exists", function()
    local f = assert(io.open(PLUGIN_DIR .. "/main.lua", "r"))
    local src = f:read("*a")
    f:close()
    local missing = {}
    for key in string.gmatch(src, 'i18n%.t%("([%w_]+)"') do
        if not i18n.strings[key] then missing[#missing + 1] = key end
    end
    assert_eq(#missing, 0, "missing: " .. table.concat(missing, ","))
end)

run("i18n: formatting works", function()
    assert_eq(i18n.t("verified_so_far", 42),
        "Verified reading: 42% of this book")
end)
