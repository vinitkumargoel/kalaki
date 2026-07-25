import SwiftUI

/// Snapshot coverage for every state the table view owns.
///
///     swift run Kalki --snapshot .artifacts/snapshots
///
/// Registration: the integrator adds `+ DocumentsTableSnapshots.cases` to `Registry.snapshots`.
///
/// Pages come from ``DocumentsTablePreviewFixtures``; the app never touches that seam. The two
/// menu cases render the CTX-5 and CTX-6 item lists directly, because an open `NSMenu` is not
/// something `ImageRenderer` can rasterise — the picture proves the items, their titles and their
/// disabled state, which is what the menus are being reviewed for.
enum DocumentsTableSnapshots {

    static var cases: [SnapshotCase] {
        gridCases + layoutCases + menuCases
    }

    private static let gridSize = CGSize(width: 1_000, height: 420)
    private static let menuSize = CGSize(width: 340, height: 400)

    // MARK: Chrome

    private static func frame<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .background(Theme.contentBackground)
            .environment(\.documentsStaticRendering, true)
    }

    // MARK: - Grid (VIEW-2)

    private static var gridCases: [SnapshotCase] {
        [
            SnapshotCase(name: "table-orders-loaded", size: gridSize) {
                let (model, table) = DocumentsTablePreviewFixtures.table(
                    documents: DocumentsTablePreviewFixtures.orders()
                )
                return frame { DocumentsTableView(model: model, table: table) }
            },

            SnapshotCase(name: "table-orders-selection-and-cell-focus", size: gridSize) {
                let (model, table) = DocumentsTablePreviewFixtures.table(
                    documents: DocumentsTablePreviewFixtures.orders()
                )
                if table.rows.count > 5 {
                    table.select(row: table.rows[3], extend: false, toggle: false)
                    table.select(row: table.rows[5], extend: true, toggle: false)
                    table.focus(row: table.rows[3], field: "status")
                }
                return frame { DocumentsTableView(model: model, table: table) }
            },

            SnapshotCase(name: "table-orders-sorted-descending", size: gridSize) {
                let (model, table) = DocumentsTablePreviewFixtures.table(
                    documents: DocumentsTablePreviewFixtures.orders()
                )
                model.draft.sortText = "{ placedAt: -1 }"
                return frame { DocumentsTableView(model: model, table: table) }
            },

            SnapshotCase(name: "table-mixed-types", size: gridSize) {
                let (model, table) = DocumentsTablePreviewFixtures.table(
                    database: "playground",
                    collection: "mixed_types",
                    documents: DocumentsTablePreviewFixtures.mixedTypes()
                )
                return frame { DocumentsTableView(model: model, table: table) }
            },

            SnapshotCase(name: "table-wide-200-columns", size: gridSize) {
                let (model, table) = DocumentsTablePreviewFixtures.table(
                    database: "playground",
                    collection: "wide_docs",
                    documents: DocumentsTablePreviewFixtures.wideDocument()
                )
                return frame { DocumentsTableView(model: model, table: table) }
            },

            // The §3.1 rules in one picture: a value long enough to hit the 320 pt clamp beside
            // columns that have slack and therefore must not truncate at all; an ObjectId keeping
            // both of its ends; sub-documents previewing a name rather than the counter or the
            // array index they lead with; and a date drawn to the minute.
            SnapshotCase(name: "table-truncation-rules", size: gridSize) {
                let (model, table) = DocumentsTablePreviewFixtures.table(
                    database: "playground",
                    collection: "awkward_shapes",
                    documents: DocumentsTablePreviewFixtures.awkwardShapes()
                )
                return frame { DocumentsTableView(model: model, table: table) }
            },

            SnapshotCase(name: "table-empty-page", size: gridSize) {
                let (model, table) = DocumentsTablePreviewFixtures.table(documents: [])
                return frame { DocumentsTableView(model: model, table: table) }
            },
        ]
    }

    // MARK: - Column layout (CTX-6)

    private static var layoutCases: [SnapshotCase] {
        [
            SnapshotCase(name: "table-columns-hidden-and-resized", size: gridSize) {
                let (model, table) = DocumentsTablePreviewFixtures.table(
                    documents: DocumentsTablePreviewFixtures.orders()
                )
                table.hide("items")
                table.hide("paid")
                table.commitWidth(260, for: "customer")
                table.commitWidth(180, for: "status")
                table.moveRight("status")
                return frame { DocumentsTableView(model: model, table: table) }
            },

            SnapshotCase(name: "table-all-columns-hidden", size: gridSize) {
                let (model, table) = DocumentsTablePreviewFixtures.table(
                    documents: DocumentsTablePreviewFixtures.orders()
                )
                for column in table.orderedColumns {
                    model.hiddenColumns.insert(column.field)
                }
                return frame { DocumentsTableView(model: model, table: table) }
            },
        ]
    }

    // MARK: - Menus (CTX-5, CTX-6)

    private static var menuCases: [SnapshotCase] {
        [
            SnapshotCase(name: "table-row-menu-items", size: menuSize) {
                let (_, table) = DocumentsTablePreviewFixtures.table(
                    documents: DocumentsTablePreviewFixtures.orders()
                )
                if let row = table.rows.first {
                    table.select(row: row, extend: false, toggle: false)
                    table.focus(row: row, field: "status")
                }
                return MenuPreview(title: "CTX-5 · table row") {
                    if let row = table.rows.first {
                        TableRowMenu(table: table, row: row)
                    }
                }
            },

            SnapshotCase(name: "table-row-menu-items-read-only", size: menuSize) {
                let (_, table) = DocumentsTablePreviewFixtures.table(
                    documents: DocumentsTablePreviewFixtures.orders(),
                    readOnly: true
                )
                if let row = table.rows.first {
                    table.select(row: row, extend: false, toggle: false)
                    table.focus(row: row, field: "status")
                }
                return MenuPreview(title: "CTX-5 · read-only connection") {
                    if let row = table.rows.first {
                        TableRowMenu(table: table, row: row)
                    }
                }
            },

            SnapshotCase(name: "table-header-menu-items", size: menuSize) {
                let (_, table) = DocumentsTablePreviewFixtures.table(
                    documents: DocumentsTablePreviewFixtures.orders()
                )
                table.hide("coupon")
                table.setSort("status", direction: 1)
                return MenuPreview(title: "CTX-6 · column header") {
                    if let column = table.orderedColumns.first(where: { $0.field == "status" }) {
                        TableHeaderMenu(table: table, column: column)
                    }
                }
            },
        ]
    }
}

// MARK: - Menu preview

/// Renders a context-menu body as a plain list, so the items and their enabled state can be
/// snapshotted. `ImageRenderer` cannot open an `NSMenu`.
private struct MenuPreview<Content: View>: View {

    let title: String
    @ViewBuilder let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapTight) {
            Text(title)
                .font(Theme.sectionLabel)
                .foregroundColor(Theme.textTertiary)
            VStack(alignment: .leading, spacing: Theme.step1) {
                content
            }
            .buttonStyle(.plain)
            .font(Theme.control)
            .foregroundColor(Theme.textPrimary)
            Spacer(minLength: 0)
        }
        .padding(Theme.gutterTight)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.contentBackground)
        .environment(\.documentsStaticRendering, true)
    }
}
