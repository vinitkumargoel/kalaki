import AppKit
import Combine
import Foundation
import MongoKitten

// MARK: - Source

/// What the Explain tab is explaining (EXPLAIN-1).
///
/// The query bar stages a ``QuerySpec`` through ``QueryExplainHandoff``; the aggregation builder
/// stages a pipeline through ``AggregationExplainHandoff``. A tab opened straight from the
/// sidebar has neither, and falls back to the collection's own unfiltered find — which is a real
/// query with a real plan, not a placeholder.
enum ExplainSource: Hashable, Sendable {
    case find(QuerySpec)
    case aggregate(db: String, coll: String, pipeline: [BSONDocument])

    var database: String {
        switch self {
        case .find(let spec): return spec.db
        case .aggregate(let db, _, _): return db
        }
    }

    var collection: String {
        switch self {
        case .find(let spec): return spec.coll
        case .aggregate(_, let coll, _): return coll
        }
    }

    var namespace: String { database + "." + collection }

    /// The mongosh command this plan belongs to, shown under the header and copyable (QRY-7).
    var mongoshText: String {
        switch self {
        case .find(let spec):
            return BSONBridge.mongoshCommand(for: spec) + ".explain(\"executionStats\")"
        case .aggregate(_, let coll, let pipeline):
            return BSONBridge.mongoshCommand(database: database, collection: coll, pipeline: pipeline)
                + ".explain(\"executionStats\")"
        }
    }

    /// `find` / `aggregate · 3 stages` — the kind label in the header.
    var kindText: String {
        switch self {
        case .find: return "find"
        case .aggregate(_, _, let pipeline):
            return "aggregate · \(pipeline.count) stage\(pipeline.count == 1 ? "" : "s")"
        }
    }

    /// The default source for a tab nobody staged a query for: the collection's own `{ }` find.
    static func defaultFind(database: String, collection: String, limit: Int) -> ExplainSource {
        .find(QuerySpec(db: database, coll: collection, filter: [:], limit: limit))
    }
}

// MARK: - Aggregation hand-off

/// Where the aggregation builder (T20) leaves a pipeline for the Explain tab (EXPLAIN-1).
///
/// Deliberately shaped exactly like ``QueryExplainHandoff``: stage a request, open the tab, and
/// the Explain view takes it when it appears. Nothing is lost if the Explain module is missing —
/// `TabKind.explain.isOfferable` is false then, so the builder's Explain button is disabled with
/// a truthful tooltip rather than opening an empty tab.
@MainActor
final class AggregationExplainHandoff {

    static let shared = AggregationExplainHandoff()

    private var staged: [TabTarget: [BSONDocument]] = [:]

    init() {}

    func stage(pipeline: [BSONDocument], for target: TabTarget) {
        staged[target.normalised(for: .explain)] = pipeline
    }

    /// Consumes the staged pipeline for `target`, if there is one.
    func take(for target: TabTarget) -> [BSONDocument]? {
        staged.removeValue(forKey: target.normalised(for: .explain))
    }

    func peek(for target: TabTarget) -> [BSONDocument]? {
        staged[target.normalised(for: .explain)]
    }

    /// Test isolation.
    func reset() { staged.removeAll() }
}

// MARK: - Model

/// The Explain tab's view model (EXPLAIN-1/2).
///
/// Every number it publishes comes from one live `explain("executionStats")` command; there is
/// no fixture path outside ``installFixture(plan:phase:)``, which only the snapshot harness uses.
@MainActor
final class ExplainModel: ObservableObject, TabActions {

    // MARK: Phase

    enum Phase: Equatable {
        /// Nothing requested yet.
        case idle
        /// STATE-2: the command is in flight.
        case running
        /// A plan is on screen.
        case loaded
        /// STATE-3: the command failed; the message is already classified.
        case failed(String)

        var isRunning: Bool { self == .running }

        var failureText: String? {
            if case .failed(let message) = self { return message }
            return nil
        }
    }

    // MARK: Identity

    let session: MongoSession
    let profile: ConnectionProfile
    let target: TabTarget
    let tabID: UUID?

    private let actions: TabActionHub?
    private let toasts: ToastCenter
    private weak var coordinator: (any WorkspaceCoordinating)?
    private let settings: SettingsStore

    // MARK: Published state

    /// What is being explained. Replaced when the query bar stages a newer spec.
    @Published private(set) var source: ExplainSource
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var plan: ExplainPlan?
    @Published private(set) var ranAt: Date?
    /// Raw server text behind the STATE-3 banner.
    @Published private(set) var failureDetail: String?
    /// The collapsible raw explain JSON (EXPLAIN-2).
    @Published var rawExpanded = false

