import AppKit
import Combine
import Foundation
import MongoKitten

// MARK: - Row

/// One rendered row: its position in the page, its stable identity and the document itself.
///
/// Built once per page rather than per render so `ForEach` gets stable identities and SwiftUI
/// never has to re-derive a `DocumentKey` (which serialises `_id`) during a scroll.
struct TableRow: Identifiable, Equatable {
    let index: Int
    let key: DocumentKey
    let document: BSONDocument

    var id: DocumentKey { key }

    static func == (lhs: TableRow, rhs: TableRow) -> Bool {
        lhs.index == rhs.index && lhs.key == rhs.key
    }
}

// MARK: - Model

/// The table's own state on top of ``DocumentsModel``: column order, widths, hidden set, cell
/// focus, keyboard navigation and every CTX-5 / CTX-6 action.
///
/// Selection, the hidden set and the width map live on ``DocumentsModel`` (they are shared with
/// the JSON/tree views and with the loading skeleton, which reuses the last widths); this object
/// owns everything that is table-only, plus the persistence of all three.
@MainActor
final class DocumentsTableModel: ObservableObject {

    // MARK: Dependencies

    let model: DocumentsModel
    private let store: TableLayoutStore
    private let settings: SettingsStore
    private let toasts: ToastCenter
    private let layoutKey: String

    // MARK: Published state

    /// The current page, pre-keyed. Rebuilt only when the page changes.
    @Published private(set) var rows: [TableRow] = []

    /// User column order (CTX-6 reorder). Empty means "page order".
    @Published private(set) var order: [String] = []

    /// The cell the user last clicked — the target of Copy Value, Copy Field Path, inline edit
    /// and Change Type ▸ (VIEW-2 "cell selection").
    @Published var focusedCell: TableCellAddress?

    /// Field currently being dragged by its header, for the reorder affordance.
    @Published var reorderingField: String?

    // MARK: Internals

    /// Cell render cache — see ``TableCellCache``.
    let cache = TableCellCache()

    /// Shift-click anchor.
    private var anchorIndex: Int?
    private var subscriptions: Set<AnyCancellable> = []
    private var didAttach = false

    // MARK: Init

    init(
        model: DocumentsModel,
        store: TableLayoutStore? = nil,
        settings: SettingsStore? = nil,
        toasts: ToastCenter? = nil
    ) {
        self.model = model
        self.store = store ?? .shared
        self.settings = settings ?? .shared
        self.toasts = toasts ?? .shared
        self.layoutKey = TableLayoutStore.key(
            connectionID: model.profile.id,
            database: model.database,
            collection: model.collection
        )
    }

    // MARK: Lifecycle

    /// Restores the persisted layout and starts following the page. Idempotent — the view calls
    /// it from `onAppear`, which fires again after a tab switch.
    func attach() {
        guard !didAttach else { return }
        didAttach = true

        let layout = store.layout(for: layoutKey)
        order = layout.order
        model.hiddenColumns = Set(layout.hidden)
        model.columnWidths = layout.widths.mapValues { CGFloat($0) }
        apply(page: model.page)

        // `@Published` fires in `willSet`, so the sink takes the **emitted** page rather than
        // reading `model.page` back — reading it here would still see the previous page and the
        // table would render one query behind.
        model.$page
            .sink { [weak self] page in self?.apply(page: page) }
            .store(in: &subscriptions)

        // SET-4 changes (date style, ObjectId style, preview cap…) change every cell.
        settings.objectWillChange
            .sink { [weak self] _ in self?.cache.invalidate() }
            .store(in: &subscriptions)
    }

    func detach() {
        subscriptions.removeAll()
        didAttach = false
    }

