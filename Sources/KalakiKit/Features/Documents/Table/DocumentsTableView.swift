import AppKit
import MongoKitten
import SwiftUI

// MARK: - Table

/// Design 1a's data grid: `34px 150px 96px 90px 56px 170px 150px 60px 1fr`, a 26 pt header, 28 pt
/// rows, hairline separators and BSON-coloured mono values (VIEW-2).
///
/// # Why it is built by hand
///
/// `Table` cannot do a column set that changes with every page, per-type colouring, `{…}` chips
/// or a 200-column document, so the grid is a `LazyVStack` of rows inside a two-axis scroll pair.
/// Virtualisation runs on **both** axes: the `LazyVStack` builds only the rows in view, and
/// ``TableGeometry`` narrows every row to the columns that intersect the horizontal viewport. A
/// `playground.wide_docs` page therefore builds ~12 cells per row instead of 200, and the render
/// cost of a frame no longer depends on how wide the collection is (VIEW-6).
struct DocumentsTableView: View {

    @ObservedObject var model: DocumentsModel
    @StateObject private var table: DocumentsTableModel

    /// Snapshot rendering: `ImageRenderer` cannot rasterise a live `ScrollView`'s clipped content
    /// deterministically, so the same rows are laid out in a plain stack instead.
    @Environment(\.documentsStaticRendering) private var staticRendering

    @State private var scrollX: CGFloat = 0
    @FocusState private var gridFocused: Bool

    private static let horizontalSpace = "kalaki.documents.table.h"

    init(model: DocumentsModel) {
        self.model = model
        _table = StateObject(wrappedValue: DocumentsTableModel(model: model))
    }

    /// Direct initialiser for snapshots and self-tests that build the table model themselves.
    init(model: DocumentsModel, table: DocumentsTableModel) {
        self.model = model
        _table = StateObject(wrappedValue: table)
    }

