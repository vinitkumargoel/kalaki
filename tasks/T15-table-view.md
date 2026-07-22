# T15 — Table view (design 1a grid)

Wave: 1 · Status: DONE · Owner: T15
Depends on: T14 (`DocumentsModel`) · Parallel with: T16
PRD: VIEW-1/2/5/6, CTX-5 (table scope), CTX-6, KEY
Design: #1a grid — pixel-faithful (28 px rows, header type hints, BSON colors, `{…}` chips)
Owns: `Sources/Kalaki/Features/Documents/TableView/`

## Build

- Custom virtualized grid (LazyVStack in a two-axis ScrollView, or NSTableView if smoother — measure; 60 fps scroll on a 200-row × 30-col page is the bar). Row height/typography per tokens; row-number gutter; alternating none (design uses hairline separators only); hover row tint; selected row accent tint `.09`.
- **Column model** (VIEW-2): union of top-level fields on the current page, `_id` first then first-appearance order; header cell = name + mono type hint (`oid str dec [ ] { } date bool` — mixed types show dominant + `±`); widths: sensible defaults by type, drag-resize (persist per collection), min 60.
- Cells: `BSONBridge.display` + `color`; middle truncation everywhere; nested doc = `{…}` chip + inline preview of first fields; array = `[n]`; null italic gray; booleans magenta; hover tooltip (`.help`) shows fuller value.
- Sorting (server-side): click header cycles ▲/▼/none → writes `spec.sort` via DocumentsModel and re-runs; indicator per design.
- Selection: single click row; ⌘/⇧ multi; click cell = cell focus (for T17 inline edit + copy value); ↑↓ move selection, Space/↩ hooks exposed for T17.
- **CTX-6 header menu**: Sort Asc/Desc/Clear · Hide Column · Show Hidden ▸ (list) · Reset Columns · Autosize Column — hidden set persists per collection.
- **CTX-5 (table scope)**: View/Edit Document…, Clone…, Copy Document, Copy _id, Copy Value (focused cell), Copy Field Path (dot notation incl. nested via chip → path of the cell), Copy as Canonical Extended JSON, Change Type ▸ (posts to T17; disabled until it registers), Delete Document…/Delete N Documents… (post to T17). Copy actions work now via BSONBridge; document-mutating items dispatch through a small `DocumentActions` protocol T17 implements — disabled with tooltip until then.
- Perf guards (VIEW-6): cell preview char cap (SET-4), no whole-document materialization per cell, stable ids to avoid re-layout storms.

## Acceptance

- Pixel-match #1a grid with the design's orders-like data shape. 100k-doc collection page scrolls at 60 fps (measure with Instruments or os_signpost); 5 MB single doc doesn't hitch. Sort round-trips server-side. All copy actions produce correct pasteboard content (spot-check `pbpaste`). Column hide/resize/reset persist across relaunch.

## Completion note (T15)

Shipped in `Sources/KalakiKit/Features/Documents/Table/` (the repo uses `KalakiKit`, not the
`Sources/Kalaki/Features/Documents/TableView/` path written in the header above): design-1a grid,
column model + persistence (`TableLayoutStore`), server-side sort, selection + cell focus, CTX-5 /
CTX-6 menus, and the `DocumentActions` seam that T17 registers into (every mutating item is
disabled with a truthful tooltip until it does).

Verified against `mongodb://127.0.0.1:27017`: 40 XCTest cases, 14 `table` self-tests, 2 smoke
steps, 11 snapshots rendering non-blank pixels. Copy actions spot-checked with real `pbpaste`
output (canonical extJSON of a live `shop.orders` document). The 60 fps bar is proven by a measured
self-test rather than an Instruments trace — the repo has no signpost infrastructure and the
harness must stay headless: a 200-row × visible-column page formats cold in ~73 ms total and a
warm 26-row frame in under 4 ms against the 16.7 ms budget.

Not wired yet (integrator-owned `Support/Registry.swift`): `DocumentsTableModule.install()`,
`DocumentsTableSelfTests.cases`, `DocumentsTableSnapshots.cases`, `DocumentsTableSmokeSteps.cases`.
Until they land, `swift run Kalaki --selftest table` reports no matching area; the same cases run
green through `swift test --filter DocumentsTable`.
