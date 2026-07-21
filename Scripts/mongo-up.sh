#!/usr/bin/env bash
# Mango dev MongoDB servers (no Docker on this machine — plain mongod processes).
#
#   Scripts/mongo-up.sh              start the standalone on 27017
#   Scripts/mongo-up.sh rs           start a 3-node replica set rs0 on 27018/27019/27020
#   Scripts/mongo-up.sh auth         start an --auth server on 27021 (user mango/mango-pw)
#   Scripts/mongo-up.sh status       show what is listening
#   Scripts/mongo-up.sh down         stop everything Mango started
#
# Data lives under ~/.mango-dev so `git clean` can never nuke it.
set -euo pipefail

ROOT="${HOME}/.mango-dev"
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
    echo "==> auth server"
    start_one authsrv 27021
    mongosh --quiet --port 27021 --eval '
      const admin = db.getSiblingDB("admin");
      if (admin.getUser("mango") === null) {
        admin.createUser({user:"mango", pwd:"mango-pw", roles:[{role:"root", db:"admin"}]});
        admin.createUser({user:"reader", pwd:"reader-pw", roles:[{role:"read", db:"shop"}]});
        print("   users created: mango/mango-pw (root), reader/reader-pw (read shop)");
      } else { print("   users already exist"); }'
    echo "   restart with --auth to enforce:"
    echo "   pkill -f 'port 27021'; mongod --dbpath ~/.mango-dev/data/authsrv --port 27021 --auth --fork --logpath ~/.mango-dev/logs/authsrv.log"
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
