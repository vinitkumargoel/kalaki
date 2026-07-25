import Combine
import Foundation
import MongoKitten

/// The Profiler tab's view model: the live `system.profile` reader, the profiler switch, and the
/// index advice derived from what it finds.
///
/// Scoped to a **database**, because that is what the server scopes profiling to. Every number it
/// publishes comes from `{ profile: -1 }` and a `find` over `system.profile`; the only path that
/// installs state without a server is ``installFixture(status:entries:phase:loadedAt:indexes:)``,
/// which exists because `ImageRenderer` is synchronous and the snapshot harness cannot await.
@MainActor
final class ProfilerModel: ObservableObject, TabActions {

    // MARK: Phase

    enum Phase: Equatable {
        case idle
        /// STATE-2: the first read is in flight and there is nothing on screen yet.
        case loading
        case loaded
        /// STATE-3: the read failed; the message is already classified.
        case failed(String)

        var isLoading: Bool { self == .loading }

        var failureText: String? {
            if case .failed(let message) = self { return message }
            return nil
        }
    }

    // MARK: Constants

    /// PRD §4: "no polling loop faster than 2 s". The auto-refresh interval is clamped to it and
    /// no caller can go below.
    static let minimumRefreshInterval: TimeInterval = MonitoringPolling.minimumInterval

    /// How many `system.profile` documents one read pulls back. The collection is capped at 1 MB
    /// by default, which is a few thousand entries; 500 is enough to make the grouping meaningful
    /// without turning a refresh into a page of its own.
    static let defaultEntryLimit = 500

    // MARK: Identity

    let session: MongoSession
    let profile: ConnectionProfile
    let target: TabTarget
    let database: String
    let tabID: UUID?

    private let toasts: ToastCenter
    private let confirms: ConfirmCenter
    private weak var tabHub: TabActionHub?
    private weak var coordinator: (any WorkspaceCoordinating)?
    private let indexHints: IndexHintCache

    // MARK: Published state

    @Published private(set) var phase: Phase = .idle
    /// The live `{ profile: -1 }` answer.
    @Published private(set) var status: ProfilingStatus?
    @Published private(set) var entries: [ProfilerEntry] = [] {
        // The one thing that actually invalidates the grouping cache below: a version counter
        // bumped on every write, so `groupings` never needs to compare 500 entries against 500
        // entries to know whether it is stale.
        didSet { entriesVersion &+= 1 }
    }
    @Published private(set) var loadedAt: Date?
    /// Raw server text behind the STATE-3 banner's "Details ⌄".
    @Published private(set) var failureDetail: String?

    /// The level in force when the tab first read the server, so "put it back" is always offered.
    @Published private(set) var originalLevel: ProfilingStatus.Level?
    @Published private(set) var isChangingLevel = false

    /// Table controls.
    @Published var sort: ProfilerSort = .waste
    @Published var isGrouped = true
    @Published var filterText = ""
    @Published var selectedGroupID: String?

    /// Threshold drafts. Text rather than numbers so a half-typed value cannot be sent.
    @Published var slowMSText = ""
    @Published var sampleRatePercentText = ""
    /// Inline parse complaint under the threshold fields (STATE-3, burnt orange).
    @Published private(set) var thresholdError: String?

    @Published private(set) var isAutoRefreshing = false

    /// Index catalogues per collection, so a scan can be told from an index the planner ignored.
    @Published private(set) var indexesByCollection: [String: [IndexKeyPath]] = [:]

    /// Collections whose most recent `listIndexes` read failed. The verdict still degrades to
    /// "missing index" — the server's own COLLSCAN already said that much, and an unread
    /// catalogue must not soften it (`ProfilerAdvice.insight`) — but ``suggestion(for:)`` checks
    /// this before handing out a `createIndex` command, so a swallowed permissions error or
    /// timeout can never be the reason a possibly-redundant index gets built.
    @Published private(set) var indexCatalogueFailures: Set<String> = []

    // MARK: Private

