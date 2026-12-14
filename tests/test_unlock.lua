local core = require("core")
local cfg = core.config()
local KEY = string.rep("d", 32)

-- State where the 25% milestone is unlocked with a completion
-- record (30 pages x 100 s dwell, capped verified time).
local function earned_state()
    local s = core.new_state("book-fp", "install-1")
    core.add_milestones(s, cfg, { [25] = "500 V-Bucks",
                                   [90] = "A pizza" })
    for i = 0, 29 do
        core.record_visit(s, { frac_start = i / 100,
            frac_end = (i + 1) / 100, words = 250, dwell = 100,
            now = 1797000000 }, cfg)
    end
    return s
end

run("unlock snapshots completion record", function()
    local s = earned_state()
    local ach = s.achievements[1]
    assert_true(ach.unlocked)
    assert_eq(ach.unlocked_at, 1797000000)
    assert_true(ach.unlock_percent >= 25)
    assert_true(ach.unlock_seconds > 0)
    -- later reading must not change the earned record/code
    local code = core.unlock_code(KEY, s, ach)
    for i = 30, 60 do
        core.record_visit(s, { frac_start = i / 100,
            frac_end = (i + 1) / 100, words = 250, dwell = 100,
            now = 1797009999 }, cfg)
    end
    assert_eq(core.unlock_code(KEY, s, ach), code)
end)

run("unlock code format and alphabet", function()
    local s = earned_state()
    local code = core.unlock_code(KEY, s, s.achievements[1])
    assert_true(string.match(code,
        "^....%-....%-....$") ~= nil, code)
    for c in string.gmatch(code, "[^%-]") do
        assert_true(string.find(core.CODE_ALPHABET, c, 1, true),
            "char not in alphabet: " .. c)
        assert_true(not string.find("0O1IL", c, 1, true),
            "ambiguous char: " .. c)
    end
end)

run("unlock code deterministic, distinct per book/achievement/key",
function()
    local s = earned_state()
    local ach = s.achievements[1]
    local code = core.unlock_code(KEY, s, ach)
    assert_eq(core.unlock_code(KEY, earned_state(),
        earned_state().achievements[1]), code)
    -- different book
    local s2 = earned_state()
    s2.fingerprint = "other-book"
    assert_true(core.unlock_code(KEY, s2, ach) ~= code)
    -- different device/install
    local s3 = earned_state()
    s3.install_id = "install-2"
    assert_true(core.unlock_code(KEY, s3, ach) ~= code)
    -- different device key
    assert_true(core.unlock_code(string.rep("e", 32), s, ach)
        ~= code)
    -- different achievement (same stats bucket)
    local other = { id = "pct50", title = "Halfway there",
        kind = "percent", threshold = 50, unlocked = true,
        unlock_percent = ach.unlock_percent,
        unlock_seconds = ach.unlock_seconds }
    assert_true(core.unlock_code(KEY, s, other) ~= code)
    -- different completion stats bucket
    local slower = { id = ach.id, title = ach.title,
        kind = ach.kind, threshold = ach.threshold,
        unlocked = true, unlock_percent = ach.unlock_percent,
        unlock_seconds = ach.unlock_seconds + 3600 }
    assert_true(core.unlock_code(KEY, s, slower) ~= code)
end)

run("locked achievement has no code", function()
    local s = earned_state()
    assert_true(not s.achievements[4].unlocked)
    assert_eq(core.unlock_code(KEY, s, s.achievements[4]), nil)
end)

run("normalize_code accepts case/dash/space variants", function()
    local s = earned_state()
    local code = core.unlock_code(KEY, s, s.achievements[1])
    assert_eq(core.normalize_code(code), code)
    assert_eq(core.normalize_code(string.lower(code)), code)
    assert_eq(core.normalize_code(
        string.gsub(code, "-", "")), code)
    assert_eq(core.normalize_code(
        "  " .. string.gsub(code, "-", " ") .. " "), code)
end)

run("normalize_code rejects malformed and bad check char",
function()
    local s = earned_state()
    local code = core.unlock_code(KEY, s, s.achievements[1])
    assert_eq(core.normalize_code(""), nil)
    assert_eq(core.normalize_code(nil), nil)
    assert_eq(core.normalize_code("XXXX-XXXX"), nil)
    assert_eq(core.normalize_code("XXXX-XXXX-XXXXX"), nil)
    assert_eq(core.normalize_code("0000-0000-0000"), nil)  -- 0 not in alphabet
    -- flip last (check) char to another alphabet char
    local last = string.sub(code, -1)
    local repl = last == "A" and "B" or "A"
    assert_eq(core.normalize_code(
        string.sub(code, 1, -2) .. repl), nil)
    -- flip a payload char: check char no longer matches
    local first = string.sub(code, 1, 1)
    local repl2 = first == "A" and "B" or "A"
    assert_eq(core.normalize_code(
        repl2 .. string.sub(code, 2)), nil)
end)

