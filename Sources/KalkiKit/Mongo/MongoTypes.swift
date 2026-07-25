import Foundation
import MongoKitten

/// MongoKitten's `Document` under the name the shared contract uses.
public typealias BSONDocument = Document

extension Document {
    /// Builds a BSON array document — `isArray` with integer string keys — from any primitives.
    /// The BSON package's own `init(array:)` is throwing and takes `PrimitiveEncodable`, which
    /// makes command construction noisy; this is the one-liner every call site wants.
    public static func array(_ values: [Primitive]) -> Document {
        var document = Document(isArray: true)
        for (offset, value) in values.enumerated() {
            document[String(offset)] = value
        }
        return document
    }

    /// Reads a nested value by dot path — `storageStats.avgObjSize`.
    public func value(atPath path: String) -> Primitive? {
        var current: Primitive? = self
        for component in path.split(separator: ".") {
            guard let document = current as? Document else { return nil }
            current = document[String(component)]
        }
        return current
    }

    /// Best-effort numeric read that copes with the server returning int32, int64 or double for
    /// the same field depending on magnitude and storage engine.
    public func int64(atPath path: String) -> Int64? {
        switch value(atPath: path) {
        case let value as Int: return Int64(value)
        case let value as Int32: return Int64(value)
        case let value as Double: return Int64(value)
        case let value as Bool: return value ? 1 : 0
        default: return nil
        }
    }

    public func double(atPath path: String) -> Double? {
        switch value(atPath: path) {
        case let value as Double: return value
        case let value as Int: return Double(value)
        case let value as Int32: return Double(value)
        default: return nil
        }
    }

    public func string(atPath path: String) -> String? { value(atPath: path) as? String }

    public func bool(atPath path: String) -> Bool? {
        switch value(atPath: path) {
        case let value as Bool: return value
        case let value as Int: return value != 0
        case let value as Int32: return value != 0
        default: return nil
        }
    }
}

// MARK: - Connection target

/// The non-secret half of an SSH tunnel configuration, as a profile stores it (CONN-4).
///
/// The password and key passphrase are deliberately absent: ``MongoTarget`` is `Hashable`, is
/// copied into published UI rows and ends up in log lines, so a secret living here would leak by
/// accident. Secrets are fetched from the Keychain at connect time by ``MongoSession``, the same
/// way the MongoDB password is (CONN-6 / NFR-4).
public struct SSHTunnelOptions: Sendable, Hashable {

    public enum AuthKind: String, Sendable, Hashable {
        /// A password, answered through the `SSH_ASKPASS` helper.
        case password
        /// An identity file, optionally passphrase-protected.
        case privateKey
    }

    public var host: String
    public var port: Int
    public var user: String
    public var authKind: AuthKind
    public var privateKeyPath: String?

    public init(
        host: String,
        port: Int = 22,
        user: String,
        authKind: AuthKind = .password,
        privateKeyPath: String? = nil
    ) {
        self.host = host
        self.port = port
        self.user = user
        self.authKind = authKind
        self.privateKeyPath = privateKeyPath
    }

    /// `kalki@bastion.example.com:22` — the one-line summary shown next to a tunnelled session.
    public var summary: String { "\(user)@\(host):\(port)" }
}

/// Everything ``MongoSession`` needs from a saved connection profile.
///
/// T02 owns `ConnectionProfile`; the service layer deliberately does not depend on that type so
/// the two can be built in parallel. `ConnectionProfile` only has to provide `mongoTarget` (see
/// ``MongoConnectionDescribing``) and `MongoSession(profile:secret:)` compiles unchanged.
public struct MongoTarget: Sendable, Hashable, Identifiable {

