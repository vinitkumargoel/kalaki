import AppKit
import Foundation
import MongoKitten

/// Drives the export sheet (IMPEX-1 / IMPEX-3).
///
/// Every number it shows is live: the total comes from `countDocuments`, the CSV field list from
/// a real `$sample`-backed schema analysis or from a page of real documents, and the progress
/// from the streaming engine. There is no fixture path — the snapshot fixtures build a model and
/// push a state into it explicitly.
@MainActor
final class ExportModel: ObservableObject {

    /// Where the sheet is in its lifecycle (STATE-2 / STATE-3 / STATE-5).
    enum Phase: Equatable {
        case configuring
        case running
        case finished(ExportOutcome)
        case failed(KalakiError)
        case cancelled

        var isRunning: Bool { self == .running }
    }

    // MARK: Identity

    let session: MongoSession
    let database: String
    let collection: String
    let profile: ConnectionProfile
    /// The Documents tab's live query, when the sheet was raised from one.
    let activeQuery: QuerySpec?

    private let toasts: ToastCenter
    private let schemaCache: SchemaCache

    var namespaceText: String { "\(database).\(collection)" }

    /// `true` when the sheet can offer "current query results" — it needs a tab to read from.
    var canExportQueryResults: Bool { activeQuery != nil }

    // MARK: Published state

    @Published var options = ExportOptions()
    @Published private(set) var phase: Phase = .configuring
    @Published private(set) var progress = TransferProgress()
    @Published private(set) var totalCount: CountResult?
    @Published private(set) var countError: String?
    @Published private(set) var isLoadingFields = false
    @Published private(set) var fieldsError: String?
    /// Chosen with NSSavePanel, or set directly by a self-test.
    @Published var destination: URL?

    private var runTask: Task<Void, Never>?
    private var countTask: Task<Void, Never>?
    private var fieldsTask: Task<Void, Never>?

    // MARK: Init

    init(
        session: MongoSession,
        database: String,
        collection: String,
        profile: ConnectionProfile,
        activeQuery: QuerySpec? = nil,
        toasts: ToastCenter? = nil,
        schemaCache: SchemaCache? = nil
    ) {
        self.session = session
        self.database = database
        self.collection = collection
        self.profile = profile
        self.activeQuery = activeQuery
        self.toasts = toasts ?? .shared
        self.schemaCache = schemaCache ?? .shared
        if activeQuery != nil { options.scope = .queryResults }
    }

    deinit {
        runTask?.cancel()
        countTask?.cancel()
        fieldsTask?.cancel()
    }

    // MARK: Derived query

    /// The query the export runs, with the page window removed: an export covers every matching
    /// document, not just the page the tab is showing.
    var effectiveQuery: QuerySpec {
        var query: QuerySpec
        switch options.scope {
        case .wholeCollection:
            query = QuerySpec(db: database, coll: collection)
        case .queryResults:
            query = activeQuery ?? QuerySpec(db: database, coll: collection)
        }
        query.skip = 0
        query.limit = options.batchSize
        return query
    }

    /// Sentence under the scope picker, so the user can see exactly what will be written.
    var scopeSummary: String {
        switch options.scope {
        case .wholeCollection:
            return "Every document in \(namespaceText), ordered by _id."
        case .queryResults:
            guard let activeQuery else { return "No query is active in this tab." }
            var parts: [String] = []
            let filter = activeQuery.filter ?? [:]
            parts.append(filter.isEmpty
                ? "No filter"
                : "Filter " + BSONBridge.extendedJSON(value: filter, flavor: .shell, pretty: false))
            if let sort = activeQuery.sort, !sort.isEmpty {
                parts.append("sort " + BSONBridge.extendedJSON(value: sort, flavor: .shell, pretty: false))
            }
            if let projection = activeQuery.projection, !projection.isEmpty {
                parts.append("projection " + BSONBridge.extendedJSON(value: projection, flavor: .shell, pretty: false))
            }
            parts.append("the page limit is ignored — every match is written")
            return parts.joined(separator: " · ")
        }
    }