    var body: some View {
        GeometryReader { proxy in
            surface(viewport: proxy.size)
        }
        .background(Theme.contentBackground)
        .focusable(!staticRendering)
        .focused($gridFocused)
        .onAppear {
            table.attach()
            if !staticRendering { gridFocused = true }
        }
        .onDisappear { table.detach() }
        .onMoveCommand { direction in
            switch direction {
            case .up: table.moveSelection(by: -1)
            case .down: table.moveSelection(by: 1)
            case .left: table.moveFocusedColumn(by: -1)
            case .right: table.moveFocusedColumn(by: 1)
            @unknown default: break
            }
        }
        .onKeyPress(.return) {
            guard table.canMutate, table.focusedCell != nil else { return .ignored }
            table.beginInlineEdit()
            return .handled
        }
        .onKeyPress(.space) {
            guard let row = table.focusedRow else { return .ignored }
            table.select(row: row, extend: false, toggle: true)
            return .handled
        }
        // ⌫ (KEY) lives here rather than on the menu item: a modifier-free menu key equivalent
        // pre-empts the responder chain and would fire while the user is typing.
        .onKeyPress(.delete) {
            guard table.canMutate, !table.actionTargets.isEmpty else { return .ignored }
            table.deleteDocuments(table.actionTargets)
            return .handled
        }
        .appAction(.copyDocument, enabled: !table.actionTargets.isEmpty) {
            table.copyDocuments(table.actionTargets)
        }
        .appAction(.copyCanonicalJSON, enabled: !table.actionTargets.isEmpty) {
            table.copyCanonical(table.actionTargets)
        }
        .appAction(.copyDocumentID, enabled: !table.actionTargets.isEmpty) {
            table.copyIdentifiers(table.actionTargets)
        }
        .appAction(.copyValue, enabled: table.focusedValue != nil) {
            table.copyFocusedValue()
        }
        .appAction(.copyFieldPath, enabled: table.focusedCell != nil) {
            table.copyFocusedFieldPath()
        }
        .appAction(.editSelection, enabled: table.canMutate && !table.actionTargets.isEmpty) {
            table.editDocument(table.actionTargets)
        }
        .appAction(.deleteSelection, enabled: table.canMutate && !table.actionTargets.isEmpty) {
            table.deleteDocuments(table.actionTargets)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Documents table for \(model.namespaceText)")
    }

    // MARK: Surface

    @ViewBuilder
    private func surface(viewport: CGSize) -> some View {
        let columns = table.visibleColumns
        if columns.isEmpty {
            allColumnsHidden
        } else {
            let geometry = TableGeometry.make(
                columns: columns,
                width: { table.width(for: $0) },
                viewportWidth: viewport.width
            )
            let range = geometry.visibleColumnRange(scrollX: scrollX, viewportWidth: viewport.width)

            if staticRendering {
                grid(geometry: geometry, range: range, viewport: viewport)
                    .frame(width: geometry.totalWidth, alignment: .topLeading)
                    .frame(width: viewport.width, height: viewport.height, alignment: .topLeading)
                    .clipped()
            } else {
                ScrollView(.horizontal, showsIndicators: true) {
                    grid(geometry: geometry, range: range, viewport: viewport)
                        .frame(width: geometry.totalWidth, alignment: .topLeading)
                        .background(scrollReader)
                }
                .coordinateSpace(name: Self.horizontalSpace)
            }
        }
    }

    /// Reads the horizontal offset out of the scroll view and quantises it, so the visible-column
    /// window is recomputed once per ``TableMetrics/scrollQuantum`` of travel rather than once per
    /// frame.
    private var scrollReader: some View {
        GeometryReader { proxy in
            let offset = -proxy.frame(in: .named(Self.horizontalSpace)).minX
            Color.clear
                .onAppear { updateScroll(offset) }
                .onChange(of: offset) { _, new in updateScroll(new) }
        }
    }

    private func updateScroll(_ offset: CGFloat) {
        let quantised = (max(0, offset) / TableMetrics.scrollQuantum).rounded(.down) * TableMetrics.scrollQuantum
        if quantised != scrollX { scrollX = quantised }
    }

    // MARK: Grid

    @ViewBuilder
    private func grid(geometry: TableGeometry, range: Range<Int>, viewport: CGSize) -> some View {
        VStack(spacing: 0) {
            TableHeaderRow(table: table, geometry: geometry, range: range)
            rowsArea(geometry: geometry, range: range, viewport: viewport)
        }
    }

    @ViewBuilder
    private func rowsArea(geometry: TableGeometry, range: Range<Int>, viewport: CGSize) -> some View {
        let filler = max(
            0,
            viewport.height - TableMetrics.headerHeight - CGFloat(table.rows.count) * Theme.rowHeight
        )
        if staticRendering {
            VStack(spacing: 0) {
                ForEach(table.rows) { row in
                    rowView(row, geometry: geometry, range: range)
                }
                Rectangle().fill(Theme.contentBackgroundAlt).frame(height: filler)
            }
        } else {
            ScrollView(.vertical, showsIndicators: true) {
                LazyVStack(spacing: 0) {
                    ForEach(table.rows) { row in
                        rowView(row, geometry: geometry, range: range)
                    }
                    Rectangle().fill(Theme.contentBackgroundAlt).frame(height: filler)
                }
            }
        }
    }

    private func rowView(_ row: TableRow, geometry: TableGeometry, range: Range<Int>) -> some View {
        DocumentTableRow(
            row: row,
            table: table,
            geometry: geometry,
            range: range,
            isSelected: model.selection.contains(row.key),
            focusedField: table.focusedCell?.key == row.key ? table.focusedCell?.field : nil,
            displaySettings: model.displaySettings
        )
    }

    // MARK: Every column hidden (CTX-6)

    private var allColumnsHidden: some View {
        EmptyStateView(
            icon: "rectangle.split.3x1",
            title: "Every column is hidden",
            message: "This collection's table layout hides all \(table.orderedColumns.count) column(s). "
                + "Reset the columns to bring them back.",
            cta: .init("Reset columns") { table.resetColumns() }
        )
    }
}

// MARK: - Header (VIEW-2, CTX-6)

/// The 26 pt header: field name + mono type hint, sort indicator, drag-to-resize handle,
/// drag-to-reorder and the CTX-6 context menu.
struct TableHeaderRow: View {

    @ObservedObject var table: DocumentsTableModel
    let geometry: TableGeometry
    let range: Range<Int>

