#!/usr/bin/env bash
set -euo pipefail
usage="usage: clipboard-drill.sh <Scout.app> <walkthrough fixture.json> <out dir>"
app="${1:?$usage}"
fixture="${2:?$usage}"
out="${3:?$usage}"
root="$(cd "$(dirname "$0")/.." && pwd)"
rm -rf "$out"
mkdir -p "$out/data" "$out/bridge" "$out/drill"
saved="$out/clipboard-saved.plist"
python3 "$root/script/picker-fixture/serve.py" "$root/script/picker-fixture/clipboard.json" "$out/bridge" > "$out/bridge.log" 2>&1 &
bridge=$!
run() {
  local phase="$1" apiary="$2" hive="$3" basket="$4"
  HIVE_V2_SOCKET_PATH="$hive" perl -e 'alarm shift; exec @ARGV' 300 "$app/Contents/MacOS/Scout" \
    --data-root="$out/data" --apiary-bridge="$apiary" --live-delivery --basket="$basket" \
    --simulate-output="$out/drill" --clipboard-drill="$fixture" --clipboard-phase="$phase" \
    --clipboard-saved="$saved" --clipboard-payloads="$out/bridge/payloads.jsonl" >> "$out/scout.log" 2>&1 || true
}
cleanup() {
  local rc=$?
  kill $bridge 2>/dev/null || true
  [[ -f "$saved" ]] || exit $rc
  run restore "$out/missing-bridge.json" "$out/missing-hived.sock" off
  if python3 -c 'import json,sys; sys.exit(0 if json.load(open(sys.argv[1])).get("restored") is True else 1)' "$out/drill/clipboard-restore.json" 2>/dev/null; then
    rm -f "$saved"
  else
    echo "FAIL  the clipboard was not restored; the snapshot is kept at $saved" >&2
    rc=1
  fi
  exit $rc
}
trap cleanup EXIT
for _ in $(seq 1 50); do [[ -f "$out/bridge/scout-bridge.json" ]] && break; sleep 0.1; done
run bridge "$out/bridge/scout-bridge.json" "$out/bridge/hived.sock" off
run hive "$out/missing-bridge.json" "$out/bridge/hived.sock" off
run clipboard-only "$out/missing-bridge.json" "$out/missing-hived.sock" off
run basket "$out/bridge/scout-bridge.json" "$out/bridge/hived.sock" on
python3 - "$out/drill" <<'PY'
import json, os, sys
failed = False
for phase in ["bridge", "hive", "clipboard-only", "basket"]:
    path = os.path.join(sys.argv[1], f"clipboard-{phase}.json")
    if not os.path.exists(path):
        print(f"FAIL  {phase}: no report"); failed = True; continue
    report = json.load(open(path))
    for case in report.get("cases", []):
        print(f"{'PASS' if case.get('passed') else 'FAIL'}  {case['case']:<38} expect={case['expect']:<9} sentinel={case['sentinel']}  after={case['clipboardAfter'][:60]!r}  Δchange={case['changeCountDelta']}  payloads={case.get('payloads')}")
    print(f"{phase}: clipboard restored={report.get('restored')} passed={report.get('passed')}")
    failed = failed or not report.get("passed")
sys.exit(1 if failed else 0)
PY
