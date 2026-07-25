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

// MARK: - Sizing cancellation

/// A cancellation flag `Task.detached` can actually observe.
///
/// Cancelling an unstructured `Task` only flips that task's own flag; a `Task.detached { … }`
/// launched from inside it has no parent, so it never sees that cancellation and runs to
/// completion regardless. This is the channel that crosses that boundary: `remeasureColumns` (or
/// `detach`) sets it directly, and the detached closure's `isCancelled` argument reads it back,
/// so a stale measurement pass actually stops mid-row instead of merely having its result thrown
/// away once it finishes.
private final class SizingCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flagged = false

    func cancel() {
        lock.lock()
        flagged = true
        lock.unlock()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flagged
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

    /// Content-derived column widths (visual.html §3.1), recomputed once per page. Empty until
    /// the first measurement lands, which is why ``width(for:)`` still has a type default behind
    /// it rather than a placeholder.
    @Published private(set) var measuredWidths: [String: CGFloat] = [:]

    // MARK: Internals

    /// Cell render cache — see ``TableCellCache``.
    let cache = TableCellCache()

    /// Shift-click anchor.
    private var anchorIndex: Int?
    private var subscriptions: Set<AnyCancellable> = []
    private var didAttach = false

    /// The in-flight background measurement, if the page was too big to size inline.
    private var sizingTask: Task<Void, Never>?

    /// The cancellation signal for whatever is currently running inside `sizingTask`.
    ///
    /// `Task.detached` — used below so the 40 000-cell pass never blocks the main actor — starts
    /// an unstructured top-level task with no parent link, so cancelling the outer `sizingTask`
    /// never reaches it: the detached task's own `Task.isCancelled` reads its own, never-cancelled
    /// state. This flag is the only channel that actually crosses that boundary; `remeasureColumns`
    /// flips it before starting a new pass, and the detached closure polls it directly instead of
    /// asking the concurrency runtime.
    private var sizingCancellation: SizingCancellationFlag?

    /// Memoised footer aggregate, keyed by the column it sums and the page it sums over. The
    /// footer is read once per body evaluation, i.e. once per scroll frame, and re-summing 200
    /// rows at 60 fps to print a number that cannot have changed is exactly the kind of work
    /// VIEW-6 exists to forbid.
    private var aggregateMemo: (field: String, rows: Int, value: TableFooterSummary.Aggregate?)?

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

        // SET-4 changes (date style, ObjectId style, preview cap…) change every cell — and with
        // it every cell's width, so the sizing pass has to run again too.
        settings.objectWillChange
            .sink { [weak self] _ in
                self?.cache.invalidate()
                self?.aggregateMemo = nil
                self?.remeasureColumns()
            }
            .store(in: &subscriptions)
    }

    func detach() {
        sizingTask?.cancel()
        sizingCancellation?.cancel()
        sizingTask = nil
        sizingCancellation = nil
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
        aggregateMemo = nil
        remeasureColumns()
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

    /// The width a column is drawn at, in falling order of authority:
    ///
    /// 1. what the user dragged or autosized it to, restored from disk (CTX-6);
    /// 2. what its content measures (visual.html §3.1);
    /// 3. the per-type default, which is all there is before the first page lands.
    func width(for column: DocumentColumn) -> CGFloat {
        if let explicit = model.columnWidths[column.field] { return explicit }
        if let measured = measuredWidths[column.field] { return measured }
        return TableColumnWidths.standardWidth(for: column)
    }

    // MARK: - Content-aware sizing (visual.html §3.1)

    /// Re-derives every column's width from the page.
    ///
    /// Called on a page change and on a SET-4 display change — **never** from a render pass, a
    /// scroll or a resize. The grid reads ``width(for:)`` once per column per frame and that read
    /// is a dictionary lookup; the measurement behind it happens once per page, which is the
    /// whole reason a 1.2 M-document collection can be scrolled at 60 fps.
    ///
    /// Small pages are measured inline. That is not laziness: `attach()` → `apply(page:)` →
    /// render has no run loop in it, so a snapshot or a self-test would otherwise photograph the
    /// type defaults and prove nothing. A design-1a orders page is 108 cells and costs
    /// microseconds; the shapes that are genuinely expensive — the 200-column ones — go to a
    /// detached task and land a frame later.
    private func remeasureColumns() {
        sizingTask?.cancel()
        sizingCancellation?.cancel()
        sizingTask = nil
        sizingCancellation = nil

        let columns = orderedColumns
        let documents = model.page?.docs ?? []
        guard !columns.isEmpty else {
            measuredWidths = [:]
            return
        }

        let ruler = makeRuler(for: columns)
        let settings = model.displaySettings

        if TableColumnSizer.fitsSynchronousBudget(rows: documents.count, columns: columns.count) {
            measuredWidths = TableColumnSizer.widths(
                documents: documents,
                columns: columns,
                settings: settings,
                ruler: ruler
            ) ?? [:]
            return
        }

        // `Task` inside a `@MainActor` method inherits the main actor, so the assignment below is
        // already back on it; only the measurement itself is detached.
        let cancellation = SizingCancellationFlag()
        sizingCancellation = cancellation
        sizingTask = Task { [weak self] in
            let measured = await Task.detached(priority: .userInitiated) {
                TableColumnSizer.widths(
                    documents: documents,
                    columns: columns,
                    settings: settings,
                    ruler: ruler,
                    // `Task.detached` has no parent, so `Task.isCancelled` in here would read the
                    // detached task's own state — never cancelled from outside. `cancellation` is
                    // flipped directly by `remeasureColumns`/`detach`, so a page landing (or a
                    // settings change) while this pass is still running actually stops it inside
                    // the row loop, rather than merely discarding its result after a full pass.
                    isCancelled: { cancellation.isCancelled }
                )
            }.value
            // A newer page cancelled us: its widths are the ones that belong to the grid on
            // screen, and applying ours would size it against documents it is no longer showing.
            guard !cancellation.isCancelled, let measured else { return }
            self?.measuredWidths = measured
        }
    }

    /// Waits for any in-flight background measurement.
    ///
    /// Self-tests only. The app never needs it — the grid renders at the type default for one
    /// frame and then re-lays out — but a test that asserts a measured width has to know the
    /// measurement has landed rather than sleep and hope.
    func waitForColumnSizing() async {
        await sizingTask?.value
    }

    /// A handle onto the cancellation flag driving the in-flight background measurement.
    ///
    /// Self-tests only, and deliberately opaque outside this file (only ``isCancelled`` is
    /// visible): it exists so a test can prove that starting a new pass actually flips the flag
    /// the *previous* pass's `Task.detached` closure polls, rather than only the outer wrapper
    /// `Task` — which `Task.detached` does not inherit cancellation from, the exact gap this type
    /// was introduced to close.
    struct SizingCancellationTokenForTesting {
        fileprivate let flag: SizingCancellationFlag
        var isCancelled: Bool { flag.isCancelled }
    }

    /// Self-tests only. `nil` when no background measurement is in flight (the page fit the
    /// synchronous budget, or nothing has been measured yet).
    var sizingCancellationTokenForTesting: SizingCancellationTokenForTesting? {
        sizingCancellation.map(SizingCancellationTokenForTesting.init)
    }

    /// Measures the fonts once, on the main thread, so the background pass never touches AppKit.
    private func makeRuler(for columns: [DocumentColumn]) -> TableTextRuler {
        let data = dataFont()
        let headerFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
        let hintFont = NSFont.monospacedSystemFont(ofSize: TableMetrics.typeHintSize, weight: .regular)

        // Ten digits divided by ten, rather than one character, so a font whose advance is
        // fractional rounds off across the sample instead of once per character.
        let advance = measure("0123456789", font: data) / 10

        // The chip is `{…}` plus its own horizontal padding plus the gap to the preview text.
        let chipWidth = measure("{…}", font: NSFont.monospacedSystemFont(ofSize: TableMetrics.chipSize, weight: .regular))
            + 2 * Theme.step1
            + Theme.stepChip

        // Every header reserves room for the sort arrow whether or not it is sorted, so sorting a
        // column cannot re-flow the grid — or, worse, push its type chip out of the cell.
        let sortRoom = measure("▾", font: hintFont) + TableMetrics.headerNameTypeGap

        var headers: [String: CGFloat] = [:]
        headers.reserveCapacity(columns.count)
        for column in columns {
            headers[column.field] = measure(column.field, font: headerFont)
                + TableMetrics.headerNameTypeGap
                + measure(column.typeHint, font: hintFont)
                + sortRoom
                + TableMetrics.cellTrailingPadding
        }

        return TableTextRuler(advance: advance, chipWidth: chipWidth, headerWidths: headers)
    }

    /// The face the grid actually draws values in (SET-2), so the measurement matches the render.
    private func dataFont() -> NSFont {
        if let name = ThemeSettings.dataFontName, !name.isEmpty,
           let custom = NSFont(name: name, size: ThemeSettings.dataFontSize) {
            return custom
        }
        return NSFont.monospacedSystemFont(ofSize: ThemeSettings.dataFontSize, weight: .regular)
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
        let font = dataFont()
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

    // MARK: - Footer (visual.html §3)

    /// The column the footer totals: the focused one when it is numeric, otherwise the page's
    /// first numeric column.
    ///
    /// The fallback is what makes the footer useful without a click — design 1a's own footer
    /// reads `sum total 1,896.34` with the selection sitting on `status` — and clicking a numeric
    /// cell retargets it, which is the "focused numeric column" §3.1 asks for.
    var aggregateField: String? {
        if let focused = focusedCell?.field,
           let column = visibleColumns.first(where: { $0.field == focused }),
           TableColumnWidths.isNumeric(column.typeHint) {
            return focused
        }
        return visibleColumns.first { TableColumnWidths.isNumeric($0.typeHint) }?.field
    }

    /// Row count, aggregate and page position — see ``TableFooterSummary``.
    var footerSummary: TableFooterSummary {
        TableFooterSummary(
            rowCountText: TableFooterMath.rowCountText(rows.count),
            aggregate: cachedAggregate(),
            positionText: TableFooterMath.positionText(
                skip: model.pageSkip,
                limit: model.pageLimit,
                rowsOnPage: rows.count,
                hasMore: model.canGoNextPage
            )
        )
    }

    private func cachedAggregate() -> TableFooterSummary.Aggregate? {
        guard let field = aggregateField else { return nil }
        if let aggregateMemo, aggregateMemo.field == field, aggregateMemo.rows == rows.count {
            return aggregateMemo.value
        }
        let value = TableFooterMath.aggregate(rows.map(\.document), field: field)
        aggregateMemo = (field, rows.count, value)
        return value
    }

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
