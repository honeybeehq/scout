# Scout: architecture

## Layout

```
Package.swift            ScoutKit: platform-independent core (builds on macOS and Linux)
Sources/ScoutCore        Domain model: signals, targets, contexts, snippets, breakpoints
Sources/ScoutSegmenter   Online breakpoint engine (see breakpoints.md)
Sources/scout-segment    CLI: replay a signal log, explain every cut, check fixtures
Fixtures/sessions        Recorded or hand-written signal logs with expected cuts
mac/project.yml          XcodeGen spec for Scout.app (macOS 26, Swift 6, MainActor by default)
mac/Scout/               The macOS app
script/                  Build, run, icon rendering, verification helpers
docs/                    Product, experience, design, architecture, protocols
```

`ScoutCore` and `ScoutSegmenter` use only Foundation. The Linux app will reuse them unchanged. The macOS app adds capture, context, UI and delivery around them.

## The pipeline

```
 ┌──────────── capture (realtime, off the main actor) ──────────────┐
 │ VoiceStream    AVAudioEngine → SpeechAnalyzer                    │──┐
 │                (SpeechTranscriber + SpeechDetector)               │  │
 │ ScreenStream   SCStream → segmented fMP4 writer + frame taps      │──┤  Signals
 │ PointerStream  pointer @ 10 Hz, AX / SDK hit-test @ 4 Hz → Focus  │──┤  (ScoutCore.Signal)
 │ ContextStream  frontmost app, focused window, URL / route         │──┤
 │ Bridge         SDK connections: elements, routes, source locations│──┘
 └───────────────────────────────────────────────────────────────────┘
                                   │
                                   ▼
 Session (MainActor)       SessionClock → SessionTime (seconds since start)
                           signals.jsonl  ← every signal, append-only
                           Segmenter      → opened / updated / closed / discarded
                                   │ closed(snippet)
                                   ▼
 Assembler                 clip = media segments overlapping the range, trimmed
                           pin screenshots, project resolution, task markdown
                                   │
                                   ▼
 Delivery                  Router → HiveClient.send / spawn, or clipboard + folder
```

Rules:

1. **Everything is a signal on one clock.** Capture sources don't talk to each other. Each one turns its input into `Signal`s timestamped in `SessionTime`. The segmenter, the assembler and the UI read only signals. So a session can be replayed exactly (`scout-segment signals.jsonl --explain`), and every real session can become a fixture.
2. **High-frequency data stays in capture.** Audio buffers and video frames never reach the main actor. Capture classes are `nonisolated` and own their queues. Only low-rate results (utterances, focuses, context changes, about 1–10 per second) cross into the session.
3. **Tasks are ranges over one ledger.** `SessionLedger` (ScoutCore) keeps every utterance, focus, pin and context change of a session. A task is just a time range; `ledger.snippet(id:range:)` rebuilds its transcript, targets and context from the ledger (utterances and focuses by midpoint, pins by time, context at the time of speech). That is what lets the review split, join, trim and re-attach speech without losing anything, and it is how old sessions are reopened from `signals.jsonl` + `review.json`.
4. **Snippets close while the user is still talking.** The segmenter emits `closed` as soon as the next utterance arrives, a hard cue is heard, or the silence timeout passes. The assembler and delivery start right away.
5. **Media is segmented on disk from the start.** The screen writer produces 2-second fragmented-MP4 segments (`AVAssetWriter` with `.mpeg4AppleHLS` output). A clip is the init segment plus the media segments overlapping the snippet's range (with 1 s of padding), then trimmed with a passthrough export. Nothing is ever re-encoded, and cutting a clip takes tens of milliseconds, not a full render.

## macOS app modules (`mac/Scout`)

