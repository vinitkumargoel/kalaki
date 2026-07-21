# T03 — Mongo service layer & BSON bridge

Wave: 0 · Status: TODO · Owner: —
Depends on: T02 for `ConnectionProfile` type only (stub a minimal copy if starting first; reconcile before merge) · Parallel with: T01, T02
PRD: CONN-5/7/8, NAV-5 (data), QRY-3/4, CRUD-*, DBOV data, AGG/SCHEMA/IDX/VALID/EXPLAIN/MON data, NFR-1/3/4
Owns: `Sources/Mango/Mongo/`

## Goal

Everything that talks to MongoDB, plus the BSON value bridge every view renders through. **No SwiftUI imports under `Mongo/`.** Use the MongoKitten cheat sheet in `tasks/README.md` — the APIs listed there are verified against the checked-out 7.9 source.

## Build

1. **`MongoSession` actor** per README contract. Connect via `MongoDatabase.lazyConnect` with the URI rebuilt from profile + Keychain secret; state machine `disconnected/connecting/connected/reconnecting/error` published over `AsyncStream` (CONN-7); auto-reconnect with capped backoff when a call fails on a dead pool. All ops async, honor `Task` cancellation, and map failures to `MangoError` (auth codes 18/8000, unauthorized 13, network vs timeout vs TLS by underlying NIO error — CONN-5/STATE-3 classification lives HERE, once).
2. **Reads**: `listDatabases` via raw `{listDatabases:1}` (names + sizeOnDisk); `listCollections(db:)` merging `listCollections` with per-collection `$collStats {storageStats,count}` aggregation (docs, avgObjSize, size, storageSize, nindexes, totalIndexSize; views detected by type, no stats); `runQuery(QuerySpec)` via find builder (filter/projection/sort/skip/limit/maxTimeMS; collation via raw find command when set) timed with `ContinuousClock`; `countDocuments` with `maxTimeMS` + fast-estimate fallback (`count` without filter / `$collStats` count) returning `CountResult{value, isEstimate}`; `aggregate` with page wrapping; `sampleDocuments` via `$sample`.
3. **Writes** (ALL gated: `guard !profile.isReadOnly else { throw MangoError.readOnlyProfile }` — CONN-8 service-side): insert, replaceByID (with optional expected-version precondition doc for CRUD-2 conflict check), setFields ($set by _id), deleteByIDs, updateMany/deleteMany returning server counts, createCollection (capped/timeseries/clustered/collation/validator options doc), dropCollection, renameCollection (admin command), cloneCollection (aggregate `$out` with progress callback), createDatabase (create first collection), dropDatabase.
4. **Indexes/validation/explain**: listIndexes + `$indexStats` merge; createIndex (full options incl. partialFilterExpression, TTL, collation, hidden); dropIndex; collMod for hidden toggle + validator/level/action; `explain` via find-builder `.explain(...)` and raw explain for aggregations.
5. **Server/monitoring**: `serverInfo()` = buildInfo + hello (version, hosts, setName, primary, topology, uptime from serverStatus); `serverStatus()` snapshot struct for MON-2 (opcounters, connections, mem, network); `currentOps()`; `killOp(opid)` (gated destructive-but-not-write: allowed on read-only? NO — treat as mutation, gate it).
6. **`test()`** (CONN-5): phased probe — DNS/SRV resolve → TCP+handshake → auth → hello+buildInfo; reports phase reached, elapsed ms, and classified failure; cancellable.
7. **`BSONBridge`** per contract:
   - `parseRelaxed`: tolerant tokenizer→BSON for QRY-3 (unquoted keys, single quotes, trailing commas, `ObjectId("…")`, `ISODate("…")`/`Date(…)`, `NumberDecimal("…")`, `NumberLong(…)`, `true/false/null`, nested docs/arrays, `$operators`). Positioned `MangoError.parse` errors. This one parser serves filters, sorts, projections, document editors, validation editor, aggregation stages.
   - `display`/`typeName`/`color` for every Primitive incl. Binary subtype summaries, Timestamp, Regex, MinKey/MaxKey.
   - **Decimal128 → string**: extract `low`/`high` via `Mirror`, implement IEEE 754-2008 BID decode (special-case NaN/±Inf via public props). Unit-test against known vectors (1, -1, 0.1, 1E+3, 9.999999999999999999999999999999999E+6144, NaN, -Inf).
   - `extendedJSON` (relaxed + canonical, pretty) and `mongoshCommand(for:)` (QRY-7).
8. **CLI selftest** (headless verification of this whole task): `swift run Mango --selftest mongodb://localhost:27017` runs create-db → insert → query → count → index → aggregate → schema-sample → rename → export-roundtrip of BSONBridge → drop, printing ✓/✗ per step, exit code accordingly. Guard app launch behind absence of the flag.
9. **Unit tests**: parseRelaxed matrix (incl. error positions), Decimal128 vectors, extendedJSON round-trip, mongosh serializer.

## Acceptance

- `--selftest` passes fully against local Docker `mongo:8`, and each step actually round-trips server data (verify with `mongosh` spot checks).
- Read-only profile: every mutating method throws `readOnlyProfile` (test).
- `swift test` green. No SwiftUI anywhere under `Mongo/`.
