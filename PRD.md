# PRD — Kalaki, a native macOS MongoDB explorer

Version 1.0 · 2026-07-21 · Status: approved for implementation

---

## 1. Product statement

Kalaki is a native macOS application, written in Swift/SwiftUI, for exploring and managing MongoDB deployments. It competes with MongoDB Compass, Studio 3T, and TablePlus, and wins on: **speed, low memory footprint, native Mac feel, information density, and safety**. Everything on screen is live data from a real MongoDB server — **Kalaki has no mock mode, no placeholder data, and no dead buttons.** If a control is visible, it works.

## 2. Goals and non-goals

**Goals (v1)**

1. Manage many saved connections; be connected to several servers at once.
2. Explore connection → databases → collections instantly, with live counts and sizes.
3. Query, page through, and edit documents in Table / JSON / Tree views.
4. Full collection toolset: aggregation pipelines, schema analysis, indexes, validation rules, explain plans.
5. Import/export (JSON, CSV), server monitoring, command palette.
6. Comprehensive Settings.
7. Every state designed and wired: empty, loading, error, success, warning — with toasts, dialogs, banners, and indicators.

**Non-goals (v1)** — dark theme, user/role management, GridFS, embedded shell/REPL, AI query generation, charts over data, team sync. Do not design these in, but do not architect them out.

## 3. Design authority

Two documents govern all UI work, in this order of precedence:

