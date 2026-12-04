#!/usr/bin/env bash
set -euo pipefail
app="${1:?usage: drill.sh <Scout.app> <out dir> [dark,light]}"
out="${2:?usage: drill.sh <Scout.app> <out dir> [dark,light]}"
schemes="${3:-dark,light}"
root="$(cd "$(dirname "$0")/../.." && pwd)"
bid="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
if [[ "$bid" != com.trmdy.scout.* || ! -x "$app/Contents/MacOS/Scout" ]]; then echo "refusing $app ($bid): needs a Scout test build, never the release bundle id" >&2; exit 1; fi
mkdir -p "$(dirname "$out")"
out="$(cd "$(dirname "$out")" && pwd)/$(basename "$out")"
if [[ -e "$out" && ! -f "$out/.note-drill" ]]; then echo "refusing to replace $out: not an earlier note drill output" >&2; exit 1; fi
lock="/tmp/scout-note-drill-$(id -u).lock"
if ! mkdir "$lock" 2>/dev/null; then echo "another note drill holds $lock" >&2; exit 1; fi
trap 'rmdir "$lock" 2>/dev/null || true' EXIT
keep="$HOME/Library/Caches/scout-note-drill"
mkdir -p "$keep"
if [[ -e "$keep/$bid.pending" ]]; then echo "a previous drill didn't restore $bid; run: defaults import $bid $keep/$bid.plist && rm $keep/$bid.pending" >&2; exit 1; fi
if pgrep -x Scout >/dev/null; then echo "quit every running Scout first: the drill presses global shortcuts" >&2; exit 1; fi
bridge=""
rm -rf "$out"
mkdir -p "$out"
touch "$out/.note-drill"
frontmost() { osascript -e 'tell application "System Events" to get bundle identifier of first application process whose frontmost is true'; }
if ! front="$(frontmost)" || [[ -z "$front" ]]; then echo "can't read the frontmost app; allow System Events automation" >&2; exit 1; fi
echo "$front" > "$out/frontmost-before.txt"
had_defaults=0
if defaults read "$bid" >/dev/null 2>&1; then
  had_defaults=1
  fresh_backup="$(mktemp "$keep/$bid.XXXXXX")"
  rm -f "$fresh_backup"
  defaults export "$bid" "$fresh_backup"
  if [[ ! -s "$fresh_backup" ]] || ! plutil -lint -s "$fresh_backup"; then echo "couldn't back up $bid defaults" >&2; rm -f "$fresh_backup"; exit 1; fi
  mv -f "$fresh_backup" "$keep/$bid.plist"
  cp "$keep/$bid.plist" "$out/defaults-before.plist"
  touch "$keep/$bid.pending"
