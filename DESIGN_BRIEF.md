# Design Brief — Native macOS MongoDB Explorer

Working title: none yet (repo name is `mongo_swift`). Feel free to propose a product name.

## What the product is

A native macOS application (built in Swift) for exploring and managing MongoDB databases. It sits in the same category as MongoDB Compass, Studio 3T, and TablePlus, but its identity is: fast, lightweight, low memory footprint, native Mac feel. Users manage multiple server connections, browse databases and collections, run queries, view and edit documents, build aggregation pipelines, and manage indexes.

## Ground rules for you (the designer)

- **You own the layout.** This brief deliberately does not dictate layouts, panel arrangements, navigation patterns, or component placement. Decide all of that yourself.
- **Light theme only** for v1. Pick any accent color you like. Design the settings so a theme option could be added later without redesign.
- This is a **professional developer tool**. Expect dense data everywhere: tables with many columns, deeply nested JSON, very long field names and IDs. Truncation, overflow, and wide-content behavior must be designed, not left to chance.
- **Native macOS conventions**: menu bar, toolbars, sheets, context menus, drag and drop, and keyboard-first workflows. Power users should rarely need the mouse.
- Every screen needs its **empty, loading, and error states** designed. A checklist is at the end.

## Who uses it

Backend developers, data engineers, and DevOps engineers who work with MongoDB daily. They know MongoDB concepts already — no hand-holding, no marketing copy inside the app. They value speed, information density, and keyboard shortcuts.

---

## Features

### 1. Connection management

- List of saved connections with favorites, groups/folders, and search.
- Color label and environment badge per connection (dev / staging / production) so users always know which environment they are touching.
- Create/edit connection two ways: paste a connection string (`mongodb://` or `mongodb+srv://`) or fill a form — the two stay in sync.
- Authentication methods: none, username/password (SCRAM), X.509 certificate, LDAP, Kerberos, AWS IAM.
- TLS/SSL configuration: CA file, client certificate/key, allow-invalid-certificates toggle.
- SSH tunnel: host, port, auth by password or private key.
- Advanced options: read preference, replica set name, default database, connect timeout.
- **Read-only mode** toggle per connection — blocks every write operation for that connection.
- "Test connection" with clear feedback states: idle, testing, success, failure (with reason).
- Multiple connections can be open and connected at the same time.
- Connection status (connected / reconnecting / error) always visible somewhere while working.
- Import/export of the connection list. Passwords and keys live in the macOS Keychain (worth surfacing as a trust signal, e.g., in settings).
- Recent connections surfaced on first launch / welcome.

### 2. Exploring a cluster

- Hierarchical exploration: connection → databases → collections and views.
- Per-collection quick facts visible while browsing (document count, size).
- Filter/search within the hierarchy to jump to a database or collection quickly.
- Create and drop databases; create, drop, rename, and clone collections.
- Collection creation options: capped collection, time-series collection, clustered index, custom collation, validation rules.
- Views (read-only collections defined by an aggregation pipeline) shown as distinct from normal collections.
- Context menus carrying all relevant actions at each level.
- Manual refresh, with some indication that displayed stats can be stale.
- Multiple collections open for work at the same time — how (tabs, windows, splits) is your call.

### 3. Database overview (a database is selected)

- A sortable table of that database's collections showing: name, document count, average document size, total data size, storage size, number of indexes, total index size.
- Database-level totals (collections, total size, total indexes).
- Per-row actions (open, drop, etc.) and an entry point to create a collection.

### 4. Collection workspace (a collection is selected)

The collection is where users spend most of their time. It has six functional areas — organize and expose them however you see fit.

**a. Documents and querying**

- Query inputs: filter (primary, used constantly), plus projection, sort, skip, limit, collation, and max execution time (secondary, used occasionally).
- Autocomplete in the filter for field names (from sampled schema) and MongoDB operators.
- Three result representations the user can switch between:
  - **Table view** — one document per row; must handle nested objects/arrays, show a type indicator per cell, allow hiding/reordering columns.
  - **JSON view** — syntax-highlighted text; extended JSON types (ObjectId, Date, Decimal128, Binary, etc.) clearly distinguishable.
  - **Tree view** — expandable/collapsible nested structure.
