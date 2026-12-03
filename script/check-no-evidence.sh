#!/usr/bin/env bash
set -euo pipefail

max_bytes=$((5 * 1024 * 1024))
[ "$#" -gt 0 ] || set -- origin/main..HEAD

failed=0
while IFS=$'\t' read -r size path; do
  if printf '%s\n' "$path" | grep -Eq '(^|/)(\.rig|\.proof[^/]*|\.evidence)/'; then
    echo "evidence path: $path" >&2
    failed=1
  fi
  if [ "$size" -gt "$max_bytes" ]; then
    echo "file over 5 MB ($size bytes): $path" >&2
    failed=1
  fi
done < <(
  git -c core.quotePath=false log -m --no-renames --raw --no-abbrev --format= --diff-filter=AM "$@" |
    awk -F'\t' '$1 !~ /^:[0-9]+ 160000 / { split($1, m, " "); print m[4] "\t" $2 }' |
    sort -u |
    while IFS=$'\t' read -r sha path; do
      printf '%s\t%s\n' "$(git cat-file -s "$sha")" "$path"
    done
)

if [ "$failed" -ne 0 ]; then
  echo "Blocked: evidence or large files in $*. Put evidence in proofs, not commits." >&2
  exit 1
fi
echo "OK: no evidence paths or files over 5 MB in $*"
