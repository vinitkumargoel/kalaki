# T24 — Import / Export (data)

Wave: 2 · Status: TODO · Owner: —
Depends on: T13 (toolbar/CTX slots), T17 (refresh hooks) · Parallel with: T20–T23, T25–T27
PRD: IMPEX-1/2/3/5, STATE-2/3/4/5, design language (wizard as sheet)
Owns: `Sources/Mango/Features/ImportExport/`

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
