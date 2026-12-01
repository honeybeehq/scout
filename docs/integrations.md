# Scout: integrations

Scout delivers recordings and tasks to coding agents. You can use the clipboard with any agent or chat; no other app is required.

## Clipboard

Without hive, Scout copies `task.md` to the clipboard as text, adds the snippet folder as a file URL, and keeps the folder on disk. Sending several tasks at once (*Copy all* in the review) puts them on the pasteboard together, separated by `---`, with one folder URL per task.

A walkthrough recording leaves its bundle path on the clipboard so you can paste it into a compatible app. The plain text is the envelope's markdown (see [the envelope](apiary-bridge.md#envelope)), which names the bundle's files. It is a polish drop unless the transcript says “fix now”. Task delivery (send, spawn, *Copy all*) wraps each task the same way. The recording stays on disk.

## Linear

Linear is a destination like a hive session. The personal API key lives only in the Keychain (see experience.md, Settings → Linear). Filing happens only from the review window.

- **Issue content.** `IssueComposer` turns a task into a title and markdown: the summary (when there is one), the verbatim transcript (capped at 6,000 characters), pin images, and context (app and window, URL without its query string, repo name and branch, targets with repo-relative `file:line`, runtime errors). The home folder never leaves the Mac as a path; it is written as `~`. The footer carries the task's key, `scout:<session>:<task>`.
- **Summary.** `TaskSummariser` runs on this Mac only (`OnDeviceSummariser`, FoundationModels guided generation). Without Apple Intelligence `TemplateSummariser` returns no summary fields and the issue leads with the transcript. The result is a `TaskBrief` (ScoutCore) stored in `review.json`, so it is generated once and shared with any other consumer.
- **Labels and priority.** The brief's kind maps to an existing team label by name (Bug; Improvement or Polish; Feature; Question); urgency maps to Linear's priority. Both are editable, and Scout never creates labels.
- **Images.** Pin images are stored through `StorageProvider`; `LinearStorage` asks `fileUpload` for a signed URL, PUTs the bytes without the Linear key, and uses the returned `uploads.linear.app` asset URL. Uploads already done for a task are skipped by content hash on retry.
- **Video.** The clip uploads only when the task's *Include video* switch is on (its starting value is Settings → Linear → Include video, off by default). `LinearFiler` is the gate: a video `LocalAsset` can only be made from a `RenderedMedia` and only when `includeVideo` is true, and `RenderedMedia` can only be made by `ClipRedactor`. With no edits the passthrough cut (`clip.mp4`) uploads as it is; with a `ClipRedaction` (ScoutCore: cut time ranges and opaque rectangles, each for the whole clip or a time range, stored in `review.json`) `ClipRedactor` re-encodes with `AVAssetExportPresetHEVC1920x1080` to `clip-redacted-<key>.mp4`, and only that file can upload. Pin images get the same blocks, and pins inside a cut part are left out. After the issue exists, the clip is added as an `attachmentCreate` card ("Scout clip · 0:09") with an id derived from the task key and the clip's hash, so a retry never adds a second card. The user's current choice always wins over what an earlier attempt left behind. When filing adopts an issue that already exists (after a crash, or after `review.json` was lost), Scout reads its description and its "Recorded with Scout" cards. If video is now off, or the clip changed after new edits, Scout deletes the stale cards. It then rewrites only the issue's `### Clip` section to *Video not included* or the new clip, and the task notes "A clip was uploaded earlier and is no longer linked." Linear has no API to delete uploaded file bytes, so an unlinked clip stays in the workspace's private storage. It can only be reached through its old URL. A size refusal reads "The video is too big for Linear." and offers *File without video*. `CredentialDetectors.installed` is the hook for on-screen secret detection; it is empty, and nothing shows in the UI while it is.
- **Idempotency.** The issue id is derived: a UUID v4 from SHA-256 of the workspace id and the task key. Before creating, `LinearFiler` reads `issue(id:)`; an existing issue is adopted, a trashed or archived one marks the task *deleted in Linear*, and only *File as new issue* (which bumps the key's generation) makes a second issue. A failed create is followed by the same read, so a lost reply converges on the same issue. If a workspace refuses client-chosen ids, Scout remembers that and falls back to searching for the footer key before creating. A pending receipt is saved to `review.json` before the create call.
- **Parent and sub-issues.** With *Parent issue with sub-issues* (`ReviewRecord.linearStructure`, default from `LinearPreferences.structure(for:)`), the parent is filed through the same `LinearFiler` path under the key `scout:<session>:parent`, so its id is derived and a resend adopts it. Children carry `parentId`; tasks in another team are filed without one. The parent's body is a one-line summary (`TaskSummariser.sessionLine`, on-device; else a counted line), the numbered sub-task titles, the session context and the footer key, with no video. After a send the description is rewritten once with `issueUpdate` to list the children's identifiers, skipped when it is unchanged; a failure there is cosmetic and not retried.
- **Duplicate check and add to existing.** `LinearSection` searches the task's team with `searchIssues(term:filter:)` (`issueSearch` is deprecated) (team id, state type not completed or canceled), with two queries in parallel, merged and deduplicated: the title with bracketed tags removed, and its distinctive words (bracketed tags such as `[bug]`, stopwords and words under 3 letters dropped) plus the first target's component or label, when the section appears and again 800 ms after a title change. Search is a suggestion: no candidate means no suggestion. The recording's own filings are left out: issue ids in this review's receipts, the ids derived for its tasks and its parent, and any issue whose footer key belongs to this session. Candidate titles are untrusted: they are cleaned to one line of at most 120 characters and drawn with `Text(verbatim:)`, never as markdown or a link, and never reach the summariser or the composer. *Add to it* stores the choice in `LinearTaskOptions.addTo`. Filing then reads the chosen issue (it must still be open and in the task's team), and `commentCreate` posts the task body with an id derived from `key + ":comment:" + issue id`. The comment leaves out context lines the issue already shows and ends with `Added from Scout · <key>`. If the video switch is on, the clip uploads and is attached to that issue under the same consent and redaction gates. A resend finds the comment by its id (or, where client ids are refused, by the footer key) and adds nothing. The receipt keeps `comment`, and the task reads *Added to TES-12*.
- **Queue and limits.** Filing is serial. Offline errors retry after 2, 8 and 30 s; `RATELIMITED` waits until the reset time and shows when filing continues.
- **Start an agent on new issues.** Optional, and only with hive present (`Integrations.hasHive`). Settings → Linear → *Start an agent on new issues* (off by default) is the starting value of each task's *Agent* switch, which shows only when the task's repo is resolved (an agent needs a working directory) and the task isn't being added to an existing issue. `LinearFiler` runs it as a post-create hook: after it creates or adopts an issue and no agent was started for it yet (`LinearReceipt.agentStarted`), it calls `HiveClient.spawn` with the idempotency key `scout-linear:<issue uuid>`, so a resend after a lost `review.json` reaches the same session. The prompt is Scout's own hive task message (the clip path only when *Include video* is on, plus the pin images) followed by `Linear issue: TES-5 <url>`; text Linear returns is never part of it. The task reads *Filed as TES-5 · agent started* with *Open session*; a failed spawn reads *agent didn't start* and offers *Start agent*. `--dry-run-delivery` writes `agent.md` next to `issue.md`.
- **Untrusted replies.** Every reply is decoded into narrow types; issue URLs must be `https://linear.app/…`, asset URLs `https://uploads.linear.app/…`. Remote text is shown as plain text and never fed to the summariser. Debug builds refuse mutations outside `SCOUT_LINEAR_TEST_TEAM`.

### Storage providers

Linear file storage is the only implemented provider. `linear.storage` selects it per filing and defaults to `linear`; there is no provider picker while it is the only option. The provider reports a conservative maximum of 1 GiB (1,073,741,824 bytes): live probes accepted that size, while 2 GiB failed GraphQL's signed 32-bit `Int`. Scout checks the entire asset batch before the first upload and maps oversized video to **File without video**. The provider also checks direct calls before requesting an upload URL.

Each completed upload is saved immediately in the task's receipt. Receipt lookup uses the SHA-256 content hash and provider, so retrying after a network failure uploads only missing assets. The existing receipt array remains readable; its hash index is derived when needed. `StoredAsset.expiresAt` carries link expiry (`nil` for Linear's permanent workspace-private asset links); expired receipts are not reused.

### S3-compatible storage — designed, build later

S3 is deferred and has no implementation or Settings UI. A future `S3Storage` would take endpoint, region, bucket, key prefix and `publicBaseURL`. Access key and secret would live only in the Keychain under `com.trmdy.scout.s3`.

The design uses one streaming HTTPS PUT, AWS Signature V4 with CryptoKit HMAC-SHA256 and `UNSIGNED-PAYLOAD`, and path-style addressing for R2, B2, MinIO and Garage. Object keys would be `<prefix>/<session-id>/<snippet-id>/<content-hash>.<extension>`, making repeated uploads converge by content. No extra package is planned.

The lasting link requires a public-read bucket or CDN/custom domain through `publicBaseURL`. Presigned GET links expire within seven days and would leave broken issue links. Public but unguessable object URLs offer weaker privacy than Linear's workspace-private assets; future Settings must explain this before enabling uploads. A connection check would PUT and HEAD a 1 KB object against the user's endpoint. The original estimate was about 250 lines and one focused day, but endpoint verification and a product need are prerequisites. Tormod's decision is to keep this designed and build it later.

## Optional hive and Apiary integration

hive manages coding-agent sessions. Apiary is a desktop workspace for those sessions. Apiary panes are hive sessions (tagged `apiary:workspace=<id>`), so one hive client reaches both. The following sections describe their developer protocols. A Champion is Apiary’s named agent for a workspace.

### hive

Scout talks to the hive daemon directly over its socket, not through the CLI. The CLI is not on a GUI app's `PATH` (it lives in a mise shim), and each run costs a Node start-up.

**Socket.** `$HIVE_V2_SOCKET_PATH`, else `$HIVE_V2_DATA_DIR/hived.sock`, else `~/.hive/v2/hived.sock`. JSON, one object per line. No auth; only the same user can open the socket.

**Handshake.** The server speaks first: `{"protocol":"v2/2","capabilities":[…],"identity":{…}}`. The client answers `{"protocol":"v2/2"}`.

**Requests.** `{"id":<n>,"verb":"<verb>","params":{…}}` → `{"id":<n>,"ok":true,"result":…}` or `{"id":<n>,"ok":false,"error":{"code","message"}}`.

| Need | Verb | Params | Result |
|---|---|---|---|
| Active sessions | `list` | `{lifecycle:"active"}` (always pass it: unfiltered returns every archived bee, many MB) | `{views:[{bee, runtime, view, …}]}` |
| Send a task | `send` | `{beeId, body, urgency:"next", idempotencyKey}` | `{messageId (number), commandId, unarchived, deduped?}` |
| New session | `spawn` | `{name, agent, cwd, title, prompt, tags?, idempotencyKey}` | `{beeId, handle, …}` |
| Live updates | `watch` | – | `delta` / `gap` pushes |

Useful fields on `bee`: `id`, `name`, `handle`, `agent`, `cwd`, `title`, `tags`, `lastOutputAt` (ms), `lifecycle`. Useful fields on `view`: `working`, `waitingForYou`, `runtimeState`. **`bee.env` contains secrets such as `APIARY_AGENT_TOKEN`; Scout must never log, store or display it.**

Implementation: `mac/Scout/Integrations/HiveClient.swift`, a `nonisolated` `Network.framework` Unix-socket client. Measured: `list {lifecycle:"active"}` takes about 60 ms on a store with 2,000+ bees. Verified: a `send` from `HiveClient` arrived in a live session, and repeating it with the same idempotency key returned the same `messageId` with `deduped: true` and no second message.

**Attachments.** hive messages are text. Files are referenced by absolute path, one per line, using Apiary's convention so they render in Apiary too:

```
[Attached video: /abs/clip.mp4]
[Attached image: /abs/pin-1.png]
[Attached file: /abs/snippet.json]
```

**Idempotency.** Every delivery uses `idempotencyKey = "scout:<session-id>:<snippet-id>"`, so retries after a crash or timeout never deliver twice.

### Routing

`DeliveryRoute` (chosen in onboarding, changeable in Settings):

1. **Match project** (default). Resolve the snippet's project root (see below). Among active sessions whose `cwd` is inside that root, pick one that is `waitingForYou` first, then one that is `working`, then any other; within each group the latest `lastOutputAt` wins. Waiting sessions come first so a task doesn't interrupt a turn in progress; `urgency: "next"` queues it anyway. With no match, `spawn` a session in the project root with the default agent, titled after the snippet.
2. **New session.** Always `spawn`.
3. **Ask me.** The card's destination chip opens a picker; nothing is sent until the user chooses.

When a `send` or `spawn` fails (hive stopped, the session is gone, a timeout), Scout copies the task to the pasteboard the same way and marks it "Not sent, copied instead" with hive's reason. The task stays unsent, so Retry or Send still delivers it later.

A chosen destination is kept with the task in `review.json`, together with the resolved project and the runtime notes from the page, so a held task reopens with the same destination and the same outgoing message. A destination Scout picked itself is picked again if that session is no longer active; one you picked always stays.

### Project resolution

To send to the right repo, Scout maps what is on screen to a source tree. It tries these in order and stops at the first answer:

1. **SDK hello.** SDKs report `project.root` (dev servers know their cwd) and the git branch.
2. **nectar.** A page whose origin matches an env's `urls.local`, `urls.mesh` or `urls.public` resolves to that env's source repo (or its borrowed worktree) and branch. `nectar ls --json` lists only name, status and `mesh_url`, and the CLI isn't on a GUI app's `PATH`, so Scout reads the env records `ls` reads: `$NECTAR_HOME/envs/*.json`, default `~/.nectar/envs`. Stopped and expired envs are skipped.
3. **Dev server port.** For `localhost:<port>` URLs: listening pid (`lsof -iTCP:<port> -sTCP:LISTEN`) → process cwd (`proc_pidinfo PROC_PIDVNODEPATHINFO`) → the nearest folder with `.git`. For portless names (`*.localhost`), the host goes through portless's route table (`routes.json` in `$PORTLESS_STATE_DIR`, `~/.portless` or `/tmp/portless`; exact name first, then the most specific parent) to the app's port, then the same chain. If nothing listens on that port, the route's own pid gives the cwd.

The resolved `ProjectReference` is stored on the task and shown in the review, so a wrong guess is visible before sending.

Not implemented yet: native apps (iOS Simulator and macOS debug builds through DerivedData), an optional local project index (names and repo paths, matched against window titles and URL hosts) and user overrides in Settings. Tasks from those sources have no project until the SDK reports one; with "Match project" they wait for a destination.

### Apiary

**Detect.** `~/.hive/gateways/apiary.json` exists and its `pid` is alive → running. Otherwise the bundle id `com.trmd.apiary` resolves → installed.

**Today.** Delivery to Apiary panes works through hive (above). Apiary's attachment convention makes clips and images show up in the conversation.

**Bridge client (walkthroughs).** A hotkey recording talks to Apiary's Scout bridge (see the [Apiary bridge protocol](apiary-bridge.md)). `ApiaryBridge` (`mac/Scout/Integrations/ApiaryBridge.swift`) reads the discovery file, connects to its Unix socket, sends `hello` with the token and Scout's pid, and keeps one NDJSON connection that closes 30 s after the last request. A missing or dead Apiary costs one file read and a 1 s quiet period; nothing else changes.

- **Discovery:** `--apiary-bridge=<file>`, else `SCOUT_APIARY_BRIDGE`, else `$APIARY_HOME_DIR/scout-bridge.json`, else `~/.apiary/scout-bridge.json`. A dev Apiary writes `<userData>/scout/scout-bridge.json`.
- **Pointing:** each pin and each dwell (the pointer still for 0.6 s, sampled every 100 ms off the main thread) calls `pointAt` from a detached task, never on the capture or main thread. Scout asks only when the topmost on-screen window at the point belongs to Apiary's pid (`CGWindowList`, no permission needed). A dwell inside the bounds of the last answer, or one with the same innermost identity, is skipped. Budget 30 ms; a pin retries once with 100 ms. The answer's `stack` is stored verbatim on the pointer (`source: "apiary"`), and finishing waits for answers still in flight.
- **Target picker:** finishing opens a sheet near the cursor at once; the bundle finishes behind it and the first ask appears when ready. Rows combine `focusedChat`, `listTargets(limit: 500)` and all active local hive sessions (prefetched when recording starts and refreshed on open). Matching session IDs enrich bridge rows instead of duplicating them; a hive or bridge session that is the orchestrator of a bridge `project` row folds into that row. Rows are grouped as Focused chat, Champions, Project orchestrators, Sessions and Other (*Clipboard only*), each with a count. Search matches display names, session titles, Champion names and IDs, handles, session IDs and workspace names/IDs, case-insensitively by substring; multiple words must all match. While searching the groups stay, each filtered and ranked (title prefix, then word start, then anywhere in the title, then other fields), with the matched text in bold. Search text is indexed when rows change and results are cached until the query changes. The lazy list renders every result. Rows lead with the bridge's `look`: the Champion avatar, the Project icon in its tint, or Apiary's fallback initial; rows with no look get a quiet monogram tile. ↑↓ move, Tab and ⇧Tab jump between groups. Every row sends, through Apiary for bridge rows and through hive for hive-only rows. Paste is used only for a recording bound to a proof review. Row subtitles show the bridge's `workspaceName` when it is sent (raw workspace IDs stay searchable but are not shown), the hive state (*Working*, *Waiting for you*) and, for sessions, the handle or folder. Enter or a click sends a polish drop to the chosen chat. ⌘↩ sends it as immediate, and the undo bar is tagged *Immediate*. Pressing ⌘↩ during a polish hold turns that hold immediate and restarts it. You can change the shortcut under Settings › General › Send as immediate, except to keys the sheet already uses (esc, ⇥, the arrows, ⌘Z and the editing shortcuts). A transcript that starts or ends with “fix now” also sends as immediate. Esc leaves the walkthrough on the clipboard only, and ⌘↩ on *Clipboard only* copies it as immediate. A choice made before the bundle is ready waits for it ("Sends when ready"). The menu bar's **Send…** reopens the sheet for the last walkthrough.
- **Bridge discovery limit:** Apiary 0.2.40 reads its unfiltered session mirror, places unfocused Champions after ordinary sessions, then truncates to at most 500 rows. It supplies no cursor or workspace names. Scout supplements this with active local hive sessions, whose Champion names come from `bee.name`; hive has no canonical Champion roster/ID or workspace-name lookup. This recovers active local Champions across workspaces, but cannot enumerate inactive or remote Champions missing from the bridge. Complete discovery needs a paginated `listTargets` across all accessible workspaces (including Champions independently of session recency), returning canonical `championId`, `sessionId`, `workspaceId` and `workspaceName`, plus session display names and titles. Scout retains those optional fields when provided. Apiary is not modified here.
- **Delivery:** `deliver` with `deliveryId = scout:<walkthrough>:<kind>:<id>:<mode>[:immediate]` and the [envelope](apiary-bridge.md#envelope). When Apiary is absent, times out or answers `noRenderer`/`notReady`, a send goes through the hive socket with the same `messageId = uuidv5(deliveryId)` as the idempotency key, so a retry or a bridge send followed by the fallback reaches the session once. A paste with no renderer stays on the clipboard. The sheet shrinks to a one-line confirmation and fades.
- **Record feedback on a proof:** Scout registers the `scout://` URL scheme. Apiary's Record feedback opens `scout://record?target=proof:<proofId>`, which starts a recording exactly like ⌃⌥S with the proof bound to it (`RecordRequest`, `ScoutAppDelegate`). Finishing skips the picker and delivers with `target:{kind:"proof", id}` and mode `paste`, so the walkthrough lands in that proof's pending review. A one-line panel says "In the review: <claim>". When Apiary refuses (`targetGone`, `badRequest`, an outside bundle) or isn't reachable, the walkthrough stays on the clipboard and the line says why. The URL during a recording binds the proof to that recording. Proofs aren't in the picker: `listTargets` doesn't list them yet.

**Next (M7):**

- **Scout gateway for bees.** Write `~/.hive/gateways/scout.json` (`protocol:"mcp"`, `gatewayRev:1`, `socketPath`, `pid`, `shim.command`). hive then adds Scout's MCP tools to every bee:
  - `scout_recent_snippets`: list recent snippets.
  - `scout_snippet(id)`: fetch one snippet with its clip, pins and transcript.
  - `scout_request_feedback(prompt)`: ask the human to scout something and return the result to this bee.
- **Recording host.** Apiary already has a record button that speaks Syn's WebSocket protocol (`hello`, `startRecording{mode, token, windowId, rect}`, `stopRecording`, `packetReady{path, token}`). Scout will offer the same flow under a new versioned endpoint and ask Apiary to add a `scout` host next to `synHost`, keeping Syn's port (47845) free so both can run during the transition.
- **Quick compose.** `apiary://compose?text=…` (≤ 32 KB, text only) is a zero-integration fallback for "Ask me" routing.

### Pollinate and nectar

- **nectar** is a project-resolution source (above). Scout can also attach the nectar preview URL to a task so the agent can check its fix against the same environment.
- **Pollinate** (`pol`) can batch or debounce delivery, for example "collect all snippets from this session and send one summary task when I stop". Not planned before M7.

### Optimise tasks through Claude

Optimise is an explicit review-window action. `OptimiseReview.start()` prepares the full transcript, ledger, current task ranges and at most 60 key-frame JPEG thumbnails, each at most 320 pixels on its longest side. Walkthrough context includes pointer metadata, drawings and explicit break events. The fixed prompt treats recording content as data, requests proposals only, forbids reading/uploading video or audio, and requests the optimise.v1 JSON as the final assistant reply without any file write. The transcript stays inline; the ledger, review and walkthrough JSON are referenced by attached-file paths instead of repeated inside the prompt. The copied inputs live in a private per-bundle `<ScoutDataRoot>/OptimiseRuns/<uuid>` directory, which is always the spawn cwd; Scout has no model API key or HTTP model client.

The transcript, ledger and selected stills go to Claude through the user's hive account after the button press. The video stays on disk and is never attached to the optimiser message. Claude reads only the copied input files inside its cwd. Scout polls the spawned bee through hive view/commands, extracts its final assistant reply from the local session log and validates it with the same decoder as file import before atomically saving optimise.v1.json and exposing proposals for acceptance; it never applies the agent output automatically. A three-minute watchdog covers preparation and the agent run. Failure, invalid output, cancellation and timeout leave the task review unchanged. Success, failure, cancel and timeout use hive's `stop` verb for the spawned bee; cancellation sends one stop per observed generation and polls for a stopped runtime with no pending commands, including after a late spawn receipt or send_wake. Stale undelivered mailbox entries do not invalidate that confirmation. Cleanup errors are logged and retained separately in the review and replay report. Boot failures surface their reason promptly; a failed stop RPC after valid output leaves the proposals available. Each rerun archives an old output under a unique name so a stale file cannot be mistaken for the new result.

Artifacts in a session or bundle: `optimise-ledger.json`, `optimise-transcript.txt`, `optimise-thumbs/`, `optimise.v1.json`, and append-only `corrections.jsonl`. Walkthrough acceptance additionally writes `asks.agent.json`; the original AskExtractor asks remain intact. Workspaces are deleted after confirmed agent shutdown; leftovers older than a day are swept at launch. No optimisation runs automatically and no task is delivered just because a proposal is accepted.

Optimise artifacts follow `ScoutDataRoot`: for `com.trmdy.scout.test`, the default root is `~/Library/Application Support/Scout-com.trmdy.scout.test/`, with sessions under `Sessions/` and walkthroughs under `walkthroughs/`. An absolute `--data-root=` or `SCOUT_DATA_ROOT` overrides it. For a test run, choose a separate bundle ID and pass an absolute `--data-root=` pointing to a fresh temporary directory. Keep recordings and generated output there, away from the release data. See [Contributor checks](contributing.md).

## Game reproduction state

Dev games register a canvas with `scout.game` in `@scout/web` (see [SDK protocol](sdk-protocol.md#dev-only-canvas-games)). The adapter owns screen-to-world mapping and save serialization. No Play-protocol client or game-specific code lives in Scout; Asterlode's adapter is a separately approved integration.

Scout collects state at pins and requests fresh state at task close. Session-local `game-snapshots/*.json` retain received snapshots for the lifetime of the session folder. Task-close snapshots are keyed directly to the task ID and scoped to the SDK project/client. If a close snapshot is unavailable, a task can use the latest pin snapshot in its time range. Pin timestamps come from the original native pin request. Unsolicited, repeated or expired game-state responses are ignored. The snippet folder gets `game-state.json`, containing the game name, build, scene, seed, frame, clock, position and extra. A JSON save of at most 256 KiB goes in `save.json`, referenced by `saveFile`. A walkthrough carries its latest state and save at the bundle root. The outgoing task or walkthrough text includes a **Game state** block and `[Attached file: /absolute/path/game-state.json]` and save attachment lines. The normal project-root routing delivers these files to agents in the game's checkout.

An omitted or unavailable save is visible through `saveStatus`; adapters should return snapshots promptly (acknowledged collection with a 750 ms timeout). Reproduction uses the recorded build plus scene/seed/position and save; input replay is outside this hook. Frame hitches and long tasks appear alongside the task's existing runtime notes as `perf` signals. Nothing from the game is transmitted before Scout activates the recording session; production bundles must exclude the adapter and SDK import.
