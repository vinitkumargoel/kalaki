import Foundation
import MongoKitten

// MARK: - Fields (QRY-1, QRY-2)

/// The editable parts of a find, one per control in the query bar and its options panel.
///
/// The enum exists so validation, error rendering and accessibility labels are all driven from
/// one list — a new option is a case here plus a row in ``QueryOptionsPanel``.
enum QueryField: String, CaseIterable, Identifiable, Sendable {
    case filter
    case projection
    case sort
    case skip
    case limit
    case collation
    case maxTimeMS

    var id: String { rawValue }

    /// Label shown beside the control.
    var label: String {
        switch self {
        case .filter: return "Filter"
        case .projection: return "Projection"
        case .sort: return "Sort"
        case .skip: return "Skip"
        case .limit: return "Limit"
        case .collation: return "Collation"
        case .maxTimeMS: return "Max time (ms)"
        }
    }

    /// Grey example text inside an empty field.
    var placeholder: String {
        switch self {
        case .filter: return "{ }"
        case .projection: return "{ _id: 1, status: 1 }"
        case .sort: return "{ placedAt: -1 }"
        case .skip: return "0"
        case .limit: return "50"
        case .collation: return "{ locale: \"en\", strength: 2 }"
        case .maxTimeMS: return "30000"
        }
    }

    /// `true` for the three fields that take a relaxed-JSON document.
    var isDocumentField: Bool {
        switch self {
        case .filter, .projection, .sort, .collation: return true
        case .skip, .limit, .maxTimeMS: return false
        }
    }
}

// MARK: - Issue (QRY-3)

/// One field's parse/validation failure, with the caret offset the editor can jump to.
struct QueryFieldIssue: Equatable, Sendable {
    let message: String
    /// 0-based **character** offset into that field's text, when the parser reported one.
    let position: Int?

    /// `Expected ',' or '}' (at character 14)` — the burnt-orange line under the bar.
    var displayText: String {
        guard let position else { return message }
        return "\(message) (at character \(position + 1))"
    }

    /// Builds an issue from whatever the relaxed parser threw.
    init(_ error: Error) {
        let kalaki = MongoErrorClassifier.classify(error)
        if case .parse(let message, let position) = kalaki {
            self.message = message
            self.position = position
        } else {
            self.message = kalaki.localizedDescription
            self.position = nil
        }
    }

    init(message: String, position: Int? = nil) {
        self.message = message
        self.position = position
    }
}

// MARK: - Draft

/// The literal text of every query-bar control, before it becomes a ``QuerySpec``.
///
/// Text is the source of truth (not a parsed document) so a half-typed filter survives a
/// re-render, history entries round-trip exactly what the user wrote, and error positions refer
/// to real characters on screen.
struct QueryDraft: Equatable, Sendable {

    /// QRY-1: the bar is seeded with `{ }`, never an empty box.
    static let seededFilter = "{ }"

    var filterText: String
    var projectionText: String
    var sortText: String
    var skipText: String
    var limitText: String
    var collationText: String
    var maxTimeMSText: String

    /// The defaults this draft was created with, so "is this option non-default?" is answerable
    /// without reaching back into `SettingsStore` from a view body.
    let defaultLimit: Int
    let defaultMaxTimeMS: Int

    init(
        defaultLimit: Int = SettingsStore.Defaults.defaultQueryLimit,
        defaultMaxTimeMS: Int = SettingsStore.Defaults.defaultMaxTimeMS,
        defaultSort: DefaultSortSetting = .none
    ) {
        self.filterText = Self.seededFilter
        self.projectionText = ""
        self.sortText = defaultSort.sortText ?? ""
        self.skipText = "0"
        self.limitText = String(defaultLimit)
        self.collationText = ""
        self.maxTimeMSText = String(defaultMaxTimeMS)
        self.defaultLimit = defaultLimit
        self.defaultMaxTimeMS = defaultMaxTimeMS
    }

    // MARK: Field access

    func text(for field: QueryField) -> String {
        switch field {
        case .filter: return filterText
        case .projection: return projectionText
        case .sort: return sortText
        case .skip: return skipText
        case .limit: return limitText
        case .collation: return collationText
        case .maxTimeMS: return maxTimeMSText
        }
    }

