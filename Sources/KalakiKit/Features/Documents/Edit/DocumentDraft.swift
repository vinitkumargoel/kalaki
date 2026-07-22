import Foundation
import MongoKitten

// MARK: - Parse status

/// The live result of parsing an editor's text (CRUD-1 "live parse + type checking").
///
/// A value type with no view or session in it, so the exact rule an Insert button is disabled by
/// is unit-testable without a server.
struct BSONParseStatus: Equatable {

    /// `nil` while the text does not parse.
    let document: BSONDocument?
    /// One line, already user-facing.
    let message: String
    /// 0-based character offset the parser stopped at, for the caret jump.
    let position: Int?

    var isValid: Bool { document != nil }

    static func valid(_ document: BSONDocument, message: String) -> BSONParseStatus {
        BSONParseStatus(document: document, message: message, position: nil)
    }

    static func invalid(_ message: String, position: Int?) -> BSONParseStatus {
        BSONParseStatus(document: nil, message: message, position: position)
    }
}

// MARK: - Draft

/// The editable text of one BSON document plus everything derived from it.
///
/// Used by the insert sheet, the edit sheet and the bulk-update sheet. `role` decides the extra
/// rules layered on top of "does it parse": an edit body may not redeclare `_id` (it is locked
/// out of the text), and an update document must be made of update operators.
struct DocumentDraft: Equatable {

    enum Role: Equatable {
        /// A whole document to insert. `_id` is allowed and optional.
        case insert
        /// A document body whose `_id` is fixed and lives outside the text.
        case replacementBody
        /// A `{ $set: … }`-shaped update document for `updateMany`.
        case updateOperators
    }

    let role: Role
    /// Text as first presented — the baseline the dirty flag compares against (STATE-9).
    private(set) var original: String
    var text: String

    init(role: Role, text: String) {
        self.role = role
        self.original = text
        self.text = text
    }

    /// Marks the current text as the new clean baseline (after a successful save or a reload).
    mutating func markClean(_ text: String? = nil) {
        if let text { self.text = text }
        original = self.text
    }

    var isDirty: Bool { text != original }

    /// The live parse + role checks. Recomputed on every keystroke; a filter-sized document
    /// parses in microseconds and even a megabyte one stays well inside a keystroke.
    var status: BSONParseStatus {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalid("Enter a document. `{ }` inserts an empty one.", position: nil)
        }

        let document: BSONDocument
        do {
            document = try BSONBridge.parseRelaxed(text)
        } catch let error as KalakiError {
            if case .parse(let message, let position) = error {
                return .invalid(message, position: position)
            }
            return .invalid(error.localizedDescription, position: nil)
        } catch {
            return .invalid(error.localizedDescription, position: nil)
        }

        switch role {
        case .insert:
            return .valid(document, message: Self.summary(for: document, verb: "Valid document"))

        case .replacementBody:
            if document["_id"] != nil {
                return .invalid(
                    "_id cannot be changed here — it is shown locked above the editor. "
                        + "Remove it from the body, or clone the document to give it a new _id.",
                    position: Self.offset(ofKey: "_id", in: text)
                )
            }
            return .valid(document, message: Self.summary(for: document, verb: "Valid document"))

        case .updateOperators:
            guard !document.keys.isEmpty else {
                return .invalid("An update needs at least one operator, for example `{ $set: { … } }`.", position: nil)
            }
            if let plain = document.keys.first(where: { !$0.hasPrefix("$") }) {
                return .invalid(
                    "`\(plain)` is not an update operator. A bulk update must be written with "
                        + "operators such as $set, $unset or $inc.",
                    position: Self.offset(ofKey: plain, in: text)
                )
            }
            let operators = document.keys.sorted().joined(separator: ", ")
            return .valid(document, message: "Valid update · \(operators)")
        }
    }

    /// `Valid document · 7 fields`.
    private static func summary(for document: BSONDocument, verb: String) -> String {
        let count = document.keys.count
        return "\(verb) · \(count) field\(count == 1 ? "" : "s")"
    }

    /// Character offset of `"key"` / `key` in `text`, so the status line can point at it.
    static func offset(ofKey key: String, in text: String) -> Int? {
        for candidate in ["\"\(key)\"", "'\(key)'", key] {
            if let range = text.range(of: candidate) {
                return text.distance(from: text.startIndex, to: range.lowerBound)
            }
        }
        return nil
    }
}

// MARK: - Serialisation helpers

/// Turning documents into editor text and back, in one place so the insert sheet, the edit sheet
/// and the clone path cannot drift.
enum DocumentEditorText {

    /// Seed for a brand-new document (CRUD-1).
    static let emptySeed = "{\n  \n}"

    /// A document as `mongosh` literal text: `ObjectId("…")`, `ISODate("…")`,
    /// `NumberDecimal("…")` — the same syntax the query bar accepts, so what the editor shows can
    /// always be typed back in.
    static func text(for document: BSONDocument) -> String {
        BSONBridge.extendedJSON(document, flavor: .shell, pretty: true)
    }

    /// The document without `_id`, in server field order — the edit sheet's editable body.
    static func body(of document: BSONDocument) -> BSONDocument {
        var body = BSONDocument()
        for pair in document.pairs where pair.key != "_id" {
            body[pair.key] = pair.value
        }
        return body
    }

    /// A clone seed: everything except `_id`, so the server assigns a fresh one (CRUD-4).
    static func cloneText(of document: BSONDocument) -> String {
        let body = self.body(of: document)
        return body.keys.isEmpty ? emptySeed : text(for: body)
    }

    /// Re-attaches the locked `_id` in front of an edited body, preserving field order.
    static func replacement(id: Primitive, body: BSONDocument) -> BSONDocument {
        var document: BSONDocument = ["_id": id]
        for pair in body.pairs where pair.key != "_id" {
            document[pair.key] = pair.value
        }
        return document
    }

    /// Stable fingerprint of a document for optimistic-concurrency checks (CRUD-2).
    ///
    /// Canonical extended JSON is field-order- and type-exact, which is precisely the
    /// "did anything at all change" question the conflict check asks.
    static func fingerprint(_ document: BSONDocument) -> String {
        BSONBridge.extendedJSON(document, flavor: .canonical, pretty: false)
    }

    /// `true` when every top-level key is safe to use inside an equality query, so the replace
    /// can carry an atomic precondition. Dotted and `$`-prefixed names are not.
    static func canGuardWithEquality(_ document: BSONDocument) -> Bool {
        document.keys.allSatisfy { !$0.contains(".") && !$0.hasPrefix("$") }
    }

    /// One-line description of an `_id` for dialog copy: bare hex for an ObjectId, shell JSON
    /// otherwise.
    static func identifierText(_ value: Primitive) -> String {
        if let objectId = value as? ObjectId { return objectId.hexString }
        return BSONBridge.extendedJSON(value: value, flavor: .shell, pretty: false)
    }
}