fi
restore() {
  set +e
  defaults delete "$bid" 2>/dev/null || true
  if [[ "$had_defaults" == 1 ]]; then
    if defaults import "$bid" "$keep/$bid.plist"; then rm -f "$keep/$bid.pending"; else echo "couldn't restore $bid defaults; the backup is $keep/$bid.plist" >&2; fi
  fi
  rm -f "$out/defaults-after.plist"
  defaults export "$bid" "$out/defaults-after.plist" 2>/dev/null || true
  if [[ -x "$HOME/rig-scripts/mods" ]]; then "$HOME/rig-scripts/mods" | tee -a "$out/modifiers.txt"; fi
  if [[ -n "$front" ]]; then osascript -e "tell application id \"$front\" to activate" 2>/dev/null || true; fi
  sleep 1
  frontmost > "$out/frontmost-after.txt" 2>/dev/null || true
  if [[ -n "$bridge" ]]; then kill "$bridge" 2>/dev/null || true; fi
}
trap 'restore; rmdir "$lock" 2>/dev/null || true' EXIT
shortcut() { printf '{"keyCode":%s,"carbonModifiers":%s,"key":"%s"}' "$1" "$2" "$3" | xxd -p | tr -d '\n'; }
ctrl_opt_n="$(shortcut 45 6144 N)"
ctrl_opt_q="$(shortcut 12 6144 Q)"
opt_cmd_x="$(shortcut 7 2304 X)"
ctrl_opt_shift_x="$(shortcut 7 6656 X)"
seed() {
  [[ "$1" == rerun* ]] || defaults delete "$bid" 2>/dev/null || true
  case "$1" in
    fresh) ;;
    default-n) defaults write "$bid" shortcut.writtenNote.movedOffOptionCommandX -bool true ;;
    stored-n) defaults write "$bid" shortcut.writtenNote.movedOffOptionCommandX -bool true; defaults write "$bid" shortcut.writtenNote -data "$ctrl_opt_n" ;;
    from-x) defaults write "$bid" shortcut.writtenNote.movedOffOptionCommandX -bool true; defaults write "$bid" shortcut.writtenNote -data "$opt_cmd_x" ;;
    custom) defaults write "$bid" shortcut.writtenNote.movedOffOptionCommandX -bool true; defaults write "$bid" shortcut.writtenNote -data "$ctrl_opt_shift_x" ;;
    q-taken) defaults write "$bid" shortcut.writtenNote.movedOffOptionCommandX -bool true; defaults write "$bid" shortcut.writtenNote -data "$opt_cmd_x"; defaults write "$bid" shortcut.canvas.screen -data "$ctrl_opt_q" ;;
    q-taken-default-n) defaults write "$bid" shortcut.writtenNote.movedOffOptionCommandX -bool true; defaults write "$bid" shortcut.canvas.board -data "$ctrl_opt_q" ;;
    rerun) ;;
    rerun-picked-n) defaults write "$bid" shortcut.writtenNote -data "$ctrl_opt_n" ;;
  esac
}
for case in fresh default-n stored-n from-x rerun rerun-picked-n custom q-taken q-taken-default-n; do
  seed "$case"
  defaults export "$bid" "$out/$case-seed.plist" 2>/dev/null || true
  mkdir -p "$out/$case/data" "$out/$case/bridge" "$out/$case/drill"
  python3 -I "$root/script/picker-fixture/serve.py" "$root/script/picker-fixture/note.json" "$out/$case/bridge" > "$out/$case/bridge.log" 2>&1 &
  bridge=$!
  for _ in $(seq 1 50); do [[ -f "$out/$case/bridge/scout-bridge.json" ]] && break; sleep 0.1; done
  if [[ ! -f "$out/$case/bridge/scout-bridge.json" ]]; then echo "$case: the fixture bridge didn't start (see $out/$case/bridge.log); try a shorter out dir" >&2; exit 1; fi
  HIVE_V2_SOCKET_PATH="$out/$case/bridge/hived.sock" perl -e 'alarm shift; exec @ARGV' 240 "$app/Contents/MacOS/Scout" \
    --data-root="$out/$case/data" --apiary-bridge="$out/$case/bridge/scout-bridge.json" --drill-hive-socket="$out/$case/bridge/hived.sock" \
    --live-delivery --basket=off --note-drill="$out/$case/drill" --note-scenario=keys --note-schemes="$schemes" \
    --note-log="$out/$case/bridge/deliveries.log" --note-payloads="$out/$case/bridge/payloads" >> "$out/$case/scout.log" 2>&1 || true
  kill "$bridge" 2>/dev/null || true
  bridge=""
  defaults export "$bid" "$out/$case-after.plist" 2>/dev/null || true
  if [[ -x "$HOME/rig-scripts/mods" ]]; then "$HOME/rig-scripts/mods" | tee -a "$out/modifiers.txt"; fi
  rm -rf "$out/$case/data"
done
ctrl_opt_z="$(shortcut 6 6144 Z)"
for case in basket basket-owned; do
  seed fresh
  if [[ "$case" == basket-owned ]]; then
    defaults write "$bid" shortcut.writtenNote.movedOffOptionCommandX -bool true
    defaults write "$bid" shortcut.writtenNote.movedToControlOptionQ -bool true
    defaults write "$bid" shortcut.writtenNote -data "$ctrl_opt_z"
  fi
  mkdir -p "$out/$case/data" "$out/$case/bridge" "$out/$case/drill"
  python3 -I "$root/script/picker-fixture/serve.py" "$root/script/picker-fixture/note.json" "$out/$case/bridge" > "$out/$case/bridge.log" 2>&1 &
  bridge=$!
  for _ in $(seq 1 50); do [[ -f "$out/$case/bridge/scout-bridge.json" ]] && break; sleep 0.1; done
  if [[ ! -f "$out/$case/bridge/scout-bridge.json" ]]; then echo "$case: the fixture bridge didn't start" >&2; exit 1; fi
  HIVE_V2_SOCKET_PATH="$out/$case/bridge/hived.sock" perl -e 'alarm shift; exec @ARGV' 240 "$app/Contents/MacOS/Scout" \
    --data-root="$out/$case/data" --apiary-bridge="$out/$case/bridge/scout-bridge.json" --drill-hive-socket="$out/$case/bridge/hived.sock" \
    --dry-run-delivery --basket-drill=/dev/null --basket-scenario=shortcuts --simulate-output="$out/$case/drill" >> "$out/$case/scout.log" 2>&1 || true
  kill "$bridge" 2>/dev/null || true
  bridge=""
  if [[ -x "$HOME/rig-scripts/mods" ]]; then "$HOME/rig-scripts/mods" | tee -a "$out/modifiers.txt"; fi
  rm -rf "$out/$case/data"
