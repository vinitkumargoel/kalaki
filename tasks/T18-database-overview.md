# T18 — Database overview tab (design 2f)

Wave: 1 · Status: DONE · Owner: T18
Depends on: T13 · Parallel with: T14–T17
PRD: DBOV-1..6, CTX-9, STATE-1/2/4/7, KEY (⌘⇧N)
Design: #2f — pixel-faithful
Owns: `Sources/Kalaki/Features/Overview/`

## Build

- Registers `TabKind.overview` content with T13. Opens on DB click / CTX-2 "Open Overview".
- Header row (48 pt): db name bold, mono summary `6 collections · 1 view · 1.57M docs · 1.24 GB data · 216 MB indexes` (aggregated from live `listCollections` stats + dbStats), right: accent `＋ New Collection ⌘⇧N`, ⟳.
- Staleness row (DBOV-2 / STATE-7): `Stats refreshed 4 min ago — refresh` with live-updating relative time; refresh re-pulls stats (skeleton only on first load; subsequent refreshes update in place with a brief spinner).
- Stats table per design grid (`1fr 120 110 100 100 80 100 90`): name (+VIEW badge), documents, avg. doc, data, storage, indexes, index size — human-readable formatter (`1,248,003`, `1.6 KB`, `812 MB`); mono right-aligned numerics; click-to-sort any column ▲/▼ (client-side; name default asc); hover reveals `Open` + `⋯` (also full CTX-9 context menu = CTX-3 subset: Open, Open Aggregation/Schema/Indexes/Validation, Rename…, Clone…, Copy Name/Namespace, Export…/Import… (T24 slots), Delete All Documents…, Drop…). Views: no stats (— per design), view-specific menu.
- Row double-click / Open → Documents tab (T13 routing).
- **Create Collection sheet** (DBOV-4): name (validated: no `$`, not empty); options disclosure: capped (size bytes / max docs), time series (timeField required, metaField, granularity), clustered index toggle, collation picker (locale + case-insensitive shortcut), validator seed (BSONEditor, optional). Creates live; appears in table + sidebar immediately; success toast. If T13 already built a minimal version for CTX-2, replace it with this one (coordinate).
- **Drop / rename / clone** (DBOV-5): drop = type-name-to-confirm when docs > 10k else standard destructive; rename with target-exists validation; clone via session `cloneCollection` with determinate progress toast (doc count basis) + cancel.
- Empty database state (DBOV-6/STATE-1): icon + "No collections in `shop`" + New Collection CTA.

## Acceptance

- Pixel-match #2f incl. hover-row actions. Numbers cross-check `mongosh db.stats()`/`$collStats` exactly (same units). Create a time-series and a capped collection successfully (verify server-side options); drop >10k-doc collection demands typed name; clone shows real progress on a 100k collection and lands with matching counts; sort on every column correct with mixed sizes.

## Completion note (T18)

Shipped in `Sources/KalakiKit/Features/Overview/` (8 files) plus `Tests/KalakiKitTests/OverviewTests.swift`.
Header totals are summed from live `$collStats` (storageStats + count) per collection — `MongoSession`
exposes no `dbStats`, so the self-tests cross-check the sums against a raw `dbStats` command and against
`mongosh db.stats()` on `shop`. Create / rename / clone / delete-all / drop all run against the server;
the >10k-doc drop demands a typed name, PROD adds confirmation weight, and read-only profiles are refused
at the service layer. Verified: 19/19 `overview` self-test cases, 20 snapshot PNGs, 2 smoke steps and the
`OverviewTests` XCTest suite, all against `mongodb://127.0.0.1:27017`.

Integrator wiring still required in `Support/Registry.swift` (not owned by T18): add
`OverviewSelfTests.cases`, `OverviewSnapshots.cases`, `OverviewSmokeSteps.cases` and call
`OverviewModule.install()`. Until then `swift run Kalaki --selftest overview` reports "no cases match".
Handoff to T13: `WorkspaceView`'s `.newCollection` sheet should swap `NewCollectionSheet` for
`CreateCollectionSheet` (identical `(String, CreateCollectionOptions) -> Void` closure) so ⌘⇧N opens the
full DBOV-4 sheet.
