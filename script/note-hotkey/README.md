# Note hotkey holder

`hold.swift` claims ⌃⌥Q with `RegisterEventHotKey`, the way another app would, then lets it go after the given number of seconds (default 40). Add `--exclusive` to claim it the way an app that insists on owning it would. Scout registers its note shortcut exclusively, so either kind of claim made first shows as taken. Start it before Scout to check what Scout does when its note shortcut is taken:

```bash
swiftc script/note-hotkey/hold.swift -o /tmp/note-hotkey-hold
/tmp/note-hotkey-hold 40 &
/path/to/Scout-Test.app/Contents/MacOS/Scout --data-root="$root" --note-drill="$out" --note-scenario=conflict
```

Scout should show the shortcut as taken in the menu, in Settings → General → Notes and on the note card, keep working through the menu, and pick the shortcut up by itself within 20 s of the holder quitting.

# Note hotkey drill

`drill.sh <Scout.app> <out dir> [dark,light]` checks the note shortcut and its one-time move to ⌃⌥Q with real key events. Quit every Scout first: it presses global shortcuts. It runs only on a `com.trmdy.scout.*` test build, never the release bundle id, refuses to replace a folder that isn't an earlier drill output, and holds a lock so two drills never overlap. It backs up the app's defaults to `~/Library/Caches/scout-note-drill` (and stops if the backup fails, or if an earlier run never restored them) and the frontmost app, then launches Scout once per case with seeded defaults: a fresh install, the old default ⌃⌥N (unsaved and saved), ⌥⌘X kept by 0.2.8, a second launch after the move, ⌃⌥N picked again after the move, a custom shortcut, and ⌃⌥Q already used by Canvas for an ⌥⌘X user and for an unsaved ⌃⌥N user (the kept shortcut must be saved). Each launch runs `--note-scenario=keys` against `script/picker-fixture/serve.py` with `note.json`: it presses ⌃⌥N and ⌥⌘X, which must not open a note, then the note shortcut, types a line and sends it with ↩, in each appearance. A delivery Apiary refuses fails the case. A last launch runs `--basket-scenario=shortcuts`: ⌃⌥Z turns Dogfood mode on, then off, and ⌃⌥⇧Z is pressed with an empty basket, then a full one, in both appearances. The Dogfood and empty-basket notices must show without taking keys or changing the frontmost app. A second launch keeps notes on ⌃⌥Z: Dogfood must stay off and ⌃⌥Z must still open a note. It prints one line per case and exits nonzero if a case, the defaults restore or the frontmost app restore fails.
