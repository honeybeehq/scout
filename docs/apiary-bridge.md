# Apiary bridge protocol

This optional local protocol lets Scout point into an Apiary window, list destinations and deliver walkthroughs. It is separate from the [SDK protocol](sdk-protocol.md), which lets an app report elements and runtime signals to Scout. The Scout client is [ApiaryBridge.swift](../mac/Scout/Integrations/ApiaryBridge.swift); delivery parameters are defined in [WalkthroughDelivery.swift](../mac/Scout/Delivery/WalkthroughDelivery.swift).

## Discovery and transport

Scout reads the discovery file at `--apiary-bridge=<file>`, `SCOUT_APIARY_BRIDGE`, `$APIARY_HOME_DIR/scout-bridge.json`, or `~/.apiary/scout-bridge.json`, in that order. Its JSON fields are:

| Field | Type | Meaning |
|---|---|---|
| `protocol` | string | `apiary-scout/1`; Scout accepts the `apiary-scout` protocol family |
| `socketPath` | string | Local Unix socket path |
| `token` | string | Authentication token; never log or commit its value |
| `pid` | integer | Running Apiary process ID |
| `instanceId` | string | Identifies this running instance |

The socket carries newline-delimited JSON. Scout sends `{"id":1,"verb":"<verb>","params":{}}`. The reply echoes `id` and has either `{"ok":true,"result":{}}` or `{"ok":false,"error":{"code":"<code>","message":"<message>"}}`. IDs increase per client; replies resolve the matching pending request.

## Requests and responses

The table describes fields consumed or sent by the current client. A target reference is `{kind,id}`. Target rows require string `kind` and `id`; optional strings include `sessionId`, `title`, `handle`, `subtitle`, `name`, `displayName`, `sessionTitle`, `championName`, `championId`, `workspaceId` and `workspaceName`, with optional boolean `focused` and `open`, and an optional `look` object. When `hello` lists `listTargets.context`, rows may also carry `bio` (a one-line purpose, at most 200 characters) and `lastActiveAt` (ISO 8601), and `listTargets` with `context:false` leaves both out. Scout reads them only when the capability is advertised and uses them only for the opt-in TypeSafe suggestion. Without them it falls back to the name, project, workspace and session title, and to hive's `lastOutputAt` for recency.

Kinds Scout groups are `champion` (or any row with `championName`), `project` and everything else as a session. A `project` row has `id` = the Project ID, `sessionId` = its orchestrator bee and `title` = the Project name. Scout delivers it with the reference `{kind:"project", id}`, which Apiary sends to the orchestrator; hive fallback sends to `sessionId`. Any other row with the same `sessionId`, from the bridge or hive, folds into the project row, so the orchestrator is listed once, under Project orchestrators.

`look` tells Scout how Apiary draws the row. Apiary is its only source; Scout never derives an avatar or a Project colour itself.

| Field | Type | Meaning |
|---|---|---|
| `key` | string, required | Cache key. It must change when the look changes |
| `image` | string | `data:image/png;base64,…` Champion avatar, 32 pt @2x (96 px), the full canvas with the overhang (ears, wings, ring, antennae) and the body centred |
| `tint` | string | `#rrggbb` for the light appearance |
| `tintDark` | string | `#rrggbb` for the dark appearance; `tint` is used when it is missing |
| `glyph` | string | Fallback initial, drawn in the tint when there is no image or icon |
| `iconSvg` | string | Project icon SVG drawn with `stroke="currentColor"` |
| `recipe` | object | Ignored by Scout |

Scout keeps decoded looks in memory by `key` and writes `image` and `iconSvg` to `<data root>/Looks/<hash of key>.png|.svg`, so a later row may send the `key` alone. Avatars are drawn 24 pt without a mask: Scout measures the opaque pixels, centres the canvas on the body and scales it so the body fills about 80 % of the frame unless the overhang would cross the frame edge. Icons are tinted per appearance by replacing `currentColor`, drawn 16 pt in a 24 pt tile with a stroke of at least 1.5 pt, and the tint is darkened (light) or lightened (dark) in small steps until it has 3:1 contrast with its tile. A row without a look gets a neutral monogram tile.

`hello` lists `listTargets.look` in `capabilities` when Apiary sends looks. The protocol stays `apiary-scout/1`; rows without `look` keep working.

| Verb | Parameters | Result used by Scout |
|---|---|---|
| `hello` | `protocol:"apiary-scout/1"`, discovery `token`, `client:{name:"Scout",version,bundleId,pid}` | `apiary:{instanceId}`, `capabilities:[string]`, `windows:[{bounds}]`; bounds are numeric `{x,y,w,h}` rectangles |
| `pointAt` | numeric `x`, `y`; string `reason`; `dom:true` | boolean `hit`, array `stack`, boolean `staleWindows` |
| `focusedChat` | `{}` | `target` row, or no target |
| `listTargets` | `limit:500` | `targets` array of rows |
| `deliver` | `deliveryId`, absolute `bundlePath`, `target:{kind,id}`, `mode:"paste"` or `"send"`, `urgency:"next"` or `"now"`, `note`, `envelope` | optional `target:{title}` and `messageId` |
| `listDrops` | `ids:[string]`, 1 to 200 drop IDs | `drops:[{dropId,state,updatedAt,by}]`, `unknown:[string]` |

