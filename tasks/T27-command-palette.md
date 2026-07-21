# T27 — Command palette (⌘K)

Wave: 2 · Status: TODO · Owner: —
Depends on: T13 · Parallel with: T20–T26
PRD: PAL-1, KEY, design reference: #1c overlay (styling is normative: 560 pt, 12 px radius, dimmed backdrop, grouped rows, footer hint bar)
Owns: `Sources/Mango/Features/Palette/`

## Build

- ⌘K in any workspace window → overlay per #1c: dimmed backdrop `rgba(24,24,22,.22)`, centered card 560 pt at top-110 pt, search field 14 px with Esc hint, grouped results, footer `↑↓ navigate · ↩ open · ⌘↩ open in new tab`.
- **Index**: connections (all profiles), databases + collections/views of *connected* sessions (with mono doc counts per design), and commands. Fuzzy match with bold-highlighted matched substrings (`shop.orders` style namespace rendering); recent-first ranking (persist a small MRU); sections COLLECTIONS / DATABASES / CONNECTIONS / COMMANDS in relevance order, cap 6 per section.
- **Commands registry**: pluggable `PaletteCommand` (title, icon, shortcut hint, availability predicate, action) — register from existing features without palette code changes: Open <coll> in New Tab ⌘↩, New Connection, Open Connection Manager, Switch view Table/JSON/Tree, Insert Document, Export/Import (when T24 present), Open Aggregation/Schema/Indexes/Validation/Monitoring for current context, Refresh, Settings, New/Drop Collection (destructive ones still route through ConfirmCenter after selection).
- Selection: ↑↓ wraps across sections; ↩ default action; ⌘↩ open-in-new-tab where applicable; typing narrows live < 16 ms per keystroke on a 2 000-entry index (pre-tokenized).
- Disconnected connections selectable → connects then opens (reuse SessionHub flow with inline progress row state).
- Read-only/env awareness: rows show env badges; destructive commands hidden on RO profiles.

## Acceptance

- Pixel-match #1c overlay. With two connected servers (~50 namespaces): `ord` surfaces `shop.orders` first with counts per design; keyboard-only round trip opens a collection in a new tab; commands execute; MRU reorders results across relaunch; palette opens < 100 ms every time.