    /// Default file name offered by the save panel.
    var suggestedFileName: String {
        let stamp = KalakiFormatters.iso8601.string(from: Date())
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: ".", with: "-")
        return "\(database).\(collection)-\(stamp).\(options.format.fileExtension)"
    }

    // MARK: Loading

    /// Counts the documents in scope, so the progress bar is determinate (STATE-2).
    func loadCount() {
        countTask?.cancel()
        let query = effectiveQuery
        let session = self.session
        countTask = Task { [weak self] in
            do {
                let result = try await session.countDocuments(
                    db: query.db,
                    coll: query.coll,
                    filter: query.filter,
                    timeoutMS: 8_000
                )
                guard let self, !Task.isCancelled else { return }
                self.totalCount = result
                self.countError = nil
            } catch {
                guard let self, !Task.isCancelled else { return }
                let kalaki = MongoErrorClassifier.classify(error)
                guard kalaki != .cancelled else { return }
                self.totalCount = nil
                self.countError = kalaki.errorDescription ?? kalaki.headline
            }
        }
    }

    /// Fills the CSV field list — schema cache first (a real analysis), else the union of a page
    /// of real documents.
    func loadCSVFields(force: Bool = false) {
        guard force || options.csv.fields.isEmpty else { return }
        let cached = schemaCache.fieldPaths(connectionID: profile.id, namespace: namespaceText)
        if !cached.isEmpty, !force {
            options.csv.fields = cached.map { CSVExportField(path: $0) }
            fieldsError = nil
            return
        }

        fieldsTask?.cancel()
        isLoadingFields = true
        fieldsError = nil
        var probe = effectiveQuery
        probe.limit = 200
        let session = self.session
        fieldsTask = Task { [weak self] in
            do {
                let page = try await session.runQuery(probe)
                guard let self, !Task.isCancelled else { return }
                let paths = BSONFlatten.unionOfLeafPaths(page.docs)
                self.options.csv.fields = paths.map { CSVExportField(path: $0) }
                self.isLoadingFields = false
                self.fieldsError = paths.isEmpty ? "No documents matched, so there are no columns to pick." : nil
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.isLoadingFields = false
                let kalaki = MongoErrorClassifier.classify(error)
                guard kalaki != .cancelled else { return }
                self.fieldsError = kalaki.errorDescription ?? kalaki.headline
            }
        }
    }

    // MARK: Field list editing

    func toggleField(_ path: String) {
        guard let index = options.csv.fields.firstIndex(where: { $0.path == path }) else { return }
        options.csv.fields[index].isIncluded.toggle()
    }

    func moveField(_ path: String, by offset: Int) {
        guard let index = options.csv.fields.firstIndex(where: { $0.path == path }) else { return }
        let target = index + offset
        guard target >= 0, target < options.csv.fields.count else { return }
        options.csv.fields.swapAt(index, target)
    }

    func setAllFields(included: Bool) {
        for index in options.csv.fields.indices { options.csv.fields[index].isIncluded = included }
    }

    // MARK: Validation

    /// Why Export is disabled right now, or `nil` when it is ready.
    var blockingReason: String? {
        if phase.isRunning { return "An export is already running." }
        if options.scope == .queryResults, activeQuery == nil {
            return "This sheet was not opened from a Documents tab, so there is no query to export."
        }
        if options.format == .csv {
            if isLoadingFields { return "Still reading the field list." }
            if options.csv.includedPaths.isEmpty { return "Pick at least one CSV column." }
        }
        return nil
    }

    var canStart: Bool { blockingReason == nil }

    // MARK: Running

    /// Asks for a destination with `NSSavePanel`, then starts. Returns immediately.
    func chooseDestinationAndStart() {
        let panel = NSSavePanel()
        panel.title = "Export \(namespaceText)"
        panel.prompt = "Export"
        panel.nameFieldStringValue = suggestedFileName
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        destination = url
        start()
    }

    /// Starts the export against ``destination``.
    func start() {
        guard canStart, let destination else { return }
        runTask?.cancel()
        phase = .running
        progress = TransferProgress(processed: 0, total: totalCount.map { Int($0.value) })

        let request = ExportRequest(
            query: effectiveQuery,
            options: options,
            destination: destination,
            expectedTotal: totalCount.flatMap { $0.isEstimate ? nil : Int($0.value) }
        )
        let session = self.session
        // Captured as an immutable `let` so the sendable progress closure never reaches back
        // into a mutable `self` binding.
        let onProgress: @Sendable (TransferProgress) -> Void = { [weak self] update in
            let target = self
            Task { @MainActor in target?.progress = update }
        }

        runTask = Task { [weak self] in
            do {
                let outcome = try await ExportEngine.run(session: session, request: request, progress: onProgress)
                guard let self else { return }
                self.finish(outcome)
            } catch {
                guard let self else { return }
                let kalaki = MongoErrorClassifier.classify(error)
                if kalaki == .cancelled {
                    self.phase = .cancelled
                } else {
                    self.phase = .failed(kalaki)
                    self.toasts.error("Export failed — \(kalaki.errorDescription ?? kalaki.headline)")
                }
            }
        }
    }

    /// STATE-2 cancel: stops the run; the engine deletes the partial file.
    func cancel() {
        runTask?.cancel()
        runTask = nil
    }

    private func finish(_ outcome: ExportOutcome) {
        phase = .finished(outcome)
        progress = TransferProgress(
            processed: outcome.documentsWritten,
            total: outcome.documentsWritten,
            bytes: outcome.bytesWritten,
            elapsed: outcome.elapsed
        )
        let url = outcome.url
        toasts.success(
            "Exported \(ShortCount.exact(Int64(outcome.documentsWritten))) documents to \(url.lastPathComponent).",
            action: (label: "Reveal in Finder", run: { ExportModel.reveal(url) })
        )
    }

    /// STATE-5 toast action.
    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: Snapshot support

    /// Pushes a state for the snapshot harness. Never called by the app.
    func installPreviewState(
        phase: Phase,
        progress: TransferProgress = TransferProgress(),
        totalCount: CountResult? = nil,
        fields: [CSVExportField]? = nil,
        fieldsError: String? = nil,
        isLoadingFields: Bool = false
    ) {
        self.phase = phase
        self.progress = progress
        self.totalCount = totalCount
        self.fieldsError = fieldsError
        self.isLoadingFields = isLoadingFields
        if let fields { options.csv.fields = fields }
    }
}