`pointAt` coordinates come from the screen pointer. Scout preserves the returned stack on the recording. [ApiaryStack.swift](../Sources/ScoutCore/ApiaryStack.swift) defines how Scout reads identities and bounds from it.

## Handled drops

A drop is one recording delivered to one destination. Its ID is the delivery's `messageId`, so Scout knows it before Apiary answers and keeps it across retries, hive fallback and relaunch. When `hello` lists `drops.handled`, Apiary keeps a durable state for every drop it accepts: `received`, `working`, `handled` or `dismissed`. The receiving agent, a human in Apiary, or a landed proof that names the drop closes it. `listDrops` returns the rows for the IDs it knows, and `unknown` lists the rest (clipboard drops, or a ledger Apiary lost). Scout treats an unrecognised state as `received`. Errors are `badRequest` and `notReady`.

Only drops delivered through the Apiary bridge while it advertises `drops.handled` are tracked. Drops sent via hive or copied to the clipboard have no handled channel: they count in N but are never asked about and never pending. Scout reads the capability from the connection that delivered the drop. Ledgers from before this rule are migrated: drops Apiary had answered with a state stay tracked, and open drops it had answered `unknown` become hive drops. A tracked drop that Apiary later answers `unknown` stays pending, and Scout keeps asking. Scout asks for its open drops from today when the menu panel opens, every 10 seconds while it stays open, and 3 seconds after each delivery, in batches of 200. With no open drops it asks at most once a minute, so the connection can still close when idle. It uses a 1-second timeout and keeps the last counts on any error. The counts are saved in `<data root>/drops.json`, so they are right after a relaunch. The panel shows "N dropped · M handled" next to Recent. N counts each recording once, however many destinations it went to. A recording counts as handled when every drop of it that Apiary knows is closed. If any of those drops was dismissed, the recording also counts in "(K dismissed)" beside the count, so a dismissal is never hidden. The check appears once every tracked recording is closed. When some recordings went via hive or the clipboard, also to a tracked destination or while Apiary lacks the capability, the counter gets a small chevron, and clicking it shows "1 sent via hive (not tracked)". Without `drops.handled` the panel shows "N dropped". `script/picker-fixture/serve.py` advertises the capability unless it gets `--no-handled`. `serve.py --mark <run dir> handled|dismissed [dropId|last]` changes a drop's state, and `serve.log` lists the IDs of every `listDrops` call.

## Envelope

Every `deliver` carries `envelope`, a `scout.envelope/1` object ([ScoutEnvelope.swift](../Sources/ScoutCore/ScoutEnvelope.swift)). An older Apiary ignores it and still reads the bundle at `bundlePath`. `note` holds the header line and the intent's instruction, so an older Apiary still passes them on. A proof review gets no `note`. Polish uses `urgency:"next"`. Immediate uses `urgency:"now"` and always `mode:"send"`.

| Field | Type | Meaning |
|---|---|---|
| `schema` | string | `scout.envelope/1` |
| `intent` | `"polish"` or `"immediate"` | Polish is the default (↩ or a click). Immediate comes from ⌘↩ (remappable) or from a transcript or typed note that starts or ends with “fix now” |
| `batchId` | string or null | Always present. null for a single send. A Basket send uses one `basket-<uuid>` ID for every destination's envelope, and it joins the walkthrough ID in `deliveryId` |
| `routeReason` | `"user"`, `"suggestion"`, `"default"` or `"proof"` | Why this destination: the user moved or searched to it, it was the TypeSafe suggestion, it was the preselected row, or the recording was bound to a proof |
| `destination` | `{kind,id,title}` | The target the user chose |
| `instructions` | string | The text for the intent, shown below |
| `captures` | array | One per capture, oldest first |

Each capture has `id`, `kind` (`walkthrough` or `written`, where a bundle whose transcript engine is `typed` is `written`), `capturedAt` (ISO 8601 with offset), `transcript`, `context` and `media`. Optional keys, left out when empty, are `title`, `typed` (the typed note), `bundlePath` and the context fields `app`, `bundleId`, `url`, `windowTitle`, `project:{root,branch}` and `gameState`. The context comes from the app with a URL, or else the last app. `gameState` is the path to `game-state.json` when the bundle has one. `media` is a list of `{kind, path, t?, mime?, name?}` with absolute paths. Kinds are `walkthrough` (walkthrough.json), `text` (walkthrough.md), `frame` (with `t` in ms), `image`, `clip` and `file`.