    public var id: UUID
    /// Display name, used in status bars and log lines.
    public var name: String
    /// Connection string with the password stripped. The secret is injected at connect time.
    public var uri: String
    /// CONN-8: when true, every mutating service call throws ``KalkiError/readOnlyProfile``.
    public var isReadOnly: Bool
    /// STATE-4: prod profiles get heavier confirmation in the UI.
    public var isProduction: Bool
    /// Database selected when the workspace opens; also MongoKitten's required target database.
    public var defaultDatabase: String?
    /// Connect/handshake budget in milliseconds (CONN advanced options).
    public var connectTimeoutMS: Int
    /// Per-operation budget in milliseconds.
    public var socketTimeoutMS: Int
    /// Reported to the server as `appName`, so `currentOp` shows who is running what.
    public var applicationName: String
    /// Auto-reconnect attempts before the session gives up (CONN-7 / SET-5).
    public var maximumReconnectAttempts: Int
    /// CONN-4: when set, ``MongoSession`` opens an SSH tunnel and rebinds ``uri`` onto the
    /// loopback ports before it connects. `nil` means connect direct.
    public var ssh: SSHTunnelOptions?

    public init(
        id: UUID = UUID(),
        name: String,
        uri: String,
        isReadOnly: Bool = false,
        isProduction: Bool = false,
        defaultDatabase: String? = nil,
        connectTimeoutMS: Int = 10_000,
        socketTimeoutMS: Int = 30_000,
        applicationName: String = "Kalki",
        maximumReconnectAttempts: Int = 5,
        ssh: SSHTunnelOptions? = nil
    ) {
        self.id = id
        self.name = name
        self.uri = uri
        self.isReadOnly = isReadOnly
        self.isProduction = isProduction
        self.defaultDatabase = defaultDatabase
        self.connectTimeoutMS = connectTimeoutMS
        self.socketTimeoutMS = socketTimeoutMS
        self.applicationName = applicationName
        self.maximumReconnectAttempts = maximumReconnectAttempts
        self.ssh = ssh
    }
}

/// Adopted by `ConnectionProfile` (T02) so `MongoSession(profile:secret:)` takes profiles
/// directly. One computed property is the entire integration surface.
public protocol MongoConnectionDescribing: Sendable {
    var mongoTarget: MongoTarget { get }
}

extension MongoTarget: MongoConnectionDescribing {
    public var mongoTarget: MongoTarget { self }
}

// MARK: - Authentication mechanisms the driver cannot perform

/// A `mongodb://` URI's `authMechanism` when it names one the vendored driver never implements.
///
/// Read from `.build/checkouts/MongoKitten/Sources/MongoClient/Authenticate.swift:7–44`:
/// `authenticate(to:serverHandshake:with:)` switches over `ConnectionSettings.Authentication` and
/// only handles `.auto`, `.scramSha1`, `.scramSha256` and `.mongoDBCR` — everything else throws
/// `MongoAuthenticationError(reason: .unsupportedAuthenticationMechanism)` partway through a
/// handshake that never had a chance. `MongoSession.connect()` is the chokepoint that checks this
/// *before* that handshake is attempted (CONN-6), so the failure is honest and immediate instead
/// of an opaque driver error or, worse, a silent unauthenticated connection.
///
/// Deliberately keyed on the raw URI mechanism string rather than the connection editor's
/// `AuthMethod`: `MongoTarget` only ever carries the rendered URI (T02 and the service layer are
/// built in parallel on purpose, see ``MongoConnectionDescribing``), and a hand-typed connection
/// string can set `authMechanism` without the form ever being involved.
public enum UnsupportedAuthMechanism: String, Sendable {
    case x509 = "MONGODB-X509"
    case ldap = "PLAIN"
    case kerberos = "GSSAPI"
    case awsIAM = "MONGODB-AWS"

    /// How a user-facing sentence names this mechanism.
    public var title: String {
        switch self {
        case .x509: return "X.509"
        case .ldap: return "LDAP"
        case .kerberos: return "Kerberos"
        case .awsIAM: return "AWS IAM"
        }
    }

    init?(uriMechanism: String) {
        self.init(rawValue: uriMechanism.uppercased())
    }
}

