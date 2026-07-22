# T22 — Indexes tab

Wave: 2 · Status: DONE · Owner: T22
Depends on: T13 · Parallel with: T20, T21, T23–T27
PRD: IDX-1..3, STATE-1/2/4, design language (table styled like #2f)
Owns: `Sources/Kalaki/Features/Indexes/`

## Build

- Registers `TabKind.indexes`; opened from CTX-3 / palette.
- **Table** (IDX-1, #2f-style grid): name (mono), key spec (`placedAt ↓ · status ↑` mono with arrows; text/geo/hashed/wildcard rendered by kind), type chip, size, usage ops count + since (from `$indexStats`), properties chips (UNIQUE / TTL 3600s / PARTIAL / SPARSE / HIDDEN / CASE-INS); `_id_` row present but drop/hide disabled with tooltip. Header: `＋ New Index`, ⟳; footer summary `6 indexes · 148 MB`.
- **Create Index sheet** (IDX-2): field rows (name autocomplete from SchemaCache if present + direction toggle ↑/↓, reorderable, add/remove) or special type selector (text/2dsphere/hashed/wildcard with pattern); options: unique, TTL seconds (numeric, only when single date field), partial filter (BSONEditor), collation case-insensitive shortcut + full collation disclosure, sparse, hidden, name auto-generated but editable. Create → progress (build happens server-side; poll `currentOp` for index build on big collections, else immediate) → success toast + refresh. Server errors verbatim in sheet (burnt orange, e.g. duplicate key on unique).
- **IDX-3**: Drop Index (destructive confirm, prodWeight on prod); Hide/Unhide via collMod (confirm explaining planner impact). Context menu on rows: Copy Key Spec (mongosh `createIndex` command), Drop…, Hide/Unhide.
- Empty state: only `_id` → EmptyState "Only the default index" + New Index CTA (STATE-1). Loading: skeleton rows.
- Read-only profiles: create/drop/hide disabled + tooltips.

## Acceptance

- Against seed: create compound (status↑, placedAt↓), unique (fails correctly on dup data — error shown verbatim), TTL (verify server `expireAfterSeconds`), partial (verify partialFilterExpression round-trip); usage counts change after running queries that use the index; drop + hide verified via mongosh `getIndexes`; `_id_` protected.

## Completion note (T22)

Shipped `Sources/KalakiKit/Features/Indexes/` — live `listIndexes` + `$indexStats` + `$collStats` table (IDX-1), the full Create Index sheet with field-name autocomplete sampled live from the collection (IDX-2), and drop / hide / unhide with copy-key-spec (IDX-3); STATE-1/2/4 covered by the only-`_id_` empty state, skeleton + classified error states, and the prod-weighted type-to-confirm drop dialog. Unused-index detection is `usageCount == 0 && !isDefaultIDIndex`; against `shop.orders` (after warm-up queries) it finds exactly `unused_shipping_coupon`. Every mutation ran in scratch `kalaki_test_t22`, which is dropped after each case — `shop` was only ever read.
Green against `mongodb://127.0.0.1:27017`: 25 XCTest cases, 13 self-tests (`SELFTEST SUMMARY: 13 passed, 0 failed`), 19 snapshots rendered non-blank into `.artifacts/snapshots`.
Integrator wiring needed (Registry.swift is not mine to edit): `IndexesSelfTests.cases` → `Registry.selfTests`, `IndexesSnapshots.cases` → `Registry.snapshots`, `IndexesSmokeSteps.cases` → `Registry.smokeSteps`, `IndexesModule.install()` → `KalakiModules.installAll()`. Until then `swift run Kalaki --selftest indexes` reports "no cases match area 'indexes'" and the two smoke steps never execute; both suites are run from `IndexesSelfTestSuite` / `IndexesSnapshotTests` under `swift test` in the meantime.
Notes for whoever touches this next: `ImageRenderer` renders `ScrollView` content as an empty band and AppKit-backed `Picker(.segmented)`/`Stepper`/`TextField` as hazard bars, so the views take a `staticRendering` flag; TTL is gated on a real date field found by `$sample`, and `partialFilterExpression` + `sparse` are refused before the round trip (server error 67).
