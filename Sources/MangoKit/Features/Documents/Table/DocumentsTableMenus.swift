import MongoKitten
import SwiftUI

// MARK: - CTX-6 — column header

/// Sort Ascending / Descending / Clear Sort · Move Left / Right · Hide Column · Show Hidden ▸ ·
/// Autosize Column · Reset Columns.
///
/// Every item acts immediately: sorting re-runs the query server-side, the rest rewrite the
/// per-collection layout and persist it.
struct TableHeaderMenu: View {

    @ObservedObject var table: DocumentsTableModel
    let column: DocumentColumn

    var body: some View {
        Button("Sort Ascending") { table.setSort(column.field, direction: 1) }
            .disabled(table.sortDirection(for: column.field) == 1)
            .help(table.sortDirection(for: column.field) == 1
                  ? "Already sorted ascending by \(column.field)"
                  : "Re-run the query sorted ascending by \(column.field)")
        Button("Sort Descending") { table.setSort(column.field, direction: -1) }
            .disabled(table.sortDirection(for: column.field) == -1)
            .help(table.sortDirection(for: column.field) == -1
                  ? "Already sorted descending by \(column.field)"
                  : "Re-run the query sorted descending by \(column.field)")
        Button("Clear Sort") { table.setSort(column.field, direction: nil) }
            .disabled(!table.hasSort)
            .help(table.hasSort
                  ? "Re-run the query in natural order"
                  : "These results are already in natural order")

        Divider()

        Button("Move Left") { table.moveLeft(column.field) }
            .disabled(!canMoveLeft)
            .help(canMoveLeft ? "Move this column one place to the left" : "This column is already first")
        Button("Move Right") { table.moveRight(column.field) }
            .disabled(!canMoveRight)
            .help(canMoveRight ? "Move this column one place to the right" : "This column is already last")

        Divider()

        Button("Autosize Column") { table.autosize(column) }
        Button("Hide Column") { table.hide(column.field) }
            .disabled(column.field == "_id")
            .help(column.field == "_id" ? "_id identifies every row and cannot be hidden" : "Hide this column")

        Menu("Show Hidden") {
            if table.hiddenColumns.isEmpty {
                Button("No hidden columns") {}
                    .disabled(true)
                    .help("Nothing is hidden in \(table.model.namespaceText)")
            } else {
                ForEach(table.hiddenColumns) { hidden in
                    Button("\(hidden.field)  \(hidden.typeHint)") { table.show(hidden.field) }
                }
                Divider()
                Button("Show All") {
                    for hidden in table.hiddenColumns { table.show(hidden.field) }
                }
            }
        }

        Divider()

        Button("Reset Columns") { table.resetColumns() }
            .help("Forget the stored widths, order and hidden columns for \(table.model.namespaceText)")
    }

    private var canMoveLeft: Bool {
        guard let index = table.orderedColumns.firstIndex(where: { $0.field == column.field }) else { return false }
        return column.field != "_id" && index > 1
    }

    private var canMoveRight: Bool {
        guard let index = table.orderedColumns.firstIndex(where: { $0.field == column.field }) else { return false }
        return column.field != "_id" && index < table.orderedColumns.count - 1
    }
}

// MARK: - CTX-5 — table row

/// View/Edit Document… · Clone… · Copy Document · Copy _id · Copy Value · Copy Field Path ·
/// Copy as Canonical Extended JSON · Change Type ▸ · Delete Document…
///
/// Copy actions work today, straight out of `BSONBridge`. Everything that writes goes through
/// ``DocumentActionsRegistry``; while that is empty — or the connection is read-only (CONN-8) —
/// those items render disabled with a tooltip that says which of the two it is, never hidden and
/// never a silent no-op.
struct TableRowMenu: View {

    @ObservedObject var table: DocumentsTableModel
    let row: TableRow

    /// Right-clicking inside the selection acts on the whole selection; right-clicking outside it
    /// acts on the row under the pointer, which is what every macOS table does.
    private var targets: [TableRow] {
        table.model.selection.contains(row.key) ? table.actionTargets : [row]
    }

    private var isMultiple: Bool { targets.count > 1 }

    var body: some View {
        Button(isMultiple ? "View \(targets.count) Documents…" : "View Document…") {
            table.viewDocument(targets)
        }
        .disabled(!table.canInspect)
        .help(table.canInspect ? "Open the document inspector" : DocumentActionsRegistry.notInstalledHelp)

        Button("Edit Document…") { table.editDocument([row]) }
            .disabled(!table.canMutate)
            .help(table.mutationUnavailableReason ?? "Open this document in the editor")

        Button("Clone…") { table.cloneDocument([row]) }
            .disabled(!table.canMutate)
            .help(table.mutationUnavailableReason ?? "Insert a copy of this document without its _id")

        Divider()

        Button(isMultiple ? "Copy \(targets.count) Documents" : "Copy Document") {
            table.copyDocuments(targets)
        }
        Button(isMultiple ? "Copy \(targets.count) _id Values" : "Copy _id") {
            table.copyIdentifiers(targets)
        }
        Button("Copy Value") { table.copyFocusedValue() }
            .disabled(table.focusedValue == nil)
            .help(table.focusedValue == nil ? "Click a cell to choose a value" : "Copy the focused cell's value")
        Button("Copy Field Path") { table.copyFocusedFieldPath() }
            .disabled(table.focusedCell == nil)
            .help(table.focusedCell == nil ? "Click a cell to choose a field" : "Copy the field path in dot notation")
        Button("Copy as Canonical Extended JSON") { table.copyCanonical(targets) }

        Divider()

        Menu("Change Type") {
            ForEach(BSONTypeChoice.allCases) { choice in
                Button(choice.title) { table.changeType(to: choice) }
            }
        }
        .disabled(!table.canMutate || !table.focusedValueIsScalar)
        .help(changeTypeHelp)

        Divider()

        Button(isMultiple ? "Delete \(targets.count) Documents…" : "Delete Document…", role: .destructive) {
            table.deleteDocuments(targets)
        }
        .disabled(!table.canMutate)
        .help(table.mutationUnavailableReason ?? "Delete with a confirmation showing the exact count")
    }

    private var changeTypeHelp: String {
        if let reason = table.mutationUnavailableReason { return reason }
        if table.focusedCell == nil { return "Click a cell to choose a value" }
        if !table.focusedValueIsScalar { return "Only scalar values can change type — edit the document instead" }
        return "Convert this value to another BSON type"
    }
}