extension MongoTarget {
    /// The mechanism this profile's URI asks for, when it is one the bundled driver cannot
    /// perform. `nil` for SCRAM/none or a URI that will not even parse — an unparsable string
    /// gets its own, more specific error from the normal connect path, so this only has to answer
    /// "would the driver silently misbehave on this one".
    public var unsupportedAuthMechanism: UnsupportedAuthMechanism? {
        guard let parsed = try? MongoURI(parsing: uri),
              let mechanism = parsed.options["authMechanism"] else { return nil }
        return UnsupportedAuthMechanism(uriMechanism: mechanism)
    }
}

// MARK: - Session state (CONN-7)

/// Lifecycle of one live connection, published over ``MongoSession/stateStream()``.
public enum SessionState: Sendable, Equatable {
    case disconnected
    case connecting
    case connected
    /// Connection dropped; the session is retrying with capped backoff. `attempt` is 1-based.
    case reconnecting(attempt: Int)
    case error(KalkiError)

    public var isConnected: Bool { self == .connected }

    public var isBusy: Bool {
        switch self {
        case .connecting, .reconnecting: return true
        default: return false
        }
    }

    /// Status-dot copy for SHELL-3 / NAV-1.
    public var label: String {
        switch self {
        case .disconnected: return "Disconnected"
        case .connecting: return "Connecting…"
        case .connected: return "Connected"
        case .reconnecting(let attempt): return "Reconnecting (attempt \(attempt))…"
        case .error(let error): return error.headline
        }
    }
}

// MARK: - Catalogue

/// One entry of `listDatabases` (NAV-1, DBOV-1).
public struct DatabaseInfo: Sendable, Hashable, Identifiable {
    public var name: String
    public var sizeOnDisk: Int64
    public var isEmpty: Bool
    public var id: String { name }

    public init(name: String, sizeOnDisk: Int64, isEmpty: Bool) {
        self.name = name
        self.sizeOnDisk = sizeOnDisk
        self.isEmpty = isEmpty
    }
}

/// `$collStats` numbers for one collection (DBOV-3, SHELL-3).
public struct CollectionStats: Sendable, Hashable {
    public var documentCount: Int64
    public var averageObjectSize: Int64
    public var dataSize: Int64
    public var storageSize: Int64
    public var indexCount: Int
    public var totalIndexSize: Int64

    public init(
        documentCount: Int64,
        averageObjectSize: Int64,
        dataSize: Int64,
        storageSize: Int64,
        indexCount: Int,
        totalIndexSize: Int64
    ) {
        self.documentCount = documentCount
        self.averageObjectSize = averageObjectSize
        self.dataSize = dataSize
        self.storageSize = storageSize
        self.indexCount = indexCount
        self.totalIndexSize = totalIndexSize
    }
}

/// One entry of `listCollections`, with stats merged in (nil for views and when `$collStats`
/// is not permitted — STATE-3 "stats unavailable").
public struct CollectionInfo: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable {
        case collection
        case view
        case timeseries
    }

    public var name: String
    public var database: String
    public var kind: Kind
    public var stats: CollectionStats?
    /// `options` from `listCollections`: capped, size, validator, viewOn, pipeline, timeseries…
    public var options: BSONDocument
    /// Set when `$collStats` failed, so the UI can explain why numbers are missing.
    public var statsError: String?

    public var id: String { database + "." + name }
    public var namespace: String { database + "." + name }
    public var isView: Bool { kind == .view }

    public init(
        name: String,
        database: String,
        kind: Kind,
        stats: CollectionStats? = nil,
        options: BSONDocument = [:],
        statsError: String? = nil
    ) {
        self.name = name
        self.database = database
        self.kind = kind
        self.stats = stats
        self.options = options
        self.statsError = statsError
    }
}

// MARK: - Queries

/// Paging window shared by find and aggregate (QRY-2/QRY-4).
public struct PageSpec: Sendable, Hashable {
    public var skip: Int
    public var limit: Int