    private var loadTask: Task<Void, Never>?
    private var refreshLoop: Task<Void, Never>?
    private var indexTask: Task<Void, Never>?
    private var isStarted = false
    private var isFixture = false
    private var entryLimit = ProfilerModel.defaultEntryLimit

    /// Bumped on every write to ``entries``. The cache key for ``groupings`` — see there.
    private var entriesVersion = 0

    /// The expensive half of ``groups``/``ungroupedRows``/``flaggedCount``, computed once per
    /// ``entries`` snapshot instead of once per read.
    ///
    /// A single `ProfilerView` render pass reads `groups`/`rows`/`flaggedCount` roughly a dozen
    /// times, and every one of those was re-running `ProfilerGrouping.groups(from:)` — a BSON
    /// predicate/sort extraction, a recursive `normalised()` walk and a signature-string build,
    /// per entry — over all (up to 500) entries. The text filter and the sort still run on every
    /// read below, uncached, because both are cheap and both change on every keystroke; only the
    /// shape extraction, which does not depend on `filterText` or `sort` at all, is memoised here.
    private struct Groupings {
        let version: Int
        let groups: [ProfilerGroup]
        let rows: [ProfilerGroup]
    }

    private var groupingsCache: Groupings?

    /// How many times ``groupings`` has actually recomputed rather than served the cache — a cache
    /// miss count, not a read count. `internal` rather than `private` only so a test can prove one
    /// refresh's worth of entries produces one recomputation no matter how many times the view
    /// reads `groups`/`rows`/`flaggedCount` in between.
    private(set) var groupingRecomputeCount = 0

    private var groupings: Groupings {
        if let groupingsCache, groupingsCache.version == entriesVersion { return groupingsCache }
        groupingRecomputeCount += 1
        let built = Groupings(
            version: entriesVersion,
            groups: ProfilerGrouping.groups(from: entries),
            rows: ProfilerGrouping.rows(from: entries)
        )
        groupingsCache = built
        return built
    }

    // MARK: Init

    init(
        session: MongoSession,
        profile: ConnectionProfile,
        target: TabTarget,
        database: String,
        tabID: UUID? = nil,
        tabHub: TabActionHub? = nil,
        coordinator: (any WorkspaceCoordinating)? = nil,
        toasts: ToastCenter? = nil,
        confirms: ConfirmCenter? = nil,
        indexHints: IndexHintCache? = nil
    ) {
        self.session = session
        self.profile = profile
        self.target = target
        self.database = database
        self.tabID = tabID
        self.tabHub = tabHub
        self.coordinator = coordinator
        self.toasts = toasts ?? .shared
        self.confirms = confirms ?? .shared
        self.indexHints = indexHints ?? .shared
    }

    convenience init(context: TabContext) {
        self.init(
            session: context.session,
            profile: context.profile,
            target: context.target,
            database: context.target.database ?? "",
            tabID: context.tabID,
            tabHub: context.actions,
            coordinator: context.coordinator
        )
    }

    deinit {
        loadTask?.cancel()
        refreshLoop?.cancel()
        indexTask?.cancel()
    }

    // MARK: - Lifecycle

    func start() {
        guard !isFixture, !isStarted else { return }
        isStarted = true
        if let tabID, let tabHub { tabHub.attach(self, to: tabID) }
        refresh()
    }

    func stop() {
        isStarted = false
        loadTask?.cancel()
        loadTask = nil
        indexTask?.cancel()
        indexTask = nil
        setAutoRefresh(false)
    }

    /// Joins the in-flight read. Only the self-tests block on this; the app never does.
    func awaitLoad() async {
        await loadTask?.value
        await indexTask?.value
    }

    // MARK: - Reading (live)

