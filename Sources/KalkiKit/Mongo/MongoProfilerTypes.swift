import Foundation
import MongoKitten

/// The database profiler: its per-database setting, the entries it writes to `system.profile`,
/// and the one derived number that makes the whole feature worth having — how much work the
/// server did per document it returned.

// MARK: - Status

/// The `profile` setting of one database, as `{ profile: -1 }` reports it.
///
/// Profiling is a **per-database, server-side** setting that survives the app. Kalki therefore
/// treats changing it as a write (CONN-8) and always shows what it was, so a user who turns it on
/// to diagnose something can put it back.
public struct ProfilingStatus: Sendable, Hashable {

    /// The three levels the server accepts. `-1` is a query, not a level, so it is not here.
    public enum Level: Int, Sendable, Hashable, CaseIterable {
        /// The profiler is off. `slowms` still governs the slow-query log line.
        case off = 0
        /// Record operations slower than `slowMS` (subject to `sampleRate`).
        case slow = 1
        /// Record every operation. Expensive, and on a busy server it will fill the capped
        /// collection in seconds.
        case all = 2

        public var label: String {
            switch self {
            case .off: return "Off"
            case .slow: return "Slow operations only"
            case .all: return "All operations"
            }
        }
    }

    public var database: String
    public var level: Level
    /// Operations at or above this many milliseconds are profiled at level 1.
    public var slowMS: Int
    /// Fraction of slow operations actually recorded, 0…1. Present from MongoDB 4.0.
    public var sampleRate: Double
    /// The optional server-side filter that decides which operations get profiled.
    public var filter: BSONDocument?

    public init(
        database: String,
        level: Level,
        slowMS: Int,
        sampleRate: Double = 1,
        filter: BSONDocument? = nil
    ) {
        self.database = database
        self.level = level
        self.slowMS = slowMS
        self.sampleRate = sampleRate
        self.filter = filter
    }

    /// Decodes a `{ profile: -1 }` reply, or the reply of a `{ profile: N }` write — which
    /// reports the **previous** setting in exactly the same shape, which is what makes restoring
    /// it after a diagnostic session possible.
    public init(database: String, reply: BSONDocument) {
        let raw = Int(reply.int64(atPath: "was") ?? 0)
        self.init(
            database: database,
            level: Level(rawValue: raw) ?? .off,
            slowMS: Int(reply.int64(atPath: "slowms") ?? 100),
            sampleRate: reply.double(atPath: "sampleRate") ?? 1,
            filter: reply["filter"] as? Document
        )
    }

    /// `Slow operations only · over 100 ms · 100% sampled` — the profiler header line.
    public var summary: String {
        switch level {
        case .off:
            return "Off"
        case .slow:
            var text = "Slow operations only · over \(slowMS) ms"
            if sampleRate < 1 { text += " · \(Int((sampleRate * 100).rounded()))% sampled" }
            return text
        case .all:
            return "All operations"
        }
    }

    /// True when this setting writes a `system.profile` entry for ordinary traffic — the thing a
    /// UI must warn about before it is left switched on against production.
    public var isRecording: Bool { level != .off }
}

// MARK: - Efficiency

/// How much work the server did for each document it gave back.
///
/// This is the number that makes a profiler useful rather than merely factual. `millis` tells you
/// a query was slow; the examined-to-returned ratio tells you *why*, and whether an index would
/// fix it. MongoDB's own guidance is that a healthy query examines close to as many documents as
/// it returns, and that a ratio far above 1 means the server is reading rows it then throws away.
///
/// Thresholds used here, applied to whichever of the two ratios is worse:
///
/// | ratio | verdict | what it means |
/// |---|---|---|
/// | ≤ 2 | ideal | almost everything read was returned |
/// | ≤ 10 | acceptable | some over-read; usually a compound-index ordering issue |
/// | ≤ 100 | wasteful | the index is not selective enough for this filter |
/// | > 100 | severe | typically a collection scan, or a sort with no supporting index |
///
/// `keysExamined == 0` with documents examined is a collection scan whatever the ratio says, and
/// is called out separately: at small collection sizes a scan can look "ideal" by ratio and still
/// be the thing that falls over at ten times the data.
public struct ScanEfficiency: Sendable, Hashable {

    public enum Verdict: String, Sendable, Hashable, CaseIterable {
        case ideal
        case acceptable
        case wasteful
        case severe
        /// Nothing was examined — a no-op, a command, or an operation the profiler does not
        /// report counters for.
        case unknown

