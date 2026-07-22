import AppKit
import Foundation
import MongoKitten
import UniformTypeIdentifiers

/// Drives the three-step import wizard (IMPEX-2 / IMPEX-3).
///
/// Step ① picks a file, sniffs its format and shows the first 20 rows exactly as they appear on
/// disk. Step ② maps CSV columns to fields and types (JSON passes through with extended-JSON
/// parsing). Step ③ chooses the target mode, the batch size and the error policy. Running
/// streams the file into the collection and lands on a summary with per-row errors.
@MainActor
final class ImportModel: ObservableObject {

    /// The wizard's three steps plus the two run states.
    enum Step: Int, CaseIterable, Identifiable {
        case file
        case mapping
        case options
        case running
        case summary

        var id: Int { rawValue }

        /// Only the first three appear in the step indicator.
        static var wizardSteps: [Step] { [.file, .mapping, .options] }

        var title: String {
            switch self {
            case .file: return "File"
            case .mapping: return "Mapping"
            case .options: return "Options"
            case .running: return "Importing"
            case .summary: return "Summary"
            }
        }

        var isWizard: Bool { Self.wizardSteps.contains(self) }
    }

    // MARK: Identity

    let session: MongoSession
    let database: String
    let collection: String
    let profile: ConnectionProfile

    private let toasts: ToastCenter
    /// NAV-5: called after a run that wrote anything, so the tab and the sidebar catch up.
    var onCompleted: ((ImportSummary) -> Void)?

    var namespaceText: String { "\(database).\(collection)" }
    var isReadOnly: Bool { profile.isReadOnly }

    // MARK: Published state

    @Published private(set) var step: Step = .file
    @Published private(set) var fileURL: URL?
    @Published private(set) var fileSizeBytes: Int64 = 0
    @Published private(set) var previewRows: [String] = []
    @Published private(set) var previewRecords: [[String]] = []
    @Published private(set) var headerRow: [String] = []
    @Published private(set) var fileError: String?
    @Published var options = ImportOptions()
    @Published private(set) var progress = TransferProgress()
    @Published private(set) var summary: ImportSummary?
    @Published private(set) var runError: KalakiError?

    private var runTask: Task<Void, Never>?

    // MARK: Init

    init(
        session: MongoSession,
        database: String,
        collection: String,
        profile: ConnectionProfile,
        toasts: ToastCenter? = nil
    ) {
        self.session = session
        self.database = database
        self.collection = collection
        self.profile = profile
        self.toasts = toasts ?? .shared
    }

    deinit { runTask?.cancel() }

    // MARK: Step ① — file

    /// Opens `NSOpenPanel` and loads whatever the user picked.
    func chooseFile() {
        let panel = NSOpenPanel()
        panel.title = "Import into \(namespaceText)"
        panel.prompt = "Choose"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        var types: [UTType] = [.json, .commaSeparatedText, .plainText]
        if let ndjson = UTType(filenameExtension: "ndjson") { types.append(ndjson) }
        panel.allowedContentTypes = types
        guard panel.runModal() == .OK, let url = panel.url else { return }
        load(url: url)
    }

