local core = require("core")
local cfg = core.config()  -- 150 wpm default

local function visit(state, a, b, words, dwell)
    return core.record_visit(state, {
        frac_start = a, frac_end = b, words = words, dwell = dwell,
    }, cfg)
end

-- 250 words at 150 wpm = 100 s required
run("required dwell scales with words", function()
    assert_near(core.required_dwell(250, cfg), 100)
    assert_near(core.required_dwell(125, cfg), 50)
    assert_near(core.required_dwell(500, cfg), 200)
end)

run("required dwell floor and cap", function()
    assert_eq(core.required_dwell(1, cfg), cfg.min_dwell)
    assert_eq(core.required_dwell(100000, cfg), cfg.max_required)
    assert_near(core.required_dwell(nil, cfg), 100)  -- default words
    assert_near(core.required_dwell(0, cfg), 100)
end)

run("count_words", function()
    assert_eq(core.count_words("one two  three\nfour"), 4)
    assert_eq(core.count_words(""), 0)
    assert_eq(core.count_words(nil), 0)
    assert_eq(core.count_words("Żaneta poszła do domu."), 4)
end)

run("full dwell credits the page interval", function()
    local s = core.new_state("fp", "inst")
    local ev = visit(s, 0, 0.01, 250, 100)
    assert_true(ev.credited)
    assert_near(core.verified_percent(s), 1)
end)

run("fast flipping earns nothing", function()
    local s = core.new_state("fp", "inst")
    for i = 0, 99 do
        local ev = visit(s, i / 100, (i + 1) / 100, 250, 1)
        assert_true(not ev.credited)
        assert_true(ev.fast_flip)
    end
    assert_near(core.verified_percent(s), 0)
    assert_eq(s.fast_flips, 100)
end)

run("jumping to last page earns only that page", function()
    local s = core.new_state("fp", "inst")
    visit(s, 0.99, 1.0, 250, 120)
    assert_near(core.verified_percent(s), 1)
end)

run("skipped pages can be read later for credit", function()
    local s = core.new_state("fp", "inst")
    visit(s, 0.5, 0.51, 250, 100)   -- jumped ahead, read it
    visit(s, 0, 0.01, 250, 100)     -- back to start, read it
    assert_near(core.verified_percent(s), 2)
end)

run("re-reading credited page does not double-count", function()
    local s = core.new_state("fp", "inst")
    visit(s, 0, 0.01, 250, 100)
    local ev = visit(s, 0, 0.01, 250, 100)
    assert_near(ev.new_fraction, 0)
    assert_near(core.verified_percent(s), 1)
end)