run("verify_unlock_code valid / forged / wrong book", function()
    local s = earned_state()
    local code = core.unlock_code(KEY, s, s.achievements[1])
    local ach = core.verify_unlock_code(KEY, s, code)
    assert_true(ach ~= nil)
    assert_eq(ach.id, "pct25")
    assert_eq(core.verify_unlock_code(KEY, s,
        string.lower(code)).id, "pct25")
    -- well-formed (valid check char) but invented code
    local forged = nil
    for _, cand in ipairs({ "AAAA-AAAA-AAAA", "BBBB-BBBB-BBBB",
            "2222-2222-2222", "ZZZZ-ZZZZ-ZZZZ" }) do
        local norm = core.normalize_code(cand)
        if norm and norm ~= code then forged = norm break end
    end
    -- construct a guaranteed well-formed forgery if needed:
    -- take real code, change payload, fix check via normalize
    -- rejection loop over first-char variants
    if not forged then
        for c in string.gmatch(core.CODE_ALPHABET, ".") do
            local cand = core.normalize_code(
                c .. string.sub(code, 2, -2) .. "A")
            if cand and cand ~= code then forged = cand break end
        end
    end
    assert_true(forged ~= nil)
    assert_eq(core.verify_unlock_code(KEY, s, forged), nil)
    -- real code, wrong book / wrong key
    local s2 = earned_state()
    s2.fingerprint = "other-book"
    assert_eq(core.verify_unlock_code(KEY, s2, code), nil)
    assert_eq(core.verify_unlock_code(
        string.rep("e", 32), s, code), nil)
    assert_eq(core.verify_unlock_code(KEY, s, "junk"), nil)
    assert_eq(core.verify_unlock_code(KEY, s, nil), nil)
end)

run("format_duration", function()
    assert_eq(core.format_duration(0), "under a minute")
    assert_eq(core.format_duration(59), "under a minute")
    assert_eq(core.format_duration(60), "1 min")
    assert_eq(core.format_duration(45 * 60), "45 min")
    assert_eq(core.format_duration(3600), "1 h")
    assert_eq(core.format_duration(2 * 3600 + 15 * 60),
        "2 h 15 min")
    assert_eq(core.format_duration(nil), "under a minute")
end)

run("certificate text: book completed + code + rewards line",
function()
    local s = core.new_state("book-fp", "install-1")
    core.add_milestones(s, cfg, { [90] = "A pizza" })
    for i = 0, 94 do
        core.record_visit(s, { frac_start = i / 100,
            frac_end = (i + 1) / 100, words = 250, dwell = 100,
            now = 1797000000 }, cfg)
    end
    local ach = s.achievements[4]
    assert_true(ach.unlocked)
    local code = core.unlock_code(KEY, s, ach)
    local text = core.certificate_text(s, ach, "The Hobbit", code)
    assert_true(string.find(text, "Book completed", 1, true))
    assert_true(string.find(text, "Finished the book", 1, true))
    assert_true(string.find(text, '"The Hobbit"', 1, true))
    assert_true(string.find(text, "Read time: ", 1, true))
    assert_true(string.find(text, "Verified reading: 9", 1, true))
    assert_true(string.find(text, "Completed: 20", 1, true))
    assert_true(string.find(text, "Reward: A pizza", 1, true))
    assert_true(string.find(text, code, 1, true))
    assert_true(string.find(text,
        "Show this to your parents for rewards.", 1, true))
end)

run("certificate without label/title still complete", function()
    local s = earned_state()
    local ach = s.achievements[1]
    local code = core.unlock_code(KEY, s, ach)
    local text = core.certificate_text(s, ach, "", code)
    assert_true(string.find(text, "Achievement unlocked", 1, true))
    assert_true(string.find(text, code, 1, true))
end)

run("reward label cleaning", function()
    assert_eq(core.clean_reward_label("  500   V-Bucks  "),
        "500 V-Bucks")
    assert_eq(core.clean_reward_label(""), nil)
    assert_eq(core.clean_reward_label("   "), nil)
    assert_eq(core.clean_reward_label(nil), nil)
    assert_eq(#core.clean_reward_label(string.rep("x", 100)), 60)
end)

run("legacy state migrates: secret wiped, credit kept", function()
    -- Build a pre-certificate state: achievement with encrypted
    -- reward blob, signed with the legacy canonical form.
    local s = earned_state()
    s.achievements[1].reward = { nonce = "aa", data = "bb",
                                  tag = "cc" }
    s.achievements[1].unlocked_at = nil
    s.achievements[1].unlock_percent = nil
    s.achievements[1].unlock_seconds = nil
    s.signature = core.to_hex(core.hmac(KEY,
        core.canonical_state_legacy(s)))
    local loaded, ok, migrated = core.sanitize_loaded(
        s, KEY, nil, 1797000000)
    assert_true(ok)
    assert_true(migrated)
    assert_eq(loaded.achievements[1].reward, nil)
    assert_true(loaded.achievements[1].unlocked)
    assert_near(core.verified_percent(loaded), 30)
    -- completion record filled from current stats, code works
    assert_eq(loaded.achievements[1].unlocked_at, 1797000000)
    local code = core.unlock_code(KEY, loaded,
        loaded.achievements[1])
    assert_true(code ~= nil)
    assert_eq(core.verify_unlock_code(KEY, loaded, code).id,
        "pct25")
    -- re-signed in new form verifies as current, not legacy
    core.sign_state(loaded, KEY)
    local _, ok2, migrated2 = core.sanitize_loaded(
        loaded, KEY, nil, 1797000000)
    assert_true(ok2)
    assert_true(not migrated2)
end)

run("tampered legacy state still wiped, secret gone", function()
    local s = earned_state()
    s.achievements[1].reward = { nonce = "aa", data = "bb",
                                  tag = "cc" }
    s.signature = core.to_hex(core.hmac(KEY,
        core.canonical_state_legacy(s)))
    s.intervals = { { 0, 1 } }  -- edit after signing
    local loaded, ok = core.sanitize_loaded(s, KEY, nil, 1797000000)
    assert_true(not ok)
    assert_true(loaded.tampered)
    assert_near(core.verified_percent(loaded), 0)
    assert_eq(loaded.achievements[1].reward, nil)
    assert_true(not loaded.achievements[1].unlocked)
end)

run("no secret storage API remains", function()
    assert_eq(core.encrypt_secret, nil)
    assert_eq(core.decrypt_secret, nil)
end)
