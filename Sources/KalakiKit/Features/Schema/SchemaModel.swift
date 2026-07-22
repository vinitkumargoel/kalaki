import AppKit
import Foundation
import MongoKitten

// MARK: - Data source

/// The two live reads the schema tab needs. `MongoSession` is the production implementation;
/// the harness passes a document list straight in, so states can be rendered without a server.
protocol SchemaDataSource: Sendable {
    /// `$sample` of at most `n` documents.
    func sampleDocuments(db: String, coll: String, n: Int) async throws -> [BSONDocument]
    /// Collection size, used to clamp the sample and to report coverage honestly.
    func schemaDocumentCount(db: String, coll: String) async throws -> Int64
}

extension MongoSession: SchemaDataSource {
    func schemaDocumentCount(db: String, coll: String) async throws -> Int64 {
        try await countDocuments(db: db, coll: coll, filter: nil, timeoutMS: 5_000).value
    }
}

// MARK: - Model

/// Drives the Schema tab (SCHEMA-1..4): sample size, run/cancel, progress, the field tree and
/// the click-to-query actions.
@MainActor
final class SchemaAnalysisModel: ObservableObject, TabActions {

    /// STATE-1/2/3 phases of the tab.
    enum Phase: Equatable {
        case idle
        /// Waiting for `$sample` to come back — indeterminate, the server owns the time.
        case sampling
        /// Walking the sample; `Double` is 0…1.
        case analysing(Double)
        case loaded
        /// The collection holds no documents (STATE-1).
        case empty
        case failed
    }

    // MARK: Identity

    let connectionID: UUID
    let database: String
    let collection: String
    var namespace: String { database + "." + collection }

    private let source: SchemaDataSource
    private let coordinator: WorkspaceCoordinating?
    private let tabID: UUID?
    private let actionHub: TabActionHub?
    private let cache: SchemaCache
    private let options: SchemaAnalysisOptions

    // MARK: State

    /// Sample-size field (SCHEMA-1). Text, so a half-typed value never destroys the field.
    @Published var sampleSizeText: String {
        didSet { if sampleSizeText != oldValue { syncStatus() } }
    }

    @Published private(set) var phase: Phase = .idle {
        didSet { if phase != oldValue { syncStatus() } }
    }

    @Published private(set) var result: SchemaAnalysisResult?

    /// STATE-3 error surface — burnt-orange banner, never a swallowed print.
    @Published private(set) var errorText: String?
    @Published private(set) var errorDetail: String?

    /// Informational note, e.g. the sample being clamped to the collection size.
    @Published private(set) var infoNote: String?

    /// Display paths of expanded rows.
    @Published var expandedPaths: Set<String> = []

    /// Display path of the focused row, whose sample values / top values are shown.
    @Published var selectedPath: String?

    private var task: Task<Void, Never>?

    // MARK: Init

    init(
        connectionID: UUID,
        database: String,
        collection: String,
        source: SchemaDataSource,
        coordinator: WorkspaceCoordinating? = nil,
        tabID: UUID? = nil,
        actionHub: TabActionHub? = nil,
        cache: SchemaCache? = nil,
        defaultSampleSize: Int = SchemaAnalysisModel.defaultSampleSize,
        options: SchemaAnalysisOptions = .default
    ) {
        self.connectionID = connectionID
        self.database = database
        self.collection = collection
        self.source = source
        self.coordinator = coordinator
        self.tabID = tabID
        self.actionHub = actionHub
        self.cache = cache ?? SchemaCache.shared
        self.options = options
        self.sampleSizeText = String(defaultSampleSize)
    }

    convenience init(context: TabContext, cache: SchemaCache? = nil) {
        self.init(
            connectionID: context.target.connectionID,
            database: context.target.database ?? "",
            collection: context.target.collection ?? "",
            source: context.session,
            coordinator: context.coordinator,
            tabID: context.tabID,
            actionHub: context.actions,
            cache: cache
        )
    }

    deinit { task?.cancel() }

    // MARK: - Sample size

    /// SCHEMA-1 default. `UserDefaults` key so the Settings window can own it later without a
    /// change here; falls back to 1 000, the PRD default.
    nonisolated static let sampleSizeDefaultsKey = "schema.defaultSampleSize"

