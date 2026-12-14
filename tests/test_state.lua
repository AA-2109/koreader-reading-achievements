local core = require("core")
local cfg = core.config()
local KEY = string.rep("d", 32)

local function earned_state()
    local s = core.new_state("book-fp", "install-1")
    core.add_milestones(s, cfg, { [25] = "500 V-Bucks" })
    for i = 0, 29 do
        core.record_visit(s, { frac_start = i / 100,
            frac_end = (i + 1) / 100, words = 250, dwell = 100 }, cfg)
    end
    core.sign_state(s, KEY)
    return s
end

run("signed state verifies", function()
    local s = earned_state()
    assert_true(core.verify_state(s, KEY))
    local loaded, ok = core.sanitize_loaded(s, KEY)
    assert_true(ok)
    assert_near(core.verified_percent(loaded), 30)
    assert_true(loaded.achievements[1].unlocked)
end)

run("editing credit breaks signature and wipes progress", function()
    local s = earned_state()
    s.intervals = { { 0, 1 } }  -- kid edits sidecar: whole book!
    local loaded, ok = core.sanitize_loaded(s, KEY)
    assert_true(not ok)
    assert_true(loaded.tampered)
    assert_near(core.verified_percent(loaded), 0)
    assert_true(not loaded.achievements[1].unlocked)
    -- definitions survive so parent need not recreate them
    assert_eq(#loaded.achievements, 4)
end)

run("lowering a threshold breaks signature", function()
    local s = earned_state()
    s.achievements[4].threshold = 1
    assert_true(not core.verify_state(s, KEY))
end)

run("flipping unlocked flag breaks signature", function()
    local s = earned_state()
    s.achievements[4].unlocked = true
    assert_true(not core.verify_state(s, KEY))
end)

run("editing reward label breaks signature", function()
    local s = earned_state()
    s.achievements[1].reward_label = "999999 V-Bucks"
    assert_true(not core.verify_state(s, KEY))
end)

run("editing completion record breaks signature", function()
    local s = earned_state()
    s.achievements[1].unlock_seconds = 999999
    assert_true(not core.verify_state(s, KEY))
end)

run("state from another book/install does not verify as this one", function()
    local s = earned_state()
    -- signature is over fingerprint+install; a different key
    -- (other device) fails, and main.lua also checks binding
    assert_true(not core.verify_state(s, string.rep("e", 32)))
    local s2 = earned_state()
    s2.fingerprint = "other-book"
    assert_true(not core.verify_state(s2, KEY))
end)

run("missing signature is tampering", function()
    local s = earned_state()
    s.signature = nil
    local _, ok = core.sanitize_loaded(s, KEY)
    assert_true(not ok)
end)

run("garbage state rejected", function()
    assert_eq(core.sanitize_loaded(nil, KEY), nil)
    assert_eq(core.sanitize_loaded("junk", KEY), nil)
end)

run("canonical form stable across equivalent states", function()
    local a, b = earned_state(), earned_state()
    assert_eq(core.canonical_state(a), core.canonical_state(b))
    assert_eq(a.signature, b.signature)
end)
