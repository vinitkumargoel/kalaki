import SwiftUI

/// The export sheet (IMPEX-1).
///
/// One card with four faces — configure, run, done, failed — so the user never loses the context
/// of what is being exported.
struct ExportSheet: View {

    @ObservedObject var model: ExportModel
    var close: () -> Void

    var body: some View {
        ImportExportSheetCard(
            title: "Export documents",
            subtitle: model.namespaceText,
            trailingBadge: model.profile.environment.badgeText.map { text in
                (
                    text: text,
                    spoken: "\(model.profile.environment.title) connection",
                    help: "This connection is marked \(model.profile.environment.title.lowercased())."
                )
            }
        ) {
            content
        } footer: {
            footer
        }
        .onAppear {
            model.loadCount()
            if model.options.format == .csv { model.loadCSVFields() }
        }
    }

    // MARK: - Faces

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .configuring:
            configuring
        case .running:
            running
        case .finished(let outcome):
            finished(outcome)
        case .failed(let error):
            failed(error)
        case .cancelled:
            cancelled
        }
    }

    // MARK: Configure

    private var configuring: some View {
        VStack(alignment: .leading, spacing: Theme.gapRow) {
            scopeSection
            formatSection
            if model.options.format == .csv {
                csvSection
            } else {
                jsonSection
            }
            Spacer(minLength: 0)
        }
        .padding(.top, Theme.step1)
    }

    private var scopeSection: some View {
        VStack(alignment: .leading, spacing: Theme.gapLabel) {
            SectionLabel("SCOPE")

            SegmentedChoice(
                title: "Scope",
                selection: $model.options.scope,
                options: ExportScope.allCases.map { (value: $0, title: $0.title) },
                help: model.canExportQueryResults
                    ? "Export the whole collection, or exactly what the tab's query matches"
                    : "Open this sheet from a Documents tab to export its query results"
            )
            .disabled(!model.canExportQueryResults)
            .onChange(of: model.options.scope) {
                model.loadCount()
                if model.options.format == .csv { model.loadCSVFields(force: true) }
            }

            Text(model.scopeSummary)
                .font(Theme.caption)
                .foregroundColor(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: Theme.gapInline) {
                if let count = model.totalCount {
                    Text("\(count.displayText) documents")
                        .font(Theme.monoSmall)
                        .foregroundColor(Theme.textSecondarySoft)
                } else if let countError = model.countError {
                    Text("Count unavailable — \(countError)")
                        .font(Theme.caption)
                        .foregroundColor(Theme.errorText)
                } else {
                    Text("Counting…")
                        .font(Theme.monoSmall)
                        .foregroundColor(Theme.textTertiary)
                }
            }
        }
    }

    private var formatSection: some View {
        VStack(alignment: .leading, spacing: Theme.gapLabel) {
            SectionLabel("FORMAT")
            SegmentedChoice(
                title: "Format",
                selection: $model.options.format,
                options: ExportFormat.allCases.map { (value: $0, title: $0.title) },
                help: "JSON array, newline-delimited JSON, or CSV with dot-path flattening"
            )
            .onChange(of: model.options.format) {
                if model.options.format == .csv { model.loadCSVFields() }
            }
        }
    }

    private var jsonSection: some View {
        VStack(alignment: .leading, spacing: Theme.gapLabel) {
            SectionLabel("JSON")
            HStack(spacing: Theme.gapRow) {
                SegmentedChoice(
                    title: "Flavor",
                    selection: $model.options.flavor,
                    options: [(value: JSONFlavor.relaxed, title: "Relaxed"), (value: JSONFlavor.canonical, title: "Canonical")],
                    width: 200,
                    help: "Canonical keeps every type exactly ($oid, $date, $numberDecimal); relaxed is easier to read"
                )

                Toggle("Pretty-print", isOn: $model.options.isPretty)
                    .toggleStyle(.checkbox)
                    .font(Theme.control)
                    .disabled(model.options.format == .ndjson)
                    .help(model.options.format == .ndjson
                          ? "NDJSON is one document per line, so it is always compact"
                          : "Indent the written JSON")
                Spacer()
            }

            Text(model.options.flavor == .canonical
                 ? "Canonical extended JSON round-trips ObjectIds, dates and decimal128 without loss."
                 : "Relaxed extended JSON reads better but writes numbers and dates in their plain form.")
                .font(Theme.caption)
                .foregroundColor(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var csvSection: some View {
        VStack(alignment: .leading, spacing: Theme.gapLabel) {
            HStack(spacing: Theme.gapRow) {
                SectionLabel("COLUMNS")
                Spacer()
                Picker("Delimiter", selection: $model.options.csv.delimiter) {
                    ForEach(CSVDelimiter.allCases) { delimiter in
                        Text(delimiter.title).tag(delimiter)
                    }
                }
                .labelsHidden()
                .frame(width: 140)
                .help("Column separator written between values")

                Toggle("Header row", isOn: $model.options.csv.writesHeaderRow)
                    .toggleStyle(.checkbox)
                    .font(Theme.control)
                    .help("Write the field names as the first line")
            }

            if model.isLoadingFields {
                ImportExportPanel(height: 168) {
                    SkeletonRows(shape: .list, rows: 5)
                }
            } else if let fieldsError = model.fieldsError {
                ErrorBanner(text: fieldsError, retry: { model.loadCSVFields(force: true) })
            } else {
                ImportExportPanel(height: 168) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(model.options.csv.fields) { field in
                            fieldRow(field)
                        }
                    }
                }

                HStack(spacing: Theme.gapInline) {
                    Button("All") { model.setAllFields(included: true) }
                        .buttonStyle(.kalkiQuiet)
                        .help("Include every column")
                    Button("None") { model.setAllFields(included: false) }
                        .buttonStyle(.kalkiQuiet)
                        .help("Exclude every column")
                    Text("\(model.options.csv.includedPaths.count) of \(model.options.csv.fields.count) columns")
                        .font(Theme.monoSmall)
                        .foregroundColor(Theme.textSecondarySoft)
                    Spacer()
                    Text("Nested documents flatten to dot paths; arrays are written as JSON.")
                        .font(Theme.caption)
                        .foregroundColor(Theme.textTertiary)
                }
            }
        }
    }

    private func fieldRow(_ field: CSVExportField) -> some View {
        HStack(spacing: Theme.gapInline) {
            Toggle(isOn: Binding(
                get: { field.isIncluded },
                set: { _ in model.toggleField(field.path) }
            )) {
                Text(field.path)
                    .font(Theme.monoData)
                    .foregroundColor(field.isIncluded ? Theme.textPrimarySoft : Theme.textTertiary)
            }
            .toggleStyle(.checkbox)
            .help(field.isIncluded ? "Exclude \(field.path)" : "Include \(field.path)")

            Spacer(minLength: Theme.gapInline)

            IconButton(.chevronUp, help: "Move \(field.path) up", size: Theme.iconRow) {
                model.moveField(field.path, by: -1)
            }
            IconButton(.chevronDown, help: "Move \(field.path) down", size: Theme.iconRow) {
                model.moveField(field.path, by: 1)
            }
        }
        .frame(height: ImportExportMetrics.listRowHeight)
    }

    // MARK: Run

    private var running: some View {
        VStack(alignment: .leading, spacing: Theme.step4) {
            TransferProgressView(progress: model.progress, verb: "Exporting \(model.namespaceText)")
            if let destination = model.destination {
                ImportExportStat(label: "Writing to", value: destination.path)
            }
            Text("Cancelling deletes the partial file.")
                .font(Theme.caption)
                .foregroundColor(Theme.textTertiary)
            Spacer(minLength: 0)
        }
        .padding(.top, Theme.gutterTight)
    }

    private func finished(_ outcome: ExportOutcome) -> some View {
        VStack(alignment: .leading, spacing: Theme.gapRow) {
            SuccessPill(text: "Exported \(ShortCount.exact(Int64(outcome.documentsWritten))) documents")
            VStack(alignment: .leading, spacing: Theme.gapLabel) {
                ImportExportStat(label: "File", value: outcome.url.path)
                ImportExportStat(label: "Size", value: BSONBridge.byteCountText(Int(outcome.bytesWritten)))
                ImportExportStat(label: "Elapsed", value: String(format: "%.1f s", outcome.elapsed))
                ImportExportStat(label: "Format", value: formatDescription)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, Theme.gutterTight)
    }

    private func failed(_ error: KalkiError) -> some View {
        VStack(alignment: .leading, spacing: Theme.gapRow) {
            ErrorBanner(
                text: error.errorDescription ?? error.headline,
                detail: String(describing: error),
                retry: { model.start() }
            )
            Text("Nothing was left on disk — the partial file was deleted.")
                .font(Theme.caption)
                .foregroundColor(Theme.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(.top, Theme.gutterTight)
    }

    private var cancelled: some View {
        VStack(alignment: .leading, spacing: Theme.gapRow) {
            MessageBanner(
                tone: .warning,
                text: "Export cancelled after \(ShortCount.exact(Int64(model.progress.processed))) documents.",
                detail: nil
            )
            Text("The partial file was deleted.")
                .font(Theme.caption)
                .foregroundColor(Theme.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(.top, Theme.gutterTight)
    }

    private var formatDescription: String {
        switch model.options.format {
        case .csv: return "CSV · \(model.options.csv.delimiter.title.trimmingCharacters(in: .whitespaces))"
        case .ndjson: return "NDJSON · \(model.options.flavor.rawValue)"
        case .jsonArray: return "JSON array · \(model.options.flavor.rawValue)"
        }
    }

    // MARK: - Footer

    @ViewBuilder
    private var footer: some View {
        switch model.phase {
        case .configuring, .cancelled:
            HStack(spacing: Theme.gapInline) {
                if let reason = model.blockingReason {
                    Text(reason)
                        .font(Theme.caption)
                        .foregroundColor(Theme.textSecondary)
                }
                Spacer()
                SecondaryButton("Cancel", shortcutText: "esc", action: close)
                    .keyboardShortcut(.cancelAction)
                AccentButton(
                    "Export…",
                    prominent: true,
                    help: model.blockingReason ?? "Choose a destination and start the export"
                ) {
                    model.chooseDestinationAndStart()
                }
                .disabled(!model.canStart)
            }
        case .running:
            HStack(spacing: Theme.gapInline) {
                Spacer()
                SecondaryButton("Cancel", help: "Stop the export and delete the partial file") {
                    model.cancel()
                }
            }
        case .finished(let outcome):
            HStack(spacing: Theme.gapInline) {
                Spacer()
                SecondaryButton("Reveal in Finder", help: "Show the exported file in Finder") {
                    ExportModel.reveal(outcome.url)
                }
                AccentButton("Done", prominent: true, action: close)
            }
        case .failed:
            HStack(spacing: Theme.gapInline) {
                Spacer()
                SecondaryButton("Close", shortcutText: "esc", action: close)
                    .keyboardShortcut(.cancelAction)
            }
        }
    }
}
