import Foundation
import MongoKitten

/// Change-stream vocabulary: the shape of one change, the options a watch is opened with, and
/// the two policy questions a change stream forces an app to answer —
/// *may this failure be resumed?* and *what does the user get told when it may not?*
///
/// The types are deliberately Kalki's own rather than MongoKitten's `ChangeStreamNotification`.
/// MongoKitten's decoder drops `clusterTime`, `wallTime` and `truncatedArrays`, models
/// `operationType` as a closed enum that fails to decode any event type a newer server adds, and
/// hides the resume token behind `_id` with no way to hand one back in. A live tail needs all
/// four, and a live tail that dies on an unknown `operationType` is worse than no live tail.

// MARK: - Resume token

/// The `_id` of a change event, which is also the cursor position the stream can be re-opened at.
///
/// Resumability is the entire point of a change stream: the token is opaque to clients but it is
/// the only thing that turns "the network blipped" into "we carried on where we left off" rather
/// than "we silently missed six writes". It is kept verbatim — never parsed, never rebuilt — so a
/// server-side format change cannot break resuming.
public struct ResumeToken: Sendable, Hashable {

    /// The token document exactly as the server sent it, normally `{ _data: "82…" }`.
    public let raw: BSONDocument

    public init(_ raw: BSONDocument) {
        self.raw = raw
    }

    /// The hex payload, when the server used the standard v1 token shape. Display only.
    public var data: String? { raw["_data"] as? String }

    /// `…7A3F0B12` — enough to tell two tokens apart in a status line without pasting 90 hex
    /// characters into the UI.
    public var shortDescription: String {
        guard let data, data.count > 12 else { return data ?? "token" }
        return "…" + String(data.suffix(12))
    }
}

// MARK: - Event

/// What happened to the data. Modelled with an `other` case on purpose.
///
/// MongoDB has added event types over time (`createIndexes`, `modify`, `shardCollection`, …) and
/// will add more. A closed enum would make a Kalki live tail fail to decode against a server
/// newer than this build, which is exactly the failure mode a monitoring surface must not have.
public enum ChangeOperation: Sendable, Hashable {
    case insert
    case update
    case replace
    case delete
    case invalidate
    case drop
    case dropDatabase
    case rename
    /// An event type this build does not know by name. The server's own string is preserved.
    case other(String)

    public init(serverValue: String) {
        switch serverValue {
        case "insert": self = .insert
        case "update": self = .update
        case "replace": self = .replace
        case "delete": self = .delete
        case "invalidate": self = .invalidate
        case "drop": self = .drop
        case "dropDatabase": self = .dropDatabase
        case "rename": self = .rename
        default: self = .other(serverValue)
        }
    }

    /// The string the server uses, which is also what a `$match` on `operationType` needs.
    public var serverValue: String {
        switch self {
        case .insert: return "insert"
        case .update: return "update"
        case .replace: return "replace"
        case .delete: return "delete"
        case .invalidate: return "invalidate"
        case .drop: return "drop"
        case .dropDatabase: return "dropDatabase"
        case .rename: return "rename"
        case .other(let value): return value
        }
    }

    /// True when the server closes the cursor after this event and no resume token can carry the
    /// stream forward — the collection the stream was watching no longer exists in that form.
    public var endsTheStream: Bool { self == .invalidate }

    /// Event types a user is normally offered as a filter. `other` is deliberately absent.
    public static let filterable: [ChangeOperation] = [
        .insert, .update, .replace, .delete, .drop, .rename, .dropDatabase, .invalidate,
    ]
}

/// The `ns` of a change event. `collection` is absent for `dropDatabase` and for the `invalidate`
/// that some server versions send without a namespace.
public struct ChangeNamespace: Sendable, Hashable {
    public var database: String
    public var collection: String?

    public init(database: String, collection: String?) {
        self.database = database
        self.collection = collection
    }

    public var displayName: String {
        guard let collection else { return database }
        return database + "." + collection
    }
}

/// What an `update` actually changed — the reason update events are worth watching at all, since
/// without `fullDocument: updateLookup` this is the only content the server sends.
public struct ChangeUpdateDescription: Sendable, Hashable {
    public var updatedFields: BSONDocument
    public var removedFields: [String]
    /// `{ field, newSize }` entries for arrays the update truncated (MongoDB 5.0+).
    public var truncatedArrays: [BSONDocument]

