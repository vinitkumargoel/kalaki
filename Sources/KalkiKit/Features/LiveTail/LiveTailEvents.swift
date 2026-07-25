import Foundation
import MongoKitten

/// The parts of the live tail that are pure logic: the bounded ring buffer, the one-line summary
/// each event renders as, the server-side filter, and the classification of the four failures a
/// change stream can hand a user.
///
/// Deliberately free of SwiftUI so all of it is testable without a window and without a server —
/// the ring buffer in particular is the correctness crux of this feature (a busy collection emits
/// thousands of events a second and an unbounded array is an out-of-memory crash), and a crux that
/// can only be exercised through a view is a crux that is not exercised.

// MARK: - Ring buffer

/// A fixed-capacity, oldest-dropping store of change events.
///
/// The whole point is that memory is bounded no matter how fast the collection is written to. When
/// the buffer is full a new event overwrites the oldest one and ``droppedCount`` goes up — the
/// number the UI is required to show, because quietly discarding data a user is watching is worse
/// than admitting it.
///
/// Storage is circular rather than an array with `removeFirst()`: at 2 000 events and a few
/// thousand writes a second, shuffling the array on every arrival is the difference between a
/// live tail and a stutter.
struct LiveTailRing {

    /// Ships as the default cap. Two thousand 28 pt rows is far more scrollback than anyone reads,
    /// and at a typical event size it costs single-digit megabytes.
    static let defaultCapacity = 2_000

    /// Below this a tail is not a tail, it is a peephole.
    static let minimumCapacity = 100

    /// Above this the "bounded memory" promise stops being true, so the setting refuses to go
    /// higher rather than letting a user configure their way into the crash this type exists to
    /// prevent.
    static let maximumCapacity = 50_000

    /// Caps offered by the buffer-size picker.
    static let offeredCapacities = [500, 1_000, 2_000, 5_000, 10_000, 50_000]

    private(set) var capacity: Int
    /// Circular storage. `nil` slots only exist before the ring has filled once.
    private var storage: [ChangeEvent?]
    /// Index of the oldest live element.
    private var start = 0
    private(set) var count = 0
    /// Events overwritten because the buffer was full. Never inferred — always counted.
    private(set) var droppedCount = 0
    /// Events accepted since the last ``clear()``, including the ones later dropped.
    private(set) var receivedCount = 0

    init(capacity: Int = defaultCapacity) {
        let clamped = Self.clamp(capacity)
        self.capacity = clamped
        storage = Array(repeating: nil, count: clamped)
    }

    static func clamp(_ value: Int) -> Int {
        min(maximumCapacity, max(minimumCapacity, value))
    }

    var isEmpty: Bool { count == 0 }
    var isFull: Bool { count == capacity }
    var hasDroppedEvents: Bool { droppedCount > 0 }

    /// `0…1` — how much of the cap is in use, for the buffer meter.
    var fillFraction: Double {
        capacity == 0 ? 0 : min(1, Double(count) / Double(capacity))
    }

    mutating func append(_ event: ChangeEvent) {
        receivedCount += 1
        if count == capacity {
            storage[start] = event
            start = (start + 1) % capacity
            droppedCount += 1
        } else {
            storage[(start + count) % capacity] = event
            count += 1
        }
    }

    /// Newest first — the order the list draws in, and the order this feature is specified in.
    var newestFirst: [ChangeEvent] {
        guard count > 0 else { return [] }
        var events: [ChangeEvent] = []
        events.reserveCapacity(count)
        var offset = count - 1
        while offset >= 0 {
            if let event = storage[(start + offset) % capacity] { events.append(event) }
            offset -= 1
        }
        return events
    }

    var newest: ChangeEvent? {
        guard count > 0 else { return nil }
        return storage[(start + count - 1) % capacity]
    }

    var oldest: ChangeEvent? {
        guard count > 0 else { return nil }
        return storage[start]
    }

    /// Empties the buffer and resets the counters that describe it.
    ///
    /// The drop count goes with the events: "318 dropped" said about a buffer the user has just
    /// emptied describes nothing they can see, which makes it noise rather than honesty. The
    /// model keeps its own since-start total for the status line.
    mutating func clear() {
        storage = Array(repeating: nil, count: capacity)
        start = 0
        count = 0
        droppedCount = 0
        receivedCount = 0
    }

