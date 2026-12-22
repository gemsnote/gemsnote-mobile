#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 1 ]]; then
  echo "Usage: bash scripts/rebuild_mermaid.sh /path/to/gemsnote-server-checkout" >&2
  exit 1
fi

project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
frontend_dir="$(cd -- "$1/frontend" && pwd)"

# Regenerate the bundled renderer using the upstream lockfile and tsconfig.
(
  cd "$frontend_dir"
  npm ci
  node scripts/build-mermaid.mjs
)

generated="$frontend_dir/public/assets/mermaid"
destination="$project_dir/assets/mermaid"
# Reject a source revision or dependency set that produces different assets.
cmp "$generated/manifest.json" "$destination/manifest.json"
cmp "$generated/LICENSE" "$destination/LICENSE"
cp -- "$generated/index.html" "$destination/index.html"