1. **`design/Workspace Explorations.dc.html`** — the approved visual design (open it in a browser; also at https://claude.ai/design/p/61da34f3-5517-4979-bf63-9e27546fefd5). The committed workspace layout is **option 1a "three-pane classic"**; turn 2 screens (2a–2f) are built on the 1a shell. Screens that exist in this file must be implemented pixel-faithfully.
2. **`DESIGN_BRIEF.md`** — the feature brief. For screens NOT yet designed (settings, aggregation, schema, indexes, validation, explain, monitoring, import/export, palette, dialogs, toasts), implement them **in the established design language** (tokens below), matching the density, spacing, and component patterns of the designed screens.

### 3.1 Design tokens (from the approved design — normative)

| Token | Value |
|---|---|
| App name / brand | **Kalaki**, "M" glyph on evergreen rounded square |
| Theme | Light only |
| Accent (evergreen) | `#0E6B4E` (hover/darker `#0A523C`) |
| Accent tint (selection) | `rgba(14,107,78,.12)`; selected-row tint `.09` with border `.22` |
| Text primary / secondary / tertiary | `#1D1D1F` / `#3A3A3C`, `#6E6E73` / `#8E8E93`, `#98989D` |
| Window / sidebar bg | content `#FFFFFF`–`#FDFDFC`; sidebar `#EDECEA`; toolbar `#F7F6F5`; tab strip `#F1F0EE`; table header `#FAFAF8` |
| Borders | strong `#DEDCD8`/`#E0DED9`, mid `#E6E4E1`, hairline `#F2F1EF`; inputs `#D8D6D2` |
| Env badges | PROD: white on `#9A3412` · STG: `#8A6116` on `#FFF3D6`, border `#E8D5A0` · DEV: `#55606E` on `#E4E7EC` |
| Status dots | connected `#28C840` · idle/disconnected `#C9C7C3` · activity amber `#FEBC2E` |
| Success tone | text `#17603F` on `#E8F2EC`, border `#BCD8C9` |
| Warning tone | amber: text `#8A6116` on `#FFF3D6`, border `#E8D5A0`; accent dot `#FEBC2E` (warning toasts, reconnect banner, stale-stats notes) |
| Error tone (non-destructive) | **burnt orange**: text `#8A3D10` on `#FAF0E8`, border `#ECCDB2` |
| Destructive red | `#C92C1E` (border `#ECC8C3`) — reserved EXCLUSIVELY for destructive actions |
| BSON type colors (everywhere) | objectId `#6D4FC4` · string `#9A4D0E` · number/decimal `#1A5FB4` · date `#0D7377` · boolean `#B0508A` · null/undefined `#98989D` (italic) |
| Type | System font (SF) for UI; monospaced (SF Mono) for every data value, URI, count, and shortcut hint |
| Density | 28px data rows, 26–28px header rows, 12px mono data, 24px sidebar tree rows — TablePlus density |
| Radii | buttons/inputs 6px, cards/rows 8px, sheets 11px, palette 12px |
| Truncation | ObjectIds and long values middle-truncate (`68a1f0c2…3b9e4d1a`), never wrap |
| Shortcut hints | shown inline in mono 10px `#A5A5AA`, everywhere an action lives |

## 4. Platform and architecture constraints

- **Language/UI**: Swift 5.10+ / SwiftUI (AppKit interop allowed where SwiftUI is insufficient: NSMenu, NSEvent monitors, NSSavePanel, field editors). macOS 14+.
- **Build**: SwiftPM executable target `Kalaki` (already scaffolded, builds). No Xcode project required for dev; `swift build` / `swift run Kalaki`.
- **Driver**: **MongoKitten 7.9+** (already resolved in `Package.swift`). The official MongoDB Swift driver is EOL — do not use it. No other runtime dependencies without a strong reason.
- **Concurrency**: all MongoDB I/O in async code off the main thread; UI state via `@MainActor` observable models. Every server operation is cancellable.
- **Performance budgets**: cold launch → welcome < 1 s; idle RAM with one connection < 150 MB; document page render at 60 fps; sidebar expand of a 200-collection DB < 200 ms after data arrives; no polling loop faster than 2 s.
- **Persistence**: connection profiles as JSON in `~/Library/Application Support/Kalaki/connections.json` (secrets excluded); passwords/keys/passphrases in the **macOS Keychain**; settings in `UserDefaults`; query history + saved queries in Application Support JSON.
- **The no-mock rule**: every number, document, and stat rendered in the running app comes from a live server call. Compile-time sample data is allowed ONLY inside SwiftUI `#Preview` blocks.

## 5. Functional requirements

Requirement IDs are stable; task files cite them.

### CONN — Connections (design: 2a, 2b, 2c, 2d, 2e)

- **CONN-1** Profile model: id, name, URI (secret-stripped), environment (`dev`/`staging`/`prod`/none), color tag, group, favorite, read-only flag, auth method, TLS config, SSH tunnel config, advanced options (replica set, read preference, default database, connect timeout), lastUsedAt.
- **CONN-2** Welcome window (2a/2b): brand panel left; recent connections (top 5 by lastUsedAt) with env badge, color dot, mono URI, "Connect ↩" on the first/selected row, relative last-used time; footer: ＋ New Connection ⌘N, All connections… ⌘⇧O, Keychain notice. Empty state (2b) with Add Connection, "Paste connection string" (accepts a URI from the pasteboard and pre-fills the edit sheet), and Import from Compass/Studio 3T/Kalaki export. Shown at launch when no workspace window restores.
- **CONN-3** Connection manager window (2c): toolbar (title, search ⌘F filtering live, ＋ New ⌘N); left rail: All (count), ★ Favorites (count), GROUPS with per-group counts, Import/Export at bottom; rows: color bar, favorite star (toggle on click), name, env badge, READ-ONLY badge, live "connected" indicator when a session is open, mono summary `URI · replicaSet · authMethod`, relative last-used, hover/selected actions Edit + "Open ↩"; footer Keychain notice. Double-click row = open. Full context menu (CTX-8).
- **CONN-4** Edit sheet (2d), presented as a macOS sheet: title + env dot + env badge; **connection-string field ⇄ form two-way sync** (editing either updates the other live; parse errors shown inline in burnt orange without destroying form state); password rendered masked in the string. Tabs:
  - *General*: name, environment, color tag, group, favorite, read-only toggle, hosts (multi), srv toggle, default database.
  - *Authentication*: method (None / Username-Password SCRAM / X.509 / LDAP / Kerberos / AWS IAM), username, password (Keychain note under field), auth database, mechanism radio (Default / SCRAM-SHA-1 / SCRAM-SHA-256). Fields adapt to method.
  - *TLS/SSL*: enable, CA file picker, client cert/key pickers, key passphrase (Keychain), allow-invalid-certificates toggle (with warning tone note).
  - *SSH Tunnel*: enable, host, port, user, auth (password / private key + passphrase), key file picker.
  - *Advanced*: replica set name, read preference (primary/primaryPreferred/secondary/secondaryPreferred/nearest), connect timeout, socket timeout, app name, raw extra query parameters editor.
  - Footer: Test Connection + result area (CONN-5), Cancel (⌘W), Save (⌘S, disabled until valid + dirty).
- **CONN-5** Test connection (2e): states idle → testing (spinner, live phase text "Resolving SRV… / Connecting… / Authenticating…", Cancel) → success pill (`✓ MongoDB <version> · <replicaSet> (<n> members) · <ms> ms`) or failure panel (burnt orange). Failures classified with distinct copy: **auth failed** (server reached in N ms — credentials/auth DB wrong), **network unreachable** (DNS/refused), **timeout**, **TLS error**; expandable "Details ⌄" with raw error.
- **CONN-6** Secrets: passwords, key passphrases stored ONLY in Keychain, keyed by profile id; deleting a profile deletes its secrets; export files never contain secrets (see IMPEX-5).
- **CONN-7** Multiple simultaneous live connections; per-connection session with state: disconnected / connecting / connected / reconnecting / error. Auto-reconnect with backoff on connection loss; banner + status-bar reflection (STATE-6).
- **CONN-8** Read-only mode: when a profile is read-only, every mutating action in the entire app (insert, edit, delete, drop, create, rename, import, index ops, kill op) is disabled with an explanatory tooltip and RO badge; enforcement lives in the service layer too (mutations throw), not just the UI.
- **CONN-9** Duplicate profile; remove profile (destructive confirm); groups are user-defined strings with create/rename via the manager.

### NAV — Sidebar and exploration (design: 1a, 2f left pane)

- **NAV-1** Sidebar (232 pt, `#EDECEA`): all saved connections as top-level rows (status dot, name, env badge, RO badge); connected ones expandable → databases → collections/views. Collections show right-aligned mono short counts (`12.4k`, `1.2M`); views show a VIEW badge instead. Selected row uses accent tint. Traffic lights sit in a 48 pt sidebar header (hidden-title-bar window).
- **NAV-2** Filter field "Filter databases… ⌘⇧F": live fuzzy filter over databases and collections of expanded connections; highlights matches; Esc clears.
- **NAV-3** Interactions: click connection expands (connecting on demand with inline spinner); click DB expands and opens its Database Overview tab; click collection opens/focuses its Documents tab; ⌘-click / "Open in New Tab" opens an additional tab; footer "＋ New Connection ⌘N".
- **NAV-4** Full context menus on every level (CTX-1/2/3), all items functional.
- **NAV-5** Counts refresh: lazily on expand, on manual refresh (⟳ or context menu), and after mutations that change them (insert/delete/import/drop).

### SHELL — Workspace shell, tabs, status bar (design: 1a)

- **SHELL-1** Main window = 1a three-pane classic: sidebar (NAV) + content column: toolbar row (48 pt) with breadcrumb `db › collection` and right-side actions (＋ Insert ⌘I, Export, ⟳ refresh); tab strip (34 pt) with document-style tabs (active tab white, close ×, ＋ button); content area per tab; status bar (26 pt).
- **SHELL-2** Tabs are per-window, typed: Documents(collection), DatabaseOverview(db), Aggregation(collection), Schema(collection), Indexes(collection), Validation(collection), Explain(collection), Monitoring(connection). Tabs preserve their state (query text, page, view mode, scroll) while open. ⌘T duplicate/new, ⌘W close, ⌘⇧] / ⌘⇧[ cycle. Context menu (CTX-4).
- **SHELL-3** Status bar: left — status dot + `Connected · <name>` + env badge (env badge ALWAYS visible whenever a connection context exists); right — context stats (collection: `orders · 1.2M docs · 6 indexes · 812 MB`; query results: `1–50 of ~1,248,003 · 24 ms`). During background activity show activity indicator; during reconnect show amber dot + "Reconnecting…".
- **SHELL-4** Multi-window: File ▸ New Window (⌘⇧N on welcome context ⌘N?—see KEY table); each workspace window binds to one connection context at a time but the sidebar can switch/expand any connection.
- **SHELL-5** Full macOS menu bar: Kalaki (About, Settings ⌘,, Quit), File (New Connection, New Window, Close Tab/Window), Edit (standard + Copy Document/Copy Field where focused), View (Table/JSON/Tree ⌘1–3, toggle sidebar ⌘0? use ⌘⌥S), Go (Command Palette ⌘K, Next/Prev Tab), Collection (Insert, Import, Export, Refresh), Window, Help.

### QRY — Query bar and execution (design: 1a)

- **QRY-1** Query bar: `FILTER` label + mono editor seeded with `{ }`, BSON-aware syntax highlighting (operators purple, strings umber, numbers blue); Run button (accent, ⌘↩); Options disclosure "⌄".
- **QRY-2** Options popover/expansion: projection, sort, skip, limit (default from Settings), collation, maxTimeMS — each a labeled mono field; active non-default options summarized in the bar (`sort placedAt ↓ · limit 50`).
- **QRY-3** Filter syntax: relaxed JSON (unquoted keys, single quotes) plus helpers `ObjectId("…")`, `ISODate("…")`/`Date("…")`, `NumberDecimal("…")`, `NumberLong(…)`; parse errors shown inline under the bar in burnt orange with caret position; Run disabled while unparseable.
- **QRY-4** Execution: async + cancellable (Run becomes Cancel while running, with elapsed timer); results: page of documents (page size = limit), execution time ms, count (exact `countDocuments` up to 5 s / else estimated `~` via metadata count when filter is empty, `~` capped count otherwise); pagination ‹ › over skip; empty-result state (STATE-1).
- **QRY-5** Autocomplete: field names (from sampled schema of the collection) and Mongo operators, in a popover under the caret; accept with Tab/↩; toggleable in Settings.
- **QRY-6** Query history: every executed query auto-saved per collection (filter+options, timestamp, duration, count); history browser (in the Options area or ⌘Y) with re-run and pin-to-saved; saved queries have names; both persisted; retention per Settings.
- **QRY-7** ⌘C copy current query as a `mongosh` command (`db.orders.find({...}).sort(...)…`) from the query-bar context menu.

### VIEW — Result views (design: 1a, 1b inspector tree as reference for Tree view)

- **VIEW-1** Switcher Table / JSON / Tree (segmented, ⌘1/⌘2/⌘3), per-tab persistent.
- **VIEW-2** **Table**: columns = union of top-level fields across the current page (ordered: `_id` first, then by first-appearance); header shows field name + mono type hint (`oid`, `str`, `dec`, `[ ]`, `{ }`, `date`, `bool`); 28 px rows; row number gutter; every value colored by BSON type; nested docs render as `{…} name-preview` chip, arrays as `[n]`; nulls italic gray; middle truncation; column resize by drag, hide/show + reset via header context menu (CTX-6); sort by clicking header (applies server-side sort, shows ▲/▼); cell selection; row selection (multi with ⌘/⇧).
- **VIEW-3** **JSON**: syntax-highlighted extended-JSON-style text, one document per block with separators; BSON types rendered as `ObjectId("…")`, `ISODate("…")`, `NumberDecimal("…")`, `BinData(n, "…")`; collapse/expand per document; ⌘F find within results (highlight + next/prev).
- **VIEW-4** **Tree**: outline per document; expandable nested docs `{4}` / arrays `[4]`; same type colors; keyboard navigation (arrows expand/collapse); lazy expansion for big subtrees.
- **VIEW-5** Copy actions in every view (CTX-5): Copy Document (relaxed extended JSON), Copy Value, Copy Field Path (dot notation), Copy _id, Copy as canonical Extended JSON.
- **VIEW-6** All views virtualized; a 200-field or 5 MB document must not freeze the UI (Tree lazily materializes; Table caps preview length per cell; JSON chunks long documents behind "Show full document").

### CRUD — Document operations

- **CRUD-1** Insert (⌘I): sheet with mono JSON editor pre-seeded `{ }` (or clone source), live parse + type checking, Insert button disabled on error; on success: toast + results refresh + new doc highlighted.
- **CRUD-2** Edit (⌘E or double-click row / Edit in context menu): same editor loaded with the full document (canonical field order); save = `replaceOne` by `_id`; conflict-safe (if the doc changed server-side since load, warn before overwrite). Unsaved-changes guard on close (STATE-9).
- **CRUD-3** Inline cell edit in Table view (Enter on selected cell): scalar values editable in place with type preserved; type change via cell context menu (Change Type ▸ String/Int/Double/Decimal/Bool/Date/ObjectId/Null); commits with explicit ↩, escapes with Esc. Applied via `$set` on `_id`.
- **CRUD-4** Clone document; Delete document (destructive confirm, red button); multi-row delete (confirm shows exact count).
- **CRUD-5** Bulk against current filter: Update Many… (sheet: filter read-only + update-doc editor with `$set` seed + preview of affected count before commit) and Delete Many… (type-safe confirm showing live matched count). Both report result counts in a toast.
- **CRUD-6** Every mutation honors read-only mode (CONN-8) and refreshes affected counts (NAV-5).

### DBOV — Database overview (design: 2f)

- **DBOV-1** Header: db name, mono summary `N collections · N views · N docs · X GB data · X MB indexes`, ＋ New Collection (⌘⇧N in this context), ⟳.
- **DBOV-2** Staleness row: `Stats refreshed N min ago — refresh` (live-updating relative time).
- **DBOV-3** Sortable table (click headers, ▲/▼): name (+VIEW badge), documents, avg. doc size, data size, storage size, indexes, index size — all from `$collStats`/`dbStats`, formatted human-readable, mono, right-aligned numerics; hover reveals row actions Open + ⋯ menu (CTX-3 equivalent).
- **DBOV-4** Create collection sheet: name; options: capped (size/max), time series (timeField, metaField, granularity), clustered, collation, validator seed — matching server features; created collection appears in sidebar + table immediately.
- **DBOV-5** Drop collection (type name to confirm if > 10k docs, else standard destructive confirm), rename, clone (server-side `$out` copy with progress), all from row ⋯ / context menu.
- **DBOV-6** Empty database state (STATE-1) with New Collection CTA.

### AGG — Aggregation builder (undesigned; follow design language)

- **AGG-1** Aggregation tab per collection: stage list (add stage by operator picker with search: $match, $group, $sort, $project, $lookup, $unwind, $limit, $skip, $addFields, $count, $facet, $out, $merge, …), each stage: enable/disable checkbox, drag-reorder, mono editor with per-stage parse errors.
- **AGG-2** Per-stage live preview: sample of N docs (Settings, default 10) after that stage, auto-refreshing debounced on edit; preview off toggle for heavy pipelines.
- **AGG-3** Raw mode toggle: whole pipeline as one editor; round-trips with stage mode.
- **AGG-4** Run full pipeline → results in the standard VIEW area (Table/JSON/Tree, pagination via $skip/$limit page wrapper); execution time; cancel.
- **AGG-5** Save named pipelines per collection; Copy as mongosh; Create View from pipeline (name + confirm); $out/$merge stages gated behind an explicit warning (they write).

### SCHEMA — Schema analysis (undesigned; follow design language)

- **SCHEMA-1** Schema tab: analyze N sampled docs (default 1 000, configurable inline; uses `$sample`); progress + cancel.
- **SCHEMA-2** Field tree: every field with: type(s) with % coverage bars, presence %, sample values; nested fields expandable; arrays analyzed element-wise; BSON type colors throughout.
- **SCHEMA-3** Numeric/date fields: min/max; low-cardinality fields: top values with counts.
- **SCHEMA-4** Click a field/value → seeds a filter in the Documents tab (`{ field: value }` or `$exists`).

### IDX — Indexes (undesigned; follow design language)

- **IDX-1** Indexes tab: table — name, key spec (mono, with ↑↓), type (regular/compound/unique/TTL/partial/text/geo/wildcard/hashed), size, usage count (`$indexStats`), properties (hidden/sparse/…); `_id_` shown but protected.
- **IDX-2** Create Index sheet: fields with direction/order, options: unique, TTL seconds, partial filter expression editor, collation (case-insensitive shortcut), sparse, hidden, name override; builds with progress; errors surfaced verbatim.
- **IDX-3** Drop index (destructive confirm), Hide/Unhide (confirm with explanation).

### VALID — Validation rules (undesigned; follow design language)

- **VALID-1** Validation tab: JSON Schema editor (mono, highlighted, parse-checked), validationLevel (off/moderate/strict) and validationAction (warn/error) segmented controls; Save applies via `collMod` (confirm).
- **VALID-2** Sample check: buttons "Show matching / Show failing" run the schema as a `$jsonSchema` filter and open results in Documents.

### EXPLAIN — Explain plan (undesigned; follow design language)

- **EXPLAIN-1** Explain action from query bar (Options area) and Aggregation tab: runs `explain("executionStats")`.
- **EXPLAIN-2** Result: plan stage tree (visual hierarchy), key metrics — docs examined vs returned, keys examined, execution ms, index used; **COLLSCAN gets a prominent burnt-orange warning banner**; raw explain JSON collapsible below.

### IMPEX — Import/Export (undesigned; follow design language)

- **IMPEX-1** Export collection or current results: JSON (relaxed or canonical extended, array or NDJSON) and CSV (field selection + flattening of dot paths); NSSavePanel; progress with cancel; completion toast with Reveal in Finder.
- **IMPEX-2** Import into collection: file pick (JSON/NDJSON/CSV) → preview + field-mapping step (CSV: column→field, type per column; JSON: passthrough) → target options (insert / upsert on _id) → progress with running count + cancel → summary (inserted/failed with first N errors). Read-only blocked.
- **IMPEX-3** Streaming: import/export must stream (never load whole file/collection in memory).
- **IMPEX-4** Connection import/export (manager): Kalaki JSON format; import also accepts Compass favorites export (best-effort mapping); export excludes secrets and says so in the UI.
- **IMPEX-5** Exported files never contain passwords/keys.

### MON — Server monitoring (undesigned; follow design language)

- **MON-1** Monitoring tab per connection: server info card — version, host(s), topology (standalone / replicaSet name + member states from `hello` / sharded), uptime.
- **MON-2** Live charts (sparkline style, 2 s poll while tab visible only): opcounters/sec, connections, memory (resident), network in/out. Pause/resume.
- **MON-3** Current operations table (`currentOp`): opid, type, namespace, running time, client; Kill Operation (destructive confirm) via `killOp`.

### PAL — Command palette (design reference: 1c overlay)

- **PAL-1** ⌘K overlay (styled per 1c): fuzzy search across connections, databases, collections/views (with doc counts), and commands (Open in new tab, Export, New Connection, Settings, view switches…); grouped results; ↑↓/↩/⌘↩ (new tab); recent-first ranking; Esc dismiss.

### SET — Settings (⌘,) — comprehensive; undesigned; follow design language

Standard macOS Settings window, left icon rail or top tabs, all persisted in UserDefaults, all applied live (no restart):

- **SET-1 General**: default query limit (25/50/100/200); default sort (none / `_id` desc); restore open workspace windows+tabs at launch; double-click row action (open editor / expand inline); confirm on quit with active connections.
- **SET-2 Appearance**: accent color (Evergreen default + 5 alternates — everything themed off the token); UI text size (S/M/L); data font (SF Mono/Menlo/custom) + size (11–14); row density (compact 24 / default 28 / relaxed 32).
- **SET-3 Query**: default maxTimeMS; autocomplete on/off; history retention (100/500/1 000/unlimited); count strategy (exact up to N ms then estimate / always estimate).
- **SET-4 Data display**: date format (ISO 8601 UTC / local / relative); number precision; ObjectId display (middle-truncated/full); extended JSON flavor for copy/JSON view (relaxed/canonical); binary display (base64/hex/size-only); max cell preview chars; max auto-expanded tree depth.
- **SET-5 Connections**: default connect/socket timeouts; default read preference; auto-reconnect on/off + max retries; "Forget all Keychain secrets…" (destructive confirm); import/export buttons (same as manager).
- **SET-6 Privacy**: plain statement that all data stays local; crash reports opt-in (default OFF); no analytics.
- **SET-7 Shortcuts**: scrollable read-only reference of every shortcut (KEY table), grouped.
- **SET-8 Advanced**: log level, Open Logs Folder, Reset All Settings (destructive confirm).
- **SET-9 About**: version/build, MongoKitten/driver version, link to repo, acknowledgements.

### CTX — Context menus (right-click; ALL items must be functional)

- **CTX-1 Sidebar · connection**: Connect / Disconnect · New Tab: Monitoring · Edit Connection… · Duplicate · Add/Remove Favorite · Copy URI (secret-stripped) · Create Database… · Refresh · Remove Connection… ⚠️
- **CTX-2 Sidebar · database**: Open Overview · New Collection… · Copy Name · Refresh Collections · Drop Database… ⚠️(type-to-confirm)
- **CTX-3 Sidebar · collection/view**: Open · Open in New Tab · Open Aggregation / Schema / Indexes / Validation · Rename… · Clone Collection… · Copy Name · Copy Namespace (`db.coll`) · Export… · Import… · Delete All Documents… ⚠️ · Drop Collection… ⚠️ (views: Open, Edit Pipeline, Copy Name, Drop View… ⚠️)
- **CTX-4 Tab strip**: Close · Close Others · Close Tabs to the Right · Duplicate Tab
- **CTX-5 Table row / JSON block / Tree node**: View/Edit Document… · Clone… · Copy Document · Copy _id · Copy Value · Copy Field Path · Copy as Canonical Extended JSON · Change Type ▸ (cell) · Delete Document… ⚠️ (multi-selection: Copy N Documents, Delete N Documents… ⚠️)
- **CTX-6 Table column header**: Sort Ascending / Descending / Clear Sort · Hide Column · Show Hidden ▸ · Reset Columns · Autosize Column
- **CTX-7 Query bar**: Copy as mongosh Command · Clear Filter · History ▸ (recent 10) · Save Query…
- **CTX-8 Connection manager row**: Open · Edit… · Duplicate · Favorite toggle · Move to Group ▸ (+ New Group…) · Export This Connection… · Remove… ⚠️
- **CTX-9 DB overview row**: same as CTX-3 relevant subset.
⚠️ = destructive: red text, always confirmed (STATE-4).

### STATE — States, indicators, toasts, dialogs (ALL wired)

- **STATE-1 Empty states** (each with icon, one-line explanation, primary CTA): no connections (2b) · connected but zero databases · empty database (no collections) · empty collection (no documents → CTA Insert/Import) · query returned 0 (show filter, CTA Clear filter) · no indexes beyond `_id` · no saved queries · empty history · no running operations.
- **STATE-2 Loading states**: connecting (sidebar inline spinner on the connection row) · collection list loading (skeleton rows in sidebar) · query running (Run→Cancel + elapsed ms ticking in results header; **skeleton rows in the shape of the table**, never a centered spinner) · overview stats loading (skeleton table) · import/export progress (determinate bar + count + cancel) · schema sampling progress.
- **STATE-3 Error states** (burnt-orange tone, never red): connection failed (auth vs network vs timeout vs TLS — distinct copy per CONN-5) · query error (parse inline at bar; server error banner in results area with server message + "Copy error") · permission denied (explains the required role) · stats unavailable · import row failures (summary with first N errors, exportable). Every error surface has a retry affordance where retry makes sense.
- **STATE-4 Destructive confirmations** (red confirm button, ⌘⌫ never bound): delete document; delete N documents (exact live count in the button label); delete-all-in-collection, drop collection, drop view, drop index, remove connection, forget secrets, kill op (standard confirm); **drop database = type the database name to enable the button**. On profiles marked **prod**: dialog gains a PROD banner strip and requires an extra beat (confirm button enabled after 1.5 s). Read-only connections never show destructive items enabled.
- **STATE-5 Toasts** (top-right of window, stacking, auto-dismiss 4 s, error toasts sticky with ×): success (inserted/updated/deleted counts, index created, export done with Reveal, import summary, copied ✓ minimal), warning (fallback to estimated count, stats stale, reconnected after drop), error (background operation failed). Never toast what the status bar already answers.
- **STATE-6 Connection-loss banner**: slim banner under the toolbar `Connection lost — reconnecting (attempt 2)…` amber; auto-clears on success with a brief "Reconnected" toast; actions in flight fail into their local error states.
- **STATE-7 Staleness indicators**: overview/sidebar counts show "refreshed N min ago" where surfaced (2f) and refresh affordances.
- **STATE-8 Activity**: any in-flight server call reflects in the status bar spinner region; long ops (>10 s) get a cancel affordance.
- **STATE-9 Unsaved-changes guards**: document editor, aggregation editor, validation editor, connection edit sheet — closing with changes prompts Save / Discard / Cancel.
- **STATE-10 Success states**: test-connection pill (2e), save confirmations via sheet dismiss + toast, subtle row flash (accent tint fade) on newly inserted/updated rows.

### KEY — Keyboard shortcuts (single source of truth)

⌘N new connection · ⌘⇧O connection manager · ⌘F search/find-in-results · ⌘⇧F sidebar filter · ⌘K palette · ⌘, settings · ⌘↩ run query · ⌘1/2/3 table/JSON/tree · ⌘I insert · ⌘E edit selection · ⌘⌥C copy document · ⌘Y history · ⌘T new/duplicate tab · ⌘W close tab/sheet · ⌘⇧] / ⌘⇧[ next/prev tab · ⌘S save (sheets/editors) · ⌘⇧N new collection (db context) · ⌘R refresh current view · ⌫ delete selection (with confirm) · Esc cancel/close/clear · ⌘0 toggle sidebar. All hints rendered inline per design.

## 6. Non-functional requirements

- **NFR-1** All listed performance budgets (§4) verified before done.
- **NFR-2** Accessibility: every control keyboard-reachable; VoiceOver labels on icon-only buttons; respects Reduce Motion.
- **NFR-3** Resilience: driver errors never crash the app; every async path has an error branch that lands in a STATE-3 surface; cancellation is clean (no orphaned cursors — kill cursors on page abandon).
- **NFR-4** Security: secrets only in Keychain; URIs logged secret-stripped; no telemetry.
- **NFR-5** Code health: Swift 5 language mode, no force-unwraps in non-test code, `@MainActor` UI state, service layer UI-free (no SwiftUI imports), design tokens only from `Theme.swift` (no inline hex in views).

## 7. Acceptance (definition of "not a mock app")

A build is acceptable when, against a real MongoDB (local Docker `mongo:8` and a remote replica set):

1. Every screen in `design/Workspace Explorations.dc.html` exists and matches visually.
2. Every feature ID above demonstrably works live — every button, menu item, context-menu item, and shortcut does something real or is legitimately disabled (read-only) with a tooltip saying why.
3. Every STATE surface can be triggered and looks designed (pull the network cable, query a 10 M-doc collection, drop a database, import a broken CSV).
4. No placeholder text, no "coming soon", no hardcoded data outside `#Preview`.
5. `swift build` is warning-clean; app runs via `swift run Kalaki`.

## 8. Delivery plan

Work is decomposed into parallel task files in `tasks/` (see `tasks/README.md` for the dependency graph, contracts, and how to run them with parallel agents). Wave 0 lays foundations (theme/components, persistence, Mongo service); Wave 1 builds the designed screens; Wave 2 builds the collection toolset + settings + palette; Wave 3 is the states audit and live-server QA.