    public init(
        updatedFields: BSONDocument = [:],
        removedFields: [String] = [],
        truncatedArrays: [BSONDocument] = []
    ) {
        self.updatedFields = updatedFields
        self.removedFields = removedFields
        self.truncatedArrays = truncatedArrays
    }

    public var isEmpty: Bool {
        updatedFields.isEmpty && removedFields.isEmpty && truncatedArrays.isEmpty
    }

    /// `status, total · removed: note` — one line for a table cell.
    public var summary: String {
        var parts: [String] = []
        if !updatedFields.isEmpty { parts.append(updatedFields.keys.joined(separator: ", ")) }
        if !removedFields.isEmpty { parts.append("removed: " + removedFields.joined(separator: ", ")) }
        if !truncatedArrays.isEmpty { parts.append("truncated: \(truncatedArrays.count)") }
        return parts.joined(separator: " · ")
    }
}

/// The oplog time an event was recorded at, kept as the BSON timestamp the server sent.
///
/// Seconds resolution plus an ordinal within the second: two events one millisecond apart share a
/// `date` but never share an `increment`, so this is what a live tail sorts by.
public struct ChangeClusterTime: Sendable, Hashable {
    public var seconds: Int32
    public var increment: Int32

    public init(seconds: Int32, increment: Int32) {
        self.seconds = seconds
        self.increment = increment
    }

    public init(_ timestamp: Timestamp) {
        self.init(seconds: timestamp.timestamp, increment: timestamp.increment)
    }

    public var date: Date { Date(timeIntervalSince1970: TimeInterval(seconds)) }
}

/// One change, decoded from the raw event document.
public struct ChangeEvent: Sendable, Hashable, Identifiable {

    public var operation: ChangeOperation
    public var namespace: ChangeNamespace?
    /// The `_id` (and shard key, on a sharded cluster) of the affected document.
    public var documentKey: BSONDocument?
    /// Present on `insert`/`replace` always, on `update` only with `fullDocument: updateLookup`,
    /// and never on `delete` — the document is already gone.
    public var fullDocument: BSONDocument?
    public var updateDescription: ChangeUpdateDescription?
    public var clusterTime: ChangeClusterTime?
    /// The primary's wall clock at the moment of the change (MongoDB 6.0+).
    public var wallTime: Date?
    public var resumeToken: ResumeToken
    /// The untouched event, for the raw/JSON inspector.
    public var raw: BSONDocument

    /// The resume token doubles as the event's identity: it is unique, ordered and stable across
    /// a resume, which is exactly what a `List` diffing a live-updating ring buffer needs.
    public var id: String { resumeToken.data ?? resumeToken.raw.makeData().hexDescription }

    public init(
        operation: ChangeOperation,
        namespace: ChangeNamespace?,
        documentKey: BSONDocument?,
        fullDocument: BSONDocument?,
        updateDescription: ChangeUpdateDescription?,
        clusterTime: ChangeClusterTime?,
        wallTime: Date?,
        resumeToken: ResumeToken,
        raw: BSONDocument
    ) {
        self.operation = operation
        self.namespace = namespace
        self.documentKey = documentKey
        self.fullDocument = fullDocument
        self.updateDescription = updateDescription
        self.clusterTime = clusterTime
        self.wallTime = wallTime
        self.resumeToken = resumeToken
        self.raw = raw
    }

    /// Decodes one event document from a change-stream batch.
    ///
    /// Returns `nil` only when the document is not a change event at all — no `_id` token or no
    /// `operationType`. Every other field is optional by design: which ones the server sends
    /// depends on the event type, the server version and the `fullDocument` option, and a live
    /// tail that refuses an event because `ns` was absent would stop dead on `dropDatabase`.
    public init?(document: BSONDocument) {
        guard let token = document["_id"] as? Document, !token.isEmpty,
              let type = document.string(atPath: "operationType") else { return nil }

        var namespace: ChangeNamespace?
        if let ns = document["ns"] as? Document, let database = ns.string(atPath: "db") {
            namespace = ChangeNamespace(database: database, collection: ns.string(atPath: "coll"))
        }

        var update: ChangeUpdateDescription?
        if let description = document["updateDescription"] as? Document {
            update = ChangeUpdateDescription(
                updatedFields: (description["updatedFields"] as? Document) ?? [:],
                removedFields: (description["removedFields"] as? Document)?
                    .values.compactMap { $0 as? String } ?? [],
                truncatedArrays: (description["truncatedArrays"] as? Document)?
                    .values.compactMap { $0 as? Document } ?? []
            )
        }

        self.init(
            operation: ChangeOperation(serverValue: type),
            namespace: namespace,
            documentKey: document["documentKey"] as? Document,
            fullDocument: document["fullDocument"] as? Document,
            updateDescription: update,
            clusterTime: (document["clusterTime"] as? Timestamp).map(ChangeClusterTime.init),
            wallTime: document["wallTime"] as? Date,
            resumeToken: ResumeToken(token),
            raw: document
        )
    }
}

