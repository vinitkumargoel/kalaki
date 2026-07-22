#!/usr/bin/env bash
#
# Regenerates docs/screenshots/ — the image set the README embeds.
#
#   Scripts/screenshots.sh            render fresh snapshots, then publish the README set
#   Scripts/screenshots.sh --reuse    skip rendering, publish from the existing .artifacts run
#
# The README says these images are produced by the snapshot harness rather than hand-curated.
# That claim is only true if a script actually does the copying: the harness names cases after
# the state they render (`workspace-frame-loaded`), while the README names them after the design
# document's figure numbers (`1a-workspace-shell`). This file is that mapping, and it is the only
# supported way to refresh the set — copying by hand is what silently left the published images
# showing a product name the app no longer used.

set -euo pipefail

cd "$(dirname "$0")/.."

RENDER_DIR=".artifacts/snapshots"
OUT_DIR="docs/screenshots"

# README figure name  <-  snapshot case name
MAP=(
  "1a-workspace-shell:workspace-frame-loaded"
  "1a-query-bar-and-results:documents-tab-loaded"
  "1a-table-orders:table-orders-loaded"
  "2a-welcome-recents:welcome-recents"
  "2b-welcome-empty:welcome-empty"
  "2c-connection-manager:connection-manager-loaded"
  "2d-edit-connection-sheet:connection-edit-sheet-general"
  "2e-test-connection-states:connection-edit-test-states"
  "2f-database-overview:overview-loaded"
)

if [ "${1:-}" != "--reuse" ]; then
  echo "==> rendering snapshots (needs the dev servers up: Scripts/mongo-up.sh)"
  swift run Kalaki --snapshot "$RENDER_DIR"
fi

mkdir -p "$OUT_DIR"
missing=0
for entry in "${MAP[@]}"; do
  figure="${entry%%:*}"
  case_name="${entry##*:}"
  src="$RENDER_DIR/$case_name.png"
  if [ ! -f "$src" ]; then
    echo "   ERROR: no render for '$case_name' (expected $src)" >&2
    missing=1
    continue
  fi
  cp "$src" "$OUT_DIR/$figure.png"
  echo "   $figure.png  <-  $case_name"
done

if [ "$missing" -ne 0 ]; then
  echo "ERROR: a mapped snapshot case is missing — was it renamed or dropped?" >&2
  echo "       Reconcile the MAP table in $0 with the harness before publishing." >&2
  exit 1
fi

echo "==> ${#MAP[@]} screenshots published to $OUT_DIR"
