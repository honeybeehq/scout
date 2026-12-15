# Scout: experience

This is how Scout looks and behaves from the user's side. Visual rules are in [design-language.md](design-language.md).

## Surfaces

| Surface | What it is | When it shows |
|---|---|---|
| Onboarding window | One 940×640 window, light or dark, full-bleed | First launch, or from the menu bar via "Setup guide" |
| Menu bar item | The end-on telescope (rim and lens) as a template glyph. Coral while scouting | Always |
| Menu bar panel | Start or finish scouting, *Record as tasks* with its *New task* setting, the last walkthrough, recent tasks with their state, hive and Apiary status | Click on the menu bar item |
| Recording bar (pill) | Solid bar hanging from the top centre of the captured display like a notch | While scouting |
| Capture frame | Accent outline around the captured area, with the rest of the screen dimmed, plus pins and ink | While scouting |
| Snippet stack | Column of task cards on the right edge | While scouting, from the first closed task |
| Review window | Full editor for a finished session: video, timeline, tasks, hand-off | After stopping (by default when a task is waiting), from the menu bar, or for any earlier session |
| Aim overlay | Transparent full-screen layer that highlights the element under the pointer | While the aim key is held during scouting |
| Settings guide | Small floating card beside System Settings | While the user is granting a permission |
| Note selection | Full-screen layer: the element under the pointer is ringed, a drag marks an area, and every selection stays on screen, numbered, with handles. A hint bar at the top with *Close note* | From the note shortcut until the note is sent or closed |
| Note card | 460 pt floating card with the captures, one text field and Send, above the selection layer | After the first capture, or `Space` in the selection |

Scout is a menu bar app (`LSUIElement`). It becomes a regular app with a Dock icon only while the onboarding window is open, so the window can be found with `⌘Tab` during setup.

## Onboarding

Onboarding is seven steps. Every step can be revisited, and progress is saved, so a relaunch (which Screen Recording requires) returns to the same step.

1. **Welcome.** The Scout lens lights up in three steps. One sentence explains the product, with one button: *Set up Scout*. A privacy line under it: "Nothing leaves this Mac until you send it."
2. **Access.** Three permission rows: Screen Recording, Microphone, Accessibility. Each row shows its live state and one action:
   - *Allow* triggers the system request.
   - Once requested, the row shows *Waiting* and a *Open Settings* button. Scout opens the exact pane in System Settings.
   - A **settings guide** card attaches to the side of the System Settings window and follows it as it moves. It shows the Scout icon (which can be dragged into the list) and an animated switch. When macOS reports the grant, the card turns into a check and Scout comes back to the front by itself.
   - Screen Recording only takes effect after a relaunch. When the user returns from Settings without the grant showing, the row offers *Relaunch*. Scout quits, reopens, and resumes on this step.
   - The Scout lens on the left brightens one step per granted permission. With all three granted, the mark pulses and *Continue* turns on. *Skip for now* is always available so nobody gets stuck.
3. **Voice.** Scout starts listening immediately. If needed it first downloads the on-device speech model, showing progress. The user's words appear large as they speak: finalized words in white, words still being decided in grey. After four words: "Scout hears you."
4. **Transcriber.** *Parakeet TDT 0.6B v2, on device* comes first and is preselected, next to *Built-in Apple transcriber* (ready now, nothing to download). The main button is *Download Parakeet (~465 MB)*, and *Use Apple* beside it declines in one click and moves on; nothing downloads without a click. *Other options* opens a smaller row for *Whisper large-v3-turbo* (about 650 MB) with its own *Download Whisper*. The chosen model shows progress with *Cancel*, the file check, and *Preparing model…* with a running timer (2 to 4 minutes the first time). *Continue* replaces the download button once it starts, and the download keeps going in the background. A cancelled download keeps its part and offers *Resume download*; a failure shows the reason and *Try again*.
5. **Point.** A practice page (a fake checkout form) teaches aiming. Holding `⌥` highlights the element under the pointer with its role and label. Clicking pins it; an accent marker drops with a ripple, and the pin appears in a list with its (sample) source location. The same step shows the global shortcut and lets the user change it.
6. **Agents.** Scout checks for hive and Apiary live and shows the most recently active sessions. The user picks where tasks go:
   - **Match project** (default): send to the session already working in the app's repo, or start one.
   - **New session**: start a fresh session for every task.
   - **Ask me**: choose a session per task.

   Without hive, the step says so plainly: the title becomes "Paste tasks into any agent.", hive and Apiary are marked optional, and *Where tasks go* shows *Clipboard*. Each task is copied as text (transcript, pinned elements, and the paths of its clip and screenshots) and its folder is kept on disk. *Copy all* in the review window puts every task on the clipboard at once, separated by `---`.
