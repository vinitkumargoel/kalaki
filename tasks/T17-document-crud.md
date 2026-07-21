# T17 — Document CRUD: editors, inline edit, bulk operations

Wave: 1 · Status: TODO · Owner: —
Depends on: T15 (selection/cell focus + `DocumentActions` slots) · Parallel with: T16, T18
PRD: CRUD-1..6, STATE-4/5/9/10, CTX-5 mutation items, KEY (⌘I ⌘E ⌫)
Design: design language (sheets styled like #2d; editors mono; destructive per tokens)
Owns: `Sources/Mango/Features/Documents/CRUD/`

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
