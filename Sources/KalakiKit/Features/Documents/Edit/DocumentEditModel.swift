import Foundation
import MongoKitten

// MARK: - Conflict (CRUD-2)

/// What the server holds when it stopped matching what the editor loaded.
struct DocumentConflict: Equatable {
    /// The document as it is on the server right now.
    let serverDocument: BSONDocument
    /// Shell-literal text of the server's version, for the dialog's mono preview.
    let serverText: String
    /// The fields whose values differ from the snapshot the editor loaded.
    let changedFields: [String]

    static func == (lhs: DocumentConflict, rhs: DocumentConflict) -> Bool {
        lhs.serverText == rhs.serverText && lhs.changedFields == rhs.changedFields
    }

    var summary: String {
        guard !changedFields.isEmpty else {
            return "Someone changed this document on the server while you had it open."
        }
        let list = changedFields.prefix(4).joined(separator: ", ")
        let suffix = changedFields.count > 4 ? " and \(changedFields.count - 4) more" : ""
        return "This document changed on the server while you had it open — \(list)\(suffix)."
    }
}

/// The three ways out of the conflict dialog.
enum DocumentConflictChoice: String, Equatable, Sendable {
    /// Write anyway, discarding the server's version.
    case overwrite
    /// Throw away local edits and load the server's version.
    case reload
    /// Do nothing; the editor stays open and dirty.
    case cancel
}

// MARK: - Edit model

/// The edit sheet's state machine (CRUD-2).
///
/// # Optimistic concurrency, concretely
///
/// The sheet loads the document and remembers a **canonical extended-JSON fingerprint** of it.
/// Saving is a three-step move:
///
/// 1. re-read the document by `_id`;
/// 2. compare its fingerprint with the one taken at load — a difference is a conflict, and the
///    user is offered Overwrite / Reload / Cancel;
/// 3. when they agree, replace with the freshly-read document as an **equality precondition**, so
///    a write that lands in the gap between step 1 and step 3 is caught too (zero matched rows).
///
/// The precondition is dropped only for documents whose top-level field names cannot appear in a
/// query (dots or a leading `$`); those fall back to the fingerprint check alone, which is still
/// the check CRUD-2 asks for.
@MainActor
final class DocumentEditModel: ObservableObject {

    enum SaveOutcome: Equatable {
        case saved
        case conflict
        case deletedOnServer
        case blocked
        case invalid
        case failed(KalakiError)
    }

    let mutations: DocumentMutations
    /// The `_id` this editor is bound to. Never editable (CRUD-2).
    let identifier: Primitive
    let identifierText: String
    let identifierTypeName: String

    @Published var draft: DocumentDraft
    @Published private(set) var isSaving = false
    @Published private(set) var isReloading = false
    @Published private(set) var conflict: DocumentConflict?
    @Published var caretRequest: Int?
    @Published private(set) var didSave = false

    /// Fingerprint of the document as loaded — the optimistic-concurrency baseline.
    private(set) var loadedFingerprint: String
    /// The whole document as loaded, used as the equality precondition.
    private(set) var loadedDocument: BSONDocument

    init(document: BSONDocument, mutations: DocumentMutations) {
        self.mutations = mutations
        let id = document["_id"] ?? Null()
        self.identifier = id
        self.identifierText = DocumentEditorText.identifierText(id)
        self.identifierTypeName = BSONBridge.typeName(id)
        self.loadedDocument = document
        self.loadedFingerprint = DocumentEditorText.fingerprint(document)
        let body = DocumentEditorText.body(of: document)
        self.draft = DocumentDraft(
            role: .replacementBody,
            text: body.keys.isEmpty ? DocumentEditorText.emptySeed : DocumentEditorText.text(for: body)
        )
    }

    // MARK: Presentation

    var title: String { "Edit document" }
    var subtitle: String { mutations.namespaceText }
    var status: BSONParseStatus { draft.status }
    var blockedReason: String? { mutations.blockedReason }
    var isDirty: Bool { draft.isDirty }
    var hasIdentifier: Bool { !(identifier is Null) }

    var canSave: Bool {
        status.isValid && !isSaving && !isReloading && blockedReason == nil && hasIdentifier
    }

    var saveHelp: String {
        if let blockedReason { return blockedReason }
        if !hasIdentifier { return "This document has no _id, so Kalaki cannot address it for a replace." }
        if isSaving { return "Saving…" }
        if !status.isValid { return "Fix the document before saving: \(status.message)" }
        return "Replace this document in \(mutations.namespaceText)"
    }

    /// The document that would be written: the locked `_id` plus the edited body.
    var replacement: BSONDocument? {
        guard let body = status.document else { return nil }
        return DocumentEditorText.replacement(id: identifier, body: body)
    }

    func focusParsePosition(_ position: Int) { caretRequest = position }

    // MARK: - Save (CRUD-2)

