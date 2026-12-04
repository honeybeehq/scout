#!/usr/bin/env bash
set -euo pipefail
app="${1:?usage: close-drill.sh <Scout.app> <out dir>}"
out="${2:?usage: close-drill.sh <Scout.app> <out dir>}"
root="$(cd "$(dirname "$0")/.." && pwd)"
bid="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
if [[ "$bid" != com.trmdy.scout.* || ! -x "$app/Contents/MacOS/Scout" ]]; then echo "refusing $app ($bid): needs a Scout test build, never the release bundle id" >&2; exit 1; fi
mkdir -p "$(dirname "$out")"
out="$(cd "$(dirname "$out")" && pwd)/$(basename "$out")"
if [[ -e "$out" && ! -f "$out/.close-drill" ]]; then echo "refusing to replace $out: not an earlier close drill output" >&2; exit 1; fi
lock="/tmp/scout-note-drill-$(id -u).lock"
if ! mkdir "$lock" 2>/dev/null; then echo "another drill holds $lock" >&2; exit 1; fi
bridge=""
frontmost() { lsappinfo info -only bundleid "$(lsappinfo front)" | awk -F'"' '/CFBundleIdentifier/ { print $4 }'; }
cleanup() {
  set +e
  if [[ -n "$bridge" ]]; then kill "$bridge" 2>/dev/null; fi
  if [[ -x "$HOME/rig-scripts/mods" ]]; then "$HOME/rig-scripts/mods" | tee -a "$out/modifiers.txt"; fi
  if [[ -n "${front:-}" ]]; then open -b "$front" 2>/dev/null; fi
  sleep 1
  frontmost > "$out/frontmost-after.txt" 2>/dev/null
  rm -rf "$out/data"
}
trap 'rmdir "$lock" 2>/dev/null || true' EXIT
if pgrep -x Scout >/dev/null; then echo "quit every running Scout first: the drill clicks and presses keys" >&2; exit 1; fi
rm -rf "$out"
mkdir -p "$out/data" "$out/bridge" "$out/drill"
touch "$out/.close-drill"
if ! front="$(frontmost)" || [[ -z "$front" ]]; then echo "can't read the frontmost app" >&2; exit 1; fi
echo "$front" > "$out/frontmost-before.txt"
trap 'cleanup; rmdir "$lock" 2>/dev/null || true' EXIT
python3 -I "$root/script/picker-fixture/serve.py" "$root/script/picker-fixture/note.json" "$out/bridge" > "$out/bridge.log" 2>&1 &
bridge=$!
for _ in $(seq 1 50); do [[ -f "$out/bridge/scout-bridge.json" ]] && break; sleep 0.1; done
if [[ ! -f "$out/bridge/scout-bridge.json" ]]; then echo "the fixture bridge didn't start (see $out/bridge.log); try a shorter out dir" >&2; exit 1; fi
HIVE_V2_SOCKET_PATH="$out/bridge/hived.sock" perl -e 'alarm shift; exec @ARGV' 240 "$app/Contents/MacOS/Scout" \
  --data-root="$out/data" --apiary-bridge="$out/bridge/scout-bridge.json" --drill-hive-socket="$out/bridge/hived.sock" \
  --dry-run-delivery --basket=off --close-drill="$out/drill" >> "$out/scout.log" 2>&1 || true
trap 'rmdir "$lock" 2>/dev/null || true' EXIT
cleanup
python3 -I - "$out" <<'PY'
import json, os, sys
out = sys.argv[1]
path = os.path.join(out, "drill", "close-drill.json")
if not os.path.exists(path):
    print("close drill: missing"); sys.exit(1)
r = json.load(open(path))
if "error" in r:
    print(f"close drill: FAIL {r['error']}"); sys.exit(1)
failed = 0
for s in r.get("steps", []):
    ok = s["opened"] and s["closed"] and s.get("after", True) and s["frontmostBefore"] == s["frontmostAfter"] and s["heldModifiers"] == []
    if s["via"] == "click":
        ok = ok and s.get("click", {}).get("clicked")
    failed += not ok
    print(f"{s['surface']} {s['scheme']} {s['via']}: {'ok' if ok else 'FAIL'} opened={s['opened']} closed={s['closed']} after={s.get('after', '-')} front={s['frontmostAfter']}")
