import Combine
import Foundation

/// `database.collection`, the key query history and saved queries are filed under.
struct CollectionNamespace: Codable, Hashable, Sendable, CustomStringConvertible {
    var database: String
    var collection: String

    init(database: String, collection: String) {
        self.database = database
        self.collection = collection
    }

    var description: String { "\(database).\(collection)" }
}

/// The non-filter parts of a query, stored so a history entry can be re-run exactly (QRY-6).
/// All fields are the literal text of the corresponding query-bar field.
struct QueryOptionsSnapshot: Codable, Hashable, Sendable {
    var projectionText: String?
    var sortText: String?
    var skip: Int
    var limit: Int
    var collationText: String?
    var maxTimeMS: Int?

    init(
        projectionText: String? = nil,
        sortText: String? = nil,
        skip: Int = 0,
        limit: Int = SettingsStore.Defaults.defaultQueryLimit,
        collationText: String? = nil,
        maxTimeMS: Int? = nil
    ) {
        self.projectionText = projectionText
        self.sortText = sortText
        self.skip = skip
        self.limit = limit
        self.collationText = collationText
        self.maxTimeMS = maxTimeMS
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        projectionText = try container.decodeIfPresent(String.self, forKey: .projectionText)
        sortText = try container.decodeIfPresent(String.self, forKey: .sortText)
        skip = try container.decodeIfPresent(Int.self, forKey: .skip) ?? 0
        limit = try container.decodeIfPresent(Int.self, forKey: .limit)
            ?? SettingsStore.Defaults.defaultQueryLimit
        collationText = try container.decodeIfPresent(String.self, forKey: .collationText)
        maxTimeMS = try container.decodeIfPresent(Int.self, forKey: .maxTimeMS)
    }

    /// `sort placedAt ↓ · limit 50` style summary shown next to the filter (QRY-2).
    var summary: String {
        var parts: [String] = []
        if let sortText, !sortText.isEmpty { parts.append("sort \(sortText)") }
        if let projectionText, !projectionText.isEmpty { parts.append("project \(projectionText)") }
        if skip > 0 { parts.append("skip \(skip)") }
        parts.append("limit \(limit)")
        if let collationText, !collationText.isEmpty { parts.append("collation \(collationText)") }
        if let maxTimeMS { parts.append("maxTimeMS \(maxTimeMS)") }
        return parts.joined(separator: " · ")
    }
}

/// One executed query (QRY-6). Recorded automatically after every run.
struct QueryHistoryEntry: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var namespace: CollectionNamespace
    var filterText: String
    var options: QueryOptionsSnapshot
    var executedAt: Date
    var durationMS: Double
    var resultCount: Int
    /// Profile the query ran against, when known — lets the browser show provenance.
    var profileID: UUID?

    init(
        id: UUID = UUID(),
        namespace: CollectionNamespace,
        filterText: String,
        options: QueryOptionsSnapshot = QueryOptionsSnapshot(),
        executedAt: Date = Date(),
        durationMS: Double,
        resultCount: Int,
        profileID: UUID? = nil
    ) {
        self.id = id
        self.namespace = namespace
        self.filterText = filterText
        self.options = options
        self.executedAt = executedAt
        self.durationMS = durationMS
        self.resultCount = resultCount
        self.profileID = profileID
    }

    /// Two runs of the same query against the same collection collapse into one history row.
    var dedupeKey: String { "\(namespace)|\(filterText)|\(options.summary)" }
}

/// A named query the user pinned (QRY-6). `namespace == nil` means the query is global.
struct SavedQuery: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var namespace: CollectionNamespace?
    var filterText: String
    var options: QueryOptionsSnapshot
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        namespace: CollectionNamespace?,
        filterText: String,
        options: QueryOptionsSnapshot = QueryOptionsSnapshot(),
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.namespace = namespace
        self.filterText = filterText
        self.options = options
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Query history and saved queries (QRY-6), persisted to
/// `~/Library/Application Support/Kalaki/history.json` and capped by the SET-3 retention.
@MainActor
final class HistoryStore: ObservableObject {

    static let shared = HistoryStore()

    /// Newest first.
    @Published private(set) var entries: [QueryHistoryEntry] = []
    @Published private(set) var savedQueries: [SavedQuery] = []
    /// Last persistence failure, surfaced as a STATE-3 toast.
    @Published private(set) var lastError: String?

