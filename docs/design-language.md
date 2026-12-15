# Scout: design language

Scout's look is called **Signal**: a recording instrument built for keyboard use. Surfaces are solid, tight and high-contrast, in light and dark. One ember-coral color means "live" or "do it now". Everything else is ink and neutrals.

Code: `mac/Scout/Design/` (`Palette`, `Typography`, `Components`, `UIScale`, `Motion`, `ScoutMark`).

## Icon and mark

The app icon is a telescope seen end-on: you look into the barrel, and its lens glows ember-coral inside a dark glass slab. It shares an icon style with Apiary, an agent workspace app, and Honeybee, an agent-session tool. Apiary uses an amber hexagon and Honeybee uses stacked glass plates. All three use a dark rounded square, a beveled edge, a bottom band and light from within; Scout uses a coral lens.

- Rendered with the family's WebGL2 shader, `script/logo-signal/` (concept `C==16`, end-on variant `TV 3`; parameters in `final-takes.json`). See its README to re-render. Grid: an 824×824 body on a 1024 canvas, continuous-corner squircle, shadow inside the margin.
- The telescope reads as light, not as a drawing: the barrel rim is a soft glowing ring that is brightest on the side the lens leans toward, a fainter inner ring sits between rim and lens, and the lens is the one hot point. The rings and the lens sit slightly off centre, so the barrel seems to run back into the glass.
- 16 and 32 px are tuned by hand: the rim and lens are snapped to whole pixels, with a dark gap between them, no bevel and stronger contrast.
- The menu bar glyph is the same end-on telescope as a template image: a soft halo, a rim ring and a solid lens dot (black, adapts to the menu bar). It turns coral while recording. When an update is ready it gets a small dot at the top right, cut out of the rim and in the glyph's own ink, never a second color; the panel then shows a green status dot with "Update available" or "Restart to update" in place of Check for Updates….
- In the app, `ScoutMark` draws the same end-on telescope in SwiftUI: a soft glow, a rim ring lit toward the lens (`RimLight`), a faint inner ring and a warm lens (`LensFill`) set slightly off centre. Below 40 pt it drops the inner ring, as the 16 and 32 px icons do. Its `level` (0–3) dims or brightens it, for example one step per granted permission during onboarding, and it pulses while Scout is ready or recording.

Draw the telescope as light inside the glass: a filled glowing lens and soft rings. A thin luminous outline of a telescope reads as a neon sign or line art and breaks the family.

## Color

Every token is dynamic: it resolves per appearance. The Appearance setting (System, Light, Dark) picks the appearance; `--appearance=` overrides it for a run.

| Token | Light | Dark | Use |
|---|---|---|---|
| `canvas` | `#F6F6F4` | `#0A0A0C` | Window background |
| `surface` | `#FFFFFF` | `#141417` | Cards, panels, bars |
| `raised` | `#EEEEEB` | `#1E1E22` | Segmented track, chips, idle timer |
| `sunken` | `#E9E9E6` | `#060608` | Timeline well, code |
| `hud` | `#FFFFFF` | `#111113` | Recording bar, snippet stack, settings guide |
| `text` | `#0B0B0D` | `#F6F6F8` | Primary text |
| `textSecondary` | `#45454D` | `#B4B4BD` | Secondary text |
| `textTertiary` | `#63636C` | `#8C8C96` | Meta |
| `textQuaternary` | `#9C9CA3` | `#55555D` | Disabled only |
| `hairline` | `#E0E0DC` | `#26262B` | Dividers |
| `stroke` | `#C9C9C4` | `#3A3A41` | Borders |
| `accent` (`recording`) | `#F0482A` | `#FF5A3C` | Live, and the one primary action |
| `accentText` | `#C23113` | `#FF7A5E` | Coral as text or icon |
| `onAccent` | `#0B0B0D` | `#0B0B0D` | Labels on coral |
| `ink` / `onInk` | `#1C1C1E` / `#FFFFFF` | `#F2F2F4` / `#0B0B0D` | Selection, Finish, play |
| `positive` | `#0E7D3A` | `#3DDC84` | Sent, switches on |
| `caution` / `cautionFill` / `onCaution` | `#8A5300` / `#F5A524` / `#1A1300` | `#FFB224` / `#FFB224` / `#0B0B0D` | Needs a destination |
| `negative` / `negativeFill` | `#C81E44` / `#C8102E` | `#FF4F6E` / `#C8102E` | Discard, failures |
| `fill` / `fillRaised` / `fillStrong` | ink at 4 / 7 / 12 % | white at 5 / 9 / 15 % | Overlays, hover, pressed |

