--[[--
Reading Achievements — core logic (pure Lua, no KOReader deps).

Anti-cheat model: credit is earned for *verified reading*, never
for position. A page (a fraction interval of the book) is credited
only when the reader actually dwelled on it long enough to plausibly
read its words at the configured speed. Skipped pages earn nothing
until read properly; re-reading credited pages earns nothing twice;
leaving the book open earns no extra time credit beyond a cap.

This file also holds the small crypto toolbox: pure-Lua SHA-256
(arithmetic only, so it runs identically on LuaJIT and Lua 5.4),
HMAC-SHA256, salted iterated password hashing, unlock-code
derivation/verification and HMAC signing of the saved state,
bound to the book fingerprint and the install id.

No reward secret is ever stored on the device. Unlocking shows a
certificate with a short unlock code (HMAC of the completion
record under the device key); the kid shows it to a parent, who
verifies it in Parent mode and hands over the reward from their
own phone. There is nothing on the device worth extracting.

Everything here is unit-tested off-device (tests/).
--]]

local core = {}

----------------------------------------------------------------------
-- Configuration defaults
----------------------------------------------------------------------

core.DEFAULTS = {
    wpm = 150,              -- assumed reading speed, words/minute
    min_dwell = 4,          -- seconds, even for near-empty pages
    max_required = 240,     -- cap required dwell per page (seconds)
    idle_factor = 3,        -- time credit cap = idle_factor * required
    finish_percent = 90,    -- "finish the book" threshold
    default_words = 250,    -- assumed words when page text unknown
    fast_flip_ratio = 0.5,  -- dwell < ratio*required counts as flip
    fast_streak_flag = 5,   -- consecutive flips before flagging
    uniform_min_samples = 20,
    uniform_max_cv = 0.05,  -- coeff. of variation below = suspicious
}

function core.config(overrides)
    local cfg = {}
    for k, v in pairs(core.DEFAULTS) do cfg[k] = v end
    if overrides then
        for k, v in pairs(overrides) do
            if cfg[k] ~= nil and type(v) == "number" and v > 0 then
                cfg[k] = v
            end
        end
    end
    return cfg
end

----------------------------------------------------------------------
-- Words / dwell
----------------------------------------------------------------------

--- Count words in page text. Byte-oriented (%S+ runs), which is
--- fine for UTF-8: multibyte characters are non-space bytes.
function core.count_words(text)
    if type(text) ~= "string" then return 0 end
    local n = 0
    for _ in string.gmatch(text, "%S+") do n = n + 1 end
    return n
end

--- Seconds a page must be dwelled on to earn credit.
function core.required_dwell(words, cfg)
    cfg = cfg or core.DEFAULTS
    if not words or words <= 0 then words = cfg.default_words end
    local req = words / cfg.wpm * 60
    if req < cfg.min_dwell then req = cfg.min_dwell end
    if req > cfg.max_required then req = cfg.max_required end
    return req
end

----------------------------------------------------------------------
-- Credited intervals (book fractions in [0,1])
----------------------------------------------------------------------

local function clamp01(x)
    if x < 0 then return 0 end
    if x > 1 then return 1 end
    return x
end

