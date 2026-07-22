import Foundation
import MongoKitten

// MARK: - Level / action (VALID-1)

/// `validationLevel`: which writes the validator is applied to.
enum ValidationLevel: String, CaseIterable, Identifiable, Hashable, Sendable {
    case off
    case moderate
    case strict

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: return "Off"
        case .moderate: return "Moderate"
        case .strict: return "Strict"
        }
    }

    /// Tooltip. These are MongoDB's own semantics, spelled out because "moderate" is the one
    /// people misremember.
    var help: String {
        switch self {
        case .off:
            return "The validator is stored but never applied — no write is checked."
        case .moderate:
            return "Inserts and updates to documents that already satisfy the validator are checked; "
                + "updates to documents that already violate it are allowed through."
        case .strict:
            return "Every insert and every update is checked against the validator."
        }
    }

    static func parse(_ raw: String?) -> ValidationLevel {
        ValidationLevel(rawValue: raw?.lowercased() ?? "") ?? .strict
    }
}

/// `validationAction`: what happens to a write that fails the validator.
enum ValidationAction: String, CaseIterable, Identifiable, Hashable, Sendable {
    case warn
    case error

    var id: String { rawValue }

    var title: String {
        switch self {
        case .warn: return "Warn"
        case .error: return "Error"
        }
    }

    var help: String {
        switch self {
        case .warn:
            return "The write succeeds and the server writes a warning to its log."
        case .error:
            return "The write is rejected with DocumentValidationFailure."
        }
    }

    static func parse(_ raw: String?) -> ValidationAction {
        ValidationAction(rawValue: raw?.lowercased() ?? "") ?? .error
    }
}

// MARK: - Draft

/// The editable state of the Validation tab: the validator text plus its level and action.
///
/// Kept as a value so the dirty comparison (STATE-9) is a single `==` against the baseline the
/// server handed back, rather than three separate flags that can drift.
struct ValidationDraft: Equatable, Sendable {
    var text: String
    var level: ValidationLevel
    var action: ValidationAction

    /// The draft that represents "this collection has no validator".
    static let none = ValidationDraft(text: "", level: .strict, action: .error)

    /// Reads a live ``ValidationSpec`` into a draft.
    init(spec: ValidationSpec) {
        if let validator = spec.validator, !validator.isEmpty {
            text = ValidationText.pretty(validator)
        } else {
            text = ""
        }
        level = .parse(spec.level)
        action = .parse(spec.action)
    }

    init(text: String, level: ValidationLevel, action: ValidationAction) {
        self.text = text
        self.level = level
        self.action = action
    }

    /// `true` when applying this draft would *remove* the validator: blank text, or text that
    /// parses to `{}`. Both are what `collMod` needs an empty `validator` document for.
    var isEmptyValidator: Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        return (try? BSONBridge.parseRelaxed(trimmed))?.isEmpty ?? false
    }

    /// Parse result of ``text`` — `{ }` and empty text both mean "no validator".
    var parsed: BSONParseStatus {
        if isEmptyValidator {
            return .valid([:], message: "No validator — every document is accepted.")
        }
        do {
            let document = try BSONBridge.parseRelaxed(text)
            return .valid(document, message: ValidationText.summary(of: document))
        } catch let error as KalakiError {
            if case .parse(let message, let position) = error {
                return .invalid(message, position: position)
            }
            return .invalid(error.localizedDescription, position: nil)
        } catch {
            return .invalid(error.localizedDescription, position: nil)
        }
    }

    /// The document `collMod` would be given, or `nil` while the text does not parse.
    var validatorDocument: BSONDocument? { parsed.document }

    /// The spec this draft would apply.
    var spec: ValidationSpec? {
        guard let validator = validatorDocument else { return nil }
        return ValidationSpec(level: level.rawValue, action: action.rawValue, validator: validator)
    }
}

// MARK: - Text

/// Rendering and describing validator documents.
enum ValidationText {

    /// Pretty mongosh-literal text — what the editor shows and what ``BSONBridge/parseRelaxed``
    /// reads back, so a load → save round trip is lossless.
    static func pretty(_ document: BSONDocument) -> String {
        BSONBridge.extendedJSON(document, flavor: .shell, pretty: true)
    }

