#!/usr/bin/env bash
# Seed the Kalaki dev dataset. Idempotent — drops and recreates shop/analytics/logs/playground.
#
#   Scripts/seed.sh                 full design-parity dataset (orders 1.2M, ~5 min)
#   SCALE=0.05 Scripts/seed.sh      fast smoke dataset (orders 60k, ~20 s)
#   Scripts/seed.sh mongodb://...   seed a different server
set -euo pipefail
URI="${1:-mongodb://127.0.0.1:27017}"
export SCALE="${SCALE:-1}"
echo "==> seeding $URI at SCALE=$SCALE"
exec mongosh "$URI" --quiet "$(dirname "$0")/seed.js"
