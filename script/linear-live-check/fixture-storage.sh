#!/bin/bash
set -euo pipefail
APP=${SCOUT_APP:?set SCOUT_APP to a Scout binary built as com.trmdy.scout.dev.linear}
VIDEO=${SCOUT_DEMO_VIDEO:?set SCOUT_DEMO_VIDEO to a short mp4}
ROOT=${SCOUT_FIXTURE_OUT:?set SCOUT_FIXTURE_OUT to a fresh directory}
FIXTURES=$(cd "$(dirname "$0")/../.." && pwd)/Fixtures/linear
BUNDLE=$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$(dirname "$APP")/../Info.plist")
case "$BUNDLE" in com.trmdy.scout.dev.linear) ;; *) echo "Expected com.trmdy.scout.dev.linear, found '$BUNDLE'" >&2; exit 2 ;; esac
if [ -e "$ROOT" ] && [ -n "$(ls -A "$ROOT")" ]; then echo "$ROOT is not empty" >&2; exit 2; fi
mkdir -p "$ROOT/demo"
export SCOUT_LINEAR_TEST_TEAM=9b1d6c3e-0a51-4b8e-9f6a-2c1f5e7a0099
OUT=$ROOT/demo
scout() {
  local label=$1 send=$2; shift 2
  perl -e 'alarm shift; exec @ARGV' 180 "$APP" --linear-fixture="$FIXTURES" --linear-fixture-state="$STATE" \
    --linear-demo="$SESSION" --linear-demo-video="$VIDEO" --linear-demo-output="$OUT" \
    --linear-demo-label="$label" --linear-demo-send="$send" --linear-demo-title-prefix='[scout-test] ' --live-delivery "$@" > "$OUT/$label.stdout" 2>&1
}
defaults delete "$BUNDLE.linear-demo" 2>/dev/null || true
STATE=$ROOT/state-partial SESSION=$ROOT/session-partial
mkdir -p "$STATE"
SCOUT_LINEAR_FIXTURE_CUT_AFTER_UPLOADS=1 scout partial first --linear-demo-include-video --linear-demo-redact
cp "$SESSION/review.json" "$OUT/partial-review.json"
cp "$STATE/requests.log" "$OUT/partial-requests.log"
: > "$STATE/requests.log"
scout retry first --linear-demo-include-video --linear-demo-redact
cp "$SESSION/review.json" "$OUT/retry-review.json"
cp "$STATE/requests.log" "$OUT/retry-requests.log"
STATE=$ROOT/state-size SESSION=$ROOT/session-size
mkdir -p "$STATE"
scout size-open none --linear-demo-include-video --linear-demo-redact
LIMIT=$(python3 - "$OUT/retry-review.json" "$OUT/size-open.json" <<'PYLIMIT'
import json, sys
assets = json.load(open(sys.argv[1]))['tasks'][0]['linearReceipt']['assets']
video = next(s['upload']['bytes'] for s in json.load(open(sys.argv[2])) if s.get('step') == 'video prepared')
images = [a['byteCount'] for a in assets if a.get('kind') != 'video']
assert images and max(images) < video, (images, video)
print((max(images) + video) // 2)
PYLIMIT
)
printf '%s\n' "$LIMIT" > "$OUT/size-limit.txt"
SCOUT_LINEAR_FIXTURE_MAX_BYTES=$LIMIT scout size first --linear-demo-include-video --linear-demo-redact
cp "$STATE/requests.log" "$OUT/size-requests.log"
SCOUT_LINEAR_FIXTURE_MAX_BYTES=$LIMIT scout without-video without-video
cp "$STATE/requests.log" "$OUT/without-video-requests.log"
python3 - "$OUT" <<'PY' | tee "$OUT/storage-log.txt"
import json, pathlib, sys
out = pathlib.Path(sys.argv[1])
def receipt(name):
    return json.loads((out / (name + '-review.json')).read_text())['tasks'][0]['linearReceipt']
def final(name):
    steps = json.loads((out / (name + '.json')).read_text())
    assert not any('error' in s for s in steps), steps
    return [s for s in steps if s.get('step', '').startswith('after send=')][-1]['tasks'][0]
p = receipt('partial'); r = receipt('retry')
assert len(p['assets']) == 1, p
assert 'pending' in p['status'], p
assert 'failed' in final('partial')['state'], final('partial')
partial = (out / 'partial-requests.log').read_text()
retry = (out / 'retry-requests.log').read_text()
assert partial.count('PUT upload') == 1 and 'NETWORK CUT' in partial, partial
assert retry.count('PUT upload') == 1 and retry.count('fileUpload(') == 1, retry
assert 'video/mp4' not in retry, retry
assert len(r['assets']) == 2 and 'filed' in r['status'], r
assert p['assets'][0] in r['assets'], (p, r)
assert len({a['contentHash'] for a in r['assets']}) == 2, r
print('PASS: asset 1 of 2 uploaded, network cut; pending receipt persisted its content hash and URL.')
print(partial)
print('PASS: restart and retry uploaded only missing asset 2, retaining asset 1 unchanged.')
print(retry)
size = final('size')
assert size['videoFailed'] and size['videoRecovery'] == 'File without video', size
assert 'too big' in size['state'], size
requests = (out / 'size-requests.log').read_text()
assert 'fileUpload(' not in requests and 'PUT upload' not in requests, requests
print('PASS: provider maxBytes=' + (out / 'size-limit.txt').read_text().strip() + ' rejected the video before any upload; recovery: File without video.')
assert 'sent' in final('without-video')['state'], final('without-video')
assert not final('without-video')['includeVideo'], final('without-video')
print('PASS: File without video filed the issue with its image and no clip, under the same limit.')
PY
