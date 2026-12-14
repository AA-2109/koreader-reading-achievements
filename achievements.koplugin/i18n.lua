--[[--
Reading Achievements — UI strings (English only, deliberately;
does not follow KOReader's UI language).
--]]

local i18n = {}

local strings = {
    menu_title = "Reading achievements",
    parent_mode = "Parent mode…",
    set_password_title = "Set parent password",
    set_password_hint = "New parent password",
    confirm_password_title = "Repeat parent password",
    confirm_password_hint = "Same password again",
    password_too_short = "Password needs at least 4 characters.",
    passwords_differ = "Passwords do not match. Try again.",
    password_set = "Parent password set.",
    enter_password = "Parent password",
    wrong_password = "Wrong password.",
    change_password = "Change parent password",
    add_milestones = "Add milestone achievements (25/50/75/finish)…",
    add_custom = "Add custom achievement…",
    custom_title_hint = "Achievement title",
    custom_kind_percent = "Unlock at verified % of book…",
    custom_kind_minutes = "Unlock after verified minutes…",
    custom_value_hint = "Number",
    reward_label_hint = "Reward label, e.g. 500 V-Bucks (NOT the code itself!)",
    reward_label_for = "Reward label for: %s",
    achievement_added = "Achievement added.",
    invalid_number = "Enter a number greater than 0 (max 100 for %).",
    reading_speed = "Reading speed: %d words/min…",
    speed_hint = "Words per minute (kids: 100–200)",
    reset_progress = "Reset progress for this book",
    reset_confirm = "Reset all verified progress and re-lock achievements for this book?",
    progress_reset = "Progress reset.",
    delete_achievement = "Delete achievement",
    delete_confirm = "Delete “%s”?",
    parent_flags = "Parent report",
    no_achievements = "No achievements yet. A parent can add some in Parent mode.",
    verified_so_far = "Verified reading: %d%% of this book",
    verified_minutes = "Verified reading time: %d min",
    locked = "Locked — %d%% of the way there",
    locked_reward = "Reward: %s",
    unlocked_tap = "Unlocked! Tap for your certificate",
    unlock_celebration = "Achievement unlocked: %s!",
    show_certificate = "Show certificate",
    certificate_title = "Certificate",
    later = "Later",
    close = "Close",
    cancel = "Cancel",
    save = "Save",
    next = "Next",
    ok = "OK",
    verify_code = "Verify unlock code…",
    verify_code_hint = "Code from the certificate, e.g. XXXX-XXXX-XXXX",
    code_valid = "Valid unlock code.\n\nAchievement: %s\nBook: %s\nVerified reading: %d%% of this book\nRead time: %s\nCompleted: %s\nReward label: %s\n\nYou can hand over the reward.",
    code_invalid = "This code is not valid for this book. Check the typing, and make sure this is the book the certificate is for.",
    verify_locked_out = "Too many wrong codes. Wait a minute and try again.",
    tamper_warning = "Saved progress for this book did not verify (edited or copied from elsewhere), so credit was reset. A parent can check the report in Parent mode.",
    report_lines = "Verified: %d%% of book, %d min\nFast page flips seen: %d\nFast-flipping streaks flagged: %d\nSuspiciously uniform page timing flags: %d\nTamper detected: %s",
    yes = "yes",
    no = "no",
    no_document = "Open a book first.",
    milestones_added = "Milestone achievements added.",
    already_have = "This book already has achievements.",
    parent_menu_title = "Parent mode",
    achievements_count = "Achievements in this book: %d",
}

function i18n.t(key, ...)
    local s = strings[key] or key
    if select("#", ...) > 0 then
        return string.format(s, ...)
    end
    return s
end

i18n.strings = strings

return i18n
