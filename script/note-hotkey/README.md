# Note hotkey holder

`hold.swift` claims ⌥⌘X with `RegisterEventHotKey`, the way another app would, then lets it go after the given number of seconds (default 40). Add `--exclusive` to claim it the way an app that insists on owning it would. Scout registers its note shortcut exclusively, so either kind of claim made first shows as taken. Start it before Scout to check what Scout does when its note shortcut is taken:

```bash
swiftc script/note-hotkey/hold.swift -o /tmp/note-hotkey-hold
/tmp/note-hotkey-hold 40 &
/path/to/Scout-Test.app/Contents/MacOS/Scout --data-root="$root" --note-drill="$out" --note-scenario=conflict
```

Scout should show the shortcut as taken in the menu, in Settings → General → Notes and on the note card, keep working through the menu, and pick the shortcut up by itself within 20 s of the holder quitting.