| Folder | Responsibility | Status |
|---|---|---|
| `App/` | `ScoutApp` scenes, `AppModel` root state, preferences, settings, snapshot and simulation modes | M0–M1 |
| `Design/` | Palette, type, motion, mark, aurora backdrop, shared components | M0 |
| `Onboarding/` | Seven-step onboarding and its persisted progress | M0 |
| `Permissions/` | Live permission states, requests, the System Settings guide, relaunch | M0 |
| `Voice/` | Microphone (or audio file) capture and live on-device transcription with word timings | M1 |
| `Integrations/` | hive socket client, Apiary detection and bridge client (`ApiaryBridge`), routing preference | M1, M7 |
| `Shortcuts/` | Carbon global hotkeys (need no permission) | M0 |
| `MenuBar/` | Menu bar icon and panel | M0 |
| `Session/` | Scouting session: clock, signal log, segmenter, voice commands, capture timeline, interaction timings | M1 |
| `Context/` | Frontmost app, window title, browser URL (AX `AXWebArea`/`AXURL`), pointer dwell, `TargetResolver` | M1 |
| `Delivery/` | Project resolution, task composition, the on-device `TaskSummariser` (titles and `TaskBrief`), `StorageProvider`, routing and sending (`Dispatcher`); the walkthrough target picker and delivery (`TargetPicker`, `WalkthroughDelivery`) | M1, M7 |
| `HUD/` | Scouting pill, capture frame and ink overlay, snippet stack, aim overlay and pin event tap (pins, strokes) | M1–M3 |
| `Review/` | Session review: `SessionReview` (re-cutting, undo, persistence), player, timeline, task list and detail | M1.5 |
| `Capture/` | ScreenCaptureKit segmented recorder (moves to the display under the captured area), region follower, clip cutting, `ClipRedactor` (opaque blocks and cut parts, HEVC render), visual change, frame snapshots | M2 |
| `Bridge/` | SDK bridge server (see sdk-protocol.md) | M4 |
| `Linear/` | Linear account and Keychain key, GraphQL client and fixture client, routing, `IssueComposer` (pure issue markdown), `LinearFiler` (serial filing queue with derived issue ids), `LinearStorage` (Linear file upload behind `StorageProvider`, images and video with progress) | Linear |

Concurrency: the app target builds with `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` and strict concurrency. UI and coordination code is on the main actor by default. Realtime code opts out explicitly with `nonisolated` types (`MicrophoneCapture`, `HiveClient`, the future capture writers).

## Storage

Every file Scout writes lives under one data root (`ScoutDataRoot`, ScoutCore). The release app (`com.trmdy.scout`) uses `~/Library/Application Support/Scout`. Any other bundle id, such as a test copy built as `com.trmdy.scout.dev.<task>`, uses `~/Library/Application Support/Scout-<bundle id>`, and binaries without a bundle use `Scout-unbundled`. `--data-root=<absolute path>` or `SCOUT_DATA_ROOT` overrides both. Sessions, walkthroughs and `bridge.json` all follow the root, and a non-release build's Linear key goes to the Keychain service `<bundle id>.linear`. Launch logs two lines: `[scout-data] defaults domain <bundle id> (release|test build)` and `[scout-data] root … pruning on|off`. A release-id Scout refuses every `--` launch flag and quits with exit 2 unless `--allow-release-simulation` is passed (the README's checks against the staged `~/Applications/Scout.app` pass it and log a warning), so a test build that was accidentally built with the release id cannot write the release defaults or data.

Delivery follows the same split. Builds other than the release app run in dry-run mode: task cards write `message.txt` instead of sending, walkthrough delivery records a dry-run outcome instead of calling Apiary or hive, `--live-delivery` opts back in, and `--dry-run-delivery` forces dry run in any build. Launch logs `[scout-data] delivery dry-run|live (<reason>)`.

Only the release bundle registers the `scout://` URL scheme. A build phase deletes `CFBundleURLTypes` from any other bundle before signing, so a test copy can't receive record links meant for the real app. Simulations pass the link with `--record-url=scout://record?target=proof:<id>` (together with `--await-record-url`).

Pruning runs only in the release app launched without `--` flags and without an override. It moves old items to the Trash instead of deleting them, logging each one as `[scout-prune] trashed <path> age <days> size <bytes>`. Stale walkthrough `.partial` folders follow the same rule.

