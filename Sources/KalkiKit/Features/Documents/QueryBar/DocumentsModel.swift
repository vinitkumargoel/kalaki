import AppKit
import Combine
import Foundation
import MongoKitten

// MARK: - View mode (VIEW-1)

/// The three result renderings, switched by the segmented control and ⌘1–3. Per-tab persistent:
/// the value lives on ``DocumentsModel``, and the tab-content host keeps background tabs alive.
enum DocumentViewMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case table
    case json
    case tree

    var id: String { rawValue }

    var title: String {
        switch self {
        case .table: return "Table"
        case .json: return "JSON"
        case .tree: return "Tree"
        }
    }

    /// The registered app command whose shortcut selects this mode (⌘1 / ⌘2 / ⌘3).
    var command: AppCommand {
        switch self {
        case .table: return .viewTable
        case .json: return .viewJSON
        case .tree: return .viewTree
        }
    }

    /// The task that supplies this mode's content view, named in the honest not-installed state.
    var owningModule: String {
        switch self {
        case .table: return "Table view"
        case .json: return "JSON view"
        case .tree: return "Tree view"
        }
    }
}

// MARK: - Phase (STATE-2 / STATE-3)

/// Where a Documents tab is in the run/render cycle.
///
/// `running` carries the live elapsed time so the Cancel button can tick without a second
/// published property; ``DocumentsModel`` republishes it about ten times a second while a query
/// is in flight.
enum QueryPhase: Equatable {
    /// Nothing has run yet in this tab.
    case idle
    /// A run is in flight; `elapsedMS` ticks.
    case running(elapsedMS: Double)
    /// The last run succeeded — `DocumentsModel.page` holds the result.
    case loaded
    /// The last run failed (STATE-3). Parse failures never reach here: they are caught before
    /// the run and shown inline under the bar instead.
    case error(KalkiError)

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    var elapsedMS: Double? {
        if case .running(let value) = self { return value }
        return nil
    }

    var error: KalkiError? {
        if case .error(let error) = self { return error }
        return nil
    }
}

// MARK: - Document identity

/// Stable identity for a document inside the current page.
///
/// Backed by the canonical extended JSON of `_id`, so it survives a re-query, works for every
/// `_id` type (ObjectId, string, compound document, …) and can be compared without holding a
/// `Primitive`. Documents with no `_id` — possible in aggregation output — fall back to their
/// position in the page.
struct DocumentKey: Hashable, Sendable, CustomStringConvertible {
    let rawValue: String
    var description: String { rawValue }

    init(rawValue: String) { self.rawValue = rawValue }

    /// Key for `document`, or a positional key when it carries no `_id`.
    init(document: BSONDocument, index: Int) {
        if let identifier = document["_id"] {
            rawValue = BSONBridge.extendedJSON(value: identifier, flavor: .canonical, pretty: false)
        } else {
            rawValue = "#\(index)"
        }
    }
}

// MARK: - Column model (VIEW-2)

/// One table column: a top-level field plus the mono type hint shown in the header.
struct DocumentColumn: Identifiable, Hashable, Sendable {
    let field: String
    /// `oid`, `str`, `dec`, `[ ]`, `{ }`, `date`, `bool`, or `mixed` when the page disagrees.
    let typeHint: String
    var id: String { field }
}

// MARK: - Model

/// The per-tab state object for a Documents tab — the contract the table, JSON, tree and CRUD
/// modules all read.
///
/// # What lives here
///
/// * **Query text** (``draft``) and its validation (``issues``) — QRY-1/2/3.
/// * **Execution** (``run(resetSkip:)``, ``cancel()``) with cancellation, live elapsed time and
///   the separately-fired count — QRY-4.
/// * **Results** (``page``, ``count``, ``phase``) plus the derived ``columns``, ``documents``
///   and ``selection`` every result view renders from.
/// * **Paging** (``nextPage()``, ``previousPage()``) over `skip`.
/// * **History** (QRY-6) recording and replay, and the CTX-7 actions on the bar.
///
/// # What consumers do
///
/// A result view (T15 table, T16 JSON/tree) takes the model, reads `documents` / `columns` /
/// `selection` / `displaySettings`, and calls back into `applyHeaderSort`, `select`, `toggle` and
/// the paging methods. A mutation module (T17) calls `refreshAfterMutation()` after a write so
/// the page, the count and the sidebar all catch up.
///
/// Every value it publishes comes from a live `MongoSession` call — there is no fixture path
/// except ``installPreviewState(page:count:phase:)``, which only the snapshot harness and
/// `#Preview` blocks call.
@MainActor
final class DocumentsModel: ObservableObject, TabActions {

