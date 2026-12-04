#!/usr/bin/env bash
set -euo pipefail
app="${1:?usage: drill.sh <Scout.app> <out dir> [dark,light]}"
out="${2:?usage: drill.sh <Scout.app> <out dir> [dark,light]}"
schemes="${3:-dark,light}"
root="$(cd "$(dirname "$0")/../.." && pwd)"
bid="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
if [[ "$bid" == "com.trmdy.scout" ]]; then echo "refusing to run with the release bundle id" >&2; exit 1; fi
rm -rf "$out"
mkdir -p "$out"
front="$(osascript -e 'tell application "System Events" to get bundle identifier of first application process whose frontmost is true' 2>/dev/null || true)"
echo "$front" > "$out/frontmost-before.txt"
had_defaults=0
if defaults export "$bid" "$out/defaults-before.plist" 2>/dev/null; then had_defaults=1; fi
restore() {
  defaults delete "$bid" 2>/dev/null || true
  if [[ "$had_defaults" == 1 ]]; then defaults import "$bid" "$out/defaults-before.plist"; fi
  defaults export "$bid" "$out/defaults-after.plist" 2>/dev/null || true
  if [[ -x "$HOME/rig-scripts/mods" ]]; then "$HOME/rig-scripts/mods" | tee -a "$out/modifiers.txt"; fi
  if [[ -n "$front" ]]; then osascript -e "tell application id \"$front\" to activate" 2>/dev/null || true; fi
  sleep 1
  osascript -e 'tell application "System Events" to get bundle identifier of first application process whose frontmost is true' > "$out/frontmost-after.txt" 2>/dev/null || true
  if [[ -n "${bridge:-}" ]]; then kill "$bridge" 2>/dev/null || true; fi
}
trap restore EXIT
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
    rerun) ;;
    rerun-picked-n) defaults write "$bid" shortcut.writtenNote -data "$ctrl_opt_n" ;;
  esac
}
for case in fresh default-n stored-n from-x rerun rerun-picked-n custom q-taken; do
  seed "$case"
  defaults export "$bid" "$out/$case-seed.plist" 2>/dev/null || true
  mkdir -p "$out/$case/data" "$out/$case/bridge" "$out/$case/drill"
  python3 -I "$root/script/picker-fixture/serve.py" "$root/script/picker-fixture/note.json" "$out/$case/bridge" > "$out/$case/bridge.log" 2>&1 &
  bridge=$!
  for _ in $(seq 1 50); do [[ -f "$out/$case/bridge/scout-bridge.json" ]] && break; sleep 0.1; done
  HIVE_V2_SOCKET_PATH="$out/$case/bridge/hived.sock" perl -e 'alarm shift; exec @ARGV' 240 "$app/Contents/MacOS/Scout" \
    --data-root="$out/$case/data" --apiary-bridge="$out/$case/bridge/scout-bridge.json" --drill-hive-socket="$out/$case/bridge/hived.sock" \
    --live-delivery --basket=off --note-drill="$out/$case/drill" --note-scenario=keys --note-schemes="$schemes" \
    --note-log="$out/$case/bridge/deliveries.log" --note-payloads="$out/$case/bridge/payloads" >> "$out/$case/scout.log" 2>&1 || true
  kill "$bridge" 2>/dev/null || true
  defaults export "$bid" "$out/$case-after.plist" 2>/dev/null || true
  if [[ -x "$HOME/rig-scripts/mods" ]]; then "$HOME/rig-scripts/mods" | tee -a "$out/modifiers.txt"; fi
  rm -rf "$out/$case/data"
done
trap - EXIT
restore
python3 -I - "$out" <<'PY'
import json, os, plistlib, sys
out = sys.argv[1]
expect = {"fresh": "⌃⌥Q", "default-n": "⌃⌥Q", "stored-n": "⌃⌥Q", "from-x": "⌃⌥Q", "rerun": "⌃⌥Q", "rerun-picked-n": "⌃⌥N", "custom": "⌃⌥⇧X", "q-taken": "⌥⌘X"}
failed = 0
for case, want in expect.items():
    path = os.path.join(out, case, "drill", "note-keys.json")
    if not os.path.exists(path):
        print(f"{case}: missing"); failed += 1; continue
    r = json.load(open(path))
    after = plistlib.load(open(os.path.join(out, f"{case}-after.plist"), "rb"))
    runs = r.get("keys", {}).get("runs", [])
    ok = r.get("hotkey") == want and after.get("shortcut.writtenNote.movedToControlOptionQ") is True and r.get("keys", {}).get("heldModifiersAfter") == []
    for run in runs:
        sent = run.get("send", {})
        ok = ok and run.get("opened") and run.get("pressed") == want and sent.get("confirmed") and len(sent.get("deliveries", [])) == 1
        ok = ok and not any(x.get("openedNote") for x in run.get("retired", []))
        ok = ok and run.get("focusBefore", {}).get("frontmost") == run.get("focusAfter", {}).get("frontmost")
    ok = ok and len(runs) > 0
    failed += not ok
    retired = [f"{x['pressed']}→{'OPEN' if x['openedNote'] else 'no note'}" for run in runs for x in run.get("retired", [])]
    print(f"{case}: {'PASS' if ok else 'FAIL'} hotkey={r.get('hotkey')} want={want} stored={r.get('stored') or '-'} runs={[(x.get('scheme'), x.get('opened'), x.get('send', {}).get('confirmation')) for x in runs]} retired={retired} held={r.get('keys', {}).get('heldModifiersAfter')}")
before = os.path.join(out, "defaults-before.plist")
same = (not os.path.exists(before) and not os.path.exists(os.path.join(out, "defaults-after.plist"))) or (os.path.exists(before) and plistlib.load(open(before, "rb")) == plistlib.load(open(os.path.join(out, "defaults-after.plist"), "rb")))
front = [open(os.path.join(out, f"frontmost-{w}.txt")).read().strip() for w in ("before", "after")]
print(f"defaults restored: {same}")
print(f"frontmost before={front[0]} after={front[1]} restored={front[0] == front[1]}")
sys.exit(1 if failed or not same or front[0] != front[1] else 0)
PY