    /// Resizes the cap, keeping the newest events.
    ///
    /// Shrinking counts what it discards as dropped, because from the reader's point of view those
    /// events are gone for exactly the reason every other drop happens: the buffer was too small.
    mutating func setCapacity(_ newValue: Int) {
        let clamped = Self.clamp(newValue)
        guard clamped != capacity else { return }

        let kept = Array(newestFirst.prefix(clamped).reversed())
        let lost = max(0, count - clamped)
        let previouslyDropped = droppedCount
        let previouslyReceived = receivedCount

        capacity = clamped
        storage = Array(repeating: nil, count: clamped)
        start = 0
        count = 0
        droppedCount = 0
        receivedCount = 0
        for event in kept { append(event) }

        droppedCount = previouslyDropped + lost
        receivedCount = previouslyReceived
    }
}

// MARK: - Row content

/// The text a change event renders as. One place, so the row, the accessibility label, the
/// tooltip and the copy action can never drift.
enum LiveTailSummary {

    /// Fields named in the one-line summary of an insert or a replace before it says "+ n more".
    static let summarisedFieldLimit = 4

    /// The document the event is about — normally its `_id`, plus the shard key on a sharded
    /// cluster. Namespace-level events (`drop`, `dropDatabase`, `invalidate`) have no document,
    /// so the namespace itself is the subject.
    static func keyText(for event: ChangeEvent, settings: DisplaySettings = .default) -> String {
        guard let key = event.documentKey, !key.isEmpty else {
            return event.namespace?.displayName ?? "—"
        }
        guard let id = key["_id"] else {
            return key.keys
                .map { "\($0)=\(BSONBridge.display(key[$0] ?? Null(), settings: settings))" }
                .joined(separator: " ")
        }
        let identity = BSONBridge.display(id, settings: settings)
        let shardKey = key.keys.filter { $0 != "_id" }
        guard !shardKey.isEmpty else { return identity }
        return identity + " · " + shardKey
            .map { "\($0)=\(BSONBridge.display(key[$0] ?? Null(), settings: settings))" }
            .joined(separator: " ")
    }

    /// BSON colour bucket of the `_id`, so the key column is typed exactly as it is everywhere
    /// else in the app (PRD §3.1 "BSON type colors (everywhere)").
    static func keyColorToken(for event: ChangeEvent) -> BSONColorToken {
        guard let id = event.documentKey?["_id"] else { return .neutral }
        return BSONBridge.color(id)
    }

    /// One line saying what actually changed.
    ///
    /// For an update this is the server's own `updateDescription`, which is the only content a
    /// change stream carries without `fullDocument: updateLookup` — and the reason watching
    /// updates is useful at all.
    static func text(for event: ChangeEvent, settings: DisplaySettings = .default) -> String {
        switch event.operation {
        case .insert, .replace:
            guard let document = event.fullDocument else {
                return event.operation == .insert ? "document inserted" : "document replaced"
            }
            return fieldSummary(document)

        case .update:
            guard let description = event.updateDescription, !description.isEmpty else {
                // An update with an empty description is a real reply shape: a pipeline update
                // that changed nothing observable still emits an event.
                return "updated, no field changes reported"
            }
            return description.summary

        case .delete:
            return "document deleted"

        case .drop:
            return "collection \(event.namespace?.collection ?? "") dropped"

        case .dropDatabase:
            return "database \(event.namespace?.database ?? "") dropped"

        case .rename:
            guard let destination = event.raw["to"] as? Document,
                  let database = destination.string(atPath: "db") else {
                return "collection renamed"
            }
            let collection = destination.string(atPath: "coll").map { "." + $0 } ?? ""
            return "renamed to \(database)\(collection)"

        case .invalidate:
            return "the tail ended — the collection was dropped or renamed"

        case .other(let name):
            // Server event types newer than this build reach the user by name rather than being
            // dropped. See `ChangeOperation.other`.
            return name
        }
    }