// MARK: - Watch options

/// Where a stream should begin. Also the state a resume is driven from: after the first event has
/// been delivered the pump replaces whatever the caller asked for with `.resumeAfter(lastToken)`.
public enum ChangeStreamStart: Sendable, Hashable {
    /// From now on. Only changes that happen after the cursor is opened are reported.
    case now
    /// Immediately after the given token — the ordinary resume.
    case resumeAfter(ResumeToken)
    /// Like `resumeAfter`, but valid across the `invalidate` that ends a stream, so a new stream
    /// can follow a renamed collection (MongoDB 4.2+).
    case startAfter(ResumeToken)
    /// From a point in the oplog. The fallback when a token is too old to resume from and the
    /// caller would rather restart at a known time than silently lose the gap.
    case atOperationTime(seconds: Int32, increment: Int32)

    /// The token this start position carries, if any.
    public var token: ResumeToken? {
        switch self {
        case .resumeAfter(let token), .startAfter(let token): return token
        case .now, .atOperationTime: return nil
        }
    }
}

/// Everything a watch is opened with.
public struct ChangeStreamWatchOptions: Sendable, Hashable {

    /// What the server should attach to `update` events.
    public enum FullDocument: String, Sendable, Hashable {
        /// Only `updateDescription`. The cheapest, and the default.
        case `default`
        /// Look the document up at delivery time. Costs a read per event and may miss a document
        /// that was deleted between the update and the lookup.
        case updateLookup
        /// Post-image from the pre/post-images collection when one is configured (6.0+).
        case whenAvailable
        /// As `whenAvailable`, but the server errors when the image is missing.
        case required
    }

    public var start: ChangeStreamStart
    public var fullDocument: FullDocument
    /// Events per `getMore` reply.
    public var batchSize: Int
    /// How long each `getMore` may block server-side waiting for a change. Low values make the
    /// stream feel instant and cost one round trip per interval; the driver default is 1 s.
    public var maxAwaitTimeMS: Int
    /// How many times a resumable failure may be retried before the stream gives up. Reset to
    /// zero every time a cursor opens successfully, so a stream that reconnects hourly for a week
    /// is never counted as five failures in a row.
    public var maximumResumeAttempts: Int
    /// Events held for a consumer that is not keeping up. Oldest are dropped — a live tail is a
    /// ring buffer, and unbounded buffering here is how a UI-thread-bound consumer turns a busy
    /// collection into an out-of-memory crash.
    public var bufferedEventLimit: Int
    /// Ask the server for `createIndexes`/`modify`/`shardCollection` events too (6.0+).
    public var showExpandedEvents: Bool

    public init(
        start: ChangeStreamStart = .now,
        fullDocument: FullDocument = .default,
        batchSize: Int = 100,
        maxAwaitTimeMS: Int = 1_000,
        maximumResumeAttempts: Int = 5,
        bufferedEventLimit: Int = 512,
        showExpandedEvents: Bool = false
    ) {
        self.start = start
        self.fullDocument = fullDocument
        self.batchSize = max(1, batchSize)
        self.maxAwaitTimeMS = max(1, maxAwaitTimeMS)
        self.maximumResumeAttempts = max(0, maximumResumeAttempts)
        self.bufferedEventLimit = max(1, bufferedEventLimit)
        self.showExpandedEvents = showExpandedEvents
    }

    /// The same options, restarted from `token`. Used by the pump and by a caller that persisted a
    /// token and wants to pick the stream up in a later app session.
    public func resuming(after token: ResumeToken) -> ChangeStreamWatchOptions {
        var copy = self
        copy.start = .resumeAfter(token)
        return copy
    }
}

// MARK: - Faults

/// The change-stream failures that mean something specific to a user, as opposed to "the server
/// said no".
///
/// These are recognised from the ``KalkiError`` the service layer already produces rather than
/// being a parallel error type: ``KalkiError`` is the single classification the whole app reads
/// (NFR-3), so a fault is a *lens* on one, never a replacement for it.
public enum ChangeStreamFault: Sendable, Hashable, CaseIterable {