    public init(skip: Int = 0, limit: Int = 50) {
        self.skip = max(0, skip)
        self.limit = max(1, limit)
    }

    public var pageIndex: Int { limit > 0 ? skip / limit : 0 }
    public func next() -> PageSpec { PageSpec(skip: skip + limit, limit: limit) }
    public func previous() -> PageSpec { PageSpec(skip: max(0, skip - limit), limit: limit) }
}

/// A find, exactly as the query bar composes it (QRY-1/2/3).
public struct QuerySpec: Sendable, Hashable {
    public var db: String
    public var coll: String
    public var filter: BSONDocument?
    public var projection: BSONDocument?
    public var sort: BSONDocument?
    public var skip: Int
    public var limit: Int
    public var collation: BSONDocument?
    public var maxTimeMS: Int?

    public init(
        db: String,
        coll: String,
        filter: BSONDocument? = nil,
        projection: BSONDocument? = nil,
        sort: BSONDocument? = nil,
        skip: Int = 0,
        limit: Int = 50,
        collation: BSONDocument? = nil,
        maxTimeMS: Int? = nil
    ) {
        self.db = db
        self.coll = coll
        self.filter = filter
        self.projection = projection
        self.sort = sort
        self.skip = skip
        self.limit = limit
        self.collation = collation
        self.maxTimeMS = maxTimeMS
    }

    public var page: PageSpec {
        get { PageSpec(skip: skip, limit: limit) }
        set { skip = newValue.skip; limit = newValue.limit }
    }

    public var namespace: String { db + "." + coll }
}

/// One page of results plus how long the server call took (QRY-4, SHELL-3).
public struct QueryPage: Sendable {
    public var docs: [BSONDocument]
    public var executionMS: Double
    public var page: PageSpec

    public init(docs: [BSONDocument], executionMS: Double, page: PageSpec) {
        self.docs = docs
        self.executionMS = executionMS
        self.page = page
    }

    /// True when the server returned a full page, i.e. another page probably exists.
    public var mayHaveMore: Bool { docs.count >= page.limit }
}

/// Result of a count, remembering whether the number is exact (QRY-4, STATE-5 warning toast).
public struct CountResult: Sendable, Hashable {
    /// How the number was obtained, so the UI can explain the `~`.
    public enum Strategy: String, Sendable {
        /// `$match` + `$count` — exact.
        case exact
        /// `count` command with no filter — collection metadata, cheap but approximate.
        case metadata
        /// `$match` + `$limit` + `$count` — exact up to the cap, `~` at the cap.
        case capped
    }

    public var value: Int64
    public var isEstimate: Bool
    public var strategy: Strategy
    public var elapsedMS: Double

    public init(value: Int64, isEstimate: Bool, strategy: Strategy, elapsedMS: Double) {
        self.value = value
        self.isEstimate = isEstimate
        self.strategy = strategy
        self.elapsedMS = elapsedMS
    }

    /// `1,248,003` or `~1,248,003`, ready for the status bar.
    public var displayText: String {
        // Fixed three-digit grouping: the count is a technical figure that must read the same on
        // every machine, so it deliberately does not follow the process locale (which would render
        // 1,248,003 as 12,48,003 under en_IN).
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.groupingSize = 3
        formatter.secondaryGroupingSize = 3
        let number = formatter.string(from: NSNumber(value: value)) ?? String(value)
        return isEstimate ? "~" + number : number
    }
}

// MARK: - Writes

/// Server-reported counts from an insert/update/delete (CRUD-5, STATE-5).
public struct WriteResult: Sendable, Hashable {
    public var matched: Int
    public var modified: Int
    public var inserted: Int
    public var deleted: Int
    public var upsertedIDs: [String]

    public init(
        matched: Int = 0,
        modified: Int = 0,
        inserted: Int = 0,
        deleted: Int = 0,
        upsertedIDs: [String] = []
    ) {
        self.matched = matched
        self.modified = modified
        self.inserted = inserted
        self.deleted = deleted
        self.upsertedIDs = upsertedIDs
    }
}

