#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
sdk="$root/sdk/web"
bundle="$sdk/packages/web/dist/index.js"
destination="${1:?Pass the app resource destination for scout.js, or --check}"
export PATH="$HOME/Library/pnpm:$HOME/.local/bin:/opt/homebrew/bin:$PATH"
export npm_config_update_notifier=false

cd "$sdk"
required="$(sed -nE 's/^[[:space:]]*"packageManager":[[:space:]]*"pnpm@([^"+]+).*$/\1/p' package.json)"
if [[ -z "$required" ]]; then
  echo "Scout's browser SDK: sdk/web/package.json has no pnpm packageManager entry." >&2
  exit 1
fi

pnpm_cmd=()
pnpm_source=""
found=()
if command -v corepack >/dev/null 2>&1; then
  version="$(COREPACK_ENABLE_NETWORK=0 COREPACK_ENABLE_DOWNLOAD_PROMPT=0 corepack pnpm --version 2>/dev/null || true)"
  if [[ "$version" == "$required" ]]; then
    pnpm_cmd=(env COREPACK_ENABLE_NETWORK=0 COREPACK_ENABLE_DOWNLOAD_PROMPT=0 corepack pnpm)
    pnpm_source="corepack"
  elif [[ -n "$version" ]]; then
    found+=("corepack pnpm $version")
  fi
fi
if [[ ${#pnpm_cmd[@]} -eq 0 ]]; then
  while IFS= read -r candidate; do
    version="$("$candidate" --version 2>/dev/null || true)"
    if [[ "$version" == "$required" ]]; then
      pnpm_cmd=("$candidate")
      pnpm_source="$candidate"
      break
    fi
    found+=("$candidate ${version:-unknown}")
  done < <(type -ap pnpm | awk '!seen[$0]++')
fi
if [[ ${#pnpm_cmd[@]} -eq 0 ]]; then
  echo "Scout's browser SDK needs pnpm $required (packageManager in sdk/web/package.json)." >&2
  if [[ ${#found[@]} -gt 0 ]]; then
    printf '  found, but not %s: %s\n' "$required" "${found[@]}" >&2
  else
    echo "  no pnpm found on PATH or through corepack." >&2
  fi
  echo "  Install pnpm $required (or enable corepack with it cached), then rebuild Scout." >&2
  exit 1
fi
echo "Scout browser SDK: using pnpm v$required ($pnpm_source)"
if [[ "$destination" == --check ]]; then
  exit 0
fi

rebuild=false
if [[ "${SCOUT_SDK_CLEAN:-}" == YES ]]; then
  echo "Scout browser SDK: clean build requested, removing packages/web/dist"
  rm -rf packages/web/dist
  rebuild=true
elif [[ ! -f "$bundle" ]]; then
  rebuild=true
elif [[ -n "$(find packages/web/src scripts/build.mjs packages/web/package.json packages/web/tsconfig.json pnpm-lock.yaml -type f -newer "$bundle" -print -quit)" ]]; then
  rebuild=true
fi
if [[ "$rebuild" == true ]]; then
  if [[ ! -d node_modules ]]; then
    "${pnpm_cmd[@]}" install --frozen-lockfile
  fi
  "${pnpm_cmd[@]}" build
else
  echo "Scout browser SDK: dist is newer than its sources, reusing it"
fi
mkdir -p "$(dirname "$destination")"
cp "$bundle" "$destination"
echo "Bundled Scout browser SDK: $destination"
