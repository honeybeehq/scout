#!/bin/zsh
# usage: run.sh <data-dir> <out-dir> [variants]
# data-dir holds audio/*.wav, refs/<name>.txt (tagged references) and optional context/<name>.txt or context.txt.
set -euo pipefail
here="${0:A:h}"
data="$1"; out="$2"; variants="${3:-a,b,c,f,g,f0,g0,d,e,p}"
mkdir -p "$out"
failed=()
for wav in "$data"/audio/*.wav; do
  name="${wav:t:r}"
  context="$data/context/$name.txt"
  [[ -f "$context" ]] || context="$data/context.txt"
  [[ -f "$context" ]] || context=""
  for v in ${(s:,:)variants}; do
    [[ -f "$out/$name.$v.json" ]] && { echo "== $name variant $v (kept)"; continue; }
    echo "== $name variant $v"
    "$here/run_variant.sh" "$v" "$wav" "$out/$name.$v.json" "$context" "${SCOUT_EVAL_LOCALE:-en-US}" || { echo "!! $name variant $v failed (exit $?)"; failed+=("$name.$v"); }
  done
done
(( ${#failed} )) && echo "!! FAILED: ${failed[*]}"
python3 -I "$here/score.py" --refs "$data/refs" --hyps "$out" --variants "$variants" --json "$out/scores.json"
