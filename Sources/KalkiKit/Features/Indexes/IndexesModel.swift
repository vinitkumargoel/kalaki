import AppKit
import Combine
import Foundation
import MongoKitten

/// The Indexes tab's view model (IDX-1/2/3).
///
/// Everything it publishes comes from a live `listIndexes` + `$indexStats` + `$collStats` read
/// through ``MongoSession``; there is no fixture path. Mutations (create / drop / hide) are
/// confirmed first, then re-read from the server rather than patched locally, so the table can
/// never drift from what MongoDB actually has.
@MainActor
final class IndexesModel: ObservableObject, TabActions {

    // MARK: - Phase

    enum Phase: Equatable {
        /// Nothing requested yet — the view kicks off `load()` on appear.
        case idle
        /// STATE-2: skeleton rows in the shape of the table.
        case loading
        /// At least one non-`_id_` index.
        case loaded
        /// STATE-1: the collection has only the default `_id_` index.
        case onlyDefaultIndex
        /// STATE-3: the read failed; the message is already classified.
        case failed(String)
    }

    // MARK: - Identity

    let session: MongoSession
    let profile: ConnectionProfile
    let database: String
    let collection: String
    /// `nil` when the model is driven outside a workspace window (self-tests, snapshots).
    let tabID: UUID?

    private let actions: TabActionHub?
    private let toasts: ToastCenter
    private let confirms: ConfirmCenter

    // MARK: - Published state

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var indexes: [IndexInfo] = []
    @Published private(set) var refreshedAt: Date?
    /// Sticky failure of the last *mutation*, shown as a banner above the table (STATE-3).
    @Published private(set) var mutationError: String?
    /// Name of the index a drop / hide is currently running on, so its row can show progress.
    @Published private(set) var busyIndexName: String?
    /// Progress line while a create is in flight (IDX-2).
    @Published private(set) var buildStatus: String?
    @Published var isCreatePresented = false
    /// Lives on the model rather than inside the sheet so its live field sampling survives a
    /// re-render of the tab.
    @Published private(set) var createModel: CreateIndexModel?
    /// The hide/unhide confirmation currently on screen (IDX-3).
    @Published var hideRequest: HideRequest?

    // MARK: - Tasks

    private var loadTask: Task<Void, Never>?
    private var mutationTask: Task<Void, Never>?
    private var buildMonitor: Task<Void, Never>?

    // MARK: - Init

    init(
        session: MongoSession,
        profile: ConnectionProfile,
        database: String,
        collection: String,
        tabID: UUID? = nil,
        actions: TabActionHub? = nil,
        toasts: ToastCenter? = nil,
        confirms: ConfirmCenter? = nil
    ) {
        self.session = session
        self.profile = profile
        self.database = database
        self.collection = collection
        self.tabID = tabID
        self.actions = actions
        self.toasts = toasts ?? .shared
        self.confirms = confirms ?? .shared
    }

    convenience init(
        context: TabContext,
        toasts: ToastCenter? = nil,
        confirms: ConfirmCenter? = nil
    ) {
        self.init(
            session: context.session,
            profile: context.profile,
            database: context.target.database ?? "",
            collection: context.target.collection ?? "",
            tabID: context.tabID,
            actions: context.actions,
            toasts: toasts,
            confirms: confirms
        )
    }

    // MARK: - Derived

    var namespace: String { database + "." + collection }

    /// CONN-8: read-only profiles keep every mutating control visible but disabled.
    var canMutate: Bool { !profile.isReadOnly }

    var readOnlyHelp: String {
        "“\(profile.name)” is marked read-only in its connection settings. "
        + "Creating, dropping and hiding indexes are disabled."
    }

    var isBusy: Bool { busyIndexName != nil || buildStatus != nil }

    var unusedIndexes: [IndexInfo] { UnusedIndexRule.unused(in: indexes) }

    /// Footer line: `6 indexes · 148 MB · 1 unused`.
    var summaryText: String { IndexPresentation.summary(indexes) }

    var stalenessText: String? { RelativeTime.text(since: refreshedAt) }

    func isProtected(_ index: IndexInfo) -> Bool { index.isDefaultIDIndex }

    /// Why a row's drop/hide items are disabled, or `nil` when they are enabled.
    func mutationBlockedReason(for index: IndexInfo) -> String? {
        if isProtected(index) {
            return "MongoDB creates the _id index with the collection; it cannot be dropped or hidden."
        }
        if !canMutate { return readOnlyHelp }
        if isBusy { return "Another index operation is still running." }
        return nil
    }

    // MARK: - Loading (IDX-1)

