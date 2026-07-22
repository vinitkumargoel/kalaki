import Combine
import Foundation
import MongoKitten

/// State and validation for the Create Index sheet (IDX-2).
///
/// The sheet never guesses: field-name suggestions and the "is this field a date?" answer that
/// gates the TTL option both come from a live `$sample` of the collection, and the server's own
/// error text is shown verbatim when `createIndexes` is rejected.
@MainActor
final class CreateIndexModel: ObservableObject {

    // MARK: - Shape

    /// Ordinary ascending/descending keys, or one of MongoDB's special index types.
    enum Mode: String, CaseIterable, Identifiable {
        case fields
        case special

        var id: String { rawValue }

        var title: String {
            switch self {
            case .fields: return "Fields"
            case .special: return "Special type"
            }
        }
    }

    enum SpecialType: String, CaseIterable, Identifiable {
        case text
        case geo2dsphere
        case hashed
        case wildcard

        var id: String { rawValue }

        var title: String {
            switch self {
            case .text: return "text"
            case .geo2dsphere: return "2dsphere"
            case .hashed: return "hashed"
            case .wildcard: return "wildcard"
            }
        }

        /// The value MongoDB expects in the key document (wildcard uses a normal `1`).
        var keyValue: Primitive {
            switch self {
            case .text: return "text"
            case .geo2dsphere: return "2dsphere"
            case .hashed: return "hashed"
            case .wildcard: return 1
            }
        }

        var help: String {
            switch self {
            case .text: return "Indexes the words in a string field for $text search."
            case .geo2dsphere: return "Indexes GeoJSON geometry for $near / $geoWithin queries."
            case .hashed: return "Hashes the field's value — equality queries only."
            case .wildcard: return "Indexes every field matched by the pattern, e.g. $** or attributes.$**."
            }
        }

        var fieldPrompt: String {
            switch self {
            case .text: return "description"
            case .geo2dsphere: return "location"
            case .hashed: return "customerId"
            case .wildcard: return "$**"
            }
        }
    }

    /// One reorderable key row (name + direction).
    struct FieldRow: Identifiable, Equatable {
        let id: UUID
        var name: String
        var descending: Bool

        init(id: UUID = UUID(), name: String = "", descending: Bool = false) {
            self.id = id
            self.name = name
            self.descending = descending
        }
    }

    // MARK: - Inputs

    @Published var mode: Mode = .fields
    @Published var rows: [FieldRow] = [FieldRow()]
    @Published var specialType: SpecialType = .text
    @Published var specialField = ""

    @Published var unique = false
    @Published var sparse = false
    @Published var hidden = false

    @Published var ttlEnabled = false
    @Published var ttlSecondsText = "3600"

    @Published var partialEnabled = false
    @Published var partialText = "{ \"status\": \"active\" }"

    @Published var caseInsensitive = false
    @Published var showsFullCollation = false
    @Published var collationLocale = "en"
    @Published var collationStrength = 2

    /// Empty means "use the auto-generated name".
    @Published var nameOverride = ""

    // MARK: - Live context

    /// Field paths seen in the sampled documents, for name autocomplete.
    @Published private(set) var suggestions: [String] = []
    /// Paths whose sampled values were dates — the only ones a TTL index is valid on.
    @Published private(set) var dateFields: Set<String> = []
    /// Names already taken on this collection, so a clash is caught before the round trip.
    @Published var existingNames: [String] = []
    @Published private(set) var isSamplingFields = false

    /// Verbatim server rejection (IDX-2: "errors surfaced verbatim").
    @Published private(set) var serverError: String?
    @Published private(set) var isSubmitting = false

    private let session: MongoSession
    private let database: String
    private let collection: String
    private var sampleTask: Task<Void, Never>?

    init(session: MongoSession, database: String, collection: String, existingNames: [String] = []) {
        self.session = session
        self.database = database
        self.collection = collection
        self.existingNames = existingNames
    }

    /// Cancels the sampling task — the sheet calls this when it goes away.
    func cancelSampling() {
        sampleTask?.cancel()
        sampleTask = nil
        isSamplingFields = false
    }

    // MARK: - Field suggestions

