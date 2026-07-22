# T21 — Schema analysis tab

Wave: 2 · Status: DONE · Owner: T21
Depends on: T13 (tab host), T03 (sampleDocuments) · Parallel with: T20, T22–T27
PRD: SCHEMA-1..4, STATE-1/2, design language
Owns: `Sources/Kalaki/Features/Schema/`

## Build

- Registers `TabKind.schema`; header: sample-size field (default from settings, 1 000), Analyze button, progress bar + cancel while sampling (STATE-2), "analyzed N docs · M fields · 1.2 s" summary line after.
- **Analyzer** (pure Swift, off-main): walks sampled docs into a field tree — per field: set of BSON types with counts, presence % (of parent), per-type sample values (first K distinct); arrays analyzed element-wise (`items[]` pseudo-field); nested docs recurse; cap depth/width defensively (VIEW-6 spirit).
- **Field tree UI** (SCHEMA-2): outline rows (24 px): field name mono, presence % right-aligned, horizontal type-distribution bar segmented in BSON type colors with % labels on hover, expandable sample-values row (chips, type-colored); mixed-type fields flagged with a subtle warning glyph + tooltip.
- **SCHEMA-3**: numeric/date fields show min–max range; fields with ≤ 20 distinct sampled values show top values with counts (mini bar list).
- **SCHEMA-4**: click a type segment / sample value / field row → "Query this" actions: `{field: value}`, `{field: {$exists: true}}`, `{field: {$type: "…"}}` — opens/focuses the Documents tab with the filter seeded (via T14 model API) and runs it.
- Feeds **QRY-5 autocomplete**: publish the analyzed field list per namespace into a shared `SchemaCache` that T14's autocomplete reads (T14 ships operator-only completion until this lands — note the handoff in both completion notes).
- Empty/edge states: empty collection → EmptyState ("Nothing to sample"); sample larger than collection → clamps with info note.

## Acceptance

- Seeded heterogeneous collection (mixed types on one field, nested 4 levels, arrays of docs): percentages and type splits match hand-verified counts; distribution bars use exact token colors; every click-to-query action lands a working filter in Documents; 1 000-doc sample of 2 KB docs completes < 2 s with responsive UI; autocomplete in the query bar now offers field names.

## Completion note — T21

Shipped in `Sources/KalakiKit/Features/Schema/`: `SchemaAnalyzer` (pure, off-main, cancellable walk with
honest denominators — presence is values ÷ containers observed, `items[]` reports "N avg" instead of a
meaningless %), `SchemaAnalysisModel` (`TabActions`, ⌘R = Analyze, progress + cancel), `SchemaView` /
`SchemaFieldRow` / `SchemaFieldDetail` (24 px outline rows, PRD BSON type colours, mixed-type glyph,
ranges, top values, click-to-query), `SchemaQueries` (SCHEMA-4 filters + `SchemaQueryHandoff`) and
`SchemaCache` (QRY-5 field feed). Covers SCHEMA-1..4, STATE-1/2/3, VIEW-6-spirit caps (depth 12,
256 fields/level, 4 000 nodes, 100 array elements/value).

Verified live against `mongodb://127.0.0.1:27017`: 11 self-tests pass (`shop.orders` nested + array
fields, recounted percentages, `playground.mixed_types` conflict, click-to-query filters matched against
real `find` counts, clamp, cancel, 1 000-doc sample under 2 s), 11 snapshots render, 28 XCTest cases pass.

Integrator handoffs: add `SchemaSelfTests.cases`, `SchemaSnapshots.cases`, `SchemaSmokeSteps.cases` to
`Support/Registry.swift` and `SchemaModule.install()` to `App/KalakiModules.swift` — until then the schema
cases are invisible to `--selftest` / `--snapshot` / `KALAKI_SMOKE=1`. T14 should call
`SchemaQueryHandoff.seedDocumentsFilter` / `takePending(...)` to receive seeded filters and
`SchemaCache.completions(...)` for field-name autocomplete; until it does, SCHEMA-4 queues the request,
opens the Documents tab and copies the filter to the clipboard with a truthful warning toast.