for e in r.get("empty", []):
    if "error" in e:
        failed += 1
        print(f"empty basket {e['scheme']}: FAIL {e['error']}")
        continue
    fallback_ok = e.get("chord") == "⌘⌫" or e.get("firstEmptyClick", {}).get("clicked")
    ok = fallback_ok and (e["before"] == 4 and e["reviewOpened"] and e["afterCommandDelete"] == 1 and e["reviewClosed"] and e["notice"].startswith("Emptied 3 captures") and "1 sending or waiting to retry stay" in e["notice"]
          and e["copiesAfterEmpty"] == e["copiesBefore"] + 1 and e["undoClick"].get("clicked") and e["afterUndo"] == 4 and e["copiesAfterUndo"] == e["copiesBefore"]
          and e["emptyClick"].get("clicked") and e["afterEmptyClick"] == 1 and e["copiesAfterExpiry"] == e["copiesBefore"] + 1
          and e.get("menuClick", {}).get("clicked") and e["menuWithOnlyLocked"].startswith("Nothing to empty") and e["afterMenu"] == 1 and e["frontmostBefore"] == e["frontmostAfter"] and e["heldModifiers"] == [])
    ok = bool(ok)
    failed += not ok
    print(f"empty basket {e['scheme']}: {'ok' if ok else 'FAIL'} via={e.get('chord', '-')} left={e['afterCommandDelete']} notice={e['notice']!r} undo→{e['afterUndo']} click Empty left={e['afterEmptyClick']} copies {e['copiesBefore']}→{e['copiesAfterEmpty']}→{e['copiesAfterUndo']}→{e['copiesAfterExpiry']} menu={e['menuWithOnlyLocked']!r}")
for d in r.get("delete", []):
    ok = (d["before"] == 4 and d["reviewOpened"] and d["deleteKey"] and d["afterDeleteKey"] == 3 and d["goneFromReview"] and d["deleteNotice"].startswith("Deleted")
          and d["copiesAfterDelete"] == d["copiesBefore"] + 1 and d["undoKey"] and d["afterUndoKey"] == 4 and d["backInReview"] and d["copiesAfterUndoKey"] == d["copiesBefore"]
          and d["rowClick"].get("clicked") and d["afterRowClick"] == 3 and d["undoClick"].get("clicked") and d["afterUndoClick"] == 4 and d["backInReviewAfterClick"]
          and d["lockedKey"] and d["lockedNotice"].startswith("Can't delete") and d["afterLocked"] == 4 and d["lockedInReview"]
          and d["leaveOutKey"] and d["leftOut"] and d["afterLeaveOut"] == 4 and d["frontmostBefore"] == d["frontmostAfter"] and d["heldModifiers"] == [])
    ok = bool(ok)
    failed += not ok
    print(f"delete entry {d['scheme']}: {'ok' if ok else 'FAIL'} ⌫ left={d['afterDeleteKey']} notice={d['deleteNotice']!r} ⌘Z→{d['afterUndoKey']} inReview={d['backInReview']} row× left={d['afterRowClick']} Undo→{d['afterUndoClick']} locked={d['lockedNotice']!r} ⌥⌫ leftOut={d['leftOut']} copies {d['copiesBefore']}→{d['copiesAfterDelete']}→{d['copiesAfterUndoKey']}")
shots = ["close-note-dark.png", "close-note-light.png", "close-note-after-picker-dark.png", "close-note-after-picker-light.png", "close-picker-dark.png", "close-picker-light.png", "close-basket-dark.png", "close-basket-light.png", "close-basket-empty-button-dark.png", "close-basket-empty-button-light.png", "close-basket-emptied-dark.png", "close-basket-emptied-light.png", "close-basket-row-delete-dark.png", "close-basket-row-delete-light.png", "close-basket-deleted-dark.png", "close-basket-deleted-light.png"]
missing = [name for name in shots if not os.path.exists(os.path.join(out, "drill", name)) or os.path.getsize(os.path.join(out, "drill", name)) == 0]
if missing:
    failed += 1
    print(f"screenshots missing or empty: {missing}")
steps = len(r.get("steps", []))
front = [open(os.path.join(out, f"frontmost-{w}.txt")).read().strip() for w in ("before", "after")]
ok = failed == 0 and steps == 16 and len(r.get("empty", [])) == 2 and len(r.get("delete", [])) == 2 and r.get("heldModifiersAfter") == [] and front[0] == front[1]
print(f"close drill: {'PASS' if ok else 'FAIL'} steps={steps} failed={failed} held={r.get('heldModifiersAfter')} frontmost before={front[0]} after={front[1]}")
sys.exit(0 if ok else 1)
PY
