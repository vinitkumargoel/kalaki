# T27 — Command palette (⌘K)

Wave: 2 · Status: DONE · Owner: T27
Depends on: T13 · Parallel with: T20–T26
PRD: PAL-1, KEY, design reference: #1c overlay (styling is normative: 560 pt, 12 px radius, dimmed backdrop, grouped rows, footer hint bar)
Owns: `Sources/Kalaki/Features/Palette/`

## Build

- ⌘K in any workspace window → overlay per #1c: dimmed backdrop `rgba(24,24,22,.22)`, centered card 560 pt at top-110 pt, search field 14 px with Esc hint, grouped results, footer `↑↓ navigate · ↩ open · ⌘↩ open in new tab`.
- **Index**: connections (all profiles), databases + collections/views of *connected* sessions (with mono doc counts per design), and commands. Fuzzy match with bold-highlighted matched substrings (`shop.orders` style namespace rendering); recent-first ranking (persist a small MRU); sections COLLECTIONS / DATABASES / CONNECTIONS / COMMANDS in relevance order, cap 6 per section.
- **Commands registry**: pluggable `PaletteCommand` (title, icon, shortcut hint, availability predicate, action) — register from existing features without palette code changes: Open <coll> in New Tab ⌘↩, New Connection, Open Connection Manager, Switch view Table/JSON/Tree, Insert Document, Export/Import (when T24 present), Open Aggregation/Schema/Indexes/Validation/Monitoring for current context, Refresh, Settings, New/Drop Collection (destructive ones still route through ConfirmCenter after selection).
- Selection: ↑↓ wraps across sections; ↩ default action; ⌘↩ open-in-new-tab where applicable; typing narrows live < 16 ms per keystroke on a 2 000-entry index (pre-tokenized).
- Disconnected connections selectable → connects then opens (reuse SessionHub flow with inline progress row state).
- Read-only/env awareness: rows show env badges; destructive commands hidden on RO profiles.

## Acceptance

- Pixel-match #1c overlay. With two connected servers (~50 namespaces): `ord` surfaces `shop.orders` first with counts per design; keyboard-only round trip opens a collection in a new tab; commands execute; MRU reorders results across relaunch; palette opens < 100 ms every time.

---

## Completion note (T27)

Shipped `Sources/KalakiKit/Features/Palette/` (14 files): design-1c overlay (560 pt card, 110 pt top
inset, `rgba(24,24,22,.22)` scrim, 12 px radius, grouped rows capped at 6, footer hint bar), a
pre-tokenized fuzzy matcher with backward-tightened matches and bold highlight runs, a live
namespace index fed only by real `listDatabases`/`listCollections` calls (doc counts, VIEW/TS/env/RO
badges, connection-name disambiguation once a second server connects), a JSON-persisted MRU, and a
pluggable `PaletteCommandRegistry` (title/symbol/shortcut-hint/availability/priority/destructive)
that features extend without touching palette code. Disconnected connections connect-then-open with
an inline progress row; failures land inline **and** in a toast. Destructive commands are hidden on
read-only profiles and still route through `ConfirmCenter`. Measured on the live server, debug
build: open 2.15–6.45 ms over a 2 001-entry index (budget 100), worst keystroke 4.76–14.83 ms
(budget 16). PRD: PAL-1, KEY.

Registration symbols for the integrator: `PaletteSelfTests.cases`, `PaletteSnapshots.cases`,
`PaletteSmokeSteps.cases`, plus `PaletteModule.install()` as the **last** line of
`KalakiModules.installAll()`. Handoff to T01: fold `PaletteTheme.scrim` / `cardBackground` /
`cardBorder` / `cardShadow` into `UI/Theme.swift`.