Contrast (WCAG 2.x): every text pair passes AA (4.5:1); disabled text is exempt. Body text on canvas or surface is 17–20:1, `textTertiary` is at least 5.5:1, `onAccent` on `accent` is 5.3 (light) and 6.4 (dark), `accentText` on surface is 5.6 and 7.2, `onCaution` on `cautionFill` is 9.1 and 10.9, white on `negativeFill` is 5.9. The token values above and `mac/Scout/Design/Palette.swift` define the color pairs.

Rules:

1. **Coral means live or now.** The recording block, the capture outline, the aim outline and chip, pins and the one primary button per view. Never selection, links, eyebrows or decoration.
2. **Selection is ink.** Selected tabs, segments, tasks and the play button are `ink` with `onInk` labels.
3. **State has one color each.** Amber: needs a destination (`cautionFill` for the action that fixes it). Green: sent. Crimson: discard and failures. State appears as a rail, tag, dot or filled action, always with a text label.
4. **Solid, not glass.** Surfaces are opaque tokens with a 1 pt `stroke` or `hairline`. Shadows are small and neutral. No colored glows outside the icon and mark.
5. **Shortcuts are visible.** Actions with a shortcut show it as a keycap (`KeyHint`). Keycaps on coral or ink buttons are dark and emphasized.

## Type

System fonts only (SF Pro, SF Mono). Numbers that change use monospaced digits so they don't jitter.

| Style | Spec | Use |
|---|---|---|
| `display` | SF Pro Heavy 34, condensed; onboarding Welcome 60, Ready 44, tracking −1.2 to −1.8 | Onboarding heroes |
| Step title | Heavy 30, tracking −0.6 | Onboarding steps |
| `title` | Bold 22 | Window titles |
| `headline` | Semibold 13 | Card titles |
| `body` | Regular 13 (onboarding message 15) | Body |
| `callout` | Regular 12 | Secondary body, transcript in the bar |
| `caption` | Medium 11 | Meta |
| `label` | Bold 10, uppercase, tracking 0.9 | Eyebrows, state tags |
| `numeric` | Semibold 12, monospaced digits | Timers, counts, step numbers |
| `key` | Semibold 10.5, monospaced digits, tracking 0.6 (12.5 in Settings) | Keycaps |
| `mono` | SF Mono Medium 11.5 | Paths, URLs, source locations |
| `transcript` | Semibold 22 | Live speech in onboarding |

## Shape and size

- Radii (`Radius`): tag 3, key 4, control 6, card 8, panel 10. The recording bar uses 12 on its bottom corners only.
- Controls are 28 pt high in the bar and 24–28 pt elsewhere.
- Every panel Scout leaves on screen has a visible one-click way out. Panels that take keys show `CloseButton`, an × with an `esc` keycap, at the trailing end of the header (the note card puts it beside *Send*). Cards that don't take keys show the × alone: the permission guide, the destination sheet's confirmation line, and basket notices that stay longer than two seconds or offer Undo. Those notices never take keys. The canvas toolbar keeps *Done esc*, and the recording bar keeps Discard and Finish. Notices that close themselves within two seconds need none. While *Find* is open in *Review & send*, its header hides Empty and ×, because `esc` leaves Find first. Send now can't be set to ⌘⌫, which empties the basket.
- Every surface scales with the UI size setting (`scaledToUISize()`): Small 0.86, Default 1, Large 1.15, Extra large 1.25. Small keeps controls at 24 pt or more. Floating panels scale too, both the panel and its content: the note card, the destination sheet, *Review & send* and its notices, the permission guide, the note aim's hint bar and chip, the capture tip, and the Linear sheets and popover. Open panels re-fit when the size changes. Controls keep a hit target of at least 24 pt at Small (`LiveUIScale.smallestHit`). `--size-drill=<dir>` (fresh `--data-root`) opens the note card, the sheet, *Review & send* and a notice at every size in dark and light. It checks that each panel is its base size × scale, that its content fits and that it's on screen, then changes the size while the sheet and the review are open, and saves `size-<surface>-<scheme>-<size>.png` and `size-drill.json`. `--note-drill=<dir> --note-scenario=sizes` opens it at all four sizes in dark and light, saves `card-size-<scheme>-<size>.png` and records whether the content fits the panel.

