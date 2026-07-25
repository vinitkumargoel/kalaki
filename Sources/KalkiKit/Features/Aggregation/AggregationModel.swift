import AppKit
import Combine
import Foundation
import MongoKitten
import SwiftUI

// MARK: - Phase

/// Where the aggregation tab is in the run cycle (STATE-2 / STATE-3).
enum AggregationPhase: Equatable {
    case idle
    case running(elapsedMS: Double)
    case loaded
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

// MARK: - Stage preview

/// One stage's AGG-2 preview strip.
struct AggregationStagePreview: Equatable {
    var isLoading: Bool = false
    var documents: [BSONDocument] = []
    var elapsedMS: Double = 0
    var error: KalkiError?
    /// `true` once a run has completed, so "0 documents" can be distinguished from "not run yet".
    var hasResult: Bool = false

    static func == (lhs: AggregationStagePreview, rhs: AggregationStagePreview) -> Bool {
        lhs.isLoading == rhs.isLoading
            && lhs.elapsedMS == rhs.elapsedMS
            && lhs.error == rhs.error
            && lhs.hasResult == rhs.hasResult
            && lhs.documents.count == rhs.documents.count
    }
}

// MARK: - Editor mode

/// AGG-3: stage cards, or the whole pipeline as one array literal.
enum AggregationEditorMode: String, CaseIterable, Identifiable, Sendable {
    case stages
    case raw

    var id: String { rawValue }

    var title: String {
        switch self {
        case .stages: return "Stages"
        case .raw: return "Raw"
        }
    }
}

// MARK: - Model

/// The per-tab state object for an Aggregation tab (AGG-1 … AGG-5).
///
/// Everything it publishes comes from a live `MongoSession` call: the per-stage previews, the
/// result page, the view definition it seeds itself from and the destination count after a
/// `$out`. The only fixture seam is ``installPreviewState(page:phase:)``, which exists for the
/// snapshot harness — `ImageRenderer` is synchronous and cannot await a server.
@MainActor
final class AggregationModel: ObservableObject, TabActions {

    // MARK: Identity

    let tabID: UUID
    let database: String
    let collection: String
    let session: MongoSession
    let profile: ConnectionProfile
    let target: TabTarget

    private let settings: SettingsStore
    private let store: PipelineStore
    private let toasts: ToastCenter
    private let confirms: ConfirmCenter
    private weak var actionHub: TabActionHub?
    private weak var coordinator: (any WorkspaceCoordinating)?

    var namespace: CollectionNamespace { CollectionNamespace(database: database, collection: collection) }
    var namespaceText: String { "\(database).\(collection)" }
    /// CONN-8 — the write actions consult this before offering themselves.
    var isReadOnly: Bool { profile.isReadOnly }

    /// The collection the pipeline actually runs against. Equal to ``collection`` except when the
    /// tab was opened on a MongoDB view via CTX-3 "Edit Pipeline", where the view's own `viewOn`
    /// source is used so the stages are the view's stages, not stages on top of them.
    @Published private(set) var sourceCollection: String
    /// Set when this tab is editing an existing view's definition.
    @Published private(set) var editingViewName: String?

    // MARK: Published editor state

    @Published var pipeline: AggregationPipeline {
        didSet {
            guard pipeline != oldValue else { return }
            markEdited()
            schedulePreviewRefresh()
        }
    }

    @Published var mode: AggregationEditorMode = .stages

    /// The AGG-3 raw editor text. Kept in sync with ``pipeline`` when the mode switches.
    @Published var rawText: String = "[\n\n]"

    /// Parse failure of the raw editor — AGG-3 keeps the user in raw mode until it is fixed.
    @Published private(set) var rawError: QueryFieldIssue?

    /// AGG-2 global switch, for pipelines too heavy to preview on every keystroke.
    @Published var livePreviewEnabled = true {
        didSet {
            guard livePreviewEnabled != oldValue else { return }
            if livePreviewEnabled { schedulePreviewRefresh(immediate: true) }
        }
    }

    /// AGG-2 sample size. Seeded from Settings ▸ Query (which ships 10) and written back, so a
    /// change here is the new default for every aggregation tab.
    @Published var sampleSize: Int = AggregationModel.defaultSampleSize {
        didSet {
            guard sampleSize != oldValue else { return }
            settings.aggregationPreviewSampleSize = sampleSize
            schedulePreviewRefresh(immediate: true)
        }
    }

    /// Stage ids whose preview strip is open. Collapsed by default (AGG-2).
    @Published var expandedPreviews: Set<UUID> = []

    @Published private(set) var previews: [UUID: AggregationStagePreview] = [:]

    /// Caret jump requests, keyed by stage id, cleared once the editor applies them.
    @Published var caretRequests: [UUID: Int] = [:]