7. **Ready.** The complete mark with expanding rings, the shortcut as large keycaps, an *Open at login* switch, and *Start using Scout*. Closing the window switches Scout back to a menu bar app.

## Scouting

**Start.** Press `⌃⌥S` from any app, or click *Start scouting* in the menu bar panel. Recording starts at once: the recording bar appears at the top of the display and the capture frame outlines what is under it. There is no mode picker and no window or screen to choose.

**The recording bar** (36 pt high, solid, top corners flush with the top edge of the screen):

```
 ● 0:42  ▂▅▇▃▁  …and the total should be bold too   ⤢ Following · Safari — Checkout  ⌃⌥E   Discard   Finish ⌃⌥S
```

From left to right: recording dot and elapsed time, voice level, the last words heard (unfinished words in grey), what is being captured, Discard, and Finish. In manual mode a `Task 3 · Next ⌃⌥B` chip sits before the capture button. When ⌃⌥B is caught, the transcript slot shows `+ New ask  Keep talking.` (`New task` when splitting into tasks) for 1.6 seconds, then the words come back.

The bar hangs from the very top edge of the display being captured, centred and drawn over the menu bar. On a MacBook with a notch it wraps around the notch: it is centred on the notch, grows by the notch's height, and puts its controls in the row just below it, so nothing is hidden. It stays on top when an auto-hiding menu bar slides down and over full-screen apps. It stays put while the capture moves within a display and jumps to another display only when the capture does. Every control has a fixed slot, so nothing shifts when you hover, the transcript grows, the capture scope changes or the Discard question shows; long text truncates inside its slot. The bar never takes focus, is excluded from the recording, and can't be dragged.

**What is captured.** Scout follows the pointer. The captured area is the pane under the pointer, or the window when Scout can't tell panes apart, or the screen when no window is under it. Panes are split views found through Accessibility; inside Apiary they come from the Apiary bridge. At the shortcut, the frame starts on the window under the pointer and narrows to the pane as soon as it is known. When the pointer rests in another area for 250 ms, the frame glides there (120 ms) and the recording moves to that display if it changed. Outside the frame the screen is dimmed a little, so it is always clear what the recording is about.

**Expanding** is never required:
- When the pointer goes back and forth between two areas within 6 seconds, a dashed outline around both appears with "You keep moving between these. Keep both in view **⌃⌥E**" for 4 seconds. Scout never expands on its own.
- **⌃⌥E** keeps both recent areas in view. **⌃⌥E** again widens to the window, then to the screen, then back to following.
- **⌃⌥⇧E** goes back to following the pointer.
- The capture button in the pill does the same: click to widen, ⇧-click to follow.
- Both are global shortcuts in the same family as ⌃⌥S, registered only while recording, like ⌃⌥B and ⌃⌥X (discard). They need no permission. Scout takes no bare letter keys while recording, so typing in pages, lists and fields is never affected.

**Talking.** The user talks about whatever they are looking at. Scout splits the stream into snippets in the background (see [breakpoints.md](breakpoints.md)). When a snippet closes, its card slides into the snippet stack.

**Pointing.** There are three levels:

- **Hover.** Scout samples the element under the pointer about four times a second. An element the pointer rests on for 600 ms or more is attached to the current snippet, weighted by how long the pointer stayed there.
- **Aim and pin.** Hold `⌥` for 200 ms and an accent outline follows the element under the pointer, with a dark label chip (`Button "Pay now"`, plus `Checkout.tsx:88` when an SDK is present). Any `⌥`-click while recording pins the element and leaves a numbered badge on screen, even a quick one before the outline appears, with `⌥` already held when the recording started, or right after a `⌃⌥` shortcut. The click goes to Scout, not to the app, except on Scout's own windows (the bar, a note, the whiteboard), which keep their clicks. `⌥` with `⌘`, `⌃` or `⇧` is left to the app. Releasing `⌥` ends aiming. A key pressed while `⌥` is held hides the outline, so typing `⌥`-characters on non-US layouts keeps working. When pinning can't work, the bar says why in place of the hint: *⌥-click pinning needs Accessibility*. While a password field holds secure input, aiming still works and the bar says *Secure input is on in Safari · ⌥-click still pins*.
- **Draw.** Hold `⌥` and drag to draw in the accent color. A drag shorter than 6 pt is a pin. Strokes stay on screen until the session ends, and every point is recorded with its time.

**Voice commands.** Spoken phrases act as controls and are removed from the task text:
- "new task" or "next task": split now.
- "scratch that": discard the current snippet.
- "send it": close and send the current snippet right away.

**Discard.** *Discard* in the pill, or **⌃⌥X**, asks "Discard this recording?" with *Keep* (esc) in place of the transcript, *Next* and the capture button, while *Discard* (⌃⌥X) turns crimson in its own slot; the question goes away by itself after 4 seconds, and recording carries on while it shows. Press ⌃⌥X again or click *Discard* to confirm; Esc or *Keep* cancels. ⌃⌥X is registered only while recording, and Esc only while the question shows. Discarding stops the recording, withdraws its waiting tasks and deletes everything the session wrote (video, signals, frames, the unfinished walkthrough). Nothing is sent, pasted or copied, and the clipboard stays as it was. Once a task from the recording has been sent (split into tasks with auto-send), Discard is off and ⌃⌥X beeps, as in the review: the sent task's files stay, and *Finish* keeps the rest.

**Stop.** Press the shortcut again or click *Finish*. The open snippet closes and the pill and frame disappear within about two frames (≈30 ms at 60 Hz). Nothing long runs on stop: transcription, splitting and segments were already streaming. If any task is still waiting (no destination, held, failed) or some speech isn't in any task, the review window opens. Otherwise the stack stays until its cards are sent or dismissed. Settings → General → "Open the review after scouting" switches between *Always*, *When tasks are waiting* and *Never*.

## New ask in a walkthrough

A hotkey recording ends as one walkthrough, and Scout splits what you said into asks by itself: requests, problems and pauses start a new one. Press **⌃⌥B** to start a new ask yourself. The bar shows "New ask", the walkthrough records a `break` event at that moment, and the asks list cuts there: the sentence you were finishing stays in the ask before, and what you say next begins the new ask, kept even when it has no request words in it. Everywhere you didn't press ⌃⌥B, Scout splits as before. Saying "new task" doesn't cut asks.

## Written notes

The note shortcut (⌃⌥Q, remappable in Settings → General → Notes) works over every app, full-screen spaces and Apiary included. Scout never becomes the active app: the aim and the card are non-activating panels, so `esc` leaves the same app and window in front with the keyboard where it was.