        public var label: String {
            switch self {
            case .ideal: return "Efficient"
            case .acceptable: return "Acceptable"
            case .wasteful: return "Wasteful"
            case .severe: return "Very inefficient"
            case .unknown: return "Not measured"
            }
        }
    }

    public var docsExamined: Int64
    public var keysExamined: Int64
    public var returned: Int64

    public init(docsExamined: Int64, keysExamined: Int64, returned: Int64) {
        self.docsExamined = max(0, docsExamined)
        self.keysExamined = max(0, keysExamined)
        self.returned = max(0, returned)
    }

    /// Ratios are taken against `max(returned, 1)`: an operation that examined 50 000 documents
    /// and returned none is the single worst case there is, and dividing by zero to call it
    /// "unknown" would hide exactly the query the user is hunting for.
    private var divisor: Double { Double(max(returned, 1)) }

    /// Documents read per document returned. `nil` when nothing was examined.
    public var documentsPerReturn: Double? {
        docsExamined == 0 && keysExamined == 0 ? nil : Double(docsExamined) / divisor
    }

    /// Index keys read per document returned. `nil` when nothing was examined.
    public var keysPerReturn: Double? {
        docsExamined == 0 && keysExamined == 0 ? nil : Double(keysExamined) / divisor
    }

    /// No index was used: the server walked the collection.
    public var isCollectionScan: Bool { keysExamined == 0 && docsExamined > 0 }

    public var verdict: Verdict {
        guard let documents = documentsPerReturn, let keys = keysPerReturn else { return .unknown }
        let worst = max(documents, keys)
        switch worst {
        case ..<2: return .ideal
        case ..<10: return .acceptable
        case ..<100: return .wasteful
        default: return .severe
        }
    }

    /// `1 200 examined → 1 returned (1200×)`, ready for a table cell.
    public var summary: String {
        guard let documents = documentsPerReturn else { return "no documents examined" }
        let ratio = documents >= 10 ? String(Int(documents.rounded())) : String(format: "%.1f", documents)
        return "\(docsExamined) examined → \(returned) returned (\(ratio)×)"
    }
}

// MARK: - Entry

/// One `system.profile` document.
public struct ProfilerEntry: Sendable, Hashable, Identifiable {

    public var ts: Date
    /// `query`, `command`, `insert`, `update`, `remove`, `getmore`.
    public var op: String
    public var ns: String
    public var millis: Int
    /// `IXSCAN { placedAt: -1 }`, `COLLSCAN`, `IDHACK`, … — the same vocabulary as explain.
    public var planSummary: String?
    public var docsExamined: Int64
    public var keysExamined: Int64
    public var nreturned: Int64
    /// The operation itself, as the server recorded it.
    public var command: BSONDocument
    public var client: String?
    public var appName: String?
    public var user: String?

    /// `ts` alone is not unique — two operations can share a millisecond — so identity folds in
    /// the namespace and the duration, which is enough for a table that is only ever appended to.
    public var id: String {
        "\(ts.timeIntervalSince1970)|\(ns)|\(op)|\(millis)|\(nreturned)"
    }

    public var efficiency: ScanEfficiency {
        ScanEfficiency(docsExamined: docsExamined, keysExamined: keysExamined, returned: nreturned)
    }

    /// The collection half of `ns`, for grouping.
    public var collection: String? {
        let parts = ns.split(separator: ".", maxSplits: 1)
        return parts.count == 2 ? String(parts[1]) : nil
    }

    public init(
        ts: Date,
        op: String,
        ns: String,
        millis: Int,
        planSummary: String? = nil,
        docsExamined: Int64 = 0,
        keysExamined: Int64 = 0,
        nreturned: Int64 = 0,
        command: BSONDocument = [:],
        client: String? = nil,
        appName: String? = nil,
        user: String? = nil
    ) {
        self.ts = ts
        self.op = op
        self.ns = ns
        self.millis = millis
        self.planSummary = planSummary
        self.docsExamined = docsExamined
        self.keysExamined = keysExamined
        self.nreturned = nreturned
        self.command = command
        self.client = client
        self.appName = appName
        self.user = user
    }

