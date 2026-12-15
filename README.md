# Scout

Use your app, say what's wrong, point at it. Scout turns what you say into work for your coding agents, with what you saw and pointed at attached. With hive or Apiary it hands the work straight to an agent session. Without them, it puts it on the clipboard so you can paste it into any agent or chat.

Scout is a native macOS app (Swift 6, SwiftUI, macOS 26). A Linux version comes later.

## Install

Scout needs macOS 26 or later. Download the latest DMG from [GitHub Releases](https://github.com/honeybeehq/scout/releases/latest), drag **Scout** into **Applications** and open it.

The [user guide](docs/guide/index.md) covers [installing and permissions](docs/guide/install.md), [your first recording](docs/guide/first-recording.md), [walkthroughs and tasks](docs/guide/modes.md), [hotkeys](docs/guide/hotkeys.md), [sending tasks](docs/guide/sending.md), [privacy](docs/guide/privacy.md), [updates](docs/guide/updates.md) and [troubleshooting](docs/guide/troubleshooting.md).

## Status

What works today:

- **Onboarding.** Live permission checks for Screen Recording, Microphone and Accessibility, a guide card that follows System Settings, relaunch-and-resume, an on-device voice check, pointing practice, and hive/Apiary detection.
- **Scouting.** Press `⌃⌥S` and talk. Recording starts at once with no picker; capture follows the pane or window under the pointer across displays, E widens it (both recent areas, window, screen) and ⇧E follows again. Discard in the recording bar, or `⌃⌥X` twice, throws the recording away without sending anything. `⌥`-drag draws. On-device transcription with word timings, app/window/URL context, pointer dwell targets, and `⌥`-click pins feed the breakpoint engine, which cuts the stream into tasks while you talk.
- **Walkthroughs.** A hotkey recording ends as one walkthrough.v1 bundle (transcript with word timings, key frames, pointed-at elements, drawings, how the captured area changed, a short list of asks and the clip) under `~/Library/Application Support/Scout/walkthroughs`, and it reaches the clipboard only when you pick *Clipboard only* or *Copy*. Press `⌃⌥B` to start a new ask: what you say next begins it, the bundle records a `break` event, and the bar shows "New ask"; elsewhere Scout splits asks on its own. "Record as tasks" in the menu bar keeps the task flow below.
- **Canvas.** `⌃⌥D` draws over any app on every display: pen, highlighter, arrows, boxes, ellipses and labels, one key each. Arrows and boxes snap to real elements and carry them like pins. `↩` sends an annotated screenshot, the vector data and the element refs through the destination sheet. `⌃⌥⇧D` opens a whiteboard. Drawings survive Esc, quitting and crashes. See [Drawing on the screen](docs/guide/canvas.md).
- **Notes.** `⌃⌥Q` writes a note instead of talking: point at an element, area or window, type a line, press `↩`. Change it in Settings → General → Notes. Through 0.2.10 the shortcut was `⌃⌥N` (`⌥⌘X` before 0.2.8); Scout moves it once, but keeps one you picked yourself and keeps the old one if another Scout shortcut already has `⌃⌥Q`.
- **Tasks.** Each task gets a title, transcript, the elements you pointed at, runtime errors from the page, a video clip (cut in about 30 ms, no re-encode) and pin screenshots.
- **Review.** After a session, a review window shows the whole recording on a filmstrip timeline. Trim, split, join or delete tasks, pick up speech that isn't in a task, edit titles and transcripts, and send tasks one by one or all at once. Earlier sessions reopen from the menu bar.
- **Manual tasks.** Switch "New task" to "On ⌃⌥B" in the menu bar, and only ⌃⌥B (or saying "new task") starts the next task. In automatic mode ⌃⌥B forces a cut. Either way the bar shows "New task".
- **Delivery.** Tasks go to the hive session already working in the app's repo (or a new one), with idempotent sends. Without hive, tasks go to the clipboard, one at a time or all at once.
- **Web SDK.** `@scout/vite` + `@scout/react` add component names and `file:line` source locations for pins, plus errors and failed requests.

Next up: first-contact approval for SDK clients, Next/Svelte adapters, and native iOS/Android SDKs. See the [roadmap](docs/roadmap.md).

## Build from source

See [Building from source](docs/guide/building-from-source.md) for requirements, signing and `script/build_and_run.sh`, and [Contributor checks](docs/contributing.md) for isolated test data and the pre-push evidence guard (`script/install-hooks.sh`).

## Developer checks

These checks run the staged `~/Applications/Scout.app`, which carries the release bundle id, so they pass `--allow-release-simulation`: without it a release-id Scout refuses every launch flag and quits, so a stray test build can never touch the release defaults or data. Test copies built with `PRODUCT_BUNDLE_IDENTIFIER=com.trmdy.scout.dev.<task>` need no opt-in; put that setting on every `xcodebuild` line, `test` included, because a test run without it rebuilds the host app with the release id in the same DerivedData.

Snapshots of every onboarding step (for visual checks, no screen-recording permission needed):

```bash
open -n ~/Applications/Scout.app --args --allow-release-simulation --reset-onboarding --snapshot-dir=/tmp/scout-shots
```

End-to-end checks without a human at the machine:

```bash
say -o /tmp/narration.aiff "The pay button is too small. [[slnc 2500]] Next thing, the footer overlaps."
open -n ~/Applications/Scout.app --args --allow-release-simulation --simulate-session=/tmp/narration.aiff --dry-run-delivery --simulate-pin --simulate-output=/tmp/scout-simulation
cat /tmp/scout-simulation/report.json

# manual mode with a ⌃⌥B at 11 s, plus scripted review edits and review screenshots (each ⌃⌥B adds a pill-break-<s>.png and an entry under "breaks" in report.json; with --simulate-result=walkthrough it records a break in the walkthrough)
open -g -n ~/Applications/Scout.app --args --allow-release-simulation --simulate-session=/tmp/narration.aiff --dry-run-delivery --segmentation=manual --simulate-break=11 --simulate-review --simulate-output=/tmp/scout-manual

# any run above at another interface size, without saving it; --simulate-ui-size=<size>@<seconds> switches size mid-session as the Settings picker does (and saves it), and records pill and stack frames in report.json
open -g -n ~/Applications/Scout.app --args --allow-release-simulation --ui-size=extraLarge --simulate-session=/tmp/narration.aiff --dry-run-delivery --simulate-ui-size=small@6 --simulate-output=/tmp/scout-size

# press Discard and confirm it at 6 s, then write discard.json: files left, deliveries, clipboard (--simulate-result=walkthrough records a walkthrough, as ⌃⌥S does)
# --simulate-discard-hotkey presses ⌃⌥X, Esc, then ⌃⌥X twice through the registered hotkeys; --simulate-discard-after-send sends the first task before pressing, which must refuse the discard
open -g -n ~/Applications/Scout.app --args --allow-release-simulation --simulate-session=/tmp/narration.aiff --dry-run-delivery --simulate-result=walkthrough --simulate-discard=6 --simulate-discard-hotkey --simulate-output=/tmp/scout-discard

# design review without a screen: renders every surface in light and dark at all four sizes, plus a recording-bar frame sequence and bar-frames.json (add --appearance=light|dark to force one appearance for the app itself)
open -g -n ~/Applications/Scout.app --args --allow-release-simulation --simulate-session=/tmp/narration.aiff --dry-run-delivery --simulate-review --simulate-output=/tmp/scout-gallery-sim --design-gallery=/tmp/scout-gallery

# the menu bar panel in fixed states (empty, busy, recording), light and dark, all four sizes
~/Applications/Scout.app/Contents/MacOS/Scout --allow-release-simulation --panel-gallery=/tmp/scout-panel

# read-only live destination search, picker images and search report; no hotkeys, delivery or clipboard changes
~/Applications/Scout.app/Contents/MacOS/Scout --allow-release-simulation --panel-gallery=/tmp/scout-picker --picker-query=checkout

# the review window from fixture sessions (1, 3 and 8 tasks, every delivery state, a 5-minute session, leftover speech only, no session), light and dark, all four sizes, at the default and the minimum window size, plus live-window frames after split, join, delete and undo
~/Applications/Scout.app/Contents/MacOS/Scout --allow-release-simulation --review-gallery=/tmp/scout-review

# capture UX: hotkey, follow, keep-both, ⌃⌥E/⌃⌥⇧E, pin, draw, finish, with timings (add --capture-ux-video for flow.mp4)
~/Applications/Scout.app/Contents/MacOS/Scout --allow-release-simulation --capture-ux-demo=$HOME/.cache/scout-capture-ux --capture-ux-audio=/tmp/narration.aiff --dry-run-delivery
```

A walkthrough from a fixture (audio, a test recording and timed pins, dwells and strokes, as JSON), through the same recorder and writer. `Fixtures/walkthrough/make_fixture.py <dir>` builds one with `say`, headless Chrome and ffmpeg:

```bash
open -g -n ~/Applications/Scout.app --args --allow-release-simulation --simulate-walkthrough=<dir>/session.json --simulate-output=/tmp/scout-walkthrough
cat /tmp/scout-walkthrough/walkthrough-report.json
```

Web SDK:

```bash
cd sdk/web && pnpm install && pnpm e2e
```

Breakpoint engine:

```bash
swift build
swift run scout-segment Fixtures/sessions/<fixture>.jsonl --explain
swift run scout-segment --check Fixtures/sessions
```

## Layout

| Path | What |
|---|---|
| `Sources/ScoutCore` | Domain model (Foundation only, Linux-ready) |
| `Sources/ScoutSegmenter` | Online breakpoint engine |
| `Sources/scout-segment` | Replay, explain and check CLI |
| `Fixtures/sessions` | Signal logs with expected cuts |
| `mac/` | Scout.app (`project.yml` → XcodeGen) |
| `sdk/web` | `@scout/web`, `@scout/react`, `@scout/vite`, fixture app and e2e check |
| `script/` | Build, run, icon rendering |
| `docs/` | Product and engineering docs |

## Docs

- [User guide](docs/guide/index.md): install, recording, sending, privacy, troubleshooting. `python3 site/build.py` renders it as HTML pages into `site/dist/docs/`.
- [Product](docs/product.md): what Scout is, principles, and how it differs from Syn, the tool it replaces
- [Experience](docs/experience.md): onboarding, scouting, pointing, the snippet stack
- [Design language](docs/design-language.md): mark, color, type, motion
- [Architecture](docs/architecture.md): pipeline, modules, storage, permissions
- [Breakpoints](docs/breakpoints.md): how Scout splits a session into tasks
- [Integrations](docs/integrations.md): hive socket, routing, project resolution, Apiary
- [SDK protocol](docs/sdk-protocol.md): the bridge SDKs talk to (draft)
- [Roadmap](docs/roadmap.md)
- [Glossary](CONTEXT.md)

## License

Scout is available under the [MIT license](LICENSE).