    let fileURL: URL

    /// Where the cap comes from. Injected so tests do not depend on the shared settings.
    private let retentionLimit: @MainActor () -> Int?

    static var fileVersion: Int { StoreFile.currentVersion }

    struct StoreFile: Codable {

        static let currentVersion = 1

        var version: Int
        var entries: [QueryHistoryEntry]
        var savedQueries: [SavedQuery]

        init(
            version: Int = StoreFile.currentVersion,
            entries: [QueryHistoryEntry],
            savedQueries: [SavedQuery]
        ) {
            self.version = version
            self.entries = entries
            self.savedQueries = savedQueries
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decodeIfPresent(Int.self, forKey: .version) ?? StoreFile.currentVersion
            entries = try container.decodeIfPresent([QueryHistoryEntry].self, forKey: .entries) ?? []
            savedQueries = try container.decodeIfPresent([SavedQuery].self, forKey: .savedQueries) ?? []
        }
    }

    init(
        directory: URL = KalakiStorage.defaultDirectory,
        fileName: String = KalakiStorage.historyFileName,
        retentionLimit: (@MainActor () -> Int?)? = nil
    ) {
        self.fileURL = directory.appendingPathComponent(fileName)
        self.retentionLimit = retentionLimit ?? { SettingsStore.shared.historyRetention.limit }
        reload()
    }

    // MARK: - Persistence

    func reload() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            entries = []
            savedQueries = []
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let file = try KalakiStorage.makeDecoder().decode(StoreFile.self, from: data)
            entries = file.entries
            savedQueries = file.savedQueries
            lastError = nil
        } catch {
            entries = []
            savedQueries = []
            if let backup = try? KalakiStorage.quarantineCorruptFile(at: fileURL) {
                lastError = "Query history could not be read and was moved to "
                    + "\(backup.lastPathComponent)."
            } else {
                lastError = "Query history could not be read: \(error.localizedDescription)"
            }
        }
    }

    func save() {
        let file = StoreFile(entries: entries, savedQueries: savedQueries)
        do {
            let data = try KalakiStorage.makeEncoder().encode(file)
            try KalakiStorage.writeAtomically(data, to: fileURL)
            lastError = nil
        } catch {
            lastError = "Query history could not be saved: \(error.localizedDescription)"
        }
    }

    // MARK: - History

    /// Records an executed query, collapsing an identical earlier run and trimming to the
    /// SET-3 retention.
    func record(_ entry: QueryHistoryEntry) {
        entries.removeAll { $0.dedupeKey == entry.dedupeKey }
        entries.insert(entry, at: 0)
        trim()
        save()
    }

    /// History for one collection, newest first.
    func entries(for namespace: CollectionNamespace) -> [QueryHistoryEntry] {
        entries.filter { $0.namespace == namespace }
    }

    func clearHistory(for namespace: CollectionNamespace) {
        entries.removeAll { $0.namespace == namespace }
        save()
    }

    func clearAllHistory() {
        entries.removeAll()
        save()
    }

    /// Applies the current retention setting — also called when the setting changes.
    func trim() {
        guard let limit = retentionLimit(), entries.count > limit else { return }
        entries = Array(entries.prefix(limit))
    }

    /// Re-applies retention and persists; the Settings window calls this after a change.
    func applyRetention() {
        let before = entries.count
        trim()
        if entries.count != before { save() }
    }

    // MARK: - Saved queries

    func savedQueries(for namespace: CollectionNamespace) -> [SavedQuery] {
        savedQueries.filter { $0.namespace == namespace || $0.namespace == nil }
    }

    func upsertSavedQuery(_ query: SavedQuery) {
        if let index = savedQueries.firstIndex(where: { $0.id == query.id }) {
            var updated = query
            updated.updatedAt = Date()
            savedQueries[index] = updated
        } else {
            savedQueries.append(query)
        }
        save()
    }

    func removeSavedQuery(id: UUID) {
        savedQueries.removeAll { $0.id == id }
        save()
    }

    /// "Pin to saved" from the history browser (QRY-6).
    @discardableResult
    func pin(_ entry: QueryHistoryEntry, name: String) -> SavedQuery {
        let query = SavedQuery(
            name: name,
            namespace: entry.namespace,
            filterText: entry.filterText,
            options: entry.options
        )
        upsertSavedQuery(query)
        return query
    }
}