1. **Select.** There is no mode to choose. The pointer becomes a crosshair and the element under it is ringed with its role and label; `↑`/`↓` or scrolling walks out to the containing element and back. A click captures the element; a drag of at least 6 pt captures that area, with the rest dimmed and the size shown. `W` switches to whole windows and back. In Chrome, Apiary and other Chromium or Electron apps Scout turns on their web accessibility, so page elements can be picked there too. `↩` captures the ringed element, `Space` goes straight to the card, and `esc`, the shortcut again or *Close note* in the hint bar cancels.
2. **Card.** The first capture opens the card near the bottom of its window, and the screen stays selectable behind it. Click or drag again to add another capture. Every capture stays outlined on screen with its number, matching its thumbnail. Hover a selection to adjust it: drag an edge or corner to resize it, drag its number to move it, or click its × to remove it. A click or drag inside a selection picks the ringed element or area within it. Captures keep the order you made them in, even when a later picture is ready first. Scout takes the picture again when you let go. The shortcut hands the keys to the selection: `↑`/`↓` widens, `↩` adds the ringed element, `⇥` picks a selection, the arrow keys nudge it (`⇧` by 10 pt, `⌥` resizes), `⌫` removes it, and `esc` (or the shortcut) goes back to the card. Thumbnails show the app and page or window title, and the proof and Project when the capture is inside an Apiary proof. The field keeps the focus. `⌘V` pastes images; `⌘⌫` in an empty field removes the last capture. `⌃⌥D` (*Draw* on the card) opens Canvas over the live screen; its *Add to note* puts the annotated frame on the card, and the selections come back when Canvas closes, as they do after `esc` in the destination sheet.
3. **Send.** `↩` opens the destination sheet for the note, with the suggestion and the undo window as for a spoken walkthrough; `↩↩` sends at once and `esc` returns to the card with everything kept. The immediate shortcut (`⌘↩`, remappable in Settings) sends it as immediate instead: the sheet opens with Immediate already chosen and its undo window says so. When Basket mode is on, the note goes to the basket instead of the sheet.

`esc`, *Close* on the card or *Close note* in the hint bar closes the note and the selection layer together. Nothing typed is lost. The draft is saved on every keystroke and capture under `Notes/` in the data folder. `esc`, a crash or a quit keep it; the shortcut (or *Continue note* in the menu) brings it back with the screen selectable again. It is removed only once delivery succeeds, or once a failed delivery is listed under not delivered.

If another app already holds the shortcut, Scout says so in the menu (*⌃⌥Q is taken by another app · Change…*), in Settings and on the card, keeps *Write a note* working from the menu, and claims the shortcut by itself within 20 s of it being freed.

## Automatic and manual tasks

These apply to "Record as tasks" in the menu bar. Two ways to decide where one task ends and the next begins. Pick one in the menu bar panel ("New task: Auto / On ⌃⌥B") or in Settings → General. The choice is fixed per session.

- **Automatic** (default). The breakpoint engine cuts on pauses, cue phrases ("next thing", "also"), app/window/URL changes, a new target, topic shifts and screen changes. See [breakpoints.md](breakpoints.md).
- **Manual.** Nothing cuts except you: press **⌃⌥B**, click *Next* in the pill, or say "new task" / "next task" as a sentence of its own. Pauses, app switches and long silences never cut, so one task can span apps and minutes. The pill shows `Task 3 · Next ⌃⌥B`.

⌃⌥B also works in automatic mode as a forced cut. In both modes the bar shows "New task" when it is caught. It is registered only while scouting (walkthrough or tasks), so it never steals the chord otherwise.

## The review window

The review is where a finished recording becomes tasks you are happy to hand off.

```
┌───────────────────────────────────────────────────────────────────────────────────────────┐
│ ◉ Session review · 27 Sep 07:39 · 0:38 · Safari, Simulator  [🗑] [Sessions] [Send all to…] [Send all 3 ⌥⌘↩] │
├──────────────────────┬───────────────────────────────┬────────────────────────────────────┤
│ TASKS 2 of 3 ↓1 left │ ┌──── session video ────┐     │ Task 2 of 3 · 0:11–0:21            │
│                      │ │                       │     │ Make the Pay now button bigger     │
│ 01 Pay now …   ✓ Sent│ └───────────────────────┘     │ Safari  localhost:3000/checkout    │
│ 02 Summary …   Ready │ PINS  [0:14 shot] [0:18 shot] │ WHAT YOU SAID  (editable)          │
│ 03 Email … Needs dest│                               │ POINTED AT  PayButton   Leave out  │
│ NOT IN A TASK YET    │                               ├────────────────────────────────────┤
│ “That's it.” [+ New] [Add to 3]                      │ [→ web-shop · claude          ⌃]   │
│                      │                               │ [Copy task]       [Send task ⌘↩]   │
├──────────────────────┴───────────────────────────────┴────────────────────────────────────┤
│ ▶ space 0:02.4 / 0:09.2 [Loop task On] │ [✂ Split ⌘B][Join next ⌘J][Delete ⌘⌫][Undo ⌘Z]  Drag an edge… │
│ Safari │ Simulator                                                                         │
│ [▓▓ 1 ▓▓▓][░░][▓▓ 2 ▓▓][░░░][▓▓▓ 3 ▓▓▓]   ← filmstrip, outlined tasks                     │
│  ▂▂▂ ▂▂●   ▂▂▂▂  ┅┅┅    ← speech (dashed amber = not in a task), ● pins                   │
│ 0:00      0:05      0:10      0:15 …                                                      │
└───────────────────────────────────────────────────────────────────────────────────────────┘
```