    // MARK: Identity

    let tabID: UUID
    let database: String
    let collection: String
    let session: MongoSession
    let profile: ConnectionProfile

    private let settings: SettingsStore
    private let history: HistoryStore
    private let toasts: ToastCenter
    private weak var actionHub: TabActionHub?
    private weak var coordinator: (any WorkspaceCoordinating)?
    /// Where an Explain request is left for the explain tab to pick up (T23).
    private let target: TabTarget

    var namespace: CollectionNamespace { CollectionNamespace(database: database, collection: collection) }
    var namespaceText: String { "\(database).\(collection)" }
    /// CONN-8: mutating surfaces in the result views check this before offering an action.
    var isReadOnly: Bool { profile.isReadOnly }
    /// SET-4 rendering rules, read fresh so a Settings change lands without a restart.
    var displaySettings: DisplaySettings { settings.displaySettings }

    // MARK: Published state

    /// The literal contents of the bar and the options panel (QRY-1/2).
    @Published var draft: QueryDraft {
        didSet {
            guard draft != oldValue else { return }
            issues = draft.issues
        }
    }

    /// Live validation of ``draft`` — recomputed on every keystroke (QRY-3).
    @Published private(set) var issues: [QueryField: QueryFieldIssue] = [:]

    /// QRY-2 options disclosure.
    @Published var optionsExpanded = false

    /// The spec of the most recent run (or the one about to run). Copy-as-mongosh, Explain and
    /// the history recorder all read this.
    @Published private(set) var spec: QuerySpec

    /// The current page of documents. `nil` until the first run finishes.
    ///
    /// Setting it drops the memoised column union — see ``columns``.
    @Published private(set) var page: QueryPage? {
        didSet { cachedColumns = nil }
    }

    /// Memoised result of ``columns``. Rebuilt lazily, once per page.
    private var cachedColumns: [DocumentColumn]?

    /// Total matching documents, fired separately from the page so a slow count never delays
    /// the first render (QRY-4).
    @Published private(set) var count: CountResult?

    @Published private(set) var phase: QueryPhase = .idle

    /// VIEW-1, per tab.
    @Published var viewMode: DocumentViewMode = .table

    /// Rows the user has selected, by ``DocumentKey`` (VIEW-2 multi-select, CRUD-4 targets).
    @Published var selection: Set<DocumentKey> = []

    /// Columns hidden through the header context menu (CTX-6). T15 owns the menu; the state
    /// lives here so it survives a re-query.
    @Published var hiddenColumns: Set<String> = []

    /// User-dragged column widths in points, keyed by field name (CTX-6 / VIEW-2).
    @Published var columnWidths: [String: CGFloat] = [:]

    /// Collection statistics behind the status bar (SHELL-3).
    @Published private(set) var collectionStats: CollectionStats?
    /// Why the statistics are missing, when they are (STATE-3 "stats unavailable").
    @Published private(set) var collectionStatsError: String?

    /// Set when the user clicks a parse error: the editor moves the caret here and clears it.
    @Published var caretRequest: Int?

    /// `true` while the ⌘Y history popover is showing.
    @Published var historyPresented = false

    /// The run currently in flight, if any. Cancelled on supersede and on tab close.
    private var runTask: Task<Void, Never>?
    private var countTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var statsTask: Task<Void, Never>?
    private var killTask: Task<Void, Never>?
    private var runStartedAt: Date?
    private var hasStarted = false

    // MARK: Init