## The recording bar

While recording, the bar hangs from the top centre of the captured display like a notch: it starts at the screen's top edge (`NSScreen.frame`, not `visibleFrame`) and draws over the menu bar, top corners flush with the bezel, bottom corners rounded. Its window level (just above `CGWindowLevelForKey(.overlayWindow)`) is far above the menu bar (`.mainMenu`) and status items (`.statusBar`), and above Scout's capture frame. On a MacBook with a notch it wraps around the hardware notch (`NotchGeometry`, from `safeAreaInsets` and the auxiliary top areas): centred on the notch, taller by the notch's height, with the controls row directly under it, so no control is ever hidden. The band beside the notch is the bar's own fill, so in dark mode the notch and bar read as one shape. It moves only when the capture moves to another display. It is not draggable.

The layout never shifts. Every control has a fixed slot, from left to right: timer (coral while recording), voice level, transcript, `Task N · Next` (manual mode only), capture scope, Discard, Finish. The transcript and scope labels truncate inside their slots; the transcript fades in at its left edge. The Discard question replaces the transcript, task and scope slots in place, and Discard itself turns crimson in its own slot. Hover and press change only color. The bar's width is fixed for a given UI size.

## Motion

| Token | Spring | Use |
|---|---|---|
| `snappy` | response 0.32, damping 0.86 | Presses, toggles, hover |
| `smooth` | 0.55, 0.9 | Layout and color changes |
| `bouncy` | 0.45, 0.62 | Success moments: checks, pins, the mark lighting up |
| `step` | 0.6, 0.88 | Onboarding step transitions |

Delight is kept for real events: a permission granted, a pin dropped, a task delivered. Reduce Motion replaces movement with fades and stops the mark's pulse.

## Copy

Short, direct, second person. Say what happens, not what the feature is called: "Scout hears you", "Discard this recording?", "2 need a destination". Avoid internal terms such as "packet" or "capture mode" in the UI.

## Rendering the UI offscreen

