# T14 — Query bar, execution, pagination, history (design 1a)

Wave: 1 · Status: TODO · Owner: —
Depends on: T13 · Parallel with: T15/T16 once `DocumentsModel` shape is committed (commit it first)
PRD: QRY-1..7, VIEW-1, STATE-2/3, CTX-7, KEY
Design: #1a query bar row + view-switcher row — pixel-faithful
Owns: `Sources/Mango/Features/Documents/` (model + bar; T15/T16 add views here — coordinate file names)

## Build

1. **`DocumentsModel`** (@MainActor, per tab): the shared contract for T15/T16/T17 — `@Published var page: QueryPage?`, `count: CountResult?`, `phase: idle/running(elapsed)/error(MangoError)`, `viewMode: .table/.json/.tree`, `spec: QuerySpec`, selection set, column model hooks. Commit this file before deep work so T15/T16 start.
2. **Query bar** per design: `FILTER` label; mono editor (NSTextView-backed for caret/selection control) seeded `{ }`, live BSON-aware highlighting via `BSONBridge` token colors; `Options ⌄` disclosure; accent `Run ⌘↩`.
3. **Options panel** (QRY-2): projection / sort / skip / limit / collation / maxTimeMS mono fields with per-field parse validation; non-defaults summarized inline in the bar (`sort placedAt ↓ · limit 50`); "Explain" button here posts to T23's tab (disabled until registered).
4. **Parse errors** (QRY-3): inline burnt-orange line under the bar with caret position; Run disabled while broken.
5. **Execution** (QRY-4): Run → `session.runQuery` in a stored Task; Run becomes Cancel with live elapsed ms; **skeleton rows in table shape** while first page loads (STATE-2); on success publish page + fire `countDocuments` separately (exact→estimate strategy per SET-3, `~` prefix when estimated); on error show results-area `ErrorBanner` with server message + Copy error + Retry (STATE-3). Re-run on ⌘R. Auto-run initial `{}` query when a Documents tab opens.
6. **Results header row** per design: view switcher segmented Table/JSON/Tree (⌘1–3, per-tab persistent — content views themselves come from T15/T16, switcher + routing lives here) + `⌘1–3` hint; right: `1–50 of ~1,248,003 · 24 ms` mono + ‹ › pagination over skip (disabled at bounds; keeps selection when possible). Zero results → EmptyState with the filter echoed + "Clear filter" CTA (STATE-1).
7. **History & saved** (QRY-6): auto-record every run to HistoryStore (spec, duration, count); ⌘Y popover listing history (re-run on click, pin-to-saved with name prompt) and saved queries; retention per settings. **CTX-7** on the bar: Copy as mongosh Command (BSONBridge), Clear Filter, History ▸ (recent 10), Save Query….
8. Status-bar contribution (via T13 `TabActions`): `orders · 1.2M docs · 6 indexes · 812 MB` from collection stats + result-range text.

## Acceptance

- Pixel-match #1a bar rows. Against Docker seed: relaxed filters with ObjectId()/ISODate() work; parse errors position correctly; long query (e.g. `$where` sleep or huge unindexed regex) shows running state, cancel actually cancels (verify with currentOp); pagination walks a 100k-doc collection smoothly; history/saved persist across relaunch; every CTX-7 item works.
