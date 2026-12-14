--[[--
Reading Achievements — KOReader plugin entry point.

A parent promises a reward (coupon code, V-Bucks, a treat) for
verified reading. The kid earns it by actually reading: credit
is earned per page only when the page was dwelled on long enough
to plausibly read its words (see core.lua for the rules). Fast
flipping earns nothing, jumping to the last page earns at most
that page, and saved progress is HMAC-signed so editing the
sidecar file resets credit instead of granting it.

Integration:
  * onPageUpdate(pageno) finalizes the previous page's dwell and
    starts timing the new one; onSuspend/onResume/onCloseDocument
    pause/finalize so sleep and closed-book time never count.
  * Dwell uses a monotonic clock (ui/time) when available, so
    wall-clock changes cannot create credit.
  * Position is a book fraction (page / page_count), so changing
    font size does not change what "the whole book" means; word
    count per page comes from document:getPageText when available
    (EPUB/FB2/MOBI via CREngine, PDF via MuPDF), else a default.
  * A 5-second timer credits the current page as soon as its
    required dwell is met, so finishing the last page unlocks
    without needing another page turn.
  * State lives in the book's sidecar (ui.doc_settings), signed
    with a device key kept in global settings. The reward secret
    is never stored on the device: unlocking shows a certificate
    with an unlock code (HMAC of the completion record) that a
    parent verifies in Parent mode before handing over the reward
    from their own phone. Only an optional reward *label*
    ("500 V-Bucks") is stored, as motivation. The parent password
    (salted iterated SHA-256) is global. KOReader's ffi/sha2 is
    used when present, pure-Lua core.lua as fallback.

All rules/crypto live in core.lua and are unit-tested off-device.
This file is glue; version-sensitive calls are pcall-guarded.
--]]

local WidgetContainer = require("ui/widget/container/widgetcontainer")
local UIManager = require("ui/uimanager")
local InfoMessage = require("ui/widget/infomessage")
local ButtonDialog = require("ui/widget/buttondialog")
local InputDialog = require("ui/widget/inputdialog")
local ConfirmBox = require("ui/widget/confirmbox")
local Menu = require("ui/widget/menu")
local logger = require("logger")

local core = require("core")
local i18n = require("i18n")

local STATE_SETTING = "achievements_state"        -- doc_settings key
local PASSWORD_SETTING = "achievements_password"  -- global setting
local DEVICE_KEY_SETTING = "achievements_device_key"
local INSTALL_ID_SETTING = "achievements_install_id"
local WPM_SETTING = "achievements_wpm"
local TICK_SECONDS = 5

-- Prefer KOReader's native SHA-256; fall back to pure Lua.
local hashfn = core.sha256
local hash_is_native = false
do
    local ok, sha2 = pcall(require, "ffi/sha2")
    if ok and sha2 and sha2.sha256 then
        local native = sha2.sha256
        -- ffi/sha2 returns hex by default in some builds; normalize
        -- to raw bytes so core crypto sees identical input/output.
        local probe_ok, probe = pcall(native, "abc")
        if probe_ok and type(probe) == "string" then
            if #probe == 64 and string.find(probe, "^[0-9a-f]+$") then
                hashfn = function(msg)
                    return core.from_hex(native(msg))
                end
                hash_is_native = true
            elseif #probe == 32 then
                hashfn = native
                hash_is_native = true
            end
        end
    end
end

-- Monotonic clock: ui/time now() is monotonic in KOReader.
local monotonic_now
do
    local ok, time = pcall(require, "ui/time")
    if ok and time and time.now then
        monotonic_now = function()
            local ok2, v = pcall(time.now)
            if ok2 and type(v) == "number" then return v end
            return os.time()
        end
    else
        monotonic_now = function() return os.time() end
    end
end

local Achievements = WidgetContainer:extend{
    name = "achievements",
    is_doc_only = true,
}

----------------------------------------------------------------------
-- Small helpers
----------------------------------------------------------------------

function Achievements:showMessage(text)
    UIManager:show(InfoMessage:new{ text = text })
end

