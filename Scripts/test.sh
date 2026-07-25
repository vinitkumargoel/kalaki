#!/usr/bin/env bash
# Kalki test runner.
#
#   Scripts/test.sh          fast suites — the default edit → test loop
#   Scripts/test.sh heavy    resilience drills + performance budgets only (minutes)
#   Scripts/test.sh all      everything
#   Scripts/test.sh style    the spacing-token audit (no server, no app build)
#   Scripts/test.sh <Suite>  one suite, e.g. Scripts/test.sh MongoTests
#
# The heavy suites start/freeze/kill their own mongod and page through the 1.2M-document
# shop.orders collection, so they are opt-in via KALKI_HEAVY_TESTS=1 (see TestSupport.swift).
# Everything still runs against the live dev servers — there are no mocks in this suite.
set -euo pipefail
cd "$(dirname "$0")/.."

# The style audit is pure text analysis, so it runs before the dev-server check and is not folded
# into `fast` or `all`: while Features/ is mid-migration it fails by design, and a rule that reds
# out everyone else's edit → test loop is a rule people learn to route around.
if [[ "${1:-fast}" == "style" ]]; then
  exec Scripts/style-audit.sh "${@:2}"
fi

if ! lsof -nP -iTCP:27017 -sTCP:LISTEN >/dev/null 2>&1; then
  echo "==> dev server not listening on 27017 — starting it" >&2
  Scripts/mongo-up.sh standalone
fi

case "${1:-fast}" in
  fast)
    echo "==> fast suites (heavy suites skipped — Scripts/test.sh heavy runs those)"
    exec swift test "${@:2}"
    ;;
  heavy)
    echo "==> heavy suites: ResilienceTests + PerformanceTests"
    KALKI_HEAVY_TESTS=1 swift test --filter ResilienceTests
    KALKI_HEAVY_TESTS=1 swift test --filter PerformanceTests
    ;;
  all)
    echo "==> everything, including heavy suites"
    KALKI_HEAVY_TESTS=1 exec swift test "${@:2}"
    ;;
  *)
    exec swift test --filter "$1" "${@:2}"
    ;;
esac