run("overlapping intervals merge (font change shifts pages)", function()
    local s = core.new_state("fp", "inst")
    visit(s, 0, 0.02, 250, 100)
    visit(s, 0.01, 0.03, 250, 100)
    assert_near(core.verified_percent(s), 3)
    assert_eq(#s.intervals, 1)
end)

run("huge font does not help: fraction, not pages", function()
    -- Same book, tiny pages: 1000 pages of 25 words. Reading 10
    -- pages fully = 1% verified, same as 1 normal page.
    local s = core.new_state("fp", "inst")
    for i = 0, 9 do
        visit(s, i / 1000, (i + 1) / 1000, 25, 10)  -- 25w = 10s req
    end
    assert_near(core.verified_percent(s), 1)
end)

run("idle cap: leaving book open farms no extra time", function()
    local s = core.new_state("fp", "inst")
    visit(s, 0, 0.01, 250, 100000)  -- required 100, cap 300
    assert_near(s.verified_seconds, 300)
end)

run("negative dwell (clock backwards) earns nothing", function()
    local s = core.new_state("fp", "inst")
    local ev = visit(s, 0, 0.01, 250, -500)
    assert_true(not ev.credited)
    assert_near(core.verified_percent(s), 0)
end)

run("slow-but-not-enough dwell: no credit, no flip flag", function()
    local s = core.new_state("fp", "inst")
    local ev = visit(s, 0, 0.01, 250, 60)  -- req 100, flip < 50
    assert_true(not ev.credited)
    assert_true(not ev.fast_flip)
end)

run("fast streak flag after N consecutive flips", function()
    local s = core.new_state("fp", "inst")
    local flagged = 0
    for i = 1, 12 do
        local ev = visit(s, 0, 0.01, 250, 1)
        if ev.streak_flagged then flagged = flagged + 1 end
    end
    assert_eq(flagged, 2)  -- at flip 5 and flip 10
    assert_eq(s.fast_streak_flags, 2)
end)

run("a properly read page resets the flip streak", function()
    local s = core.new_state("fp", "inst")
    for _ = 1, 4 do visit(s, 0, 0.01, 250, 1) end
    visit(s, 0, 0.01, 250, 100)
    for _ = 1, 4 do visit(s, 0.01, 0.02, 250, 1) end
    assert_eq(s.fast_streak_flags, 0)
end)

run("milestone unlocks exactly at threshold, once", function()
    local s = core.new_state("fp", "inst")
    core.add_milestones(s, cfg)
    local unlocks = 0
    for i = 0, 24 do
        local ev = visit(s, i / 100, (i + 1) / 100, 250, 100)
        unlocks = unlocks + #ev.newly_unlocked
    end
    assert_eq(unlocks, 1)  -- 25% milestone
    assert_true(s.achievements[1].unlocked)
    assert_true(not s.achievements[2].unlocked)
end)

run("finish threshold is 90% by default", function()
    local s = core.new_state("fp", "inst")
    core.add_milestones(s, cfg)
    for i = 0, 89 do
        visit(s, i / 100, (i + 1) / 100, 250, 100)
    end
    assert_true(s.achievements[4].unlocked)
end)

run("minutes achievement uses capped verified seconds", function()
    local s = core.new_state("fp", "inst")
    core.add_achievement(s, { id = "m", title = "30 min",
        kind = "minutes", threshold = 30 })
    -- 6 pages, each idled forever: 6 * 300s cap = 30 min exactly
    local ev
    for i = 0, 5 do ev = visit(s, i / 100, (i + 1) / 100, 250, 99999) end
    assert_eq(#ev.newly_unlocked, 1)
end)

run("achievement progress fraction", function()
    local s = core.new_state("fp", "inst")
    local ach = core.add_achievement(s, { id = "x", title = "x",
        kind = "percent", threshold = 50 })
    visit(s, 0, 0.25, 250, 100)
    assert_near(core.achievement_progress(s, ach), 0.5)
end)

run("uniform dwell detection (auto-turner hint)", function()
    local samples = {}
    for i = 1, 20 do samples[i] = 30 end
    assert_true(core.is_uniform(samples, cfg))
    local varied = { 12, 45, 30, 90, 25, 60, 18, 33, 77, 41,
                     29, 55, 20, 84, 37, 48, 15, 66, 28, 52 }
    assert_true(not core.is_uniform(varied, cfg))
    assert_true(not core.is_uniform({ 30, 30, 30 }, cfg))
end)

run("uniform flag fires in engine and re-arms", function()
    local s = core.new_state("fp", "inst")
    core.add_achievement(s, { id = "x", title = "x",
        kind = "percent", threshold = 100 })
    local flags = 0
    for i = 0, 39 do
        -- 75 words -> 30s required; dwell exactly 30 every page
        local ev = visit(s, i / 100, (i + 1) / 100, 75, 30)
        if ev.uniform_flagged then flags = flags + 1 end
    end
    assert_eq(flags, 2)
end)

run("config overrides validated", function()
    local c = core.config({ wpm = 100, bogus = 5, min_dwell = -1 })
    assert_eq(c.wpm, 100)
    assert_eq(c.min_dwell, core.DEFAULTS.min_dwell)
    assert_eq(c.bogus, nil)
end)

run("interval clamping outside [0,1]", function()
    local iv = {}
    core.credit_interval(iv, -0.5, 0.1)
    core.credit_interval(iv, 0.9, 2)
    assert_near(core.credited_fraction(iv), 0.2)
end)
