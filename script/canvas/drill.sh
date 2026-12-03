#!/usr/bin/env bash
set -euo pipefail
app="${1:?usage: drill.sh <Scout.app> <out dir> [extra --name=value flags]}"
out="${2:?usage: drill.sh <Scout.app> <out dir> [extra --name=value flags]}"
shift 2
root="$(cd "$(dirname "$0")/../.." && pwd)"
rm -rf "$out"
mkdir -p "$out/data" "$out/bridge" "$out/drill"
python3 "$root/script/picker-fixture/serve.py" "$root/script/picker-fixture/safe-send.json" "$out/bridge" > "$out/bridge.log" 2>&1 &
bridge=$!
release_modifiers() {
  if [[ "${CANVAS_REAL:-0}" == 1 ]]; then
    perl -e 'alarm shift; exec @ARGV' 30 "$app/Contents/MacOS/Scout" --data-root="$out/data" --canvas-drill="$out/release" --canvas-drill-phase=release >> "$out/scout.log" 2>&1 || true
    if [[ -x "$HOME/rig-scripts/mods" ]]; then "$HOME/rig-scripts/mods" | tee -a "$out/modifiers.txt"; fi
  fi
}
trap 'release_modifiers; kill $bridge 2>/dev/null || true' EXIT
for _ in $(seq 1 50); do [[ -f "$out/bridge/scout-bridge.json" ]] && break; sleep 0.1; done
run() {
  local basket=--basket=off
  for arg in "$@"; do [[ "$arg" == --basket=* ]] && basket="$arg"; done
  HIVE_V2_SOCKET_PATH="$out/bridge/hived.sock" perl -e 'alarm shift; exec @ARGV' 240 "$app/Contents/MacOS/Scout" \
    --data-root="$out/data" --apiary-bridge="$out/bridge/scout-bridge.json" --drill-hive-socket="$out/bridge/hived.sock" \
    --canvas-drill="$out/drill" --canvas-delivery-run="$out/bridge" --live-delivery "$basket" "$@" >> "$out/scout.log" 2>&1 || true
}
run --canvas-drill-phase=full "$@"
cp "$out/drill/canvas-drill.json" "$out/drill/full.json" 2>/dev/null || true
run --canvas-drill-phase=crash "$@"
run --canvas-drill-phase=relaunch "$@"
cp "$out/drill/canvas-drill.json" "$out/drill/relaunch.json" 2>/dev/null || true
say -o "$out/narration.aiff" "The pay button is way too small. [[slnc 1500]] And the order summary box should be bigger. [[slnc 6000]] That's it."
run --canvas-drill-phase=session --canvas-session-audio="$out/narration.aiff" "$@"
cp "$out/drill/canvas-drill.json" "$out/drill/session.json" 2>/dev/null || true
run --canvas-drill-phase=blank "$@"
cp "$out/drill/canvas-drill.json" "$out/drill/blank.json" 2>/dev/null || true
run --canvas-drill-phase=basket --basket=on "$@"
cp "$out/drill/canvas-drill.json" "$out/drill/basket.json" 2>/dev/null || true
run --canvas-drill-phase=clear "$@"
cp "$out/drill/canvas-drill.json" "$out/drill/clear.json" 2>/dev/null || true
run --canvas-drill-phase=note "$@"
cp "$out/drill/canvas-drill.json" "$out/drill/note.json" 2>/dev/null || true
run --canvas-drill-phase=multidisplay "$@"
cp "$out/drill/canvas-drill.json" "$out/drill/multidisplay.json" 2>/dev/null || true
if [[ "${CANVAS_REAL:-0}" == 1 ]]; then
  run --canvas-drill-phase=realclick --canvas-page="$root/script/canvas/checkout.html" "$@"
  release_modifiers
  cp "$out/drill/canvas-drill.json" "$out/drill/realclick.json" 2>/dev/null || true
  run --canvas-drill-phase=realclick-relaunch "$@"
  release_modifiers
  cp "$out/drill/canvas-drill.json" "$out/drill/realclick-relaunch.json" 2>/dev/null || true
fi
python3 - "$out/drill" <<'PY'
import json, os, sys
d = sys.argv[1]
for name in ["full", "relaunch", "session", "blank", "basket", "clear", "note", "multidisplay", "realclick", "realclick-relaunch"]:
    path = os.path.join(d, name + ".json")
    if not os.path.exists(path):
        print(f"{name}: missing"); continue
    r = json.load(open(path))
    failed = [c["check"] for c in r.get("checks", []) if not c.get("passed")]
    m = {k: v.get("median") for k, v in r.get("measures", {}).items()}
    print(f"{name}: passed={r.get('passed')} checks={len(r.get('checks', []))} failed={failed} measures={m} accuracy={r.get('accuracy')}")
PY