Three columns: the task list, the video with the task's pins, and the task's details with its hand-off pinned at the foot (destination, *Copy task*, *Send task*, or *Sent to …* once sent). The play, loop and edit controls share one bar on top of the timeline. *Send task* is the window's one coral button; *Send all* is secondary. Each task row shows its time, length and a short state (*Sent*, *Ready*, *Sending…*, *Couldn't send*, *Copied instead*, *Needs a destination*); hover for the destination or error.

- **One video, many tasks.** On stop, Scout joins the recording into `session.mp4` (a passthrough copy, no re-encode). The player shows the selected task and loops it; Space plays and pauses, ↑/↓ move between tasks.
- **The timeline is the editor.** Each task is an outlined region on a filmstrip of the session. Drag a task's edge to trim it or to move the boundary between two neighbouring tasks; edges snap to pauses in your speech (hold ⌥ to place them freely). ⌘B splits the selected task at the playhead, ⌘J joins it with the next one, ⌘⌫ deletes it, ⌘Z undoes. Sent tasks are locked.
- **Nothing you said gets lost.** Speech that isn't in any task shows as dashed amber on the timeline and under "Not in a task yet" in the list, with *New task* and *Add to task N* (the neighbouring task).
- **Edit before sending.** The title and the transcript are editable (an *Edited* badge and *Use the original* appear). Elements under "Pointed at" can be left out (*Leave out*, *Include*). Pins show the frame at the moment of the pin.
- **Hand-off.** Each task has its own destination, *Copy task* and *Send task* (⌘↩) at the foot of its details. The header has *Send all to…* (one destination for every waiting task) and *Send all* (⌥⌘↩). Clips are cut from the task's current range when it is sent. Any edit puts a task that was counting down on hold.
- **Filing in Linear.** With a Linear key in Settings, the destination menu also lists the task's Linear team (from the repo or app mapping, else the default team) and the other teams. Linear is never picked automatically and never counts down: filing always takes *File issue* (⌘↩) or *Send all*. A Linear task gets a *Linear issue* section: a summary (Problem, Expected, Actual, Steps, Done when) written on this Mac by Apple Intelligence and editable, labels inferred from the team's existing labels (Scout never creates labels) and a priority, both editable, a *Video* switch, and *Preview issue*, which shows the exact text and what leaves the Mac (text, pin images and, when the switch is on, the video with its size). The video switch starts from Settings (off by default). When it's on, *Hide parts…* opens a sheet with the clip's frame and a strip of its frames: drag on the picture to cover an area with a solid block (for the whole clip, or only during a part selected on the strip), select a part of the strip and *Cut this part* to remove it, and switch to *Preview upload* to watch the rendered file that will upload, with its length and size. While filing, the hand-off bar shows "Uploading video 6.1 / 14 MB…". Without Apple Intelligence the issue leads with what you said, and *Write a summary* opens the fields. Once filed, the task reads *Filed as TST-1* with *Copy link* and *Open*. Re-sending never makes a second issue: Scout derives the issue's id from the task, so after a crash or a lost `review.json` it finds the same issue and adopts it. If the issue was deleted in Linear, the task says so and offers *File as new issue*.
- **Linear structure per recording.** When a waiting task goes to Linear, the review header shows *Linear · One issue per task* or *Linear · Parent + 3 sub-issues*. The starting choice comes from Settings → Linear by the session's mode (Automatic → one issue per task, Manual → parent with sub-issues), and a change in the header is stored with the recording. *Parent title…* opens a popover with the title (the on-device session title, else "Playtest · 10 Nov 18:26 · Safari"). The parent goes to the first Linear task's team; tasks routed to another team are filed on their own, and the header and popover say so ("1 task goes to WEB and won't be a sub-issue.", with a caution dot). With every waiting task going to Linear, *Send all* reads *File 3 in Linear*: it files the parent first, then the sub-issues in task order, and then rewrites the parent's list with their identifiers. A filed sub-issue reads *Filed as TST-2* with *Sub-issue of TST-1* beneath it. Re-sending never makes a second parent or sub-issue.
- **Similar open issues.** A task going to Linear checks its team for similar open issues when it is shown and after its title changes. One candidate shows inline (identifier, plain title cut to one line, state) with *Add to it* and *File new*, plus *More (2)* for the rest. *Add to it* turns the button into *Add to TES-12*, and the task is added to that issue as a comment; its clip goes along only if *Include video* is on. A sent task reads *Filed as TES-14* or *Added to TES-12*, with *Open in Linear* (only `https://linear.app` links) and *Copy link*. The task list and the menu bar's recent tasks show the same text.
- **Agent on a new issue.** When hive is on this Mac and the task's repo is known, the *Linear issue* section has an *Agent* switch, starting from Settings (off). With it on, Scout starts a session in the repo after it creates the issue (never when adding to an existing issue), with the task text and the issue's identifier and link. The task then reads *Filed as TES-5 · agent started* with *Open session*.
- **Discard.** The trash button in the header asks "Discard session?" and then deletes the session's video, signals and `review.json`, and its waiting tasks. A session with a sent task, or whose video is still being prepared, can't be discarded.
- **Optimise.** *Optimise tasks* at the foot of the task list asks Claude, through a local hive agent, to look over the whole session. The note under it says what leaves the Mac: the transcript and frames, never the video. Until the video and every task's title are ready, the button is off and the note says "Available once the video and task titles are ready." After Cancel, it stays off with "Stopping Claude…" until the agent has stopped. If Scout can't confirm that the agent stopped, a crimson note says so above the suggestions and stays there while you accept and undo. While it runs, the foot shows a progress line, what Claude is doing, the time against the 3-minute limit, and *Cancel*. If it fails or times out, it says so and the review stays as it was. Suggestions appear on the task they affect, under "Claude suggests", as Now → After: merged tasks, a split point with both halves, a clearer title, frames and pointers to add or leave out, a question to ask before sending, or a task to delete. Each has its own verb (*Merge*, *Split*, *Use title*, …) and *Dismiss*. The timeline outlines a suggested merge and marks a suggested split with a dashed line. A suggestion that crosses a cut you made (⌃⌥B or "new task") says so, with the cut's time marked in amber on the timeline. *Accept all* leaves those for you to accept on their task. Task rows show how many suggestions wait, and *Next* jumps to the next one. Every accept, and *Accept all* as a whole, is one ⌘Z. Undoing puts the suggestion back. For a walkthrough, *Optimise…* in the menu bar panel opens its asks as tasks in the review and starts the same pass.
- **Earlier sessions.** *Sessions* lists recent sessions; the menu bar's *Review* opens the latest. Each session keeps its tasks and edits in `review.json` next to its recording.

