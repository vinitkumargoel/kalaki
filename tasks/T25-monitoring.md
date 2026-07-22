# T25 — Server monitoring tab

Wave: 2 · Status: DONE · Owner: T25
Depends on: T13 · Parallel with: T20–T24, T26, T27
PRD: MON-1/2/3, STATE-1/2/4, design language
Owns: `Sources/Kalaki/Features/Monitoring/`

## Build

- Registers `TabKind.monitoring` (per connection); opened from CTX-1 / palette / Go menu.
- **Info card** (MON-1): version, host(s), topology — standalone | replica set name with member list (state chips: PRIMARY green-tinted, SECONDARY neutral, others amber) | sharded (mongos); uptime humanized; from `serverInfo()`.
- **Live charts** (MON-2): four sparkline cards — opcounters/sec (delta of serverStatus counters), connections (current/available), memory resident MB, network in/out KB-s. 2 s poll **only while the tab is visible and window key** (pause otherwise — NFR energy); 5-min ring buffer; pause/resume button; current value large + mono, sparkline in accent; axis-less minimal style per design language (mono labels, hairline baselines).
- **Current operations** (MON-3): table (28 px rows): opid, type chip, namespace mono, running secs (live), client/appName, command summary (truncated, tooltip full); auto-refresh with the same poll; filter field (namespace/op type); "only active > 1 s" toggle.
- **Kill Operation**: row action + context menu → ConfirmCenter destructive (prodWeight on prod) → `killOp`; success/failure toast; row disappears on next poll. Blocked on read-only profiles (tooltip).
- States: unsupported permissions (e.g. no clusterMonitor role) → STATE-3 permission panel explaining the required role per section, rest of tab still works; standalone server → replica-set card shows "Standalone" cleanly; no running ops → EmptyState (STATE-1).

## Acceptance

- Against Docker: charts move under load (generate with a mongosh loop); numbers cross-check `db.serverStatus()`; a long-running `$where`-sleep query appears in current ops within one poll and Kill actually terminates it (client sees the interrupt error); poll provably stops when the tab is hidden (log/Instruments); permission-denied path verified against a restricted user.

## Completion note (T25)

Shipped 13 files under `Sources/KalakiKit/Features/Monitoring/` plus `Tests/KalakiKitTests/MonitoringTests.swift`.
MON-1 info card (`hello`+`buildInfo`+`serverStatus`, standalone/replica-set/sharded, PRIMARY/SECONDARY/other state chips, humanised uptime), MON-2 four sparkline cards derived from real `serverStatus` counter deltas on a hard 2 s floor with a 300 s ring buffer that runs **only** while the tab is visible **and** the window is key (`pollCount` is the observable proof), MON-3 `$currentOp` table (28 px rows, filter field, "only active > 1 s") with Kill Operation behind a `ConfirmCenter.destructive` + prodWeight, read-only blocked at both the UI gate and `MongoSession.killOp`, and STATE-3 per-section permission panels naming `clusterMonitor`/`inprog`.
Verified live: 15/15 `swift test --filter MonitoringTests`, 11/11 `MonitoringSelfTests` cases against 27017/27018-20/27021 (including a real `$where` scan of `shop.orders` from a second connection that is observed in `$currentOp` and then killed, with the killed client reporting "operation was interrupted"), and 19 snapshot PNGs written to `.artifacts/snapshots/`.
Handoffs: (1) integrator must add `+ MonitoringSelfTests.cases` / `+ MonitoringSnapshots.cases` / `+ MonitoringSmokeSteps.cases` to `Support/Registry.swift` and `MonitoringModule.install()` to `KalakiModules.installAll()`; (2) T03 should add a `command` summary field to `CurrentOperation` (parsed from `$currentOp`'s `command` document) — the OPERATION column currently synthesises `op + ns` because the service layer does not surface it and `Mongo/` is not T25-owned.
