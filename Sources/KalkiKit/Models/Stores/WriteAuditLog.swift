import Combine
import Foundation
import MongoKitten

// MARK: - Filter shape

/// The *shape* of a filter or update document: field names and operators kept, every value
/// thrown away and replaced by its BSON type name.
///
/// `{ status: "shipped", card: { $eq: "4111 1111 1111 1111" } }` becomes
/// `{ status: <str>, card: { $eq: <str> } }`.
///
/// This type is why ``WriteAuditLog`` can promise never to write a document value to disk. The
/// only way to build one from live data is ``init(redacting:)``, which walks the document and
/// keeps nothing but the structure; there is deliberately no initialiser that takes rendered
/// text. The `Codable` conformance exists solely so the app can read back lines it wrote itself.
///
/// Field *names* are kept on purpose — a shape without them says nothing, and a filter's keys are
/// schema written by the user, not data read out of the collection. The Safety settings pane says
/// exactly this, in those words.
struct FilterShape: Codable, Hashable, Sendable, CustomStringConvertible {

    /// The redacted rendering, e.g. `{ status: <str>, total: { $gt: <int> } }`.
    private(set) var text: String
    /// Number of top-level keys. `0` means the filter selected the whole collection.
    private(set) var fieldCount: Int

    /// The empty filter — the one that means "every document in the collection".
    static let everything = FilterShape(text: "{ }", fieldCount: 0)

    private init(text: String, fieldCount: Int) {
        self.text = text
        self.fieldCount = fieldCount
    }

    /// Builds the shape of `document`, discarding every leaf value.
    init(redacting document: BSONDocument) {
        self.fieldCount = document.keys.count
        self.text = Self.render(document, depth: 0)
    }

    var isEverything: Bool { fieldCount == 0 }

    var description: String { text }

    // MARK: Rendering

    /// Hard ceilings, so one pathological filter cannot bloat a bounded log file: 24 keys per
    /// level, 6 levels of nesting, 3 array elements, 400 characters overall.
    private static let maxKeysPerLevel = 24
    private static let maxDepth = 6
    private static let maxArrayElements = 3
    static let maxTextLength = 400

    private static func render(_ document: BSONDocument, depth: Int) -> String {
        if document.isArray { return renderArray(document, depth: depth) }
        guard !document.keys.isEmpty else { return "{ }" }
        guard depth < maxDepth else { return "{ … }" }

        var parts: [String] = []
        for pair in document.pairs.prefix(maxKeysPerLevel) {
            parts.append("\(pair.key): \(renderValue(pair.value, depth: depth + 1))")
        }
        if document.keys.count > maxKeysPerLevel {
            parts.append("… \(document.keys.count - maxKeysPerLevel) more")
        }
        return clamp("{ " + parts.joined(separator: ", ") + " }")
    }

    private static func renderArray(_ document: BSONDocument, depth: Int) -> String {
        let values = document.values
        guard !values.isEmpty else { return "[ ]" }
        guard depth < maxDepth else { return "[ … ]" }
        var parts = values.prefix(maxArrayElements).map { renderValue($0, depth: depth + 1) }
        if values.count > maxArrayElements { parts.append("… \(values.count - maxArrayElements) more") }
        return clamp("[ " + parts.joined(separator: ", ") + " ]")
    }

    /// Every leaf collapses to `<type>`. Regular expressions collapse too: a pattern is written
    /// by the user but can quote a value they are hunting for, and this log is not the place for
    /// a guess about that.
    private static func renderValue(_ value: Primitive, depth: Int) -> String {
        if let nested = value as? BSONDocument { return render(nested, depth: depth) }
        return "<\(BSONBridge.typeName(value))>"
    }

    private static func clamp(_ text: String) -> String {
        guard text.count > maxTextLength else { return text }
        return String(text.prefix(maxTextLength - 1)) + "…"
    }
}

// MARK: - Entry

/// Which write happened. One case per mutating call ``DocumentMutations`` can make.
enum WriteAuditOperation: String, Codable, Hashable, Sendable, CaseIterable {
    case insert
    case replace
    case setField
    case deleteByID
    case updateMany
    case deleteMany