    /// The deployment is a standalone. There is no oplog, so there is nothing to watch.
    case requiresReplicaSet

    /// `ChangeStreamHistoryLost` — the resume token is older than the oldest entry still in the
    /// oplog. The stream cannot be resumed and the changes in the gap are gone for good.
    case historyLost

    /// `ChangeStreamFatalError` — the server ended the stream and says a resume will not help.
    case fatal

    /// Server codes, so a fault caught locally and one reported by the server are the same value.
    public var serverCode: Int {
        switch self {
        case .requiresReplicaSet: return 40_573
        case .historyLost: return 286
        case .fatal: return 280
        }
    }

    /// The user-facing failure. Every sentence says what happened *and* what to do about it,
    /// because "ChangeStreamHistoryLost" on its own sends people to a search engine.
    public var kalkiError: KalkiError {
        switch self {
        case .requiresReplicaSet:
            return .server(
                code: serverCode,
                message: "Change streams require a replica set. This connection is a standalone "
                    + "server, which has no oplog for Kalki to follow."
            )
        case .historyLost:
            return .server(
                code: serverCode,
                message: "The change stream cannot be resumed: the oplog no longer reaches back "
                    + "to where this tail left off. Changes made while it was disconnected have "
                    + "been lost. Start a new tail to carry on from now."
            )
        case .fatal:
            return .server(
                code: serverCode,
                message: "The server ended this change stream and it cannot be resumed. Start a "
                    + "new tail."
            )
        }
    }

    /// Recognises a fault inside an already-classified error.
    public static func from(_ error: KalkiError) -> ChangeStreamFault? {
        guard case .server(let code, _) = error, let code else { return nil }
        return allCases.first { $0.serverCode == code }
    }
}

/// Whether a failed change stream may be re-opened from its last token.
///
/// Modelled on the drivers' resumable-error rules. A server new enough to send the
/// `ResumableChangeStreamError` label makes this trivial, but MongoKitten discards error labels
/// before Kalki ever sees the reply, so the code list is what Kalki has to work from.
public enum ChangeStreamResumability {

    /// Codes every driver treats as "re-open and carry on": transient topology, election and
    /// socket errors, plus a cursor the server reaped underneath us.
    public static let resumableCodes: Set<Int> = [
        6,      // HostUnreachable
        7,      // HostNotFound
        43,     // CursorNotFound
        63,     // StaleShardVersion
        89,     // NetworkTimeout
        91,     // ShutdownInProgress
        133,    // FailedToSatisfyReadPreference
        150,    // StaleEpoch
        189,    // PrimarySteppedDown
        234,    // RetryChangeStream
        262,    // ExceededTimeLimit
        9_001,  // SocketException
        10_107, // NotWritablePrimary
        11_600, // InterruptedAtShutdown
        11_602, // InterruptedDueToReplStateChange
        13_435, // NotPrimaryNoSecondaryOk
        13_436, // NotPrimaryOrSecondary
        13_388, // StaleConfig
    ]

    /// Codes that end a stream for good. `Interrupted` (11601) is here because it is what a
    /// `killOp` on the tail produces — the user asked for it to stop, so retrying would be rude.
    public static let fatalCodes: Set<Int> = [
        136,    // CappedPositionLost
        237,    // CursorKilled
        280,    // ChangeStreamFatalError
        286,    // ChangeStreamHistoryLost
        11_601, // Interrupted
        40_573, // The $changeStream stage requires a replica set
    ]

    public static func isResumable(_ error: KalkiError) -> Bool {
        switch error {
        case .network, .timeout:
            // A dropped socket or an elapsed deadline is the case resume tokens exist for.
            return true
        case .server(let code, _):
            guard let code else { return false }
            if fatalCodes.contains(code) { return false }
            return resumableCodes.contains(code)
        case .auth, .permissionDenied, .parse, .tls, .readOnlyProfile, .cancelled:
            return false
        }
    }
}

// MARK: - Command construction

/// Builds the raw commands a change stream is made of.
///
/// Separate from ``MongoSession`` and free of any I/O so the exact wire documents can be asserted
/// in tests — a change stream that silently sends `resumeAfter` where it meant `startAfter` fails
/// in a way no integration test would notice until data went missing.
enum ChangeStreamCommands {

    /// The namespace a database-wide watch reports as its cursor collection. `killCursors` takes
    /// this string verbatim.
    static let databaseWideCollection = "$cmd.aggregate"

