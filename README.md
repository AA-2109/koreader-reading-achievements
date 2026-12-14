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

English-only UI. Works with EPUB/FB2/MOBI and PDF (with a text
layer; scanned PDFs fall back to an assumed words-per-page).

## Install

Copy the `achievements.koplugin` folder into KOReader's `plugins/`
directory and restart KOReader.

## Parent guide

1. Open the book, top menu → **Tools → Reading achievements →
   Parent mode…**. First time, you set a parent password
   (device-wide, protects all settings below).
2. **Add milestone achievements** creates achievements at 25% /
   50% / 75% / finished (90% verified, so front/back matter can be
   skipped). For each you may type a **reward label** — e.g.
   `500 V-Bucks` — shown to the kid as motivation. The label is
   *not* the secret: **never type the actual coupon code there.**
   Keep the real code on your phone. Or **Add custom achievement**:
   any verified percentage, or a number of verified reading
   minutes, with an optional label.
3. Hand the reader over. **Tools → Reading achievements** (no
   password) shows progress and locked/unlocked achievements,
   including the reward label. Unlocking pops a celebration;
   tapping an unlocked achievement shows its **certificate**:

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

4. Kid shows you the certificate. Open the same book → **Parent
   mode → Verify unlock code…** and type the code (case and dashes
   don't matter). Valid shows the achievement, book, verified %,
   read time and completion date — then hand over the reward.
   Invalid means forged, mistyped, or the wrong book is open.
   Five wrong tries lock verification for a minute.
5. Parent mode also has: reading-speed setting, a parent report
   (verified %, fast-flip counts, suspicious-timing flags, tamper
   flag), delete achievement, reset progress, change password.

## How anti-cheating works

Credit is earned for *verified reading*, never for position:

- **Dwell time per page.** A page is credited only if it was on
  screen long enough to plausibly read its words at the configured
  speed (default **150 words/minute**, adjustable 30–1000; kids
  typically 100–200). Word count comes from the page's actual
  text. Minimum 4 s even for near-empty pages, maximum required
  240 s for dense pages.
- **Jumping earns nothing for skipped pages.** Only the page
  actually dwelled on can earn its own slice of the book, so
  jumping to the last page earns at most that one page. Skipped
  pages can be read later for credit; backtracking is free.
- **Book fraction, not page count.** Credit is measured as a
  fraction of the whole book, so cranking the font size up (more,
  emptier pages) gains nothing — each page is worth proportionally
  less and requires proportionally less dwell.
- **No double credit.** Re-reading a credited page doesn't count
  twice toward percentages.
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
  resets, achievements re-lock, and the parent report shows
  "Tamper detected: yes".
- **Unlock codes can't be invented.** The code is an HMAC of the
  completion record (book, achievement, verified %, read time)
  under a device key kept in KOReader's global settings, rendered
  as `XXXX-XXXX-XXXX` in an unambiguous alphabet (no 0/O/1/I)
  with a check character. Same completion → same code every time;
  a code from another book, achievement or device doesn't verify.
  Parent password is stored salted + iterated SHA-256.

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