    init(
        tabID: UUID,
        target: TabTarget,
        database: String,
        collection: String,
        session: MongoSession,
        profile: ConnectionProfile,
        actionHub: TabActionHub? = nil,
        coordinator: (any WorkspaceCoordinating)? = nil,
        settings: SettingsStore? = nil,
        history: HistoryStore? = nil,
        toasts: ToastCenter? = nil
    ) {
        let settings = settings ?? .shared
        let history = history ?? .shared
        let toasts = toasts ?? .shared
        self.tabID = tabID
        self.target = target
        self.database = database
        self.collection = collection
        self.session = session
        self.profile = profile
        self.actionHub = actionHub
        self.coordinator = coordinator
        self.settings = settings
        self.history = history
        self.toasts = toasts

        let draft = QueryDraft(
            defaultLimit: settings.defaultQueryLimit,
            defaultMaxTimeMS: settings.defaultMaxTimeMS,
            defaultSort: settings.defaultSort
        )
        self.draft = draft
        self.issues = draft.issues
        self.spec = (try? draft.makeSpec(database: database, collection: collection))
            ?? QuerySpec(db: database, coll: collection, limit: settings.defaultQueryLimit)
    }

    /// Convenience initialiser used by the tab-content registry.
    convenience init(context: TabContext) {
        self.init(
            tabID: context.tabID,
            target: context.target,
            database: context.target.database ?? "",
            collection: context.target.collection ?? "",
            session: context.session,
            profile: context.profile,
            actionHub: context.actions,
            coordinator: context.coordinator
        )
    }

    // MARK: Lifecycle