    /// Samples the collection so the name field can autocomplete real paths.
    ///
    /// A failure here is not user-facing: the sheet still works, it just stops suggesting. The
    /// count is deliberately small so opening the sheet never stalls on a big collection.
    func loadFieldSuggestions(sampleSize: Int = 40) {
        sampleTask?.cancel()
        isSamplingFields = true
        sampleTask = Task { [weak self] in
            guard let self else { return }
            let documents = (try? await session.sampleDocuments(db: database, coll: collection, n: sampleSize)) ?? []
            guard !Task.isCancelled else { return }
            var paths: [String] = []
            var seen: Set<String> = []
            var dates: Set<String> = []
            for document in documents {
                Self.collectPaths(document, prefix: "", into: &paths, seen: &seen, dates: &dates)
            }
            suggestions = paths.sorted()
            dateFields = dates
            isSamplingFields = false
        }
    }

    /// Walks a document two levels deep — deeper paths are rarely indexed and blow up the list.
    static func collectPaths(
        _ document: BSONDocument,
        prefix: String,
        into paths: inout [String],
        seen: inout Set<String>,
        dates: inout Set<String>,
        depth: Int = 0
    ) {
        for pair in document.pairs {
            let path = prefix.isEmpty ? pair.key : prefix + "." + pair.key
            if seen.insert(path).inserted { paths.append(path) }
            if pair.value is Date { dates.insert(path) }
            if let nested = pair.value as? Document, !nested.isArray, depth < 2 {
                collectPaths(nested, prefix: path, into: &paths, seen: &seen, dates: &dates, depth: depth + 1)
            }
        }
    }

    /// Suggestions that match what has been typed so far, minus the ones already used.
    func suggestions(for row: FieldRow) -> [String] {
        let typed = row.name.trimmingCharacters(in: .whitespaces).lowercased()
        let used = Set(rows.filter { $0.id != row.id }.map(\.name))
        return suggestions
            .filter { !used.contains($0) }
            .filter { typed.isEmpty || ($0.lowercased().contains(typed) && $0.lowercased() != typed) }
            .prefix(6)
            .map { $0 }
    }

    // MARK: - Row editing

    func addRow() { rows.append(FieldRow()) }

    func removeRow(_ row: FieldRow) {
        guard rows.count > 1 else { return }
        rows.removeAll { $0.id == row.id }
    }

    func move(_ row: FieldRow, by offset: Int) {
        guard let index = rows.firstIndex(where: { $0.id == row.id }) else { return }
        let target = index + offset
        guard rows.indices.contains(target) else { return }
        rows.swapAt(index, target)
    }

    func canMove(_ row: FieldRow, by offset: Int) -> Bool {
        guard let index = rows.firstIndex(where: { $0.id == row.id }) else { return false }
        return rows.indices.contains(index + offset)
    }

    // MARK: - Derived key document

