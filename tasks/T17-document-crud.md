# T17 — Document CRUD: editors, inline edit, bulk operations

Wave: 1 · Status: DONE · Owner: T17
Depends on: T15 (selection/cell focus + `DocumentActions` slots) · Parallel with: T16, T18
PRD: CRUD-1..6, STATE-4/5/9/10, CTX-5 mutation items, KEY (⌘I ⌘E ⌫)
Design: design language (sheets styled like #2d; editors mono; destructive per tokens)
Owns: `Sources/KalakiKit/Features/Documents/Edit/` (ORCHESTRATION §2 remaps `Sources/Kalaki/X/` → `Sources/KalakiKit/X/`)

## Build

1. **`DocumentActions`** implementation registered into T15/T16's slots and T13's toolbar (＋ Insert ⌘I).
2. **Insert sheet** (CRUD-1): mono JSON editor (same NSTextView component as T14 bar — extract shared `BSONEditor` if not yet shared), seeded `{ }` or clone source; live parse status line (position-aware, burnt orange); Insert ⌘S disabled on error; success → dismiss, success toast, refresh page, **flash-highlight the new row** (STATE-10, accent tint fade 1.5 s), sidebar count refresh (NAV-5).
3. **Edit sheet** (CRUD-2): loads full document canonical order; save = `replaceByID` with conflict precondition (session compares a pre-read snapshot hash; on mismatch → warning dialog "Document changed on the server — Overwrite / Reload / Cancel"). Unsaved close guard (STATE-9). `_id` immutable (visually locked line).
4. **Inline cell edit** (CRUD-3): ↩ on focused Table cell → in-place mono field editor sized to cell; scalars only (chips/arrays → opens Edit sheet); commit ↩ → `setFields` `$set` on `_id` (value re-parsed at current type); Esc cancels. **Change Type ▸** cell menu: String/Int32/Int64/Double/Decimal/Bool/Date/ObjectId/Null — converts current value where sensible (else seeds empty of type), applies via `$set`, errors to toast.
5. **Clone / Delete** (CRUD-4): Clone → Insert sheet with `_id` stripped. Delete document / Delete N documents (⌫ with selection): ConfirmCenter destructive with exact count in the button label (`Delete 3 Documents`), prodWeight on prod; success toast with count; refresh + counts.
6. **Bulk sheets** (CRUD-5): from Collection menu + CTX-3:
   - *Update Many…*: read-only filter echo (current bar filter), update-doc editor seeded `{ $set: { } }`, live "will match N documents" (countDocuments, debounced), Run → confirm (destructive-styled since it mutates broadly) → result toast `Matched 1,204 · Modified 1,198`.
   - *Delete Many…*: filter echo + live match count + type-safe confirm (type the collection name when count > 10k) → result toast.
7. **Read-only** (CRUD-6): every entry point disabled + tooltip on RO profiles (service already throws as backstop).

## Acceptance

- Full lifecycle live on Docker: insert (with ObjectId()/ISODate()/NumberDecimal in the text) → row flashes; inline-edit a string and a number; change a type Int→String and back; conflict path (edit same doc via mongosh mid-edit) triggers the overwrite dialog; multi-delete confirms with exact count; Update/Delete Many previews match `mongosh` counts exactly; RO profile shows everything disabled with tooltips.

## Completion note (T17)

Built in `Sources/KalakiKit/Features/Documents/Edit/` (16 source files + fixtures, snapshots,
self-tests and smoke steps). Insert/clone, full-document edit with real optimistic concurrency,
inline cell edit with type preservation, Change Type ▸, single and multi delete, Update Many… and
Delete Many… — every one of them writing through `MongoSession` against the live server.

Verified against `mongodb://127.0.0.1:27017`, writing only to the scratch database
`kalaki_test_t17` (created per case, collection dropped per case, database dropped by the last
case; `shop`/`analytics`/`logs`/`playground` untouched — `shop.orders` still holds 1,200,000
documents):

* `swift build` — clean, no warnings in this task's files.
* 59 unit tests pass (`Tests/KalakiKitTests/DocumentEditTests.swift`).
* 29 live self-tests pass — `SELFTEST SUMMARY: 29 passed, 0 failed, 29 total (15473 ms)`.
  The CRUD-2 conflict proof really does shell out to `mongosh` mid-edit.
* 25 snapshots render non-blank into `.artifacts/snapshots/document-crud-*.png`.

Integrator wiring (Registry.swift is integrator-owned, so this task did not touch it):
`DocumentEditSelfTests.cases`, `DocumentEditSnapshots.cases`, `DocumentEditSmokeSteps.cases`, and
`DocumentCRUDModule.install()` in `KalakiModules.installAll()` **after** `DocumentsModule.install()`
(it re-registers the `.documents` tab content with the editing host wrapped around it).

Handoffs: the STATE-10 row tint needs one line in T15's `DocumentTableRow`
(`.documentFlashHighlight(key:)`); the inline editor currently floats over the results area
because the cell rect lives in T15's file; CTX-3's Update/Delete Many… menu items should call
`DocumentBulkIntegration.updateMany/deleteMany`.