`--design-gallery=<dir>` added to a `--simulate-session` run renders every surface with `ImageRenderer` in light and dark at all four sizes, plus a frame sequence of the recording bar with `bar-frames.json` (window frame and every control's position per frame). Use it to review design changes when the screen can't be captured.

`--panel-gallery=<dir>` renders the menu bar panel alone from fixed states (empty with hive not responding and updates not set up, five long recent tasks with a walkthrough and a drop count with one dismissed, every drop handled, drops with no handled reporting, a hive-only drop beside handled ones (collapsed and expanded), recording, an update available, an update ready to restart, and an update held during a recording), plus the menu bar glyph with and without the update dot (`menubar-*.png`), in light and dark at all four sizes, then quits. It needs no session and no permissions.

`--engine-gallery=<dir>` renders the onboarding Transcriber step (full window: Parakeet offer, Other options, every download state, Whisper chosen, Apple chosen), the Settings → Voice transcriber and model sections in every state (including Whisper kept and both installed), the menu bar Parakeet offer card, and the destination sheet while it finishes (loading, transcribing with time left, writing, fallback, not installed, keeping the live transcript), in light and dark at all four sizes, then quits. It skips the hotkey, the bridge and pruning, and never downloads.

`--picker-gallery=<dir> --picker-walkthrough=<walkthrough folder>` opens the real destination sheet in the middle of the main screen, loads targets the normal way (point `--apiary-bridge=` and `HIVE_V2_SOCKET_PATH` at `script/picker-fixture/serve.py` for fixture rows with looks), types a search, arrows, tabs to Project orchestrators and the first row without a look, and presses Return, saving `picker-<scheme>-<step>.png` and `picker-gallery.json` per step. `--picker-schemes=dark,light` picks the appearances and `--picker-pace=<factor>` slows the keys down for a screen recording. Add `--dry-run-delivery`.

`--safe-send-gallery=<dir> --picker-walkthrough=<walkthrough folder> --safe-send-log=<run dir>/deliveries.log` drives the undo window against the fixture bridge (`script/picker-fixture/serve.py script/picker-fixture/safe-send.json <run dir>`): a click then *Undo*, `Enter` and wait, `Enter Enter`, `esc` and `⌘Z`, a preselected suggestion then `Enter`, and closing the panel mid-countdown. It saves `safe-send-<scheme>-<step>.png` and `safe-send.json`, whose `checks` count the deliveries the bridge logged for each step, and ends by pressing `Enter` and quitting inside the window.

`--review-gallery=<dir>` renders the review window from fixture sessions (1, 3 and 8 tasks with every delivery state and long titles, a five-minute session, leftover speech only, and no session) in light and dark at all four sizes, at the default and the minimum window size, then hosts the 3-task fixture in a live window and saves frames after split, join, delete, undo and include, with `live-log.txt`. It skips the global hotkey, the bridge and session pruning, so it can run beside an everyday Scout.

Add `--optimise-states=Fixtures/optimise` to `--review-gallery=<dir>` to render the Optimise states instead: idle, running, suggestions (merge, split and question, crossing a marked cut), partly accepted, all decided, failure and a walkthrough. They come from the sample `optimise.v1.json` files, in light and dark at the default and the minimum window size. Running, cancel, boot failure and cleanup failure go through the real engine against `script/optimise/mock-hive.py`, one mock per mode, each on its own socket: `hang` (`--optimise-hang-socket=`), `success` (`--optimise-success-socket=`), `cleanup-timeout` (`--optimise-cleanup-socket=`) and `boot-failure` (`--optimise-boot-socket=`). A missing hive is the plain failure. The live window cancels a hanging run, runs Optimise, accepts and undoes suggestions, then runs again against the mock that never confirms the stop, so the cleanup error stays up through accept and undo. Its frames go to `live-frames/`, with `live-log.txt`.

`script/close-drill.sh <Scout.app> <out dir>` checks the way out of every key-taking panel with real input. Against the fixture bridge (`note.json`), in dark and light, it opens the note card, the destination sheet (from a note) and *Review & send*. It closes each one with a real click on its × and again with `esc`. The sheet must return to the note. The frontmost app must not change and no modifiers may stay held. It then fills the basket with four notes, one of them locked to a batch, and in each appearance empties it with a real ⌘⌫ in *Review & send*. Three captures must go, the locked one must stay, the notice must say so, and a copy must land in `Basket/Emptied/`. A real click on *Undo* must bring all four back and remove the copy. A real click on the panel's *Empty* must leave the copy after the notice expires. The menu's *Empty* with only the locked capture must say there's nothing to empty. Then, in each appearance, it deletes single captures. A real ⌫ must remove the selected one from the basket and from the review, with a copy and a *Deleted* notice. A real ⌘Z must put it back in both. A real click on a row's × must remove it, and a real click on *Undo* must restore it. ⌫ on the locked capture must refuse with *Can't delete*. ⌥⌫ must leave a capture out without removing it. It saves `close-<surface>-<scheme>.png` and `close-drill.json` and exits nonzero on any failure.

`script/clipboard-drill.sh <Scout.app> <walkthrough fixture> <out dir>` checks that Scout writes the clipboard only when asked. It serves `script/picker-fixture/clipboard.json` and launches Scout four times with `--clipboard-drill=<fixture> --clipboard-phase=bridge|hive|clipboard-only|basket`: against the fixture bridge (a send, `esc` that must land in *Not sent*, `esc` while the recording is still finishing, a refused send that must land in *Not delivered*, `esc` on a sent confirmation that must not, the menu's *Copy*, a ⌃⌥Q note sent and one put on *Clipboard only*, and a proof review that Apiary refuses, whose line must say "Not added"), with hive alone, with neither (*Clipboard only* after the recording is ready, while it is still finishing, and with ⌘↩, which must copy an immediate drop), and with the basket on. Before each case it puts a fresh sentinel string on the clipboard, and `clipboard-<phase>.json` records what the clipboard holds afterwards and the change count, and checks each case's own outcome (the route, the unsent entry, the confirmation). Sends, failures, `esc`, notes and basket batches must leave the sentinel; *Clipboard only* and *Copy* must replace it with the drop. It saves the clipboard as it was to a file before the first case and restores it after every launch, and once more on exit even if a launch died; if that last restore fails it keeps the snapshot and says where. No case runs without a saved snapshot. The script exits nonzero if any case fails.

`script/finalize-drill.sh <Scout.app> <walkthrough fixture> <out dir>` checks that nothing is lost while a walkthrough finishes saving. Against the fixture bridge with one data root, it launches Scout with `--finalize-drill=<fixture> --finalize-phase=kill --finalize-choice=scout --finalize-hold-seconds=90`, which records, sends to Scout while the recording is still finishing, and holds the finalize once its state is saved; the script then SIGKILLs it and relaunches with `--finalize-phase=relaunch`, which must finish the walkthrough from the saved state and deliver it exactly once. It repeats this killing before finish starts (`--finalize-label=early --walkthrough-finish-delay-ms=90000`, so only the checkpoint taken before the session ends is on disk), and with `--finalize-choice=none`, which must come back as *Not sent*. Then `--finalize-phase=error --fail-finalize` makes the finalize throw: the partial folder and saved state must be kept and the recording listed with *Retry finalize*, and after a relaunch `--finalize-phase=error-retry` presses it, which must finish and deliver once. Each phase writes `finalize-<phase>-<choice>.json` with its checks and `menu-*.png`; the script exits nonzero if any check fails.

`--basket-drill=<walkthrough fixture> --basket-scenario=dogfood|immediate|fill|after-kill|quiet|quiet-off|shortcuts --basket-log=<run dir>/deliveries.log` drives the Basket against the fixture bridge. It turns Dogfood mode on and records one voice capture, which goes straight into the basket. It adds five written notes through `Basket.add(captures:context:)` across Apiary and Polytext, one worded so the heuristic puts it in the wrong place. It opens *Send batch*, fixes every capture that isn't where it belongs with ↓ and a number key, and presses ↩ (or ⌘↩ for `immediate`). It then waits for the bridge to mark the drops handled. `basket-<scenario>.json` records the groups before and after, the keystrokes, the timings and the deliveries, and it saves `basket-*.png` of the panel and `menu-*.png` of the menu in dark and light. `fill` fills the basket and waits to be killed; `after-kill` sends what survived. `drops` relaunches without sending and renders the persisted counter, collapsed and expanded. `quiet` and `quiet-off` take `--basket-quiet-minutes=` and `--basket-quiet-seconds=` and check that the quiet send fires only when it's on. `--basket-voice-expect=<destination>` says where the voice capture belongs. `shortcuts` presses the Dogfood shortcut on and off, then the basket shortcut with an empty and a full basket, with real key events in dark and light. For each press it records the notice, whether the panel took keys and the frontmost app. `finishing` (with `--walkthrough-finish-delay-ms=`) records a voice capture and presses the real basket shortcut while it is still saving, checks the *Finishing* row, sends with a real ↩ and checks that the bridge accepted it exactly once, after `walkthrough.json` was written. It then forces a permanent refusal (the reason and *Send again* must show, and Send again must deliver it once) and a transient "still being written" refusal (it must be retried and sent without a failure). `live` with `--basket-target=<kind:id>` is the check against a real Apiary: a Basket batch of a still-saving recording and a note, a note sent from the destination sheet, and a recording chosen in the sheet while it is still saving. All go to that one destination and are recorded in `basket-live.json`. Real Apiary only reads bundles under `~/Library/Application Support/Scout/walkthroughs`, so it needs that `--data-root`. `script/basket-drill.sh <Scout.app> <walkthrough fixture.json> <out dir> [previous Scout.app]` runs it against the strict fixture bridge and, given an older build, lets that build leave captures stuck in the basket and checks that the new build sends them all.