    var body: some View {
        HStack(spacing: 0) {
            // The gutter header is empty in the design.
            Color.clear.frame(width: TableMetrics.gutterWidth)
            Color.clear.frame(width: geometry.leadingPad(before: range))
            ForEach(range, id: \.self) { index in
                TableHeaderCell(
                    table: table,
                    column: geometry.columns[index],
                    width: geometry.widths[index],
                    index: index
                )
            }
            Color.clear.frame(width: geometry.trailingPad(after: range))
        }
        .frame(height: TableMetrics.headerHeight)
        .background(Theme.tableHeaderBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Column headers")
    }
}

/// One header cell.
struct TableHeaderCell: View {

    @ObservedObject var table: DocumentsTableModel
    let column: DocumentColumn
    let width: CGFloat
    let index: Int

    @State private var resizeStart: CGFloat?
    @State private var reorderOffset: CGFloat = 0

    private var direction: Int? { table.sortDirection(for: column.field) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: TableMetrics.headerNameTypeGap) {
            if TableColumnWidths.isNumeric(column.typeHint) { Spacer(minLength: 0) }
            // Field names truncate at the tail and win the layout fight against the type hint:
            // PRD §3.1 reserves middle truncation for ObjectIds and long *values*, and a
            // middle-truncated header reads as gibberish ("items" → "i…s") in a narrow column.
            Text(column.field)
                .font(Theme.ui(11, .semibold))
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(2)
            Text(column.typeHint)
                .font(Theme.mono(TableMetrics.typeHintSize))
                .foregroundColor(Theme.textQuaternary)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(1)
            if let direction {
                Text(direction > 0 ? "▲" : "▼")
                    .font(Theme.mono(TableMetrics.typeHintSize))
                    .foregroundColor(Theme.accent)
            }
            if !TableColumnWidths.isNumeric(column.typeHint) { Spacer(minLength: 0) }
        }
        .padding(
            .trailing,
            TableColumnWidths.isNumeric(column.typeHint)
                ? TableMetrics.numericTrailingPadding
                : TableMetrics.cellTrailingPadding
        )
        .frame(width: width, height: TableMetrics.headerHeight, alignment: .leading)
        .contentShape(Rectangle())
        .offset(x: reorderOffset)
        .background(table.reorderingField == column.field ? Theme.accentTint : Color.clear)
        .onTapGesture { table.cycleSort(column.field) }
        .gesture(reorderGesture)
        .overlay(alignment: .trailing) { resizeHandle }
        .help(headerHelp)
        .accessibilityLabel("\(column.field), \(column.typeHint)\(sortSpoken)")
        .contextMenu { TableHeaderMenu(table: table, column: column) }
    }

    private var sortSpoken: String {
        guard let direction else { return "" }
        return direction > 0 ? ", sorted ascending" : ", sorted descending"
    }

    private var headerHelp: String {
        let sort: String
        switch direction {
        case .some(1): sort = "sorted ascending — click to sort descending"
        case .some: sort = "sorted descending — click to clear the sort"
        default: sort = "click to sort ascending"
        }
        return "\(column.field) · \(column.typeHint) — \(sort). Drag to reorder, drag the edge to resize."
    }

    // MARK: Resize

    private var resizeHandle: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: TableMetrics.resizeHandleWidth)
            .contentShape(Rectangle())
            .onHover { inside in
                if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        let start = resizeStart ?? width
                        if resizeStart == nil { resizeStart = width }
                        table.setWidth(start + value.translation.width, for: column.field)
                    }
                    .onEnded { value in
                        let start = resizeStart ?? width
                        table.commitWidth(start + value.translation.width, for: column.field)
                        resizeStart = nil
                    }
            )
            .accessibilityLabel("Resize the \(column.field) column")
    }

    // MARK: Reorder

    private var reorderGesture: some Gesture {
        DragGesture(minimumDistance: 6)
            .onChanged { value in
                guard column.field != "_id" else { return }
                table.reorderingField = column.field
                reorderOffset = value.translation.width
            }
            .onEnded { value in
                guard column.field != "_id" else { return }
                table.reorderingField = nil
                reorderOffset = 0
                let steps = Int((value.translation.width / max(width, 1)).rounded())
                guard steps != 0 else { return }
                table.move(field: column.field, to: index + steps)
            }
    }
}

