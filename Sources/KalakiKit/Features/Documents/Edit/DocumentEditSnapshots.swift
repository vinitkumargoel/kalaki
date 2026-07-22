import MongoKitten
import SwiftUI

/// Snapshot coverage for every state the document-editing surfaces can be in.
///
///     swift run Kalaki --snapshot .artifacts/snapshots
///
/// Registration: the integrator adds `+ DocumentEditSnapshots.cases` to `Registry.snapshots`.
///
/// The models come from ``DocumentEditFixtures`` and are never started, so nothing here talks to
/// a server; the live behaviour is proven by `swift run Kalaki --selftest document-crud`.
enum DocumentEditSnapshots {

    static var cases: [SnapshotCase] {
        insertCases + editCases + bulkCases + inlineCases + confirmCases
    }

    private static let sheetSize = CGSize(width: 700, height: 470)
    private static let bulkSize = CGSize(width: 700, height: 520)
    private static let inlineSize = CGSize(width: 420, height: 140)
    private static let dialogSize = CGSize(width: 520, height: 420)

    /// The scrim + static-rendering wrapper every sheet snapshot uses (`ImageRenderer` cannot
    /// rasterise the AppKit editor, so the same text is painted as a coloured label).
    private static func frame<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.sheetScrim)
            .environment(\.documentsStaticRendering, true)
    }

    // MARK: - Insert / clone (CRUD-1, CRUD-4)

    private static var insertCases: [SnapshotCase] {
        [
            SnapshotCase(name: "document-crud-insert-seeded", size: sheetSize) {
                frame { DocumentInsertSheet(model: DocumentEditFixtures.insertModel()) {} }
            },

            SnapshotCase(name: "document-crud-insert-valid", size: sheetSize) {
                frame {
                    DocumentInsertSheet(
                        model: DocumentEditFixtures.insertModel(
                            text: """
                            {
                              _id: ObjectId("68a1f0c2b41d9e2f3b9e4d1a"),
                              status: "pending",
                              total: NumberDecimal("249.50"),
                              placedAt: ISODate("2024-05-18T04:00:00Z")
                            }
                            """
                        )
                    ) {}
                }
            },

            SnapshotCase(name: "document-crud-insert-parse-error", size: sheetSize) {
                frame {
                    DocumentInsertSheet(
                        model: DocumentEditFixtures.insertModel(text: "{\n  status: \"pending\",\n  total: \n}")
                    ) {}
                }
            },

            SnapshotCase(name: "document-crud-insert-read-only", size: sheetSize) {
                frame { DocumentInsertSheet(model: DocumentEditFixtures.insertModel(readOnly: true)) {} }
            },

            SnapshotCase(name: "document-crud-clone", size: sheetSize) {
                frame { DocumentInsertSheet(model: DocumentEditFixtures.cloneModel()) {} }
            },
        ]
    }

    // MARK: - Edit (CRUD-2)

    private static var editCases: [SnapshotCase] {
        [
            SnapshotCase(name: "document-crud-edit-loaded", size: sheetSize) {
                frame { DocumentEditSheet(model: DocumentEditFixtures.editModel()) {} }
            },

            SnapshotCase(name: "document-crud-edit-dirty", size: sheetSize) {
                frame { DocumentEditSheet(model: DocumentEditFixtures.editModel(dirty: true)) {} }
            },

            SnapshotCase(name: "document-crud-edit-read-only", size: sheetSize) {
                frame { DocumentEditSheet(model: DocumentEditFixtures.editModel(readOnly: true)) {} }
            },

            SnapshotCase(name: "document-crud-conflict-dialog", size: dialogSize) {
                frame {
                    DocumentConflictDialog(
                        conflict: DocumentEditModel.makeConflict(
                            server: DocumentEditFixtures.changedDocument(),
                            loaded: DocumentEditFixtures.document()
                        ),
                        namespaceText: "shop.orders",
                        resolve: { _ in }
                    )
                }
            },

            SnapshotCase(name: "document-crud-inspect", size: sheetSize) {
                frame { DocumentInspectSheet(model: DocumentEditFixtures.inspectModel()) {} }
            },
        ]
    }

    // MARK: - Bulk (CRUD-5)

    private static var bulkCases: [SnapshotCase] {
        [
            SnapshotCase(name: "document-crud-update-many", size: bulkSize) {
                frame { BulkUpdateSheet(model: DocumentEditFixtures.bulkUpdateModel()) {} }
            },

            SnapshotCase(name: "document-crud-update-many-counting", size: bulkSize) {
                frame { BulkUpdateSheet(model: DocumentEditFixtures.bulkUpdateModel(match: .counting)) {} }
            },

            SnapshotCase(name: "document-crud-update-many-invalid", size: bulkSize) {
                frame {
                    let model = DocumentEditFixtures.bulkUpdateModel()
                    model.draft.text = "{\n  status: \"archived\"\n}"
                    return BulkUpdateSheet(model: model) {}
                }
            },

            SnapshotCase(name: "document-crud-update-many-count-failed", size: bulkSize) {
                frame {
                    BulkUpdateSheet(
                        model: DocumentEditFixtures.bulkUpdateModel(
                            match: .failed("The operation timed out.")
                        )
                    ) {}
                }
            },

            SnapshotCase(name: "document-crud-delete-many", size: bulkSize) {
                frame { BulkDeleteSheet(model: DocumentEditFixtures.bulkDeleteModel()) {} }
            },

            SnapshotCase(name: "document-crud-delete-many-empty-filter", size: bulkSize) {
                frame {
                    let mutations = DocumentEditFixtures.mutations()
                    mutations.model.draft.filterText = "{ }"
                    mutations.model.installPreviewState(page: DocumentsPreviewFixtures.page())
                    let model = BulkDeleteModel(mutations: mutations)
                    model.installMatch(
                        .counted(CountResult(value: 1_248_003, isEstimate: false, strategy: .exact, elapsedMS: 402))
                    )
                    return BulkDeleteSheet(model: model) {}
                }
            },
        ]
    }

    // MARK: - Inline cell editor (CRUD-3)

    private static var inlineCases: [SnapshotCase] {
        [
            SnapshotCase(name: "document-crud-inline-edit", size: inlineSize) {
                frame {
                    InlineCellEditorView(model: DocumentEditFixtures.inlineModel(), commit: {}, cancel: {})
                        .padding(Theme.spacing12)
                }
            },

            SnapshotCase(name: "document-crud-inline-edit-invalid", size: inlineSize) {
                frame {
                    InlineCellEditorView(
                        model: DocumentEditFixtures.inlineModel(invalid: true),
                        commit: {},
                        cancel: {}
                    )
                    .padding(Theme.spacing12)
                }
            },

            SnapshotCase(name: "document-crud-inline-edit-string", size: inlineSize) {
                frame {
                    InlineCellEditorView(
                        model: DocumentEditFixtures.inlineModel(path: "status"),
                        commit: {},
                        cancel: {}
                    )
                    .padding(Theme.spacing12)
                }
            },

            SnapshotCase(name: "document-crud-row-flash", size: CGSize(width: 420, height: 96)) {
                frame { FlashedRowSample() }
            },
        ]
    }

    // MARK: - Destructive confirmations (STATE-4)

    private static var confirmCases: [SnapshotCase] {
        [
            SnapshotCase(name: "document-crud-confirm-delete-one", size: CGSize(width: 500, height: 300)) {
                frame {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .destructive,
                            title: "Delete this document?",
                            message: "This permanently removes the document from shop.orders.",
                            confirmLabel: "Delete Document",
                            countText: DocumentEditFixtures.identifier.hexString
                        ) { _ in },
                        resolve: { _ in }
                    )
                }
            },

            SnapshotCase(name: "document-crud-confirm-delete-many", size: CGSize(width: 500, height: 340)) {
                frame {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .destructive,
                            title: "Delete 3 documents?",
                            message: "This permanently removes 3 documents from shop.orders.",
                            confirmLabel: "Delete 3 Documents",
                            countText: DocumentMutations.identifierPreview(
                                DocumentsPreviewFixtures.documents().prefix(3).compactMap { $0["_id"] }
                            )
                        ) { _ in },
                        resolve: { _ in }
                    )
                }
            },

            SnapshotCase(name: "document-crud-confirm-delete-many-typed", size: CGSize(width: 500, height: 380)) {
                frame {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .destructive,
                            title: "Delete many documents?",
                            message: "This permanently removes every document matching the current filter in shop.orders.",
                            confirmLabel: "Delete 42,118 Documents",
                            countText: "42,118 document(s) match { status: \"pending\" }",
                            typeToConfirm: "orders"
                        ) { _ in },
                        resolve: { _ in }
                    )
                }
            },

            SnapshotCase(name: "document-crud-confirm-delete-prod", size: CGSize(width: 500, height: 380)) {
                frame {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .destructive,
                            title: "Delete 12 documents?",
                            message: "This permanently removes 12 documents from shop.orders.",
                            confirmLabel: "Delete 12 Documents",
                            countText: "12 document(s) selected",
                            prodWeight: true
                        ) { _ in },
                        resolve: { _ in }
                    )
                }
            },

            SnapshotCase(name: "document-crud-unsaved-changes", size: CGSize(width: 500, height: 280)) {
                frame {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .unsavedChanges,
                            title: "Save changes to this document?",
                            message: "Your changes will be lost if you don't save them.",
                            confirmLabel: "Save"
                        ) { _ in },
                        resolve: { _ in }
                    )
                }
            },
        ]
    }
}

// MARK: - Flash sample

/// The STATE-10 row flash, rendered on a table-shaped row so the tint is snapshot-checkable.
///
/// The same modifier the result rows use; the flash is started directly here because
/// `ImageRenderer` cannot await the write that would normally start it.
private struct FlashedRowSample: View {

    private static let key = DocumentKey(rawValue: "flash-sample")

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            row(text: "68a1f0c2b41d9e2f3b9e4d1a   pending   249.50", flashing: true)
            row(text: "68a1f0c2b41d9e2f3b9e4d1b   paid      118.00", flashing: false)
        }
        .padding(Theme.spacing12)
        .background(Theme.contentBackground)
        .onAppear { DocumentFlashCenter.shared.flash([Self.key]) }
    }

    private func row(text: String, flashing: Bool) -> some View {
        Text(text)
            .font(Theme.dataFont())
            .foregroundColor(Theme.textPrimarySoft)
            .padding(.horizontal, Theme.spacing8)
            .frame(maxWidth: .infinity, minHeight: Theme.dataRowHeight, alignment: .leading)
            .background(flashing ? Theme.accentTint : Color.clear)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Theme.borderHairline).frame(height: Theme.hairline)
            }
    }
}