local function random_hex(bytes)
    local parts = {}
    for _ = 1, bytes do
        parts[#parts + 1] = string.format("%02x",
            math.random(0, 255))
    end
    return table.concat(parts)
end

function Achievements:globalSetting(key)
    if G_reader_settings then
        local ok, v = pcall(function()
            return G_reader_settings:readSetting(key)
        end)
        if ok then return v end
    end
    return nil
end

function Achievements:saveGlobalSetting(key, value)
    if G_reader_settings then
        pcall(function()
            G_reader_settings:saveSetting(key, value)
            if G_reader_settings.flush then
                G_reader_settings:flush()
            end
        end)
    end
end

--- Device key + install id, created once. The key never goes into
--- the book sidecar, so browsing/copying the sidecar gives no way
--- to forge progress or unlock codes. (And there is no reward
--- secret on the device to extract in the first place.)
function Achievements:deviceKey()
    local hex = self:globalSetting(DEVICE_KEY_SETTING)
    if type(hex) ~= "string" or #hex < 32 then
        math.randomseed(os.time() + math.floor(monotonic_now() * 1000)
            % 100000)
        hex = random_hex(32)
        self:saveGlobalSetting(DEVICE_KEY_SETTING, hex)
    end
    return core.from_hex(hex) or hex
end

function Achievements:installId()
    local id = self:globalSetting(INSTALL_ID_SETTING)
    if type(id) ~= "string" or id == "" then
        id = random_hex(8)
        self:saveGlobalSetting(INSTALL_ID_SETTING, id)
    end
    return id
end

function Achievements:config()
    local wpm = self:globalSetting(WPM_SETTING)
    return core.config({ wpm = type(wpm) == "number" and wpm or nil })
end

function Achievements:bookFingerprint()
    local fp = ""
    if self.ui and self.ui.doc_settings then
        local ok, v = pcall(function()
            return self.ui.doc_settings:readSetting(
                "partial_md5_checksum")
        end)
        if ok and v then fp = tostring(v) end
    end
    if fp == "" and self.ui and self.ui.document
            and self.ui.document.file then
        fp = tostring(self.ui.document.file)
    end
    return fp
end

----------------------------------------------------------------------
-- State load/save (signed)
----------------------------------------------------------------------

function Achievements:loadState()
    if self.state then return self.state end
    local raw
    if self.ui and self.ui.doc_settings then
        local ok, v = pcall(function()
            return self.ui.doc_settings:readSetting(STATE_SETTING)
        end)
        if ok then raw = v end
    end
    if type(raw) == "table" then
        local state, verified, migrated = core.sanitize_loaded(
            raw, self:deviceKey(), hashfn, os.time())
        -- State copied from another book/install must not verify
        -- here even if its signature is internally consistent.
        if verified and (state.fingerprint ~= self:bookFingerprint()
                or state.install_id ~= self:installId()) then
            state, verified = core.sanitize_loaded(
                state, "wrong-binding", hashfn)
        end
        self.state = state
        if verified and migrated then
            -- Old state migrated (stored reward secrets wiped,
            -- completion records filled): re-sign in new form.
            self:saveState()
        end
        if not verified then
            self._tamper_warned = true
            UIManager:scheduleIn(1, function()
                self:showMessage(i18n.t("tamper_warning"))
            end)
            self:saveState()
        end
    else
        self.state = core.new_state(
            self:bookFingerprint(), self:installId())
    end
    return self.state
end

function Achievements:saveState()
    if not self.state then return end
    core.sign_state(self.state, self:deviceKey(), hashfn)
    if self.ui and self.ui.doc_settings then
        pcall(function()
            self.ui.doc_settings:saveSetting(STATE_SETTING, self.state)
            if self.ui.doc_settings.flush then
                self.ui.doc_settings:flush()
            end
        end)
    end
end

----------------------------------------------------------------------
-- Page tracking
----------------------------------------------------------------------

function Achievements:pageCount()
    local doc = self.ui and self.ui.document
    if doc and doc.getPageCount then
        local ok, n = pcall(function() return doc:getPageCount() end)
        if ok and type(n) == "number" and n > 0 then return n end
    end
    return nil
end