- Pagination, total (or estimated) count, and query execution time shown with results.
- Document actions: edit inline, edit in a full editor, insert new, clone, delete. Field-level actions: edit value, change type, add field, remove field. Edits are applied explicitly (confirmed), never silently on keystroke.
- Bulk operations: update-many and delete-many against the current filter, with a confirmation that states how many documents will be affected.
- **Query history** (automatic) and **saved queries** (named, per collection or global — your call how they're browsed).
- Copy actions: document as JSON, field path, field value, current query as a mongosh command.
- Export current results to JSON or CSV. Import JSON or CSV into the collection with a field-mapping step, progress, and a completion summary.

**b. Aggregation pipeline builder**

- Build a pipeline stage by stage: choose the stage operator, edit the stage body, enable/disable individual stages, reorder stages.
- Live preview of sample output after each stage.
- Toggle to a raw full-pipeline text mode and back.
- Run the full pipeline; results use the same table/JSON/tree views as documents.
- Save/name pipelines; copy pipeline out as code; create a MongoDB view from a pipeline.

**c. Schema analysis**

- Sampled schema of the collection: every field with the types found, percentage coverage, and sample values; nested fields expandable.
- Lightweight value summaries where they make sense (numeric ranges, most frequent values).
- Clicking a field/value can seed a query in the documents area.

**d. Indexes**

- Index list: name, key specification, type (single/compound/unique/TTL/partial/text/geospatial/wildcard/hashed), size on disk, usage count, properties (hidden, sparse, etc.).
- Create-index builder: pick fields and sort direction, options for unique, TTL seconds, partial filter expression, case-insensitive collation, sparse, hidden.
- Drop index and hide/unhide index, each with confirmation.

**e. Validation rules**

- View and edit the collection's JSON Schema validation, validation level (off / moderate / strict), and validation action (warn / error).
- Show sample documents that currently match and currently fail the rules.

**f. Explain plan**

- Run explain on the current query or pipeline.
- Present the winning plan, documents examined vs. returned, index keys examined, execution time, and which index was used — with a clear warning presentation when the query is a full collection scan (COLLSCAN).

### 5. Server and monitoring

- Server info: MongoDB version, host, topology (standalone / replica set with member states / sharded), uptime.
- Live metrics with simple charts: operations per second, active connections, memory, network in/out.
- Current operations list with running time per operation, and the ability to kill an operation (with confirmation).

### 6. Safety and destructive actions

- Every destructive action — drop database, drop collection, drop index, delete document, delete many, kill operation — requires explicit confirmation.
- The most dangerous (drop database) requires typing the database name to confirm.
- On connections labeled production, confirmations carry extra visual weight.
- On read-only connections, all write actions are visibly disabled with a short explanation of why.

### 7. Settings

- **General**: default query limit, default sort, confirmation behavior preferences.
- **Appearance**: accent color choice, font and font size for data/editor areas. (Theme is light-only for now; leave room for a theme setting later.)
- **Query**: default timeout, autocomplete on/off, history retention length.
- **Data display**: date format, number precision, extended-JSON display style, table cell truncation behavior.
- **Connections**: Keychain note, import/export connections, defaults for new connections.
- **Privacy**: everything stays local; optional crash-report opt-in.
- **Keyboard shortcuts**: a browsable reference of all shortcuts.
- **About**: version, update check.

### 8. App-wide

- Global search / command palette: jump to any connection, database, or collection and invoke commands from the keyboard.
- Non-blocking notifications/toasts for async outcomes: long query finished, import complete, connection lost/restored.
- Multi-window support.

---

## Screens and states to deliver

1. Welcome / first launch — both the "no connections yet" state and the "recent connections" state.
2. Connection manager (list, groups, search).
3. New/edit connection — covering all auth methods, TLS, SSH tunnel, and advanced options; test-connection states: idle, testing, success, failure.
4. Main workspace with an active connection (structure is yours).
5. Database overview.
6. Collection — documents area in all three result views (table, JSON, tree), including whatever collapsed/expanded treatment you give the secondary query inputs.
7. Document editor — editing an existing document and inserting a new one.
8. Bulk update and bulk delete flow with confirmation.
9. Aggregation builder — stage mode and raw text mode.
10. Schema analysis.
11. Indexes list and create-index flow.
12. Validation editor.
13. Explain plan results — including the COLLSCAN warning treatment.
14. Import flow (file pick → field mapping → progress → summary) and export flow.
15. Query history and saved queries.
16. Server monitoring dashboard and current operations.
17. Settings — every section listed above.
18. Command palette / global search.
19. **Empty states**: no connections; connected but no databases; database with no collections; collection with no documents; query returning zero results; no indexes beyond `_id`; no saved queries; empty query history.
20. **Loading states**: connecting to a server; loading database/collection lists; query running (with a cancel affordance); long-running import/export.
21. **Error states**: connection failed — authentication error, network unreachable, and timeout should read differently; query error (bad syntax vs. server error); permission denied; connection lost mid-session (and recovery).
22. **Confirmation dialogs**: drop database (type-to-confirm), drop collection, delete document, delete many (with affected count), drop index, kill operation — including the heavier production-connection variant.

## Out of scope for v1

Do not design these, but avoid decisions that would make them impossible later: dark theme, user/role management, GridFS browser, embedded shell/REPL, natural-language (AI) query generation, charts/dashboards over data, team sync/sharing features.