    /// Rebuilds the row list for `page`. Also the seam self-tests use to sync without a run loop.
    func apply(page: QueryPage?) {
        cache.invalidate()
        let documents = page?.docs ?? []
        var built: [TableRow] = []
        built.reserveCapacity(documents.count)
        for (index, document) in documents.enumerated() {
            built.append(TableRow(index: index, key: DocumentKey(document: document, index: index), document: document))
        }
        rows = built

        // A focused cell whose document left the page is no longer addressable.
        if let focusedCell, !built.contains(where: { $0.key == focusedCell.key }) {
            self.focusedCell = nil
        }
        anchorIndex = nil
    }

    // MARK: - Columns (VIEW-2 / CTX-6)

    /// Memoised ``orderedColumns`` / ``visibleColumns``, keyed by everything they depend on.
    ///
    /// Both are read once per body evaluation of `DocumentsTableView`, i.e. once per scroll
    /// frame, so neither may do work proportional to the page.
    private struct ColumnCache {
        let pageColumns: [DocumentColumn]
        let order: [String]
        let hidden: Set<String>
        let ordered: [DocumentColumn]
        let visible: [DocumentColumn]
    }

    private var columnCache: ColumnCache?

    private var columns: ColumnCache {
        let pageColumns = model.columns
        if let columnCache,
           columnCache.order == order,
           columnCache.hidden == model.hiddenColumns,
           columnCache.pageColumns == pageColumns {
            return columnCache
        }
        let ordered = TableColumnLayout.apply(order: order, to: pageColumns)
        let built = ColumnCache(
            pageColumns: pageColumns,
            order: order,
            hidden: model.hiddenColumns,
            ordered: ordered,
            visible: ordered.filter { !model.hiddenColumns.contains($0.field) }
        )
        columnCache = built
        return built
    }

    /// Every column on the page, in the user's order, hidden ones included.
    var orderedColumns: [DocumentColumn] { columns.ordered }

    /// The columns actually drawn.
    var visibleColumns: [DocumentColumn] { columns.visible }

    /// The columns behind **Show Hidden ▸**.
    var hiddenColumns: [DocumentColumn] {
        orderedColumns.filter { model.hiddenColumns.contains($0.field) }
    }

    func width(for column: DocumentColumn) -> CGFloat {
        model.columnWidths[column.field] ?? TableColumnWidths.standardWidth(for: column)
    }

    /// Live update while a resize drag is in flight — deliberately not persisted per frame.
    func setWidth(_ width: CGFloat, for field: String) {
        model.columnWidths[field] = TableColumnWidths.clamp(width)
    }

    /// Commits a resize (drag ended / autosize) and writes it to disk.
    func commitWidth(_ width: CGFloat, for field: String) {
        setWidth(width, for: field)
        persistLayout()
    }

    /// CTX-6 **Autosize Column**: fits the widest value on the current page.
    ///
    /// Measured with the real data font through `NSAttributedString`, so the result matches what
    /// is actually on screen rather than a character-count guess.
    func autosize(_ column: DocumentColumn) {
        let display = model.displaySettings
        let font = NSFont.monospacedSystemFont(ofSize: ThemeSettings.dataFontSize, weight: .regular)
        let headerFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

        var widest = measure(column.field, font: headerFont)
            + measure(column.typeHint, font: NSFont.monospacedSystemFont(ofSize: TableMetrics.typeHintSize, weight: .regular))
            + TableMetrics.headerNameTypeGap
            + 18 // sort indicator + breathing room

        for row in rows {
            let render = cache.render(
                row: row.index,
                field: column.field,
                document: row.document,
                settings: display
            )
            var text = render.text
            if case .document = render.kind { text = "{…} " + text }
            widest = max(widest, measure(text, font: font))
        }

        commitWidth(widest + TableMetrics.numericTrailingPadding, for: column.field)
    }