    nonisolated static var defaultSampleSize: Int {
        let stored = UserDefaults.standard.integer(forKey: sampleSizeDefaultsKey)
        return (1 ... maximumSampleSize).contains(stored) ? stored : 1_000
    }

    nonisolated static let maximumSampleSize = 50_000

    /// Parsed sample size, or `nil` when the field does not hold a usable number.
    var sampleSize: Int? {
        let trimmed = sampleSizeText.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
        guard let value = Int(trimmed), (1 ... Self.maximumSampleSize).contains(value) else { return nil }
        return value
    }

    var sampleSizeError: String? {
        sampleSize == nil
            ? "Sample size must be a whole number between 1 and \(ShortCount.exact(Int64(Self.maximumSampleSize)))."
            : nil
    }

    // MARK: - Derived UI state

    var isRunning: Bool {
        switch phase {
        case .sampling, .analysing: return true
        case .idle, .loaded, .empty, .failed: return false
        }
    }

    var canAnalyze: Bool { sampleSize != nil && !isRunning && !collection.isEmpty }

    var analyzeHelp: String {
        if collection.isEmpty { return "Open the Schema tab on a collection to analyze it." }
        if let sampleSizeError { return sampleSizeError }
        if isRunning { return "Analysis in progress — Cancel first." }
        return "Sample \(sampleSizeText) documents and infer the schema"
    }

    /// 0…1 while the sample is being walked; `nil` while the server is still sampling
    /// (indeterminate progress, STATE-2).
    var progressFraction: Double? {
        if case .analysing(let fraction) = phase { return fraction }
        return nil
    }

    var progressLabel: String {
        switch phase {
        case .sampling: return "Sampling \(sampleSizeText) documents…"
        case .analysing(let fraction): return "Analyzing… \(SchemaFormat.percent(fraction))"
        default: return ""
        }
    }

    /// Rows the outline currently shows, respecting ``expandedPaths``.
    var visibleRows: [SchemaFieldNode] {
        guard let result else { return [] }
        var rows: [SchemaFieldNode] = []
        func walk(_ nodes: [SchemaFieldNode]) {
            for node in nodes {
                rows.append(node)
                if expandedPaths.contains(node.displayPath) { walk(node.children) }
            }
        }
        walk(result.fields)
        return rows
    }

    var selectedNode: SchemaFieldNode? {
        guard let selectedPath else { return nil }
        return result?.node(displayPath: selectedPath)
    }

    // MARK: - Running (SCHEMA-1)

    /// Samples and analyses. Supersedes any run already in flight.
    func analyze() {
        guard let size = sampleSize, !collection.isEmpty else { return }
        task?.cancel()
        errorText = nil
        errorDetail = nil
        infoNote = nil
        phase = .sampling

        let database = self.database
        let collection = self.collection
        let source = self.source
        let options = self.options
        let namespace = self.namespace

        task = Task { [weak self] in
            do {
                let total = await Self.documentCount(source: source, db: database, coll: collection)
                try Task.checkCancellation()

                if let total, total == 0 {
                    await MainActor.run {
                        guard let self else { return }
                        self.result = nil
                        self.phase = .empty
                    }
                    return
                }

                var effective = size
                if let total, total < Int64(size) {
                    effective = Int(total)
                    let note = "Collection holds \(ShortCount.exact(total)) documents — sampled all of them "
                        + "instead of \(ShortCount.exact(Int64(size)))."
                    await MainActor.run { self?.infoNote = note }
                }

                let clock = ContinuousClock()
                let sampleStart = clock.now
                let documents = try await source.sampleDocuments(db: database, coll: collection, n: effective)
                let samplingMS = Self.milliseconds(since: sampleStart, clock: clock)
                try Task.checkCancellation()

                if documents.isEmpty {
                    await MainActor.run {
                        guard let self else { return }
                        self.result = nil
                        self.phase = .empty
                    }
                    return
                }

                await MainActor.run { self?.phase = .analysing(0) }

                let analysis = try await Task.detached(priority: .userInitiated) { () -> SchemaAnalysisResult in
                    try SchemaAnalyzer.analyse(
                        documents: documents,
                        namespace: namespace,
                        requestedSampleSize: size,
                        effectiveSampleSize: effective,
                        collectionDocumentCount: total,
                        samplingMilliseconds: samplingMS,
                        options: options,
                        progress: { fraction in
                            Task { @MainActor [weak self] in
                                guard let self, self.isRunning else { return }
                                self.phase = .analysing(fraction)
                            }
                        }
                    )
                }.value

                try Task.checkCancellation()
                await MainActor.run { self?.finish(with: analysis) }
            } catch is CancellationError {
                await MainActor.run { self?.finishCancelled() }
            } catch {
                await MainActor.run { self?.fail(with: error) }
            }
        }
    }

