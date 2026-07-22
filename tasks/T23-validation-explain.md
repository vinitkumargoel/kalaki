# T23 — Validation editor + Explain plan

Wave: 2 · Status: DONE · Owner: T23
Depends on: T14 (query bar Explain entry, BSONEditor) · Parallel with: T20–T22, T24–T27
PRD: VALID-1/2, EXPLAIN-1/2, STATE-3/9, design language
Owns: `Sources/Kalaki/Features/Validation/`, `Sources/Kalaki/Features/Explain/`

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

## Completion note (T23)

Both tabs are live against `mongodb://127.0.0.1:27017`. Validation loads, edits and re-applies the real `$jsonSchema` on `shop.reviews` (moderate/error, never weakened — every mutating test ran in `kalaki_test_t23`, dropped afterwards); mongosh independently confirmed level/action, the `$nor` violator count and the code-121 rejection of a violating insert. Explain renders real winning/rejected plans: `{"customer.tier":"gold"}` gives the COLLSCAN banner with 288 examined vs 50 returned, `{status:"pending"}` sorted by `placedAt` gives IXSCAN `status_1_placedAt_-1`, and a 3-stage aggregation explain renders `$cursor → $group → $sort`. The task file's suggested COLLSCAN reproducer (`shipping.method`) is wrong — that field is covered by `unused_shipping_coupon`; `customer.tier` is the unindexed path.

Verification: 30 self-tests (14 explain, 16 validation), 60 XCTest cases, 16 snapshots, 6 smoke steps. `Support/Registry.swift` and `App/KalakiModules.swift` are integrator-owned, so the self-tests/snapshots are currently driven through `SelfTestRunner`/`SnapshotRunner` from `Tests/KalakiKitTests/{Validation,Explain}Tests.swift`; the symbols to wire are listed in the T23 report. VALID-2 needs `ValidationQueryHandoff.seedDocumentsFilter` installed by whoever owns the Documents tab — until then the button still counts on the server, copies the filter and opens the tab, and says so.

## Integrator note (wave "Advanced")

Registered `Validation*`/`Explain*` self-test, snapshot and smoke cases in `Support/Registry.swift`
and `ValidationModule.install()` / `ExplainModule.install()` in `KalakiModules.installAll()`.
`ValidationModel` now registers a STATE-9 close guard, so closing a tab with an edited validator
asks before discarding. `ExplainModel.openIndexesHelp` tells the truth about which of the two
reasons disabled the button.