    /// One-line description used as the parse-status message: `$jsonSchema · 3 required fields`.
    static func summary(of validator: BSONDocument) -> String {
        guard let schema = validator["$jsonSchema"] as? Document else {
            let operators = validator.keys.filter { $0.hasPrefix("$") }
            if operators.isEmpty {
                return "Query-operator validator on \(validator.keys.count) field(s)."
            }
            return "Query-operator validator (\(operators.joined(separator: ", "))). "
                + "Valid, but $jsonSchema is the documented form."
        }
        var parts = ["$jsonSchema"]
        if let required = schema["required"] as? Document, required.isArray {
            parts.append("\(required.values.count) required field(s)")
        }
        if let properties = schema["properties"] as? Document {
            parts.append("\(properties.keys.count) described field(s)")
        }
        return parts.joined(separator: " · ")
    }

    /// Field names named in a `$jsonSchema` validator's `required` array.
    static func requiredFields(in validator: BSONDocument) -> [String] {
        guard let schema = validator["$jsonSchema"] as? Document,
              let required = schema["required"] as? Document else { return [] }
        return required.values.compactMap { $0 as? String }
    }
}

// MARK: - Filters (VALID-2)

/// The two filters the "Show matching" / "Show failing" buttons run.
enum ValidationFilters {

    /// Documents the validator accepts — the validator *is* a query predicate.
    static func matching(_ validator: BSONDocument) -> BSONDocument { validator }

    /// Documents the validator rejects: `{ $nor: [ <validator> ] }`.
    ///
    /// `$nor` rather than `$not` because `$not` cannot be applied to a top-level expression, and
    /// this is the same complement the server computes when it decides to reject a write.
    static func failing(_ validator: BSONDocument) -> BSONDocument {
        ["$nor": Document.array([validator])]
    }
}

// MARK: - Starter template (VALID-1 "no validator yet")

/// Builds the starter `$jsonSchema` the empty state seeds.
///
/// The template is derived from a live `$sample` of the collection — the fields it requires are
/// fields the collection actually has, with the BSON types they actually hold. Nothing here is
/// invented: a collection with no documents yields the bare object schema with no properties,
/// and the empty state says so.
enum ValidationTemplate {

    /// Fields present in at least this share of the sample become `required`.
    static let requiredPresenceThreshold = 0.9

    /// Never describe more than this many fields — a starter schema has to stay readable.
    static let maximumFields = 12

    /// `$jsonSchema` describing `documents`.
    static func schema(from documents: [BSONDocument]) -> BSONDocument {
        var order: [String] = []
        var counts: [String: Int] = [:]
        var types: [String: [String: Int]] = [:]

        for document in documents {
            for pair in document.pairs where pair.key != "_id" {
                if counts[pair.key] == nil { order.append(pair.key) }
                counts[pair.key, default: 0] += 1
                let alias = jsonSchemaType(pair.value)
                types[pair.key, default: [:]][alias, default: 0] += 1
            }
        }

        let fields = order.prefix(maximumFields)
        var properties: BSONDocument = [:]
        var required: [Primitive] = []

        for field in fields {
            let dominant = types[field]?.max { $0.value < $1.value }?.key
            var description: BSONDocument = [:]
            if let dominant, types[field]?.count == 1 {
                description["bsonType"] = dominant
            } else if dominant != nil {
                // Mixed types in the sample: describing one of them would be a lie, so the
                // property is listed without a type constraint and the description says why.
                description["description"] = "mixed types in the sample — add a bsonType to constrain it"
            }
            properties[field] = description
            let presence = Double(counts[field] ?? 0) / Double(max(1, documents.count))
            if presence >= requiredPresenceThreshold { required.append(field) }
        }

        var schema: BSONDocument = ["bsonType": "object"]
        if !required.isEmpty { schema["required"] = Document.array(required) }
        if !properties.isEmpty { schema["properties"] = properties }
        return ["$jsonSchema": schema]
    }

    /// The `$jsonSchema` `bsonType` alias for a value (MongoDB's own spelling, not Kalaki's
    /// short type hints).
    static func jsonSchemaType(_ value: Primitive) -> String {
        switch value {
        case is ObjectId: return "objectId"
        case is String: return "string"
        case let document as Document: return document.isArray ? "array" : "object"
        case is Date: return "date"
        case is Bool: return "bool"
        case is Int32: return "int"
        case is Int: return "long"
        case is Double: return "double"
        case is Decimal128: return "decimal"
        case is Null: return "null"
        case is RegularExpression: return "regex"
        case is Timestamp: return "timestamp"
        case is Binary: return "binData"
        default: return "object"
        }
    }

