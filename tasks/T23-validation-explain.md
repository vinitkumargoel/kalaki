# T23 — Validation editor + Explain plan

Wave: 2 · Status: TODO · Owner: —
Depends on: T14 (query bar Explain entry, BSONEditor) · Parallel with: T20–T22, T24–T27
PRD: VALID-1/2, EXPLAIN-1/2, STATE-3/9, design language
Owns: `Sources/Mango/Features/Validation/`, `Sources/Mango/Features/Explain/`

## Build

**Validation tab** (`TabKind.validation`)
- Loads current validator via `listCollections` filtered info; BSONEditor with the `$jsonSchema` (or arbitrary validator doc), parse-checked; segmented `validationLevel` off/moderate/strict and `validationAction` warn/error per design language.
- Save (⌘S) → confirm ("applies to future writes") → `collMod`; success toast; server errors verbatim (STATE-3). Dirty guard (STATE-9). Read-only disabled.
- **VALID-2**: `Show matching` / `Show failing` buttons → run validator as filter (`{$jsonSchema:…}` / `{$nor:[…]}`) seeded into the Documents tab (T14 API) with an info banner "showing documents failing validation".
- No validator yet → EmptyState with "Add validation" CTA seeding a starter `$jsonSchema` template.

**Explain** (`TabKind.explain`, also invoked from Query bar Options → Explain and Aggregation tab)
- Runs `explain("executionStats")` for the current QuerySpec/pipeline (session API); loading state; explain-not-supported errors handled.
- **Plan tree**: indented stage hierarchy (IXSCAN/FETCH/COLLSCAN/SORT/…), each stage: name, ms, nReturned; **COLLSCAN → prominent burnt-orange banner** "Full collection scan — no index supports this query" + "Open Indexes" button (T22 tab).
- Metrics header cards (mono): docs examined vs returned (with ratio), keys examined, execution ms, index used (name, link → Indexes tab).
- Raw explain JSON collapsible below (reuses T16 JSON rendering component).
- Re-run explain button; explain output copyable.

## Acceptance

- Validation: apply a `$jsonSchema` requiring a field; insert violating doc via app → server rejection surfaces correctly (STATE-3); Show failing lists pre-existing violators; level/action verified via mongosh.
- Explain: unindexed filter shows COLLSCAN banner + honest examined/returned; after creating the index in T22's tab, re-run shows IXSCAN with the index name linked; aggregation explain works for a 3-stage pipeline.