    /// Called once when the tab's view appears: attaches to the chrome and auto-runs `{ }`
    /// (task 5 — "auto-run initial `{}` query when a Documents tab opens").
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        actionHub?.attach(self, to: tabID)
        loadCollectionStats()
        run(resetSkip: true, recordHistory: true)
    }

    /// Cancels everything in flight. Called when the tab closes.
    func stop() {
        runTask?.cancel()
        countTask?.cancel()
        tickTask?.cancel()
        statsTask?.cancel()
        killTask?.cancel()
        runTask = nil
        countTask = nil
        tickTask = nil
        statsTask = nil
        killTask = nil
    }

    // MARK: - Execution (QRY-4)

    /// Runs the current draft.
    ///
    /// - Parameters:
    ///   - resetSkip: `true` sends the user back to page 1 (a new filter), `false` keeps the
    ///     current window (paging, refresh, re-run).
    ///   - recordHistory: `false` for paging and for post-mutation refreshes, which are not new
    ///     queries and must not fill the QRY-6 history.
    func run(resetSkip: Bool = true, recordHistory: Bool = true) {
        if resetSkip, draft.skipText != "0" {
            draft.skipText = "0"
        }

        let built: QuerySpec
        do {
            built = try draft.makeSpec(database: database, collection: collection)
        } catch let error as QueryDraftError {
            // QRY-3: an unparseable draft is reported inline, never sent to the server.
            if let field = error.field, field != .filter {
                optionsExpanded = true
            }
            caretRequest = error.issue.position
            return
        } catch {
            caretRequest = nil
            return
        }

        runTask?.cancel()
        countTask?.cancel()
        spec = built
        let previousSelection = selection
        beginTicking()

        let session = self.session
        let strategy = settings.countStrategy
        let budget = settings.exactCountBudgetMS
        let filterText = draft.filterText
        let options = draft.optionsSnapshot

        runTask = Task { [weak self] in
            do {
                let page = try await session.runQuery(built)
                guard let self, !Task.isCancelled else { return }
                self.finishRun(
                    page: page,
                    previousSelection: previousSelection,
                    filterText: filterText,
                    options: options,
                    recordHistory: recordHistory
                )
                self.startCount(spec: built, strategy: strategy, budget: budget)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.failRun(MongoErrorClassifier.classify(error))
            }
        }
    }

    /// ⌘R / toolbar ⟳ — re-runs without touching the page window.
    func rerun() { run(resetSkip: false, recordHistory: false) }

    /// QRY-4 Cancel. Stops the client-side wait immediately and, when the profile may write,
    /// asks the server to kill the operation it started so a long scan does not keep burning
    /// server CPU after the user gave up.
    func cancel() {
        guard phase.isRunning else { return }
        let elapsedSeconds = (phase.elapsedMS ?? 0) / 1_000
        runTask?.cancel()
        countTask?.cancel()
        runTask = nil
        countTask = nil
        endTicking()
        phase = .idle
        if !profile.isReadOnly {
            killServerOperations(olderThanSeconds: elapsedSeconds + 2)
        }
    }

    /// Retry from the results-area error banner (STATE-3).
    func retry() { run(resetSkip: false, recordHistory: false) }

    /// Re-reads the current page and the count after a mutation elsewhere (CRUD-6 / NAV-5).
    func refreshAfterMutation() {
        run(resetSkip: false, recordHistory: false)
        loadCollectionStats(force: true)
        coordinator?.refreshCollections(connectionID: profile.id, database: database)
    }

    private func finishRun(
        page: QueryPage,
        previousSelection: Set<DocumentKey>,
        filterText: String,
        options: QueryOptionsSnapshot,
        recordHistory: Bool
    ) {
        endTicking()
        self.page = page
        phase = .loaded
        // "Keeps selection when possible": rows that are still on screen stay selected.
        let visible = Set(page.docs.enumerated().map { DocumentKey(document: $0.element, index: $0.offset) })
        selection = previousSelection.intersection(visible)

        if recordHistory {
            history.record(
                QueryHistoryEntry(
                    namespace: namespace,
                    filterText: filterText,
                    options: options,
                    durationMS: page.executionMS,
                    resultCount: page.docs.count,
                    profileID: profile.id
                )
            )
        }
        actionHub?.synchronize(tab: tabID)
    }

    private func failRun(_ error: KalkiError) {
        endTicking()
        guard error != .cancelled else {
            phase = .idle
            return
        }
        phase = .error(error)
        count = nil
        actionHub?.synchronize(tab: tabID)
    }

    /// QRY-4: the count is a separate call so the first page renders without waiting for it.
    private func startCount(spec: QuerySpec, strategy: CountStrategySetting, budget: Int) {
        count = nil
        let session = self.session
        countTask = Task { [weak self] in
            do {
                let result = try await QueryCountService.count(
                    session: session,
                    spec: spec,
                    strategy: strategy,
                    budgetMS: budget
                )
                guard let self, !Task.isCancelled else { return }
                self.count = result
                self.actionHub?.synchronize(tab: self.tabID)
            } catch {
                guard let self, !Task.isCancelled else { return }
                let kalki = MongoErrorClassifier.classify(error)
                guard kalki != .cancelled else { return }
                // The page is already on screen; a failed count is a warning, not a page error.
                self.toasts.warning("Could not count \(self.namespaceText): \(kalki.localizedDescription)")
            }
        }
    }

    // MARK: Elapsed timer

    private func beginTicking() {
        runStartedAt = Date()
        phase = .running(elapsedMS: 0)
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard let self, !Task.isCancelled, let started = self.runStartedAt else { return }
                guard self.phase.isRunning else { return }
                self.phase = .running(elapsedMS: Date().timeIntervalSince(started) * 1_000)
            }
        }
    }

    private func endTicking() {
        tickTask?.cancel()
        tickTask = nil
        runStartedAt = nil
    }

    // MARK: Server-side cancellation

    /// `currentOp.op` values a find can appear under. Kills are limited to these so a cancel can
    /// never take down someone else's write on the same collection.
    private static let readOperations: Set<String> = ["query", "getmore", "command"]

    /// Kills the server operations this connection started on this namespace.
    ///
    /// Two things make this less obvious than it looks.
    ///
    /// 1. It runs on a **second, short-lived connection**, not on `session`. The driver
    ///    multiplexes a host onto one connection, so `currentOp` and `killOp` issued on the tab's
    ///    own session would queue behind the very scan they are meant to stop and only arrive
    ///    once it finished — a no-op with extra steps. A private session is closed again as soon
    ///    as the kill is done.
    /// 2. Identification is by namespace + read operation + age, narrowed by `appName` **when the
    ///    server reports one**: `currentOp` carries no client-supplied query id, and a
    ///    `$currentOp` row frequently has no `appName` even though the client sent one in its
    ///    handshake. Requiring a match would therefore kill nothing at all, so an absent
    ///    `appName` is treated as "unknown, still a candidate". The consequence is that a read
    ///    another Kalki tab started on the *same* collection inside the same few seconds can also
    ///    be killed — that is the closest MongoDB lets a client get, and it is strictly better
    ///    than leaving a cancelled million-document scan burning server CPU.
    private func killServerOperations(olderThanSeconds ceiling: Double) {
        let target = profile.mongoTarget
        let secret = SecretsStore.shared.secret(profileID: profile.id)
        let namespace = namespaceText
        let appName = target.applicationName
        killTask = Task { [weak self] in
            let killer = MongoSession(target: target, secret: secret)
            defer { Task { await killer.disconnect() } }
            do {
                let operations = try await killer.currentOps().filter {
                    $0.namespace == namespace
                        && ($0.appName == nil || $0.appName == appName)
                        && Self.readOperations.contains($0.operation)
                        && $0.runningSeconds <= ceiling
                }
                for operation in operations {
                    try await killer.killOp(operation.opid)
                }
            } catch {
                let kalki = MongoErrorClassifier.classify(error)
                guard kalki != .cancelled else { return }
                // CONN-8 counts `killOp` as a mutation, so a read-only profile refuses it. That
                // is the designed behaviour, not a failure — say so plainly instead of implying
                // something went wrong.
                if kalki == .readOnlyProfile {
                    self?.toasts.warning(
                        "Query cancelled in Kalki. This connection is read-only, so the server "
                            + "operation was left to finish on its own."
                    )
                    return
                }
                self?.toasts.warning(
                    "Query cancelled in Kalki, but the server operation could not be stopped: "
                        + kalki.localizedDescription
                )
            }
        }
    }

    // MARK: - Paging (QRY-4)

    var pageSkip: Int { page?.page.skip ?? spec.skip }
    var pageLimit: Int { page?.page.limit ?? spec.limit }

    var canGoPreviousPage: Bool { !phase.isRunning && pageSkip > 0 }

    var canGoNextPage: Bool {
        guard !phase.isRunning, let page else { return false }
        if let count, !count.isEstimate {
            return Int64(page.page.skip + page.docs.count) < count.value
        }
        return page.mayHaveMore
    }

    func nextPage() {
        guard canGoNextPage else { return }
        draft.skipText = String(pageSkip + pageLimit)
        run(resetSkip: false, recordHistory: false)
    }

    func previousPage() {
        guard canGoPreviousPage else { return }
        draft.skipText = String(max(0, pageSkip - pageLimit))
        run(resetSkip: false, recordHistory: false)
    }

    // MARK: - Filter helpers

    /// CTX-7 "Clear Filter" / the STATE-1 empty-result CTA.
    func clearFilter() {
        draft.filterText = QueryDraft.seededFilter
        run(resetSkip: true, recordHistory: true)
    }

    /// VIEW-2: clicking a table header cycles ▲ → ▼ → unsorted and re-runs server-side.
    func applyHeaderSort(field: String) {
        switch draft.sortDirection(for: field) {
        case .some(1): draft.setSort(field: field, direction: -1)
        case .some: draft.setSort(field: field, direction: nil)
        default: draft.setSort(field: field, direction: 1)
        }
        run(resetSkip: true, recordHistory: true)
    }

    func sortDirection(for field: String) -> Int? { draft.sortDirection(for: field) }

    // MARK: - Results

    var documents: [BSONDocument] { page?.docs ?? [] }

    var isEmptyResult: Bool { phase == .loaded && documents.isEmpty }

    /// Which of the three STATE-1 zero-row states the results area is in.
    ///
    /// The PRD keeps "empty collection" and "query returned 0" apart on purpose: they need
    /// different copy and different CTAs, and offering **Clear filter** when there is no filter
    /// to clear is a dead control.
    enum EmptyResultKind: Equatable {
        /// No filter, first page — the collection itself holds no documents (CTA Insert/Import).
        case emptyCollection
        /// The filter matched something, but `skip` walked past the last page (CTA First page).
        case pastLastPage
        /// A real filter matched nothing (CTA Clear filter).
        case noMatches
    }

    /// `true` when the query that produced the current page narrowed nothing: an empty filter and
    /// no `$`-anything. `limit` and `projection` cannot remove rows, so they are not consulted.
    var isUnfiltered: Bool { (spec.filter ?? BSONDocument()).isEmpty }

    var emptyResultKind: EmptyResultKind {
        if !isUnfiltered { return .noMatches }
        return pageSkip > 0 ? .pastLastPage : .emptyCollection
    }

    /// The STATE-1 empty-collection CTA, when the editing module is installed and the connection
    /// can be written to. `nil` means the CTA must not be offered at all.
    var canInsertDocument: Bool { !isReadOnly && DocumentBulkIntegration.insert != nil }

    func requestInsert() { DocumentBulkIntegration.insert?(tabID) }

    /// CTX-3 "Import…" reached from the empty-collection state.
    var canImportDocuments: Bool { !isReadOnly && WorkspaceIntegration.importCollection != nil }

    func requestImport() { WorkspaceIntegration.importCollection?(target) }

    /// Returns the paging cursor to the first page — the CTA on ``EmptyResultKind/pastLastPage``.
    func goToFirstPage() {
        draft.skipText = "0"
        run(resetSkip: false, recordHistory: false)
    }

    /// Columns for the current page: `_id` first, then by first appearance (VIEW-2).
    ///
    /// Memoised per page. The derivation walks every field of every document on the page — on a
    /// 200 × 200 page that is 40 000 `Primitive` reads — and SwiftUI reads this property on
    /// every body evaluation of the table, i.e. on every scroll frame. Recomputing it there cost
    /// ~110 ms per frame (measured, `PerformanceTests.testTableScrollFrameBudget`), which is
    /// seven times the 60 fps budget on its own. The cache is dropped whenever ``page`` changes,
    /// which is the only thing the union depends on.
    var columns: [DocumentColumn] {
        if let cachedColumns { return cachedColumns }
        let built = DocumentsModel.columns(for: documents)
        cachedColumns = built
        return built
    }

    /// The column derivation, exposed statically so it is unit-testable without a session.
    static func columns(for documents: [BSONDocument]) -> [DocumentColumn] {
        var order: [String] = []
        var types: [String: String] = [:]
        for document in documents {
            for pair in document.pairs {
                if types[pair.key] == nil {
                    order.append(pair.key)
                    types[pair.key] = BSONBridge.typeName(pair.value)
                } else if types[pair.key] != BSONBridge.typeName(pair.value), !(pair.value is Null) {
                    if types[pair.key] == "null" {
                        types[pair.key] = BSONBridge.typeName(pair.value)
                    } else {
                        types[pair.key] = "mixed"
                    }
                }
            }
        }
        if let index = order.firstIndex(of: "_id"), index != 0 {
            order.remove(at: index)
            order.insert("_id", at: 0)
        }
        return order.map { DocumentColumn(field: $0, typeHint: types[$0] ?? "?") }
    }

    /// Columns the table should actually draw (CTX-6 hide/show).
    var visibleColumns: [DocumentColumn] { columns.filter { !hiddenColumns.contains($0.field) } }

    func key(for document: BSONDocument, index: Int) -> DocumentKey {
        DocumentKey(document: document, index: index)
    }

    /// The documents currently selected, in page order.
    var selectedDocuments: [BSONDocument] {
        documents.enumerated()
            .filter { selection.contains(DocumentKey(document: $0.element, index: $0.offset)) }
            .map(\.element)
    }

    // MARK: - Status text (SHELL-3)

    /// `1–50 of ~1,248,003 · 24 ms` — the mono line on the right of the results header.
    var resultRangeText: String? {
        guard let page else { return nil }
        let duration = "\(Int(page.executionMS.rounded())) ms"
        guard !page.docs.isEmpty else { return "0 of 0 · \(duration)" }
        let first = page.page.skip + 1
        let last = page.page.skip + page.docs.count
        let total = count?.displayText ?? "…"
        return "\(ShortCount.exact(Int64(first)))–\(ShortCount.exact(Int64(last))) of \(total) · \(duration)"
    }

    /// SHELL-3 right-hand status text: collection facts plus the current result window.
    var tabStatusText: String? {
        var parts: [String] = []
        if let stats = collectionStats {
            parts.append(QueryCountService.statusText(collection: collection, stats: stats))
        } else if let collectionStatsError {
            parts.append("\(collection) · stats unavailable — \(collectionStatsError)")
        }
        if let resultRangeText { parts.append(resultRangeText) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: - TabActions (SHELL-1)

    func supportedTabActions() -> Set<TabAction> { [.refresh] }

    func performTabAction(_ action: TabAction) {
        switch action {
        case .refresh:
            rerun()
            loadCollectionStats(force: true)
        case .insert, .export, .importData:
            // Supplied by the document-editing and import/export modules, not by the query bar.
            break
        }
    }

    // MARK: - Collection stats

    func loadCollectionStats(force: Bool = false) {
        if collectionStats != nil, !force { return }
        statsTask?.cancel()
        let session = self.session
        let database = self.database
        let collection = self.collection
        statsTask = Task { [weak self] in
            do {
                let stats = try await QueryCountService.collectionStats(
                    session: session,
                    db: database,
                    coll: collection
                )
                guard let self, !Task.isCancelled else { return }
                self.collectionStats = stats
                self.collectionStatsError = nil
                self.actionHub?.synchronize(tab: self.tabID)
            } catch {
                guard let self, !Task.isCancelled else { return }
                let kalki = MongoErrorClassifier.classify(error)
                guard kalki != .cancelled else { return }
                self.collectionStats = nil
                self.collectionStatsError = kalki.localizedDescription
                self.actionHub?.synchronize(tab: self.tabID)
            }
        }
    }

    // MARK: - CTX-7

    /// `db.orders.find({ … }).sort({ … }).limit(50)` for the current draft.
    var mongoshCommand: String {
        let current = (try? draft.makeSpec(database: database, collection: collection)) ?? spec
        return BSONBridge.mongoshCommand(for: current)
    }

    /// CTX-7 "Copy as mongosh Command" (QRY-7).
    func copyMongoshCommand() {
        Pasteboard.copy(mongoshCommand)
        toasts.success("Copied the mongosh command.")
    }

    // MARK: - Export to language (GAPS §3)

    /// The find exactly as ``run(resetSkip:recordHistory:)`` would send it right now: filter,
    /// projection, sort, skip, limit, collation and `maxTimeMS`, straight out of the draft.
    ///
    /// The draft rather than ``spec`` because paging, header sorting and Clear Filter all write
    /// back into the draft — reading the last executed spec would export the query the user had
    /// before their most recent edit, and reading the draft is exactly what "Copy as mongosh"
    /// already does.
    var codeExportSpec: QuerySpec? {
        // Not a swallowed failure: the throw and the `nil` land on the same surface —
        // `codeExportBlockedReason`, which is already the tooltip on every disabled control.
        guard codeExportBlockedReason == nil else { return nil }
        return try? draft.makeSpec(database: database, collection: collection)
    }

    /// `nil` when there is something to export, otherwise the reason — the disabled tooltip.
    var codeExportBlockedReason: String? {
        guard let (field, issue) = draft.firstIssue() else { return nil }
        return field == .filter
            ? "The filter does not parse: \(issue.displayText)"
            : "\(field.label) — \(issue.displayText)"
    }

    var canExportCode: Bool { codeExportSpec != nil }

    /// What this tab publishes to the palette and to the CTX-7 menu.
    var codeExportOffer: CodeExportOffer {
        let spec = codeExportSpec
        return CodeExportOffer(
            kind: .find,
            namespace: namespaceText,
            profile: profile,
            source: spec.map { .find($0) },
            blockedReason: spec == nil
                ? (codeExportBlockedReason ?? "This query cannot be built right now.")
                : nil,
            toasts: toasts
        )
    }

    /// CTX-7 "Export to Language…".
    func exportToLanguage() { codeExportOffer.present() }

    /// STATE-3 "Copy error" on the results banner.
    func copyError() {
        guard let error = phase.error else { return }
        Pasteboard.copy("\(namespaceText)\n\(mongoshCommand)\n\(error.localizedDescription)")
        toasts.success("Copied the error details.")
    }

    // MARK: - History and saved queries (QRY-6)

    /// The ten most recent runs against this collection, for the CTX-7 History submenu.
    var recentHistory: [QueryHistoryEntry] { Array(history.entries(for: namespace).prefix(10)) }

    /// Every history entry for this collection, for the ⌘Y popover.
    var collectionHistory: [QueryHistoryEntry] { history.entries(for: namespace) }

    var savedQueries: [SavedQuery] { history.savedQueries(for: namespace) }

    /// Re-runs a history entry (QRY-6 "re-run on click").
    func apply(_ entry: QueryHistoryEntry) {
        draft.apply(filterText: entry.filterText, options: entry.options)
        historyPresented = false
        run(resetSkip: false, recordHistory: true)
    }

    /// Loads and runs a saved query.
    func apply(_ saved: SavedQuery) {
        draft.apply(filterText: saved.filterText, options: saved.options)
        historyPresented = false
        run(resetSkip: false, recordHistory: true)
    }

    /// CTX-7 "Save Query…" and the history popover's pin action.
    func saveCurrentQuery(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        history.upsertSavedQuery(
            SavedQuery(
                name: trimmed,
                namespace: namespace,
                filterText: draft.filterText,
                options: draft.optionsSnapshot
            )
        )
        toasts.success("Saved “\(trimmed)”.")
    }

    /// Pins an existing history entry under a name.
    func pin(_ entry: QueryHistoryEntry, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        history.pin(entry, name: trimmed)
        toasts.success("Saved “\(trimmed)”.")
    }

    func removeSavedQuery(id: UUID) { history.removeSavedQuery(id: id) }

    func clearHistory() {
        history.clearHistory(for: namespace)
        toasts.success("Cleared the query history for \(namespaceText).")
    }

    // MARK: - Explain (QRY-2 options panel → EXPLAIN-1)

    /// `true` once the explain module registers its tab; the button is disabled before that.
    var canExplain: Bool { TabContentRegistry.isRegistered(.explain) }

    /// Hands the current spec to the explain tab and opens it.
    func explain() {
        guard canExplain else { return }
        let current = (try? draft.makeSpec(database: database, collection: collection)) ?? spec
        QueryExplainHandoff.shared.stage(current, for: target)
        coordinator?.openTab(kind: .explain, target: target, inNewTab: false)
    }

    // MARK: - Verification seam

    /// Installs a fixed result state so a snapshot case can render a loaded/error/empty screen
    /// without a server (`ImageRenderer` is synchronous and cannot await one).
    ///
    /// Never called from app code: the app's page only ever arrives through ``run(resetSkip:recordHistory:)``.
    func installPreviewState(
        page: QueryPage?,
        count: CountResult? = nil,
        phase: QueryPhase = .loaded,
        stats: CollectionStats? = nil,
        specFromDraft: Bool = true
    ) {
        hasStarted = true
        self.page = page
        self.count = count
        self.phase = phase
        self.collectionStats = stats
        // `spec` is what the *last run* was built from, and `emptyResultKind` reads it to tell
        // "this collection is empty" apart from "your filter matched nothing". Without this the
        // seam left `spec` on the constructor default, so every installed zero-row state rendered
        // as the empty-collection one no matter what the draft said.
        if specFromDraft, let built = try? draft.makeSpec(database: database, collection: collection) {
            self.spec = built
        }
    }
}

// MARK: - Pasteboard

/// The one place feature code writes to the general pasteboard, so copy behaviour (and the
/// accompanying toast) cannot drift between surfaces.
enum Pasteboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

// MARK: - Explain handoff

/// Where the query bar leaves a ``QuerySpec`` for the explain tab (EXPLAIN-1).
///
/// A tiny hand-off box rather than a direct call, because the explain module is a separate tab
/// kind that may not be installed: the query bar stages a spec and opens the tab; the explain
/// view takes it when it appears. If nothing takes it, the entry is simply replaced next time.
@MainActor
final class QueryExplainHandoff {

    static let shared = QueryExplainHandoff()

    private var staged: [TabTarget: QuerySpec] = [:]

    init() {}

    func stage(_ spec: QuerySpec, for target: TabTarget) {
        staged[target.normalised(for: .explain)] = spec
    }

    /// Consumes the staged spec for `target`, if there is one.
    func take(for target: TabTarget) -> QuerySpec? {
        staged.removeValue(forKey: target.normalised(for: .explain))
    }

    func peek(for target: TabTarget) -> QuerySpec? {
        staged[target.normalised(for: .explain)]
    }
}