/// Options for `create` (DBOV-4).
public struct CreateCollectionOptions: Sendable {
    public var capped: Bool = false
    public var cappedSizeBytes: Int64?
    public var cappedMaxDocuments: Int64?
    public var timeSeriesField: String?
    public var timeSeriesMetaField: String?
    /// `seconds` / `minutes` / `hours`.
    public var timeSeriesGranularity: String?
    public var clusteredIndex: Bool = false
    public var collation: BSONDocument?
    public var validator: BSONDocument?
    public var validationLevel: String?
    public var validationAction: String?

    public init() {}

    /// Renders the option set into the `create` command body.
    func commandFields() -> BSONDocument {
        var document: BSONDocument = [:]
        if capped {
            document["capped"] = true
            if let cappedSizeBytes { document["size"] = Int(cappedSizeBytes) }
            if let cappedMaxDocuments { document["max"] = Int(cappedMaxDocuments) }
        }
        if let timeSeriesField {
            var timeSeries: BSONDocument = ["timeField": timeSeriesField]
            if let timeSeriesMetaField { timeSeries["metaField"] = timeSeriesMetaField }
            if let timeSeriesGranularity { timeSeries["granularity"] = timeSeriesGranularity }
            document["timeseries"] = timeSeries
        }
        if clusteredIndex {
            document["clusteredIndex"] = ["key": ["_id": 1] as BSONDocument, "unique": true] as BSONDocument
        }
        if let collation { document["collation"] = collation }
        if let validator { document["validator"] = validator }
        if let validationLevel { document["validationLevel"] = validationLevel }
        if let validationAction { document["validationAction"] = validationAction }
        return document
    }
}

// MARK: - Indexes (IDX-1/2)

/// One index, with `$indexStats` usage merged in.
public struct IndexInfo: Sendable, Hashable, Identifiable {
    public var name: String
    public var key: BSONDocument
    public var isUnique: Bool
    public var isSparse: Bool
    public var isHidden: Bool
    public var expireAfterSeconds: Int?
    public var partialFilterExpression: BSONDocument?
    public var collation: BSONDocument?
    /// Number of operations that used this index since the server started (`$indexStats`).
    public var usageCount: Int64?
    public var usageSince: Date?
    /// On-disk size in bytes, from `$collStats.indexSizes`.
    public var sizeBytes: Int64?

    public var id: String { name }
    public var isDefaultIDIndex: Bool { name == "_id_" }

    /// `placedAt ↓ · customerId ↑` — the mono key spec shown in the indexes table.
    public var keyDescription: String {
        key.pairs.map { pair in
            let direction: String
            switch pair.value {
            case let number as Int where number < 0: direction = " ↓"
            case let number as Int32 where number < 0: direction = " ↓"
            case let number as Double where number < 0: direction = " ↓"
            case let number as Int: direction = number == 1 ? " ↑" : ""
            case let number as Int32: direction = number == 1 ? " ↑" : ""
            case let number as Double: direction = number == 1 ? " ↑" : ""
            case let text as String: direction = " (\(text))"
            default: direction = ""
            }
            return pair.key + direction
        }.joined(separator: " · ")
    }

    /// `unique`, `TTL`, `partial`, `text`, `2dsphere`, `hashed`, `wildcard`, or `regular`.
    public var kindDescription: String {
        var kinds: [String] = []
        if isUnique { kinds.append("unique") }
        if expireAfterSeconds != nil { kinds.append("TTL") }
        if partialFilterExpression != nil { kinds.append("partial") }
        if isSparse { kinds.append("sparse") }
        if isHidden { kinds.append("hidden") }
        for pair in key.pairs {
            if let text = pair.value as? String {
                kinds.append(text)
            } else if pair.key.hasSuffix("$**") || pair.key == "$**" {
                kinds.append("wildcard")
            }
        }
        return kinds.isEmpty ? "regular" : kinds.joined(separator: ", ")
    }

