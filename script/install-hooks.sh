#!/usr/bin/env bash
set -euo pipefail

root="$(git rev-parse --show-toplevel)"
hooks="$(git rev-parse --git-path hooks)"
hook="$hooks/pre-push"
mkdir -p "$hooks"

if [ -e "$hook" ] && ! grep -q check-no-evidence "$hook"; then
  echo "$hook already exists; add a call to $root/script/check-no-evidence.sh yourself." >&2
  exit 1
fi

cat > "$hook" <<'HOOK'
#!/usr/bin/env bash
set -euo pipefail
root="$(git rev-parse --show-toplevel)"
while read -r local_ref local_sha remote_ref remote_sha; do
  [[ "$local_sha" =~ ^0+$ ]] && continue
  if [[ ! "$remote_sha" =~ ^0+$ ]] && git cat-file -e "$remote_sha^{commit}" 2>/dev/null; then
    "$root/script/check-no-evidence.sh" "$remote_sha..$local_sha"
  else
    "$root/script/check-no-evidence.sh" "$local_sha" --not --remotes
  fi
done
HOOK
chmod +x "$hook"
echo "Installed $hook"