    /// AGG-1 operator picker.
    @Published var picker: AggregationPickerRequest?

    // MARK: Published result state

    @Published private(set) var phase: AggregationPhase = .idle
    @Published private(set) var page: QueryPage?
    @Published private(set) var pageSpec: PageSpec
    /// `true` while the result area is showing an explain plan rather than documents.
    @Published private(set) var isShowingExplain = false
    /// The pipeline the visible result came from, for Copy as mongosh on the results area.
    @Published private(set) var executedPipeline: [BSONDocument] = []

    /// STATE-9 — set by any edit, cleared by a save or a successful run.
    @Published private(set) var hasUnsavedChanges = false

    /// AGG-5 sheets.
    @Published var savePromptPresented = false
    @Published var createViewPromptPresented = false

    /// The documents model the shared Table / JSON / Tree renderers draw from (VIEW-1).
    let results: DocumentsModel

    // MARK: Private

    private var previewTasks: [UUID: Task<Void, Never>] = [:]
    private var previewDebounce: Task<Void, Never>?
    private var runTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var definitionTask: Task<Void, Never>?
    private var runStartedAt: Date?
    private var hasStarted = false
    private var isAdoptingHostedSort = false
    private var cancellables: Set<AnyCancellable> = []

    /// AGG-2 debounce, from the PRD ("debounced 600 ms after edits").
    static let previewDebounceSeconds: TimeInterval = 0.6
    static let defaultSampleSize = SettingsStore.Defaults.aggregationPreviewSampleSize
    static let sampleSizeRange = SettingsStore.aggregationPreviewSampleRange

    // MARK: - Init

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
        store: PipelineStore? = nil,
        toasts: ToastCenter? = nil,
        confirms: ConfirmCenter? = nil
    ) {
        let settings = settings ?? .shared
        self.tabID = tabID
        self.target = target
        self.database = database
        self.collection = collection
        self.session = session
        self.profile = profile
        self.actionHub = actionHub
        self.coordinator = coordinator
        self.settings = settings
        self.store = store ?? .shared
        self.toasts = toasts ?? .shared
        self.confirms = confirms ?? .shared
        self.sourceCollection = collection
        self.pageSpec = PageSpec(skip: 0, limit: settings.defaultQueryLimit)
        self.pipeline = AggregationPipeline()
        self.sampleSize = settings.aggregationPreviewSampleSize

        // The renderer carrier. It is never `start()`ed and never runs a find of its own: its
        // page is the aggregation's page, handed over below. Its profile copy is marked
        // read-only so the CRUD context menus stay disabled — aggregation output is computed,
        // not stored, and "edit this row" would target a document that may not exist.
        var rendererProfile = profile
        rendererProfile.isReadOnly = true
        self.results = DocumentsModel(
            tabID: tabID,
            target: target,
            database: database,
            collection: collection,
            session: session,
            profile: rendererProfile,
            settings: settings
        )

        observeHostedSort()
    }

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

    // MARK: - Lifecycle

