import Foundation
import MongoKitten

// MARK: - Inline cell edit (CRUD-3)

/// The in-place editor for one scalar cell.
///
/// It edits a **single field of a single document**, addressed by dotted path, and commits with
/// `$set` on `_id`. The value is re-parsed at the cell's current type, so editing an `int` cell
/// produces an `int` and editing a `string` cell produces exactly the characters typed
/// (CRUD-3 "type preserved").
@MainActor
final class InlineCellEditModel: ObservableObject {

    enum CommitOutcome: Equatable {
        case committed
        case unchanged
        case invalid(String)
        case blocked
        case failed(KalakiError)
    }

    let mutations: DocumentMutations
    /// The document the cell belongs to, as it was on the page.
    let document: BSONDocument
    /// Dotted path of the cell, e.g. `total` or `customer.city`.
    let path: String
    /// The value the cell held when the editor opened.
    let originalValue: Primitive?
    /// Short mono type hint (`str`, `int`, `dec`, …) shown beside the field.
    let typeName: String
    /// Column width the table drew this cell at, so the field can match it.
    let cellWidth: CGFloat

    @Published var text: String
    @Published private(set) var isCommitting = false
    /// Live parse feedback while typing — burnt orange under the field.
    @Published private(set) var errorMessage: String?

    init(
        document: BSONDocument,
        path: String,
        mutations: DocumentMutations,
        cellWidth: CGFloat = DocumentEditMetrics.inlineEditorMinimumWidth
    ) {
        self.mutations = mutations
        self.document = document
        self.path = path
        self.mutationsIdentifier = document["_id"]
        let value = InlineCellEditModel.value(at: path, in: document)
        self.originalValue = value
        self.typeName = value.map(BSONBridge.typeName) ?? "missing"
        self.text = InlineValueCoding.text(for: value)
        self.cellWidth = min(
            max(cellWidth, DocumentEditMetrics.inlineEditorMinimumWidth),
            DocumentEditMetrics.inlineEditorMaximumWidth
        )
    }

    private let mutationsIdentifier: Primitive?

    // MARK: Presentation

    var fieldLabel: String { path }
    var namespaceText: String { mutations.namespaceText }
    var blockedReason: String? { mutations.blockedReason }

    var canCommit: Bool {
        blockedReason == nil && !isCommitting && mutationsIdentifier != nil && parsed() != nil
    }

    var help: String {
        if let blockedReason { return blockedReason }
        if mutationsIdentifier == nil { return "This document has no _id, so the cell cannot be updated." }
        return "Press Return to save \(path), Escape to cancel"
    }

    /// Re-validates as the user types, so the field can go burnt orange before Return is pressed.
    func validate() {
        guard blockedReason == nil else { return }
        do {
            _ = try InlineValueCoding.parse(text, like: originalValue)
            errorMessage = nil
        } catch let error as KalakiError {
            errorMessage = error.localizedDescription
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func parsed() -> Primitive? {
        try? InlineValueCoding.parse(text, like: originalValue)
    }

    // MARK: Commit

    /// ↩ — `$set`s the field. Returns the outcome; the host closes the editor on anything but
    /// `.invalid`.
    @discardableResult
    func commit() async -> CommitOutcome {
        guard blockedReason == nil else { return .blocked }
        guard let identifier = mutationsIdentifier else { return .blocked }

        let value: Primitive
        do {
            value = try InlineValueCoding.parse(text, like: originalValue)
        } catch let error as KalakiError {
            errorMessage = error.localizedDescription
            return .invalid(error.localizedDescription)
        } catch {
            errorMessage = error.localizedDescription
            return .invalid(error.localizedDescription)
        }

        if let originalValue,
           DocumentEditorText.fingerprint(["v": value]) == DocumentEditorText.fingerprint(["v": originalValue]) {
            return .unchanged
        }

        isCommitting = true
        defer { isCommitting = false }

        var updated = document
        updated[path] = value
        switch await mutations.setField(
            id: identifier,
            path: path,
            value: value,
            document: updated,
            successMessage: "Updated \(path) in 1 document."
        ) {
        case .success: return .committed
        case .failure(let error): return .failed(error)
        }
    }

    // MARK: Path resolution

    /// Reads a dotted path out of a document. Table cells are always top-level, but the tree view
    /// posts nested paths through the same seam.
    nonisolated static func value(at path: String, in document: BSONDocument) -> Primitive? {
        if let direct = document[path] { return direct }
        let components = path.split(separator: ".").map(String.init)
        guard components.count > 1 else { return nil }
        var current: Primitive = document
        for component in components {
            guard let container = current as? Document, let next = container[component] else { return nil }
            current = next
        }
        return current
    }
}
