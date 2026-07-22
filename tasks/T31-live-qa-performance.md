# T31 — Live QA, seed data, performance budgets, release readiness

Wave: 3 · Status: DONE · Owner: T31 (parts A, B, C) · **Serial: final task, after T30**
PRD: §4 budgets, §7 acceptance, NFR-1/3, IMPEX (round-trip), design fidelity
Owns: `Scripts/`, fixes anywhere

## Build / verify

1. **`Scripts/seed.sh`** (+ `seed.js` for mongosh): reproducible e-commerce dataset mirroring the design — `shop` (carts 12k, customers 88k, inventory 4k, **orders 1.2M** with the design's exact shape: `_id, status, total Decimal128, items[], customer{name,email,tier,address{5}}, placedAt, paid, coupon nullable`, plus indexes incl. one unused; `daily_revenue` view), `analytics`, `logs` (capped), one time-series collection, one collection with heterogeneous/mixed types + 5 MB monster doc + 200-field doc for stress. Idempotent (`--drop` flag). Document it in `tasks/README.md`.
2. **Design fidelity pass**: side-by-side the running app vs `design/Workspace Explorations.dc.html` for 1a, 2a, 2b, 2c, 2d, 2e, 2f with the seed data (which reproduces the design's numbers closely). Fix deviations in spacing/color/type (tokens first). Capture screenshots into `docs/screenshots/` for the record.
3. **Performance budgets** (PRD §4 — measure, don't eyeball; use Instruments/os_signpost and record numbers in the completion note):
   - cold `swift run` → welcome < 1 s · idle RAM one connection < 150 MB · orders (1.2M) first page < 500 ms after connect · 60 fps table scroll · sidebar expand 200-coll DB < 200 ms post-data · palette open < 100 ms · no poll < 2 s.
   - Fix hot spots found (typical suspects: column-union over huge pages, AttributedString rebuilds in JSON view, stats fan-out on expand — batch/parallelize with TaskGroup, cache).
4. **Resilience drills** (NFR-3): kill -9 mongod mid-query/mid-import/mid-index-build; laptop-sleep during connection; 30 rapid tab open/close cycles; two windows on one connection mutating the same doc. No crashes, no leaked cursors (verify server-side `serverStatus().metrics.cursor.open`), states per PRD.
5. **Full §7 acceptance run** against BOTH: local Docker seed AND a real replica set (spin 3-node local RS via docker compose in `Scripts/rs-up.sh` — hello must report members; test-connection pill must show `rs0 (3 members)`).
6. **Release readiness**: `swift build -c release` warning-clean; `Scripts/bundle.sh` producing a minimal `Kalaki.app` bundle (Info.plist, icon, release binary) that launches by double-click; README.md (repo root) quickstart: build, seed, run.

## Acceptance

- All §4 budget numbers recorded and met (or explicitly waived by the user with rationale in the note). §7 checklist 1–5 every box ticked. `Kalaki.app` runs standalone. Seed + RS scripts re-runnable from scratch on a clean machine.

## Completion note — part C (steps 2 and 6) · Status: DONE

Steps 2 and 6 shipped. Fidelity: rendered all 378 snapshots and compared 1a/2a–2f against
`design/Workspace Explorations.dc.html`; every `UI/Theme.swift` colour and metric token matches PRD
§3.1 and the design CSS byte-for-byte (accent, tints, env badges, BSON colours, 232/48/34/28/26/24
metrics, 6/8/11/12 radii, 680×470 / 880×580 / 1240×760 window sizes) — no token edits were needed.
Packaging: `Scripts/bundle.sh` builds `dist/Kalaki.app` (Info.plist with `app.kalaki.Kalaki`, 0.1.0,
`LSMinimumSystemVersion` 14.0, `AppIcon.icns` drawn from the design accent mark, release binary,
ad-hoc signature); verified it launches by double-click and quits cleanly. `swift build -c release`
is warning-clean. Repo-root `README.md` and `docs/screenshots/` (nine named fidelity screens) added.
Steps 1, 3, 4, 5 belong to the other T31 parts.

## Completion note — T31 part A (step 3, performance budgets)

Every PRD §4 budget is now measured, not eyeballed, by `Tests/KalakiKitTests/PerformanceTests.swift`
(`DispatchTime`/`mach_absolute_time` timing, `os_signpost` intervals on `dev.kalaki.perf` so the same
run re-takes under Instruments, `task_info(TASK_VM_INFO).phys_footprint` for memory). Measured on a
debug build against the live seeded server: cold launch → welcome window 335 ms (budget 1 s) · idle
RAM one live connection 8.8 MB (150 MB) · `shop.orders` first page after connect 8.4 ms (500 ms) ·
worst table-scroll frame on a 201-column × 200-row live page 2.4 ms (16.6 ms) · sidebar expand of the
200-collection `kalaki_perf_200` 0.07 ms after data arrives, 184 ms for the server round trip (200 ms)
· palette open with 2 000 namespaces 0.01 ms (100 ms) · fastest server-touching polling loop 2.0 s.
Four hot spots were found and fixed: the per-page column union was recomputed on every scroll frame
(memoised in `DocumentsModel.columns` / `DocumentsTableModel`, 110 ms → 1.8 ms median frame); the
cell cache re-walked each 200-field BSON document once per cell (`TableCellCache` now scans a row
once, worst frame 58.8 ms → 2.4 ms); the `$collStats` expand fan-out was 8-wide (now 24,
1 019 ms → 184 ms for 200 collections); and two server polls ran faster than the 2 s floor
(`IndexesModel` index-build watch 0.9 s, `MongoSession.cloneCollection` progress 0.5 s — both 2 s).
Scratch databases `kalaki_perf_200` and `kalaki_perf_wide` are created and dropped by the tests.

## Completion note — T31 part B (step 4, resilience drills) · Status: DONE

Drills run for real, not simulated: `Tests/KalakiKitTests/ResilienceTests.swift` starts, freezes,
`kill -9`s and restarts its **own** mongod on 27097 (the shared 27017/27018-20/27021 servers are
never killed), and steps down the real `rs0` primary. Ten cases, all green from a cold start:
`kill -9` mid-query / mid-import / mid-index-build, `SIGSTOP` laptop-sleep, 30 rapid tab cycles
(shell + 30 live `DocumentsModel` start/stop cycles), two windows mutating one document,
cursor-leak accounting via `serverStatus().metrics.cursor.open.total`, and `rs.stepDown`.

Three real defects were found and fixed, each with a regression guard in
`Sources/KalakiKit/Features/Resilience/ResilienceSelfTests.swift` (area `resilience`):
1. `withDeadline` never bounded the wall clock — a task group implicitly awaits its uncancellable
   NIO child, so a 2 000 ms budget surfaced after **39.96 s** on a frozen server. Rewritten around
   a single-shot continuation; now 2.1 s. This is what makes "every server call is cancellable" true.
2. `MongoError(.queryFailure, reason: .connectionClosed)` classified as `.server`, so CONN-7 never
   reconnected after a `kill -9` and the sidebar dot stayed green over a dead server. Now `.network`.
3. `drain` killed its cursor only on the happy path — one leaked server-side cursor per cancelled
   query. Kill now runs on every exit path, from a detached task (so cancellation cannot skip it),
   and `teardownCluster()` waits for in-flight kills before closing the sockets.

Registration for the integrator: add `+ ResilienceSelfTests.cases` to `Registry.selfTests`.
No snapshot cases — this part owns no new UI states.