## The snippet stack

Each card holds one task:

```
┌──────────────────────────────────────┐
│ ◉ Safari · /checkout          0:12   │
│ Pay now button is too small          │
│ "The pay now button is way too small │
│  and it's grey, it looks disabled…"  │
│ [Button "Pay now"] [Checkout.tsx:88] │
│ → web-shop · claude         Sending… │
└──────────────────────────────────────┘
```

- **Title.** The first clause of the transcript right away, replaced by a short generated title when it is ready (on-device FoundationModels).
- **Destination chip.** Where the task will go. Click to change: a list of hive sessions filtered to the project, plus *New session* and *Clipboard*.
- **Send.** With auto-send on, a 3-second ring counts down before sending and a click cancels it. With auto-send off, `⌘↩` sends the focused card and `⌥⌘↩` sends all.
- **Fix the split.** Hovering a card shows *Merge with previous*, *Split at…* (a transcript view with a cut cursor), and *Delete*. These corrections are logged and used to tune the splitter.
- After sending, the card shrinks to one line with a check and a link that opens the session in Apiary (or its hive transcript).

## What a task contains

Every sent task has a Markdown body, attachments on disk, and a structured JSON manifest. The body looks like this:

```markdown
## Pay now button is too small

> The pay now button is way too small and it's grey, it looks disabled. Make it the primary color and full width on mobile.

**Where:** Safari · http://localhost:3000/checkout · repo `~/Projects/acme/web` (branch `main`)
**Pointed at:** Button "Pay now" · `src/checkout/Checkout.tsx:88` · selector `[data-testid=pay-now]`

[Attached video: /…/snippet-0003/clip.mp4]
[Attached image: /…/snippet-0003/pin-1.png]
[Attached file: /…/snippet-0003/snippet.json]
```

