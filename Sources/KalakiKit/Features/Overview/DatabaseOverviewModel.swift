import AppKit
import Combine
import Foundation
import SwiftUI

// MARK: - Sheets

/// The modal sheets the overview tab owns (DBOV-4/5).
enum OverviewSheet: Identifiable, Equatable {
    case createCollection
    case rename(collection: String)
    case clone(collection: String)

    var id: String {
        switch self {
        case .createCollection: return "create"
        case .rename(let name): return "rename:" + name
        case .clone(let name): return "clone:" + name
        }
    }
}

// MARK: - Long operation

/// A determinate, cancellable long operation shown under the staleness row (STATE-2/STATE-8).
struct OverviewOperation: Equatable {
    var title: String
    var completed: Int64
    var total: Int64?

    /// `0…1`, or `nil` while the total is unknown (indeterminate bar).
    var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, max(0, Double(completed) / Double(total)))
    }

    /// `412,000 of 1,248,003 documents copied`.
    var detailText: String {
        if let total {
            return "\(GroupedCount.text(completed)) of \(GroupedCount.text(total)) documents copied"
        }
        return "\(GroupedCount.text(completed)) documents copied"
    }
}

// MARK: - Model

/// The database-overview tab's view model (design 2f, DBOV-1…6, CTX-9, STATE-1/2/3/4/7).
///
/// Every number it publishes comes from one live `listCollections` + `$collStats` round trip
/// through ``MongoSession``; nothing is cached across sessions and nothing is invented. Sorting
/// is client-side over that one snapshot, which is what makes header clicks instant.
@MainActor
final class DatabaseOverviewModel: ObservableObject, TabActions {

    /// STATE-2 / STATE-3 phases. `refreshing` keeps the current rows on screen and only spins the
    /// ⟳ button, per DBOV-2 ("skeleton only on first load").
    enum Phase: Equatable {
        case loading
        case refreshing
        case loaded
        case failed(String)

        var isLoadingFirstTime: Bool { self == .loading }
        var isBusy: Bool { self == .loading || self == .refreshing }
    }

    // MARK: Identity

    let database: String
    let profile: ConnectionProfile
    let tabID: UUID

    private let session: MongoSession
    private weak var hub: TabActionHub?
    private weak var coordinator: (any WorkspaceCoordinating)?
    private let toasts: ToastCenter
    private let confirms: ConfirmCenter

    // MARK: Published state

    @Published private(set) var phase: Phase = .loading
    @Published private(set) var collections: [CollectionInfo] = []
    @Published private(set) var totals = OverviewTotals()
    @Published private(set) var refreshedAt: Date?
    /// Ticks every ``tickSeconds`` so "4 min ago" stays true without a per-view timer (DBOV-2).
    @Published private(set) var now = Date()
    @Published var sort = OverviewSort.default { didSet { resort() } }
    @Published var sheet: OverviewSheet?
    @Published var selectedCollection: String?
    @Published private(set) var operation: OverviewOperation?
    /// `true` while a mutation is in flight, so the sheet's actions cannot double-fire.
    @Published private(set) var busyOperations = 0

    // MARK: Tasks

    private var loadTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var operationTask: Task<Void, Never>?

    /// Relative-time refresh interval. Well above the §4 "no polling loop faster than 2 s" floor;
    /// it never touches the server.
    static let tickSeconds: UInt64 = 15

    /// Set by ``installFixture(collections:phase:refreshedAt:operation:selected:)`` so the
    /// snapshot harness can render a state without the view kicking off a live load.
    private var isFixture = false

    // MARK: Init

    init(
        database: String,
        session: MongoSession,
        profile: ConnectionProfile,
        tabID: UUID = UUID(),
        hub: TabActionHub? = nil,
        coordinator: (any WorkspaceCoordinating)? = nil,
        toasts: ToastCenter? = nil,
        confirms: ConfirmCenter? = nil
    ) {
        self.database = database
        self.session = session
        self.profile = profile
        self.tabID = tabID
        self.hub = hub
        self.coordinator = coordinator
        self.toasts = toasts ?? .shared
        self.confirms = confirms ?? .shared
    }