Instructions:

- Polish: “Polish drop: fire-and-forget feedback. Act on it yourself and make the taste call. Don't reply or ask questions unless you're truly blocked. Then sweep the surrounding surface and fix the same kind of flaw wherever it shows up.”
- Immediate: “Immediate: interrupt what you're doing and fix this now, then report back.”

Hive delivery and the clipboard's plain text get the same envelope as markdown. The first line is a header such as `Scout · polish drop · Safari · 2026-12-03T12:01:09+01:00`, or `Scout · immediate · …`. A blank line and the instruction follow, then each capture's walkthrough.md, separated by `---`. Hive delivery uses urgency `now` for immediate.

For delivery, `bundlePath` is always a finished walkthrough directory inside Scout's `walkthroughs` folder, because Apiary reads `walkthrough.json` and `walkthrough.md` from it and refuses anything else. A Basket send therefore delivers each recording or note as its own `deliver`, with the recording's own folder as `bundlePath` and an envelope that holds that one capture under the shared batch ID. Captures without a walkthrough folder (tasks from a session review) go to hive in one message per destination, whose text Scout writes to `<data root>/Basket/<batchId>/<kind>-<hash>/` as `walkthrough.md` and `envelope.json`. A Basket send that is retried after a failure or a crash keeps its batch ID, so the delivery ID and message ID are the same and Apiary and hive deduplicate it. The delivery ID is `scout:<walkthrough>:<kind>:<id>:<mode>`, or `scout:<batchId>:<walkthrough>:<kind>:<id>:<mode>` in a Basket send, with `:immediate` appended for an immediate delivery, so an immediate send after a polish one is never deduplicated away. A capture that Apiary or Scout itself refused before anything was sent (an Apiary refusal, no session, no saved walkthrough) is released from its batch, unless an earlier attempt's outcome is unknown: it can be moved and goes out under a new batch ID. A capture with an unknown outcome (a timeout or a hive error) stays in its batch and is resent under the same IDs. Captures that Scout 0.2.11 or older left in a batch are resent whole to hive under their old delivery ID, so hive's idempotency settles whether an old attempt arrived. They are sent whole or not at all, and get new IDs only when you move them to another destination. Send freezes which still-saving recordings belong to the batch, and an Immediate request for one is kept in `basket.json` and across a crash. Scout derives the message ID using UUID v5 with namespace `e0aaba76-1ff7-5558-a034-b585db29a50a`; if Apiary returns a different message ID, Scout rejects it. This keeps retries and hive fallback from creating duplicate messages.

Scout uses a 2-second initial handshake timeout, 30 ms for pointing (one 100 ms retry for a pin), 500 ms for focused-chat lookup, 1.5 seconds for target listing (Apiary answers within 1 second, or with `notReady` or `timeout`; Scout then lists hive sessions alone) and 3 seconds for delivery. The connection closes after 30 seconds idle. A missing or dead discovery process leaves the clipboard path available. For `noRenderer`, `notReady`, timeout or an unreachable bridge, send mode falls back to hive when a session ID is available; paste mode fails, and the recording goes to *Not delivered* with *Send again*; the clipboard is never a fallback. Apiary also requires `walkthrough.md` to start with `[Attached walkthrough: <bundle>/walkthrough.json]` and to hold `<walkthrough id="<id>" …>` … `</walkthrough>`. A written note uses the same header and element with `kind="note"`. Scout rewrites the text of a note saved in the older `[Attached note: …]` form from its `walkthrough.json` before sending it.

Before every `deliver`, Scout waits up to 90 seconds for the walkthrough folder to hold `walkthrough.json` and `walkthrough.md`. If Apiary still answers `bundleInvalid` or `bundleNotFound` with a not-yet-written reason (`the walkthrough is still being written`, `no walkthrough.json in that folder`, a missing `walkthrough.json` or `walkthrough.md`, `the walkthrough is not finished`), Scout retries the same delivery ID for up to 30 seconds without showing a failure. Other delivery refusals are shown to the user in Apiary's words, with *Send again*.

`script/picker-fixture/serve.py` enforces the same checks as Apiary's `readWalkthroughBundle` on every `deliver`, with the same refusal codes, against `<run dir>/../data/walkthroughs` or `--walkthroughs=<folder>`. Like Apiary, it answers a repeated accepted delivery ID with the first result and logs it as `DEDUPED`. `serve.py --refuse <run dir> <kind:id> <code> <message>` makes it refuse deliveries to that target until `--refuse <run dir> <kind:id> --lift`.

Scout writes its delivery, Basket and finishing lines to `<data root>/Logs/delivery.log` (kept to about 2 MB, with one older file) and to the unified log under its bundle ID, category `delivery`.