--- Insert [a,b] into sorted merged interval list (in place).
--- Returns the newly credited length (0 if already covered).
function core.credit_interval(intervals, a, b)
    a, b = clamp01(a), clamp01(b)
    if b <= a then return 0 end
    local before = core.credited_fraction(intervals)
    local out, placed = {}, false
    for _, iv in ipairs(intervals) do
        if iv[2] < a then
            out[#out + 1] = iv
        elseif b < iv[1] then
            if not placed then
                out[#out + 1] = { a, b }
                placed = true
            end
            out[#out + 1] = iv
        else
            -- overlap / touch: absorb
            if iv[1] < a then a = iv[1] end
            if iv[2] > b then b = iv[2] end
        end
    end
    if not placed then out[#out + 1] = { a, b } end
    -- the absorbed interval may now bridge neighbours already emitted
    -- only if a moved left past previous end; re-merge defensively
    local merged = {}
    for _, iv in ipairs(out) do
        local last = merged[#merged]
        if last and iv[1] <= last[2] then
            if iv[2] > last[2] then last[2] = iv[2] end
        else
            merged[#merged + 1] = { iv[1], iv[2] }
        end
    end
    for i = #intervals, 1, -1 do intervals[i] = nil end
    for i, iv in ipairs(merged) do intervals[i] = iv end
    return core.credited_fraction(intervals) - before
end

function core.credited_fraction(intervals)
    local total = 0
    for _, iv in ipairs(intervals or {}) do
        total = total + (iv[2] - iv[1])
    end
    if total > 1 then total = 1 end
    return total
end

----------------------------------------------------------------------
-- State
----------------------------------------------------------------------

--- Fresh per-book state. `fingerprint` identifies the book file,
--- `install_id` this KOReader install; both are bound into the
--- HMAC so state copied to another book/device does not verify.
function core.new_state(fingerprint, install_id)
    return {
        version = 1,
        fingerprint = fingerprint or "",
        install_id = install_id or "",
        intervals = {},          -- credited [a,b] fractions
        verified_seconds = 0,    -- capped dwell on credited visits
        achievements = {},       -- list, see add_achievement
        fast_flips = 0,          -- total fast page turns seen
        fast_streak_flags = 0,   -- times a flipping streak was flagged
        uniform_flags = 0,       -- suspiciously uniform dwell flags
        tampered = false,
        dwell_samples = {},      -- recent credited dwells (uniformity)
    }
end

--- Achievement definition:
--- { id, title, kind = "percent"|"minutes", threshold = number,
---   reward_label = string or nil, headline = string or nil,
---   unlocked = bool, unlocked_at = epoch or nil,
---   unlock_percent / unlock_seconds = stats snapshot at unlock }
--- reward_label is only a motivational label ("500 V-Bucks"),
--- never the secret itself — the secret is not stored at all.
--- "finish the book" is kind="percent", threshold=finish_percent.
function core.add_achievement(state, def)
    local ach = {
        id = def.id,
        title = def.title or "Achievement",
        kind = def.kind or "percent",
        threshold = def.threshold or core.DEFAULTS.finish_percent,
        reward_label = core.clean_reward_label(def.reward_label),
        headline = def.headline,
        unlocked = false,
    }
    state.achievements[#state.achievements + 1] = ach
    return ach
end

--- Standard milestone set (25/50/75/finish). labels: map
--- threshold -> reward label string or nil.
function core.add_milestones(state, cfg, labels)
    cfg = cfg or core.DEFAULTS
    local defs = {
        { 25, "Quarter of the book" },
        { 50, "Halfway there" },
        { 75, "Three quarters" },
        { cfg.finish_percent, "Finished the book", "Book completed" },
    }
    for _, d in ipairs(defs) do
        core.add_achievement(state, {
            id = "pct" .. d[1],
            title = d[2],
            kind = "percent",
            threshold = d[1],
            reward_label = labels and labels[d[1]] or nil,
            headline = d[3],
        })
    end
end

--- Trim/collapse/cap a reward label; empty becomes nil.
function core.clean_reward_label(text)
    if type(text) ~= "string" then return nil end
    text = string.gsub(text, "%s+", " ")
    text = string.gsub(text, "^ ", "")
    text = string.gsub(text, " $", "")
    if text == "" then return nil end
    if #text > 60 then text = string.sub(text, 1, 60) end
    return text
end

function core.verified_percent(state)
    return core.credited_fraction(state.intervals) * 100
end

function core.achievement_met(state, ach)
    if ach.kind == "minutes" then
        return state.verified_seconds >= ach.threshold * 60
    end
    return core.verified_percent(state) >= ach.threshold
end

--- Progress toward an achievement as 0..1 (for progress bars).
function core.achievement_progress(state, ach)
    local p
    if ach.kind == "minutes" then
        p = state.verified_seconds / (ach.threshold * 60)
    else
        p = core.verified_percent(state) / ach.threshold
    end
    if p > 1 then p = 1 end
    if p < 0 then p = 0 end
    return p
end

----------------------------------------------------------------------
-- The credit engine
----------------------------------------------------------------------

--- Record one finished page visit.
--- visit = { frac_start, frac_end, words, dwell, now = epoch }
--- Returns events table:
--- { credited = bool, new_fraction = n, fast_flip = bool,
---   streak_flagged = bool, uniform_flagged = bool,
---   newly_unlocked = { achievement, ... } }
---
--- Rules:
---  * dwell < required(words)  -> no credit (fast flip if very fast)
---  * dwell >= required        -> interval credited (once only),
---    verified_seconds += min(dwell, idle_factor * required)
---  * position/jumps are irrelevant here by design: only the page
---    actually dwelled on can earn its own interval, so jumping to
---    the last page earns at most that one page.
function core.record_visit(state, visit, cfg)
    cfg = cfg or core.DEFAULTS
    local events = { credited = false, new_fraction = 0,
                     fast_flip = false, streak_flagged = false,
                     uniform_flagged = false, newly_unlocked = {} }
    local dwell = visit.dwell or 0
    if dwell < 0 then dwell = 0 end  -- clock went backwards: no credit
    local required = core.required_dwell(visit.words, cfg)

    if dwell < required then
        if dwell < required * cfg.fast_flip_ratio then
            events.fast_flip = true
            state.fast_flips = state.fast_flips + 1
            state._fast_streak = (state._fast_streak or 0) + 1
            if state._fast_streak >= cfg.fast_streak_flag then
                state.fast_streak_flags = state.fast_streak_flags + 1
                state._fast_streak = 0
                events.streak_flagged = true
            end
        end
        return events
    end

    state._fast_streak = 0
    events.credited = true
    events.new_fraction = core.credit_interval(
        state.intervals, visit.frac_start or 0, visit.frac_end or 0)
    local capped = math.min(dwell, required * cfg.idle_factor)
    state.verified_seconds = state.verified_seconds + capped

    -- uniformity check (auto page-turner hint for the parent)
    local samples = state.dwell_samples
    samples[#samples + 1] = dwell
    if #samples > 40 then table.remove(samples, 1) end
    if #samples >= cfg.uniform_min_samples
            and core.is_uniform(samples, cfg) then
        state.uniform_flags = state.uniform_flags + 1
        events.uniform_flagged = true
        state.dwell_samples = {}  -- re-arm; don't flag every page
    end

    for _, ach in ipairs(state.achievements) do
        if not ach.unlocked and core.achievement_met(state, ach) then
            ach.unlocked = true
            -- Completion record: snapshot the stats the unlock
            -- code and certificate are derived from, so later
            -- reading never changes an earned code.
            ach.unlocked_at = visit.now
            ach.unlock_percent = core.verified_percent(state)
            ach.unlock_seconds = math.floor(state.verified_seconds)
            events.newly_unlocked[#events.newly_unlocked + 1] = ach
        end
    end
    return events
end

--- True when dwells are suspiciously identical (auto-turner).
function core.is_uniform(samples, cfg)
    cfg = cfg or core.DEFAULTS
    local n = #samples
    if n < cfg.uniform_min_samples then return false end
    local mean = 0
    for _, v in ipairs(samples) do mean = mean + v end
    mean = mean / n
    if mean <= 0 then return false end
    local var = 0
    for _, v in ipairs(samples) do var = var + (v - mean) ^ 2 end
    local cv = math.sqrt(var / n) / mean
    return cv < cfg.uniform_max_cv
end

----------------------------------------------------------------------
-- SHA-256 (pure Lua, arithmetic bit ops — LuaJIT/5.1/5.4 safe)
----------------------------------------------------------------------

local MOD = 4294967296  -- 2^32

local function band(a, b)
    local r, bit = 0, 1
    for _ = 1, 32 do
        local ab, bb = a % 2, b % 2
        if ab == 1 and bb == 1 then r = r + bit end
        a = (a - ab) / 2
        b = (b - bb) / 2
        bit = bit * 2
    end
    return r
end

local function bxor(a, b)
    local r, bit = 0, 1
    for _ = 1, 32 do
        if a % 2 ~= b % 2 then r = r + bit end
        a = math.floor(a / 2)
        b = math.floor(b / 2)
        bit = bit * 2
    end
    return r
end

local function bnot(a) return MOD - 1 - a end

local function rotr(x, n)
    local low = x % (2 ^ n)
    return math.floor(x / (2 ^ n)) + low * (2 ^ (32 - n))
end

local function shr(x, n) return math.floor(x / (2 ^ n)) end

local K = {
    0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b,
    0x59f111f1, 0x923f82a4, 0xab1c5ed5, 0xd807aa98, 0x12835b01,
    0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7,
    0xc19bf174, 0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
    0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da, 0x983e5152,
    0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147,
    0x06ca6351, 0x14292967, 0x27b70a85, 0x2e1b2138, 0x4d2c6dfc,
    0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
    0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819,
    0xd6990624, 0xf40e3585, 0x106aa070, 0x19a4c116, 0x1e376c08,
    0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f,
    0x682e6ff3, 0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
    0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local H0 = {
    0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
    0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
}

--- SHA-256 of a string, returned as raw 32-byte string.
function core.sha256(msg)
    local bitlen = #msg * 8
    msg = msg .. "\128"
    while (#msg % 64) ~= 56 do msg = msg .. "\0" end
    -- 64-bit big-endian bit length (messages here are small)
    local hi = math.floor(bitlen / MOD)
    local lo = bitlen % MOD
    for _, v in ipairs({ hi, lo }) do
        msg = msg .. string.char(
            math.floor(v / 16777216) % 256,
            math.floor(v / 65536) % 256,
            math.floor(v / 256) % 256,
            v % 256)
    end
    local h = {}
    for i = 1, 8 do h[i] = H0[i] end
    local w = {}
    for block = 1, #msg, 64 do
        for i = 0, 15 do
            local j = block + i * 4
            w[i + 1] = ((string.byte(msg, j) * 256
                + string.byte(msg, j + 1)) * 256
                + string.byte(msg, j + 2)) * 256
                + string.byte(msg, j + 3)
        end
        for i = 17, 64 do
            local x, y = w[i - 15], w[i - 2]
            local s0 = bxor(bxor(rotr(x, 7), rotr(x, 18)), shr(x, 3))
            local s1 = bxor(bxor(rotr(y, 17), rotr(y, 19)), shr(y, 10))
            w[i] = (w[i - 16] + s0 + w[i - 7] + s1) % MOD
        end
        local a, b, c, d, e, f, g, hh =
            h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8]
        for i = 1, 64 do
            local S1 = bxor(bxor(rotr(e, 6), rotr(e, 11)), rotr(e, 25))
            local ch = bxor(band(e, f), band(bnot(e), g))
            local t1 = (hh + S1 + ch + K[i] + w[i]) % MOD
            local S0 = bxor(bxor(rotr(a, 2), rotr(a, 13)), rotr(a, 22))
            local maj = bxor(bxor(band(a, b), band(a, c)), band(b, c))
            local t2 = (S0 + maj) % MOD
            hh, g, f, e, d, c, b, a =
                g, f, e, (d + t1) % MOD, c, b, a, (t1 + t2) % MOD
        end
        h[1] = (h[1] + a) % MOD
        h[2] = (h[2] + b) % MOD
        h[3] = (h[3] + c) % MOD
        h[4] = (h[4] + d) % MOD
        h[5] = (h[5] + e) % MOD
        h[6] = (h[6] + f) % MOD
        h[7] = (h[7] + g) % MOD
        h[8] = (h[8] + hh) % MOD
    end
    local out = {}
    for i = 1, 8 do
        local v = h[i]
        out[#out + 1] = string.char(
            math.floor(v / 16777216) % 256,
            math.floor(v / 65536) % 256,
            math.floor(v / 256) % 256,
            v % 256)
    end
    return table.concat(out)
end

function core.to_hex(s)
    return (string.gsub(s, ".", function(c)
        return string.format("%02x", string.byte(c))
    end))
end

function core.from_hex(s)
    if type(s) ~= "string" or #s % 2 ~= 0
            or string.find(s, "[^0-9a-fA-F]") then
        return nil
    end
    return (string.gsub(s, "..", function(cc)
        return string.char(tonumber(cc, 16))
    end))
end

--- Constant-time-ish equality for hashes/tags.
function core.secure_eq(a, b)
    if type(a) ~= "string" or type(b) ~= "string" or #a ~= #b then
        return false
    end
    local diff = 0
    for i = 1, #a do
        local x, y = string.byte(a, i), string.byte(b, i)
        -- xor via arithmetic
        local d, bit = 0, 1
        for _ = 1, 8 do
            if x % 2 ~= y % 2 then d = d + bit end
            x = math.floor(x / 2)
            y = math.floor(y / 2)
            bit = bit * 2
        end
        diff = diff + d
    end
    return diff == 0
end

----------------------------------------------------------------------
-- HMAC / password / unlock codes
-- hashfn defaults to core.sha256; main.lua may inject KOReader's
-- ffi/sha2 sha256 (same output, much faster) when available.
----------------------------------------------------------------------

function core.hmac(key, msg, hashfn)
    hashfn = hashfn or core.sha256
    if #key > 64 then key = hashfn(key) end
    key = key .. string.rep("\0", 64 - #key)
    local ipad, opad = {}, {}
    for i = 1, 64 do
        local b = string.byte(key, i)
        ipad[i] = string.char(bxor(b, 0x36))
        opad[i] = string.char(bxor(b, 0x5c))
    end
    return hashfn(table.concat(opad)
        .. hashfn(table.concat(ipad) .. msg))
end

-- Pure-Lua SHA-256 costs ~4 ms/hash on desktop, more on e-ink;
-- 1000 rounds keeps the fallback near a second or two. main.lua
-- asks for more rounds when KOReader's native ffi/sha2 is present.
local PASSWORD_ROUNDS = 1000

--- Salted, iterated password record. salt: raw bytes string.
function core.make_password_record(password, salt, hashfn, rounds)
    hashfn = hashfn or core.sha256
    rounds = rounds or PASSWORD_ROUNDS
    local h = hashfn(salt .. "\0" .. password)
    for _ = 2, rounds do h = hashfn(h .. salt) end
    return { salt = core.to_hex(salt), hash = core.to_hex(h),
             rounds = rounds }
end

function core.verify_password(password, record, hashfn)
    if type(record) ~= "table" or not record.salt or not record.hash then
        return false
    end
    local salt = core.from_hex(record.salt)
    if not salt then return false end
    local rec = core.make_password_record(
        password, salt, hashfn, record.rounds or PASSWORD_ROUNDS)
    return core.secure_eq(rec.hash, record.hash)
end

----------------------------------------------------------------------
-- Unlock codes + certificate
--
-- The reward itself is never stored on the device. An unlocked
-- achievement produces a short code the kid shows a parent; the
-- parent verifies it in Parent mode (recompute + compare) and
-- hands over the reward from their own phone. The code is an
-- HMAC of the completion record under the device key, so it
-- cannot be invented, and a code from another book, achievement
-- or device does not verify here. Same completion -> same code,
-- every time it is shown.
----------------------------------------------------------------------

-- Unambiguous alphabet: no 0/O, 1/I/L lookalikes. 31 symbols.
core.CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"
local CODE_PAYLOAD = 11  -- + 1 check char = XXXX-XXXX-XXXX

local function code_check_char(payload)
    local sum = 0
    for i = 1, #payload do
        local idx = string.find(core.CODE_ALPHABET,
            string.sub(payload, i, i), 1, true)
        sum = sum + i * (idx - 1)
    end
    return string.sub(core.CODE_ALPHABET,
        sum % #core.CODE_ALPHABET + 1, sum % #core.CODE_ALPHABET + 1)
end

local function format_code(chars)
    return string.sub(chars, 1, 4) .. "-"
        .. string.sub(chars, 5, 8) .. "-"
        .. string.sub(chars, 9, 12)
end

--- Fill a missing completion record (legacy unlocks from before
--- certificates existed) from current stats. Returns true if it
--- changed anything, so the caller can re-save/re-sign.
function core.ensure_completion_record(state, ach, now)
    if not ach.unlocked then return false end
    local changed = false
    if not ach.unlocked_at and now then
        ach.unlocked_at = now
        changed = true
    end
    if not ach.unlock_percent then
        ach.unlock_percent = core.verified_percent(state)
        changed = true
    end
    if not ach.unlock_seconds then
        ach.unlock_seconds = math.floor(state.verified_seconds)
        changed = true
    end
    return changed
end

--- Unlock code for an unlocked achievement, or nil when locked
--- or the completion record is incomplete. Stats are bucketed
--- (whole percent, whole minutes) in the HMAC input.
function core.unlock_code(key, state, ach, hashfn)
    if not ach.unlocked or not ach.unlock_percent
            or not ach.unlock_seconds then
        return nil
    end
    local msg = table.concat({
        "unlock",
        tostring(state.fingerprint or ""),
        tostring(state.install_id or ""),
        tostring(ach.id),
        tostring(ach.kind),
        string.format("%.6f", ach.threshold or 0),
        tostring(math.floor(ach.unlock_percent)),
        tostring(math.floor(ach.unlock_seconds / 60)),
    }, "\0")
    -- Rejection-sample HMAC bytes into the alphabet (248 = 31*8,
    -- so accepted bytes are unbiased mod 31).
    local chars, counter = {}, 0
    while #chars < CODE_PAYLOAD do
        local block = core.hmac(key,
            msg .. "\0" .. string.char(counter), hashfn)
        for i = 1, #block do
            local b = string.byte(block, i)
            if b < 248 and #chars < CODE_PAYLOAD then
                chars[#chars + 1] = string.sub(core.CODE_ALPHABET,
                    b % #core.CODE_ALPHABET + 1,
                    b % #core.CODE_ALPHABET + 1)
            end
        end
        counter = counter + 1
    end
    local payload = table.concat(chars)
    return format_code(payload .. code_check_char(payload))
end

--- Normalize typed input (case, dashes, spaces) to canonical
--- XXXX-XXXX-XXXX, or nil if malformed / check char wrong.
function core.normalize_code(input)
    if type(input) ~= "string" then return nil end
    local chars = string.upper(string.gsub(input, "[%s%-]", ""))
    if #chars ~= CODE_PAYLOAD + 1 then return nil end
    for i = 1, #chars do
        if not string.find(core.CODE_ALPHABET,
                string.sub(chars, i, i), 1, true) then
            return nil
        end
    end
    local payload = string.sub(chars, 1, CODE_PAYLOAD)
    if string.sub(chars, -1) ~= code_check_char(payload) then
        return nil
    end
    return format_code(chars)
end

--- Verify a typed code against this book's unlocked achievements.
--- Returns the achievement, or nil for malformed/forged codes.
function core.verify_unlock_code(key, state, input, hashfn)
    local code = core.normalize_code(input)
    if not code then return nil end
    for _, ach in ipairs(state.achievements or {}) do
        local expect = core.unlock_code(key, state, ach, hashfn)
        if expect and core.secure_eq(expect, code) then
            return ach
        end
    end
    return nil
end

--- "2 h 15 min" / "45 min" / "1 h" / "under a minute".
function core.format_duration(seconds)
    seconds = math.floor(seconds or 0)
    if seconds < 60 then return "under a minute" end
    local hours = math.floor(seconds / 3600)
    local minutes = math.floor((seconds % 3600) / 60)
    if hours > 0 and minutes > 0 then
        return string.format("%d h %d min", hours, minutes)
    elseif hours > 0 then
        return string.format("%d h", hours)
    end
    return string.format("%d min", minutes)
end

function core.format_date(epoch)
    if not epoch then return "unknown date" end
    return os.date("%Y-%m-%d", epoch)
end

--- Plain-text certificate (e-ink friendly, no emoji dependence).
function core.certificate_text(state, ach, book_title, code)
    local lines = {
        "------------------------------",
        ach.headline or "Achievement unlocked",
        "------------------------------",
        ach.title,
    }
    if book_title and book_title ~= "" then
        lines[#lines + 1] = '"' .. book_title .. '"'
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = string.format(
        "Verified reading: %d%% of this book",
        math.floor(ach.unlock_percent or 0))
    lines[#lines + 1] = "Read time: "
        .. core.format_duration(ach.unlock_seconds)
    lines[#lines + 1] = "Completed: "
        .. core.format_date(ach.unlocked_at)
    if ach.reward_label then
        lines[#lines + 1] = "Reward: " .. ach.reward_label
    end
    lines[#lines + 1] = ""
    lines[#lines + 1] = "Unlock code:"
    lines[#lines + 1] = code or "----"
    lines[#lines + 1] = ""
    lines[#lines + 1] = "Show this to your parents for rewards."
    return table.concat(lines, "\n")
end

----------------------------------------------------------------------
-- State signing (tamper evidence)
----------------------------------------------------------------------

local function num(x) return string.format("%.6f", x or 0) end

--- Canonical serialization of everything that matters. Any edit
--- to credit, thresholds, labels, unlocks or flags changes this.
function core.canonical_state(state)
    local parts = {
        "v" .. tostring(state.version or 1),
        "fp:" .. tostring(state.fingerprint or ""),
        "inst:" .. tostring(state.install_id or ""),
        "secs:" .. num(state.verified_seconds),
        "flips:" .. tostring(state.fast_flips or 0),
        "streaks:" .. tostring(state.fast_streak_flags or 0),
        "uniform:" .. tostring(state.uniform_flags or 0),
        "tampered:" .. (state.tampered and "1" or "0"),
    }
    for _, iv in ipairs(state.intervals or {}) do
        parts[#parts + 1] = "iv:" .. num(iv[1]) .. "-" .. num(iv[2])
    end
    for _, ach in ipairs(state.achievements or {}) do
        parts[#parts + 1] = table.concat({
            "ach", tostring(ach.id), tostring(ach.title),
            tostring(ach.kind), num(ach.threshold),
            ach.unlocked and "1" or "0",
            tostring(ach.reward_label or ""),
            tostring(ach.headline or ""),
            tostring(ach.unlocked_at or ""),
            num(ach.unlock_percent),
            tostring(ach.unlock_seconds or ""),
        }, ":")
    end
    return table.concat(parts, "\n")
end

--- Pre-certificate canonical form (achievements carried an
--- encrypted reward blob). Only used to verify old saved states
--- once, so they can be migrated instead of wiped as tampered.
function core.canonical_state_legacy(state)
    local parts = {
        "v" .. tostring(state.version or 1),
        "fp:" .. tostring(state.fingerprint or ""),
        "inst:" .. tostring(state.install_id or ""),
        "secs:" .. num(state.verified_seconds),
        "flips:" .. tostring(state.fast_flips or 0),
        "streaks:" .. tostring(state.fast_streak_flags or 0),
        "uniform:" .. tostring(state.uniform_flags or 0),
        "tampered:" .. (state.tampered and "1" or "0"),
    }
    for _, iv in ipairs(state.intervals or {}) do
        parts[#parts + 1] = "iv:" .. num(iv[1]) .. "-" .. num(iv[2])
    end
    for _, ach in ipairs(state.achievements or {}) do
        local r = ach.reward or {}
        parts[#parts + 1] = table.concat({
            "ach", tostring(ach.id), tostring(ach.title),
            tostring(ach.kind), num(ach.threshold),
            ach.unlocked and "1" or "0",
            tostring(r.nonce or ""), tostring(r.data or ""),
            tostring(r.tag or ""),
        }, ":")
    end
    return table.concat(parts, "\n")
end

function core.sign_state(state, key, hashfn)
    state.signature = core.to_hex(core.hmac(
        key, core.canonical_state(state), hashfn))
    return state
end

function core.verify_state(state, key, hashfn)
    if type(state) ~= "table" or type(state.signature) ~= "string" then
        return false
    end
    local expect = core.to_hex(core.hmac(
        key, core.canonical_state(state), hashfn))
    return core.secure_eq(expect, state.signature)
end

local function verify_state_legacy(state, key, hashfn)
    if type(state.signature) ~= "string" then return false end
    local expect = core.to_hex(core.hmac(
        key, core.canonical_state_legacy(state), hashfn))
    return core.secure_eq(expect, state.signature)
end

--- Wipe any stored reward secret (pre-certificate states) and
--- fill completion records for already-unlocked achievements.
--- Returns true if anything changed.
function core.migrate_state(state, now)
    local changed = false
    for _, ach in ipairs(state.achievements or {}) do
        if ach.reward ~= nil then
            ach.reward = nil  -- secret no longer stored, ever
            changed = true
        end
        ach.reward_label = core.clean_reward_label(ach.reward_label)
        if core.ensure_completion_record(state, ach, now) then
            changed = true
        end
    end
    return changed
end

--- Load-time gate: returns state, ok, migrated. On signature
--- mismatch the credit and unlocks are wiped and `tampered` is
--- set so the parent sees it; achievement definitions are kept
--- (locked) so the parent does not have to recreate them. A
--- valid pre-certificate state is migrated (stored reward
--- secrets wiped) instead of treated as tampered; the caller
--- must re-save so it is re-signed in the new form.
function core.sanitize_loaded(state, key, hashfn, now)
    if type(state) ~= "table" then return nil, false end
    if core.verify_state(state, key, hashfn) then
        state._fast_streak = 0
        local migrated = core.migrate_state(state, now)
        return state, true, migrated
    end
    if verify_state_legacy(state, key, hashfn) then
        state._fast_streak = 0
        core.migrate_state(state, now)
        return state, true, true
    end
    state.intervals = {}
    state.verified_seconds = 0
    state.dwell_samples = {}
    state.tampered = true
    for _, ach in ipairs(state.achievements or {}) do
        ach.unlocked = false
        ach.reward = nil
        ach.unlocked_at = nil
        ach.unlock_percent = nil
        ach.unlock_seconds = nil
    end
    return state, false
end

return core