    private var runTask: Task<Void, Never>?
    /// Cached render of the raw reply, so toggling the disclosure does not re-serialise 40 KB.
    private var renderedRaw: RenderedJSON?
    /// Set by ``installFixture(plan:phase:ranAt:)`` so a snapshot render never dials a server.
    private var isFixture = false

    // MARK: Init

    init(
        session: MongoSession,
        profile: ConnectionProfile,
        target: TabTarget,
        source: ExplainSource,
        tabID: UUID? = nil,
        actions: TabActionHub? = nil,
        coordinator: (any WorkspaceCoordinating)? = nil,
        toasts: ToastCenter? = nil,
        settings: SettingsStore? = nil
    ) {
        self.session = session
        self.profile = profile
        self.target = target
        self.source = source
        self.tabID = tabID
        self.actions = actions
        self.coordinator = coordinator
        self.toasts = toasts ?? .shared
        self.settings = settings ?? .shared
    }

    /// Built by the tab-content registry: takes whatever the query bar or the aggregation builder
    /// staged for this namespace, and otherwise explains the collection's own `{ }` find.
    convenience init(context: TabContext, toasts: ToastCenter? = nil, settings: SettingsStore? = nil) {
        let database = context.target.database ?? ""
        let collection = context.target.collection ?? ""
        let settingsStore = settings ?? .shared
        let source: ExplainSource
        if let pipeline = AggregationExplainHandoff.shared.take(for: context.target) {
            source = .aggregate(db: database, coll: collection, pipeline: pipeline)
        } else if let spec = QueryExplainHandoff.shared.take(for: context.target) {
            source = .find(spec)
        } else {
            source = .defaultFind(
                database: database,
                collection: collection,
                limit: settingsStore.defaultQueryLimit
            )
        }
        self.init(
            session: context.session,
            profile: context.profile,
            target: context.target,
            source: source,
            tabID: context.tabID,
            actions: context.actions,
            coordinator: context.coordinator,
            toasts: toasts,
            settings: settingsStore
        )
    }

    // MARK: Derived

    var namespace: String { source.namespace }
    var database: String { source.database }
    var collection: String { source.collection }

    /// `Explained 12 s ago` under the header.
    var stalenessText: String? { RelativeTime.text(since: ranAt) }

    /// EXPLAIN-2: the burnt-orange banner's copy.
    var collectionScanMessage: String {
        "Full collection scan — no index supports this query."
    }

    var collectionScanDetail: String {
        var text = "MongoDB read every document in \(namespace) to answer this query"
        if let examined = plan?.metrics.docsExamined {
            text += " (\(ExplainFormat.count(examined)) examined)"
        }
        return text + ". Adding an index on the filtered fields turns the COLLSCAN into an IXSCAN."
    }

    /// `true` when the Indexes tab exists to be opened from the banner and the index card.
    var canOpenIndexes: Bool { coordinator != nil && TabContentRegistry.isRegistered(.indexes) }

    var openIndexesHelp: String {
        if canOpenIndexes { return "Open the Indexes tab for \(namespace)" }
        if !TabContentRegistry.isRegistered(.indexes) {
            return "The index-management tab is not installed in this build."
        }
        return "This Explain view is not hosted in a workspace window, so it cannot open a tab."
    }

    // MARK: Running (EXPLAIN-1)

    /// Runs `explain("executionStats")` for ``source``.
    func run() {
        runTask?.cancel()
        phase = .running
        failureDetail = nil
        syncChrome()

        let source = self.source
        runTask = Task { [weak self] in
            guard let self else { return }
            do {
                let reply: BSONDocument
                switch source {
                case .find(let spec):
                    reply = try await session.explain(spec)
                case .aggregate(let db, let coll, let pipeline):
                    reply = try await session.explainAggregate(db: db, coll: coll, pipeline: pipeline)
                }
                if Task.isCancelled { return }
                apply(ExplainParser.parse(reply))
            } catch let error as KalakiError {
                if error == .cancelled || Task.isCancelled { return }
                fail(error)
            } catch {
                if Task.isCancelled { return }
                fail(MongoErrorClassifier.classify(error))
            }
        }
    }

    /// Re-runs the same plan (EXPLAIN-2's ⟳ button and ⌘R).
    func rerun() { run() }

    /// Replaces the query being explained — used when the query bar stages a new spec while the
    /// tab is already open.
    func adopt(_ newSource: ExplainSource) {
        source = newSource
        plan = nil
        renderedRaw = nil
        run()
    }

    /// Picks up anything staged since the tab was built, then runs. Called from `onAppear`.
    func start() {
        guard !isFixture else { return }
        if let pipeline = AggregationExplainHandoff.shared.take(for: target) {
            source = .aggregate(db: database, coll: collection, pipeline: pipeline)
            plan = nil
            renderedRaw = nil
        } else if let spec = QueryExplainHandoff.shared.take(for: target) {
            source = .find(spec)
            plan = nil
            renderedRaw = nil
        }
        actions.map { hub in tabID.map { hub.attach(self, to: $0) } }
        if plan == nil, phase != .running { run() }
    }