    /// Called once when the tab appears: attaches to the chrome, restores the working draft (or
    /// the view's own definition) and, when there is something to preview, fills the previews.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        actionHub?.attach(self, to: tabID)
        // STATE-9: closing the tab with an unsaved pipeline asks first. The draft is autosaved
        // either way, so Discard never loses work — Save raises the "name this pipeline" sheet.
        actionHub?.registerCloseGuard(for: tabID) { [weak self] in
            guard let self, self.hasUnsavedChanges else { return .close }
            return .confirm(itemName: "this pipeline") { [weak self] in
                // The pipeline needs a name, so hand the user the AGG-5 sheet and keep the tab.
                self?.savePromptPresented = true
                return false
            }
        }
        loadDefinition()
    }

    /// Cancels everything in flight and persists the working draft, so closing a tab never
    /// destroys a half-built pipeline (STATE-9).
    func stop() {
        persistDraft()
        runTask?.cancel()
        tickTask?.cancel()
        definitionTask?.cancel()
        previewDebounce?.cancel()
        for task in previewTasks.values { task.cancel() }
        previewTasks.removeAll()
        runTask = nil
        tickTask = nil
        definitionTask = nil
        previewDebounce = nil
    }

    /// Reads `listCollections` for this namespace. A view seeds its own stages and runs against
    /// its `viewOn` source (CTX-3 "Edit Pipeline"); a plain collection restores the saved working
    /// draft, or starts with a single `$match`.
    private func loadDefinition() {
        let session = self.session
        let database = self.database
        let collection = self.collection
        definitionTask = Task { [weak self] in
            let infos = try? await session.listCollections(db: database)
            guard let self, !Task.isCancelled else { return }
            let info = infos?.first { $0.name == collection }
            if let info, info.isView,
               let viewOn = info.options.string(atPath: "viewOn"),
               let stages = (info.options["pipeline"] as? Document)?.values.compactMap({ $0 as? Document }),
               !stages.isEmpty {
                self.sourceCollection = viewOn
                self.editingViewName = collection
                self.adopt(
                    stages: stages.map {
                        AggregationStage(text: BSONBridge.extendedJSON(value: $0, flavor: .shell, pretty: true))
                    },
                    markingEdited: false
                )
            } else {
                self.restoreDraft()
            }
            self.actionHub?.synchronize(tab: self.tabID)
        }
    }

    private func restoreDraft() {
        if let saved = store.draft(for: namespace), !saved.isEmpty {
            adopt(
                stages: saved.map { AggregationStage(text: $0.text, isEnabled: $0.isEnabled) },
                markingEdited: false
            )
        } else if pipeline.stages.isEmpty {
            adopt(stages: [AggregationStage(operator: AggregationOperator.all[0])], markingEdited: false)
        }
    }

    private func adopt(stages: [AggregationStage], markingEdited: Bool) {
        pipeline.stages = stages
        rawText = pipeline.rawText
        rawError = nil
        if !markingEdited { hasUnsavedChanges = false }
    }

    private func markEdited() {
        hasUnsavedChanges = true
        actionHub?.synchronize(tab: tabID)
    }

    private func persistDraft() {
        guard editingViewName == nil else { return }
        let stages = pipeline.stages.map { SavedPipelineStage(text: $0.text, isEnabled: $0.isEnabled) }
        if stages.isEmpty {
            store.clearDraft(for: namespace)
        } else {
            store.setDraft(stages, for: namespace)
        }
    }

    // MARK: - Stage editing (AGG-1)

    func addStage(_ operatorValue: AggregationOperator, after id: UUID? = nil) {
        pipeline.insert(AggregationStage(operator: operatorValue), after: id ?? pipeline.stages.last?.id)
        rawText = pipeline.rawText
        picker = nil
    }

    func removeStage(id: UUID) {
        previewTasks[id]?.cancel()
        previewTasks[id] = nil
        previews[id] = nil
        expandedPreviews.remove(id)
        pipeline.remove(id: id)
        rawText = pipeline.rawText
    }

    func duplicateStage(id: UUID) {
        guard let index = pipeline.index(of: id) else { return }
        let source = pipeline.stages[index]
        pipeline.insert(AggregationStage(text: source.text, isEnabled: source.isEnabled), after: id)
        rawText = pipeline.rawText
    }

    func setEnabled(_ enabled: Bool, forStage id: UUID) {
        guard let index = pipeline.index(of: id), pipeline.stages[index].isEnabled != enabled else { return }
        pipeline.stages[index].isEnabled = enabled
        rawText = pipeline.rawText
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        pipeline.move(fromOffsets: source, toOffset: destination)
        rawText = pipeline.rawText
    }

    /// Moves one stage by a single position — the keyboard/menu equivalent of the drag handle.
    func moveStage(id: UUID, by delta: Int) {
        guard let index = pipeline.index(of: id) else { return }
        let destination = index + delta
        guard destination >= 0, destination < pipeline.stages.count else { return }
        let stage = pipeline.stages.remove(at: index)
        pipeline.stages.insert(stage, at: destination)
        rawText = pipeline.rawText
    }

    /// Drag-and-drop reorder: puts `id` where `targetID` currently sits.
    func moveStage(id: UUID, onto targetID: UUID) {
        guard id != targetID,
              let from = pipeline.index(of: id),
              let to = pipeline.index(of: targetID) else { return }
        let stage = pipeline.stages.remove(at: from)
        pipeline.stages.insert(stage, at: to)
        rawText = pipeline.rawText
    }

    func canMoveStage(id: UUID, by delta: Int) -> Bool {
        guard let index = pipeline.index(of: id) else { return false }
        let destination = index + delta
        return destination >= 0 && destination < pipeline.stages.count
    }

    func binding(forStage id: UUID) -> Binding<String> {
        Binding(
            get: { [weak self] in
                guard let self, let index = self.pipeline.index(of: id) else { return "" }
                return self.pipeline.stages[index].text
            },
            set: { [weak self] newValue in
                guard let self, let index = self.pipeline.index(of: id) else { return }
                guard self.pipeline.stages[index].text != newValue else { return }
                self.pipeline.stages[index].text = newValue
                self.rawText = self.pipeline.rawText
            }
        )
    }

    func togglePreview(stageID: UUID) {
        if expandedPreviews.contains(stageID) {
            expandedPreviews.remove(stageID)
            previewTasks[stageID]?.cancel()
            previewTasks[stageID] = nil
        } else {
            expandedPreviews.insert(stageID)
            refreshPreview(stageID: stageID)
        }
    }

    // MARK: - Raw mode (AGG-3)

    func setMode(_ newMode: AggregationEditorMode) {
        guard newMode != mode else { return }
        switch newMode {
        case .raw:
            rawText = pipeline.rawText
            rawError = nil
            mode = .raw
        case .stages:
            guard commitRawText() else { return }
            mode = .stages
        }
    }

    /// Parses the raw editor into stages. Returns `false` and leaves the user in raw mode with an
    /// inline error when the text does not parse (AGG-3).
    @discardableResult
    func commitRawText() -> Bool {
        do {
            let stages = try AggregationPipeline.stages(fromRawText: rawText, preserving: pipeline.stages)
            let changed = stages.map(\.text) != pipeline.stages.map(\.text)
                || stages.map(\.isEnabled) != pipeline.stages.map(\.isEnabled)
            pipeline.stages = stages
            rawError = nil
            if changed { markEdited() }
            return true
        } catch {
            rawError = QueryFieldIssue(error)
            return false
        }
    }

    /// Live validation while the user types in raw mode; never rewrites their text.
    func validateRawText() {
        do {
            _ = try AggregationPipeline.stages(fromRawText: rawText, preserving: pipeline.stages)
            rawError = nil
        } catch {
            rawError = QueryFieldIssue(error)
        }
    }

    // MARK: - Preview (AGG-2)

    private func schedulePreviewRefresh(immediate: Bool = false) {
        previewDebounce?.cancel()
        guard livePreviewEnabled, !expandedPreviews.isEmpty else { return }
        previewDebounce = Task { [weak self] in
            if !immediate {
                try? await Task.sleep(nanoseconds: UInt64(Self.previewDebounceSeconds * 1_000_000_000))
            }
            guard let self, !Task.isCancelled else { return }
            for id in self.expandedPreviews { self.refreshPreview(stageID: id) }
        }
    }

    /// Runs the pipeline **up to and including** `stageID` with a sample wrapper (AGG-2).
    func refreshPreview(stageID: UUID) {
        previewTasks[stageID]?.cancel()
        guard livePreviewEnabled else {
            previews[stageID] = AggregationStagePreview(
                isLoading: false,
                error: nil,
                hasResult: false
            )
            return
        }
        guard let prefix = pipeline.compiledPrefix(through: stageID) else {
            var preview = previews[stageID] ?? AggregationStagePreview()
            preview.isLoading = false
            preview.error = nil
            preview.hasResult = false
            preview.documents = []
            previews[stageID] = preview
            return
        }
        // A write stage previews nothing: running it would perform the write (AGG-5).
        if let last = prefix.last, AggregationPipeline.writeTarget(in: last, defaultDatabase: database) != nil {
            previews[stageID] = AggregationStagePreview(
                isLoading: false,
                documents: [],
                elapsedMS: 0,
                error: nil,
                hasResult: false
            )
            return
        }

        var preview = previews[stageID] ?? AggregationStagePreview()
        preview.isLoading = true
        preview.error = nil
        previews[stageID] = preview

        let session = self.session
        let database = self.database
        let collection = self.sourceCollection
        let size = sampleSize
        previewTasks[stageID] = Task { [weak self] in
            do {
                let page = try await session.aggregate(
                    db: database,
                    coll: collection,
                    pipeline: prefix,
                    page: PageSpec(skip: 0, limit: size)
                )
                guard let self, !Task.isCancelled else { return }
                self.previews[stageID] = AggregationStagePreview(
                    isLoading: false,
                    documents: page.docs,
                    elapsedMS: page.executionMS,
                    error: nil,
                    hasResult: true
                )
            } catch {
                guard let self, !Task.isCancelled else { return }
                let kalki = MongoErrorClassifier.classify(error)
                guard kalki != .cancelled else { return }
                self.previews[stageID] = AggregationStagePreview(
                    isLoading: false,
                    documents: [],
                    elapsedMS: 0,
                    error: kalki,
                    hasResult: true
                )
            }
        }
    }

    // MARK: - Running (AGG-4)

    /// `nil` when the pipeline is runnable, otherwise the reason — used as the disabled tooltip.
    var runBlockedReason: String? {
        if mode == .raw, rawError != nil {
            return "The pipeline array does not parse: \(rawError?.displayText ?? "")"
        }
        if pipeline.enabledStages.isEmpty {
            return "Add at least one enabled stage before running."
        }
        if let invalid = pipeline.firstInvalidEnabled {
            return "Stage \(invalid.index + 1) (\(invalid.stage.displayOperator)) does not parse: "
                + invalid.status.message
        }
        if let index = pipeline.misplacedWriteStageIndex {
            return "\(pipeline.stages[index].displayOperator) must be the last enabled stage — "
                + "MongoDB rejects a pipeline that continues after it."
        }
        if pipeline.writesToServer, isReadOnly {
            return "This connection is read-only. $out and $merge write to the server, so Kalki blocks the run."
        }
        return nil
    }

    var canRun: Bool { runBlockedReason == nil && !phase.isRunning }

    /// AGG-4 / AGG-5 entry point. Raises the write warning first when the pipeline ends in
    /// `$out` or `$merge`.
    func run(resetPage: Bool = true) {
        if mode == .raw, !commitRawText() { return }
        guard runBlockedReason == nil else { return }
        guard let compiled = pipeline.compiled else { return }

        if resetPage { pageSpec = PageSpec(skip: 0, limit: settings.defaultQueryLimit) }

        if let writeTarget = pipeline.writeTargets(defaultDatabase: database).last {
            Task { [weak self] in
                guard let self else { return }
                let confirmed = await self.confirms.destructive(
                    title: "Run a pipeline that writes to \(writeTarget.namespace)?",
                    message: "\(writeTarget.stage) writes the pipeline's output to "
                        + "\(writeTarget.namespace)."
                        + (writeTarget.stage == "$out"
                           ? " Everything already in that collection is replaced."
                           : " Matching documents in that collection are updated or inserted."),
                    confirmLabel: writeTarget.stage == "$out" ? "Replace collection" : "Merge into collection",
                    countText: BSONBridge.mongoshCommand(
                        database: self.database,
                        collection: self.sourceCollection,
                        pipeline: compiled
                    ),
                    prodWeight: self.profile.environment == .prod
                )
                guard confirmed else { return }
                self.executeWrite(compiled, target: writeTarget)
            }
            return
        }

        executeRead(compiled)
    }

    /// ⌘R / toolbar ⟳ — re-runs without moving the page window.
    func rerun() { run(resetPage: false) }

    func retry() { run(resetPage: false) }

    private func executeRead(_ compiled: [BSONDocument]) {
        runTask?.cancel()
        beginTicking()
        isShowingExplain = false
        executedPipeline = compiled

        let session = self.session
        let database = self.database
        let collection = self.sourceCollection
        let page = self.pageSpec
        let maxTimeMS = settings.defaultMaxTimeMS

        runTask = Task { [weak self] in
            do {
                let result = try await session.aggregate(
                    db: database,
                    coll: collection,
                    pipeline: compiled,
                    page: page,
                    maxTimeMS: maxTimeMS
                )
                guard let self, !Task.isCancelled else { return }
                self.finish(page: result)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.fail(MongoErrorClassifier.classify(error))
            }
        }
    }

    private func executeWrite(_ compiled: [BSONDocument], target writeTarget: AggregationWriteTarget) {
        runTask?.cancel()
        beginTicking()
        isShowingExplain = false
        executedPipeline = compiled

        let session = self.session
        let database = self.database
        let collection = self.sourceCollection

        runTask = Task { [weak self] in
            do {
                let outcome = try await session.runWritePipeline(
                    db: database,
                    coll: collection,
                    pipeline: compiled,
                    destination: (database: writeTarget.database, collection: writeTarget.collection)
                )
                guard let self, !Task.isCancelled else { return }
                self.finishWrite(outcome, target: writeTarget)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.fail(MongoErrorClassifier.classify(error))
            }
        }
    }

    private func finish(page result: QueryPage) {
        endTicking()
        page = result
        phase = .loaded
        // STATE-9: "edited since the last save or run". A plain collection's draft is persisted
        // below, so a successful run leaves nothing to lose. Editing a *view* is different: the
        // stored definition on the server is still the old one until the user saves it.
        if editingViewName == nil { hasUnsavedChanges = false }
        results.installPreviewState(page: result, count: nil, phase: .loaded)
        persistDraft()
        actionHub?.synchronize(tab: tabID)
    }

    private func finishWrite(
        _ outcome: (elapsedMS: Double, destinationCount: Int64?),
        target writeTarget: AggregationWriteTarget
    ) {
        endTicking()
        phase = .loaded
        page = QueryPage(docs: [], executionMS: outcome.elapsedMS, page: pageSpec)
        results.installPreviewState(page: page, count: nil, phase: .loaded)
        let countText = outcome.destinationCount.map { " — \(ShortCount.exact($0)) documents now in it" } ?? ""
        toasts.success("\(writeTarget.stage) wrote to \(writeTarget.namespace)\(countText).")
        coordinator?.refreshCollections(connectionID: profile.id, database: writeTarget.database)
        persistDraft()
        actionHub?.synchronize(tab: tabID)
    }

    private func fail(_ error: KalkiError) {
        endTicking()
        guard error != .cancelled else {
            phase = .idle
            return
        }
        phase = .error(error)
        actionHub?.synchronize(tab: tabID)
    }

    func cancel() {
        guard phase.isRunning else { return }
        runTask?.cancel()
        runTask = nil
        endTicking()
        phase = .idle
    }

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

    // MARK: - Paging (AGG-4)

    var canGoPreviousPage: Bool { !phase.isRunning && pageSpec.skip > 0 && !isShowingExplain }

    var canGoNextPage: Bool {
        guard !phase.isRunning, !isShowingExplain, let page else { return false }
        return page.mayHaveMore
    }

    func nextPage() {
        guard canGoNextPage else { return }
        pageSpec = pageSpec.next()
        run(resetPage: false)
    }

    func previousPage() {
        guard canGoPreviousPage else { return }
        pageSpec = pageSpec.previous()
        run(resetPage: false)
    }

    // MARK: - Explain (EXPLAIN-1 from the AGG tab)

    var canExplain: Bool {
        !pipeline.enabledStages.isEmpty
            && pipeline.compiled != nil
            && !pipeline.writesToServer
            && !phase.isRunning
    }

    /// Runs `explain("executionStats")` over the current pipeline and renders the plan in the
    /// result area, where the JSON and Tree views make it readable.
    func explain() {
        guard canExplain, let compiled = pipeline.compiled else { return }
        runTask?.cancel()
        beginTicking()
        executedPipeline = compiled

        let session = self.session
        let database = self.database
        let collection = self.sourceCollection

        runTask = Task { [weak self] in
            do {
                let plan = try await session.explainAggregate(
                    db: database,
                    coll: collection,
                    pipeline: compiled
                )
                guard let self, !Task.isCancelled else { return }
                self.endTicking()
                self.isShowingExplain = true
                let result = QueryPage(docs: [plan], executionMS: 0, page: PageSpec(skip: 0, limit: 1))
                self.page = result
                self.phase = .loaded
                self.results.viewMode = .tree
                self.results.installPreviewState(page: result, count: nil, phase: .loaded)
                self.actionHub?.synchronize(tab: self.tabID)
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.fail(MongoErrorClassifier.classify(error))
            }
        }
    }

    // MARK: - Saved pipelines (AGG-5)

    var savedPipelines: [SavedPipeline] { store.pipelines(for: namespace) }

    func savePipeline(name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        store.upsert(
            SavedPipeline(
                name: trimmed,
                namespace: namespace,
                stages: pipeline.stages.map { SavedPipelineStage(text: $0.text, isEnabled: $0.isEnabled) }
            )
        )
        hasUnsavedChanges = false
        savePromptPresented = false
        if let error = store.lastError {
            toasts.error(error)
        } else {
            toasts.success("Saved “\(trimmed)” for \(namespaceText).")
        }
        actionHub?.synchronize(tab: tabID)
    }

    /// Loads a saved pipeline, guarding unsaved work first (STATE-9).
    func load(_ saved: SavedPipeline) {
        Task { [weak self] in
            guard let self else { return }
            if self.hasUnsavedChanges {
                switch await self.confirms.unsavedChanges(itemName: "this pipeline") {
                case .cancel:
                    return
                case .save:
                    self.savePromptPresented = true
                    return
                case .discard:
                    break
                }
            }
            self.adopt(
                stages: saved.stages.map { AggregationStage(text: $0.text, isEnabled: $0.isEnabled) },
                markingEdited: false
            )
            self.toasts.success("Loaded “\(saved.name)”.")
            self.schedulePreviewRefresh(immediate: true)
        }
    }

    func removeSavedPipeline(id: UUID) {
        store.remove(id: id)
    }

    // MARK: - Copy as mongosh (AGG-5)

    var mongoshCommand: String {
        let stages = pipeline.compiled ?? pipeline.stages.compactMap { $0.isEnabled ? $0.status.document : nil }
        return BSONBridge.mongoshCommand(
            database: database,
            collection: sourceCollection,
            pipeline: stages
        )
    }

    func copyMongoshCommand() {
        Pasteboard.copy(mongoshCommand)
        toasts.success("Copied the mongosh pipeline.")
    }

    func copyError() {
        guard let error = phase.error else { return }
        Pasteboard.copy("\(database).\(sourceCollection)\n\(mongoshCommand)\n\(error.localizedDescription)")
        toasts.success("Copied the error details.")
    }

    // MARK: - Export to language (GAPS §3)

    /// The pipeline **exactly as ``MongoSession/aggregate(db:coll:pipeline:page:maxTimeMS:)``
    /// sends it**, page window included.
    ///
    /// The session appends the AGG-4 `$skip`/`$limit` window on the caller's behalf, so the array
    /// the user sees results from is one or two stages longer than ``AggregationPipeline/compiled``.
    /// Exporting the shorter one would hand over a snippet that reads the whole collection and
    /// returns a different number of rows than the tab is showing — the one thing an export must
    /// never do.
    ///
    /// A write pipeline is the exception, and for the same reason the session makes it one:
    /// MongoDB rejects any stage after `$out`/`$merge`, so nothing is appended there either.
    var executablePipeline: [BSONDocument]? {
        guard let compiled = pipeline.compiled else { return nil }
        guard !pipeline.writesToServer else { return compiled }
        var stages = compiled
        if pageSpec.skip > 0 { stages.append(["$skip": pageSpec.skip]) }
        stages.append(["$limit": pageSpec.limit])
        return stages
    }

    /// `nil` when there is something to export, otherwise the reason — the disabled tooltip.
    ///
    /// Deliberately not ``runBlockedReason``: a read-only connection may still export a `$out`
    /// pipeline, because generating text writes nothing anywhere (CONN-8 is about Kalki's own
    /// writes). Everything that would produce a snippet the server rejects is still refused.
    var codeExportBlockedReason: String? {
        if mode == .raw, rawError != nil {
            return "The pipeline array does not parse: \(rawError?.displayText ?? "")"
        }
        if pipeline.enabledStages.isEmpty {
            return "Add at least one enabled stage before exporting to a language."
        }
        if let invalid = pipeline.firstInvalidEnabled {
            return "Stage \(invalid.index + 1) (\(invalid.stage.displayOperator)) does not parse: "
                + invalid.status.message
        }
        if let index = pipeline.misplacedWriteStageIndex {
            return "\(pipeline.stages[index].displayOperator) must be the last enabled stage — "
                + "MongoDB rejects a pipeline that continues after it."
        }
        if executablePipeline == nil {
            return "Fix the stage that does not parse before exporting."
        }
        return nil
    }

    var canExportCode: Bool { codeExportBlockedReason == nil }

    /// What this tab publishes to the palette and to the context menus.
    var codeExportOffer: CodeExportOffer {
        let blocked = codeExportBlockedReason
        return CodeExportOffer(
            kind: .pipeline,
            namespace: "\(database).\(sourceCollection)",
            profile: profile,
            source: blocked == nil
                ? executablePipeline.map {
                    .aggregate(db: database, coll: sourceCollection, pipeline: $0)
                }
                : nil,
            blockedReason: blocked,
            toasts: toasts
        )
    }

    /// AGG-5 / CTX-3 "Export to Language…".
    func exportToLanguage() { codeExportOffer.present() }

    // MARK: - Create view (AGG-5)

    var createViewBlockedReason: String? {
        if isReadOnly {
            return "This connection is read-only. Creating a view writes to the database."
        }
        if pipeline.enabledStages.isEmpty { return "Add at least one enabled stage first." }
        if pipeline.compiled == nil { return "Fix the stage that does not parse first." }
        if pipeline.writesToServer {
            return "A view cannot contain $out or $merge — remove the write stage first."
        }
        return nil
    }

    func createView(named name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, createViewBlockedReason == nil, let compiled = pipeline.compiled else { return }
        createViewPromptPresented = false

        let session = self.session
        let database = self.database
        let viewOn = self.sourceCollection

        Task { [weak self] in
            do {
                try await session.createView(
                    db: database,
                    name: trimmed,
                    viewOn: viewOn,
                    pipeline: compiled
                )
                guard let self else { return }
                self.toasts.success(
                    "Created view \(database).\(trimmed).",
                    action: (label: "Open", run: { [weak self] in
                        guard let self else { return }
                        self.coordinator?.openTab(
                            kind: .documents,
                            target: TabTarget(connectionID: self.profile.id, database: database, collection: trimmed),
                            inNewTab: false
                        )
                    })
                )
                self.coordinator?.refreshCollections(connectionID: self.profile.id, database: database)
            } catch {
                guard let self else { return }
                self.toasts.error(
                    "Could not create the view: \(MongoErrorClassifier.classify(error).localizedDescription)"
                )
            }
        }
    }

    // MARK: - Results header text

    /// `1–50 · 24 ms`, or the explain marker.
    var resultRangeText: String? {
        guard let page else { return nil }
        let duration = "\(Int(page.executionMS.rounded())) ms"
        if isShowingExplain { return "explain plan · \(duration)" }
        guard !page.docs.isEmpty else { return "0 documents · \(duration)" }
        let first = page.page.skip + 1
        let last = page.page.skip + page.docs.count
        return "\(ShortCount.exact(Int64(first)))–\(ShortCount.exact(Int64(last))) · \(duration)"
    }

    var stageSummary: String {
        let enabled = pipeline.enabledStages.count
        let total = pipeline.stages.count
        let word = total == 1 ? "stage" : "stages"
        return enabled == total ? "\(total) \(word)" : "\(enabled) of \(total) \(word) enabled"
    }

    // MARK: - TabActions (SHELL-1 / SHELL-3)

    var tabStatusText: String? {
        var parts: [String] = ["\(database).\(sourceCollection)", stageSummary]
        if let editingViewName { parts.append("editing view \(editingViewName)") }
        if let resultRangeText { parts.append(resultRangeText) }
        if hasUnsavedChanges { parts.append("unsaved") }
        return parts.joined(separator: " · ")
    }

    func supportedTabActions() -> Set<TabAction> { [.refresh] }

    func performTabAction(_ action: TabAction) {
        switch action {
        case .refresh:
            rerun()
        case .insert, .export, .importData:
            break
        }
    }

    // MARK: - Hosted renderer

    /// The Table renderer's column-header click calls `DocumentsModel.applyHeaderSort`, which is a
    /// *find* on the collection — meaningless in an aggregation tab, and it would replace the
    /// pipeline's output with raw documents.
    ///
    /// Rather than leave that hazard in place (or fork the table), the hosted model's run is
    /// intercepted here and turned into what the click actually means: a trailing `$sort` stage on
    /// the pipeline, re-run. The find is cancelled before it can install a page, so what lands on
    /// screen is always the aggregation's own result.
    private func observeHostedSort() {
        results.$phase
            .sink { [weak self] phase in
                guard phase.isRunning else { return }
                Task { @MainActor [weak self] in self?.adoptHostedSort() }
            }
            .store(in: &cancellables)
    }

    private func adoptHostedSort() {
        guard !isAdoptingHostedSort, results.phase.isRunning else { return }
        isAdoptingHostedSort = true
        defer { isAdoptingHostedSort = false }
        results.cancel()

        let sortText = results.draft.sortText.trimmingCharacters(in: .whitespacesAndNewlines)
        applyTrailingSort(sortText.isEmpty ? nil : sortText)
        run(resetPage: true)
    }

    /// Replaces (or removes) the pipeline's trailing `$sort` stage.
    func applyTrailingSort(_ sortText: String?) {
        let trailingIndex = pipeline.stages.lastIndex { $0.isEnabled && $0.displayOperator == "$sort" }
        guard let sortText else {
            if let trailingIndex, trailingIndex == pipeline.stages.count - 1 {
                pipeline.stages.remove(at: trailingIndex)
                rawText = pipeline.rawText
            }
            return
        }
        let text = "{ $sort: \(sortText) }"
        if let trailingIndex, trailingIndex == pipeline.stages.count - 1 {
            pipeline.stages[trailingIndex].text = text
        } else {
            pipeline.stages.append(AggregationStage(text: text))
        }
        rawText = pipeline.rawText
    }

    // MARK: - Verification seam

    /// Installs a fixed result state so a snapshot case can render a loaded / error screen
    /// without a server. Never called from app code.
    func installPreviewState(
        stages: [AggregationStage]? = nil,
        page: QueryPage? = nil,
        phase: AggregationPhase = .loaded,
        previews: [UUID: AggregationStagePreview] = [:],
        expanded: Set<UUID> = [],
        explain: Bool = false,
        editingView: (name: String, viewOn: String)? = nil
    ) {
        hasStarted = true
        if let stages {
            pipeline.stages = stages
            rawText = pipeline.rawText
            hasUnsavedChanges = false
        }
        if let editingView {
            editingViewName = editingView.name
            sourceCollection = editingView.viewOn
        }
        self.page = page
        // After a real run these two always agree, because `finish(page:)` stores the page the
        // current `pageSpec` asked for. Adopting it here keeps an installed state self-consistent
        // — without it a fixture on page two would export a page-one window.
        if let page { pageSpec = page.page }
        self.phase = phase
        self.previews = previews
        self.expandedPreviews = expanded
        self.isShowingExplain = explain
        if explain { results.viewMode = .tree }
        if let page {
            results.installPreviewState(page: page, count: nil, phase: .loaded)
        }
    }
}

// MARK: - Picker request

/// Where the "＋ Add Stage" picker should insert what the user chooses (AGG-1).
struct AggregationPickerRequest: Identifiable, Equatable {
    let id = UUID()
    /// Insert after this stage; `nil` appends to the end.
    let afterStageID: UUID?
}