function Achievements:currentPage()
    if self.ui and self.ui.getCurrentPage then
        local ok, p = pcall(function()
            return self.ui:getCurrentPage()
        end)
        if ok and type(p) == "number" then return p end
    end
    return nil
end

--- Flatten getPageText output (string, or MuPDF table shape).
local function flatten_text(node, out)
    if type(node) == "string" then
        out[#out + 1] = node
    elseif type(node) == "table" then
        for _, v in ipairs(node) do flatten_text(v, out) end
        if node.text then flatten_text(node.text, out) end
    end
end

function Achievements:pageWords(pageno)
    local doc = self.ui and self.ui.document
    if doc and doc.getPageText then
        local ok, text = pcall(function()
            return doc:getPageText(pageno)
        end)
        if ok and text then
            local parts = {}
            flatten_text(text, parts)
            local words = core.count_words(table.concat(parts, " "))
            if words > 0 then return words end
        end
    end
    return nil  -- core falls back to default_words
end

function Achievements:startVisit(pageno)
    local count = self:pageCount()
    if not pageno or not count then
        self.visit = nil
        return
    end
    self.visit = {
        pageno = pageno,
        frac_start = (pageno - 1) / count,
        frac_end = pageno / count,
        words = self:pageWords(pageno),
        started = monotonic_now(),
        credited = false,
    }
end

--- Finalize the current visit (page turn, suspend, close, or the
--- periodic tick once required dwell is reached).
function Achievements:finalizeVisit(keep_open)
    local visit = self.visit
    if not visit then return end
    local state = self:loadState()
    if #state.achievements == 0 then
        -- Nothing to earn in this book; don't accumulate state.
        if not keep_open then self.visit = nil end
        return
    end
    local dwell = monotonic_now() - visit.started
    if visit.credited
            and dwell < core.required_dwell(visit.words,
                self:config()) then
        -- Already credited by the tick; turning the page now is
        -- normal reading, not a fast flip.
        if not keep_open then self.visit = nil end
        return nil
    end
    local events = core.record_visit(state, {
        frac_start = visit.frac_start,
        frac_end = visit.frac_end,
        words = visit.words,
        dwell = dwell,
        now = os.time(),
    }, self:config())
    if events.credited then
        visit.credited = true
        self:saveState()
        for _, ach in ipairs(events.newly_unlocked) do
            self:celebrate(ach)
        end
    elseif events.fast_flip then
        self:saveState()  -- persist flags for the parent report
    end
    if not keep_open then
        self.visit = nil
    elseif events.credited then
        -- Page credited; restart timing so verified minutes keep
        -- accruing (capped per visit) without double interval.
        visit.started = monotonic_now()
    end
    return events
end

function Achievements:tick()
    if self._closed then return end
    local visit = self.visit
    if visit and not visit.credited then
        local required = core.required_dwell(
            visit.words, self:config())
        if monotonic_now() - visit.started >= required then
            self:finalizeVisit(true)
        end
    end
    UIManager:scheduleIn(TICK_SECONDS, function() self:tick() end)
end

function Achievements:onReaderReady()
    self._closed = false
    self:loadState()
    self:startVisit(self:currentPage())
    UIManager:scheduleIn(TICK_SECONDS, function() self:tick() end)
end

function Achievements:onPageUpdate(pageno)
    self:finalizeVisit(false)
    self:startVisit(pageno or self:currentPage())
end

function Achievements:onSuspend()
    self:finalizeVisit(false)
end

function Achievements:onResume()
    self:startVisit(self:currentPage())
end

function Achievements:onCloseDocument()
    self._closed = true
    self:finalizeVisit(false)
    self:saveState()
    self.state = nil
end

----------------------------------------------------------------------
-- Kid view
----------------------------------------------------------------------

function Achievements:bookTitle()
    local doc = self.ui and self.ui.document
    if doc and doc.getProps then
        local ok, props = pcall(function() return doc:getProps() end)
        if ok and type(props) == "table" and props.title
                and props.title ~= "" then
            return props.title
        end
    end
    if doc and doc.file then
        return string.match(tostring(doc.file), "([^/]+)$")
            or tostring(doc.file)
    end
    return ""
end

function Achievements:celebrate(ach)
    local text = i18n.t("unlock_celebration", ach.title)
    if ach.reward_label then
        text = text .. "\n" .. i18n.t("locked_reward",
            ach.reward_label)
    end
    local dialog
    dialog = ButtonDialog:new{
        title = i18n.t("menu_title"),
        text = text,
        buttons = {
            {
                {
                    text = i18n.t("show_certificate"),
                    callback = function()
                        UIManager:close(dialog)
                        self:showCertificate(ach)
                    end,
                },
                {
                    text = i18n.t("later"),
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
end

--- Certificate with unlock code: the kid shows this to a parent,
--- who verifies the code in Parent mode and hands over the reward
--- (kept on the parent's phone, never on this device).
function Achievements:showCertificate(ach)
    local state = self:loadState()
    if core.ensure_completion_record(state, ach, os.time()) then
        self:saveState()
    end
    local code = core.unlock_code(
        self:deviceKey(), state, ach, hashfn)
    local dialog
    dialog = ButtonDialog:new{
        title = i18n.t("certificate_title"),
        text = core.certificate_text(
            state, ach, self:bookTitle(), code),
        buttons = { { {
            text = i18n.t("close"),
            callback = function() UIManager:close(dialog) end,
        } } },
    }
    UIManager:show(dialog)
end

function Achievements:showKidView()
    local state = self:loadState()
    local items = {}
    items[#items + 1] = {
        text = i18n.t("verified_so_far",
            math.floor(core.verified_percent(state))),
        enabled = false,
    }
    items[#items + 1] = {
        text = i18n.t("verified_minutes",
            math.floor(state.verified_seconds / 60)),
        enabled = false,
    }
    if #state.achievements == 0 then
        items[#items + 1] = {
            text = i18n.t("no_achievements"), enabled = false,
        }
    end
    for _, ach in ipairs(state.achievements) do
        local label
        if ach.unlocked then
            label = ach.title .. " — " .. i18n.t("unlocked_tap")
        else
            label = ach.title .. " — " .. i18n.t("locked",
                math.floor(core.achievement_progress(state, ach)
                    * 100))
            if ach.reward_label then
                label = label .. " · " .. i18n.t("locked_reward",
                    ach.reward_label)
            end
        end
        items[#items + 1] = {
            text = label,
            callback = function()
                if ach.unlocked then self:showCertificate(ach) end
            end,
        }
    end
    local menu
    menu = Menu:new{
        title = i18n.t("menu_title"),
        item_table = items,
        close_callback = function() UIManager:close(menu) end,
    }
    UIManager:show(menu)
end

----------------------------------------------------------------------
-- Parent mode
----------------------------------------------------------------------

function Achievements:promptPassword(title, hint, callback)
    local dialog
    dialog = InputDialog:new{
        title = title,
        input_hint = hint,
        text_type = "password",
        buttons = {
            {
                {
                    text = i18n.t("cancel"),
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = i18n.t("ok"),
                    is_enter_default = true,
                    callback = function()
                        local text = dialog:getInputText()
                        UIManager:close(dialog)
                        callback(text or "")
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Achievements:promptText(title, hint, callback, initial)
    local dialog
    dialog = InputDialog:new{
        title = title,
        input = initial or "",
        input_hint = hint,
        buttons = {
            {
                {
                    text = i18n.t("cancel"),
                    callback = function()
                        UIManager:close(dialog)
                    end,
                },
                {
                    text = i18n.t("next"),
                    is_enter_default = true,
                    callback = function()
                        local text = dialog:getInputText()
                        UIManager:close(dialog)
                        callback(text or "")
                    end,
                },
            },
        },
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function Achievements:setPasswordFlow(done)
    self:promptPassword(i18n.t("set_password_title"),
        i18n.t("set_password_hint"), function(first)
            if #first < 4 then
                self:showMessage(i18n.t("password_too_short"))
                return
            end
            self:promptPassword(i18n.t("confirm_password_title"),
                i18n.t("confirm_password_hint"), function(second)
                    if first ~= second then
                        self:showMessage(
                            i18n.t("passwords_differ"))
                        return
                    end
                    local record = core.make_password_record(
                        first, core.from_hex(random_hex(16)), hashfn,
                        hash_is_native and 5000 or 1000)
                    self:saveGlobalSetting(PASSWORD_SETTING, record)
                    self:showMessage(i18n.t("password_set"))
                    if done then done() end
                end)
        end)
end

function Achievements:parentGate(done)
    local record = self:globalSetting(PASSWORD_SETTING)
    if type(record) ~= "table" then
        self:setPasswordFlow(done)
        return
    end
    self:promptPassword(i18n.t("parent_mode"),
        i18n.t("enter_password"), function(text)
            if core.verify_password(text, record, hashfn) then
                done()
            else
                self:showMessage(i18n.t("wrong_password"))
            end
        end)
end

--- Milestones: ask a reward label for each (blank = none).
--- The label is shown to the kid as motivation; warn parents in
--- the hint not to type the actual secret code here.
function Achievements:addMilestonesFlow()
    local state = self:loadState()
    if #state.achievements > 0 then
        self:showMessage(i18n.t("already_have"))
        return
    end
    local cfg = self:config()
    local defs = {
        { 25, "Quarter of the book" },
        { 50, "Halfway there" },
        { 75, "Three quarters" },
        { cfg.finish_percent, "Finished the book" },
    }
    local labels = {}
    local function ask(i)
        if i > #defs then
            core.add_milestones(state, cfg, labels)
            self:saveState()
            self:showMessage(i18n.t("milestones_added"))
            return
        end
        self:promptText(
            i18n.t("reward_label_for", defs[i][2]),
            i18n.t("reward_label_hint"), function(text)
                labels[defs[i][1]] = core.clean_reward_label(text)
                ask(i + 1)
            end)
    end
    ask(1)
end

function Achievements:addCustomFlow()
    self:promptText(i18n.t("add_custom"),
        i18n.t("custom_title_hint"), function(title)
            if title == "" then return end
            local menu
            local function pick_kind(kind)
                UIManager:close(menu)
                self:promptText(title,
                    i18n.t("custom_value_hint"), function(value)
                        local n = tonumber(value)
                        if not n or n <= 0
                                or (kind == "percent" and n > 100) then
                            self:showMessage(
                                i18n.t("invalid_number"))
                            return
                        end
                        self:promptText(
                            i18n.t("reward_label_for", title),
                            i18n.t("reward_label_hint"),
                            function(label)
                                local state = self:loadState()
                                core.add_achievement(state, {
                                    id = "custom"
                                        .. tostring(os.time())
                                        .. random_hex(3),
                                    title = title,
                                    kind = kind,
                                    threshold = n,
                                    reward_label =
                                        core.clean_reward_label(
                                            label),
                                })
                                self:saveState()
                                self:showMessage(i18n.t(
                                    "achievement_added"))
                            end)
                    end)
            end
            menu = Menu:new{
                title = title,
                item_table = {
                    { text = i18n.t("custom_kind_percent"),
                      callback = function()
                          pick_kind("percent") end },
                    { text = i18n.t("custom_kind_minutes"),
                      callback = function()
                          pick_kind("minutes") end },
                },
                close_callback = function()
                    UIManager:close(menu) end,
            }
            UIManager:show(menu)
        end)
end

--- Parent verification of a certificate unlock code against
--- this book's completion records. Rate-limited per session:
--- 5 wrong tries lock verification for a minute.
function Achievements:verifyCodeFlow()
    if self._verify_locked_until
            and monotonic_now() < self._verify_locked_until then
        self:showMessage(i18n.t("verify_locked_out"))
        return
    end
    self:promptText(i18n.t("verify_code"),
        i18n.t("verify_code_hint"), function(text)
            local state = self:loadState()
            local ach = core.verify_unlock_code(
                self:deviceKey(), state, text, hashfn)
            if ach then
                self._verify_failures = 0
                self:showMessage(i18n.t("code_valid",
                    ach.title, self:bookTitle(),
                    math.floor(ach.unlock_percent or 0),
                    core.format_duration(ach.unlock_seconds),
                    core.format_date(ach.unlocked_at),
                    ach.reward_label or "-"))
            else
                self._verify_failures =
                    (self._verify_failures or 0) + 1
                if self._verify_failures >= 5 then
                    self._verify_failures = 0
                    self._verify_locked_until =
                        monotonic_now() + 60
                    self:showMessage(i18n.t("verify_locked_out"))
                else
                    self:showMessage(i18n.t("code_invalid"))
                end
            end
        end)
end

function Achievements:showParentMenu()
    local state = self:loadState()
    local items = {}
    items[#items + 1] = {
        text = i18n.t("achievements_count", #state.achievements),
        enabled = false,
    }
    items[#items + 1] = {
        text = i18n.t("verify_code"),
        callback = function() self:verifyCodeFlow() end,
    }
    items[#items + 1] = {
        text = i18n.t("add_milestones"),
        callback = function() self:addMilestonesFlow() end,
    }
    items[#items + 1] = {
        text = i18n.t("add_custom"),
        callback = function() self:addCustomFlow() end,
    }
    for idx, ach in ipairs(state.achievements) do
        items[#items + 1] = {
            text = i18n.t("delete_achievement") .. ": " .. ach.title,
            callback = function()
                local confirm
                confirm = ConfirmBox:new{
                    text = i18n.t("delete_confirm", ach.title),
                    ok_callback = function()
                        table.remove(state.achievements, idx)
                        self:saveState()
                    end,
                }
                UIManager:show(confirm)
            end,
        }
    end
    items[#items + 1] = {
        text = i18n.t("reading_speed", self:config().wpm),
        callback = function()
            self:promptText(i18n.t("reading_speed",
                    self:config().wpm),
                i18n.t("speed_hint"), function(value)
                    local n = tonumber(value)
                    if n and n >= 30 and n <= 1000 then
                        self:saveGlobalSetting(WPM_SETTING, n)
                    else
                        self:showMessage(i18n.t("invalid_number"))
                    end
                end, tostring(self:config().wpm))
        end,
    }
    items[#items + 1] = {
        text = i18n.t("parent_flags"),
        callback = function()
            self:showMessage(i18n.t("report_lines",
                math.floor(core.verified_percent(state)),
                math.floor(state.verified_seconds / 60),
                state.fast_flips or 0,
                state.fast_streak_flags or 0,
                state.uniform_flags or 0,
                state.tampered and i18n.t("yes")
                    or i18n.t("no")))
        end,
    }
    items[#items + 1] = {
        text = i18n.t("reset_progress"),
        callback = function()
            local confirm
            confirm = ConfirmBox:new{
                text = i18n.t("reset_confirm"),
                ok_callback = function()
                    state.intervals = {}
                    state.verified_seconds = 0
                    state.fast_flips = 0
                    state.fast_streak_flags = 0
                    state.uniform_flags = 0
                    state.tampered = false
                    state.dwell_samples = {}
                    for _, ach in ipairs(state.achievements) do
                        ach.unlocked = false
                        ach.unlocked_at = nil
                        ach.unlock_percent = nil
                        ach.unlock_seconds = nil
                    end
                    self:saveState()
                    self:showMessage(i18n.t("progress_reset"))
                end,
            }
            UIManager:show(confirm)
        end,
    }
    items[#items + 1] = {
        text = i18n.t("change_password"),
        callback = function() self:setPasswordFlow() end,
    }
    local menu
    menu = Menu:new{
        title = i18n.t("parent_menu_title"),
        item_table = items,
        close_callback = function() UIManager:close(menu) end,
    }
    UIManager:show(menu)
end

----------------------------------------------------------------------
-- Menu registration
----------------------------------------------------------------------

function Achievements:init()
    self.ui.menu:registerToMainMenu(self)
end

function Achievements:addToMainMenu(menu_items)
    menu_items.reading_achievements = {
        text = i18n.t("menu_title"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = i18n.t("menu_title"),
                callback = function() self:showKidView() end,
            },
            {
                text = i18n.t("parent_mode"),
                callback = function()
                    self:parentGate(function()
                        self:showParentMenu()
                    end)
                end,
            },
        },
    }
end

return Achievements