    /// Loads a file: sniffs the format, builds the raw preview and (for CSV) the mappings.
    ///
    /// Every failure lands in ``fileError`` and leaves the wizard on step ① — malformed input is
    /// never allowed to reach the run (STATE-3).
    func load(url: URL) {
        fileURL = nil
        previewRows = []
        previewRecords = []
        headerRow = []
        fileError = nil
        summary = nil
        runError = nil

        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            fileSizeBytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
            let head = try ChunkedTextReader.head(of: url, limit: Self.previewByteLimit)
            guard !head.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                fileError = "\(url.lastPathComponent) is empty."
                return
            }
            fileURL = url
            options.format = ImportFormat.detect(
                fileExtension: url.pathExtension,
                firstBytes: String(head.prefix(64))
            )
            buildPreview(from: head, isWholeFile: head.utf8.count < Self.previewByteLimit)
        } catch {
            fileError = "Could not read \(url.lastPathComponent) — \(error.localizedDescription)"
        }
    }

    /// Re-reads the preview after the user overrides the detected format or delimiter.
    func reloadPreview() {
        guard let fileURL else { return }
        do {
            let head = try ChunkedTextReader.head(of: fileURL, limit: Self.previewByteLimit)
            buildPreview(from: head, isWholeFile: head.utf8.count < Self.previewByteLimit)
            fileError = nil
        } catch {
            fileError = "Could not read \(fileURL.lastPathComponent) — \(error.localizedDescription)"
        }
    }

    /// Builds the preview from the head of the file.
    ///
    /// `isWholeFile` says whether `head` is the entire file rather than a 256 KB prefix: only
    /// then may the trailing record be flushed, because a prefix's last row is usually cut in
    /// half and showing half a row as a row would be a lie.
    private func buildPreview(from head: String, isWholeFile: Bool) {
        switch options.format {
        case .jsonArray, .ndjson:
            let scanner = JSONDocumentScanner()
            var rows: [String] = []
            let collect: (JSONStreamElement) -> Void = { element in
                guard rows.count < Self.previewRowLimit else { return }
                switch element {
                case .document(let text, _): rows.append(text)
                case .failure(_, let excerpt, let line): rows.append("row \(line): \(excerpt)")
                }
            }
            scanner.consume(head, emit: collect)
            if isWholeFile { scanner.finish(emit: collect) }
            previewRows = rows
            previewRecords = []
            headerRow = []
            options.mappings = []
            if rows.isEmpty {
                fileError = "No JSON documents were found in the first 256 KB of this file."
            }

        case .csv:
            options.delimiter = CSVDelimiter.detect(in: head.split(separator: "\n").first.map(String.init) ?? "")
            let parser = CSVRecordParser(delimiter: options.delimiter.character)
            var records: [[String]] = []
            let collect: ([String]) -> Void = { record in
                if records.count <= Self.previewRowLimit { records.append(record) }
            }
            parser.consume(head, emit: collect)
            if isWholeFile { parser.finish(emit: collect) }
            guard !records.isEmpty else {
                fileError = "No CSV rows were found in the first 256 KB of this file."
                return
            }
            headerRow = options.hasHeaderRow
                ? records[0]
                : (0 ..< records[0].count).map { "field\($0 + 1)" }
            let bodyRows = options.hasHeaderRow ? Array(records.dropFirst()) : records
            previewRecords = Array(bodyRows.prefix(Self.previewRowLimit))
            previewRows = previewRecords.map { CSVLine.join($0, delimiter: options.delimiter.character) }
            options.mappings = Self.mappings(header: headerRow, sampleRows: previewRecords)
        }
    }

    /// Guessed column mappings for a CSV header plus its sample rows.
    static func mappings(header: [String], sampleRows: [[String]]) -> [CSVColumnMapping] {
        header.enumerated().map { index, column in
            let samples = sampleRows.compactMap { index < $0.count ? $0[index] : nil }
            let name = CSVValueCoding.fieldName(forHeader: column, index: index)
            return CSVColumnMapping(
                column: column.isEmpty ? name : column,
                field: name,
                type: CSVValueCoding.guessType(samples: samples)
            )
        }
    }

    static let previewRowLimit = 20

    /// How much of the file the preview reads. Enough for 20 rows of anything realistic, small
    /// enough that choosing a multi-gigabyte file is still instant.
    static let previewByteLimit = 256 * 1024

    // MARK: Step ② — mapping

    func setField(_ field: String, forColumn column: String) {
        guard let index = options.mappings.firstIndex(where: { $0.column == column }) else { return }
        options.mappings[index].field = field
    }

    func setType(_ type: CSVValueType, forColumn column: String) {
        guard let index = options.mappings.firstIndex(where: { $0.column == column }) else { return }
        options.mappings[index].type = type
    }

    func setDateFormat(_ format: String, forColumn column: String) {
        guard let index = options.mappings.firstIndex(where: { $0.column == column }) else { return }
        options.mappings[index].dateFormat = format
    }

    func toggleSkip(column: String) {
        guard let index = options.mappings.firstIndex(where: { $0.column == column }) else { return }
        options.mappings[index].isSkipped.toggle()
    }

    /// Why the mapping step is not valid yet, or `nil`.
    var mappingIssue: String? {
        guard options.format == .csv else { return nil }
        let active = options.activeMappings
        if active.isEmpty { return "Every column is skipped — nothing would be imported." }
        if active.contains(where: { $0.field.trimmingCharacters(in: .whitespaces).isEmpty }) {
            return "Every included column needs a field name."
        }
        var seen = Set<String>()
        for mapping in active where !seen.insert(mapping.field).inserted {
            return "Two columns map to '\(mapping.field)'. Field names must be unique."
        }
        return nil
    }

    // MARK: Navigation

    var canGoBack: Bool { step == .mapping || step == .options }

    var canGoNext: Bool { nextBlockingReason == nil }

    /// Why Next is disabled, or `nil`.
    var nextBlockingReason: String? {
        switch step {
        case .file:
            if fileURL == nil { return "Choose a file to import." }
            if let fileError { return fileError }
            return nil
        case .mapping:
            return mappingIssue
        case .options:
            if isReadOnly { return ConnectionContextMenu.readOnlyHelp }
            return nil
        case .running, .summary:
            return nil
        }
    }

    func back() {
        switch step {
        case .mapping: step = .file
        case .options: step = .mapping
        default: break
        }
    }

    func next() {
        guard canGoNext else { return }
        switch step {
        case .file: step = .mapping
        case .mapping: step = .options
        default: break
        }
    }

    // MARK: Step ③ — run

    /// Why Import is disabled, or `nil`.
    var runBlockingReason: String? {
        if isReadOnly { return ConnectionContextMenu.readOnlyHelp }
        if fileURL == nil { return "Choose a file to import." }
        if let issue = mappingIssue { return issue }
        return nil
    }

    var canRun: Bool { runBlockingReason == nil }

    func start() {
        guard canRun, let fileURL else { return }
        runTask?.cancel()
        step = .running
        summary = nil
        runError = nil
        progress = TransferProgress()

        let request = ImportRequest(
            url: fileURL,
            database: database,
            collection: collection,
            options: options
        )
        let session = self.session
        let onProgress: @Sendable (TransferProgress) -> Void = { [weak self] update in
            let target = self
            Task { @MainActor in target?.progress = update }
        }

        runTask = Task { [weak self] in
            do {
                let result = try await ImportEngine.run(session: session, request: request, progress: onProgress)
                guard let self else { return }
                self.finish(result)
            } catch {
                guard let self else { return }
                let kalaki = MongoErrorClassifier.classify(error)
                self.runError = kalaki
                self.step = .summary
                self.toasts.error("Import failed — \(kalaki.errorDescription ?? kalaki.headline)")
            }
        }
    }

    /// STATE-2 cancel. Rows already written stay written; the summary says so.
    func cancel() {
        runTask?.cancel()
    }

    private func finish(_ result: ImportSummary) {
        summary = result
        step = .summary
        if result.succeeded > 0 { onCompleted?(result) }

        let headline = "\(namespaceText): \(result.headline)"
        if result.wasCancelled {
            toasts.warning("Import cancelled — \(headline)")
        } else if result.failed > 0 {
            toasts.warning("Imported with errors — \(headline)")
        } else {
            toasts.success("Imported \(ShortCount.exact(Int64(result.succeeded))) documents into \(namespaceText).")
        }
    }

    // MARK: Summary actions

    /// Copies every collected error, one `row N — message` per line.
    func copyErrors() {
        guard let summary, !summary.errors.isEmpty else { return }
        Pasteboard.copy(summary.errors.map(\.summaryLine).joined(separator: "\n"))
        toasts.success("Copied \(summary.errors.count) error line\(summary.errors.count == 1 ? "" : "s").")
    }

    /// Writes the `.json` error report through `NSSavePanel`.
    func exportErrorReport() {
        guard let summary, let fileURL else { return }
        let panel = NSSavePanel()
        panel.title = "Export error report"
        panel.prompt = "Save"
        panel.nameFieldStringValue = fileURL.deletingPathExtension().lastPathComponent + "-import-errors.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        writeErrorReport(to: url, summary: summary, source: fileURL)
    }

    /// The testable half of ``exportErrorReport()``.
    @discardableResult
    func writeErrorReport(to url: URL, summary: ImportSummary, source: URL) -> Bool {
        let text = summary.errorReportJSON(source: source, namespace: namespaceText)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            toasts.success(
                "Wrote the error report to \(url.lastPathComponent).",
                action: (label: "Reveal in Finder", run: { ExportModel.reveal(url) })
            )
            return true
        } catch {
            toasts.error("Could not write the error report — \(error.localizedDescription)")
            return false
        }
    }

    /// Back to step ① for another file.
    func startOver() {
        runTask?.cancel()
        step = .file
        summary = nil
        runError = nil
        progress = TransferProgress()
    }

    // MARK: Snapshot support

    /// Pushes a state for the snapshot harness. Never called by the app.
    func installPreviewState(
        step: Step,
        fileURL: URL? = nil,
        fileSizeBytes: Int64 = 0,
        previewRows: [String] = [],
        previewRecords: [[String]] = [],
        headerRow: [String] = [],
        fileError: String? = nil,
        progress: TransferProgress = TransferProgress(),
        summary: ImportSummary? = nil,
        runError: KalakiError? = nil
    ) {
        self.step = step
        self.fileURL = fileURL
        self.fileSizeBytes = fileSizeBytes
        self.previewRows = previewRows
        self.previewRecords = previewRecords
        self.headerRow = headerRow
        self.fileError = fileError
        self.progress = progress
        self.summary = summary
        self.runError = runError
    }
}