    /// Human wording used in the Safety pane and the audit reader.
    var title: String {
        switch self {
        case .insert: return "Insert"
        case .replace: return "Replace"
        case .setField: return "Set field"
        case .deleteByID: return "Delete"
        case .updateMany: return "Update many"
        case .deleteMany: return "Delete many"
        }
    }

    /// The two operations that get a write-impact preview before they run.
    var hasImpactPreview: Bool { self == .updateMany || self == .deleteMany }

    /// Destructive in the STATE-4 sense — used to colour a future audit viewer.
    var isDestructive: Bool { self == .deleteMany || self == .deleteByID }
}

/// How the write ended.
enum WriteAuditOutcome: String, Codable, Hashable, Sendable {
    case succeeded
    case failed
    /// The user backed out of the confirmation. Recorded because "someone nearly dropped 48k
    /// documents on PROD" is exactly what an audit is for.
    case cancelled
    /// Refused before it reached the wire because the profile is read-only (CONN-8).
    case blockedReadOnly

    var title: String {
        switch self {
        case .succeeded: return "Succeeded"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        case .blockedReadOnly: return "Blocked (read-only)"
        }
    }
}

/// One line of the write audit.
///
/// Everything here is metadata. There is no field that can hold a document value, a password or
/// a connection string: the filter and update are ``FilterShape``s, the failure is a *category*
/// rather than the server's message (a duplicate-key error quotes the offending value), and the
/// connection is identified by the label the user typed, never by its URI.
struct WriteAuditEntry: Codable, Identifiable, Hashable, Sendable {

    var id: UUID
    var timestamp: Date
    /// The profile's display name — the label in the sidebar, not its URI.
    var connectionName: String
    var environment: ConnectionEnvironment
    var database: String
    var collection: String
    var operation: WriteAuditOperation
    var filter: FilterShape
    /// Shape of the update document, for `updateMany` and the inline edits.
    var update: FilterShape?
    /// What the impact preview promised. `nil` means the count could not be taken and the user
    /// was asked to confirm an unknown blast radius.
    var previewedCount: Int64?
    /// What the collection held when the preview ran, for the "N of M" line.
    var collectionTotal: Int64?
    /// What the server reported afterwards — matched/modified for an update, deleted for a delete.
    var affectedCount: Int64?
    var outcome: WriteAuditOutcome
    /// Failure *category* (`timeout`, `permissionDenied`, `server`…). Never the server's own text.
    var failureKind: String?
    /// `true` when the user had to type the collection name to get here.
    var requiredTypedConfirmation: Bool

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        connectionName: String,
        environment: ConnectionEnvironment,
        database: String,
        collection: String,
        operation: WriteAuditOperation,
        filter: FilterShape,
        update: FilterShape? = nil,
        previewedCount: Int64? = nil,
        collectionTotal: Int64? = nil,
        affectedCount: Int64? = nil,
        outcome: WriteAuditOutcome,
        failureKind: String? = nil,
        requiredTypedConfirmation: Bool = false
    ) {
        self.id = id
        self.timestamp = timestamp
        self.connectionName = connectionName
        self.environment = environment
        self.database = database
        self.collection = collection
        self.operation = operation
        self.filter = filter
        self.update = update
        self.previewedCount = previewedCount
        self.collectionTotal = collectionTotal
        self.affectedCount = affectedCount
        self.outcome = outcome
        self.failureKind = failureKind
        self.requiredTypedConfirmation = requiredTypedConfirmation
    }

    var namespace: String { "\(database).\(collection)" }

    /// The failure *category* of a `KalkiError`, and nothing else.
    ///
    /// The server's own message is deliberately dropped: a duplicate-key error quotes the value
    /// that collided, and a validation failure quotes the document. The category is what an audit
    /// needs — "this delete failed because the server refused it" — and it cannot leak.
    static func failureKind(_ error: KalkiError) -> String {
        switch error {
        case .parse: return "parse"
        case .auth: return "auth"
        case .network: return "network"
        case .timeout: return "timeout"
        case .tls: return "tls"
        case .permissionDenied: return "permissionDenied"
        case .readOnlyProfile: return "readOnlyProfile"
        case .server(let code, _): return code.map { "server.\($0)" } ?? "server"
        case .cancelled: return "cancelled"
        }
    }

    /// One-line rendering used by the Safety pane's "most recent write" note.
    var summary: String {
        let stamp = KalkiStorage.dateFormatter.string(from: timestamp)
        let count = affectedCount.map { " · \($0)" } ?? ""
        return "\(stamp) \(operation.title) \(namespace)\(count) · \(outcome.rawValue)"
    }
}