    /// Runs an analysis and waits for it to settle — how the self-tests and unit tests drive the
    /// real state machine (the app itself never blocks on a run).
    func analyzeAndWait() async {
        analyze()
        await task?.value
    }

    /// STATE-2 cancel. The in-flight server call and the walk both stop.
    func cancel() {
        guard isRunning else { return }
        task?.cancel()
        task = nil
        finishCancelled()
    }

    private func finish(with analysis: SchemaAnalysisResult) {
        result = analysis
        phase = analysis.fields.isEmpty ? .empty : .loaded
        expandedPaths = Self.defaultExpansion(for: analysis)
        if selectedPath == nil || analysis.node(displayPath: selectedPath ?? "") == nil {
            selectedPath = analysis.fields.first?.displayPath
        }
        cache.store(analysis, connectionID: connectionID)
        if analysis.truncated {
            infoNote = [
                infoNote,
                "Some branches were not walked: the analyzer stops at \(options.maximumDepth) levels deep, "
                    + "\(options.maximumFieldsPerLevel) fields per level and "
                    + "\(options.maximumArrayElementsPerValue) array elements per value.",
            ]
            .compactMap { $0 }
            .joined(separator: " ")
        }
        task = nil
    }

    private func finishCancelled() {
        phase = result == nil ? .idle : .loaded
        ToastCenter.shared.warning("Schema analysis cancelled")
        task = nil
    }

    private func fail(with error: Error) {
        let kalaki = error as? KalakiError
        errorText = kalaki?.errorDescription ?? error.localizedDescription
        errorDetail = String(describing: error)
        phase = .failed
        task = nil
    }

    private static func documentCount(source: SchemaDataSource, db: String, coll: String) async -> Int64? {
        // A failed count must not fail the analysis: it only clamps the sample and feeds the
        // coverage line, so a server that refuses `count` still gets a schema.
        try? await source.schemaDocumentCount(db: db, coll: coll)
    }

    private static func milliseconds(since start: ContinuousClock.Instant, clock: ContinuousClock) -> Double {
        let duration = clock.now - start
        return Double(duration.components.seconds) * 1_000 + Double(duration.components.attoseconds) / 1e15
    }

    /// Top-level fields and their `items[]` children start expanded; everything deeper is folded.
    static func defaultExpansion(for result: SchemaAnalysisResult) -> Set<String> {
        var paths: Set<String> = []
        func walk(_ nodes: [SchemaFieldNode]) {
            for node in nodes where node.hasChildren {
                if node.depth <= 1 {
                    paths.insert(node.displayPath)
                    walk(node.children)
                }
            }
        }
        walk(result.fields)
        return paths
    }

    // MARK: - Outline interaction

    func isExpanded(_ node: SchemaFieldNode) -> Bool { expandedPaths.contains(node.displayPath) }

    func toggleExpansion(_ node: SchemaFieldNode) {
        guard node.hasChildren else { return }
        if expandedPaths.contains(node.displayPath) {
            expandedPaths.remove(node.displayPath)
        } else {
            expandedPaths.insert(node.displayPath)
        }
    }

    func select(_ node: SchemaFieldNode) {
        selectedPath = selectedPath == node.displayPath ? nil : node.displayPath
    }

    /// NFR-2: ↑/↓ walk the visible outline so the field-detail panel, the "use as filter" run
    /// action and the copy action are all reachable without a mouse.
    func moveSelection(by delta: Int) {
        let rows = visibleRows
        guard !rows.isEmpty else { return }
        guard
            let current = selectedPath,
            let index = rows.firstIndex(where: { $0.displayPath == current })
        else {
            selectedPath = (delta < 0 ? rows.last : rows.first)?.displayPath
            return
        }
        selectedPath = rows[min(max(index + delta, 0), rows.count - 1)].displayPath
    }