    private static func fieldSummary(_ document: BSONDocument) -> String {
        let keys = document.keys.filter { $0 != "_id" }
        guard !keys.isEmpty else {
            return document.isEmpty ? "empty document" : "only _id"
        }
        let shown = keys.prefix(summarisedFieldLimit)
        let remainder = keys.count - shown.count
        let suffix = remainder > 0 ? ", +\(remainder) more" : ""
        return shown.joined(separator: ", ") + suffix
    }
}

/// Zebra-striping for the event list, keyed to the event's own identity rather than its position.
///
/// The list is newest-first and grows at the head (``LiveTailRing/newestFirst``), so a stripe
/// derived from an enumerated index flips every already-visible row's banding every time a new
/// event arrives — a strobe, not a stable zebra table. The resume token (``ChangeEvent/id``) never
/// changes for a given event once it has arrived, so hashing it gives every row a band that stays
/// put for as long as the row itself is on screen, regardless of how many events are prepended
/// ahead of it.
/// `Hashable.hashValue` is seeded per process, so it would give the same event a different band on
/// every launch and make the rendered list unreproducible. This is a fixed FNV-1a over the token's
/// bytes instead: same event, same band, every run.
enum LiveTailBanding {
    static func isStriped(for event: ChangeEvent) -> Bool {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in event.id.utf8 {
            hash ^= UInt64(byte)
            hash &*= 0x0000_0100_0000_01b3
        }
        return hash.isMultiple(of: 2) == false
    }
}

/// The uppercase pill each operation renders as, matching the app's badge vocabulary.
enum LiveTailOperationLabel {

    static func badge(_ operation: ChangeOperation) -> String {
        switch operation {
        case .insert: return "INSERT"
        case .update: return "UPDATE"
        case .replace: return "REPLACE"
        case .delete: return "DELETE"
        case .drop: return "DROP"
        case .dropDatabase: return "DROP DB"
        case .rename: return "RENAME"
        case .invalidate: return "INVALIDATE"
        case .other(let name): return name.uppercased()
        }
    }

    /// Spoken form, so VoiceOver reads "insert" rather than the pill's shouted abbreviation.
    static func spoken(_ operation: ChangeOperation) -> String {
        switch operation {
        case .dropDatabase: return "drop database"
        default: return operation.serverValue
        }
    }
}

// MARK: - Formatting

/// Numbers and durations the live tail prints. All mono, all locale-independent (a live tail is
/// read next to a `mongosh` window, and the two must agree).
enum LiveTailFormat {

    /// `now`, `4s`, `3m`, `2h` — a tail's ages are seconds old, so this is deliberately terser
    /// than ``RelativeTime``, which is written for "refreshed 4 min ago" staleness strips.
    static func age(_ seconds: TimeInterval) -> String {
        let elapsed = max(0, seconds)
        switch elapsed {
        case ..<1: return "now"
        case ..<60: return "\(Int(elapsed))s"
        case ..<3_600: return "\(Int(elapsed / 60))m"
        case ..<86_400: return "\(Int(elapsed / 3_600))h"
        default: return "\(Int(elapsed / 86_400))d"
        }
    }

    static func age(of date: Date?, now: Date) -> String? {
        guard let date else { return nil }
        return age(now.timeIntervalSince(date))
    }

    /// `0/s`, `12.4/s`, `1.2k/s`. One decimal under ten so a slow trickle is still visible.
    static func rate(_ eventsPerSecond: Double) -> String {
        guard eventsPerSecond > 0 else { return "0/s" }
        if eventsPerSecond >= 1_000 {
            return ShortCount.text(Int64(eventsPerSecond.rounded())) + "/s"
        }
        if eventsPerSecond < 10 {
            var text = String(format: "%.1f", eventsPerSecond)
            if text.hasSuffix(".0") { text.removeLast(2) }
            return text + "/s"
        }
        return "\(Int(eventsPerSecond.rounded()))/s"
    }

    /// `1,204` — grouped, never localised, same as every other count in the app.
    static func count(_ value: Int) -> String { ShortCount.exact(Int64(value)) }
}

// MARK: - Server-side filter

