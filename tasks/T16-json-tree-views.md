# T16 — JSON & Tree result views

Wave: 1 · Status: TODO · Owner: —
Depends on: T14 (`DocumentsModel`) · Parallel with: T15
PRD: VIEW-1/3/4/5/6, CTX-5 (json/tree scope), KEY (⌘F)
Design: BSON colors + density tokens; Tree reference = #1b right inspector outline
Owns: `Sources/Mango/Features/Documents/JSONView/`, `…/TreeView/`

## Build

**JSON view (VIEW-3)**
- One block per document, hairline separators, per-block collapse/expand (chevron + ⌘-click all). Rendered as AttributedString mono 12 with BSONBridge extended-JSON flavor from SET-4: `ObjectId("…")` purple, strings umber, numbers blue, `ISODate("…")` teal, booleans magenta, null italic gray, keys `#3A3A3C`, punctuation `#6E6E73`.
- Long documents chunked behind "Show full document (2.1 MB)" (VIEW-6). Selectable text; ⌘C of a selection copies plain text; block-level CTX-5 menu (Copy Document / canonical / _id / Edit… / Clone… / Delete… — mutations via `DocumentActions`, same discipline as T15).
- **⌘F find-in-results**: inline find bar (macOS style, top of results), highlights all matches (amber), next/prev (↩/⇧↩), count `3 of 41`, Esc closes. Works across the current page; searching keys and values.

**Tree view (VIEW-4)**
- Outline per document (root row = `_id` summary + `{n}`), expandable nested docs `{4}` / arrays `[4]` with lazy child materialization; indent guides; same value rendering as JSON; per-design chevrons.
- Keyboard: ↑↓ navigate, →/← expand/collapse, ⌥→ deep-expand (capped at SET-4 depth), ↩ = edit hook (T17).
- Node CTX-5 menu: Copy Value · Copy Field Path (exact dot/bracket path) · Copy Subtree as JSON · Edit Document… · Delete Document… (mutations via `DocumentActions`).
- Auto-expand first level per SET-4 default depth; state preserved while paging within the tab where doc ids persist.

Both views read the same `DocumentsModel.page` and selection so switching ⌘1–3 keeps the selected document in view.

## Acceptance

- Switcher round-trips selection across Table/JSON/Tree. Deeply nested 6-level doc navigates by keyboard; 5 MB doc stays responsive behind the chunk gate. Find bar matches and steps correctly incl. regex-special characters typed literally. Copy Field Path yields `customer.address.geo[1]`-style paths verified against a seeded doc.