done
trap 'rmdir "$lock" 2>/dev/null || true' EXIT
restore
python3 -I - "$out" <<'PY'
import json, os, plistlib, sys
out = sys.argv[1]
expect = {"fresh": "⌃⌥Q", "default-n": "⌃⌥Q", "stored-n": "⌃⌥Q", "from-x": "⌃⌥Q", "rerun": "⌃⌥Q", "rerun-picked-n": "⌃⌥N", "custom": "⌃⌥⇧X", "q-taken": "⌥⌘X", "q-taken-default-n": "⌃⌥N"}
persisted = {"q-taken": '"keyCode":7', "q-taken-default-n": '"keyCode":45'}
failed = 0
for case, want in expect.items():
    path = os.path.join(out, case, "drill", "note-keys.json")
    if not os.path.exists(path):
        print(f"{case}: missing"); failed += 1; continue
    r = json.load(open(path))
    after = plistlib.load(open(os.path.join(out, f"{case}-after.plist"), "rb"))
    runs = r.get("keys", {}).get("runs", [])
    stored = after.get("shortcut.writtenNote", b"").decode()
    if case in persisted and persisted[case] not in stored:
        print(f"{case}: FAIL kept shortcut not persisted ({stored or 'nothing stored'})"); failed += 1; continue
    ok = r.get("hotkey") == want and after.get("shortcut.writtenNote.movedToControlOptionQ") is True and r.get("keys", {}).get("heldModifiersAfter") == []
    for run in runs:
        sent = run.get("send", {})
        ok = ok and run.get("opened") and run.get("pressed") == want and sent.get("confirmed") and not sent.get("problem") and len(sent.get("deliveries", [])) == 1
        ok = ok and not any(x.get("openedNote") for x in run.get("retired", []))
        ok = ok and run.get("focusBefore", {}).get("frontmost") == run.get("focusAfter", {}).get("frontmost")
    ok = ok and len(runs) > 0
    failed += not ok
    retired = [f"{x['pressed']}→{'OPEN' if x['openedNote'] else 'no note'}" for run in runs for x in run.get("retired", [])]
    print(f"{case}: {'PASS' if ok else 'FAIL'} hotkey={r.get('hotkey')} want={want} stored={r.get('stored') or '-'} runs={[(x.get('scheme'), x.get('opened'), x.get('send', {}).get('confirmation')) for x in runs]} retired={retired} held={r.get('keys', {}).get('heldModifiersAfter')}")
path = os.path.join(out, "basket", "drill", "basket-shortcuts.json")
if not os.path.exists(path):
    print("basket shortcuts: missing"); failed += 1
else:
    r = json.load(open(path)).get("shortcuts", {})
    want = {"dogfood-on": "Dogfood on · Basket collects", "dogfood-off": "Dogfood off", "review-empty": "Basket is empty"}
    steps = r.get("steps", [])
    ok = len(steps) == 8 and r.get("heldModifiersAfter") == [] and r.get("dogfood") == "⌃⌥Z" and r.get("review") == "⌃⌥⇧Z"
    for x in steps:
        good = x["fired"] and x["frontmostBefore"] == x["frontmostAfter"]
        if x["step"] in want:
            good = good and not x["scoutActive"] and x["notice"] == want[x["step"]] and not x["noticeKey"] and not x["panelKey"] and x["collecting"] == (x["step"] == "dogfood-on")
        else:
            good = good and x["panelOpen"] and x["panelKey"] and x["phase"] == "ready"
        ok = ok and good
        print(f"  {x['step']} {x['scheme']}: {'ok' if good else 'FAIL'} pressed={x['pressed']} notice={x['notice']!r} collecting={x['collecting']} panelOpen={x['panelOpen']} key={x['panelKey']} phase={x['phase']} front={x['frontmostAfter']}")
    failed += not ok
    print(f"basket shortcuts: {'PASS' if ok else 'FAIL'} dogfood={r.get('dogfood')} review={r.get('review')} registered={r.get('registered')} held={r.get('heldModifiersAfter')}")
path = os.path.join(out, "basket-owned", "drill", "basket-shortcuts.json")
r = json.load(open(path)).get("shortcuts", {}) if os.path.exists(path) else {}
b = r.get("blocked", {})
ok = r.get("blockedBy", {}).get("dogfood") == "Write a note" and b.get("noteOpened") is True and b.get("collecting") is False and not b.get("notice") and r.get("heldModifiersAfter") == []
failed += not ok
print(f"notes kept on ⌃⌥Z over Dogfood: {'PASS' if ok else 'FAIL'} blockedBy={r.get('blockedBy')} pressed={b.get('pressed')} noteOpened={b.get('noteOpened')} collecting={b.get('collecting')} held={r.get('heldModifiersAfter')}")
def prefs(name):
    path = os.path.join(out, name)
    return plistlib.load(open(path, "rb")) if os.path.exists(path) else {}
same = os.path.exists(os.path.join(out, "defaults-after.plist")) and prefs("defaults-before.plist") == prefs("defaults-after.plist")
front = [open(os.path.join(out, f"frontmost-{w}.txt")).read().strip() for w in ("before", "after")]
print(f"defaults restored: {same}")
print(f"frontmost before={front[0]} after={front[1]} restored={front[0] == front[1]}")
sys.exit(1 if failed or not same or front[0] != front[1] else 0)
PY
