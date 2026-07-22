#!/usr/bin/env bash
# Kalaki dev MongoDB servers (no Docker on this machine — plain mongod processes).
#
#   Scripts/mongo-up.sh              start the standalone on 27017
#   Scripts/mongo-up.sh rs           start a 3-node replica set rs0 on 27018/27019/27020
#   Scripts/mongo-up.sh auth         start an --auth server on 27021 (user kalaki/kalaki-pw)
#   Scripts/mongo-up.sh status       show what is listening
#   Scripts/mongo-up.sh down         stop everything Kalaki started
#
# Data lives under ~/.kalaki-dev so `git clean` can never nuke it.
set -euo pipefail

ROOT="${HOME}/.kalaki-dev"
MONGOD="$(command -v mongod || echo /opt/homebrew/bin/mongod)"
mkdir -p "$ROOT/logs"

start_one() { # name port extra-args...
  local name="$1" port="$2"; shift 2
  mkdir -p "$ROOT/data/$name"
  if lsof -nP -iTCP:"$port" -sTCP:LISTEN >/dev/null 2>&1; then
    echo "   $name already listening on $port"
    return 0
  fi
  "$MONGOD" --dbpath "$ROOT/data/$name" --port "$port" --bind_ip 127.0.0.1 \
            --logpath "$ROOT/logs/$name.log" --fork "$@" >/dev/null
  echo "   $name up on 127.0.0.1:$port"
}

case "${1:-standalone}" in
  standalone)
    echo "==> standalone"
    start_one standalone 27017
    ;;
  rs)
    echo "==> replica set rs0"
    start_one rs0-a 27018 --replSet rs0
    start_one rs0-b 27019 --replSet rs0
    start_one rs0-c 27020 --replSet rs0
    sleep 1
    mongosh --quiet --port 27018 --eval '
      try { rs.status(); print("   rs0 already initiated"); }
      catch (e) {
        rs.initiate({_id:"rs0",members:[{_id:0,host:"127.0.0.1:27018"},{_id:1,host:"127.0.0.1:27019"},{_id:2,host:"127.0.0.1:27020"}]});
        print("   rs0 initiated");
      }'
    echo "   uri: mongodb://127.0.0.1:27018,127.0.0.1:27019,127.0.0.1:27020/?replicaSet=rs0"
    ;;
  auth)
    # Auth MUST end up enforced: the CONN-5 classification tests assert that an
    # unauthenticated connection is rejected. Leaving this server open makes every one of
    # those tests fail — two of them only after a 30 s / 40 s timeout — so this branch
    # provisions users on a temporary open instance and then always restarts with --auth.
    echo "==> auth server (enforced)"
    stop_auth() { pkill -f "dbpath ${ROOT}/data/authsrv" >/dev/null 2>&1 || true; sleep 1; }

    stop_auth
    mkdir -p "$ROOT/data/authsrv"
    "$MONGOD" --dbpath "$ROOT/data/authsrv" --port 27021 --bind_ip 127.0.0.1 \
              --logpath "$ROOT/logs/authsrv-provision.log" --fork >/dev/null
    mongosh --quiet --port 27021 --eval '
      const admin = db.getSiblingDB("admin");
      if (admin.getUser("kalaki") === null) {
        admin.createUser({user:"kalaki", pwd:"kalaki-pw", roles:[{role:"root", db:"admin"}]});
        print("   created kalaki/kalaki-pw (root)");
      }
      if (admin.getUser("reader") === null) {
        admin.createUser({user:"reader", pwd:"reader-pw", roles:[{role:"read", db:"shop"}]});
        print("   created reader/reader-pw (read on shop)");
      }
      // The auth instance is a permissions fixture, not a data fixture: tests assert it
      // carries no seed data. Clear anything a previous run left behind.
      ["shop","analytics","logs","playground"].forEach(function (n) {
        const d = db.getSiblingDB(n);
        if (d.getCollectionNames().length > 0) { d.dropDatabase(); print("   cleared stray " + n); }
      });'
    stop_auth

    "$MONGOD" --dbpath "$ROOT/data/authsrv" --port 27021 --bind_ip 127.0.0.1 \
              --logpath "$ROOT/logs/authsrv.log" --auth --fork >/dev/null
    sleep 1

    # Prove enforcement rather than assuming it — this is the check whose absence broke the suite.
    if mongosh --quiet --port 27021 --eval 'db.getSiblingDB("shop").orders.countDocuments({})' >/dev/null 2>&1; then
      echo "   ERROR: 27021 still accepts unauthenticated reads — auth is NOT enforced" >&2
      exit 1
    fi
    if ! mongosh "mongodb://kalaki:kalaki-pw@127.0.0.1:27021/?authSource=admin" --quiet \
                 --eval 'db.adminCommand({hello:1}).ok' >/dev/null 2>&1; then
      echo "   ERROR: 27021 rejects the kalaki root user" >&2
      exit 1
    fi
    echo "   authsrv up on 127.0.0.1:27021 — auth enforced (verified both ways)"
    ;;
  status)
    for p in 27017 27018 27019 27020 27021; do
      if lsof -nP -iTCP:"$p" -sTCP:LISTEN >/dev/null 2>&1; then echo "   $p LISTEN"; else echo "   $p -"; fi
    done
    ;;
  down)
    pkill -f "dbpath ${ROOT}/data" && echo "   stopped" || echo "   nothing running"
    ;;
  *)
    echo "usage: $0 [standalone|rs|auth|status|down]" >&2; exit 2 ;;
esac
