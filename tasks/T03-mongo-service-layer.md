# T03 — Mongo service layer & BSON bridge

Wave: 0 · Status: DONE · Owner: T03
Depends on: T02 for `ConnectionProfile` type only (stub a minimal copy if starting first; reconcile before merge) · Parallel with: T01, T02
PRD: CONN-5/7/8, NAV-5 (data), QRY-3/4, CRUD-*, DBOV data, AGG/SCHEMA/IDX/VALID/EXPLAIN/MON data, NFR-1/3/4
Owns: `Sources/Kalaki/Mongo/`

## Goal

Everything that talks to MongoDB, plus the BSON value bridge every view renders through. **No SwiftUI imports under `Mongo/`.** Use the MongoKitten cheat sheet in `tasks/README.md` — the APIs listed there are verified against the checked-out 7.9 source.

## Build

1. **`MongoSession` actor** per README contract. Connect via `MongoDatabase.lazyConnect` with the URI rebuilt from profile + Keychain secret; state machine `disconnected/connecting/connected/reconnecting/error` published over `AsyncStream` (CONN-7); auto-reconnect with capped backoff when a call fails on a dead pool. All ops async, honor `Task` cancellation, and map failures to `KalakiError` (auth codes 18/8000, unauthorized 13, network vs timeout vs TLS by underlying NIO error — CONN-5/STATE-3 classification lives HERE, once).
2. **Reads**: `listDatabases` via raw `{listDatabases:1}` (names + sizeOnDisk); `listCollections(db:)` merging `listCollections` with per-collection `$collStats {storageStats,count}` aggregation (docs, avgObjSize, size, storageSize, nindexes, totalIndexSize; views detected by type, no stats); `runQuery(QuerySpec)` via find builder (filter/projection/sort/skip/limit/maxTimeMS; collation via raw find command when set) timed with `ContinuousClock`; `countDocuments` with `maxTimeMS` + fast-estimate fallback (`count` without filter / `$collStats` count) returning `CountResult{value, isEstimate}`; `aggregate` with page wrapping; `sampleDocuments` via `$sample`.
3. **Writes** (ALL gated: `guard !profile.isReadOnly else { throw KalakiError.readOnlyProfile }` — CONN-8 service-side): insert, replaceByID (with optional expected-version precondition doc for CRUD-2 conflict check), setFields ($set by _id), deleteByIDs, updateMany/deleteMany returning server counts, createCollection (capped/timeseries/clustered/collation/validator options doc), dropCollection, renameCollection (admin command), cloneCollection (aggregate `$out` with progress callback), createDatabase (create first collection), dropDatabase.
4. **Indexes/validation/explain**: listIndexes + `$indexStats` merge; createIndex (full options incl. partialFilterExpression, TTL, collation, hidden); dropIndex; collMod for hidden toggle + validator/level/action; `explain` via find-builder `.explain(...)` and raw explain for aggregations.
5. **Server/monitoring**: `serverInfo()` = buildInfo + hello (version, hosts, setName, primary, topology, uptime from serverStatus); `serverStatus()` snapshot struct for MON-2 (opcounters, connections, mem, network); `currentOps()`; `killOp(opid)` (gated destructive-but-not-write: allowed on read-only? NO — treat as mutation, gate it).
6. **`test()`** (CONN-5): phased probe — DNS/SRV resolve → TCP+handshake → auth → hello+buildInfo; reports phase reached, elapsed ms, and classified failure; cancellable.
7. **`BSONBridge`** per contract:
   - `parseRelaxed`: tolerant tokenizer→BSON for QRY-3 (unquoted keys, single quotes, trailing commas, `ObjectId("…")`, `ISODate("…")`/`Date(…)`, `NumberDecimal("…")`, `NumberLong(…)`, `true/false/null`, nested docs/arrays, `$operators`). Positioned `KalakiError.parse` errors. This one parser serves filters, sorts, projections, document editors, validation editor, aggregation stages.
   - `display`/`typeName`/`color` for every Primitive incl. Binary subtype summaries, Timestamp, Regex, MinKey/MaxKey.
   - **Decimal128 → string**: extract `low`/`high` via `Mirror`, implement IEEE 754-2008 BID decode (special-case NaN/±Inf via public props). Unit-test against known vectors (1, -1, 0.1, 1E+3, 9.999999999999999999999999999999999E+6144, NaN, -Inf).
   - `extendedJSON` (relaxed + canonical, pretty) and `mongoshCommand(for:)` (QRY-7).
8. **CLI selftest** (headless verification of this whole task): `swift run Kalaki --selftest mongodb://localhost:27017` runs create-db → insert → query → count → index → aggregate → schema-sample → rename → export-roundtrip of BSONBridge → drop, printing ✓/✗ per step, exit code accordingly. Guard app launch behind absence of the flag.
9. **Unit tests**: parseRelaxed matrix (incl. error positions), Decimal128 vectors, extendedJSON round-trip, mongosh serializer.

## Acceptance

- `--selftest` passes fully against local Docker `mongo:8`, and each step actually round-trips server data (verify with `mongosh` spot checks).
- Read-only profile: every mutating method throws `readOnlyProfile` (test).
- `swift test` green. No SwiftUI anywhere under `Mongo/`.

## Completion note (T03)

Shipped under `Sources/KalakiKit/Mongo/` (path moved from `Sources/Kalaki/Mongo/` by T00's layout): `MongoSession` actor,
`SessionHub`, `KalakiError` + `MongoErrorClassifier`, `MongoTypes`, `MongoReachabilityProbe`, `MongoURIRewriter`,
`ConnectionProfileBridge`, and `BSONBridge/` (relaxed parser, extended-JSON writer, `KalakiDecimal128`, raw-BSON sentinel).
Decimal128 is decoded twice-over — a raw-BSON byte sentinel on the primary path and `Mirror` + `byteSwapped` recovery of the
driver stub as fallback — and verified against 12 BID vectors plus live `playground.mixed_types` and `shop.orders.total`.
CONN-5 classification is driven by all six real failures (refused, unroutable, bad DNS, auth-required-no-creds, wrong
password, reader write) using an admin authorization probe on success and a single-connection handshake refinement on failure.
Verified: `swift build` clean/warning-free, `swift test --filter Mongo` 93 passed / 0 failures, `MongoSelfTests` 34/34 PASS,
`swift run Kalaki --selftest all` 4/4 PASS, snapshot render 1 written / 0 failed. Scratch DB `kalaki_test_t03_selftest` is
dropped after every run. Registration for the integrator: add `MongoSelfTests.cases` (area `"mongo"`) to `Registry.selfTests`.

### Wave-0 integration note (integrator)

- `MongoSelfTests.cases` wired into `Support/Registry.swift`; `--selftest mongo` runs all 34 live
  cases green, including the two Decimal128 checks over real `shop.orders` totals.
- No duplicate `ConnectionProfile: MongoConnectionDescribing` materialised — `Mongo/ConnectionProfileBridge.swift`
  is the only conformance and stays.
- Event-loop leak fixed: every `MongoCluster` now runs on one process-wide
  `MongoSession.eventLoopGroup` via `MongoSession.makeCluster`. `MongoCluster.disconnect()` never
  shut its private group down, so connect / Test Connection / each reconnect attempt stranded a
  thread. The `refineConnectFailure` probe still allocates one (the public
  `MongoConnection.connect(settings:)` takes no group) — documented at the call site.
- `tasks/README.md` §Shared contracts updated to the real `MongoSession` initialisers.
