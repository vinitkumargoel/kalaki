# T31 — Live QA, seed data, performance budgets, release readiness

Wave: 3 · Status: TODO · Owner: — · **Serial: final task, after T30**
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
6. **Release readiness**: `swift build -c release` warning-clean; `Scripts/bundle.sh` producing a minimal `Mango.app` bundle (Info.plist, icon, release binary) that launches by double-click; README.md (repo root) quickstart: build, seed, run.

## Acceptance

- All §4 budget numbers recorded and met (or explicitly waived by the user with rationale in the note). §7 checklist 1–5 every box ticked. `Mango.app` runs standalone. Seed + RS scripts re-runnable from scratch on a clean machine.