    mutating func setText(_ text: String, for field: QueryField) {
        switch field {
        case .filter: filterText = text
        case .projection: projectionText = text
        case .sort: sortText = text
        case .skip: skipText = text
        case .limit: limitText = text
        case .collation: collationText = text
        case .maxTimeMS: maxTimeMSText = text
        }
    }

    // MARK: Parsing

    /// Parses one document-shaped field. Blank text means "not set", never an error.
    static func document(_ text: String) throws -> BSONDocument? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let document = try BSONBridge.parseRelaxed(text)
        return document.isEmpty ? nil : document
    }

    /// Parses a whole-number field within `range`. Blank means `nil` (use the default).
    static func integer(_ text: String, field: QueryField, range: ClosedRange<Int>) throws -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        // No position: the whole field is wrong, and "(at character 1)" would be noise.
        guard let value = Int(trimmed) else {
            throw QueryDraftError.issue(
                QueryFieldIssue(message: "\(field.label) must be a whole number.")
            )
        }
        guard range.contains(value) else {
            throw QueryDraftError.issue(
                QueryFieldIssue(
                    message: "\(field.label) must be between \(range.lowerBound) and \(range.upperBound)."
                )
            )
        }
        return value
    }

    /// Every field that currently fails validation (QRY-3). Empty means Run is allowed.
    var issues: [QueryField: QueryFieldIssue] {
        var found: [QueryField: QueryFieldIssue] = [:]
        for field in QueryField.allCases {
            if let issue = issue(for: field) { found[field] = issue }
        }
        return found
    }

    /// Validation for one field, or `nil` when it parses.
    func issue(for field: QueryField) -> QueryFieldIssue? {
        do {
            switch field {
            case .filter:
                let trimmed = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.isEmpty {
                    return QueryFieldIssue(message: "A filter is required — use { } to match every document.", position: 0)
                }
                _ = try BSONBridge.parseRelaxed(filterText)
            case .projection:
                _ = try Self.document(projectionText)
            case .sort:
                _ = try Self.document(sortText)
            case .collation:
                _ = try Self.document(collationText)
            case .skip:
                _ = try Self.integer(skipText, field: .skip, range: 0 ... 1_000_000_000)
            case .limit:
                _ = try Self.integer(limitText, field: .limit, range: 1 ... 10_000)
            case .maxTimeMS:
                _ = try Self.integer(maxTimeMSText, field: .maxTimeMS, range: 0 ... 3_600_000)
            }
            return nil
        } catch let error as QueryDraftError {
            return error.issue
        } catch {
            return QueryFieldIssue(error)
        }
    }

    /// QRY-3: Run is disabled while anything is unparseable.
    var isRunnable: Bool { issues.isEmpty }

    // MARK: Spec

    /// Builds the ``QuerySpec`` this draft describes, or throws the first field issue.
    func makeSpec(database: String, collection: String) throws -> QuerySpec {
        if let (field, issue) = firstIssue() {
            throw QueryDraftError.field(field, issue)
        }
        return QuerySpec(
            db: database,
            coll: collection,
            filter: try BSONBridge.parseRelaxed(filterText),
            projection: try Self.document(projectionText),
            sort: try Self.document(sortText),
            skip: try Self.integer(skipText, field: .skip, range: 0 ... 1_000_000_000) ?? 0,
            limit: try Self.integer(limitText, field: .limit, range: 1 ... 10_000) ?? defaultLimit,
            collation: try Self.document(collationText),
            maxTimeMS: try Self.integer(maxTimeMSText, field: .maxTimeMS, range: 0 ... 3_600_000).flatMap { $0 == 0 ? nil : $0 }
        )
    }

    /// The first failing field in `QueryField.allCases` order.
    func firstIssue() -> (QueryField, QueryFieldIssue)? {
        for field in QueryField.allCases {
            if let issue = issue(for: field) { return (field, issue) }
        }
        return nil
    }

    // MARK: History (QRY-6)

    /// The non-filter half of the draft, in the shape ``HistoryStore`` persists.
    var optionsSnapshot: QueryOptionsSnapshot {
        QueryOptionsSnapshot(
            projectionText: projectionText.isEmpty ? nil : projectionText,
            sortText: sortText.isEmpty ? nil : sortText,
            skip: Int(skipText.trimmingCharacters(in: .whitespaces)) ?? 0,
            limit: Int(limitText.trimmingCharacters(in: .whitespaces)) ?? defaultLimit,
            collationText: collationText.isEmpty ? nil : collationText,
            maxTimeMS: Int(maxTimeMSText.trimmingCharacters(in: .whitespaces))
        )
    }

    /// Restores a draft from a history entry or a saved query, keeping this draft's defaults.
    mutating func apply(filterText: String, options: QueryOptionsSnapshot) {
        self.filterText = filterText
        projectionText = options.projectionText ?? ""
        sortText = options.sortText ?? ""
        skipText = String(options.skip)
        limitText = String(options.limit)
        collationText = options.collationText ?? ""
        maxTimeMSText = options.maxTimeMS.map(String.init) ?? ""
    }

    // MARK: Summary (QRY-2)

    /// `sort placedAt ↓ · limit 50` — only the options that differ from the defaults, so an
    /// untouched bar stays clean.
    var optionsSummary: String? {
        var parts: [String] = []
        if let sort = try? Self.document(sortText) {
            parts.append("sort " + QueryDraft.describeSort(sort))
        }
        if let projection = try? Self.document(projectionText) {
            parts.append("project " + projection.keys.prefix(3).joined(separator: ", ")
                + (projection.count > 3 ? ", …" : ""))
        }
        if let skip = try? Self.integer(skipText, field: .skip, range: 0 ... 1_000_000_000), skip > 0 {
            parts.append("skip \(skip)")
        }
        if let limit = try? Self.integer(limitText, field: .limit, range: 1 ... 10_000), limit != defaultLimit {
            parts.append("limit \(limit)")
        }
        if (try? Self.document(collationText)) != nil {
            parts.append("collation")
        }
        if let maxTime = try? Self.integer(maxTimeMSText, field: .maxTimeMS, range: 0 ... 3_600_000),
           maxTime != defaultMaxTimeMS {
            parts.append("maxTimeMS \(maxTime)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// `placedAt ↓ · total ↑` for a sort document.
    static func describeSort(_ document: BSONDocument) -> String {
        document.pairs.map { pair in
            switch pair.value {
            case let number as Int: return pair.key + (number < 0 ? " ↓" : " ↑")
            case let number as Int32: return pair.key + (number < 0 ? " ↓" : " ↑")
            case let number as Double: return pair.key + (number < 0 ? " ↓" : " ↑")
            case let text as String: return "\(pair.key) (\(text))"
            default: return pair.key
            }
        }.joined(separator: " · ")
    }

    /// The direction currently applied to `field`: `1`, `-1`, or `nil` when it is not sorted.
    /// Drives the ▲/▼ marker in the table header (VIEW-2).
    func sortDirection(for field: String) -> Int? {
        guard let sort = try? Self.document(sortText), let value = sort[field] else { return nil }
        switch value {
        case let number as Int: return number < 0 ? -1 : 1
        case let number as Int32: return number < 0 ? -1 : 1
        case let number as Double: return number < 0 ? -1 : 1
        default: return nil
        }
    }

    /// Replaces the sort with a single field, or clears it when `direction` is `nil`
    /// (VIEW-2 header click cycles ▲ → ▼ → none).
    mutating func setSort(field: String, direction: Int?) {
        guard let direction else {
            sortText = ""
            return
        }
        sortText = "{ \(QueryDraft.sortKeyLiteral(field)): \(direction) }"
    }

    /// Quotes a field name for a sort literal when it is not a bare identifier.
    static func sortKeyLiteral(_ field: String) -> String {
        let isBare = !field.isEmpty
            && field.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
            && !(field.first?.isNumber ?? true)
        return isBare ? field : "\"\(field)\""
    }
}

// MARK: - Errors

/// Thrown by ``QueryDraft`` validation so the caller learns which control is at fault.
enum QueryDraftError: Error, LocalizedError {
    case field(QueryField, QueryFieldIssue)
    case issue(QueryFieldIssue)

    var issue: QueryFieldIssue {
        switch self {
        case .field(_, let issue), .issue(let issue): return issue
        }
    }

    var field: QueryField? {
        switch self {
        case .field(let field, _): return field
        case .issue: return nil
        }
    }

    var errorDescription: String? {
        switch self {
        case .field(let field, let issue): return "\(field.label): \(issue.displayText)"
        case .issue(let issue): return issue.displayText
        }
    }
}