// MARK: - Row

/// A 28 pt data row: number gutter, virtualised cells, hairline separator, hover and selection
/// tints (VIEW-2), plus the CTX-5 menu.
struct DocumentTableRow: View {

    let row: TableRow
    @ObservedObject var table: DocumentsTableModel
    let geometry: TableGeometry
    let range: Range<Int>
    let isSelected: Bool
    let focusedField: String?
    let displaySettings: DisplaySettings

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 0) {
            Text(String(row.index + 1))
                .font(Theme.mono(TableMetrics.rowNumberSize))
                .foregroundColor(Theme.textQuaternary)
                .lineLimit(1)
                .frame(width: TableMetrics.gutterWidth, alignment: .trailing)
                .padding(.trailing, TableMetrics.gutterTrailingPadding)
                .frame(width: TableMetrics.gutterWidth, alignment: .trailing)

            Color.clear.frame(width: geometry.leadingPad(before: range))

            ForEach(range, id: \.self) { index in
                let column = geometry.columns[index]
                TableCell(
                    render: table.cache.render(
                        row: row.index,
                        field: column.field,
                        document: row.document,
                        settings: displaySettings
                    ),
                    width: geometry.widths[index],
                    isFocused: focusedField == column.field
                )
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                    table.focus(row: row, field: column.field)
                    table.select(row: row, extend: false, toggle: false)
                    table.editDocument([row])
                }
                .onTapGesture {
                    let flags = NSEvent.modifierFlags
                    table.focus(row: row, field: column.field)
                    table.select(
                        row: row,
                        extend: flags.contains(.shift),
                        toggle: flags.contains(.command)
                    )
                }
            }

            Color.clear.frame(width: geometry.trailingPad(after: range))
        }
        .frame(height: Theme.rowHeight)
        .background(background)
        // STATE-10: a row that was just written fades an accent tint out over the row background.
        .documentFlashHighlight(key: row.key)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderHairline).frame(height: Theme.hairline)
        }
        .onHover { isHovering = $0 }
        .contextMenu { TableRowMenu(table: table, row: row) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Row \(row.index + 1)\(isSelected ? ", selected" : "")")
    }

    @ViewBuilder
    private var background: some View {
        if isSelected {
            Theme.accentRowTint
        } else if isHovering {
            Theme.tableHeaderBackground
        } else {
            Theme.contentBackground
        }
    }
}

// MARK: - Cell

/// One value: BSON-coloured mono text, `{…}` chip plus field preview for nested documents, `[n]`
/// for arrays, italic grey for null, middle truncation everywhere (VIEW-2).
struct TableCell: View {

    let render: TableCellRender
    let width: CGFloat
    let isFocused: Bool

    var body: some View {
        HStack(spacing: Theme.spacing6) {
            if case .document = render.kind {
                Text("{…}")
                    .font(Theme.mono(TableMetrics.chipSize))
                    .foregroundColor(Theme.textSecondarySoft)
                    .padding(.horizontal, Theme.spacing4)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusChip)
                            .fill(Theme.chipBackground)
                            .overlay(
                                RoundedRectangle(cornerRadius: Theme.radiusChip)
                                    .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
                            )
                    )
                    .fixedSize()
            }
            if render.isNumeric { Spacer(minLength: 0) }
            Text(render.text)
                .font(Theme.dataFont())
                .italic(render.isItalic)
                .foregroundColor(foreground)
                .lineLimit(1)
                .truncationMode(.middle)
            if !render.isNumeric { Spacer(minLength: 0) }
        }
        .padding(
            .trailing,
            render.isNumeric ? TableMetrics.numericTrailingPadding : TableMetrics.cellTrailingPadding
        )
        .frame(width: width, height: Theme.rowHeight, alignment: .leading)
        .overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: Theme.radiusBadgeSmall)
                    .strokeBorder(Theme.accent, lineWidth: 1.5)
            }
        }
        .help(render.tooltip)
    }

    private var foreground: Color {
        switch render.kind {
        case .missing: return Theme.textQuaternary
        case .document: return Theme.textPrimarySoft
        case .array: return Theme.textSecondarySoft
        case .scalar: return Theme.color(for: render.token)
        }
    }
}
