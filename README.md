# Kalki

A native macOS MongoDB explorer, written in Swift and SwiftUI.

Kalki manages many saved connections at once, walks connection → database → collection with live
counts and sizes, and gives every collection a full toolset: query bar, Table/JSON/Tree result
views, document CRUD, aggregation pipelines, schema analysis, indexes, validation rules, explain
plans, import/export, server monitoring, and a command palette.

**Everything on screen comes from a live MongoDB server.** There is no mock mode, no placeholder
data and no dead buttons. If a control is visible it works; if it cannot work right now it is
disabled and its tooltip says why.

![Kalki workspace](docs/screenshots/1a-workspace-shell.png)

---

## Requirements

| | |
|---|---|
| macOS | 14.0 (Sonoma) or newer |
| Swift | 5.10+ toolchain (Xcode 15.3+ command line tools, or a standalone toolchain) |
| MongoDB | any server 5.0+ to connect to. For development: `mongod` 7/8 locally (Homebrew: `brew install mongodb-community mongodb-database-tools`) |
| `mongosh` | only needed to run the seed script |

The only runtime dependency is [MongoKitten 7.9](https://github.com/orlandos-nl/MongoKitten), a
pure-Swift MongoDB driver, resolved by SwiftPM. No Xcode project is required.

---

## Quickstart

```bash
git clone <this repo> kalki && cd kalki

# 1. Start the local dev servers (plain mongod processes under ~/.kalki-dev)
Scripts/mongo-up.sh              # standalone on 127.0.0.1:27017
Scripts/mongo-up.sh rs           # optional: 3-node replica set rs0 on 27018/27019/27020
Scripts/mongo-up.sh auth         # optional: --auth server on 27021 (kalki/kalki-pw)
Scripts/mongo-up.sh status       # what is listening right now

# 2. Seed the design-parity dataset (shop / analytics / logs / playground)
SCALE=0.05 Scripts/seed.sh       # ~20 s smoke dataset (orders 60k)
Scripts/seed.sh                  # ~5 min full dataset (orders 1.2M, matches the design)

# 3. Build and run
swift build                      # debug
swift run Kalki                  # launches the welcome window

# 4. Or produce a double-clickable app bundle
Scripts/bundle.sh                # → dist/Kalki.app
open dist/Kalki.app
```

On first launch Kalki shows the welcome window. Press **⌘N**, paste
`mongodb://127.0.0.1:27017`, hit **Test Connection**, then **Save** and **Open**.

Passwords, TLS key passphrases and SSH secrets are stored in the macOS Keychain (service
`com.kalkidb.secrets`), never in the profile file. Profiles, query history and saved queries live in
`~/Library/Application Support/Kalki/`; preferences in `UserDefaults`.

### Scripts

| Script | What it does |
|---|---|
| `Scripts/mongo-up.sh [standalone\|rs\|auth\|status\|down]` | start/stop the local dev servers. Data under `~/.kalki-dev`, so `git clean` can never destroy it. |
| `Scripts/seed.sh [uri]` (env `SCALE`) | idempotent e-commerce dataset: `shop` (carts, customers, inventory, orders, products, reviews + `daily_revenue` view), `analytics` (events + time-series `metrics`), `logs` (capped `app`), `playground` (mixed BSON types, 200-field docs, a ~5 MB monster doc, 40-level nesting, an empty collection). |
| `Scripts/bundle.sh [--out DIR] [--skip-build] [--open]` | release build → `dist/Kalki.app` (Info.plist, generated `AppIcon.icns`, ad-hoc signature). |
| `Scripts/screenshots.sh [--reuse]` | re-render the snapshot set and publish the nine images the README embeds into `docs/screenshots/`. |

---

## Verification

The app is verified by four harnesses. All four are expected to be green before a change lands.

Tests are tiered so the edit loop stays usable. The default run is the fast tier (~50 s, 865 tests,
no mocks — the integration tests still hit the live servers). Two kinds of test are opt-in behind
`KALKI_HEAVY_TESTS=1`: the resilience drills, which start, freeze and `kill -9` their own mongod per
test, and the performance budgets, which page through the 1.2M-document collection and respawn the
built binary. Also opt-in are the XCTest wrappers that re-run a whole self-test or snapshot registry
— those duplicate harnesses 2 and 3 below, so paying for them on every `swift test` is waste, not
safety. Run `Scripts/test.sh all` before a release.

```bash
# 1. Unit + integration tests (integration tests hit the live dev servers)
Scripts/test.sh                   # fast suites — ~50 s, the edit loop
Scripts/test.sh heavy             # resilience drills + performance budgets — minutes
Scripts/test.sh all               # both
Scripts/test.sh DocumentsTests    # one suite
Scripts/test.sh style             # the spacing-token audit — no server, no app build

# 2. Self-tests — each feature end-to-end through its real view models, headless
swift run Kalki --selftest all
swift run Kalki --selftest documents        # one area; exits 1 on any failure

# 3. Snapshots — every designed state rendered to PNG
swift run Kalki --snapshot .artifacts/snapshots

# 4. Smoke — boot the real windows against the live server
KALKI_SMOKE=1 swift run Kalki     # prints SMOKE OK, exits 0

# Release build must be warning-clean
swift build -c release
```

Self-test areas: `all, a11y, aggregation, assist, code-export, connection-edit, connection-manager,
document-crud, documents, explain, harness, import-export, indexes, integration, interaction,
json-tree, live-tail, models, mongo, monitoring, overview, palette, profiler, resilience, schema,
settings, shell, states, table, validation, welcome, workspace`.

`live-tail` and the change-stream half of `mongo` need the `rs0` replica set on 27018/27019/27020;
a standalone server cannot open a change stream at all.

`KALKI_WATCHDOG_SECONDS=<n>` tightens the watchdog that caps every headless mode, so an unattended
run can never wedge.

---

## Screens

The approved visual design is `design/Workspace Explorations.dc.html` (open it in a browser); the
design tokens are tabulated in `PRD.md` §3.1 and implemented once, in
`Sources/KalkiKit/UI/Theme.swift`. The images below are rendered by the snapshot harness and
published by `Scripts/screenshots.sh`, which holds the figure-number → snapshot-case mapping. Refresh
them with that script rather than copying files by hand — a hand-copied set silently went stale.

| Screen | |
|---|---|
| 1a Workspace shell — sidebar, tabs, status bar | ![](docs/screenshots/1a-workspace-shell.png) |
| 1a Query bar + results header + table | ![](docs/screenshots/1a-query-bar-and-results.png) |
| 1a Table view, BSON type colours | ![](docs/screenshots/1a-table-orders.png) |
| 2a Welcome — recent connections | ![](docs/screenshots/2a-welcome-recents.png) |
| 2b Welcome — no connections yet | ![](docs/screenshots/2b-welcome-empty.png) |
| 2c Connection manager | ![](docs/screenshots/2c-connection-manager.png) |
| 2d Edit connection sheet | ![](docs/screenshots/2d-edit-connection-sheet.png) |
| 2e Test connection states | ![](docs/screenshots/2e-test-connection-states.png) |
| 2f Database overview | ![](docs/screenshots/2f-database-overview.png) |

---

## Architecture map

All application code lives in the **KalkiKit** library so that it is testable and
snapshot-renderable off-screen; the `Kalki` executable is a three-line launcher.

```
Package.swift                     SwiftPM: Kalki (executable) + KalkiKit (library) + tests

Sources/Kalki/main.swift          forwards argv to KalkiLauncher.run, nothing else

Sources/KalkiKit/
  Support/                        KalkiLauncher (argv → app | --selftest | --snapshot | smoke),
                                  SelfTest + SnapshotRunner + Smoke harnesses, Registry (wires
                                  every feature's cases), DevServers (live test URIs)
  App/                            KalkiApp, AppDelegate, menu bar, shortcut registry, app actions
  UI/                             Theme.swift — every colour, metric, radius and font token
                                  (PRD §3.1); Components/ — badges, buttons, banners, toasts,
                                  confirm dialogs, skeletons, empty states
  Models/                         ConnectionProfile, MongoURI parser/serialiser, Stores/
                                  (ProfilesStore, KeychainVault, SettingsStore, history)
  Mongo/                          MongoSession, SessionHub, BSONBridge/ — the driver layer.
                                  No SwiftUI import anywhere under here; every call cancellable;
                                  read-only profiles are enforced here, not just in the UI
  Features/
    Welcome/                      2a / 2b welcome window
    Connections/                  2c manager, 2d edit sheet, 2e test-connection
    Workspace/                    1a shell: sidebar tree, tab strip, toolbar, status bar
    Documents/                    query bar + execution, Table / JSON / Tree views, CRUD
    Overview/                     2f database overview
    Aggregation/ Schema/ Indexes/ Validation/ Explain/ ImportExport/ Monitoring/
    Settings/ Palette/

Tests/KalkiKitTests/              XCTest: parsing, BSON conversion, query building, store
                                  persistence, error classification, read-only enforcement,
                                  performance and resilience suites

Scripts/                          mongo-up.sh, seed.sh + seed.js, bundle.sh, test.sh,
                                  screenshots.sh, style-audit.sh
design/                           the approved design document (pixel truth) + its runtime
docs/screenshots/                 the fidelity screenshot set, produced by --snapshot
PRD.md                            normative requirements and design tokens
tasks/                            the task decomposition used to build the app
```

### Conventions worth knowing before you edit

- `@MainActor` on every observable model; all MongoDB I/O is async, off the main thread, and
  cancellable.
- No colour or font literal outside `UI/Theme.swift`. Missing token → add it to `Theme` with the
  PRD §3.1 value.
- No raw spacing step outside `UI/Theme.swift` either. A view asks for the *role* — `Theme.gutter`,
  `Theme.padSheet`, `Theme.gapRow` — never a bare step, so padding stays consistent and a density
  or theme change is a one-file edit. `Scripts/style-audit.sh` enforces this over `Features/`
  (`Scripts/test.sh style` runs the same check); `--summary` prints what is left to migrate.
- No force-unwraps, `try!` or `as!` outside `#Preview` blocks and tests.
- No swallowed errors: every failure reaches a user-visible surface — banner, toast or inline note.
  Burnt orange `#8A3D10` is the error tone; red `#C92C1E` is reserved for destructive intent only.
- Sample data may exist only inside `#Preview` blocks and tests. Never in a shipped code path.
- Every state a feature owns gets a snapshot case; a state with no snapshot counts as not built.

---

## Licence and status

Version 0.1.0. Light theme only. Not yet notarised — `Scripts/bundle.sh` produces an ad-hoc signed
bundle suitable for local use.