    /// Decodes one `system.profile` document.
    ///
    /// Returns `nil` only when the document has no `ts`, which every profiler entry has and
    /// nothing else in that collection does. Field names differ across server versions and
    /// operation types — `nreturned` is absent on writes, pre-3.0 servers wrote `nscanned` for
    /// keys and `nscannedObjects` for documents, `user` arrives as `user` or as the first entry
    /// of `userNames` — so each one is read through its aliases rather than assumed.
    public init?(document: BSONDocument) {
        guard let timestamp = document["ts"] as? Date else { return nil }
        self.init(
            ts: timestamp,
            op: document.string(atPath: "op") ?? "command",
            ns: document.string(atPath: "ns") ?? "",
            millis: Int(document.int64(atPath: "millis") ?? 0),
            planSummary: document.string(atPath: "planSummary"),
            docsExamined: document.int64(atPath: "docsExamined")
                ?? document.int64(atPath: "nscannedObjects") ?? 0,
            keysExamined: document.int64(atPath: "keysExamined")
                ?? document.int64(atPath: "nscanned") ?? 0,
            nreturned: document.int64(atPath: "nreturned")
                ?? document.int64(atPath: "nMatched") ?? 0,
            command: (document["command"] as? Document) ?? (document["query"] as? Document) ?? [:],
            client: document.string(atPath: "client"),
            appName: document.string(atPath: "appName"),
            user: document.string(atPath: "user")
                ?? ((document["userNames"] as? Document)?.values.first as? Document)?
                    .string(atPath: "user")
        )
    }
}

// MARK: - Command construction

/// Builds the profiler commands, free of I/O so the wire documents can be asserted in tests.
///
/// Getting these wrong is not a cosmetic bug: `{ profile: 2 }` sent where `{ profile: -1 }` was
/// meant silently turns full profiling on against whatever database the user was merely *looking*
/// at, and on a production server that is a real incident.
enum ProfilerCommands {

    /// The collection the profiler writes to. Not a real collection until profiling is first
    /// enabled on the database.
    static let systemProfile = "system.profile"

    /// `{ profile: -1 }` — read the current setting. `-1` is the documented "query" value and
    /// changes nothing.
    static let readStatus: BSONDocument = ["profile": -1]

    /// `{ profile: N, slowms: …, sampleRate: … }`.
    ///
    /// `slowms` and `sampleRate` are only sent when the caller supplies them: both are
    /// **server-wide** knobs that the `profile` command happens to set, so passing the current
    /// value back unasked would quietly re-assert a setting the user never touched.
    static func setLevel(_ level: ProfilingStatus.Level, slowMS: Int?, sampleRate: Double?) -> BSONDocument {
        var command: BSONDocument = ["profile": level.rawValue]
        if let slowMS { command["slowms"] = slowMS }
        if let sampleRate { command["sampleRate"] = sampleRate }
        return command
    }

    /// The `find` over `system.profile`, newest first.
    ///
    /// Sorted by `$natural: -1` rather than `{ ts: -1 }`. `system.profile` is capped, so natural
    /// order *is* insertion order and reversing it is free; a `ts` sort has no index to use and
    /// would be an in-memory sort of the whole collection, which is precisely the kind of query
    /// this feature exists to help people stop writing.
    static func entries(database: String, filter: BSONDocument?, limit: Int) -> BSONDocument {
        var command: BSONDocument = ["find": systemProfile]
        command["filter"] = effectiveFilter(database: database, userFilter: filter)
        command["sort"] = ["$natural": -1] as Document
        command["limit"] = max(1, limit)
        command["batchSize"] = max(1, limit)
        return command
    }

    /// Excludes Kalki's own reads of `system.profile` from the result.
    ///
    /// At level 2 the read that populates the profiler view is itself profiled, so without this
    /// the top of the list fills with Kalki looking at itself and pushes the user's actual slow
    /// query off the screen within a couple of refreshes.
    static func effectiveFilter(database: String, userFilter: BSONDocument?) -> BSONDocument {
        let exclusion: BSONDocument = ["ns": ["$ne": database + "." + systemProfile] as Document]
        guard let userFilter, !userFilter.isEmpty else { return exclusion }
        return ["$and": Document.array([userFilter, exclusion])]
    }

    /// `NamespaceNotFound`: the database has never had profiling enabled, so `system.profile`
    /// does not exist. That is an empty profiler, not a failure to report.
    static let namespaceNotFound = 26

    static func isMissingProfileCollection(_ error: KalkiError) -> Bool {
        guard case .server(let code, let message) = error else { return false }
        if code == namespaceNotFound { return true }
        // Some builds answer a find on a missing namespace with no code at all.
        return code == nil && message.localizedCaseInsensitiveContains("ns not found")
    }
}
