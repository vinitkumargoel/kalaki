# Kalaki — implementation task system (STARTUP — read me first)

This folder decomposes `../PRD.md` into tasks that can be executed by **parallel implementation agents**. Every agent must read, in order:

1. `../PRD.md` — the requirements (task files cite its requirement IDs; the PRD text is normative).
2. `../design/Workspace Explorations.dc.html` — open in a browser. Pixel truth for screens 1a, 2a–2f. Design tokens are in PRD §3.1.
3. `../DESIGN_BRIEF.md` — background feature brief (context only; PRD wins on conflict).
4. This README — contracts, conventions, graph.
5. Your task file — scope, wiring checklist, acceptance.

**Prime directive: no mock app.** Every rendered value comes from a live MongoDB call. Every visible control works. Sample data may exist only inside SwiftUI `#Preview` blocks. If your task file and this rule conflict with effort, the rule wins.

---

## Current repo state (already done — do not redo)

- SwiftPM package `Kalaki` builds: `Package.swift` targets macOS 14, depends on **MongoKitten 7.9** (resolved, compiles, ~65 s clean build).
- `Sources/Kalaki/main.swift` is a throwaway scaffold — T01 replaces it with the real app entry.
- Design file + its `support.js` runtime are vendored in `design/`.

Build/run: `swift build` · `swift run Kalaki`. Warning-clean builds are part of done.

## Test servers

- Local (safe, use for everything): `docker run -d -p 27017:27017 --name kalaki-mongo mongo:8` → `mongodb://localhost:27017`. Seed data: T31 owns `Scripts/seed.sh` (e-commerce dataset: shop/analytics/logs DBs mirroring the design). Until it exists, seed ad hoc with `mongosh`.
- The user's home-server MongoDB (see the `prod-mongo-access` skill if available to you) is **production — read-only verification only**, never mutation tests.

## Task graph

```
Wave 0 (parallel)      T01 app shell + design system
                       T02 models, persistence, keychain, URI, settings store
                       T03 mongo service layer + BSON bridge  (has CLI selftest)

Wave 1 (parallel,      T10 welcome (2a/2b)          [T01 T02 T03]
 after Wave 0)         T11 connection manager (2c)  [T01 T02 T03]
                       T12 edit sheet + test (2d/2e)[T01 T02 T03]
                       T13 workspace shell (1a)     [T01 T02 T03]
                       T18 database overview (2f)   [T13]
                       T14 query bar + execution    [T13]
                       T15 table view               [T14]
                       T16 json + tree views        [T14]
                       T17 document CRUD            [T15]

Wave 2 (parallel)      T20 aggregation builder      [T14 T16]
                       T21 schema analysis          [T13]
                       T22 indexes                  [T13]
                       T23 validation + explain     [T14]
                       T24 import/export data       [T13 T17]
                       T25 monitoring               [T13]
                       T26 settings window          [T01 T02]
                       T27 command palette          [T13]

Wave 3 (serial, last)  T30 states/interaction/read-only/a11y audit   [everything]
                       T31 live QA, seed script, performance budgets [everything]
```

Inside Wave 1, T14→T15→T17 form a chain; T16 forks off T14. A single strong agent can take the whole chain (T14+T15+T16+T17) if you prefer fewer handoffs. T26 (settings) only needs Wave 0 — it can start alongside Wave 1.

### Claiming and status

Each task file has a header line `Status: TODO · Owner: —`. When you start, set `Status: IN PROGRESS · Owner: <agent/branch>`; when done, `Status: DONE` plus a 2–5 line completion note at the bottom of the file (what shipped, anything follow-on). Never start a task whose dependencies aren't DONE unless you're coding strictly against the contracts below.

### Git / parallelism

One branch (or worktree) per task: `task/T13-workspace-shell`. Merge into `main` in wave order; rebase before merge. **File ownership prevents conflicts** — each task owns the directories listed in its file; touching another task's files requires it to be DONE (then it's shared). Cross-cutting registration points (adding your screen to tab routing, menus, palette commands) are marked in each task as "integration points" — keep those diffs minimal.

---

## Shared contracts (Wave 0 must implement EXACTLY these shapes; later waves code against them)

Directory layout:

