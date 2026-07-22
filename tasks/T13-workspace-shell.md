# T13 — Workspace shell: window, sidebar tree, tabs, status bar (design 1a)

Wave: 1 · Status: DONE · Owner: T13
Depends on: T01, T02, T03 · Parallel with: T10–T12 (T14/T18 build on this — land its contracts early)
PRD: SHELL-1..5, NAV-1..5, CTX-1..4, STATE-2/6/7, KEY
Design: #1a frame (sidebar, toolbar, tab strip, status bar) + #2f sidebar variant — pixel-faithful
Owns: `Sources/Kalaki/Features/Workspace/` (+ `SessionHub` if T03 didn't already place it)

## Build

1. **`SessionHub`** (@MainActor): registry mapping profile id → `MongoSession` + published session state; single entry point `openWorkspace(profile:)` used by T10/T11. One workspace `WindowGroup` scene; window restores per SET-1 (persist open tabs + expansion state).
2. **Window frame**: hidden title bar; sidebar 232 pt `#EDECEA` with 48 pt traffic-light header; content column: 48 pt toolbar (`#F7F6F5`, breadcrumb `db › coll`, right actions ＋ Insert ⌘I / Export / ⟳ — these dispatch to the active tab via an `TabActions` protocol so T14/T17/T24 attach real handlers); 34 pt tab strip (`#F1F0EE`, document-style tabs per design: active white with border, × close, ＋ button); tab content host; 26 pt status bar.
3. **Sidebar tree** (NAV-1..5): all saved profiles as roots (status dot, name, env badge, RO badge); expand triggers connect-on-demand (inline spinner row state; classified error row state with Retry on failure); children: databases (▤ icon, ▸/▾) → collections with right-aligned mono short-counts (`12.4k` formatting helper) and views with VIEW badge. Selection/accent tints per design. Filter field "Filter databases… ⌘⇧F" (NAV-2): live fuzzy filter + match highlight + Esc clears. Counts refresh per NAV-5 (expose `refresh(db:)` the other tasks call after mutations). Skeleton rows while a level loads (STATE-2). Footer `＋ New Connection ⌘N` → T12 sheet.
4. **Tabs** (SHELL-2): typed `TabKind` enum (documents/overview/aggregation/schema/indexes/validation/explain/monitoring) with a registry so later tasks plug content views in **without editing tab-strip code**; per-tab state preservation; click collection → open-or-focus its Documents tab; ⌘-click → always new tab; DB click → Overview tab. ⌘T ⌘W ⌘⇧]/⌘⇧[ per KEY. CTX-4 menu (Close/Others/Right/Duplicate) fully working. Unclaimed TabKinds (before Wave 2 lands) must not appear anywhere — no placeholder tabs.
5. **Context menus**: CTX-1 (connection), CTX-2 (database), CTX-3 (collection/view) — every item implemented here EXCEPT: Export…/Import… (post `TabActions` to T24, disabled until T24 registers — mark in completion note), Open Aggregation/Schema/etc. (open the TabKind — works once Wave 2 registers content). Implement here: Connect/Disconnect, Edit (→T12), Duplicate, Favorite, Copy URI (redacted), Create Database… (name+first-collection sheet), Refresh, Remove Connection…, New Collection… (reuse T18's sheet if landed, else own it and tell T18), Copy Name/Namespace, Rename…, Clone Collection… (progress toast), Delete All Documents…, Drop Collection…, **Drop Database… with type-to-confirm**, all destructive through ConfirmCenter with prodWeight on prod profiles (STATE-4).
6. **Status bar** (SHELL-3): dot + `Connected · name` + env badge always; right side = active tab's status text via `TabActions`; reconnecting state (amber dot + text) driven by session state stream; activity spinner region.
7. **Connection-loss banner** (STATE-6): slim amber banner under toolbar on `reconnecting`, attempt counter, auto-clear + "Reconnected" toast.
8. **Menu bar completion**: attach real handlers for View/Go/Collection menus scoped to this window (T01's registry).

## Acceptance

- Pixel-match #1a frame (empty content area is fine pre-T14) and #2f sidebar state. Against Docker Mongo: expand → live DBs/collections with real counts; filter works; every CTX-1/2/3 item listed above works live (create DB, rename, clone with progress, drop with type-to-confirm); kill the container mid-session → banner → restart → auto-reconnect + toast. Tabs open/close/reorder/persist across relaunch.

## Completion note (T13)

Shipped `Sources/KalakiKit/Features/Workspace/`: `WorkspaceModel` (tabs, chrome, every CTX action),
`WorkspaceSidebarModel` (lazy connection→database→collection tree with live `listDatabases` /
`listCollections`+`$collStats` counts, fuzzy filter, skeleton/error rows), the 1a frame
(232 pt sidebar · 48 pt toolbar · 34 pt tab strip · content host · 26 pt status bar), CTX-1/2/3/4
menus, the four create/rename/clone sheets, STATE-6 reconnect banner + toast, SET-1 layout
persistence (`WorkspaceStateStore`) and the menu-bar handlers for View/Go/Collection.
Covers SHELL-1..5, NAV-1..5, CTX-1..4, STATE-2/3/4/6/7/8, KEY (⌘T ⌘W ⌘⇧] ⌘⇧[ ⌘⇧F ⌘0 ⌘R ⌘⇧N ⌘I).
Extension point: `TabKind` + `TabContentRegistry.register(_:view:)` — a later feature adds a tab
kind with one enum case plus one registration call and never touches tab-strip code; unregistered
kinds are offered nowhere (`TabKind.isOfferable`), so there are no placeholder tabs.
Verified: `swift build` warning-clean · `swift test --filter WorkspaceTests` 22/22 (which runs the
16 live `WorkspaceSelfTests` cases through `SelfTestRunner` and renders all 29 snapshot cases).
Handoffs: integrator must add `WorkspaceSelfTests.cases` / `WorkspaceSnapshots.cases` /
`WorkspaceSmokeSteps.cases` to `Support/Registry.swift` and call `WorkspaceModule.install()` from
the module-installation hook; T24 sets `WorkspaceIntegration.exportCollection` / `.importCollection`
(the CTX-3 items are disabled with an explaining tooltip until then); T12 may set
`WorkspaceIntegration.editConnection` / `.newConnection` (they fall back to the connection manager);
T18 may reuse `NewCollectionSheet`.