/// The `$match` the tail asks the *server* to apply.
///
/// Filtering client-side would mean paying the network and decode cost of every write on the
/// collection and then throwing most of it away, which defeats the point of watching a busy
/// namespace at all. The stage goes into the change-stream pipeline right after `$changeStream`.
struct LiveTailFilter: Equatable {

    /// Operation types to report. All of ``ChangeOperation/filterable`` means "no filter", which
    /// is not the same thing as listing them all: an explicit `$in` would also exclude any event
    /// type this build does not know by name (see ``ChangeOperation/other(_:)``).
    var operations: Set<ChangeOperation>

    /// Relaxed JSON typed by the user, matched against the *event* document — so the fields
    /// available are `fullDocument.*`, `updateDescription.updatedFields.*`, `ns.*` and
    /// `documentKey.*`, not the collection's own top-level fields.
    var matchText: String

    static let allOperations = Set(ChangeOperation.filterable)

    init(operations: Set<ChangeOperation> = allOperations, matchText: String = "") {
        self.operations = operations
        self.matchText = matchText
    }

    var trimmedMatch: String { matchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// `{}` typed out is the same as nothing typed at all — the query bar treats it that way too.
    var isMatchBlank: Bool {
        let text = trimmedMatch
        return text.isEmpty || text == "{}" || text == "{ }"
    }

    var isFilteringOperations: Bool { operations.count < Self.allOperations.count }

    var isActive: Bool { isFilteringOperations || !isMatchBlank }

    /// `insert, delete · { "fullDocument.status": "paid" }` — the summary shown in the header when
    /// the filter is collapsed.
    var summary: String? {
        var parts: [String] = []
        if isFilteringOperations {
            parts.append(
                ChangeOperation.filterable
                    .filter(operations.contains)
                    .map(\.serverValue)
                    .joined(separator: ", ")
            )
        }
        if !isMatchBlank { parts.append(trimmedMatch) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// Throws ``KalkiError/parse(_:position:)`` when the `$match` text is not parseable.
    func parsedMatch() throws -> BSONDocument? {
        guard !isMatchBlank else { return nil }
        let document = try BSONBridge.parseRelaxed(trimmedMatch)
        return document.isEmpty ? nil : document
    }

    /// The stages appended after `$changeStream`.
    ///
    /// Two conditions are combined with `$and` rather than merged into one document, because
    /// merging would silently drop the user's own `operationType` clause if they wrote one.
    func pipeline() throws -> [BSONDocument] {
        var conditions: [BSONDocument] = []

        if isFilteringOperations {
            let wanted = ChangeOperation.filterable
                .filter(operations.contains)
                .map { $0.serverValue as Primitive }
            conditions.append(["operationType": ["$in": Document.array(wanted)] as BSONDocument])
        }
        if let match = try parsedMatch() {
            conditions.append(match)
        }

        guard let first = conditions.first else { return [] }
        if conditions.count == 1 { return [["$match": first]] }
        return [["$match": ["$and": Document.array(conditions.map { $0 as Primitive })] as BSONDocument]]
    }

    /// Toggles one operation, refusing to leave the set empty — a tail filtered down to nothing
    /// would be a control that turns the feature off while claiming to be streaming.
    mutating func toggle(_ operation: ChangeOperation) {
        if operations.contains(operation) {
            guard operations.count > 1 else { return }
            operations.remove(operation)
        } else {
            operations.insert(operation)
        }
    }

    mutating func selectAllOperations() { operations = Self.allOperations }
}

// MARK: - Failures

/// What a retry button on a failed tail would actually do. Both are real recoveries with
/// different data consequences, so they get different words.
enum LiveTailRetry: String, Equatable, Sendable {

    /// Re-open from the last resume token: the changes that happened while the tail was down are
    /// replayed, so nothing is missed.
    case resume

    /// Open a fresh cursor from now. The gap is not recoverable and the button says so.
    case restart

    var title: String {
        switch self {
        case .resume: return "Reconnect"
        case .restart: return "Start a new tail"
        }
    }

    var help: String {
        switch self {
        case .resume:
            return "Re-open the change stream where it left off, so changes made while it was "
                + "disconnected are still delivered."
        case .restart:
            return "Open a new change stream from now. Changes made since the tail stopped will "
                + "not be shown."
        }
    }
}

/// The failures a live tail has to speak about in its own words.
///
/// A lens on ``KalkiError`` rather than a replacement for it: the service layer classifies once
/// (NFR-3) and this decides what a person watching a collection needs to read.
enum LiveTailFault: Equatable {

    /// No oplog to follow. Recognised before the command leaves the machine.
    case requiresReplicaSet

    /// `ChangeStreamHistoryLost` (286) — the resume point aged out of the oplog.
    case historyLost

    /// `ChangeStreamFatalError` (280) — the server ended the stream for good.
    case fatal

    /// The connected user may not watch this namespace.
    case permissionDenied(String)

    /// The socket went away or a deadline elapsed.
    case connectionLost(String)

    /// Everything else, already classified.
    case server(KalkiError)

    /// Recognises a fault in an error the service layer has already classified.
    static func classify(_ error: KalkiError) -> LiveTailFault {
        if let fault = ChangeStreamFault.from(error) {
            switch fault {
            case .requiresReplicaSet: return .requiresReplicaSet
            case .historyLost: return .historyLost
            case .fatal: return .fatal
            }
        }
        switch error {
        case .permissionDenied(let message), .auth(let message):
            return .permissionDenied(message)
        case .network(let message):
            return .connectionLost(message)
        case .timeout:
            return .connectionLost("The server stopped answering before the deadline elapsed.")
        default:
            return .server(error)
        }
    }

    /// Headline. Says what happened, never the server's error name.
    var title: String {
        switch self {
        case .requiresReplicaSet: return "Live Tail needs a replica set"
        case .historyLost: return "This tail cannot be resumed"
        case .fatal: return "The server ended this live tail"
        case .permissionDenied: return "Not allowed to watch this collection"
        case .connectionLost: return "The connection dropped, so the tail stopped"
        case .server(let error): return error.headline
        }
    }

    /// The sentence under the headline: what it means and what to do about it.
    var message: String {
        switch self {
        case .requiresReplicaSet:
            return "This connection is a standalone server. It has no oplog, so there are no "
                + "changes for Kalki to follow. Connect to a replica set or a sharded cluster to "
                + "use Live Tail."
        case .historyLost:
            return "The oplog no longer reaches back to where this tail left off, so the changes "
                + "made while it was disconnected have been lost. Starting a new tail picks up "
                + "from now."
        case .fatal:
            return "The server closed the change stream and says re-opening it from the same "
                + "point will not work. Starting a new tail opens a fresh cursor from now."
        case .permissionDenied:
            return "The connected user needs the changeStream and find privileges on this "
                + "collection. Nothing was changed on the server."
        case .connectionLost:
            return "Kalki kept the last change it saw, so reconnecting replays anything that "
                + "happened while the tail was down."
        case .server(let error):
            return error.errorDescription ?? "The server refused the change stream."
        }
    }

    /// Raw server text, kept verbatim behind "Details ⌄".
    var detail: String? {
        switch self {
        case .requiresReplicaSet:
            return ChangeStreamFault.requiresReplicaSet.kalkiError.errorDescription
        case .historyLost:
            return ChangeStreamFault.historyLost.kalkiError.errorDescription
        case .fatal:
            return ChangeStreamFault.fatal.kalkiError.errorDescription
        case .permissionDenied(let text), .connectionLost(let text):
            return text.isEmpty ? nil : text
        case .server(let error):
            if case .server(let code, let message) = error {
                return code.map { "code \($0): \(message)" } ?? message
            }
            return error.errorDescription
        }
    }

    /// What the retry button should do, or `nil` where retrying could only fail the same way —
    /// a tail against a standalone will never work, and offering a button that cannot help is
    /// the spinner-that-hangs-forever problem wearing a different hat.
    func retry(hasResumeToken: Bool) -> LiveTailRetry? {
        switch self {
        case .requiresReplicaSet, .permissionDenied:
            return nil
        case .historyLost, .fatal:
            return .restart
        case .connectionLost:
            return hasResumeToken ? .resume : .restart
        case .server(let error):
            guard error.isRetryable else { return nil }
            return hasResumeToken ? .resume : .restart
        }
    }
}
