#!/usr/bin/env bash
set -euo pipefail
usage="usage: drill.sh <Scout.app> <out dir> [schemes: dark,light] [surfaces: safari,finder,fullscreen]"
app="${1:?$usage}"
out="${2:?$usage}"
schemes="${3:-dark,light}"
surfaces="${4:-safari,finder,fullscreen}"
root="$(cd "$(dirname "$0")/../.." && pwd)"
guard="$HOME/rig-scripts/idle-guard.sh"
bid="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
if [[ "$bid" != com.trmdy.scout.* ]]; then echo "refusing $app ($bid): needs a Scout test build" >&2; exit 1; fi
if pgrep -f "$app/Contents/MacOS/Scout" >/dev/null; then echo "quit the running $app first" >&2; exit 1; fi
mkdir -p "$(dirname "$out")"
out="$(cd "$(dirname "$out")" && pwd)/$(basename "$out")"
if [[ -e "$out" && ! -f "$out/.note-select" ]]; then echo "refusing to replace $out" >&2; exit 1; fi
rm -rf "$out"; mkdir -p "$out"; touch "$out/.note-select"
if [[ -x "$guard" && "${NOTE_SELECT_SKIP_IDLE:-0}" != 1 ]] && ! "$guard" check | tee "$out/idle.txt"; then echo "mini isn't idle; not starting" >&2; exit 3; fi
hid="$out/hid"
swiftc -O "$root/script/note-select/hid.swift" -o "$hid"
stamp="$out/.stamp"
h() { "$hid" "$@" >/dev/null; [[ -x "$guard" ]] && "$guard" stamp "$stamp"; return 0; }
check_idle() {
  [[ -x "$guard" && "${NOTE_SELECT_SKIP_IDLE:-0}" != 1 ]] || return 0
  if ! "$guard" during "$stamp" >> "$out/idle.txt"; then echo "human input seen; stopping" | tee -a "$out/summary.txt"; exit 4; fi
}
front="$(lsappinfo info -only bundleid "$(lsappinfo front)" 2>/dev/null | cut -d'"' -f4 || true)"
keep="$out/defaults-before.plist"
had=0
if defaults export "$bid" "$keep" 2>/dev/null; then had=1; fi
bridge=""
scout=""
recorder=""
cleanup() {
  set +e
  [[ -n "$recorder" ]] && kill -INT "$recorder" 2>/dev/null && wait "$recorder" 2>/dev/null
  [[ -n "$scout" ]] && kill "$scout" 2>/dev/null
  pkill -f -- "--user-data-dir=$out/chrome-profile" 2>/dev/null
  [[ -n "$bridge" ]] && kill "$bridge" 2>/dev/null
  defaults delete "$bid" 2>/dev/null
  [[ "$had" == 1 ]] && defaults import "$bid" "$keep"
  [[ -x "$HOME/rig-scripts/mods" ]] && "$HOME/rig-scripts/mods" releaseall >/dev/null
  [[ -n "$front" ]] && open -b "$front" 2>/dev/null
}
trap cleanup EXIT
page="$out/page.html"
cat > "$page" <<'HTML'
<!doctype html><html><head><meta charset="utf-8"><title>Note select</title>
<style>:root{color-scheme:light dark;font:15px -apple-system,system-ui,sans-serif}body{margin:40px 56px}h1{font-size:22px;margin:0 0 24px}
.row{display:flex;gap:28px;margin-bottom:28px}button{font:inherit;padding:18px 26px;border-radius:8px;border:1px solid #8888;background:Canvas;color:CanvasText}
.card{border:1px solid #8886;border-radius:10px;padding:18px;width:300px}.card p{margin:6px 0 0;color:GrayText}</style></head><body>
<h1>Note select</h1><div class="row"><button>Pay now</button><button>Cancel order</button><button>Apply coupon</button></div>
<div class="row"><div class="card"><b>Order summary</b><p>3 items · 42,00 kr</p><p>Shipping 0,00 kr</p></div><div class="card"><b>Delivery</b><p>Tomorrow 08–12</p><p>Leave at the door</p></div></div>
</body></html>
HTML
chrome_page="$out/chrome.html"
cat > "$chrome_page" <<'HTML'
<!doctype html><html><head><meta charset="utf-8"><title>Note select cold</title>
<style>body{margin:40px 56px;font:15px -apple-system,system-ui,sans-serif}button{font:inherit;font-size:28px;width:420px;height:180px;border-radius:12px}</style></head>
<body><button>Pay now</button></body></html>
HTML
winrect() { swift -e 'import CoreGraphics
let pid = Int(CommandLine.arguments[1])!
for w in (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []) where (w[kCGWindowOwnerPID as String] as? Int) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
  if let b = w[kCGWindowBounds as String] as? [String: Any], (b["Height"] as? Double ?? 0) > 200 { print("\(Int(b["X"] as! Double)) \(Int(b["Y"] as! Double))"); break }
}' "$1" 2>/dev/null; }
verdict() { local name="$1" ok="$2" detail="$3"; echo "$( [[ "$ok" == 1 ]] && echo PASS || echo FAIL ) $name $detail" | tee -a "$out/verdicts.txt"; }
launch() {
  local scheme="$1" dir="$2"
  mkdir -p "$dir/data" "$dir/bridge"
  python3 -I "$root/script/picker-fixture/serve.py" "$root/script/picker-fixture/note.json" "$dir/bridge" > "$dir/bridge.log" 2>&1 &
  bridge=$!
  for _ in $(seq 1 50); do [[ -f "$dir/bridge/scout-bridge.json" ]] && break; sleep 0.1; done
  defaults write "$bid" onboarding.complete -bool true
  HIVE_V2_SOCKET_PATH="$dir/bridge/hived.sock" "$app/Contents/MacOS/Scout" --data-root="$dir/data" --apiary-bridge="$dir/bridge/scout-bridge.json" \
    --drill-hive-socket="$dir/bridge/hived.sock" --dry-run-delivery --basket=off --visible-panels --appearance="$scheme" > "$dir/scout.log" 2>&1 &
  scout=$!
  sleep 4
}
quit_scout() {
  [[ -n "$scout" ]] && kill "$scout" 2>/dev/null && wait "$scout" 2>/dev/null || true
  scout=""
  [[ -n "$bridge" ]] && kill "$bridge" 2>/dev/null || true
  bridge=""
}
now() { perl -MTime::HiRes=time -e 'printf "%d", time*1000'; }
shot() { screencapture -x "$1/$2.png" 2>/dev/null || true; echo "$(now) $2" >> "$1/steps.txt"; }
el() {
  local pid="$1" title="$2"
  "$hid" find "$pid" "$title" 2>/dev/null || echo ""
}
center() { awk '{printf "%d %d", $1+$3/2, $2+$4/2}' <<<"$1"; }
prepare_surface() {
  local surface="$1"
  case "$surface" in
    safari|fullscreen)
      open -a Safari "$page"
      sleep 3
      if [[ "$surface" == fullscreen ]]; then h key 3 ctrl,cmd; sleep 2.5; fi
      sleep 1
      ;;
    finder)
      open "$HOME"
      sleep 2.5
      ;;
    chrome|chrome-return)
      rm -rf "$out/chrome-profile"
      open -na "Google Chrome" --args --user-data-dir="$out/chrome-profile" --no-first-run --no-default-browser-check --new-window "$chrome_page"
      sleep 5
      ;;
  esac
}
close_surface() {
  local surface="$1"
  case "$surface" in
    fullscreen) open -a Safari; sleep 0.8; h key 3 ctrl,cmd; sleep 2.5; h key 13 cmd ;;
    safari) open -a Safari; sleep 0.8; h key 13 cmd ;;
    finder) open -a Finder; sleep 0.8; h key 13 cmd ;;
    chrome|chrome-return) pkill -f -- "--user-data-dir=$out/chrome-profile" 2>/dev/null || true; sleep 1 ;;
  esac
  sleep 1
}
targets() {
  local surface="$1" pid
  case "$surface" in
    safari|fullscreen)
      pid="$(pgrep -x Safari | head -1)"
      first="$(el "$pid" "Pay now")"; second="$(el "$pid" "Order summary")"; third="$(el "$pid" "Tomorrow 08–12")"
      ;;
    finder)
      pid="$(pgrep -x Finder | head -1)"
      first="$(el "$pid" "Applications")"; second="$(el "$pid" "Documents")"; third="$(el "$pid" "Desktop")"
      ;;
  esac
}
hotkey() { h key 12 ctrl,opt; }
cold_scenario() {
  local dir="$1" how="$2" pid wx wy
  pid="$(pgrep -f -- "--user-data-dir=$out/chrome-profile" | while read -r p; do ps -o command= -p "$p" | grep -q -- "--type=" || echo "$p"; done | head -1)"
  read -r wx wy <<<"$(winrect "$pid")"
  echo "chrome window=$wx,$wy" >> "$dir/steps.txt"
  [[ -z "$wx" ]] && { verdict cold-chrome 0 "no Chrome window"; return; }
  local px=$((wx + 56 + 210)) py=$((wy + 150))
  h move "$px" "$py"; sleep 0.4
  hotkey; sleep 0.8; shot "$dir" 01-aim
  if [[ "$how" == return ]]; then h key 36; else h click "$px" "$py"; fi
  h type "cold chrome" 30; shot "$dir" 02-typed-at-once
  sleep 3.5; shot "$dir" 03-element
  h key 36; sleep 0.6; h key 36; sleep 0.2; h key 36; sleep 1.5; shot "$dir" 04-sent
  check_idle
}
scenario() {
  local dir="$1" surface="$2"
  case "$surface" in
    chrome) cold_scenario "$dir" click; return ;;
    chrome-return) cold_scenario "$dir" return; return ;;
  esac
  targets "$surface"
  echo "first=$first second=$second third=$third" >> "$dir/steps.txt"
  if [[ -z "$first" ]]; then echo "$surface: couldn't find targets" >> "$dir/steps.txt"; return; fi
  read -r fx fy <<<"$(center "$first")"
  read -r sx sy sw shh <<<"${second:-0 0 0 0}"
  local rx1=$((sx - 14)) ry1=$((sy - 14)) rx2=$((sx + sw + 14)) ry2=$((sy + shh + 14))
  [[ -z "$second" ]] && { rx1=$((fx + 120)); ry1=$((fy + 60)); rx2=$((fx + 420)); ry2=$((fy + 220)); }
  local tx=$((fx + 300)) ty=$((fy + 90))
  [[ -n "$third" ]] && read -r tx ty <<<"$(center "$third")"
  h move "$fx" "$fy"; sleep 0.3
  local t0; t0=$(now)
  hotkey; sleep 0.45; shot "$dir" 01-aim
  check_idle
  h click "$fx" "$fy"; sleep 0.7; shot "$dir" 02-element
  check_idle
  h drag "$rx1" "$ry1" "$rx2" "$ry2"; sleep 0.7; shot "$dir" 03-region
  check_idle
  h drag "$rx2" "$ry2" $((rx2 + 50)) $((ry2 + 30)); sleep 0.6; shot "$dir" 04-adjust
  h move $(((rx1 + rx2) / 2)) $(((ry1 + ry2) / 2)); sleep 0.3; h drag $((rx1 + 8)) $((ry1 - 12)) $((rx1 + 28)) $((ry1 - 2)); sleep 0.6; shot "$dir" 05-move
  check_idle
  h move "$tx" "$ty"; sleep 0.4
  hotkey; sleep 0.5; h key 126; sleep 0.4; shot "$dir" 06-keys-wider
  h key 36; sleep 0.8; shot "$dir" 07-keys-added
  check_idle
  h key 2 ctrl,opt; sleep 1.2; shot "$dir" 08-canvas
  h drag $((fx - 60)) $((fy + 40)) $((fx - 10)) $((fy + 5)); sleep 0.5
  h key 36; sleep 0.25; shot "$dir" 09-annotated
  check_idle
  h type "These should line up"; sleep 0.3; shot "$dir" 10-typed
  h key 36; sleep 0.8; shot "$dir" 11-sheet
  h key 36; sleep 0.2; h key 36; sleep 1.5; shot "$dir" 12-sent
  check_idle
  echo "multi $surface total_ms=$(( $(now) - t0 ))" >> "$dir/steps.txt"
  h move "$fx" "$fy"; sleep 0.3
  t0=$(now)
  hotkey; sleep 0.35
  h click "$fx" "$fy"; sleep 0.35
  local typed0; typed0=$(now)
  h type "x" 10
  local typed=$(( $(now) - typed0 ))
  h key 36; sleep 0.5; h key 36; sleep 0.2; h key 36; sleep 1.2; shot "$dir" 13-single-sent
  echo "single $surface typing_ms=$typed script_ms=$(( $(now) - t0 ))" >> "$dir/steps.txt"
  check_idle
  h move "$fx" "$fy"; sleep 0.3
  hotkey; sleep 0.4; h key 49; sleep 0.5; h type "kept draft"; sleep 0.2; shot "$dir" 14-just-write
  h key 53; sleep 0.5
  hotkey; sleep 0.6; shot "$dir" 15-draft-back
  h key 53; sleep 0.5
}
for scheme in ${schemes//,/ }; do
  for surface in ${surfaces//,/ }; do
    dir="$out/$scheme/$surface"
    mkdir -p "$dir"
    prepare_surface "$surface"
    launch "$scheme" "$dir"
    screencapture -v -V 80 -x "$dir/recording.mov" > /dev/null 2>&1 &
    recorder=$!
    sleep 1
    scenario "$dir" "$surface" || echo "scenario failed rc=$?" >> "$dir/steps.txt"
    kill -INT "$recorder" 2>/dev/null; wait "$recorder" 2>/dev/null || true; recorder=""
    quit_scout
    close_surface "$surface"
    grep -E "\[scout-note\]|\[scout-canvas\]" "$dir/scout.log" > "$dir/note.log" || true
    tag="$scheme/$surface"
    if [[ "$surface" == chrome* ]]; then
      grep -q 'captured element .*Pay now' "$dir/note.log" && verdict "$tag element" 1 "picked the web button in a cold Chrome" || verdict "$tag element" 0 "$(grep captured "$dir/note.log" | head -1 || true)"
      found="$(grep -rl --include=walkthrough.json "cold chrome" "$dir/data" 2>/dev/null | head -1 || true)"
      [[ -n "$found" ]] && grep -q "Pay now" "$found" && verdict "$tag receiver" 1 "typed text and the Pay now pointer arrived together" || verdict "$tag receiver" 0 "no bundle with both the typed text and Pay now"
    else
      grep -qE 'with 4 capture\(s\)' "$dir/note.log" && verdict "$tag multi" 1 "element + area + keyboard add + drawing in one note" || verdict "$tag multi" 0 "$(grep 'written as' "$dir/note.log" | head -1 || true)"
      grep -q 'adjusted' "$dir/note.log" && verdict "$tag adjust" 1 "re-shot after resize and move" || verdict "$tag adjust" 0 "no adjust"
      single="$( { grep -E 'sent [0-9]+ ms after the hotkey' "$dir/note.log" || true; } | sed -n 2p | sed -E 's/.*sent ([0-9]+) ms.*/\1/')"
      [[ -n "$single" && "$single" -lt 3000 ]] && verdict "$tag single" 1 "${single} ms hotkey to sent" || verdict "$tag single" 0 "${single:-none} ms"
      grep -rqs "kept draft" "$dir/data/Notes" && verdict "$tag draft" 1 "draft kept after esc" || verdict "$tag draft" 0 "draft text missing"
      want="Pay now"; [[ "$surface" == finder ]] && want="Applications"
      bundle_check="$(python3 -I - "$dir/data" "$want" "$sw" <<'PY'
import json, os, sys
root, want, region_w = sys.argv[1], sys.argv[2], float(sys.argv[3] or 0)
found = []
for base, _, files in os.walk(root):
    if "walkthrough.json" in files:
        try: found.append((base, json.load(open(os.path.join(base, "walkthrough.json")))))
        except Exception: pass
def text(w):
    asks = w.get("asks") or {}
    items = asks.get("items", []) if isinstance(asks, dict) else asks
    return (items or [{}])[0].get("text")
multi = [w for w in found if text(w[1]) == "These should line up"]
if not multi:
    print("0 no delivered bundle with the typed text"); sys.exit()
base, w = multi[0]
frames = [f for f in w.get("frames", []) if not f["id"].endswith("w")]
pointers = w.get("pointers", [])
first = next((p for p in pointers if p.get("frame") == "f1"), {})
problems = []
if len(frames) != 4: problems.append(f"{len(frames)} frames, want 4")
if want not in (first.get("label") or ""): problems.append(f"f1 points at {first.get('label')!r}, want {want!r}")
f2 = next((f for f in frames if f["id"] == "f2"), None)
if f2 and region_w and f2["bbox"]["w"] < region_w + 28 + 40 + 2 * 40 - 10: problems.append(f"f2 crop {f2['bbox']['w']:.0f} wide; the resize didn't reach the receiver")
missing = [f["file"] for f in w.get("frames", []) if not os.path.exists(os.path.join(base, f["file"]))]
if missing: problems.append(f"missing files {missing}")
if not os.path.isdir(os.path.join(base, "attachments")): problems.append("no drawing attachment")
print(("0 " + "; ".join(problems)) if problems else f"1 {len(frames)} frames, f1 points at {first.get('label')!r}, f2 {f2['bbox']['w']:.0f}×{f2['bbox']['h']:.0f}, drawing attached")
PY
)"
      verdict "$tag receiver" "${bundle_check%% *}" "${bundle_check#* }"
      sends="$(grep -c 'sent [0-9]* ms after the hotkey' "$dir/note.log" || true)"
      [[ "$sends" == 2 ]] && verdict "$tag sends" 1 "exactly two deliveries (multi, single)" || verdict "$tag sends" 0 "$sends deliveries"
    fi
    { echo "== $scheme $surface"; grep -E "^(multi|single|first|chrome)" "$dir/steps.txt"; grep -E "captured|adjusted|written as|after the hotkey|wrote |dropped" "$dir/note.log"; grep -m3 -E "Fatal|Simultaneous accesses|crash" "$dir/scout.log"; } >> "$out/summary.txt" || true
  done
done
cat "$out/summary.txt"
echo; cat "$out/verdicts.txt"
! grep -q '^FAIL' "$out/verdicts.txt"
