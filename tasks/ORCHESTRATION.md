# ORCHESTRATION — rules for this automated build run (overrides README where they differ)

You are one agent in a multi-agent build of Kalaki. Read `../PRD.md`, `README.md`, and your task file.
This file wins on any conflict about *process*. The PRD still wins on *requirements*.

## 1. Working tree — no worktrees, no branches, no git

- Everyone works directly in `/Users/homepc/Official/work/antigravity/mongo_swift` on `main`.
- **Never run any `git` command.** No add, commit, branch, stash, checkout, clean. The orchestrator commits between waves. A stray `git checkout`/`clean` would destroy sibling agents' work.
- Other agents are editing other directories **at the same time as you**. Only create/edit files inside the directories your task file lists under `Owns`. Never edit, move, or delete a file you do not own — if you need a change there, put it in your completion report as a `handoff`.

## 2. Package layout (CHANGED from README §Shared contracts — use this)

All app code is a **library** so it is testable and snapshot-renderable; the executable is a 3-line launcher.

```
Sources/Kalaki/main.swift          thin launcher            (T00)
Sources/KalakiKit/
  Support/                        Launcher, SelfTest, SnapshotRunner, Registry   (T00)
  App/        KalakiApp.swift, AppDelegate.swift, MenuCommands.swift, Shortcuts   (T01)
  UI/         Theme.swift, Components/                                           (T01)
  Models/     ConnectionProfile.swift, Stores/, MongoURI.swift                   (T02)
  Mongo/      MongoSession.swift, SessionHub.swift, BSONBridge/                  (T03)
  Features/   Welcome/ Connections/ Workspace/ Documents/ Overview/ Aggregation/
              Schema/ Indexes/ Validation/ Explain/ ImportExport/ Monitoring/
              Settings/ Palette/                                                 (T10+)
Tests/KalakiKitTests/<Area>Tests.swift
```

Everywhere the README or a task file says `Sources/Kalaki/X/`, read it as `Sources/KalakiKit/X/`.
Only `KalakiLauncher` needs to be `public`; everything else stays internal (`@testable import KalakiKit` reaches it).
**Only T00 may edit `Package.swift`.** Need a dependency? You may not add one — report it as a `blocker`.

## 3. Building while siblings are writing

- Build with `swift build 2>&1 | tail -40` from the repo root. The shared `.build` lock serialises concurrent builds — waiting is normal, do not pass `--scratch-path`.
- **You will see compile errors in files you do not own.** That is expected: a sibling is mid-write. Filter for your own: `swift build 2>&1 | grep -E 'Sources/KalakiKit/(YourDir)/'`. Fix only yours. Never "fix" a sibling's file by deleting or stubbing it.
- If a sibling's *type contract* is missing and blocks you, code against the contract in `README.md` §Shared contracts and move on — the wave integrator resolves it.
- Your wave ends with an integrator agent who makes the whole package green. Your job is that **your files are correct**, not that the whole repo builds.

## 4. Verification is mandatory — four harnesses (T00 builds them, everyone feeds them)

A GUI app is being built unattended, so "I wrote it and it looks right" is not evidence. Every task must add:

1. **Unit / integration tests** — `Tests/KalakiKitTests/<YourArea>Tests.swift`, run with
   `swift test --filter <YourArea>`. Integration tests hit the live servers below. Test real behaviour (parsing, BSON conversion, query building, store persistence, error classification, read-only enforcement), not mocks.
2. **Self-tests** — a `SelfTestCase` list in `Features/<You>/<You>SelfTests.swift` (or `Mongo/…`), exercising your feature end-to-end against a live server through the real view models. Run: `swift run Kalaki --selftest <area>`; must exit 0.
3. **Snapshots** — a `SnapshotCase` list in `Features/<You>/<You>Snapshots.swift` rendering **every state your task owns** (empty, loading, loaded, error, warning, success, read-only, PROD, destructive dialog, each context menu open where renderable). Run: `swift run Kalaki --snapshot .artifacts/snapshots`. A state with no snapshot counts as not built. Name files `<area>-<state>.png`.
4. **Smoke** — the app must boot: `KALAKI_SMOKE=1 swift run Kalaki` opens the real windows, runs registered smoke steps, prints `SMOKE OK`, exits 0.

Registration: declare your cases in **your own file**. Do **not** edit `Support/Registry.swift` — list your registration symbols in your completion report and the integrator wires them.

Before you report DONE you must have run, and pasted the real output of:
`swift build` (your files clean) · `swift test --filter <YourArea>` · `swift run Kalaki --selftest <area>` · snapshot render.
Never claim a command passed without running it. If something fails and you cannot fix it, say so plainly in `knownIssues` — an honest red is worth more than a fake green.

## 5. Live servers (already running — do not start/stop/wipe them)

| Purpose | URI | Notes |
|---|---|---|
| Main dev server | `mongodb://127.0.0.1:27017` | seeded: `shop` (orders 1.2M, customers 88k, carts 12k, inventory 4k, reviews w/ validator, `daily_revenue` view), `analytics` (events + time-series `metrics`), `logs` (capped `app`), `playground` (`mixed_types` all BSON types, `wide_docs` 200 fields, `monster` ~5 MB doc, `deep_nesting` 40 levels, `empty_collection`) |
| Replica set `rs0` | `mongodb://127.0.0.1:27018,127.0.0.1:27019,127.0.0.1:27020/?replicaSet=rs0` | for topology/hello/member states |
| Auth enforced | `mongodb://kalaki:kalaki-pw@127.0.0.1:27021/?authSource=admin` | root user. `reader`/`reader-pw` = read-only on `shop`. No creds → auth error (test CONN-5 classification) |
| Failure cases | `mongodb://127.0.0.1:27099` conn-refused · `mongodb://10.255.255.1:27017` timeout · `mongodb://nope.invalid:27017` DNS | |

`Scripts/mongo-up.sh [standalone|rs|auth|status|down]`, `Scripts/seed.sh` (`SCALE=0.05` for a fast reseed).
**Never mutate `shop`/`analytics`/`logs` structurally** — other agents depend on those counts. Do write tests in your own scratch DB: name it `kalaki_test_<yourtask>` and drop it when done. `playground` is shared read-mostly.
The user's home-server MongoDB is **production — never touch it**.

## 6. Hard rules (checked by the audit wave; violations are defects)

- **No mock app.** Every rendered value comes from a live MongoDB call. Sample/fixture data may exist only inside `#Preview` and tests.
- No `TODO`, `FIXME`, `coming soon`, `placeholder`, `Lorem`, or dead controls in shipped code. A control either works or is `.disabled(true)` with a truthful `.help()` explaining why.
- No inline hex colours/fonts outside `UI/Theme.swift`. Missing token → add it to Theme with the PRD §3.1 value.
- No force-unwraps / `try!` / `as!` outside `#Preview` and tests. No `fatalError` on a recoverable path.
- Never `print`-and-swallow an error: every failure reaches a STATE-3 surface (banner / toast / inline). Burnt orange for errors; red only for destructive intent.
- `@MainActor` on all ObservableObjects; no SwiftUI import anywhere under `Mongo/`; every server call cancellable.
- Every icon-only control gets `.help()` + `.accessibilityLabel`. Shortcut hints must match a real registered shortcut.
- Warning-clean build. Swift 5 language mode.

## 7. Completion report (your final message = JSON matching the schema you were given)

Also update your task file header to `Status: DONE · Owner: <task id>` and append a 3–6 line completion note
(what shipped, PRD IDs covered, registration symbols, anything handed off).