    private func measure(_ text: String, font: NSFont) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        return ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width)
    }

    /// CTX-6 **Hide Column**. `_id` stays: hiding it would make every row unaddressable.
    func hide(_ field: String) {
        guard field != "_id" else {
            toasts.warning("_id cannot be hidden — it identifies the row.")
            return
        }
        model.hiddenColumns.insert(field)
        if focusedCell?.field == field { focusedCell = nil }
        persistLayout()
    }

    func show(_ field: String) {
        model.hiddenColumns.remove(field)
        persistLayout()
    }

    /// CTX-6 **Reset Columns** — back to page order, nothing hidden, type-default widths.
    func resetColumns() {
        order = []
        model.hiddenColumns = []
        model.columnWidths = [:]
        store.reset(for: layoutKey)
    }

    /// CTX-6 reorder, used by the header drag and by Move Left / Move Right.
    func move(field: String, to destination: Int) {
        let ordered = orderedColumns
        let updated = TableColumnLayout.moving(field: field, to: destination, in: ordered)
        guard updated != ordered.map(\.field) else { return }
        order = updated
        persistLayout()
    }

    /// Index of `field` among the visible columns, for the Move Left / Move Right items.
    func visibleIndex(of field: String) -> Int? {
        visibleColumns.firstIndex { $0.field == field }
    }

    func moveLeft(_ field: String) {
        guard let ordered = orderedColumns.firstIndex(where: { $0.field == field }), ordered > 0 else { return }
        move(field: field, to: ordered - 1)
    }

    func moveRight(_ field: String) {
        guard let ordered = orderedColumns.firstIndex(where: { $0.field == field }),
              ordered < orderedColumns.count - 1 else { return }
        move(field: field, to: ordered + 1)
    }

    private func persistLayout() {
        let layout = TableColumnLayout(
            order: order,
            hidden: model.hiddenColumns.sorted(),
            widths: model.columnWidths.mapValues { Double($0) }
        )
        store.save(layout, for: layoutKey)
    }

    /// What the store currently holds — used by the persistence self-test.
    var persistedLayout: TableColumnLayout { store.layout(for: layoutKey) }

    // MARK: - Sorting (VIEW-2, server-side)

    func sortDirection(for field: String) -> Int? { model.sortDirection(for: field) }

    /// Header click: ▲ → ▼ → none.
    func cycleSort(_ field: String) { model.applyHeaderSort(field: field) }

    /// CTX-6 explicit sort items.
    func setSort(_ field: String, direction: Int?) {
        guard model.sortDirection(for: field) != direction else { return }
        model.draft.setSort(field: field, direction: direction)
        model.run(resetSkip: true, recordHistory: true)
    }

    var hasSort: Bool { !model.draft.sortText.trimmingCharacters(in: .whitespaces).isEmpty }

    // MARK: - Selection (VIEW-2)

    func isSelected(_ row: TableRow) -> Bool { model.selection.contains(row.key) }

    /// Click on a row or a cell.
    ///
    /// - Parameters:
    ///   - extend: ⇧ — select the range from the anchor.
    ///   - toggle: ⌘ — add/remove this row, keeping the rest.
    func select(row: TableRow, extend: Bool, toggle: Bool) {
        if extend, let anchor = anchorIndex {
            let lower = min(anchor, row.index)
            let upper = max(anchor, row.index)
            model.selection = Set(rows[lower ... upper].map(\.key))
            return
        }
        if toggle {
            if model.selection.contains(row.key) {
                model.selection.remove(row.key)
            } else {
                model.selection.insert(row.key)
            }
            anchorIndex = row.index
            return
        }
        model.selection = [row.key]
        anchorIndex = row.index
    }

    func focus(row: TableRow, field: String) {
        focusedCell = TableCellAddress(key: row.key, field: field)
    }

    /// ↑ / ↓ move the selection by one row and keep the focused column.
    func moveSelection(by delta: Int) {
        guard !rows.isEmpty else { return }
        let current = focusedRow?.index ?? selectedIndices.last ?? -1
        let next = min(max(current + delta, 0), rows.count - 1)
        let row = rows[next]
        model.selection = [row.key]
        anchorIndex = next
        if let field = focusedCell?.field {
            focusedCell = TableCellAddress(key: row.key, field: field)
        } else if let first = visibleColumns.first {
            focusedCell = TableCellAddress(key: row.key, field: first.field)
        }
    }

    /// ← / → move the focused cell within the row.
    func moveFocusedColumn(by delta: Int) {
        let columns = visibleColumns
        guard !columns.isEmpty else { return }
        guard let focusedCell, let current = columns.firstIndex(where: { $0.field == focusedCell.field }) else {
            if let row = focusedRow ?? rows.first, let first = columns.first {
                self.focusedCell = TableCellAddress(key: row.key, field: first.field)
            }
            return
        }
        let next = min(max(current + delta, 0), columns.count - 1)
        self.focusedCell = TableCellAddress(key: focusedCell.key, field: columns[next].field)
    }

    var selectedIndices: [Int] {
        rows.filter { model.selection.contains($0.key) }.map(\.index)
    }

    var focusedRow: TableRow? {
        guard let focusedCell else { return nil }
        return rows.first { $0.key == focusedCell.key }
    }

    /// The documents CTX-5 acts on: the selection when there is one, otherwise the focused row.
    var actionTargets: [TableRow] {
        let selected = rows.filter { model.selection.contains($0.key) }
        if !selected.isEmpty { return selected }
        if let focusedRow { return [focusedRow] }
        return []
    }

    /// The value under the focused cell, if that cell is still on the page.
    var focusedValue: Primitive? {
        guard let focusedCell, let row = focusedRow else { return nil }
        return row.document[focusedCell.field]
    }

    /// `true` when the focused cell holds a scalar, i.e. CRUD-3 inline edit applies.
    var focusedValueIsScalar: Bool {
        guard let value = focusedValue else { return false }
        return !(value is Document)
    }

    // MARK: - Copy actions (VIEW-5 / CTX-5)

    func copyDocuments(_ targets: [TableRow]) {
        guard !targets.isEmpty else { return }
        let flavor = model.displaySettings.jsonFlavor
        if targets.count == 1 {
            Pasteboard.copy(BSONBridge.extendedJSON(targets[0].document, flavor: flavor, pretty: true))
            toasts.success("Copied the document.")
            return
        }
        let body = targets
            .map { BSONBridge.extendedJSON($0.document, flavor: flavor, pretty: true) }
            .joined(separator: ",\n")
        Pasteboard.copy("[\n\(body)\n]")
        toasts.success("Copied \(targets.count) documents.")
    }

    func copyCanonical(_ targets: [TableRow]) {
        guard !targets.isEmpty else { return }
        let body = targets
            .map { BSONBridge.extendedJSON($0.document, flavor: .canonical, pretty: true) }
            .joined(separator: ",\n")
        Pasteboard.copy(targets.count == 1 ? body : "[\n\(body)\n]")
        toasts.success(
            targets.count == 1
                ? "Copied canonical extended JSON."
                : "Copied \(targets.count) documents as canonical extended JSON."
        )
    }

    /// CTX-5 **Copy _id**. An ObjectId copies as its bare hex string (what a user pastes into a
    /// search box); every other `_id` type copies as shell extended JSON so it stays pasteable.
    func copyIdentifiers(_ targets: [TableRow]) {
        let values = targets.compactMap { $0.document["_id"] }
        guard !values.isEmpty else {
            toasts.warning("These documents have no _id.")
            return
        }
        let text = values.map(Self.identifierText).joined(separator: "\n")
        Pasteboard.copy(text)
        toasts.success(values.count == 1 ? "Copied _id." : "Copied \(values.count) _id values.")
    }

    static func identifierText(_ value: Primitive) -> String {
        if let objectId = value as? ObjectId { return objectId.hexString }
        return BSONBridge.extendedJSON(value: value, flavor: .shell, pretty: false)
    }

    /// CTX-5 **Copy Value** — the focused cell, uncapped.
    func copyFocusedValue() {
        guard let value = focusedValue else {
            toasts.warning("Select a cell first.")
            return
        }
        Pasteboard.copy(TableCellFormatter.copyText(value, settings: model.displaySettings))
        toasts.success("Copied the value.")
    }

    /// CTX-5 **Copy Field Path** — dot notation, so it can be pasted into a filter or a
    /// projection. Table cells address top-level fields; `TableFieldPath` keeps the quoting rule
    /// in one place for the nested paths the tree view produces.
    func copyFocusedFieldPath() {
        guard let focusedCell else {
            toasts.warning("Select a cell first.")
            return
        }
        Pasteboard.copy(TableFieldPath.path(for: focusedCell.field))
        toasts.success("Copied the field path.")
    }

    // MARK: - Mutations (CTX-5 → DocumentActions, T17)

    /// Why the mutating menu items are disabled, or `nil` when they work.
    var mutationUnavailableReason: String? {
        DocumentActionsRegistry.unavailableReason(readOnly: model.isReadOnly)
    }

    var canMutate: Bool { mutationUnavailableReason == nil }

    /// View Document… is a read action, so it only needs the module — not write permission.
    var canInspect: Bool { DocumentActionsRegistry.isInstalled }

    private func request(_ targets: [TableRow], fieldPath: String? = nil) -> DocumentActionRequest {
        DocumentActionRequest(model: model, documents: targets.map(\.document), fieldPath: fieldPath)
    }

    func viewDocument(_ targets: [TableRow]) {
        guard canInspect, !targets.isEmpty, let provider = DocumentActionsRegistry.provider else { return }
        provider.viewDocument(request(targets))
    }

    func editDocument(_ targets: [TableRow]) {
        guard canMutate, !targets.isEmpty, let provider = DocumentActionsRegistry.provider else { return }
        provider.editDocument(request(targets))
    }

    func cloneDocument(_ targets: [TableRow]) {
        guard canMutate, !targets.isEmpty, let provider = DocumentActionsRegistry.provider else { return }
        provider.cloneDocument(request(targets))
    }

    func deleteDocuments(_ targets: [TableRow]) {
        guard canMutate, !targets.isEmpty, let provider = DocumentActionsRegistry.provider else { return }
        provider.deleteDocuments(request(targets))
    }

    /// ↩ on a focused cell (CRUD-3). Containers open the full editor instead of an inline field.
    func beginInlineEdit() {
        guard canMutate, let focusedCell, let row = focusedRow,
              let provider = DocumentActionsRegistry.provider else { return }
        guard focusedValueIsScalar else {
            provider.editDocument(request([row]))
            return
        }
        provider.beginInlineEdit(request([row], fieldPath: TableFieldPath.path(for: focusedCell.field)))
    }

    func changeType(to type: BSONTypeChoice) {
        guard canMutate, let focusedCell, let row = focusedRow,
              let provider = DocumentActionsRegistry.provider else { return }
        provider.changeType(
            request([row], fieldPath: TableFieldPath.path(for: focusedCell.field)),
            to: type
        )
    }
}

// MARK: - Field paths

/// Dot-notation field paths (CTX-5 "Copy Field Path").
///
/// Kept as a tiny namespace rather than string interpolation at the call sites so the table, the
/// tree view and the CRUD module all quote awkward names the same way.
enum TableFieldPath {

    /// A path component is safe unquoted when it reads as a plain identifier: no dots, spaces or
    /// `$`, and a first character that cannot be mistaken for an array index.
    static func isSimple(_ component: String) -> Bool {
        guard let first = component.first else { return false }
        guard first.isLetter || first == "_" else { return false }
        return component.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
    }

    /// `customer.address.city`, or `customer["ship to"]` when a component needs quoting.
    static func path(for components: [String]) -> String {
        var text = ""
        for component in components {
            if isSimple(component) {
                text += text.isEmpty ? component : ".\(component)"
            } else {
                text += "[\"\(component.replacingOccurrences(of: "\"", with: "\\\""))\"]"
            }
        }
        return text
    }

    static func path(for component: String) -> String { path(for: [component]) }

    /// `items[2].sku` — array indices use bracket syntax.
    static func appendingIndex(_ path: String, index: Int) -> String { "\(path)[\(index)]" }
}