    /// ⟳, ⌘R, and every tick of the auto-refresh loop.
    func refresh() {
        guard !isFixture else { return }
        loadTask?.cancel()
        // A refresh over an already-populated table keeps the rows on screen: replacing them with
        // a skeleton every two seconds is a worse read than slightly stale numbers.
        if entries.isEmpty, status == nil { phase = .loading }

        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                let status = try await session.profilingStatus(db: database)
                if Task.isCancelled { return }
                let entries = try await session.profilerEntries(db: database, limit: entryLimit)
                if Task.isCancelled { return }
                apply(status: status, entries: entries)
            } catch let error as KalkiError {
                if error == .cancelled || Task.isCancelled { return }
                fail(error)
            } catch {
                if Task.isCancelled { return }
                if error is CancellationError { return }
                fail(MongoErrorClassifier.classify(error))
            }
        }
    }

    private func apply(status newStatus: ProfilingStatus, entries newEntries: [ProfilerEntry]) {
        if originalLevel == nil { originalLevel = newStatus.level }
        status = newStatus
        entries = newEntries
        loadedAt = Date()
        phase = .loaded
        failureDetail = nil
        if slowMSText.isEmpty { slowMSText = String(newStatus.slowMS) }
        if sampleRatePercentText.isEmpty {
            sampleRatePercentText = String(Int((newStatus.sampleRate * 100).rounded()))
        }
        loadIndexCatalogues()
        syncChrome()
    }

    private func fail(_ error: KalkiError) {
        phase = .failed(error.localizedDescription)
        failureDetail = ExplainModel.rawDetail(of: error)
        syncChrome()
    }

    /// Reads `listIndexes` for the collections that appear in the log, so a scan can be told apart
    /// from an index the planner declined to use.
    ///
    /// Cheap on purpose: ``IndexHintCache`` fetches once per collection per session and reads only
    /// catalogue metadata, and this asks only for the collections that actually produced a
    /// flagged shape.
    private func loadIndexCatalogues() {
        let collections = Set(
            groupings.groups
                .filter { $0.efficiency.verdict == .wasteful || $0.efficiency.verdict == .severe }
                .compactMap(\.shape.collection)
        )
        guard !collections.isEmpty else { return }

        indexTask?.cancel()
        indexTask = Task { [weak self] in
            guard let self else { return }
            for collection in collections.sorted() {
                if Task.isCancelled { return }
                let namespace = database + "." + collection
                if let cached = indexHints.entry(connectionID: profile.id, namespace: namespace) {
                    indexesByCollection[collection] = cached.keyPaths
                    indexCatalogueFailures.remove(collection)
                    continue
                }
                do {
                    let indexes = try await session.listIndexes(db: database, coll: collection)
                    if Task.isCancelled { return }
                    indexHints.store(indexes, connectionID: profile.id, namespace: namespace)
                    indexesByCollection[collection] = IndexHintCache.keyPaths(from: indexes)
                    indexCatalogueFailures.remove(collection)
                } catch {
                    // The verdict still degrades to "missing index" — what the server's own
                    // COLLSCAN already said — but a failed read must not additionally unlock a
                    // createIndex suggestion for an index that may already exist. Recorded rather
                    // than discarded, so `suggestion(for:)` can withhold it and the detail card can
                    // say why (no swallowed errors); this also self-heals on the next refresh.
                    indexCatalogueFailures.insert(collection)
                    continue
                }
            }
        }
    }

    // MARK: - Auto-refresh

    func setAutoRefresh(_ enabled: Bool) {
        guard isAutoRefreshing != enabled else { return }
        isAutoRefreshing = enabled
        refreshLoop?.cancel()
        refreshLoop = nil
        guard enabled, !isFixture else {
            syncChrome()
            return
        }
        refreshLoop = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(Self.minimumRefreshInterval * 1_000_000_000))
                if Task.isCancelled { return }
                await MainActor.run { self.refresh() }
                await self.awaitLoad()
            }
        }
        syncChrome()
    }

    func toggleAutoRefresh() { setAutoRefresh(!isAutoRefreshing) }

    /// The interval the loop actually uses, after the PRD floor. Published so a self-test can
    /// prove nothing polls faster than 2 s.
    var refreshIntervalSeconds: TimeInterval { Self.minimumRefreshInterval }

    // MARK: - Derived state

    var groups: [ProfilerGroup] {
        let all = groupings.groups
        let matched = filterText.isEmpty ? all : all.filter { $0.matches(filterText) }
        return sort.sorted(matched)
    }

    /// Ungrouped rows, for the "every operation" toggle — one group per entry so the table draws
    /// one shape of row either way.
    var ungroupedRows: [ProfilerGroup] {
        let all = groupings.rows
        let matched = filterText.isEmpty ? all : all.filter { $0.matches(filterText) }
        return sort.sorted(matched)
    }

    var rows: [ProfilerGroup] { isGrouped ? groups : ungroupedRows }

    var selectedGroup: ProfilerGroup? {
        guard let selectedGroupID else { return nil }
        return rows.first { $0.id == selectedGroupID }
    }

    /// The examined-to-returned verdict plus the index catalogue, per row.
    func insight(for group: ProfilerGroup) -> ProfilerInsight {
        ProfilerAdvice.insight(
            planSummary: group.planSummaries.first,
            efficiency: group.efficiency,
            millis: group.maxMillis,
            slowMS: status?.slowMS ?? 100,
            hasIndexOnConstrainedField: ProfilerAdvice.hasIndexOnConstrainedField(
                predicate: group.shape.predicate,
                indexes: group.shape.collection.map { indexesByCollection[$0] ?? [] } ?? []
            )
        )
    }

    /// The index this shape wants, or `nil` when there is nothing honest to suggest.
    ///
    /// Suppressed for a shape the planner could already serve (`.unusedIndex`): a second index on
    /// the same leading field costs writes and fixes nothing, and the question there is *why* the
    /// planner passed on the one that exists — which is what Explain answers.
    func suggestion(for group: ProfilerGroup) -> ProfilerIndexSuggestion? {
        let insight = insight(for: group)
        guard insight == .missingIndex || insight == .inefficientIndex || insight == .collectionScan
        else { return nil }
        // `.missingIndex` is also what a failed `listIndexes` degrades to (see
        // `loadIndexCatalogues()`), and unlike a genuinely absent catalogue, that failure is not
        // evidence the field is unindexed — so withhold the command rather than risk recommending
        // a redundant index build on a server that already has one.
        if insight == .missingIndex,
           let collection = group.shape.collection,
           indexCatalogueFailures.contains(collection) {
            return nil
        }
        return ProfilerIndexAdvisor.suggestion(for: group.shape)
    }

    /// `nil` unless a failed `listIndexes` — not a genuinely empty catalogue — is the reason
    /// ``suggestion(for:)`` has nothing to offer for a shape that otherwise reads as a missing
    /// index. The one place the swallowed error in ``loadIndexCatalogues()`` becomes visible.
    func suggestionWithheldReason(for group: ProfilerGroup) -> String? {
        guard insight(for: group) == .missingIndex,
              let collection = group.shape.collection,
              indexCatalogueFailures.contains(collection)
        else { return nil }
        return "Kalki could not read the index catalogue for \(collection) on the last refresh, "
            + "so it is not suggesting an index that might already exist. Refresh to try again."
    }

    /// `true` when the tab has read the server and the profiler has never recorded anything here.
    var isProfilingOff: Bool { status?.isRecording == false }

    var hasEntries: Bool { !entries.isEmpty }

    /// STATE-1: profiling has never been enabled on this database.
    var emptyStateTitle: String {
        isProfilingOff ? "Profiling is off for \(database)" : "Nothing profiled yet"
    }

    var emptyStateMessage: String {
        if isProfilingOff {
            return "MongoDB writes nothing to system.profile until the profiler is switched on. "
                + "Record slow operations to see which queries cost the most, and which of them "
                + "an index would fix."
        }
        return "The profiler is recording, and no operation on \(database) has crossed the "
            + "threshold yet. Run the query you are investigating, then refresh."
    }

    /// How many shapes are worth acting on — the header's headline number.
    var flaggedCount: Int { groups.filter { insight(for: $0).isFlagged }.count }

    var stalenessText: String? { RelativeTime.text(since: loadedAt) }

    /// The amber note that must sit next to a level-2 profiler at all times.
    var levelWarning: String? {
        guard let status else { return nil }
        switch status.level {
        case .off:
            return nil
        case .slow:
            return profile.environment.needsExtraConfirmationWeight
                ? "This is a production connection and the profiler is recording. "
                    + "Every operation slower than \(status.slowMS) ms is being written to disk."
                : nil
        case .all:
            return "Recording every operation on \(database). This costs the server real "
                + "throughput and fills system.profile — a small capped collection — in seconds "
                + "on a busy database. Turn it back "
                + (originalLevel.map { "to \($0.label.lowercased())" } ?? "off")
                + " when you are done."
        }
    }

    // MARK: - Read-only (CONN-8)

    /// `nil` when the profiler switch may be used; otherwise the tooltip explaining why not.
    var levelChangeBlockedReason: String? {
        if profile.isReadOnly {
            return "This connection is read-only. Changing the profiler level writes to server "
                + "configuration, so it is disabled."
        }
        if isChangingLevel { return "A profiler change is already in flight." }
        return nil
    }

    var canChangeLevel: Bool { levelChangeBlockedReason == nil }

    // MARK: - Changing the level

    func requestLevel(_ level: ProfilingStatus.Level) {
        guard canChangeLevel, status?.level != level else { return }
        Task { [weak self] in await self?.changeLevel(level) }
    }

    /// Restores whatever the level was when this tab opened.
    func restoreOriginalLevel() {
        guard let originalLevel, status?.level != originalLevel else { return }
        requestLevel(originalLevel)
    }

    var canRestoreOriginalLevel: Bool {
        guard let originalLevel, let status else { return false }
        return originalLevel != status.level && canChangeLevel
    }

    private func changeLevel(_ level: ProfilingStatus.Level) async {
        if let copy = Self.confirmCopy(for: level, database: database, profile: profile, current: status) {
            let confirmed = await confirms.destructive(
                title: copy.title,
                message: copy.message,
                confirmLabel: copy.confirmLabel,
                countText: copy.countText,
                prodWeight: profile.environment.needsExtraConfirmationWeight
            )
            guard confirmed else { return }
        }

        isChangingLevel = true
        defer {
            isChangingLevel = false
            syncChrome()
        }

        do {
            let previous = try await session.setProfilingLevel(db: database, level: level)
            if originalLevel == nil { originalLevel = previous.level }
            toasts.success(
                level == .off
                    ? "Profiling turned off for \(database)."
                    : "Profiling set to \(level.label.lowercased()) for \(database)."
            )
            refresh()
            await awaitLoad()
        } catch let error as KalkiError {
            guard error != .cancelled else { return }
            toasts.error("Could not change profiling on \(database) — \(error.localizedDescription)")
            fail(error)
        } catch {
            let classified = MongoErrorClassifier.classify(error)
            toasts.error("Could not change profiling on \(database) — \(classified.localizedDescription)")
            fail(classified)
        }
    }

    // MARK: Confirmation copy (STATE-4)

    struct ConfirmCopy: Equatable {
        let title: String
        let message: String
        let confirmLabel: String
        let countText: String?
    }

    /// The dialog a level change has to pass, or `nil` when it needs none.
    ///
    /// Turning the profiler **off** never asks. Turning it on asks whenever it costs something a
    /// user would not want to discover later: level 2 anywhere, or any recording level on a
    /// connection marked production — which additionally gets the PROD strip and the 1.5 s beat
    /// from ``ConfirmCenter`` (STATE-4).
    static func confirmCopy(
        for level: ProfilingStatus.Level,
        database: String,
        profile: ConnectionProfile,
        current: ProfilingStatus?
    ) -> ConfirmCopy? {
        guard level != .off else { return nil }
        let isProduction = profile.environment.needsExtraConfirmationWeight
        guard level == .all || isProduction else { return nil }

        let title = level == .all
            ? "Record every operation on \(database)?"
            : "Turn on the profiler for \(database)?"

        var message = level == .all
            ? "Level 2 writes a system.profile entry for every single operation on \(database), "
                + "including the reads this tab makes. On a busy server that is a measurable "
                + "slowdown, and system.profile — a small capped collection — fills in seconds."
            : "The profiler writes an entry for every operation slower than the threshold. It "
                + "costs the server work on every operation and persists after Kalki quits."
        if isProduction {
            message += " This connection is marked production."
        }

        return ConfirmCopy(
            title: title,
            message: message,
            confirmLabel: level == .all ? "Record Everything" : "Turn Profiling On",
            countText: current.map { "Currently: \($0.summary)" }
        )
    }

    // MARK: - Thresholds

    /// `nil` when the drafts may be applied; otherwise why not.
    var thresholdChangeBlockedReason: String? { levelChangeBlockedReason }

    /// Both `slowms` and `sampleRate` are **server-wide** settings that the per-database `profile`
    /// command happens to set, so the dialog says so before anything leaves the machine.
    func applyThresholds() {
        guard canChangeLevel else { return }
        guard let slowMS = Int(slowMSText.trimmingCharacters(in: .whitespaces)), slowMS >= 0 else {
            thresholdError = "Slow threshold must be a whole number of milliseconds."
            return
        }
        guard let percent = Double(sampleRatePercentText.trimmingCharacters(in: .whitespaces)),
              percent >= 0, percent <= 100 else {
            thresholdError = "Sample rate must be a percentage between 0 and 100."
            return
        }
        thresholdError = nil
        Task { [weak self] in await self?.performThresholdChange(slowMS: slowMS, percent: percent) }
    }

    private func performThresholdChange(slowMS: Int, percent: Double) async {
        let level = status?.level ?? .slow
        let confirmed = await confirms.destructive(
            title: "Change the slow-operation threshold?",
            message: "slowms and sampleRate are server-wide settings, not per-database ones. "
                + "Changing them here changes what every database on this server profiles, and "
                + "what its slow-query log prints.",
            confirmLabel: "Apply to Server",
            countText: "slowms \(slowMS) ms · sample rate \(Int(percent))%",
            prodWeight: profile.environment.needsExtraConfirmationWeight
        )
        guard confirmed else { return }

        isChangingLevel = true
        defer {
            isChangingLevel = false
            syncChrome()
        }
        do {
            _ = try await session.setProfilingLevel(
                db: database,
                level: level,
                slowMS: slowMS,
                sampleRate: percent / 100
            )
            toasts.success("Slow threshold set to \(slowMS) ms.")
            refresh()
            await awaitLoad()
        } catch let error as KalkiError {
            guard error != .cancelled else { return }
            toasts.error("Could not change the threshold — \(error.localizedDescription)")
            fail(error)
        } catch {
            let classified = MongoErrorClassifier.classify(error)
            toasts.error("Could not change the threshold — \(classified.localizedDescription)")
            fail(classified)
        }
    }

    // MARK: - Hand-off to Explain (EXPLAIN-1)

    /// `true` when this shape can be handed to the Explain tab.
    func canExplain(_ group: ProfilerGroup) -> Bool {
        coordinator != nil
            && TabContentRegistry.isRegistered(.explain)
            && group.shape.collection != nil
            && ProfilerShape.rawPredicate(of: group.slowest) != nil
    }

    func explainHelp(_ group: ProfilerGroup) -> String {
        if canExplain(group) { return "Open the full execution plan for this query in Explain" }
        if !TabContentRegistry.isRegistered(.explain) {
            return "The explain-plan tab is not installed in this build."
        }
        if coordinator == nil {
            return "This profiler is not hosted in a workspace window, so it cannot open a tab."
        }
        return "The profiler recorded no predicate for this operation, so there is nothing to explain."
    }

    /// Stages the **slowest recorded run** — real values, not the shape's placeholders — and opens
    /// Explain on it. A plan for `{ tier: ? }` would be a plan for nothing.
    func explain(_ group: ProfilerGroup) {
        guard canExplain(group),
              let collection = group.shape.collection,
              let filter = ProfilerShape.rawPredicate(of: group.slowest) else { return }

        let spec = QuerySpec(
            db: database,
            coll: collection,
            filter: filter,
            sort: ProfilerShape.rawSort(of: group.slowest),
            limit: group.slowest.nreturned > 0 ? Int(group.slowest.nreturned) : 50
        )
        let explainTarget = TabTarget(
            connectionID: profile.id,
            database: database,
            collection: collection
        )
        QueryExplainHandoff.shared.stage(spec, for: explainTarget)
        coordinator?.openTab(kind: .explain, target: explainTarget, inNewTab: false)
    }

    // MARK: - Clipboard

    func copyCreateIndex(_ group: ProfilerGroup) {
        guard let suggestion = suggestion(for: group) else { return }
        Pasteboard.copy(suggestion.mongoshText)
        toasts.success("Copied createIndex for \(suggestion.namespace).")
    }

    func copyShape(_ group: ProfilerGroup) {
        Pasteboard.copy(group.shape.text)
        toasts.success("Copied the query shape.")
    }

    /// The whole recorded document for the slowest run — the ground truth behind every derived
    /// number on screen.
    func copyEntry(_ group: ProfilerGroup) {
        Pasteboard.copy(BSONBridge.extendedJSON(group.slowest.command, flavor: .relaxed, pretty: true))
        toasts.success("Copied the recorded command.")
    }

    func select(_ group: ProfilerGroup?) {
        selectedGroupID = selectedGroupID == group?.id ? nil : group?.id
    }

    // MARK: - Snapshot seam

    /// Installs state directly. `ImageRenderer` is synchronous and cannot await a server, so this
    /// is the only way to rasterise the tab's states; the app never calls it.
    func installFixture(
        status fixtureStatus: ProfilingStatus?,
        entries fixtureEntries: [ProfilerEntry],
        phase fixturePhase: Phase,
        loadedAt date: Date? = Date(),
        indexes: [String: [IndexKeyPath]] = [:],
        indexCatalogueFailures failures: Set<String> = [],
        failureDetail detail: String? = nil,
        originalLevel original: ProfilingStatus.Level? = nil
    ) {
        isFixture = true
        status = fixtureStatus
        entries = fixtureEntries
        phase = fixturePhase
        loadedAt = date
        indexesByCollection = indexes
        indexCatalogueFailures = failures
        failureDetail = detail
        originalLevel = original ?? fixtureStatus?.level
        if let fixtureStatus {
            slowMSText = String(fixtureStatus.slowMS)
            sampleRatePercentText = String(Int((fixtureStatus.sampleRate * 100).rounded()))
        }
    }

    // MARK: - TabActions (SHELL-1 / SHELL-3)

    var tabStatusText: String? {
        switch phase {
        case .idle: return nil
        case .loading: return "Reading system.profile on \(database)…"
        case .failed(let message): return message
        case .loaded:
            var parts: [String] = ["Profiler \(status?.summary.lowercased() ?? "unknown")"]
            parts.append("\(ProfilerFormat.count(entries.count)) operations")
            parts.append("\(ProfilerFormat.count(groups.count)) shapes")
            if flaggedCount > 0 { parts.append("\(flaggedCount) worth fixing") }
            if isAutoRefreshing { parts.append("auto \(Int(refreshIntervalSeconds)) s") }
            return parts.joined(separator: " · ")
        }
    }

    func supportedTabActions() -> Set<TabAction> { [.refresh] }

    func performTabAction(_ action: TabAction) {
        guard action == .refresh else { return }
        refresh()
    }

    private func syncChrome() {
        guard let tabID, let tabHub else { return }
        tabHub.synchronize(tab: tabID)
    }
}