// MARK: - File status

/// What is on disk right now, for the Safety pane's honest status line.
struct WriteAuditStatus: Equatable, Sendable {
    var exists: Bool
    var entryCount: Int
    var byteCount: Int
    var rotatedByteCount: Int
    var maxBytes: Int
    /// Lines that could not be decoded — kept visible rather than hidden, so a corrupted log
    /// is never silently under-reported.
    var unreadableLines: Int
    /// Whole generations (the live file, the rotated one) that exist on disk but could not be
    /// read at all — permissions, an ACL, an unreadable volume. Distinct from ``unreadableLines``:
    /// a file that cannot be opened for reading yields no lines to count as unreadable, which is
    /// exactly the gap that let this go unreported before. Defaulted so existing call sites that
    /// predate this field still compile.
    var unreadableGenerations: Int = 0

    static let empty = WriteAuditStatus(
        exists: false,
        entryCount: 0,
        byteCount: 0,
        rotatedByteCount: 0,
        maxBytes: 0,
        unreadableLines: 0
    )

    /// The ceiling the rotation guarantees: the live file plus the one kept generation.
    var totalByteCount: Int { byteCount + rotatedByteCount }
    var ceilingBytes: Int { maxBytes * 2 }
}

// MARK: - Store

/// Safe Mode's local write audit: every write Kalki performs, appended to
/// `~/Library/Application Support/Kalki/write-audit.jsonl`.
///
/// # The privacy promise
///
/// **This file never contains document contents or credentials.** A line holds the time, the
/// connection's *name* and environment, the namespace, which operation ran, the *shape* of the
/// filter and update (see ``FilterShape`` — field names and operators kept, every value replaced
/// by its type), the counts involved, and whether it succeeded. It holds no field values, no
/// `_id`s, no URI, no username and no password, and a failure is recorded as a category rather
/// than the server's message, because a server message can quote the value that upset it.
///
/// The Safety settings pane repeats this promise to the user; if this type ever grows a field
/// that could carry a value, that pane is lying and both have to change together.
///
/// # The other three guarantees
///
/// * **Append-only.** Lines are appended through a `FileHandle` at the end of the file. Nothing
///   already written is ever rewritten, so a crash mid-append can cost the line being written and
///   nothing before it.
/// * **Off the UI.** ``record(_:)`` returns immediately; the encode and the write happen inside
///   a private actor, serialised behind a task chain so lines land in the order they were
///   recorded. ``flush()`` is the seam tests and self-tests use to wait for the tail.
/// * **Bounded.** When the live file would pass ``maxBytes`` it is rotated to a single `.1`
///   generation and a fresh file starts; the older generation is deleted. Two files of at most
///   `maxBytes` each is the hard ceiling, so the log cannot grow without limit.
@MainActor
final class WriteAuditLog: ObservableObject {

    static let shared = WriteAuditLog()

    /// 2 MB live + 2 MB rotated ≈ 4 MB and roughly 20 000 writes of history, which is more than
    /// any one person performs from a GUI and small enough to never matter.
    nonisolated static let defaultMaxBytes = 2 * 1024 * 1024

    let fileURL: URL
    let rotatedURL: URL
    let maxBytes: Int

    /// Last persistence failure, shown inline by the Safety pane (STATE-3: nothing is swallowed).
    @Published private(set) var lastError: String?
    /// Writes recorded by this process since launch — the Safety pane's live counter.
    @Published private(set) var recordedThisSession: Int = 0

    private let file: WriteAuditFile
    private let isEnabled: @MainActor () -> Bool
    /// Tail of the serial append chain. Awaiting it is awaiting every recorded line.
    private var tail: Task<Void, Never> = Task {}

