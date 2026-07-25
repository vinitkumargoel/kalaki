#!/usr/bin/env bash
# Kalki style audit — the spacing rule, enforced.
#
#   Scripts/style-audit.sh                  Sources/KalkiKit/Features must name no deprecated
#                                           raw spacing step. Exit 1 on any violation.
#   Scripts/style-audit.sh --summary        Counts only — the migration's progress bar.
#   Scripts/style-audit.sh --root <path>    Scan another subtree, repository-relative.
#   Scripts/style-audit.sh --help
#
# `Theme.swift` is the only file allowed to write a colour literal, and it is now the only file
# allowed to name a raw spacing step. The dead steps and the replacement for each one are read out
# of Theme.swift at run time, so this script never restates the list and cannot disagree with it.
#
# The audit itself is Sources/KalkiKit/Support/StyleAudit.swift, compiled here on its own rather
# than run through `swift run Kalki --selftest style`. That is deliberate: during a migration the
# feature tree is regularly mid-write and `swift build` is red, which is exactly when someone wants
# to count what is left. A one-file swiftc build takes about a second and depends on nothing.
# (The same code also ships as `--selftest style` cases, for the unattended suite.)
set -euo pipefail
cd "$(dirname "$0")/.."

AUDIT_SOURCE="Sources/KalkiKit/Support/StyleAudit.swift"
HARNESS_SOURCE="Sources/KalkiKit/Support/SelfTest.swift"   # StyleAuditSelfTests needs SelfTestCase
BUILD_DIR=".build/style-audit"
BINARY="$BUILD_DIR/style-audit"

for source in "$AUDIT_SOURCE" "$HARNESS_SOURCE"; do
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
  for source in "$AUDIT_SOURCE" "$HARNESS_SOURCE"; do
    if [[ "$source" -nt "$BINARY" ]]; then needs_build=1; fi
  done
fi

if [[ "$needs_build" == "1" ]]; then
  # A compile failure here is a failure of the audit, not of the tree it audits, so it exits 2
  # (tooling broken) rather than 1 (rule violated) and never reports a misleading "0 violations".
  if ! swiftc -O -D KALKI_STYLE_AUDIT_CLI -o "$BINARY" "$AUDIT_SOURCE" "$HARNESS_SOURCE"; then
    echo "style-audit: could not build the audit from $AUDIT_SOURCE" >&2
    exit 2
  fi
fi

exec "$BINARY" "$@"
