#!/usr/bin/env bash
# Kalaki test runner.
#
#   Scripts/test.sh          fast suites — the default edit → test loop
#   Scripts/test.sh heavy    resilience drills + performance budgets only (minutes)
#   Scripts/test.sh all      everything
#   Scripts/test.sh <Suite>  one suite, e.g. Scripts/test.sh MongoTests
#
# The heavy suites start/freeze/kill their own mongod and page through the 1.2M-document
# shop.orders collection, so they are opt-in via KALAKI_HEAVY_TESTS=1 (see TestSupport.swift).
# Everything still runs against the live dev servers — there are no mocks in this suite.
set -euo pipefail
cd "$(dirname "$0")/.."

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
    KALAKI_HEAVY_TESTS=1 swift test --filter ResilienceTests
    KALAKI_HEAVY_TESTS=1 swift test --filter PerformanceTests
    ;;
  all)
    echo "==> everything, including heavy suites"
    KALAKI_HEAVY_TESTS=1 exec swift test "${@:2}"
    ;;
  *)
    exec swift test --filter "$1" "${@:2}"
    ;;
esac