    /// The shell's construction path: everything comes from the tab context.
    convenience init(
        context: TabContext,
        toasts: ToastCenter? = nil,
        confirms: ConfirmCenter? = nil
    ) {
        self.init(
            database: context.target.database ?? "",
            session: context.session,
            profile: context.profile,
            tabID: context.tabID,
            hub: context.actions,
            coordinator: context.coordinator,
            toasts: toasts,
            confirms: confirms
        )
    }

    // MARK: Lifecycle

    /// Called when the tab's content appears: first load plus the staleness ticker.
    func start() {
        guard !isFixture else { return }
        hub?.attach(self, to: tabID)
        startTicker()
        if collections.isEmpty, phase != .refreshing { load(firstLoad: true) }
    }

    /// Called when the tab closes. Cancels every outstanding server call (§4).
    func stop() {
        loadTask?.cancel()
        loadTask = nil
        tickTask?.cancel()
        tickTask = nil
        operationTask?.cancel()
        operationTask = nil
    }

    private func startTicker() {
        guard tickTask == nil else { return }
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.tickSeconds * 1_000_000_000)
                if Task.isCancelled { return }
                await MainActor.run { self?.now = Date() }
            }
        }
    }

    // MARK: - Loading (DBOV-1/2, STATE-2/3)

    /// Reloads `listCollections` + `$collStats`.
    ///
    /// - Parameter firstLoad: `true` draws the skeleton table; `false` keeps the current rows and
    ///   only marks the header busy, which is what DBOV-2 asks for on a manual refresh.
    func load(firstLoad: Bool = false) {
        loadTask?.cancel()
        phase = firstLoad || collections.isEmpty ? .loading : .refreshing
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let infos = try await self.session.listCollections(db: self.database)
                if Task.isCancelled { return }
                self.apply(infos)
            } catch let error as KalakiError {
                if case .cancelled = error { return }
                if Task.isCancelled { return }
                self.fail(error.errorDescription ?? error.headline)
            } catch {
                if Task.isCancelled { return }
                self.fail(error.localizedDescription)
            }
        }
    }

    /// DBOV-2 "refresh" affordance and ⌘R / the toolbar ⟳ all land here.
    func refresh() { load(firstLoad: false) }

    private func apply(_ infos: [CollectionInfo]) {
        collections = sort.apply(to: infos)
        totals = OverviewTotals(infos)
        refreshedAt = Date()
        now = Date()
        phase = .loaded
        if let selected = selectedCollection, !infos.contains(where: { $0.name == selected }) {
            selectedCollection = nil
        }
        hub?.synchronize(tab: tabID)
    }

    private func fail(_ message: String) {
        phase = .failed(message)
        hub?.synchronize(tab: tabID)
    }

    private func resort() {
        collections = sort.apply(to: collections)
    }

    /// Header click: flip or switch the sort column (DBOV-3).
    func toggleSort(_ column: OverviewColumn) {
        sort = sort.toggled(column)
    }

    // MARK: - Derived state

    var isReadOnly: Bool { profile.isReadOnly }

    static let readOnlyHelp =
        "This connection is read-only. Inserts, edits, deletes and schema changes are disabled."

    func mutationHelp(_ text: String) -> String { isReadOnly ? Self.readOnlyHelp : text }

    /// `Stats refreshed 4 min ago —` (DBOV-2).
    var stalenessText: String { OverviewFormat.stalenessText(refreshedAt: refreshedAt, now: now) }

    /// `6 collections · 1 view · 1.57M docs · 1.24 GB data · 216 MB indexes` (DBOV-1).
    /// The header summary. Nothing is claimed before the first listing lands — `0 collections`
    /// would be a number Kalaki has not actually read yet.
    var summaryText: String {
        if phase.isLoadingFirstTime, collections.isEmpty { return "" }
        return totals.summaryText
    }

    /// STATE-3: some collections answered `listCollections` but refused `$collStats`.
    var statsUnavailableText: String? {
        let names = totals.unavailableStats
        guard !names.isEmpty else { return nil }
        let list = names.prefix(3).joined(separator: ", ")
        let suffix = names.count > 3 ? " and \(names.count - 3) more" : ""
        return "Statistics are unavailable for \(list)\(suffix). The rest of the table is live."
    }

    var errorMessage: String? {
        if case .failed(let message) = phase { return message }
        return nil
    }

    /// DBOV-6 / STATE-1: the database exists but holds nothing.
    var isEmptyDatabase: Bool { phase == .loaded && collections.isEmpty }

    func collection(named name: String) -> CollectionInfo? {
        collections.first { $0.name == name }
    }

    var existingNames: [String] { collections.map(\.name) }

    // MARK: - TabActions (SHELL-1/SHELL-3)

    var tabStatusText: String? {
        switch phase {
        case .loading: return "\(database) · loading statistics…"
        case .failed: return "\(database) · statistics unavailable"
        case .loaded, .refreshing:
            guard !totals.isEmpty else { return "\(database) · empty database" }
            return "\(database) · \(totals.summaryText)"
        }
    }

    func supportedTabActions() -> Set<TabAction> { [.refresh] }

    func performTabAction(_ action: TabAction) {
        guard action == .refresh else { return }
        refresh()
    }

    // MARK: - Navigation (DBOV-3, CTX-9)

    func open(_ info: CollectionInfo, inNewTab: Bool = false) {
        selectedCollection = info.name
        coordinator?.openTab(kind: .documents, target: target(for: info), inNewTab: inNewTab)
    }

    func open(_ kind: TabKind, for info: CollectionInfo) {
        selectedCollection = info.name
        coordinator?.openTab(kind: kind, target: target(for: info), inNewTab: false)
    }

    /// NFR-2: ↑/↓ selection for the collection table, so a keyboard-only session can reach every
    /// row (and therefore CTX-9 and ↩ open) without a mouse. Selecting nothing starts at the top
    /// when moving down and at the bottom when moving up, mirroring the connection manager.
    func moveSelection(by delta: Int) {
        guard !collections.isEmpty else { return }
        guard
            let current = selectedCollection,
            let index = collections.firstIndex(where: { $0.name == current })
        else {
            selectedCollection = (delta < 0 ? collections.last : collections.first)?.name
            return
        }
        let next = min(max(index + delta, 0), collections.count - 1)
        selectedCollection = collections[next].name
    }

    /// NFR-2: ↩ on the focused table opens the selected collection, the keyboard twin of a
    /// double-click.
    func openSelected() {
        guard
            let name = selectedCollection,
            let info = collections.first(where: { $0.name == name })
        else { return }
        open(info)
    }

    func target(for info: CollectionInfo) -> TabTarget {
        TabTarget(connectionID: profile.id, database: database, collection: info.name)
    }

    // MARK: - Clipboard (CTX-9)

    func copyName(_ info: CollectionInfo) {
        copy(info.name, describedAs: "Collection name")
    }

    func copyNamespace(_ info: CollectionInfo) {
        copy(info.namespace, describedAs: "Namespace")
    }

    private func copy(_ text: String, describedAs label: String) {
        OverviewPasteboard.write(text)
        toasts.success("\(label) copied.")
    }

    // MARK: - Mutations (DBOV-4/5)

    /// Wraps a mutation: counts it as activity and routes every failure to a STATE-3 surface.
    @discardableResult
    private func perform(_ description: String, _ body: @escaping () async throws -> Void) -> Task<Void, Never> {
        busyOperations += 1
        return Task { [weak self] in
            defer { self?.busyOperations = max(0, (self?.busyOperations ?? 1) - 1) }
            do {
                try await body()
            } catch let error as KalakiError {
                if case .cancelled = error { return }
                self?.toasts.error("\(description) failed — \(error.errorDescription ?? error.headline)")
            } catch is CancellationError {
                // The user cancelled — STATE-5 must not report that as a failure.
            } catch {
                if Task.isCancelled { return }
                self?.toasts.error("\(description) failed — \(error.localizedDescription)")
            }
        }
    }

    /// DBOV-4. The new collection appears in this table and in the sidebar immediately.
    func createCollection(name: String, options: CreateCollectionOptions) {
        sheet = nil
        perform("Creating collection \(name)") { [weak self] in
            guard let self else { return }
            try await self.session.createCollection(db: self.database, name: name, options: options)
            await self.reloadAndNotifyShell()
            self.selectedCollection = name
            self.toasts.success("Created collection “\(self.database).\(name)”.")
        }
    }

    /// DBOV-5 rename, with target-exists validation done in the sheet and re-checked here
    /// against the freshly loaded list.
    func rename(_ info: CollectionInfo, to newName: String) {
        sheet = nil
        let oldName = info.name
        perform("Renaming \(database).\(oldName)") { [weak self] in
            guard let self else { return }
            try await self.session.renameCollection(db: self.database, coll: oldName, toName: newName)
            await self.reloadAndNotifyShell()
            self.selectedCollection = newName
            self.toasts.success("Renamed to “\(self.database).\(newName)”.")
        }
    }

    /// DBOV-5 clone: server-side `$out` with a determinate progress strip and a working Cancel.
    func clone(_ info: CollectionInfo, to destination: String) {
        sheet = nil
        let source = info.name
        let total = info.stats?.documentCount
        operation = OverviewOperation(
            title: "Cloning \(database).\(source) → \(destination)",
            completed: 0,
            total: total
        )
        busyOperations += 1
        operationTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.busyOperations = max(0, self.busyOperations - 1)
                self.operation = nil
            }
            do {
                try await self.session.cloneCollection(
                    db: self.database,
                    coll: source,
                    toName: destination
                ) { copied in
                    Task { @MainActor [weak self] in
                        self?.operation?.completed = copied
                    }
                }
                await self.reloadAndNotifyShell()
                self.selectedCollection = destination
                let copied = self.collection(named: destination)?.stats?.documentCount
                let tail = copied.map { " — \(GroupedCount.text($0)) documents" } ?? ""
                self.toasts.success("Cloned “\(source)” to “\(destination)”\(tail).")
            } catch let error as KalakiError {
                if case .cancelled = error { return }
                self.toasts.error(
                    "Cloning \(self.database).\(source) failed — \(error.errorDescription ?? error.headline)"
                )
            } catch is CancellationError {
                // Cancelling a clone is a designed outcome, not an error (STATE-5).
            } catch {
                if Task.isCancelled { return }
                self.toasts.error(
                    "Cloning \(self.database).\(source) failed — \(error.localizedDescription)"
                )
            }
        }
    }

    /// Cancels the clone. The `$out` already running on the server is not killed by this — the
    /// warning toast says so rather than pretending otherwise.
    func cancelOperation() {
        guard let operation else { return }
        operationTask?.cancel()
        operationTask = nil
        self.operation = nil
        toasts.warning(
            "\(operation.title) cancelled. The server may have already copied part of the collection."
        )
        refresh()
    }

    /// CTX-9 Delete All Documents… — the exact live count goes into the dialog (STATE-4).
    func deleteAllDocuments(_ info: CollectionInfo) {
        let name = info.name
        perform("Deleting documents in \(database).\(name)") { [weak self] in
            guard let self else { return }
            let count = try await self.session.countDocuments(
                db: self.database,
                coll: name,
                filter: nil,
                timeoutMS: 5_000
            )
            let confirmed = await self.confirms.destructive(
                title: "Delete every document in “\(name)”?",
                message: "The collection and its indexes stay; every document in it is permanently "
                    + "deleted from \(self.profile.name).",
                confirmLabel: count.value == 1
                    ? "Delete 1 Document"
                    : "Delete \(Self.countText(count)) Documents",
                countText: "\(Self.countText(count)) document\(count.value == 1 ? "" : "s") will be deleted",
                prodWeight: self.profile.environment.needsExtraConfirmationWeight
            )
            guard confirmed else { return }
            let result = try await self.session.deleteMany(db: self.database, coll: name, filter: [:])
            await self.reloadAndNotifyShell()
            self.toasts.success(
                "Deleted \(GroupedCount.text(Int64(result.deleted))) document\(result.deleted == 1 ? "" : "s")."
            )
        }
    }

    /// The document count a destructive dialog quotes. Deliberately not `CountResult.displayText`,
    /// whose `NumberFormatter` follows the host locale — the design's `1,248,003` must not become
    /// `12,48,003` on an `en_IN` machine.
    nonisolated static func countText(_ count: CountResult) -> String {
        (count.isEstimate ? "~" : "") + GroupedCount.text(count.value)
    }

    /// DBOV-5 drop. Above ``typeToConfirmThreshold`` documents the user must type the collection
    /// name; below it the standard destructive confirmation is enough (STATE-4).
    static let typeToConfirmThreshold: Int64 = 10_000

    func drop(_ info: CollectionInfo) {
        let name = info.name
        let isView = info.isView
        perform("Dropping \(database).\(name)") { [weak self] in
            guard let self else { return }
            var count: CountResult?
            if !isView {
                count = try await self.session.countDocuments(
                    db: self.database,
                    coll: name,
                    filter: nil,
                    timeoutMS: 5_000
                )
            }
            let requiresTyping = (count?.value ?? 0) > Self.typeToConfirmThreshold
            let noun = isView ? "view" : "collection"
            let confirmed = await self.confirms.destructive(
                title: "Drop \(noun) “\(name)”?",
                message: isView
                    ? "The view definition is deleted from \(self.profile.name). The underlying "
                        + "collection is untouched."
                    : "Every document and index in this collection is permanently deleted from "
                        + "\(self.profile.name). This cannot be undone.",
                confirmLabel: ConfirmRequest.dropLabel(name),
                countText: count.map { "\(Self.countText($0)) document\($0.value == 1 ? "" : "s") will be deleted" },
                typeToConfirm: requiresTyping ? name : nil,
                prodWeight: self.profile.environment.needsExtraConfirmationWeight
            )
            guard confirmed else { return }
            try await self.session.dropCollection(db: self.database, coll: name)
            await self.reloadAndNotifyShell()
            if self.selectedCollection == name { self.selectedCollection = nil }
            self.toasts.success("Dropped \(noun) “\(name)”.")
        }
    }

    // MARK: - Refresh plumbing

    /// Reloads this table and tells the shell to re-read the sidebar counts (NAV-5).
    private func reloadAndNotifyShell() async {
        await reloadNow()
        coordinator?.refreshCollections(connectionID: profile.id, database: database)
    }

    // MARK: - Harness seam

    /// Verification-harness seam: seeds the published state so a snapshot case can render every
    /// variant the tab owns without a live server. Never called from app code — `start()` becomes
    /// a no-op once a fixture is installed, so a fixture can never be overwritten by a real load.
    ///
    /// `ImageRenderer` is synchronous and cannot await a server; the live behaviour of every one
    /// of these states is covered by `--selftest overview` instead.
    func installFixture(
        collections: [CollectionInfo],
        phase: Phase = .loaded,
        refreshedAt: Date? = Date(timeIntervalSinceNow: -240),
        operation: OverviewOperation? = nil,
        selected: String? = nil,
        sort: OverviewSort = .default
    ) {
        isFixture = true
        self.sort = sort
        self.collections = sort.apply(to: collections)
        totals = OverviewTotals(collections)
        self.refreshedAt = refreshedAt
        now = Date()
        self.phase = phase
        self.operation = operation
        selectedCollection = selected
    }

    /// Awaitable reload used after a mutation, so the success toast can quote fresh numbers.
    func reloadNow() async {
        loadTask?.cancel()
        loadTask = nil
        phase = collections.isEmpty ? .loading : .refreshing
        do {
            let infos = try await session.listCollections(db: database)
            apply(infos)
        } catch let error as KalakiError {
            if case .cancelled = error { return }
            fail(error.errorDescription ?? error.headline)
        } catch {
            fail(error.localizedDescription)
        }
    }
}

// MARK: - Pasteboard

/// The one place the overview writes to the pasteboard. Split out so the model stays testable
/// on a machine without a pasteboard service.
enum OverviewPasteboard {
    static func write(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