    /// NFR-2: ← collapses the selected row (or steps to its parent), → expands it — the standard
    /// macOS outline keys.
    func moveDisclosure(expanding: Bool) {
        guard let node = selectedNode else { return }
        if expanding {
            guard node.hasChildren, !expandedPaths.contains(node.displayPath) else { return }
            expandedPaths.insert(node.displayPath)
        } else if expandedPaths.contains(node.displayPath) {
            expandedPaths.remove(node.displayPath)
        } else if let parent = visibleRows.last(where: {
            $0.displayPath.count < node.displayPath.count && node.displayPath.hasPrefix($0.displayPath)
        }) {
            selectedPath = parent.displayPath
        }
    }

    func expandAll() {
        guard let result else { return }
        expandedPaths = Set(result.allNodes.filter(\.hasChildren).map(\.displayPath))
    }

    func collapseAll() {
        expandedPaths = []
    }

    var canExpandAll: Bool {
        guard let result else { return false }
        return result.allNodes.contains { $0.hasChildren && !expandedPaths.contains($0.displayPath) }
    }

    var canCollapseAll: Bool { !expandedPaths.isEmpty }

    // MARK: - Click to query (SCHEMA-4)

    /// Seeds the filter into the Documents tab and focuses it.
    func run(_ action: SchemaQueryAction) {
        let request = SchemaQueryHandoff.Request(
            connectionID: connectionID,
            database: database,
            collection: collection,
            filter: action.filter,
            path: action.path
        )
        let delivered = SchemaQueryHandoff.send(request)

        coordinator?.openTab(
            kind: .documents,
            target: TabTarget(connectionID: connectionID, database: database, collection: collection),
            inNewTab: false
        )

        if delivered {
            ToastCenter.shared.success("Documents filtered by \(request.filterText)")
        } else {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(request.filterText, forType: .string)
            ToastCenter.shared.warning(
                "Documents module is not in this build — \(request.filterText) copied to the clipboard"
            )
        }
    }

    /// Copies a filter without leaving the tab.
    func copy(_ action: SchemaQueryAction) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(action.filterText, forType: .string)
        ToastCenter.shared.success("Filter copied")
    }

    // MARK: - Harness seam

    /// Installs a finished (or failed) state without touching a server.
    ///
    /// `ImageRenderer` is synchronous, so a snapshot can never await a live analysis; the *app*
    /// never calls this — every state the running app shows comes from ``analyze()``. Live
    /// behaviour is covered by `--selftest schema` instead.
    func installHarnessState(
        result: SchemaAnalysisResult? = nil,
        phase: Phase,
        error: (text: String, detail: String)? = nil,
        infoNote: String? = nil,
        selectedPath: String? = nil,
        expandAll: Bool = false
    ) {
        self.result = result
        self.errorText = error?.text
        self.errorDetail = error?.detail
        self.infoNote = infoNote
        self.phase = phase
        if let result {
            expandedPaths = expandAll
                ? Set(result.allNodes.filter(\.hasChildren).map(\.displayPath))
                : Self.defaultExpansion(for: result)
        }
        self.selectedPath = selectedPath
    }

    // MARK: - TabActions (SHELL-1/3)

    var tabStatusText: String? {
        switch phase {
        case .idle: return "Not analyzed"
        case .sampling, .analysing: return progressLabel
        case .empty: return "Nothing to sample"
        case .failed: return errorText.map { "Analysis failed — \($0)" }
        case .loaded:
            guard let result else { return nil }
            var text = result.summaryText
            if result.mixedTypeFieldCount > 0 {
                text += " · \(result.mixedTypeFieldCount) mixed-type"
            }
            return text
        }
    }

    func supportedTabActions() -> Set<TabAction> { [.refresh] }

    func performTabAction(_ action: TabAction) {
        guard action == .refresh else { return }
        analyze()
    }

    /// Publishes status text into the shell's status bar.
    func attachToShell() {
        guard let tabID, let actionHub else { return }
        actionHub.attach(self, to: tabID)
    }

    private func syncStatus() {
        guard let tabID, let actionHub else { return }
        actionHub.synchronize(tab: tabID)
    }
}
