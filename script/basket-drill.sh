#!/usr/bin/env bash
set -euo pipefail
usage="usage: basket-drill.sh <Scout.app> <walkthrough fixture.json> <out dir> [previous Scout.app]"
app="${1:?$usage}"
fixture="${2:?$usage}"
out="${3:?$usage}"
previous="${4:-}"
root="$(cd "$(dirname "$0")/.." && pwd)"
if [[ -e "$out" ]]; then
  if [[ ! -f "$out/.basket-drill" ]]; then
    echo "refusing to replace $out: it isn't an earlier basket-drill output" >&2
    exit 2
  fi
  rm -rf "$out"
fi
mkdir -p "$out"
touch "$out/.basket-drill"
bridges=()
trap 'for pid in ${bridges[@]+"${bridges[@]}"}; do kill $pid 2>/dev/null || true; done' EXIT
serve() {
  local case="$1"
  mkdir -p "$out/$case/data" "$out/$case/bridge" "$out/$case/drill"
  python3 -I "$root/script/picker-fixture/serve.py" "$root/script/picker-fixture/basket-many.json" "$out/$case/bridge" > "$out/$case/bridge.log" 2>&1 &
  bridges+=($!)
  for _ in $(seq 1 50); do [[ -f "$out/$case/bridge/scout-bridge.json" ]] && break; sleep 0.1; done
}
run() {
  local scout="$1" case="$2"
  shift 2
  HIVE_V2_SOCKET_PATH="$out/$case/bridge/hived.sock" perl -e 'alarm shift; exec @ARGV' 600 "$scout/Contents/MacOS/Scout" \
    --data-root="$out/$case/data" --apiary-bridge="$out/$case/bridge/scout-bridge.json" --live-delivery \
    --basket-drill="$fixture" --basket-log="$out/$case/bridge/deliveries.log" --basket-handled-wait=3 --basket-quiet-minutes=0 \
    --simulate-output="$out/$case/drill" "$@" >> "$out/$case/scout.log" 2>&1 || true
}
serve finishing
run "$app" finishing --basket-scenario=finishing --walkthrough-finish-delay-ms=6000
if [[ -n "$previous" ]]; then
  serve upgrade
  run "$previous" upgrade --basket-scenario=dogfood
  cp "$out/upgrade/data/basket.json" "$out/upgrade/basket-before.json" 2>/dev/null || true
  : > "$out/upgrade/bridge/deliveries.before"
  cp "$out/upgrade/bridge/deliveries.log" "$out/upgrade/bridge/deliveries.before" 2>/dev/null || true
  run "$app" upgrade --basket-scenario=after-kill
fi
python3 -I - "$out" "$previous" <<'PY'
import json, os, sys
out, previous = sys.argv[1], sys.argv[2]
failed = False
def check(name, passed, detail=""):
    global failed
    print(f"{'PASS' if passed else 'FAIL'}  {name}{'  ' + detail if detail else ''}")
    failed = failed or not passed
path = os.path.join(out, "finishing", "drill", "basket-finishing.json")
report = json.load(open(path)).get("finishing", {}) if os.path.exists(path) else {}
check("drill report", bool(report), path)
for part in ("finishing", "permanent", "transient"):
    row = report.get(part, {})
    check(part, row.get("passed") is True, json.dumps({k: v for k, v in row.items() if k != "passed"}, ensure_ascii=False))
if previous:
    before = json.load(open(os.path.join(out, "upgrade", "basket-before.json"))) if os.path.exists(os.path.join(out, "upgrade", "basket-before.json")) else {"items": []}
    stuck = [item for item in before.get("items", [])]
    problems = sorted({item.get("problem") or "" for item in stuck})
    check("previous build left captures in the basket", len(stuck) > 0, f"{len(stuck)} stuck, problems {problems}")
    after_path = os.path.join(out, "upgrade", "drill", "basket-after-kill.json")
    after = json.load(open(after_path)) if os.path.exists(after_path) else {}
    left = after.get("basketNow", [])
    check("new build sent every stuck capture", os.path.exists(after_path) and not left, f"{len(left)} left: {left}")
    lines = open(os.path.join(out, "upgrade", "bridge", "deliveries.log")).read().splitlines()
    earlier = len(open(os.path.join(out, "upgrade", "bridge", "deliveries.before")).read().splitlines())
    accepted = [line for line in lines[earlier:] if " REFUSED " not in line and " DEDUPED " not in line]
    refused = [line for line in lines[earlier:] if " REFUSED " in line]
    check("new build: Apiary refused nothing", not refused, "; ".join(refused[:3]))
    print(f"      new build deliveries via Apiary: {len(accepted)}")
sys.exit(1 if failed else 0)
PY