    /// The `$changeStream` stage body.
    static func stage(options: ChangeStreamWatchOptions) -> BSONDocument {
        var body: BSONDocument = [:]
        // `default` is the server's own default and sending it explicitly is noise in the profiler
        // and in the mongosh export of a live tail.
        if options.fullDocument != .default { body["fullDocument"] = options.fullDocument.rawValue }
        if options.showExpandedEvents { body["showExpandedEvents"] = true }
        switch options.start {
        case .now:
            break
        case .resumeAfter(let token):
            body["resumeAfter"] = token.raw
        case .startAfter(let token):
            body["startAfter"] = token.raw
        case .atOperationTime(let seconds, let increment):
            body["startAtOperationTime"] = Timestamp(increment: increment, timestamp: seconds)
        }
        return ["$changeStream": body]
    }

    /// The `aggregate` that opens the cursor. `collection` is `nil` for a whole-database watch,
    /// which the server spells `aggregate: 1`.
    static func open(
        collection: String?,
        pipeline: [BSONDocument],
        options: ChangeStreamWatchOptions
    ) -> BSONDocument {
        var stages: [BSONDocument] = [stage(options: options)]
        stages.append(contentsOf: pipeline)
        // `aggregate: 1` is how the server spells "every collection in this database".
        let target: Primitive = collection.map { $0 as Primitive } ?? 1
        return [
            // `$changeStream` must be the first stage; the user's filter follows it.
            "aggregate": target,
            "pipeline": Document.array(stages),
            "cursor": ["batchSize": options.batchSize] as Document,
        ]
    }

    /// The tailing `getMore`.
    ///
    /// `maxTimeMS` here is *await* time, not a deadline: it is how long the server may hold the
    /// request open waiting for a change before replying with an empty batch. Without it the
    /// server replies instantly and the tail becomes a busy poll.
    static func getMore(
        cursorID: Int64,
        collection: String,
        options: ChangeStreamWatchOptions
    ) -> BSONDocument {
        [
            "getMore": Int(cursorID),
            "collection": collection,
            "batchSize": options.batchSize,
            "maxTimeMS": options.maxAwaitTimeMS,
        ]
    }

    static func killCursors(cursorID: Int64, collection: String) -> BSONDocument {
        ["killCursors": collection, "cursors": Document.array([Int(cursorID)])]
    }

    /// One decoded batch reply.
    struct Batch {
        var events: [BSONDocument]
        var cursorID: Int64
        /// The collection component of the cursor's `ns`, which `killCursors` needs verbatim.
        var collection: String?
        /// The cursor's position *after* this batch, whether or not the batch held any events.
        ///
        /// This is what keeps a tail on a quiet collection resumable: without it, a stream that
        /// sits idle for longer than the oplog window can hold has only its last event's token to
        /// resume from, and comes back to `ChangeStreamHistoryLost` for changes it never missed.
        var postBatchResumeToken: ResumeToken?
        /// The server's own clock at the moment the cursor opened. The resume position for a
        /// stream that fails before it has delivered a single event.
        var operationTime: (seconds: Int32, increment: Int32)?
    }

    /// Pulls the events, the cursor id, the namespace and both resume positions out of an
    /// `aggregate` or `getMore` reply.
    static func batch(from reply: BSONDocument) -> Batch? {
        guard let cursor = reply["cursor"] as? Document else { return nil }
        let documents = (cursor["firstBatch"] as? Document) ?? (cursor["nextBatch"] as? Document)
        let namespace = cursor.string(atPath: "ns")
        let operationTime = reply["operationTime"] as? Timestamp
        return Batch(
            events: documents?.values.compactMap { $0 as? Document } ?? [],
            cursorID: cursor.int64(atPath: "id") ?? 0,
            collection: namespace?.split(separator: ".", maxSplits: 1).last.map(String.init),
            postBatchResumeToken: (cursor["postBatchResumeToken"] as? Document).map(ResumeToken.init),
            operationTime: operationTime.map { (seconds: $0.timestamp, increment: $0.increment) }
        )
    }
}

// MARK: - Hex helper

/// File-scoped on purpose: `Data` is a stdlib type every module extends, and a second
/// `hexDescription` elsewhere in KalkiKit would be a redeclaration.
private extension Data {
    /// Lowercase hex, used only to give a resume token without `_data` a stable identity.
    var hexDescription: String {
        map { String(format: "%02x", $0) }.joined()
    }
}
