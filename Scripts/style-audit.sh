#!/usr/bin/env bash
# Kalki style audit — the design system's three mechanical rules, enforced.
#
#   Scripts/style-audit.sh                  Sources/KalkiKit/Features must name no deprecated raw
#                                           spacing step, and nothing in Sources/KalkiKit may name
#                                           an SF Symbol or hand-roll an animation. Exit 1 on any
#                                           violation.
#   Scripts/style-audit.sh --spacing        The spacing rule only.
#   Scripts/style-audit.sh --design         The iconography and motion rules only.
#   Scripts/style-audit.sh --summary        Counts only — the migration's progress bar.
#   Scripts/style-audit.sh --root <path>    Scan another subtree, repository-relative.
#   Scripts/style-audit.sh --help
#
# `Theme.swift` is the only file allowed to write a colour literal, and it is now the only file
# allowed to name a raw spacing step. The dead steps and the replacement for each one are read out
# of Theme.swift at run time, so this script never restates the list and cannot disagree with it.
# `Icon.swift` is the only source of glyphs and `Motion.swift` the only source of durations, and
# visual.html §30 states both as absolutes — so they are checked here rather than in review.
#
# The audit itself is Sources/KalkiKit/Support/{StyleAudit,DesignAudit}.swift, compiled here on
# their own rather than run through `swift run Kalki --selftest style`. That is deliberate: during
# a migration the feature tree is regularly mid-write and `swift build` is red, which is exactly
# when someone wants to count what is left. A three-file swiftc build takes about a second and
# depends on nothing. (The same code also ships as `--selftest style` cases, for the unattended
# suite.)
set -euo pipefail
cd "$(dirname "$0")/.."

# §6's glyphs live in design/visual.html and are transcribed into IconGeometry.swift by
# Scripts/gen-icons.py. A spec edit that never reached the generated file is the same class of
# drift these audits exist to catch, and it is a one-second check, so it runs first. Skipped
# rather than failed when python3 is absent: the audit's own answer must not depend on it.
if command -v python3 >/dev/null 2>&1 && [[ -f Scripts/gen-icons.py ]]; then
  if ! python3 Scripts/gen-icons.py --check; then
    echo "style-audit: run 'python3 Scripts/gen-icons.py' to regenerate the glyphs" >&2
    exit 1
  fi
fi

AUDIT_SOURCE="Sources/KalkiKit/Support/StyleAudit.swift"
DESIGN_SOURCE="Sources/KalkiKit/Support/DesignAudit.swift"
HARNESS_SOURCE="Sources/KalkiKit/Support/SelfTest.swift"   # the self-tests need SelfTestCase
BUILD_DIR=".build/style-audit"
BINARY="$BUILD_DIR/style-audit"

for source in "$AUDIT_SOURCE" "$DESIGN_SOURCE" "$HARNESS_SOURCE"; do
  if [[ ! -f "$source" ]]; then
    echo "style-audit: missing $source — run this from inside the Kalki checkout" >&2
    exit 2
  fi
done

mkdir -p "$BUILD_DIR"

# Rebuild only when a source is newer than the binary: the audit is meant to be cheap enough to run
# on every save, and a second of swiftc on an unchanged file is a second nobody spends twice.
needs_build=0
if [[ ! -x "$BINARY" ]]; then
  needs_build=1
else
  for source in "$AUDIT_SOURCE" "$DESIGN_SOURCE" "$HARNESS_SOURCE"; do
    if [[ "$source" -nt "$BINARY" ]]; then needs_build=1; fi
  done
fi

if [[ "$needs_build" == "1" ]]; then
  # A compile failure here is a failure of the audit, not of the tree it audits, so it exits 2
  # (tooling broken) rather than 1 (rule violated) and never reports a misleading "0 violations".
  if ! swiftc -O -D KALKI_STYLE_AUDIT_CLI -o "$BINARY" \
      "$AUDIT_SOURCE" "$DESIGN_SOURCE" "$HARNESS_SOURCE"; then
    echo "style-audit: could not build the audit from $AUDIT_SOURCE" >&2
    exit 2
  fi
fi

exec "$BINARY" "$@"
