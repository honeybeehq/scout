# Scout Product Taste & Verification Contract

Read this alongside `README.md`, `docs/design-language.md`, and `docs/experience.md` before writing a brief, building a feature, or critiquing a result. Every Champion, Project Lead, and Taste Critic shares this bar.

## 1. What 10/10 Feels Like

- **2-second fire-and-forget capture ("Drop by default"):** press a global shortcut from any app, point/speak/draw, release — zero mode pickers, zero window/screen choosers, zero chat ceremony. Nothing leaves the Mac until you send it.
- **Signal visual instrument (`docs/design-language.md`):** solid, tight, high-contrast macOS surfaces (never frosted glass mush or colored glows). **Ember-coral (`#F0482A` / `#FF5A3C`) means "live" or "do it now"** and nothing else. Selection is `ink`; state has one color each (`positive`, `caution`, `negative`), always paired with a label.
- **Zero layout jitter, fixed slots:** every control on the 36 pt recording bar (notch-aware, never steals focus, excluded from recordings) sits in a fixed slot with monospaced digits (`SF Pro` / `SF Mono`) so nothing shifts while speaking, hovering, or switching capture scope.
- **Smart, safe delivery:** Jev target ranking routes drops to the warm active session / right repo automatically (or safe clipboard/Linear fallback), idempotent sends, durable media protection before any rebuild, and crystal-clear redaction/privacy boundaries.
- **All four UI sizes & both appearances:** every surface (onboarding, menu bar panel, recording bar, review window, note card) passes WCAG AA (≥4.5:1) in Light and Dark at Small, Default, Large, and Extra Large.

## 2. Current North Star Forest

1. **Fire-and-forget Drop workflow & Apiary bridge:** default Drop intent, durable `drops.handled` ledger sync with Apiary, and warm-lead-first target routing via Jev.
2. **Canvas mode & capture polish:** draw on screen, elements, and windows (`⌃⌥D` / `⌃⌥⇧D`) surviving Esc/quit/crashes, crisp element pinning with Web SDK `file:line`.
3. **Transcription & segmentation quality:** reliable on-device Whisper large-v3-turbo option alongside Apple transcriber, clean automatic + manual (`⌃⌥B`) task cuts, ~30 ms zero-reencode clip cuts.
4. **Linear integration & safe distribution:** zero-friction filing to Linear with optional agent start, Sparkle auto-updates, and rock-solid permissions/onboarding.

## 3. Anti-Slop List (Reject on Sight)

- **Design-language drift:** never use coral for selection/links/decoration, never add glass/blur where solid `Palette` tokens belong, never draw the telescope mark as a thin neon outline, and never ship a shortcut without its `KeyHint` keycap.
- **Interrupting the user's flow:** the recording bar must never steal focus, jump displays unnecessarily, or shift controls when text changes; never force a multi-step wizard before recording can start.
- **Privacy or data-loss bugs:** never leak unredacted sensitive screen content, never delete or overwrite source media before the rebuilt walkthrough/clip is durably saved, and never let Discard destroy already-sent tasks.
- **Unverified gallery changes:** never ship a UI change without checking all four UI sizes × Light/Dark in Scout's built-in gallery runners.

## 4. Three-Layer Verification Oracle

1. **Mechanical Oracle:**
   - `swift build` and `swift run scout-segment --check Fixtures/sessions` pass cleanly.
   - `cd sdk/web && pnpm e2e` passes for Web SDK changes; `script/verify-sparkle.sh` for release/update changes.
   - Pre-push evidence guard (`script/install-hooks.sh`) stays clean with no stray evidence committed.
2. **Behavioral & Visual Oracle:**
   - Run headless end-to-end simulation & gallery checks on the built app:
     - `--simulate-session=... --dry-run-delivery --simulate-pin --simulate-review`
     - `--design-gallery=/tmp/scout-gallery` (all surfaces, Light & Dark, all 4 sizes, plus `bar-frames.json`)
     - `--panel-gallery=/tmp/scout-panel` and `--review-gallery=/tmp/scout-review`
     - `--capture-ux-demo=...` for capture timing and flow verification
   - Inspect rendered screenshots for contrast, fixed-slot stability, notch clearance, and zero truncation glitches.
3. **Cross-Model Taste Critic (Required for Major UX / Surface Changes):**
   - Spawn an independent critic on a **different model family** to inspect the Light/Dark × 4-size gallery renders and capture flow against `docs/design-language.md` and Sections 1–3 on a 1–10 rubric.
   - Iterate until the Critic scores **≥9/10** before escalating to the operator.

## 5. Taste Flywheel (Learned Rules)

Whenever the operator flags a specific detail:
1. Fix the specific instance.
2. Sweep the surrounding surface for the entire class of flaw.
3. Append the durable rule below so every future Champion, Lead, and Critic inherits it automatically.

- **2026-12-03 — Drop by default:** Most Scout captures are fire-and-forget drops (no chat reply expected); optimize the default path for speed, smart routing, and zero extra confirmation clicks.
- **2026-12-03 — Privacy before publishing:** Treat screen recordings and public repos with strict redaction checks; never publish recordings containing personal handles, credentials, or unintended windows.
- **2026-12-03 — Protect source media first:** Never rebuild or replace a walkthrough clip until its source media is durably protected on disk.
- **2026-12-03 — One obvious way out:** Anything Scout leaves on screen (a pinned drawing, note aim, a toast with an action) has a visible one-click dismiss or clear, not just a shortcut. Clearing is undoable and keeps a copy until the user deletes it.
- **2026-12-04 — Select, don't choose a mode:** Pointing surfaces take hover = element, drag = area, with no mode picker first. Selections stay on screen, numbered, adjustable and removable while you write, and their numbers match what will be sent. Prove pointing in Chromium and Electron apps as well as native ones.
- **2026-12-04 — Decide input at the event:** Whether Scout takes a click or key is decided from that event itself (its flags, the live modifier state), never from a UI state armed by a delay or a missed `flagsChanged`. Delays govern only what Scout shows. Prove input changes with `script/aim/drill.sh`-style real input that counts what reached the app, not with simulated events.
- **2026-12-04 — Fixtures enforce the receiver's contract:** A mock bridge ports the receiver's real validation and refusal codes (Apiary's `readWalkthroughBundle`), so a drill fails where production would. Scout hands Apiary or hive only a finished walkthrough folder, waits while one is still saving, and retries a not-ready refusal instead of reporting it.