    public init(
        name: String,
        key: BSONDocument,
        isUnique: Bool = false,
        isSparse: Bool = false,
        isHidden: Bool = false,
        expireAfterSeconds: Int? = nil,
        partialFilterExpression: BSONDocument? = nil,
        collation: BSONDocument? = nil,
        usageCount: Int64? = nil,
        usageSince: Date? = nil,
        sizeBytes: Int64? = nil
    ) {
        self.name = name
        self.key = key
        self.isUnique = isUnique
        self.isSparse = isSparse
        self.isHidden = isHidden
        self.expireAfterSeconds = expireAfterSeconds
        self.partialFilterExpression = partialFilterExpression
        self.collation = collation
        self.usageCount = usageCount
        self.usageSince = usageSince
        self.sizeBytes = sizeBytes
    }
}

/// Everything the Create Index sheet can specify (IDX-2).
public struct CreateIndexOptions: Sendable {
    public var name: String?
    public var unique = false
    public var sparse = false
    public var hidden = false
    public var expireAfterSeconds: Int?
    public var partialFilterExpression: BSONDocument?
    public var collation: BSONDocument?

    public init() {}
}

/// Validation settings applied through `collMod` (VALID-1).
public struct ValidationSpec: Sendable, Hashable {
    /// `off` / `moderate` / `strict`.
    public var level: String
    /// `warn` / `error`.
    public var action: String
    public var validator: BSONDocument?

    public init(level: String = "strict", action: String = "error", validator: BSONDocument? = nil) {
        self.level = level
        self.action = action
        self.validator = validator
    }
}

// MARK: - Server info & monitoring (MON-1/2/3)

/// `buildInfo` + `hello` + `serverStatus`, folded into the monitoring header card.
public struct ServerInfo: Sendable, Hashable {
    public enum Topology: String, Sendable {
        case standalone
        case replicaSet
        case sharded
        case unknown
    }

    /// One replica-set member as reported by `hello`.
    public struct Member: Sendable, Hashable {
        public var host: String
        /// `PRIMARY`, `SECONDARY`, `ARBITER`, `PASSIVE`.
        public var state: String
        public init(host: String, state: String) {
            self.host = host
            self.state = state
        }
    }

    public var version: String
    public var gitVersion: String?
    public var topology: Topology
    public var setName: String?
    public var primary: String?
    public var hosts: [String]
    public var members: [Member]
    public var uptimeSeconds: Double?
    public var localTime: Date?
    public var maxWireVersion: Int?
    public var isWritablePrimary: Bool

    public init(
        version: String,
        gitVersion: String? = nil,
        topology: Topology,
        setName: String? = nil,
        primary: String? = nil,
        hosts: [String] = [],
        members: [Member] = [],
        uptimeSeconds: Double? = nil,
        localTime: Date? = nil,
        maxWireVersion: Int? = nil,
        isWritablePrimary: Bool = true
    ) {
        self.version = version
        self.gitVersion = gitVersion
        self.topology = topology
        self.setName = setName
        self.primary = primary
        self.hosts = hosts
        self.members = members
        self.uptimeSeconds = uptimeSeconds
        self.localTime = localTime
        self.maxWireVersion = maxWireVersion
        self.isWritablePrimary = isWritablePrimary
    }

    /// `MongoDB 8.0.4 · rs0 (3 members)` — the CONN-5 success pill body.
    public var summary: String {
        var parts = ["MongoDB \(version)"]
        if let setName { parts.append("\(setName) (\(max(members.count, hosts.count)) members)") }
        else { parts.append(topology.rawValue) }
        return parts.joined(separator: " · ")
    }
}