    /// Saves, checking for a server-side change first. A conflict leaves ``conflict`` set and the
    /// sheet open; the dialog then calls ``overwrite()`` or ``reloadFromServer()``.
    @discardableResult
    func save() async -> SaveOutcome {
        guard blockedReason == nil else { return .blocked }
        guard hasIdentifier else { return .blocked }
        guard let replacement else { return .invalid }
        guard !isSaving else { return .invalid }

        isSaving = true
        defer { isSaving = false }

        let current: BSONDocument?
        do {
            current = try await mutations.currentServerDocument(id: identifier)
        } catch {
            let kalaki = MongoErrorClassifier.classify(error)
            return .failed(kalaki)
        }

        guard let current else { return .deletedOnServer }

        let fingerprint = DocumentEditorText.fingerprint(current)
        if fingerprint != loadedFingerprint {
            conflict = Self.makeConflict(server: current, loaded: loadedDocument)
            return .conflict
        }

        switch await mutations.replace(id: identifier, with: replacement, expectedVersion: current) {
        case .success(let result):
            guard result.matched > 0 else {
                // Something landed between the re-read and the write.
                if let raced = try? await mutations.currentServerDocument(id: identifier) {
                    conflict = Self.makeConflict(server: raced, loaded: loadedDocument)
                    return .conflict
                }
                return .deletedOnServer
            }
            accept(replacement, result: result)
            return .saved
        case .failure(let error):
            return .failed(error)
        }
    }

    /// "Overwrite" from the conflict dialog: writes without a precondition.
    @discardableResult
    func overwrite() async -> SaveOutcome {
        guard blockedReason == nil, let replacement else { return .blocked }
        isSaving = true
        defer { isSaving = false }
        conflict = nil
        switch await mutations.replace(id: identifier, with: replacement, expectedVersion: nil) {
        case .success(let result):
            guard result.matched > 0 else { return .deletedOnServer }
            accept(replacement, result: result)
            return .saved
        case .failure(let error):
            return .failed(error)
        }
    }

    /// "Reload" from the conflict dialog: drops local edits and shows the server's version.
    func reloadFromServer() async {
        isReloading = true
        defer { isReloading = false }
        do {
            guard let current = try await mutations.currentServerDocument(id: identifier) else {
                conflict = nil
                return
            }
            adopt(current)
            conflict = nil
        } catch {
            let kalaki = MongoErrorClassifier.classify(error)
            guard kalaki != .cancelled else { return }
            ToastCenter.shared.error("Could not reload the document: \(kalaki.localizedDescription)")
        }
    }

    func dismissConflict() { conflict = nil }

    /// Snapshot / preview seam: shows the conflict dialog without a server round trip. The app
    /// only ever reaches ``conflict`` through ``save()``.
    func installPreviewConflict(_ conflict: DocumentConflict) { self.conflict = conflict }

    // MARK: - Close guard (STATE-9)

    /// `true` when the sheet may close. Asks Save / Discard / Cancel when the text is dirty.
    func requestClose(confirms: ConfirmCenter? = nil) async -> Bool {
        guard isDirty else { return true }
        let confirms = confirms ?? ConfirmCenter.shared
        switch await confirms.unsavedChanges(itemName: "this document") {
        case .discard: return true
        case .cancel: return false
        case .save:
            let outcome = await save()
            return outcome == .saved
        }
    }

    // MARK: - Internals

    /// Adopts a server document as the new editor baseline.
    private func adopt(_ document: BSONDocument) {
        loadedDocument = document
        loadedFingerprint = DocumentEditorText.fingerprint(document)
        let body = DocumentEditorText.body(of: document)
        draft = DocumentDraft(
            role: .replacementBody,
            text: body.keys.isEmpty ? DocumentEditorText.emptySeed : DocumentEditorText.text(for: body)
        )
    }

    private func accept(_ replacement: BSONDocument, result: WriteResult) {
        loadedDocument = replacement
        loadedFingerprint = DocumentEditorText.fingerprint(replacement)
        draft.markClean()
        didSave = true
        mutations.finishReplace(result, document: replacement)
    }

    /// Which top-level fields differ between the server's copy and the one the editor loaded.
    static func makeConflict(server: BSONDocument, loaded: BSONDocument) -> DocumentConflict {
        var changed: [String] = []
        var seen: Set<String> = []
        for pair in server.pairs {
            seen.insert(pair.key)
            let before = loaded[pair.key]
            if before == nil {
                changed.append(pair.key)
            } else if DocumentEditorText.fingerprint(["v": pair.value])
                != DocumentEditorText.fingerprint(["v": before ?? Null()]) {
                changed.append(pair.key)
            }
        }
        for pair in loaded.pairs where !seen.contains(pair.key) {
            changed.append(pair.key)
        }
        return DocumentConflict(
            serverDocument: server,
            serverText: DocumentEditorText.text(for: server),
            changedFields: changed
        )
    }
}
