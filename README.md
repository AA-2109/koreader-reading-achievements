# Reading Achievements (KOReader plugin)

Parents promise a reward — a coupon code, a game code (V-Bucks
etc.), a treat — for **verified reading**. The kid earns it by
actually reading the book. Fast flipping and jumping to the last
page earn nothing.

**The reward itself is never stored on the device.** Unlocking an
achievement shows a certificate with an unlock code; the kid shows
it to a parent, who verifies the code in Parent mode and hands
over the reward from their own phone. There is nothing on the
reader worth extracting over USB.

English-only UI. Works with reflowable books (EPUB/FB2/MOBI) and
PDF. Scanned PDFs without a text layer still work, but every page
is assumed to have 250 words (see anti-cheating below).

## Install

Copy the `achievements.koplugin` folder into KOReader's `plugins/`
directory (so you end up with `koreader/plugins/achievements.koplugin/`)
and restart KOReader. The plugin only appears while a book is open.

## Parent guide

Achievements and progress are **per book**; the parent password
and reading-speed setting are **device-wide** (same for every
book). Set achievements up *before* the kid starts reading —
reading done while a book has no achievements earns no credit.

1. Open the book, top menu → **Tools → Reading achievements →
   Parent mode…**. First time, you set a parent password
   (at least 4 characters, entered twice). It protects all Parent
   mode settings on this device. **There is no password recovery
   in the plugin** — if you forget it, Parent mode stays locked
   until the plugin's global settings are cleared by hand, so
   pick something you will remember.
2. **Add milestone achievements (25/50/75/finish)…** creates
   achievements at 25% / 50% / 75% / finished (90% verified, so
   front/back matter can be skipped). This one-tap set can only
   be added to a book that has no achievements yet. For each
   milestone you may type a **reward label** — e.g.
   `500 V-Bucks` — shown to the kid as motivation (blank = no
   label). The label is *not* the secret: **never type the actual
   coupon code there.** Keep the real code on your phone.
   Alternatively, **Add custom achievement…** (can be added any
   time, also on top of milestones): your own title, then either
   a verified percentage of the book (max 100) or a number of
   verified reading minutes, with an optional reward label.
