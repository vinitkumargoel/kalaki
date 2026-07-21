# T21 — Schema analysis tab

Wave: 2 · Status: TODO · Owner: —
Depends on: T13 (tab host), T03 (sampleDocuments) · Parallel with: T20, T22–T27
PRD: SCHEMA-1..4, STATE-1/2, design language
Owns: `Sources/Mango/Features/Schema/`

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