```
~/Library/Application Support/Scout/
  Sessions/<yyyy-mm-dd>/<session-id>/
    session.json               start time, displays, app version, settings snapshot
    signals.jsonl              every Signal, append-only; replayable with scout-segment
    capture.jsonl              scope changes and strokes (CaptureTimeline), append-only
    timings.jsonl              interaction timings: input → handled, committed, on screen
    audio.wav                  the microphone, 16 kHz mono 16-bit PCM, sample 0 = session start, gaps filled with silence
    transcript.json            the final transcript from the whole-recording second pass (FinalTranscript); replaces the live utterances
    session.mp4                the whole recording, joined from the segments on stop (passthrough)
    debug/                     only with Settings → General → Keep debug data (see Debug data below)
    review.json                task ranges, titles, edits and delivery state; reopens the session later
    media/init.mp4             fMP4 init segment (while recording)
    media/seg-00001.m4s …      2 s media segments (deleted once session.mp4 exists)
    snippets/<snippet-id>/
      snippet.json             Snippet (ScoutCore) + delivery state
      task.md                  the text sent to the agent
      clip.mp4                 trimmed clip
      pin-<n>.png              screenshot at each pin, element outlined
  corrections.jsonl            user merges and splits, for tuning the segmenter
  walkthroughs/<wt_ULID>/      one walkthrough.v1 bundle per hotkey recording (written as <id>.partial/, renamed when complete)
    walkthrough.json           transcript with word timings, frames, pointers, drawings, events (scope, app switch, ⌃⌥B break), asks, clip
    walkthrough.md             the text an agent receives
    frames/<ms>.png            key frames at start, pins, strokes, scope changes, each ask, scene changes spread over the recording, end (≤ 1600 px)
    frames/thumbs/<ms>.jpg     ≤ 320 px previews
    clip.mp4                   the session's segments joined without re-encoding
  Notes/<note_id>/             a written note that hasn't been delivered yet
    draft.json                 text, captures, app and page, proof and Project, saved on every keystroke
    c<id>.png, c<id>-window.png  each capture with its mark outlined, and the whole window behind it
```

A written note (Notes/) is turned into an ordinary walkthrough bundle when it is sent: `NoteBundle` copies each capture into `frames/fN.png` (the window image as `fNw.png`), element captures and Apiary hits become pointers, the text becomes one segment and one ask, and `transcript.engine` is `typed`. `walkthrough.md` is then rendered by `NoteText` (ScoutCore): the note, where it was written, `proof:` and `project:` when known, and the captures. From there it takes the same picker, undo window, delivery and not-delivered path as a spoken walkthrough. The draft folder is removed once delivery succeeds or fails into the not-delivered list.

A recording started with the hotkey or Start scouting ends as a walkthrough. `WalkthroughRecorder` (Session/) feeds every signal to `WalkthroughBuilder` (ScoutCore) while the session runs and writes pin, stroke and scope frames into the `.partial` folder as they happen. Dwells and visual changes only become candidates. Finishing adds one frame per ask, then fills the budget (3 frames a minute, 40 to 180) with the candidates farthest from any frame so far, then the end frame. These frames are cut from the recorded segments in four lanes. Then come the clip, the JSON and the text. Asks are capped at 2 a minute (12 to 120), keeping the strongest ask in each slice of the recording first, so they cover all of it; each ask names its frame. Strokes and scope changes enter through `WalkthroughRecorder.add(_:)`; until the capture overlay calls it, a bundle has one `screen` scope and no drawings. Leftover `.partial` folders older than a day are removed at launch. Scout writes the clipboard only when the user asks (*Clipboard only*, *Copy*); then the bundle path goes on it as `com.trmd.scout.walkthrough` and as a file URL to `walkthrough.json`, and the plain text is the envelope's markdown. A send, a failed send or a basket batch never touches it. "Record as tasks" in the menu bar starts a session that ends in tasks and review, as before.