    func stop() {
        runTask?.cancel()
        runTask = nil
    }

    /// Joins the in-flight explain. Only the self-tests need this; the app never blocks on it.
    func awaitRun() async { await runTask?.value }

    private func apply(_ parsed: ExplainPlan) {
        plan = parsed
        renderedRaw = nil
        ranAt = Date()
        phase = .loaded
        failureDetail = nil
        syncChrome()
    }

    private func fail(_ error: KalakiError) {
        phase = .failed(explainFailureText(error))
        failureDetail = Self.rawDetail(of: error)
        syncChrome()
    }

    /// The server's own words, kept verbatim behind "Details ⌄" (STATE-3).
    static func rawDetail(of error: KalakiError) -> String? {
        switch error {
        case .server(let code, let message):
            return code.map { "code \($0): \(message)" } ?? message
        case .permissionDenied(let message), .auth(let message), .network(let message), .tls(let message):
            return message
        case .parse, .timeout, .readOnlyProfile, .cancelled:
            return nil
        }
    }

    /// EXPLAIN-1 asks for "explain-not-supported errors handled": a server that refuses to
    /// explain (a view, an unsupported pipeline stage, an old wire version) answers with a plain
    /// server error, which would otherwise read as a mysterious command failure.
    private func explainFailureText(_ error: KalakiError) -> String {
        let message = error.localizedDescription
        guard case .server = error else { return message }
        let lowered = message.lowercased()
        if lowered.contains("explain") || lowered.contains("not supported") || lowered.contains("unsupported") {
            return "This query cannot be explained on \(namespace). " + message
        }
        return message
    }

    // MARK: Raw JSON (EXPLAIN-2)

    /// The raw reply rendered as coloured extended JSON, reusing the JSON view's renderer.
    func rawJSON() -> RenderedJSON {
        if let renderedRaw { return renderedRaw }
        guard let plan else { return .empty }
        let rendered = JSONSyntaxRenderer.render(
            document: plan.raw,
            settings: settings.displaySettings,
            characterBudget: Self.rawCharacterBudget
        )
        renderedRaw = rendered
        return rendered
    }

    /// Explain replies for a big pipeline run to tens of kilobytes; the disclosure renders the
    /// first slice and says so, exactly like the JSON view's VIEW-6 gate.
    static let rawCharacterBudget = 40_000

    func toggleRaw() { rawExpanded.toggle() }

    // MARK: Copy

    /// EXPLAIN-2: "explain output copyable".
    func copyRawJSON() {
        guard let plan else { return }
        Pasteboard.copy(BSONBridge.extendedJSON(plan.raw, flavor: .relaxed, pretty: true))
        toasts.success("Copied the explain output for \(namespace).")
    }

    func copyCommand() {
        Pasteboard.copy(source.mongoshText)
        toasts.success("Copied the mongosh command.")
    }

    func copyFailure() {
        guard let text = phase.failureText else { return }
        Pasteboard.copy([text, failureDetail].compactMap { $0 }.joined(separator: "\n\n"))
        toasts.success("Error copied")
    }

    // MARK: Navigation

    /// EXPLAIN-2: the COLLSCAN banner's "Open Indexes" button and the index card's link.
    func openIndexes() {
        guard canOpenIndexes else { return }
        coordinator?.openTab(kind: .indexes, target: target, inNewTab: false)
    }

    // MARK: Snapshot seam

    /// Installs a parsed plan directly. `ImageRenderer` is synchronous and cannot await a server,
    /// so this is the only way to rasterise the tab's states; the app never calls it.
    func installFixture(plan fixture: ExplainPlan?, phase fixturePhase: Phase, ranAt date: Date? = Date()) {
        plan = fixture
        renderedRaw = nil
        phase = fixturePhase
        ranAt = date
        isFixture = true
    }

    // MARK: TabActions

    var tabStatusText: String? {
        switch phase {
        case .idle: return nil
        case .running: return "Explaining \(namespace)…"
        case .failed(let message): return message
        case .loaded:
            guard let plan else { return nil }
            var parts: [String] = [plan.summary]
            if let ms = plan.metrics.executionMS { parts.append(ExplainFormat.milliseconds(ms)) }
            if let examined = plan.metrics.docsExamined {
                parts.append(ExplainFormat.count(examined) + " docs examined")
            }
            return parts.joined(separator: " · ")
        }
    }

    func supportedTabActions() -> Set<TabAction> { [.refresh] }

    func performTabAction(_ action: TabAction) {
        guard action == .refresh else { return }
        rerun()
    }

    private func syncChrome() {
        guard let tabID, let actions else { return }
        actions.synchronize(tab: tabID)
    }
}