/// One `serverStatus` sample for the MON-2 sparklines.
public struct ServerStatusSnapshot: Sendable, Hashable {
    public var sampledAt: Date
    public var uptimeSeconds: Double
    public var opcountersInsert: Int64
    public var opcountersQuery: Int64
    public var opcountersUpdate: Int64
    public var opcountersDelete: Int64
    public var opcountersGetMore: Int64
    public var opcountersCommand: Int64
    public var connectionsCurrent: Int
    public var connectionsAvailable: Int
    public var memoryResidentMB: Int
    public var memoryVirtualMB: Int
    public var networkBytesIn: Int64
    public var networkBytesOut: Int64

    public var opcountersTotal: Int64 {
        opcountersInsert + opcountersQuery + opcountersUpdate
            + opcountersDelete + opcountersGetMore + opcountersCommand
    }

    public init(
        sampledAt: Date,
        uptimeSeconds: Double,
        opcountersInsert: Int64,
        opcountersQuery: Int64,
        opcountersUpdate: Int64,
        opcountersDelete: Int64,
        opcountersGetMore: Int64,
        opcountersCommand: Int64,
        connectionsCurrent: Int,
        connectionsAvailable: Int,
        memoryResidentMB: Int,
        memoryVirtualMB: Int,
        networkBytesIn: Int64,
        networkBytesOut: Int64
    ) {
        self.sampledAt = sampledAt
        self.uptimeSeconds = uptimeSeconds
        self.opcountersInsert = opcountersInsert
        self.opcountersQuery = opcountersQuery
        self.opcountersUpdate = opcountersUpdate
        self.opcountersDelete = opcountersDelete
        self.opcountersGetMore = opcountersGetMore
        self.opcountersCommand = opcountersCommand
        self.connectionsCurrent = connectionsCurrent
        self.connectionsAvailable = connectionsAvailable
        self.memoryResidentMB = memoryResidentMB
        self.memoryVirtualMB = memoryVirtualMB
        self.networkBytesIn = networkBytesIn
        self.networkBytesOut = networkBytesOut
    }
}

/// One row of the MON-3 current-operations table.
public struct CurrentOperation: Sendable, Hashable, Identifiable {
    public var opid: Int
    public var type: String
    public var namespace: String
    public var operation: String
    public var runningSeconds: Double
    public var client: String?
    public var appName: String?

    public var id: Int { opid }

    public init(
        opid: Int,
        type: String,
        namespace: String,
        operation: String,
        runningSeconds: Double,
        client: String? = nil,
        appName: String? = nil
    ) {
        self.opid = opid
        self.type = type
        self.namespace = namespace
        self.operation = operation
        self.runningSeconds = runningSeconds
        self.client = client
        self.appName = appName
    }
}

// MARK: - Connection test (CONN-5)

/// Phases of ``MongoSession/test()``, shown live while the probe runs.
public enum TestPhase: String, Sendable, CaseIterable {
    case resolving = "Resolving host…"
    case connecting = "Connecting…"
    case authenticating = "Authenticating…"
    case handshaking = "Reading server info…"
    case finished = "Done"
}

/// Outcome of a connection test.
public struct TestResult: Sendable {
    public var succeeded: Bool
    /// The furthest phase the probe got to before finishing or failing.
    public var phaseReached: TestPhase
    public var elapsedMS: Double
    public var serverInfo: ServerInfo?
    public var error: KalkiError?

    public init(
        succeeded: Bool,
        phaseReached: TestPhase,
        elapsedMS: Double,
        serverInfo: ServerInfo? = nil,
        error: KalkiError? = nil
    ) {
        self.succeeded = succeeded
        self.phaseReached = phaseReached
        self.elapsedMS = elapsedMS
        self.serverInfo = serverInfo
        self.error = error
    }

    /// `✓ MongoDB 8.0.4 · rs0 (3 members) · 42 ms` (CONN-5 success pill).
    public var successPillText: String? {
        guard succeeded, let serverInfo else { return nil }
        return "✓ \(serverInfo.summary) · \(Int(elapsedMS.rounded())) ms"
    }
}