3. Hand the reader over. The kid's view needs no password:
   **Tools → Reading achievements → Reading achievements** shows
   verified % of the book, verified reading minutes, and each
   achievement — locked ones with how far along they are
   ("Locked — 40% of the way there") and their reward label,
   unlocked ones tappable for the certificate. Unlocking also
   pops a celebration dialog with a **Show certificate** button.
   The certificate looks like this (the Reward line appears only
   if a label was set; other achievements say "Achievement
   unlocked" instead of "Book completed"):

   ```
   ------------------------------
   Book completed
   ------------------------------
   Finished the book
   "The Hobbit"

   Verified reading: 93% of this book
   Read time: 4 h 20 min
   Completed: 2026-12-14
   Reward: 500 V-Bucks

   Unlock code:
   XXXX-XXXX-XXXX

   Show this to your parents for rewards.
   ```

4. Kid shows you the certificate. Open **the same book** (codes
   only verify against the book they were earned in) →
   **Tools → Reading achievements → Parent mode…** → enter the
   parent password → **Verify unlock code…** and type the code
   (case, dashes and spaces don't matter). Valid shows the
   achievement, book, verified %, read time, completion date and
   reward label — then hand over the reward. Invalid means
   forged, mistyped, or the wrong book is open. Five wrong tries
   lock verification for a minute.
5. Parent mode also has:
   - **Reading speed: N words/min…** — device-wide, 30–1000
     (default 150; see below),
   - **Parent report** — verified % and minutes, fast page flips
     seen, fast-flipping streaks flagged, suspiciously uniform
     page timing flags, and whether tampering was detected,
   - **Delete achievement: …** — one entry per achievement,
   - **Reset progress for this book** — zeroes verified credit
     and re-locks achievements (the achievements themselves stay),
   - **Change parent password**.

## How anti-cheating works

Credit is earned for *verified reading*, never for position:

- **Dwell time per page.** A page is credited only if it was on
  screen long enough to plausibly read its words at the configured
  speed (default **150 words/minute**, adjustable 30–1000; kids
  typically 100–200). Word count comes from the page's actual
  text; if a page has no extractable text (e.g. scanned PDF),
  250 words are assumed. Minimum 4 s even for near-empty pages,
  maximum required 240 s for dense pages. The current page is
  credited as soon as its required dwell is met, so finishing
  the last page unlocks without needing another page turn.
- **Jumping earns nothing for skipped pages.** Only the page
  actually dwelled on can earn its own slice of the book, so
  jumping to the last page earns at most that one page. Skipped
  pages can be read later for credit; backtracking is free.
- **Book fraction, not page count.** Credit is measured as a
  fraction of the whole book, so cranking the font size up (more,
  emptier pages) gains nothing — each page is worth proportionally
  less and requires proportionally less dwell.
- **No double credit toward percentages.** Re-reading a credited
  page doesn't count twice toward percent achievements. (Verified
  *minutes* do keep accruing while re-reading, capped per page
  as below — re-reading is still reading.)
- **Idle cap.** Verified *time* (for minutes achievements and the
  certificate's read time) is capped at 3× the page's required
  dwell, so leaving the book open doesn't farm minutes.
  Sleep/closed time never counts; dwell uses a monotonic clock,
  so changing the device clock creates nothing.
- **Fast-flip flags.** Pages turned in under half the required
  time are counted; streaks of 5+ are flagged in the parent
  report. Informative only — the real protection is zero credit.
- **Auto-turner hint.** 20+ credited pages with suspiciously
  identical dwell times flag in the parent report.
- **Tamper-evident state.** Progress, thresholds, labels, unlocks
  and completion records are HMAC-SHA256-signed, bound to this
  book file and this KOReader install. Editing the book's sidecar
  file (`.sdr`) to grant credit, lower a threshold, or copy
  progress from another book/device fails verification: credit
  resets, achievements re-lock, the kid sees a warning, and the
  parent report shows "Tamper detected: yes".
- **Unlock codes can't be invented.** The code is an HMAC of the
  completion record (book, achievement, verified %, read time)
  under a device key kept in KOReader's global settings, rendered
  as `XXXX-XXXX-XXXX` in an unambiguous alphabet (no 0/O, 1/I/L
  lookalikes) with a check character. Stats are snapshotted at
  unlock, so the same completion shows the same code every time,
  even after reading further; a code from another book,
  achievement or device doesn't verify. The parent password is
  stored salted + iterated SHA-256.

Where things live: achievements/progress in the book's sidecar
(`.sdr`) metadata; parent password, reading speed, device key
and install id in KOReader's global settings. The reward secret
is stored nowhere.

## Threat model — honest limits

This stops **casual** cheating: flipping, jumping, clock tricks,
font tricks, leaving the book open, and naively editing files.

**USB attacks have zero reward value:** the coupon/V-Bucks code is
not on the device, so there is nothing to extract. What a
determined kid with a USB cable *can* still do:

- **Fake a certificate image** (screenshot/photo editing). That's
  why the parent verifies the unlock code in Parent mode instead
  of trusting the picture — a fake code won't verify.
- **Share a real certificate** with a sibling/friend. The code is
  bound to this book + achievement + device, and verification
  shows the book, read time and date; it proves *someone* read it
  on *this* reader, not who. Check the stats look like your kid.
- **Extract the device key / modify the plugin code** (reading
  Lua, editing files). With the key, codes and progress can be
  forged. No on-device scheme fully prevents this; verification
  plus stats sanity (100% in 4 minutes?) is the check. An auto
  page-turner with randomized timing would also eventually earn
  credit — it still has to spend roughly real reading time, which
  is the point.

If the reward is valuable, treat a valid code as "very likely read
it", not proof.

Other limits:

- Dwell proves the page was displayed, not that eyes read it.
- Reading before achievements are added to a book earns no
  credit; add them first.
- Page fractions shift slightly if font/layout changes mid-book;
  credited intervals merge, so this is approximate, not exact.
- Picture books / comics: few words per page → the 4 s minimum
  dominates; consider lowering reading speed instead.
- Verification works against the currently open book; open the
  book the certificate is for before verifying.
- Not yet verified on a real device (see below).

**Upgrading from the stored-reward version:** existing saved
states are recognized and migrated on first load — progress and
unlocks are kept, any stored reward secret is wiped, and unlocked
achievements get certificates with unlock codes. From then on the
reward lives only with the parent, as above.

## Related plugins

Other KOReader plugins gamify reading for the reader themselves;
this one is specifically about a parent setting rewards a kid
earns with verified reading:

- [Reading Insights](https://baike.dev/en/tools/readinginsightskoplugin)
  — reading-history statistics with 80+ all-time achievements
  (books finished, hours, streaks, …) from KOReader's statistics
  database.
- [ReadMastery](https://github.com/Lalocaballero/readmastery.koplugin)
  — XP, levels, daily streaks with freeze tokens, achievements
  and progressively unlocked analytics.
- [ReadQuest](https://github.com/mrHizen/readquest.koplugin)
  — reader ranks, challenges and goals around your library and
  reading history.
- [Reading Streak](https://github.com/advokatb/readingstreak.koplugin)
  — tracks consecutive reading days to build a habit.

None of those (per their published descriptions) do parent-set
rewards, anti-cheat verified-reading credit, or unlock codes a
parent verifies — that's the niche here. For self-motivation
stats and streaks, they do far more than this plugin.

## Development

Pure logic (credit engine + crypto + unlock codes + certificate)
in `achievements.koplugin/core.lua`, KOReader glue in `main.lua`,
strings in `i18n.lua`. Tests run off-device:

```sh
lua5.4 tests/run_tests.lua
```

60 tests: dwell scaling, flipping/jumping/font/idle rules,
milestones, minutes, uniformity detection, SHA-256/HMAC known
vectors, password records, state signing/tamper/binding, unlock
code format/determinism/distinctness, code verification
(valid/forged/wrong book), certificate formatting, reward-label
cleaning, legacy-state migration (secret wiped), i18n
completeness, syntax.

Status: **unverified on a real Paperwhite/KOReader device** —
`onPageUpdate`, `getPageText` shapes, `ffi/sha2` availability and
dialog behaviour are API-level only, all pcall-guarded with
fallbacks (pure-Lua SHA-256 included).

## License

MIT — see [LICENSE](LICENSE).
