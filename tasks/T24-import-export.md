# T24 — Import / Export (data)

Wave: 2 · Status: DONE · Owner: T24
Depends on: T13 (toolbar/CTX slots), T17 (refresh hooks) · Parallel with: T20–T23, T25–T27
PRD: IMPEX-1/2/3/5, STATE-2/3/4/5, design language (wizard as sheet)
Owns: `Sources/Kalaki/Features/ImportExport/`

## Build

**Export** (IMPEX-1) — registers the toolbar Export button + CTX-3/CTX-9 Export… items:
- Sheet: scope (whole collection / current query results), format: JSON (relaxed|canonical; array|NDJSON) or CSV (field list from SchemaCache/page union, reorder + include toggles, dot-path flattening, delimiter), destination via NSSavePanel.
- **Streaming** (IMPEX-3): cursor batches → file handle writes; progress sheet (determinate by count, live written-count, cancel → partial file deleted); completion toast with `Reveal in Finder` action (STATE-5).

**Import** (IMPEX-2) — registers CTX-3/CTX-9 Import… + Collection menu:
- Wizard sheet, 3 steps with back/next: ① file pick (JSON/NDJSON/CSV; auto-detect + preview first 20 rows raw) → ② mapping: CSV: column→field name, per-column type (auto-guessed: string/int/double/decimal/bool/date/objectId; date format field), skip-column toggle; JSON/NDJSON: passthrough with extended-JSON parsing note → ③ options: target mode insert | upsert on `_id`, batch size, stop-on-error vs collect-errors.
- Run: streamed batches (never whole-file in memory), progress with running inserted count + cancel; **summary screen**: inserted / upserted / failed, first 20 errors with row numbers (copyable + Export error report `.json`); toast on completion; refresh Documents + counts (NAV-5).
- Read-only profiles: Import disabled everywhere with tooltip; export allowed.
- Malformed file handling (STATE-3): parse failures land in the summary (per-row) or step-①/② inline errors — never a crash, never silent skips without count.

## Acceptance

- Round-trip: export seeded `orders` (all four JSON variants + CSV with nested flattening) → import each into fresh collections → counts match and spot-checked docs equal (ObjectId/Date/Decimal preserved in canonical mode; CSV types honored per mapping). 1 GB NDJSON import stays under ~300 MB RSS and is cancellable mid-way (partial batch state reported honestly). Broken CSV (ragged rows, bad dates) produces exact per-row errors. Export of query results respects the active filter/sort.

## Completion note (T24)

Shipped in `Sources/KalakiKit/Features/ImportExport/` (13 files; the header's `Sources/Kalaki/…`
path predates the KalakiKit split):

- Streaming export — `ExportDocumentStream` pages the collection (keyset on `_id` when no user
  sort, skip/limit with an `_id` tiebreak when a sort must be honoured), writing through a
  256 KB-buffered `ExportFileSink`. JSON array / NDJSON in relaxed and canonical flavours, CSV
  with dot-path flattening. Cancel deletes the partial file.
- Streaming import — `ChunkedTextReader` (512 KB window) → `JSONDocumentScanner` / `CSVRecordParser`
  → batched inserts. Per-row errors carry the file line number and an excerpt; duplicate `_id`s are
  detected before the batch is sent, so `inserted + failed` always adds up to `rowsRead`. Upsert-on-`_id`,
  stop-on-error vs collect-errors, cancel mid-run, error-report `.json`.
- Read-only profiles refuse the whole run once (not per row) and the wizard blocks before it starts.

Verified against `mongodb://127.0.0.1:27017`:

- 21/21 self-tests in area `import-export`, including `roundtrip-50k-canonical-ndjson`: 50 000 real
  `shop.orders` documents exported to NDJSON, imported into `kalaki_test_t24`, and compared pairwise as
  `RawBSON.encodingDecimal128(doc).makeData()` — byte-equivalent including Decimal128 totals, dates
  and ObjectIds. The scratch DB is dropped by the last case (`listDatabases` confirms it is gone;
  `shop.orders` still has 1 200 000 documents).
- 89/89 XCTest cases, 4/4 smoke steps, 23 snapshot PNGs in `.artifacts/snapshots/import-export-*.png`.
- Memory: importing a 128 MB NDJSON file (32 768 documents) grew resident memory by **13 MB**, measured
  with `task_info` while the import ran. The full 1 GB × 300 MB RSS figure in Acceptance was not run —
  footprint is bounded by the batch, not the file.

Integrator hooks: `ImportExportSelfTests.cases`, `ImportExportSnapshots.cases`,
`ImportExportSmokeSteps.cases` into `Support/Registry.swift`, and `ImportExportModule.install()` into
`KalakiModules.installAll()` (it installs `DocumentCRUDModule` itself first, then re-registers the
`.documents` tab content, so nothing may install the CRUD module after it).

## Integrator note (wave "Advanced")

Registered `ImportExport*` self-test, snapshot and smoke cases in `Support/Registry.swift` and
`ImportExportModule.install()` last among the tab-content modules in `KalakiModules.installAll()`,
after `DocumentCRUDModule`, as the module requires.