Transcription runs twice. The live `SpeechTranscriber` pass drives the recording bar and the segmenter while you talk, and every buffer it hears is also written to `audio.wav` on the session clock (the header is rewritten every 2 s, and launch repairs it after a crash). When the session stops, a `TranscriptionEngine` (Voice/TranscriptionEngine.swift; Apple's `SpeechTranscriber` or the selected, installed WhisperKit large-v3-turbo model, both on device) transcribes the whole recording. Its words are split at every ⌃⌥B cut and in the middle of each gap between tasks, words inside spoken commands are dropped, and the result replaces the live utterances in the ledger, the walkthrough and every task that isn't sent yet. Task ranges and pins stay as they were cut live; only the speech inside them changes. If the pass fails, times out (30 s plus the recording's length) or hears nothing, the live transcript stays. A walkthrough's `transcript.engine` names the engine that produced it.

Retention (release app only, see above): when a session ends, its segments are joined into `session.mp4` (passthrough). Once `review.json` records that video and `session.mp4` plays for the recorded duration, `media/` is deleted two minutes after the video was written, so a send already reading segments can finish; launch runs the same check for every session, so quitting inside those two minutes no longer leaves `media/` behind. A walkthrough's `media/` is deleted as soon as finishing ends, since nothing reads it afterwards. A session keeps one copy of its video. `session.mp4` and `audio.wav` are pruned after 7 days and whole sessions after 14; `review.json` and the snippet folders of sent tasks go with the session. A session's `debug/` folder is trashed 7 days after it was last written.

Debug data: with Settings → General → Keep debug data on (off by default in the release app, on in every other bundle), each run, tasks or walkthrough, keeps `debug/` in its session folder. Every time in it is seconds on the session clock that `audio.wav` uses, except `events.jsonl`, which keeps the walkthrough's milliseconds.

```
debug/
  run.json           run id and kind, app, input, audio format, live and second-pass engine, module, preset, locale and contextual strings, walkthrough id and bundle
  audio.wav          a hard link to the session's audio.wav (a copy only if linking fails)
  live.jsonl         every live result as it arrived: t, final, text, start, end, words; volatile and final
  second-pass.json   the whole-recording pass: engines tried, failures, engines skipped (e.g. Whisper selected but not installed), locale, contextual strings, start, finish, outcome and its raw segments with word timings
  events.jsonl       a hard link to transcript-events.jsonl: stalls, restarts, dropped words, errors
  scout.log          Scout's own [scout-…] log lines during the run, teed from stderr: session time, wall time, message
  timings.json       phase times (transcriber ready, first volatile and final, stop, second pass, end), interaction timings, walkthrough finish timings
```

"Reveal debug data" in the menu bar panel, the review window's Sessions menu and the walkthrough picker opens the folder in Finder. With the toggle off nothing extra is written.

## Permissions model

| Permission | Why | Check | Request |
|---|---|---|---|
| Screen Recording | Clips, pin screenshots, window titles | `CGPreflightScreenCaptureAccess` | `CGRequestScreenCaptureAccess` once, then the Settings pane. Needs a relaunch |
| Microphone | Voice | `AVCaptureDevice.authorizationStatus(.audio)` | `AVCaptureDevice.requestAccess` (not `AVAudioApplication`, which never returns in menu bar apps) |
| Accessibility | Element under the pointer, focused window, `⌥`-aim key filtering | `AXIsProcessTrusted` | `AXIsProcessTrustedWithOptions(prompt)` once, then the Settings pane |
| Automation (optional, per browser) | Read the active tab URL when no SDK is present | `AEDeterminePermissionToAutomateTarget` | Same call with `askUserIfNeeded` |

Speech recognition permission is not needed: `SpeechAnalyzer` runs on the device without it (verified on macOS 26.6). Global shortcuts use Carbon `RegisterEventHotKey` and need no permission. Input Monitoring is never requested.

Signing matters for TCC. Development builds are signed with the Apple Development identity of team `4QK8JBAU4V` and staged at `~/Applications/Scout.app` (`script/build_and_run.sh`), so grants survive rebuilds. `ENABLE_DEBUG_DYLIB=NO` avoids hardened-runtime library validation failures.

## Verification

- `swift build && swift run scout-segment --check Fixtures/sessions` checks the breakpoint engine against its fixtures.
- `script/build_and_run.sh` builds, signs, stages and launches the app. Flags: `--build-only`, and app arguments such as `--reset-onboarding` and `--onboarding-step=<name>`.
- `open -n ~/Applications/Scout.app --args --allow-release-simulation --reset-onboarding --snapshot-dir=<dir>` walks every onboarding step and writes a PNG of each, then quits. Add `--settings-pane=general|voice|agents|linear|sdks` to capture a Settings pane instead, and `--settings-scroll=recognition` to scroll the Voice pane to its Recognition section first. Pass values with `=`: a separate path argument is treated as a document to open, and SwiftUI then skips the default window.
- `Scout.app/Contents/MacOS/Scout --data-root=<dir> --simulate-engine-flow=accept|decline|settings|offer [--simulate-engine=parakeet|whisper]` drives the transcriber choice through the same actions as its buttons, pausing a few seconds between steps so a screen recording can follow, then quits. The engine defaults to Parakeet. Add `--onboarding-step=transcriber` for `accept` and `decline`. `accept`: Download Parakeet (~465 MB), Continue, Back, then waits for the model to be ready. `offer`: logs the Parakeet offer at launch, after a finished session, after *Set up*, and after the next session (run it with `onboarding.complete` set and no `voice.engine` to see the Apple-user migration). `decline`: Use Apple, then logs whether a `Models` folder exists. `settings`: Download, Cancel, Resume, Cancel, overwrite the first bytes of the largest partial file, Resume until the SHA-256 check rejects it, Try again, Remove. It downloads the pinned model for real; every step is logged as `[scout-engine-flow]` on stderr.
- `open -n ~/Applications/Scout.app --args --allow-release-simulation --simulate-session=<audio file> --dry-run-delivery --simulate-output=<dir>` runs a real scouting session with the audio file in place of the microphone (context, pointer and aim still run live), snapshots the pill and stack, and writes `report.json` with every task, its cut reasons and its destination. `--dry-run-delivery` writes `message.txt` into each snippet folder instead of sending. Make narration with pauses using `say -o narration.aiff "First note. [[slnc 2500]] Next thing, …"`.
- `Scout.app/Contents/MacOS/Scout --review-gallery=<dir> --review-gallery-only=linear --linear-fixture=Fixtures/linear` renders the Linear review states (ready with a summary, filed, deleted in Linear, no Apple Intelligence) and the issue preview in light and dark.
- `SCOUT_LINEAR_TEST_TEAM=<team id> Scout.app/Contents/MacOS/Scout --linear-demo=<session dir> --linear-fixture=Fixtures/linear --linear-fixture-state=<dir> --linear-demo-send=none|first|all|file-new --linear-demo-video=<mp4>` seeds a three-task session (if `review.json` is missing), opens it in the review window, files through `LinearFiler` against a stateful fixture workspace in `<dir>` (`issues/`, `uploads/`, `requests.log`), and writes a screenshot and a JSON log per step. `SCOUT_LINEAR_FIXTURE_CREATE_DELAY=<s>` holds the `issueCreate` reply (to kill Scout mid-send) and `SCOUT_LINEAR_FIXTURE_REFUSE_IDS=1` refuses client-chosen ids. `--dry-run-delivery` writes `issue.md` instead of filing. Linear demo and live runs use a Debug build with `PRODUCT_BUNDLE_IDENTIFIER=com.trmdy.scout.dev.linear`, so its data root, Keychain item (`com.trmdy.scout.dev.linear.linear`), preferences and demo defaults suite (`<bundle id>.linear-demo`) never touch the installed app's; a live demo refuses to run under `com.trmdy.scout`, and the demo doesn't register the shortcut or start the bridge. A non-release build delivers as a dry run unless it gets `--live-delivery`; both scripts pass it, and a demo that would silently dry-run a send stops with an error instead. `script/linear-live-check/fixture.sh` runs the whole fixture demo above (kill mid-send, deleted review.json, remote delete, refused ids, dry run). For a real test team: `script/linear-live-check/resolve.py <secret name> <urlKey> <team key>` (key on stdin, read-only) picks the key and team id, then `SCOUT_APP=<Scout binary built as com.trmdy.scout.dev.linear> SCOUT_DEMO_VIDEO=<mp4> script/linear-live-check/run.sh <team id>` (key on stdin or in `SCOUT_LINEAR_KEY`) runs the API checks and the same filing flow, titles every issue `[scout-test] …`, archives every issue it created when it ends, lists them in `created-issues.txt`, and fails if key material appears in its output folder. `inspect_issue.py <team id> <team key> <number>` reads one issue (key on stdin) and, with `--archive-if-scout-test`, archives it only if it is a `[scout-test]` issue in that team. `--linear-demo-include-video`, `--linear-demo-redact` (the demo redaction) and `--linear-demo-sheet=edit|preview` exercise the video path and write the redaction sheet, before/after frames and a recording of the preview; `--linear-demo-make-video=<mp4>` writes a synthetic screen recording with fake secrets, and `--linear-demo-measure=<mp4,…>` measures passthrough and redacted clip sizes. `SCOUT_LINEAR_FIXTURE_UPLOAD_SECONDS` slows video uploads and `SCOUT_LINEAR_FIXTURE_MAX_VIDEO` refuses larger videos. `script/linear-live-check/fixture-video.sh` runs the video fixture demo (switch off, on, redacted with the sheet, resend, crash before the clip card, crash mid-create then video off, too large, dry run). In `run.sh`, steps 9–14 probe Linear's video size limit and the attachment shape (`SCOUT_LIVE_CLIP=<mp4>` for the clip upload), and the video flow files `live-video-off`, `live-video-redacted` and `live-video-resend` with the synthetic demo screen (`SCOUT_T4_VIDEO`, made on the fly when unset), reads them back with `live.py video-verify`, and archives them with the rest.
- `script/aim/drill.sh <Scout.app> <out dir> [dark,light]` drives real input on a test Mac: ⌥-clicks in Safari, Chrome, Finder, TextEdit and a full-screen Safari at several speeds, with ⌥ held before and during the recording's start, a Scout panel key, after ⌃⌥ shortcuts, with a forced event-tap timeout, a focused password field, mouse events without modifier flags, on the whiteboard and outside a recording. A second event tap at the tail counts clicks that reached apps. It writes `aim-drill.json` per appearance with every attempt, the hit rate and the misses. Run it only on a machine where real input is allowed.
- `Scout.app/Contents/MacOS/Scout --capture-ux-demo=<dir> --capture-ux-audio=<audio file> --dry-run-delivery` opens two throwaway test windows and drives the capture flow through the same handlers the hotkey and event tap use: start, follow between panes and windows, the keep-both suggestion, ⌃⌥E three times, ⌃⌥⇧E, a pin, a stroke, a second pin and finish. It writes `report.json` with every interaction timing, the capture timeline and the pins, then quits. Add `--capture-ux-video` to also write `flow.mp4`, composed from Scout's own windows (no Screen Recording needed). Timings from a video run are slower, because frames are captured while it runs.

## Whole-session task optimisation

`ScoutCore.OptimiseDocument` decodes `optimise.v1.json`; `OptimiseProposal` validates seven edit kinds (`merge`, `split`, `retitle`, `attach`, `detach`, `flag`, `drop`). Proposal times are integer milliseconds; ledger and review times remain seconds. IDs reference the task IDs in `review.json`. Merges require adjacent unlocked tasks. Splits leave at least 600 ms on either side and fall between utterances. Explicit command and task-phrase boundaries survive ledger replay; crossing one requires `crossesMarkedCut: true` plus `why`. A crossing merge exposes its cut timestamp through `at` for the review UI.

`SessionReview.optimise` lazily owns an observable `OptimiseReview`. Nothing starts during recording, on reopen, or on load. The UI calls `start()`, observes `state`, `startedAt`, `phase` and `error`, and reads `proposals(for:)`, `status(for:)` and `validationMessage(for:)`. It calls `accept(_:)`, `reject(_:)`, `acceptAll()` or `cancel()`. `loadProposals(from:)` provides the same path for fixture replay. Status is pending, accepted, rejected or stale; current ranges, titles, evidence selections, task existence and delivery locks are checked again before acceptance. Applying one proposal refreshes the baseline for its affected tasks so compatible proposals on the same task can follow; manual changes still make proposals stale. Accept all skips marked-cut exceptions, which require individual acceptance.

Accept and Accept all use a grouped SessionReview snapshot: each click makes one undo step, including a multi-task merge. Undo restores accepted proposals to pending. Title, flag, frame and pointer selections persist in `review.json`; outgoing tasks include the selected stills and `optimise-evidence.json`. Accepted proposals append only after a successful apply; rejected and undone proposals are logged too. The session's `corrections.jsonl` carries the outcome, full proposal and before-task records for M5 fixtures. Accepted flag questions appear as `Open question: …` in the outgoing task text.

`SessionReview.openWalkthrough(directory:dispatcher:)` opens a `walkthrough.v1` bundle as a review with asks as tasks over its transcript ledger. Accepting writes `asks.agent.json`, a second `Walkthrough.Asks` set with `engine: "agent"`, references to segments, frames, pointers and drawings, and optional clarification questions. `walkthrough.json` and its AskExtractor asks stay unchanged. `review.json` in the bundle preserves accepted range and title edits for reopening.

The native replay mode copies a recorded session or walkthrough before applying fixtures:

```
Scout --optimise-replay=/tmp/optimise-proof --optimise-session=/path/to/session --optimise-fixture=/path/to/optimise.v1.json
```

Omit `--optimise-session` for a synthetic 31-task segmenter replay, or pass `--optimise-signals=/path/to/signals.jsonl` to replay a repository signal fixture. The report records before/after tasks, rejected validation, persistence, one-step undo and restoration of pending proposals. This mode starts no capture, bridge, global shortcuts or hive agent. Run it from a separate build on a mini; it does not stage or quit the installed Scout app. Scout is native, so no browser preview is available.

For the socket-level replay, run `python3 script/optimise/replay.py /path/to/separate/Scout.app/Contents/MacOS/Scout /tmp/optimise-socket-proof`. It starts a local mock hive socket, verifies the fixed Claude spawn prompt carries the full transcript and attached-file ledger reference with no video attachment, applies the output through the real review engine, and exercises spawn failure, cancellation and the full 180-second watchdog. No real agent or model service is contacted.

Optimise waits for task preparation (`isPreparing`) and finishing (`isFinishing`). AppModel creates the review after session.end() has awaited the whole-recording second pass; reopened sessions use transcript.json through SessionLibrary. The live utterance splitter, second pass and optimiser share SessionLedger.markedCuts as their single cut list. The replay writes a distinct final-pass transcript before reopening, verifies that ledger replacement preserves cuts, and checks that preparation blocks Optimise.

Optimise receives results without granting the agent Write permission. Scout stages only its ledger, transcript, review JSON and selected still thumbnails in a private `<ScoutDataRoot>/OptimiseRuns/<uuid>/` directory and spawns Claude there, even when the recording lives under Desktop or another protected directory. Walkthrough context is copied without its clip or uncopied frame references. The agent returns JSON in its final message; Scout uses hive `view` to find that spawned bee's local session log, reads its final assistant reply, applies the same `OptimiseDocument.decode` as file import and writes the validated result atomically. It never persists or logs the rest of the hive transcript or `bee.env`. Hive's `last` CLI uses this same local log route; the socket protocol exposes transcript object references rather than a direct final-message verb.

Cancellation observes the daemon's mailbox and queued commands before reporting cleanup complete. A generation-scoped stop can be followed by the original prompt's `send_wake`, so cleanup polls runtime generation and pending commands, sends at most one stop for the observed generation, and sends another only after a newer generation or a transition out of stopped. A stopped runtime with no pending commands confirms shutdown even when mailbox history still reports undelivered entries. It also handles cancellation before the spawn receipt arrives. `waitForCleanup()` lets the replay retain its process until that confirmation. Failure to confirm is logged with one terminal status snapshot and surfaced as an error. Cleanup failures have a separate cleanupError field, preserved through accepts/rejects and included in replay reports, so a valid result cannot hide a failed cleanup. Boot failures are detected from runtime/command/flag state with a selected diagnostic from the bee's audit rows, without waiting for the three-minute watchdog. Failure of a stop RPC after valid output does not discard the result. Workspaces are removed after confirmed shutdown; an unconfirmed shutdown keeps its inputs for recovery. Launch sweeps UUID workspaces older than a day, leaving recent folders intact. Protected Desktop/Documents/Downloads/cloud data-root overrides are rejected before spawning. Active status polling and cleanup retries sleep 500 ms between iterations; unknown hive flags are logged without failing the run. Invalid final replies show a bounded 200-character excerpt instead of a decoder error.

`python3 script/optimise/b3-replay.py /path/to/Scout.app/Contents/MacOS/Scout /tmp/scout-b3-proof` checks final-message delivery with no agent-written file, both cancellation race orderings, EPERM and crashed-boot diagnostics, invalid JSON and a failed stop after valid output. It uses only a local mock hive and no key/mouse synthesis or model service.
