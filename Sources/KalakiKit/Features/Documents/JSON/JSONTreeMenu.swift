import Foundation
import MongoKitten

/// One entry in a JSON-block or tree-node context menu (CTX-5).
///
/// The menus are built as **data** rather than as inline SwiftUI, for three reasons: the same list
/// backs the real `.contextMenu` and the snapshot that proves it, a unit test can assert that no
/// item is dead, and every disabled item is forced to carry the truthful reason it is disabled
/// (ORCHESTRATION §6 — "a control either works or is `.disabled(true)` with a truthful `.help()`").
struct JSONTreeMenuItem: Identifiable {

    enum Kind: Equatable {
        case action
        /// Red, and always behind a confirmation in the module that performs it.
        case destructive
        case separator
    }

    let id: String
    let title: String
    let kind: Kind
    /// Registered command whose shortcut is shown next to the item. Never a made-up key.
    let shortcut: AppCommand?
    /// `nil` when the item can run; otherwise the tooltip explaining why it cannot.
    let disabledReason: String?
    let run: () -> Void

    var isEnabled: Bool { disabledReason == nil && kind != .separator }

    var shortcutText: String? { shortcut.flatMap { Shortcuts.display(for: $0) } }

    static func separator(_ id: String) -> JSONTreeMenuItem {
        JSONTreeMenuItem(id: id, title: "", kind: .separator, shortcut: nil, disabledReason: nil, run: {})
    }

    init(
        id: String,
        title: String,
        kind: Kind = .action,
        shortcut: AppCommand? = nil,
        disabledReason: String? = nil,
        run: @escaping () -> Void
    ) {
        self.id = id
        self.title = title
        self.kind = kind
        self.shortcut = shortcut
        self.disabledReason = disabledReason
        self.run = run
    }
}

/// Builds the CTX-5 menus for the JSON blocks and the tree nodes.
@MainActor
enum JSONTreeMenu {

    // MARK: - Shared pieces

    /// Why a `DocumentActions` item cannot run right now (read-only profile, or the editing module
    /// is not installed), or `nil` when it can.
    static func mutationReason(_ model: DocumentsModel) -> String? {
        DocumentActionsRegistry.unavailableReason(readOnly: model.isReadOnly)
    }

    /// Why a non-mutating `DocumentActions` item (View Document…) cannot run.
    static func inspectionReason() -> String? {
        DocumentActionsRegistry.isInstalled ? nil : DocumentActionsRegistry.notInstalledHelp
    }

    private static func post(
        _ model: DocumentsModel,
        _ documents: [BSONDocument],
        fieldPath: String? = nil,
        _ body: @escaping (any DocumentActions, DocumentActionRequest) -> Void
    ) -> () -> Void {
        {
            guard let provider = DocumentActionsRegistry.provider else { return }
            body(provider, DocumentActionRequest(model: model, documents: documents, fieldPath: fieldPath))
        }
    }

    // MARK: - Document scope (JSON block, tree root)

    /// The block-level menu: inspect / edit / clone, the four copy actions, and delete.
    ///
    /// When more than one document is selected *and* the clicked document is part of that
    /// selection, the copy and delete items address the whole selection, exactly as CTX-5 spells
    /// out ("multi-selection: Copy N Documents, Delete N Documents…").
    static func documentItems(
        model: DocumentsModel,
        document: BSONDocument,
        path: BSONFieldPath? = nil
    ) -> [JSONTreeMenuItem] {
        let settings = model.displaySettings
        let selected = model.selectedDocuments
        let key = DocumentKey(document: document, index: -1)
        let isInSelection = selected.contains { DocumentKey(document: $0, index: -1) == key }
        let targets = (selected.count > 1 && isInSelection) ? selected : [document]
        let mutation = mutationReason(model)
        let inspection = inspectionReason()

        var items: [JSONTreeMenuItem] = [
            JSONTreeMenuItem(
                id: "view",
                title: "View Document…",
                disabledReason: inspection,
                run: post(model, [document]) { $0.viewDocument($1) }
            ),
            JSONTreeMenuItem(
                id: "edit",
                title: "Edit Document…",
                shortcut: .editSelection,
                disabledReason: mutation,
                run: post(model, [document], fieldPath: path?.dotNotation) { $0.editDocument($1) }
            ),
            JSONTreeMenuItem(
                id: "clone",
                title: "Clone Document…",
                disabledReason: mutation,
                run: post(model, [document]) { $0.cloneDocument($1) }
            ),
            .separator("sep-copy"),
        ]

        if targets.count > 1 {
            items.append(
                JSONTreeMenuItem(id: "copy-many", title: "Copy \(targets.count) Documents") {
                    JSONTreeCopy.copyDocuments(targets, settings: settings)
                }
            )
        }
        items.append(
            JSONTreeMenuItem(id: "copy", title: "Copy Document", shortcut: .copyDocument) {
                JSONTreeCopy.copyDocument(document, settings: settings)
            }
        )
        items.append(
            JSONTreeMenuItem(id: "copy-canonical", title: "Copy as Canonical Extended JSON") {
                JSONTreeCopy.copyCanonical(document)
            }
        )
        items.append(
            JSONTreeMenuItem(id: "copy-id", title: "Copy _id") {
                JSONTreeCopy.copyIdentifier(document)
            }
        )

        items.append(.separator("sep-delete"))
        items.append(
            JSONTreeMenuItem(
                id: "delete",
                title: targets.count > 1 ? "Delete \(targets.count) Documents…" : "Delete Document…",
                kind: .destructive,
                shortcut: .deleteSelection,
                disabledReason: mutation,
                run: post(model, targets) { $0.deleteDocuments($1) }
            )
        )
        return items
    }

    // MARK: - Node scope (tree)

    /// The tree node menu: value-scoped copies first, then the document-scoped ones.
    static func nodeItems(
        model: DocumentsModel,
        document: BSONDocument,
        value: Primitive,
        path: BSONFieldPath
    ) -> [JSONTreeMenuItem] {
        let settings = model.displaySettings
        var items: [JSONTreeMenuItem] = [
            JSONTreeMenuItem(id: "copy-value", title: "Copy Value", shortcut: .copyValue) {
                JSONTreeCopy.copyValue(value, settings: settings)
            },
            JSONTreeMenuItem(
                id: "copy-path",
                title: "Copy Field Path",
                shortcut: .copyFieldPath,
                disabledReason: path.isEmpty ? "The document root has no field path." : nil
            ) {
                JSONTreeCopy.copyFieldPath(path)
            },
            JSONTreeMenuItem(id: "copy-subtree", title: "Copy Subtree as JSON") {
                JSONTreeCopy.copySubtree(value, settings: settings)
            },
            .separator("sep-node"),
        ]
        items.append(contentsOf: documentItems(model: model, document: document, path: path))
        return items
    }
}