```
Sources/Kalaki/
  App/          KalakiApp.swift, AppDelegate.swift, MenuCommands.swift        (T01)
  UI/           Theme.swift, Components/ (badges, buttons, KeyHint, EmptyState,
                Skeleton, ErrorBanner, ToastCenter, ConfirmCenter)           (T01)
  Models/       ConnectionProfile.swift, Stores/ (ProfilesStore, SettingsStore,
                HistoryStore, KeychainVault), MongoURI.swift                 (T02)
  Mongo/        MongoSession.swift, SessionHub.swift, BSONBridge/            (T03)
  Features/     Welcome/ Connections/ Workspace/ Documents/ Overview/
                Aggregation/ Schema/ Indexes/ Validation/ Explain/
                ImportExport/ Monitoring/ Settings/ Palette/                 (T10+)
```

Key types (signatures are the contract; bodies are the implementer's business):

```swift
// T01 — UI
enum Theme { /* static Color/Font/metric tokens named after PRD §3.1 */ }
@MainActor final class ToastCenter: ObservableObject {
    static let shared: ToastCenter
    // All three take the same optional inline action.
    func success(_ msg: String, action: (label: String, run: () -> Void)? = nil)
    func warning(_ msg: String, action: (label: String, run: () -> Void)? = nil)
    func error(_ msg: String,   action: (label: String, run: () -> Void)? = nil)  // error = sticky
}
@MainActor final class ConfirmCenter: ObservableObject {
    static let shared: ConfirmCenter
    /// Returns true if confirmed. typeToConfirm: user must type this string.
    /// prodWeight: PROD banner + 1.5 s enable delay (STATE-4).
    /// countText: mono line showing the exact live match count (CRUD-4/5, STATE-4).
    func destructive(title: String, message: String, confirmLabel: String,
                     countText: String? = nil,
                     typeToConfirm: String? = nil, prodWeight: Bool = false) async -> Bool
    func unsavedChanges(itemName: String) async -> UnsavedChoice   // .save .discard .cancel
}

// T02 — models
struct ConnectionProfile: Codable, Identifiable, Hashable { /* CONN-1 fields */ }
@MainActor final class ProfilesStore: ObservableObject {
    static let shared: ProfilesStore
    @Published private(set) var profiles: [ConnectionProfile]
    func upsert(_ p: ConnectionProfile); func remove(id: UUID)
    func importProfiles(from url: URL) throws -> Int; func export(ids: [UUID], to url: URL) throws
}
enum KeychainVault { static func setSecret(_ s: String, for key: String) throws
                     static func secret(for key: String) -> String?
                     static func deleteSecrets(profileID: UUID); static func deleteAll() }
struct MongoURI {   // string ⇄ form bridge, multi-host aware
    init(parsing: String) throws
    var scheme, username, password, defaultDatabase: String?; var isSRV: Bool
    var hosts: [(host: String, port: Int?)]
    /// Order-preserving, case-insensitive option map (MongoDB option keys are case-insensitive
    /// and CONN-4's round-trip requirement means a Dictionary is not usable). Keeps the
    /// dictionary subscript and dictionary-literal init; `.dictionary` yields a real `[String: String]`.
    var options: OrderedOptions
    var redactedString: String { get }; var string: String { get }
}
@MainActor final class SettingsStore: ObservableObject { static let shared: SettingsStore
    /* one @Published per SET-* item, UserDefaults-backed, live */ }

// T03 — service (NO SwiftUI imports anywhere under Mongo/)
actor MongoSession {
    // `ConnectionProfile` conforms to `MongoConnectionDescribing`, so the call site is unchanged;
    // the generic lets `Mongo/` stay independent of `Models/`.
    init(profile: some MongoConnectionDescribing, secret: String?)
    init(target: MongoTarget, secret: String? = nil)
    var state: SessionState { get }   // observed via AsyncStream<SessionState>
    func connect() async throws; func disconnect() async
    func listDatabases() async throws -> [DatabaseInfo]              // name, sizeOnDisk
    func listCollections(db: String) async throws -> [CollectionInfo] // stats-filled
    func runQuery(_ q: QuerySpec) async throws -> QueryPage
    func countDocuments(db: String, coll: String, filter: BSONDocument?, timeoutMS: Int) async throws -> CountResult
    func aggregate(db: String, coll: String, pipeline: [BSONDocument], page: PageSpec) async throws -> QueryPage
    func insert / replaceByID / setFields / deleteByIDs / updateMany / deleteMany
    func createCollection / dropCollection / renameCollection / cloneCollection / createDatabase / dropDatabase
    func listIndexes / createIndex / dropIndex / setIndexHidden
    func collMod(validation:) ; func explain(_ q: QuerySpec) async throws -> BSONDocument
    // AGG-5. Separate from `aggregate` because that one appends the page window as a trailing
    // $skip/$limit and MongoDB rejects any stage after $out/$merge.
    func runWritePipeline(db: String, coll: String, pipeline: [BSONDocument],
                          destination: (database: String, collection: String))
        async throws -> (elapsedMS: Double, destinationCount: Int64?)
    func createView(db: String, name: String, viewOn: String, pipeline: [BSONDocument]) async throws
    func sampleDocuments(db: String, coll: String, n: Int) async throws -> [BSONDocument]
    func serverInfo() async throws -> ServerInfo ; func serverStatus() ; func currentOps() ; func killOp(_:)
    func test() async -> TestResult      // CONN-5 classification, phases, ms
    // Read-only enforcement: every mutating func throws MongoError.readOnlyProfile first.
}
struct QuerySpec { db, coll: String; filter, projection, sort: BSONDocument?; skip, limit: Int; collation: BSONDocument?; maxTimeMS: Int? }
// `findCommand` never sends `singleBatch`: the server rejects it on a view whenever limit > 1,
// and `limit` + a matching `batchSize` already return the page in the first reply.
struct QueryPage { docs: [BSONDocument]; executionMS: Double; page: PageSpec }
enum KalakiError: LocalizedError { case parse(String, position: Int?), auth(String), network(String),
    timeout, tls(String), permissionDenied(String), readOnlyProfile, server(code: Int?, message: String), cancelled }

// T13 — tab close guard (STATE-9). Content that can hold unsaved work registers here; the
// workspace asks only the tab actually being closed, so background tabs never answer.
@MainActor final class TabActionHub {
    enum CloseGuardOutcome { case close
                             case confirm(itemName: String, save: () -> Bool) }  // save() -> may close now
    func registerCloseGuard(for tab: UUID, guard: @escaping () -> CloseGuardOutcome)
    func hasUnsavedWork(tab: UUID) -> Bool
}

// T03 — BSON bridge (used by every view; BSONDocument = MongoKitten's Document)
enum BSONBridge {
    static func parseRelaxed(_ text: String) throws -> BSONDocument   // QRY-3 syntax incl. ObjectId()/ISODate()/NumberDecimal()
    static func typeName(_ v: Primitive) -> String                    // "oid" "str" "dec" …
    static func display(_ v: Primitive, settings: DisplaySettings) -> String   // middle-truncation, date fmt, Decimal128
    static func color(_ v: Primitive) -> BSONColorToken               // maps to Theme BSON colors
    static func extendedJSON(_ d: BSONDocument, flavor: JSONFlavor, pretty: Bool) -> String
    static func mongoshCommand(for q: QuerySpec) -> String
}
```

If a contract turns out to be genuinely wrong, fix it in Wave 0's code AND update this README in the same commit — downstream agents rebase on it.

---

## MongoKitten 7.9 cheat sheet (verified against the checked-out source — trust this)

- Entry: `let admin = try MongoDatabase.lazyConnect(to: uri)`; the cluster pool is `admin.pool`; other DBs via `admin.pool["dbName"]`; `try await admin.pool.listDatabases()` (names only — for sizes run the raw command below).
- Raw commands (this is public API):
  ```swift
  let conn = try await db.pool.next(for: .basic)
  let reply = try await conn.execute(["listDatabases": 1], namespace: .administrativeCommand,
                                     sessionId: conn.implicitSessionId)
  let doc = try reply.getDocument()          // then doc["databases"] etc.
  ```
  For db-scoped commands use `namespace: db.commandNamespace` (e.g. `["collStats": "orders"]`, `["dbStats": 1]`, `["hello": 1]`, `["buildInfo": 1]`, `["serverStatus": 1]`, `["currentOp": 1]` on admin, `["collMod": …]`, `["renameCollection": …]` on admin). Prefer `$collStats`/`$indexStats` aggregation stages where the command is deprecated.
- Find: `db["orders"].find(filterDoc).sort(doc).skip(n).limit(n).project(doc)` → `try await builder.drain()` (or `.execute()` for a cursor you page manually — drain a limited page instead; always set `limit`). `builder.explain(verbosity:)` exists.
- Count: `try await db["c"].count(filterDoc)` (nil filter = fast metadata path). Aggregate: `db["c"].aggregate([...])` builder.
- CRUD: `insert(_:)`, `updateOne(where:to:)/updateMany`, `upsert`, `deleteOne(where:)`, `deleteAll(where:)` — all on `MongoCollection`, all return replies with counts.
- URI parsing reference: `MongoCore.ConnectionSettings(uri)` (auth enum, hosts, ssl, srv, queryParameters) — useful to validate `MongoURI`, but build your own round-trippable `MongoURI` for form sync.
- **Decimal128 is a stub** in this BSON lib: no string output, bits are `internal let low/high`. T03 must extract via `Mirror(reflecting:)` (labels "low"/"high") and implement IEEE 754-2008 BID decimal128 → string (standard driver algorithm; special-case NaN/±Inf via the public `isNaN`/`isInfinity`). Fallback display `Decimal128(…)` if extraction ever fails. Unit-test against known bit patterns.
- Errors: server errors surface as `MongoServerError { document }` / generic error replies with `code`/`errmsg` — map them into `KalakiError` (auth code 18, unauthorized 13, etc.).

## Conventions (enforced at review)

- Swift 5.10 language mode (as configured). No new package dependencies without updating this README and PRD §4.
- No inline hex colors/fonts in feature code — **only `Theme` tokens**. If you need a token that doesn't exist, add it to Theme with a PRD §3.1-derived value.
- `@MainActor` for all ObservableObjects; all Mongo calls `async` via `MongoSession`; every user-triggered server call cancellable (store the `Task`, cancel on supersede/close).
- No force-unwraps outside `#Preview`/tests. All user-facing strings sentence case. Every icon-only button gets `.help()` (tooltip) + accessibility label.
- Errors land in a STATE-3 surface — never `print` and swallow. Burnt orange for errors, red only for destructive intent (PRD tokens).
- Shortcut hints rendered inline per design (KeyHint component), and the same shortcut registered in menus (MenuCommands) so the hint is never a lie.

## Integration seams added by the Wave 1 integrator (code against these)

- **Module installation.** `KalakiModules.installAll()` (`Sources/KalakiKit/App/KalakiModules.swift`) is the
  one hook that fills the windows and registers app-wide seams. It runs from `KalakiApp.init`, from
  `AppDelegate.applicationDidFinishLaunching`, and at the top of `--selftest` / `--snapshot`; it is
  idempotent. A new feature module adds **one line** there (`XModule.install()`), nothing else.
- **Tab content.** A workspace tab kind is filled with
  `TabContentRegistry.register(.kind) { context in AnyView(…) }` from the feature's own module file
  (worked example in the `TabKind` doc comment). Unregistered kinds never appear in a menu and can
  never be opened, so there are no placeholder tabs.
- **Connection editor.** `ConnectionEditorLaunch.present(.new(prefilledURI:) / .edit(profileID:))`
  from anywhere; the sheet itself is hosted once per window by `.connectionEditSheet()` on the scene
  roots. `ConnectionEditorPresenter` arbitrates which window presents (key window wins), so the one
  shared request never opens a sheet in every window.
- **Verification registration.** Declare `<Area>SelfTests/Snapshots/SmokeSteps` in your own files and
  add them to the three aggregates in `Support/Registry.swift`. `IntegrationTests`
  (`testRegistryAggregatesEveryFeatureArea`) fails if an area exists but is not registered.
- **Cross-feature proof.** `swift run Kalaki --selftest integration` walks welcome → new connection →
  test → save → connect → workspace tree with live counts, checks the installation hook, and checks
  that a SET-2 change reaches open windows without a restart.

## Definition of done (every task)

1. `swift build` warning-clean; app runs; your feature works against the local Docker Mongo **live** (record a 30–60 s screen capture or provide reproduction steps in the completion note).
2. Every PRD ID your task cites is implemented or explicitly handed to a named follow-up task in the completion note.
3. All CTX menu items, shortcuts, empty/loading/error states in your scope wired — no dead items.
4. Read-only profiles: your mutating surfaces disabled with tooltip + service-layer enforcement intact.
5. Status header updated + completion note written.
