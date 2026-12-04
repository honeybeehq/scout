# Scout glossary

Terms used in code, docs and UI. UI copy may use the plainer word in parentheses.

- **Session.** One continuous stretch of scouting, from pressing the shortcut to stopping. Has one clock.
- **SessionTime.** Seconds since the session started. Every timed value uses it.
- **Signal.** One timestamped observation fed to the segmenter: an utterance, a context change, a focus, a mark, a visual change, a command, or a clock tick. Sessions are stored as signal logs (`signals.jsonl`) and can be replayed.
- **Utterance.** A finalized piece of transcribed speech with its time range and optional word timings.
- **Context.** Where the user is: app, window title, location (URL or route), and project.
- **Project.** The source tree behind an app, identified by its root path and git branch.
- **Target.** An element or region the user referred to. Carries role, label, identifiers, frame, ancestry and, with an SDK, the component and source location.
- **Focus.** The pointer resting on a target for a while (passive pointing).
- **Mark (pin).** An explicit pin: the user held the aim key and clicked a target.
- **Aim.** The state while the aim key is held: Scout outlines the element under the pointer.
- **Breakpoint (cut).** A boundary between two snippets, with a score and the reasons for it.
- **Snippet (task).** The part of a session between two breakpoints. One piece of feedback, and one agent task.
- **Clip.** The video for a snippet, cut from the session's media segments.
- **Destination.** Where a snippet is delivered: an existing hive session, a new session, or the clipboard.
- **Route (routing).** The rule for choosing a destination: match project, new session, or ask.
- **Envelope.** What every delivery carries: an intent, why this destination was picked (route reason: user, suggestion, default or proof), an optional batch ID and one or more captures. Each capture holds its context, transcript or typed note, media and capture time. `ScoutEnvelope` in ScoutCore. Apiary gets it as a structured field; hive and the clipboard get it as markdown that starts with one header line.
- **Intent.** How the receiving agent should treat a delivery: *polish* (the default) or *immediate*.
- **Drop (polish drop).** A delivery with the polish intent. It is fire-and-forget: the agent acts on its own, makes the taste call and sweeps nearby for the same kind of flaw, without replying. ↩ or a click sends one.
- **Immediate.** A delivery that asks the agent to stop, fix it now and report back. ⌘↩ in the destination sheet (remappable in Settings) sends one, and so does a transcript that starts or ends with “fix now”.
- **Basket.** The dogfood queue. In *Dogfood mode* every capture goes into the basket without opening the destination sheet. *Review & send* (`⌃⌥⇧Z`; if the basket is empty, Scout just says so) sorts the basket once, by destination, and sends one envelope per destination under one batch ID. A recording that is still saving shows under *Finishing* and goes out with the batch once it's saved; if it takes longer than 90 seconds it stays in the basket. A capture that couldn't be sent stays with Apiary's reason and *Send again*. It persists in `basket.json` and survives quit and crash. *Empty* (the menu's Basket row, or ⌘⌫ in *Review & send*) first saves the captures to `Basket/Emptied/`, then removes them. A notice offers Undo. *Delete* (⌫, or the × on a row in *Review & send*) does the same for one capture, and ⌘Z also brings it back. *Leave out* (⌥⌫) keeps a capture in the basket and only skips this send. Captures that are sending, still saving, or waiting to retry under their batch ID can't be emptied or deleted, and the notice says why. The menu bar shows its count.
- **Dogfood mode.** The setting (menu, Settings → General and `⌃⌥Z`) that sends every capture to the basket. While it is on, the menu bar icon shows a tray.
- **Bridge.** Scout's local server that SDKs connect to.
- **SDK.** A library inside the user's app that reports elements, routes and source locations over the bridge.
- **Settings guide.** The floating card Scout shows beside System Settings while a permission is being granted.
- **Note (written feedback).** Feedback typed instead of spoken: the note shortcut (⌃⌥Q by default), zero or more captures and a line of text. A sent note is a walkthrough bundle whose transcript engine is `typed`, so it reaches its destination the same way a spoken walkthrough does.
- **Capture.** One image in a note: an element, an area or a window marked with Aim, or a pasted image. Element and area captures keep the mark outlined plus the whole window as a second image.
- **Draft.** A note that hasn't been sent. Saved on every keystroke and capture, and restored by the note shortcut until it is delivered.
- **Canvas (drawing).** The drawable layer over the live screen (`⌃⌥D`). Its marks (arrows, boxes, ellipses, highlights, labels, ink) can attach to a target; sending one makes a walkthrough with an annotated frame and `canvas.json`.
- **Whiteboard.** A blank canvas window (`⌃⌥⇧D`) for sketches.
