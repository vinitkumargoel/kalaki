# T22 — Indexes tab

Wave: 2 · Status: TODO · Owner: —
Depends on: T13 · Parallel with: T20, T21, T23–T27
PRD: IDX-1..3, STATE-1/2/4, design language (table styled like #2f)
Owns: `Sources/Mango/Features/Indexes/`

## Build

- Registers `TabKind.indexes`; opened from CTX-3 / palette.
- **Table** (IDX-1, #2f-style grid): name (mono), key spec (`placedAt ↓ · status ↑` mono with arrows; text/geo/hashed/wildcard rendered by kind), type chip, size, usage ops count + since (from `$indexStats`), properties chips (UNIQUE / TTL 3600s / PARTIAL / SPARSE / HIDDEN / CASE-INS); `_id_` row present but drop/hide disabled with tooltip. Header: `＋ New Index`, ⟳; footer summary `6 indexes · 148 MB`.
- **Create Index sheet** (IDX-2): field rows (name autocomplete from SchemaCache if present + direction toggle ↑/↓, reorderable, add/remove) or special type selector (text/2dsphere/hashed/wildcard with pattern); options: unique, TTL seconds (numeric, only when single date field), partial filter (BSONEditor), collation case-insensitive shortcut + full collation disclosure, sparse, hidden, name auto-generated but editable. Create → progress (build happens server-side; poll `currentOp` for index build on big collections, else immediate) → success toast + refresh. Server errors verbatim in sheet (burnt orange, e.g. duplicate key on unique).
- **IDX-3**: Drop Index (destructive confirm, prodWeight on prod); Hide/Unhide via collMod (confirm explaining planner impact). Context menu on rows: Copy Key Spec (mongosh `createIndex` command), Drop…, Hide/Unhide.
- Empty state: only `_id` → EmptyState "Only the default index" + New Index CTA (STATE-1). Loading: skeleton rows.
- Read-only profiles: create/drop/hide disabled + tooltips.

## Acceptance

- Against seed: create compound (status↑, placedAt↓), unique (fails correctly on dup data — error shown verbatim), TTL (verify server `expireAfterSeconds`), partial (verify partialFilterExpression round-trip); usage counts change after running queries that use the index; drop + hide verified via mongosh `getIndexes`; `_id_` protected.