    /// - Parameter isEnabled: read on every ``record(_:)`` so the SET-10 switch takes effect
    ///   immediately. Injected so tests need not touch the shared settings.
    init(
        directory: URL = KalkiStorage.defaultDirectory,
        fileName: String = KalkiStorage.writeAuditFileName,
        rotatedFileName: String = KalkiStorage.rotatedWriteAuditFileName,
        maxBytes: Int = WriteAuditLog.defaultMaxBytes,
        isEnabled: (@MainActor () -> Bool)? = nil
    ) {
        let fileURL = directory.appendingPathComponent(fileName)
        let rotatedURL = directory.appendingPathComponent(rotatedFileName)
        self.fileURL = fileURL
        self.rotatedURL = rotatedURL
        self.maxBytes = maxBytes
        self.file = WriteAuditFile(url: fileURL, rotatedURL: rotatedURL, maxBytes: maxBytes)
        self.isEnabled = isEnabled ?? { SettingsStore.shared.writeAuditLogEnabled }
    }

    /// `true` when the SET-10 switch is on right now.
    var isRecording: Bool { isEnabled() }

    // MARK: - Append

    /// Appends one line. Returns immediately — the encode and the write run off the UI.
    ///
    /// A disabled log drops the entry on the floor, which is the point of the switch; nothing
    /// else in the app changes behaviour when it is off.
    func record(_ entry: WriteAuditEntry) {
        guard isEnabled() else { return }
        recordedThisSession += 1
        let previous = tail
        tail = Task { [weak self] in
            await previous.value
            guard let self else { return }
            do {
                try await self.file.append(entry)
                if self.lastError != nil { self.lastError = nil }
            } catch {
                self.lastError = "The write audit could not be appended to "
                    + "\(self.fileURL.lastPathComponent): \(error.localizedDescription)"
                ToastCenter.shared.warning(
                    "Kalki could not append to the write audit log. The write itself was not affected."
                )
            }
        }
    }

    /// Waits for every recorded line to reach the disk. The app never needs this; the tests and
    /// the self-tests do, because they assert on the file straight after a write.
    func flush() async {
        await tail.value
    }

    // MARK: - Read

    /// The most recent `limit` entries, newest first. Reads both generations.
    func entries(limit: Int = 200) async -> [WriteAuditEntry] {
        await flush()
        let read = await file.read(limit: limit)
        surfaceReadIssues(unreadableLines: read.unreadableLines, unreadableGenerations: read.unreadableGenerations)
        return read.entries
    }

    /// Size and line count of the log as it stands.
    func status() async -> WriteAuditStatus {
        await flush()
        let status = await file.status()
        surfaceReadIssues(unreadableLines: status.unreadableLines, unreadableGenerations: status.unreadableGenerations)
        return status
    }

    /// Turns a read's unreadable-line and unreadable-generation counts into the one message the
    /// Safety pane shows inline. A whole generation that could not be opened is reported
    /// separately from a per-line decode failure, because "0 writes recorded" next to a nonzero
    /// on-disk size is exactly the silent under-report this exists to prevent (SAFE-1).
    private func surfaceReadIssues(unreadableLines: Int, unreadableGenerations: Int) {
        var messages: [String] = []
        if unreadableGenerations > 0 {
            messages.append(
                "\(unreadableGenerations) of the audit's on-disk file"
                    + (unreadableGenerations == 1 ? "" : "s")
                    + " could not be read at all — the counts above may be incomplete."
            )
        }
        if unreadableLines > 0 {
            messages.append(
                "\(unreadableLines) audit \(unreadableLines == 1 ? "line is" : "lines are") "
                    + "unreadable in \(fileURL.lastPathComponent)."
            )
        }
        guard !messages.isEmpty else { return }
        lastError = messages.joined(separator: " ")
    }

    /// Removes both generations. Used by test and self-test teardown; the app never calls it,
    /// because an audit a user can erase from inside the app is not an audit.
    func removeFiles() async {
        await flush()
        await file.removeAll()
        lastError = nil
        recordedThisSession = 0
    }
}

// MARK: - File actor

/// Failures ``WriteAuditFile`` cannot recover from by itself — surfaced through
/// ``WriteAuditLog/record(_:)``'s catch rather than swallowed.
enum WriteAuditFileError: LocalizedError, Equatable {
    /// The file exists but a `FileHandle` could not be opened on it for appending. Overwriting it
    /// would destroy the append-only history, so this is thrown instead (SAFE-1).
    case cannotOpenForAppend(String)
    /// A whole audit generation could not be read (permissions, an ACL, an unmounted or
    /// unreadable volume, …), as opposed to a single line failing to decode.
    case cannotReadGeneration(String)