    /// The schema used when the collection is empty: a real, applyable validator that only says
    /// "documents are objects", which is the honest starting point.
    static let bareSchema: BSONDocument = ["$jsonSchema": ["bsonType": "object"] as BSONDocument]
}

// MARK: - Unsaved drafts (STATE-9)

/// Keeps an unsaved validator draft alive across a tab close.
///
/// The workspace closes a tab before its content can veto (there is no close-guard seam yet), so
/// "Cancel" in the STATE-9 dialog is honoured by *re-opening* the tab — which only works because
/// the draft was parked here first. Saving or discarding clears the entry, so nothing lingers.
@MainActor
final class ValidationDraftStore {

    static let shared = ValidationDraftStore()

    private var drafts: [String: ValidationDraft] = [:]

    init() {}

    static func key(connectionID: UUID, database: String, collection: String) -> String {
        connectionID.uuidString + "\u{1}" + database + "." + collection
    }

    func park(_ draft: ValidationDraft, key: String) { drafts[key] = draft }

    func peek(key: String) -> ValidationDraft? { drafts[key] }

    @discardableResult
    func take(key: String) -> ValidationDraft? { drafts.removeValue(forKey: key) }

    func clear(key: String) { drafts.removeValue(forKey: key) }

    /// Test isolation.
    func reset() { drafts.removeAll() }
}

// MARK: - Documents hand-off (VALID-2)

/// The seam VALID-2 uses to seed a validator filter into the Documents tab, with the info banner
/// that explains what is on screen.
///
/// Shaped like ``SchemaQueryHandoff``: a Documents module installs ``seedDocumentsFilter`` and the
/// request runs there; until one does, every request is still real — it is queued here, the
/// filter goes to the clipboard, and the Documents tab still opens on the namespace, so the
/// button never lies about what it did.
@MainActor
enum ValidationQueryHandoff {

    /// One seeded validator filter.
    struct Request: Identifiable, Hashable, Sendable {

        enum Kind: String, Hashable, Sendable {
            case matching
            case failing

            /// The info banner VALID-2 asks the Documents tab to show.
            var bannerText: String {
                switch self {
                case .matching: return "Showing documents that satisfy the validation rules"
                case .failing: return "Showing documents failing validation"
                }
            }

            var buttonTitle: String {
                switch self {
                case .matching: return "Show matching"
                case .failing: return "Show failing"
                }
            }
        }

        let id: UUID
        let connectionID: UUID
        let database: String
        let collection: String
        let kind: Kind
        let filter: BSONDocument
        /// mongosh literal text for the query bar.
        let filterText: String
        let createdAt: Date

        var namespace: String { database + "." + collection }
        var bannerText: String { kind.bannerText }

        init(
            id: UUID = UUID(),
            connectionID: UUID,
            database: String,
            collection: String,
            kind: Kind,
            filter: BSONDocument,
            createdAt: Date = Date()
        ) {
            self.id = id
            self.connectionID = connectionID
            self.database = database
            self.collection = collection
            self.kind = kind
            self.filter = filter
            self.filterText = BSONBridge.extendedJSON(value: filter, flavor: .shell, pretty: false)
            self.createdAt = createdAt
        }
    }

    /// Installed by the Documents module when it is part of the build.
    static var seedDocumentsFilter: ((Request) -> Void)?

    /// Requests nobody has consumed yet, newest last. Bounded so a long session cannot grow it.
    private(set) static var pending: [Request] = []

    /// The most recent request, whether or not a handler took it.
    private(set) static var lastRequest: Request?

    static var isLive: Bool { seedDocumentsFilter != nil }

    /// Sends a filter. Returns `true` when a live Documents module took it.
    @discardableResult
    static func send(_ request: Request) -> Bool {
        lastRequest = request
        if let seedDocumentsFilter {
            seedDocumentsFilter(request)
            return true
        }
        pending.append(request)
        if pending.count > 32 { pending.removeFirst(pending.count - 32) }
        return false
    }

    /// Drains the newest queued request for a namespace — called by a Documents tab as it opens.
    static func takePending(connectionID: UUID, database: String, collection: String) -> Request? {
        guard let index = pending.lastIndex(where: {
            $0.connectionID == connectionID && $0.database == database && $0.collection == collection
        }) else { return nil }
        return pending.remove(at: index)
    }

    /// Test isolation.
    static func reset() {
        seedDocumentsFilter = nil
        pending = []
        lastRequest = nil
    }
}