    /// The `key` document exactly as it will be sent, or `nil` when the form is incomplete.
    var keys: BSONDocument? {
        switch mode {
        case .fields:
            var document: BSONDocument = [:]
            for row in rows {
                let name = row.name.trimmingCharacters(in: .whitespaces)
                guard !name.isEmpty else { return nil }
                document[name] = row.descending ? -1 : 1
            }
            return document.isEmpty ? nil : document
        case .special:
            let name = specialField.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return nil }
            var document: BSONDocument = [:]
            document[name] = specialType.keyValue
            return document
        }
    }

    /// MongoDB's own default name for the current key document.
    var autoName: String {
        guard let keys else { return "" }
        return MongoSession.defaultIndexName(for: keys)
    }

    var effectiveName: String {
        let trimmed = nameOverride.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? autoName : trimmed
    }

    // MARK: - TTL gating

    /// Why the TTL option is unavailable, or `nil` when it can be used.
    var ttlBlockedReason: String? {
        guard mode == .fields else {
            return "A TTL index is a single-field index on a date; special index types cannot expire documents."
        }
        guard rows.count == 1 else {
            return "A TTL index must be on exactly one field — remove the other key rows to enable it."
        }
        let name = rows[0].name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return "Name the field first." }
        if !dateFields.isEmpty, !dateFields.contains(name), suggestions.contains(name) {
            return "\(name) does not hold a date in the sampled documents, so the server would never expire anything."
        }
        return nil
    }

    var ttlAvailable: Bool { ttlBlockedReason == nil }

    // MARK: - Validation

    /// The first thing wrong with the form, in the order the user would read it.
    var validationError: String? {
        switch mode {
        case .fields:
            let names = rows.map { $0.name.trimmingCharacters(in: .whitespaces) }
            if names.contains(where: \.isEmpty) { return "Every key row needs a field name." }
            if Set(names).count != names.count { return "The same field cannot appear twice in one index." }
        case .special:
            let name = specialField.trimmingCharacters(in: .whitespaces)
            if name.isEmpty { return "Name the field the \(specialType.title) index applies to." }
            if specialType == .wildcard, !IndexKind.isWildcardPath(name) {
                return "A wildcard pattern must end in $** — for example $** or attributes.$**."
            }
        }
        if ttlEnabled {
            if let reason = ttlBlockedReason { return reason }
            guard let seconds = Int(ttlSecondsText.trimmingCharacters(in: .whitespaces)), seconds > 0 else {
                return "TTL must be a whole number of seconds greater than zero."
            }
        }
        if partialEnabled {
            if sparse {
                return "MongoDB does not allow partialFilterExpression together with sparse — "
                    + "a partial filter already decides which documents are indexed."
            }
            do {
                let filter = try BSONBridge.parseRelaxed(partialText)
                if filter.isEmpty { return "A partial filter expression cannot be empty." }
            } catch let error as KalakiError {
                return error.localizedDescription
            } catch {
                return error.localizedDescription
            }
        }
        if showsFullCollation {
            if collationLocale.trimmingCharacters(in: .whitespaces).isEmpty {
                return "A collation needs a locale, for example en or de@collation=phonebook."
            }
            if !(1...5).contains(collationStrength) {
                return "Collation strength runs from 1 to 5."
            }
        }
        let name = effectiveName
        if name.isEmpty { return "Fill in the key fields so the index can be named." }
        if name.utf8.count > 127 { return "Index names are limited to 127 bytes." }
        if existingNames.contains(name) { return "\(collection) already has an index named \(name)." }
        return nil
    }

    var canSubmit: Bool { validationError == nil && !isSubmitting }

    // MARK: - Options

    /// The option set as it will be sent, or `nil` when the form does not validate.
    func makeOptions() -> CreateIndexOptions? {
        guard validationError == nil else { return nil }
        var options = CreateIndexOptions()
        options.name = effectiveName
        options.unique = unique
        options.sparse = sparse
        options.hidden = hidden
        if ttlEnabled, let seconds = Int(ttlSecondsText.trimmingCharacters(in: .whitespaces)) {
            options.expireAfterSeconds = seconds
        }
        if partialEnabled, let filter = try? BSONBridge.parseRelaxed(partialText) {
            options.partialFilterExpression = filter
        }
        if let collation = makeCollation() {
            options.collation = collation
        }
        return options
    }

    /// Case-insensitive shortcut and the full disclosure resolve to the same collation document.
    func makeCollation() -> BSONDocument? {
        if showsFullCollation {
            return [
                "locale": collationLocale.trimmingCharacters(in: .whitespaces),
                "strength": collationStrength,
            ]
        }
        if caseInsensitive {
            return ["locale": "en", "strength": 2]
        }
        return nil
    }

    // MARK: - Submit

    /// Sends the create through `submit`, keeping the sheet open with the server's verbatim words
    /// when the server says no (duplicate key on a unique index is the common case).
    /// Returns `true` when the index was created.
    @discardableResult
    func submit(_ create: (BSONDocument, CreateIndexOptions) async throws -> Void) async -> Bool {
        guard let keys, let options = makeOptions() else {
            serverError = validationError
            return false
        }
        serverError = nil
        isSubmitting = true
        defer { isSubmitting = false }
        do {
            try await create(keys, options)
            return true
        } catch let error as KalakiError {
            if error == .cancelled { return false }
            serverError = Self.verbatim(error)
            return false
        } catch {
            serverError = error.localizedDescription
            return false
        }
    }

    /// The server's own message, with its error code, and nothing paraphrased.
    static func verbatim(_ error: KalakiError) -> String {
        switch error {
        case .server(let code, let message):
            return code.map { "Server error \($0): \(message)" } ?? message
        default:
            return error.localizedDescription
        }
    }

    func clearServerError() { serverError = nil }

    /// Snapshot seam: renders the rejected state without a server. `ImageRenderer` is
    /// synchronous, so the snapshot cannot await a real rejection; the live path is covered by
    /// `--selftest indexes` (`unique-index-on-duplicate-data-shows-the-server-error`).
    func installFixtureError(_ message: String) { serverError = message }
}