    var errorDescription: String? {
        switch self {
        case .cannotOpenForAppend(let name):
            return "\(name) exists but could not be opened for appending."
        case .cannotReadGeneration(let name):
            return "\(name) could not be read."
        }
    }
}

/// The disk half of ``WriteAuditLog``, off the main actor so a slow volume cannot stutter the UI.
private actor WriteAuditFile {

    struct ReadResult: Sendable {
        var entries: [WriteAuditEntry]
        var unreadableLines: Int
        var unreadableGenerations: Int
    }

    private let url: URL
    private let rotatedURL: URL
    private let maxBytes: Int
    private let encoder = KalkiStorage.makeLineEncoder()
    private let decoder = KalkiStorage.makeDecoder()

    init(url: URL, rotatedURL: URL, maxBytes: Int) {
        self.url = url
        self.rotatedURL = rotatedURL
        self.maxBytes = maxBytes
    }

    func append(_ entry: WriteAuditEntry) throws {
        var data = try encoder.encode(entry)
        data.append(0x0A)

        try rotateIfNeeded(adding: data.count)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        // `FileHandle(forWritingAtPath:)` returns nil both when the file does not exist yet *and*
        // when it exists but cannot be opened for writing (permissions, an ACL, a network volume
        // that refuses the open, …). Only the first case may create the file: an atomic
        // `data.write(to:)` there would write-temp-and-rename over a file it could not open,
        // silently destroying every previously appended line and violating the append-only
        // guarantee this type documents. So the two cases have to be told apart explicitly rather
        // than folded into a single `else`.
        if let handle = FileHandle(forWritingAtPath: url.path) {
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } else if FileManager.default.fileExists(atPath: url.path) {
            throw WriteAuditFileError.cannotOpenForAppend(url.lastPathComponent)
        } else {
            try data.write(to: url, options: [.atomic])
            try? FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o600))],
                ofItemAtPath: url.path
            )
        }
    }

    /// Rolls the live file over to the single kept generation once the next line would push it
    /// past the cap. Two files of `maxBytes` is the ceiling the doc comment promises.
    private func rotateIfNeeded(adding bytes: Int) throws {
        let size = byteCount(of: url)
        guard size > 0, size + bytes > maxBytes else { return }
        if FileManager.default.fileExists(atPath: rotatedURL.path) {
            try FileManager.default.removeItem(at: rotatedURL)
        }
        try FileManager.default.moveItem(at: url, to: rotatedURL)
    }

    func read(limit: Int) -> ReadResult {
        var entries: [WriteAuditEntry] = []
        var unreadableLines = 0
        var unreadableGenerations = 0
        // Oldest generation first, so the concatenation is in write order before it is reversed.
        for file in [rotatedURL, url] {
            // A missing generation is normal — there may be no rotated file yet, or no file at
            // all before the first write. Only a generation that *exists* but cannot be read
            // (permissions, an ACL, an unreadable volume, …) is the failure this counts, kept
            // apart from a merely absent file so "empty" and "could not be read" are never
            // reported the same way (SAFE-1).
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            guard let data = try? Data(contentsOf: file) else {
                unreadableGenerations += 1
                continue
            }
            for line in data.split(separator: 0x0A) where !line.isEmpty {
                if let entry = try? decoder.decode(WriteAuditEntry.self, from: Data(line)) {
                    entries.append(entry)
                } else {
                    unreadableLines += 1
                }
            }
        }
        return ReadResult(
            entries: Array(entries.reversed().prefix(limit)),
            unreadableLines: unreadableLines,
            unreadableGenerations: unreadableGenerations
        )
    }

    func status() -> WriteAuditStatus {
        let live = byteCount(of: url)
        let read = read(limit: .max)
        return WriteAuditStatus(
            exists: FileManager.default.fileExists(atPath: url.path),
            entryCount: read.entries.count,
            byteCount: live,
            rotatedByteCount: byteCount(of: rotatedURL),
            maxBytes: maxBytes,
            unreadableLines: read.unreadableLines,
            unreadableGenerations: read.unreadableGenerations
        )
    }

    func removeAll() {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: rotatedURL)
    }

    private func byteCount(of file: URL) -> Int {
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        return (attributes?[.size] as? NSNumber)?.intValue ?? 0
    }
}