    /// Reads the index list. `showsSkeleton` is false for a background refresh, so a reload after
    /// a mutation does not blank the table the user is looking at.
    func load(showsSkeleton: Bool = true) {
        loadTask?.cancel()
        if showsSkeleton, indexes.isEmpty { phase = .loading }

        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let list = try await session.listIndexes(db: database, coll: collection)
                if Task.isCancelled { return }
                apply(list)
            } catch let error as KalkiError {
                if error == .cancelled || Task.isCancelled { return }
                phase = .failed(error.localizedDescription)
                syncChrome()
            } catch {
                if Task.isCancelled { return }
                phase = .failed(error.localizedDescription)
                syncChrome()
            }
        }
    }

    private func apply(_ list: [IndexInfo]) {
        indexes = list.sorted { lhs, rhs in
            // `_id_` always first; everything else alphabetical, like `getIndexes()` reads.
            if lhs.isDefaultIDIndex != rhs.isDefaultIDIndex { return lhs.isDefaultIDIndex }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        refreshedAt = Date()
        phase = indexes.contains { !$0.isDefaultIDIndex } ? .loaded : .onlyDefaultIndex
        // QRY-5: the query bar's completions rank indexed fields first. This tab has just paid
        // for the `listIndexes` call, so publishing it here saves the query bar making its own.
        IndexHintCache.shared.store(
            indexes,
            connectionID: profile.id,
            namespace: "\(database).\(collection)"
        )
        syncChrome()
    }

    /// ⟳ / ⌘R.
    func refresh() { load(showsSkeleton: false) }

    /// Cancels every in-flight server call. Called when the tab goes away.
    func cancelAll() {
        loadTask?.cancel()
        mutationTask?.cancel()
        buildMonitor?.cancel()
        loadTask = nil
        mutationTask = nil
        buildMonitor = nil
    }

    // MARK: - Create (IDX-2)

    func presentCreate() {
        guard canMutate else { return }
        mutationError = nil
        createModel = CreateIndexModel(
            session: session,
            database: database,
            collection: collection,
            existingNames: indexes.map(\.name)
        )
        isCreatePresented = true
    }

    func dismissCreate() {
        createModel?.cancelSampling()
        createModel = nil
        isCreatePresented = false
    }

    /// Runs `createIndexes` and reloads. Throws so the sheet can show the server's own words.
    ///
    /// The build itself happens server-side; on a large collection it outlives the command's
    /// round trip only for the foreground portion, so progress is polled from `$currentOp`
    /// rather than invented.
    func createIndex(keys: BSONDocument, options: CreateIndexOptions) async throws {
        guard canMutate else { throw KalkiError.readOnlyProfile }
        mutationError = nil
        buildStatus = "Creating index…"
        startBuildMonitor()
        defer {
            buildMonitor?.cancel()
            buildMonitor = nil
            buildStatus = nil
        }

        try await session.createIndex(db: database, coll: collection, keys: keys, options: options)

        let name = options.name ?? MongoSession.defaultIndexName(for: keys)
        toasts.success("Created index \(name) on \(namespace).")
        load(showsSkeleton: false)
        await loadTask?.value
    }

    /// Watches `$currentOp` for a build running on this namespace so the sheet can show real
    /// elapsed time. `currentOp` needs a privileged user; when it is not permitted the generic
    /// "Creating index…" line stands rather than a fabricated percentage.
    ///
    /// The interval is ``MonitoringPolling/minimumInterval`` — PRD §4 forbids any polling loop
    /// that reaches the server more often than every 2 s, and `$currentOp` is a real command
    /// against the admin database.
    private func startBuildMonitor() {
        buildMonitor?.cancel()
        let namespace = self.namespace
        buildMonitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(
                    nanoseconds: UInt64(MonitoringPolling.minimumInterval * 1_000_000_000)
                )
                guard !Task.isCancelled, let self else { return }
                guard let ops = try? await session.currentOps() else { return }
                guard !Task.isCancelled else { return }
                guard let build = ops.first(where: { $0.namespace == namespace && $0.runningSeconds >= 1 })
                else { continue }
                buildStatus = "Server is building the index — \(Int(build.runningSeconds)) s elapsed"
            }
        }
    }

    // MARK: - Drop (IDX-3)

    func requestDrop(_ index: IndexInfo) {
        guard mutationBlockedReason(for: index) == nil else { return }
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            guard let self else { return }
            let confirmed = await confirms.destructive(
                title: "Drop index \(index.name)?",
                message: "Queries that rely on this index will fall back to a collection scan until it is "
                    + "rebuilt, and rebuilding it on \(namespace) re-reads every document.",
                confirmLabel: ConfirmRequest.dropLabel(index.name),
                countText: "\(IndexPresentation.keySpec(index)) · \(IndexPresentation.usageCount(index))",
                typeToConfirm: profile.environment == .prod ? index.name : nil,
                prodWeight: profile.environment == .prod
            )
            guard confirmed, !Task.isCancelled else { return }
            await perform(on: index.name, failureLabel: "Could not drop \(index.name).") {
                try await self.session.dropIndex(db: self.database, coll: self.collection, name: index.name)
                self.toasts.success("Dropped index \(index.name).")
            }
        }
    }

    // MARK: - Hide / unhide (IDX-3)

    /// A pending hide/unhide confirmation. Hiding is reversible, so it uses this accent-weighted
    /// sheet rather than the red destructive dialog (PRD §3.1 keeps red for destruction).
    struct HideRequest: Identifiable, Equatable {
        let id = UUID()
        let index: IndexInfo
        let hidden: Bool

        var title: String { hidden ? "Hide index \(index.name)?" : "Unhide index \(index.name)?" }

        var message: String {
            hidden
                ? "The query planner stops considering this index immediately, so queries that relied on it "
                    + "will scan more documents. The server keeps maintaining it on every write, so unhiding "
                    + "is instant and needs no rebuild."
                : "The query planner starts considering this index again immediately. No rebuild is needed — "
                    + "the server kept it up to date while it was hidden."
        }

        var confirmLabel: String { hidden ? "Hide Index" : "Unhide Index" }
    }

    func requestHide(_ index: IndexInfo, hidden: Bool) {
        guard mutationBlockedReason(for: index) == nil else { return }
        mutationError = nil
        hideRequest = HideRequest(index: index, hidden: hidden)
    }

    func confirmHide() {
        guard let request = hideRequest else { return }
        hideRequest = nil
        mutationTask?.cancel()
        mutationTask = Task { [weak self] in
            guard let self else { return }
            await perform(
                on: request.index.name,
                failureLabel: "Could not \(request.hidden ? "hide" : "unhide") \(request.index.name)."
            ) {
                try await self.session.setIndexHidden(
                    db: self.database,
                    coll: self.collection,
                    name: request.index.name,
                    hidden: request.hidden
                )
                self.toasts.success(
                    request.hidden
                        ? "Hid index \(request.index.name) from the query planner."
                        : "Index \(request.index.name) is visible to the query planner again."
                )
            }
        }
    }

    func cancelHide() { hideRequest = nil }

    // MARK: - Copy

    /// CTX: Copy Key Spec — the mongosh `createIndex` call that would recreate this index.
    func copyKeySpec(_ index: IndexInfo) {
        let command = IndexPresentation.createIndexCommand(collection: collection, index: index)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(command, forType: .string)
        toasts.success("Copied the createIndex command for \(index.name).")
    }

    // MARK: - Shared mutation plumbing

    /// Runs a mutation with the row marked busy, turning any failure into the STATE-3 banner at
    /// the top of this tab — never a swallowed error, and never reported twice. The tab is on
    /// screen for the whole mutation, so an additional sticky toast only duplicated the banner.
    private func perform(
        on name: String,
        failureLabel: String,
        body: @escaping () async throws -> Void
    ) async {
        busyIndexName = name
        defer { busyIndexName = nil }
        do {
            try await body()
            mutationError = nil
            load(showsSkeleton: false)
            await loadTask?.value
        } catch let error as KalkiError {
            guard error != .cancelled else { return }
            mutationError = failureLabel + " " + error.localizedDescription
        } catch {
            mutationError = failureLabel + " " + error.localizedDescription
        }
    }

    func dismissMutationError() { mutationError = nil }

    // MARK: - Snapshot / test seam

    /// Installs a state directly, without a server round trip.
    ///
    /// `ImageRenderer` is synchronous, so a snapshot cannot await MongoDB; this is the only way
    /// to rasterise every state the tab owns. The app never calls it — its states always come
    /// from ``load()``.
    func installFixture(
        indexes fixtures: [IndexInfo],
        phase fixturePhase: Phase,
        refreshedAt date: Date? = Date(timeIntervalSinceNow: -240),
        mutationError error: String? = nil,
        buildStatus status: String? = nil,
        busyIndexName busy: String? = nil
    ) {
        indexes = fixtures
        phase = fixturePhase
        refreshedAt = date
        mutationError = error
        buildStatus = status
        busyIndexName = busy
    }

    // MARK: - TabActions (SHELL-1/SHELL-3)

    var tabStatusText: String? {
        switch phase {
        case .idle: return nil
        case .loading: return "Reading indexes on \(namespace)…"
        case .failed(let message): return message
        case .loaded, .onlyDefaultIndex: return summaryText
        }
    }

    func supportedTabActions() -> Set<TabAction> { [.refresh] }

    func performTabAction(_ action: TabAction) {
        guard action == .refresh else { return }
        refresh()
    }

    /// Publishes the status line and the ⟳ capability to the shell chrome.
    func attachChrome() {
        guard let tabID, let actions else { return }
        actions.attach(self, to: tabID)
    }

    private func syncChrome() {
        guard let tabID, let actions else { return }
        actions.synchronize(tab: tabID)
    }
}