The attachment lines follow Apiary's convention, so the task renders the same in hive and in Apiary.

## Settings

- **General:** interface size (Small, Default, Large, Extra large; scales every Scout window, the pill and the stack, live), shortcut, aim key (`⌥` by default, or `fn`), open at login, appearance (System, Light, Dark).
- **Voice:** *Transcribe with* Parakeet, Whisper or Apple. Apple always shows the live words; Parakeet and Whisper write the whole transcript again after you stop, and Scout uses Apple until the chosen model is installed. *Models* lists Parakeet (about 465 MB) and Whisper (about 650 MB), each with its state and actions: *Download*, progress with *Cancel*, *Paused at N of M MB* with *Resume* and *Remove*, the file check, *Preparing model…* with a timer, *Installed · N MB on disk* with *Remove* (asks first), and a failure with its reason and *Try again*. Each model shows its licence and attribution. Downloading selects that model; removing the selected one switches back to Apple. Below it, *Recognition* holds the Apple recognizer (*Speech* or *Dictation*), the transcription language (*Automatic* follows the Mac's language list) and *Words Scout should know*, which only Dictation uses.
- **Agents:** routing mode, default agent for new sessions (claude, codex, …), auto-send and its delay, project overrides (app or URL pattern → repo).
- **Privacy:** which attachments to include (clip, pin screenshots, full frames), apps never to capture (password managers are excluded by default), redaction of on-screen text in screenshots.
- **Linear:**
  - **Account.** A personal API key. *Connect* checks the key with Linear before saving it, and stores it only in the Mac's Keychain. Afterwards the pane shows who is connected and a masked key (`lin_api_••••••••3f9a`), with *Test* and *Remove*.
  - **Where issues go.** A default team and project, picked from the user's own workspace. Mappings per repo or app, added from recent sessions. A repo match wins over an app match, and anything else goes to the default team. Removing the key keeps the mappings, marked *Inactive*.
  - **Filing.** The structure per mode (automatic: one issue per task; manual: parent issue with sub-issues), the starting value of each task's *Include video* switch (off), and, only when hive is on this Mac, *Start an agent on new issues* (off).
- **SDKs:** bridge status, connected apps, pairing token, SDK install snippets.

## Menu bar panel

A 320 pt panel with: status line, a large *Start scouting* button with the shortcut, the last five tasks with their delivery state, hive and Apiary status badges, *Setup guide*, and *Quit*.

Users who were on the Apple transcriber before Parakeet became the default see one card in the panel after their next finished session: *Cleaner transcripts with Parakeet* (on device, about 465 MB) with *Set up*, which opens Settings → Voice, and *Not now*. It never shows while recording or in onboarding, and it doesn't come back once closed. New installs get Parakeet preselected in onboarding; Whisper users keep Whisper and see no offer.

While a walkthrough finishes, the destination sheet shows which engine is writing the transcript, a progress bar and *about N s left* (audio length × that engine's measured speed). If an engine fails, is stopped or isn't downloaded it says so, for example *Parakeet isn't downloaded · Apple is transcribing · about 21 s left*, *Parakeet took too long · Apple is transcribing*, or *Using the live transcript: Apple missed too many words*.
