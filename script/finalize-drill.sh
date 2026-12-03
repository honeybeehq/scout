#!/usr/bin/env bash
set -euo pipefail
usage="usage: finalize-drill.sh <Scout.app> <walkthrough fixture.json> <out dir>"
app="${1:?$usage}"
fixture="${2:?$usage}"
out="${3:?$usage}"
root="$(cd "$(dirname "$0")/.." && pwd)"
rm -rf "$out"
mkdir -p "$out/data" "$out/bridge" "$out/drill"
python3 "$root/script/picker-fixture/serve.py" "$root/script/picker-fixture/clipboard.json" "$out/bridge" > "$out/bridge.log" 2>&1 &
bridge=$!
trap 'kill $bridge 2>/dev/null || true' EXIT
for _ in $(seq 1 50); do [[ -f "$out/bridge/scout-bridge.json" ]] && break; sleep 0.1; done
args() {
  echo --data-root="$out/data" --apiary-bridge="$out/bridge/scout-bridge.json" --live-delivery --basket=off \
    --simulate-output="$out/drill" --finalize-drill="$fixture" --finalize-payloads="$out/bridge/payloads.jsonl"
}
run() {
  HIVE_V2_SOCKET_PATH="$out/bridge/hived.sock" perl -e 'alarm shift; exec @ARGV' 300 "$app/Contents/MacOS/Scout" $(args) "$@" >> "$out/scout.log" 2>&1 || true
}
killed() {
  local choice="$1" label="$2" hold="$3"
  HIVE_V2_SOCKET_PATH="$out/bridge/hived.sock" "$app/Contents/MacOS/Scout" $(args) --finalize-phase=kill --finalize-choice="$choice" --finalize-label="$label" $hold >> "$out/scout.log" 2>&1 &
  local pid=$!
  for _ in $(seq 1 2400); do
    [[ -f "$out/drill/finalize-$label.ready" ]] && break
    kill -0 $pid 2>/dev/null || break
    sleep 0.1
  done
  if [[ -f "$out/drill/finalize-$label.ready" ]]; then
    kill -9 $pid
    echo "SIGKILL $pid mid-finalize ($label)" | tee -a "$out/kills.txt"
  else
    kill -9 $pid 2>/dev/null || true
    echo "never got ready ($label)" | tee -a "$out/kills.txt"
  fi
  wait $pid 2>/dev/null || true
  run --finalize-phase=relaunch --finalize-choice="$choice" --finalize-label="$label"
}
killed scout scout --finalize-hold-seconds=90
killed scout early --walkthrough-finish-delay-ms=90000
killed none none --finalize-hold-seconds=90
run --finalize-phase=error --finalize-choice=scout --fail-finalize
run --finalize-phase=error-retry --finalize-choice=scout
python3 - "$out/drill" <<'PY'
import json, os, sys
failed = False
for name in ["kill-scout", "relaunch-scout", "kill-early", "relaunch-early", "kill-none", "relaunch-none", "error-scout", "error-retry-scout"]:
    path = os.path.join(sys.argv[1], f"finalize-{name}.json")
    if not os.path.exists(path):
        print(f"FAIL  {name}: no report"); failed = True; continue
    report = json.load(open(path))
    for check in report.get("checks", []):
        print(f"{'PASS' if check['passed'] else 'FAIL'}  {name:<18} {check['check']}")
    failed = failed or not report.get("passed")
sys.exit(1 if failed else 0)
PY
