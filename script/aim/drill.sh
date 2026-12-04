#!/usr/bin/env bash
set -euo pipefail
app="${1:?usage: drill.sh <Scout.app> <out dir> [dark,light]}"
out="${2:?usage: drill.sh <Scout.app> <out dir> [dark,light]}"
schemes="${3:-dark,light}"
root="$(cd "$(dirname "$0")/../.." && pwd)"
rm -rf "$out"
mkdir -p "$out"
python3 -I - "$out/silence.wav" <<'PY'
import sys, wave
with wave.open(sys.argv[1], "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000)
    w.writeframes(b"\0\0" * 16000 * 900)
PY
release_modifiers() {
  if [[ -x "$HOME/rig-scripts/mods" ]]; then "$HOME/rig-scripts/mods" | tee -a "$out/modifiers.txt"; fi
}
trap release_modifiers EXIT
for scheme in ${schemes//,/ }; do
  mkdir -p "$out/$scheme/data"
  perl -e 'alarm shift; exec @ARGV' 600 "$app/Contents/MacOS/Scout" \
    --data-root="$out/$scheme/data" --apiary-bridge="$out/no-apiary.json" --drill-hive-socket="$out/no-hive.sock" --dry-run-delivery \
    --aim-drill="$out/$scheme" --aim-scheme="$scheme" --aim-page="$root/script/aim/targets.html" --aim-audio="$out/silence.wav" \
    >> "$out/$scheme/scout.log" 2>&1 || true
  rm -rf "$out/$scheme/data"
  release_modifiers
done
python3 -I - "$out" ${schemes//,/ } <<'PY'
import json, os, sys
out = sys.argv[1]
for scheme in sys.argv[2:]:
    path = os.path.join(out, scheme, "aim-drill.json")
    if not os.path.exists(path):
        print(f"{scheme}: missing"); continue
    r = json.load(open(path))
    hit = r.get("hitRate", {})
    failed = [c["check"] for c in r.get("checks", []) if not c.get("passed")]
    print(f"{scheme}: pinned {hit.get('pinned')}/{hit.get('shouldPin')} passed={r.get('passed')} failedChecks={failed}")
    for k, v in sorted(r.get("scenarios", {}).items()):
        print(f"  {k}: {v}")
    for m in r.get("misses", []):
        print(f"  miss: {m}")
    print(f"  measures: {json.dumps(r.get('measures'))}")
    print(f"  outlineAtPress: {r.get('outlineAtPress')} tap: {r.get('tapAfter')} secureOn: {r.get('secureInputOn')} notice: {r.get('secureNotice')}")
PY
