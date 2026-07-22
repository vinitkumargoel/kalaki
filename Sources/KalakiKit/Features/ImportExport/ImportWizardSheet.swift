import SwiftUI

/// The import wizard (IMPEX-2): file → mapping → options → run → summary.
struct ImportWizardSheet: View {

    @ObservedObject var model: ImportModel
    var close: () -> Void

    /// Batch sizes offered. The server's own insert chunk is 250, so these are multiples of it.
    static let batchSizes = [250, 500, 1_000, 2_000]

    var body: some View {
        ImportExportSheetCard(
            title: "Import documents",
            subtitle: model.namespaceText,
            trailingBadge: model.isReadOnly
                ? (
                    text: "READ-ONLY",
                    spoken: "Read-only connection",
                    help: ConnectionContextMenu.readOnlyHelp
                )
                : nil
        ) {
            content
        } footer: {
            footer
        }
    }

    // MARK: - Faces

    @ViewBuilder
    private var content: some View {
        VStack(alignment: .leading, spacing: Theme.spacing12) {
            if model.step.isWizard { stepIndicator }
            switch model.step {
            case .file: fileStep
            case .mapping: mappingStep
            case .options: optionsStep
            case .running: runningStep
            case .summary: summaryStep
            }
            Spacer(minLength: 0)
        }
        .padding(.top, Theme.spacing4)
    }

    private var stepIndicator: some View {
        HStack(spacing: Theme.spacing8) {
            ForEach(Array(ImportModel.Step.wizardSteps.enumerated()), id: \.element.id) { index, step in
                HStack(spacing: Theme.spacing6) {
                    Text("\(index + 1)")
                        .font(Theme.badge)
                        .foregroundColor(step == model.step ? Theme.envProdText : Theme.textSecondary)
                        .frame(width: 16, height: 16)
                        .background(
                            Circle().fill(step == model.step ? Theme.accent : Theme.segmentedBackground)
                        )
                    Text(step.title)
                        .font(step == model.step ? Theme.controlStrong : Theme.control)
                        .foregroundColor(step == model.step ? Theme.textPrimary : Theme.textSecondary)
                }
                if step != ImportModel.Step.wizardSteps.last {
                    Rectangle()
                        .fill(Theme.borderStrong)
                        .frame(width: 22, height: Theme.hairline)
                }
            }
            Spacer()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(model.step.rawValue + 1) of 3: \(model.step.title)")
    }

    // MARK: Step ① file

    private var fileStep: some View {
        VStack(alignment: .leading, spacing: Theme.spacing10) {
            HStack(spacing: Theme.spacing8) {
                SecondaryButton("Choose file…", help: "Pick a JSON, NDJSON or CSV file") {
                    model.chooseFile()
                }
                if let url = model.fileURL {
                    Text(url.lastPathComponent)
                        .font(Theme.monoData)
                        .foregroundColor(Theme.textPrimarySoft)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(BSONBridge.byteCountText(Int(model.fileSizeBytes)))
                        .font(Theme.monoSmall)
                        .foregroundColor(Theme.textSecondarySoft)
                } else {
                    Text("No file chosen yet.")
                        .font(Theme.control)
                        .foregroundColor(Theme.textTertiary)
                }
                Spacer()
            }

            if let fileError = model.fileError {
                ErrorBanner(text: fileError)
            }

            if model.fileURL != nil {
                HStack(spacing: Theme.spacing12) {
                    SegmentedChoice(
                        title: "Format",
                        selection: $model.options.format,
                        options: ImportFormat.allCases.map { (value: $0, title: $0.title) },
                        width: 300,
                        help: "Detected from the file's first bytes — override it here if the guess is wrong"
                    )
                    .onChange(of: model.options.format) { model.reloadPreview() }

                    if model.options.format == .csv {
                        Toggle("First row is a header", isOn: $model.options.hasHeaderRow)
                            .toggleStyle(.checkbox)
                            .font(Theme.control)
                            .help("Uncheck when the file starts with data")
                            .onChange(of: model.options.hasHeaderRow) { model.reloadPreview() }
                    }
                    Spacer()
                }

                SectionLabel("FIRST \(model.previewRows.count) ROWS, AS THEY APPEAR IN THE FILE")
                ImportExportPanel(height: ImportExportMetrics.previewHeight) {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(model.previewRows.enumerated()), id: \.offset) { index, row in
                            HStack(alignment: .top, spacing: Theme.spacing8) {
                                Text(String(index + 1))
                                    .font(Theme.monoTiny)
                                    .foregroundColor(Theme.textQuaternary)
                                    .frame(width: 20, alignment: .trailing)
                                Text(BSONBridge.middleTruncate(row, limit: 150))
                                    .font(Theme.monoSmall)
                                    .foregroundColor(Theme.textPrimarySoft)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            } else {
                EmptyStateView(
                    icon: "square.and.arrow.down",
                    title: "Choose a file",
                    message: "JSON arrays, newline-delimited JSON and CSV are supported. "
                        + "Nothing is read into memory — the file is streamed."
                )
            }
        }
    }

    // MARK: Step ② mapping

    @ViewBuilder
    private var mappingStep: some View {
        if model.options.format == .csv {
            csvMapping
        } else {
            jsonPassthrough
        }
    }

    private var csvMapping: some View {
        VStack(alignment: .leading, spacing: Theme.spacing8) {
            HStack {
                SectionLabel("COLUMN → FIELD")
                Spacer()
                Text("\(model.options.activeMappings.count) of \(model.options.mappings.count) columns imported")
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.textSecondarySoft)
            }

            if let issue = model.mappingIssue {
                MessageBanner(tone: .warning, text: issue)
            }

            ImportExportPanel(height: 250) {
                VStack(alignment: .leading, spacing: Theme.spacing4) {
                    ForEach(model.options.mappings) { mapping in
                        mappingRow(mapping)
                    }
                }
            }
        }
    }

    private func mappingRow(_ mapping: CSVColumnMapping) -> some View {
        HStack(spacing: Theme.spacing6) {
            Toggle(isOn: Binding(
                get: { !mapping.isSkipped },
                set: { _ in model.toggleSkip(column: mapping.column) }
            )) {
                Text(BSONBridge.middleTruncate(mapping.column, limit: 22))
                    .font(Theme.monoSmall)
                    .foregroundColor(mapping.isSkipped ? Theme.textTertiary : Theme.textPrimarySoft)
                    .frame(width: 150, alignment: .leading)
            }
            .toggleStyle(.checkbox)
            .help(mapping.isSkipped ? "Import this column" : "Skip this column")

            MappingField(
                placeholder: "field",
                text: Binding(
                    get: { mapping.field },
                    set: { model.setField($0, forColumn: mapping.column) }
                ),
                width: 150,
                isEnabled: !mapping.isSkipped,
                help: "Target field. Dot paths such as customer.email create nested documents."
            )

            Picker("", selection: Binding(
                get: { mapping.type },
                set: { model.setType($0, forColumn: mapping.column) }
            )) {
                ForEach(CSVValueType.allCases) { type in
                    Text(type.title).tag(type)
                }
            }
            .labelsHidden()
            .frame(width: 108)
            .disabled(mapping.isSkipped)
            .help("BSON type this column is converted to")

            if mapping.type.usesDateFormat {
                MappingField(
                    placeholder: "ISO 8601",
                    text: Binding(
                        get: { mapping.dateFormat },
                        set: { model.setDateFormat($0, forColumn: mapping.column) }
                    ),
                    width: 130,
                    isEnabled: !mapping.isSkipped,
                    help: "Date format, e.g. yyyy-MM-dd. Leave empty for ISO 8601 or epoch milliseconds."
                )
            }

            Spacer(minLength: 0)
        }
        .frame(height: 26)
    }

    private var jsonPassthrough: some View {
        VStack(alignment: .leading, spacing: Theme.spacing10) {
            SectionLabel("MAPPING")
            MessageBanner(
                tone: .neutral,
                text: "\(model.options.format.title) rows pass straight through. Extended JSON "
                    + "($oid, $date, $numberDecimal, $binary, $numberLong…) and mongosh literals "
                    + "(ObjectId(\"…\"), ISODate(\"…\"), NumberDecimal(\"…\")) are parsed to their real BSON types."
            )
            Text("Rows with no _id are given one before they are sent, so every row in the summary "
                 + "can be matched back to the file.")
                .font(Theme.caption)
                .foregroundColor(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            SectionLabel("PARSED PREVIEW")
            ImportExportPanel(height: 190) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(model.previewRows.enumerated()), id: \.offset) { index, row in
                        HStack(alignment: .top, spacing: Theme.spacing8) {
                            Text(String(index + 1))
                                .font(Theme.monoTiny)
                                .foregroundColor(Theme.textQuaternary)
                                .frame(width: 20, alignment: .trailing)
                            Text(BSONBridge.middleTruncate(row.replacingOccurrences(of: "\n", with: " "), limit: 150))
                                .font(Theme.monoSmall)
                                .foregroundColor(Theme.textPrimarySoft)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    // MARK: Step ③ options

    private var optionsStep: some View {
        VStack(alignment: .leading, spacing: Theme.spacing12) {
            if model.isReadOnly {
                MessageBanner(tone: .warning, text: ConnectionContextMenu.readOnlyHelp)
            }

            VStack(alignment: .leading, spacing: Theme.spacing6) {
                SectionLabel("TARGET")
                SegmentedChoice(
                    title: "Mode",
                    selection: $model.options.mode,
                    options: ImportTargetMode.allCases.map { (value: $0, title: $0.title) },
                    width: 280,
                    help: model.options.mode.help
                )
                Text(model.options.mode.help)
                    .font(Theme.caption)
                    .foregroundColor(Theme.textSecondary)
            }

            VStack(alignment: .leading, spacing: Theme.spacing6) {
                SectionLabel("BATCH SIZE")
                SegmentedChoice(
                    title: "Batch size",
                    selection: $model.options.batchSize,
                    options: Self.batchSizes.map { (value: $0, title: ShortCount.exact(Int64($0))) },
                    width: 280,
                    help: "Documents sent per insert command. Larger batches are faster; smaller ones report progress more often."
                )
            }

            VStack(alignment: .leading, spacing: Theme.spacing6) {
                SectionLabel("WHEN A ROW FAILS")
                SegmentedChoice(
                    title: "Error policy",
                    selection: $model.options.stopsOnError,
                    options: [(value: false, title: "Collect errors and continue"), (value: true, title: "Stop at the first error")],
                    width: 400,
                    help: "Collecting keeps going and lists every bad row in the summary"
                )
            }

            VStack(alignment: .leading, spacing: Theme.spacing4) {
                ImportExportStat(label: "File", value: model.fileURL?.path ?? "—")
                ImportExportStat(label: "Format", value: model.options.format.title)
                ImportExportStat(label: "Target", value: model.namespaceText)
            }
        }
    }

    // MARK: Running

    private var runningStep: some View {
        VStack(alignment: .leading, spacing: Theme.spacing16) {
            TransferProgressView(progress: model.progress, verb: "Importing into \(model.namespaceText)")
            ImportExportStat(label: "File", value: model.fileURL?.lastPathComponent ?? "—")
            Text("Cancelling stops after the batch in flight. Documents already written stay written — "
                 + "the summary says exactly how many.")
                .font(Theme.caption)
                .foregroundColor(Theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, Theme.spacing12)
    }

    // MARK: Summary

    @ViewBuilder
    private var summaryStep: some View {
        if let error = model.runError {
            VStack(alignment: .leading, spacing: Theme.spacing12) {
                ErrorBanner(
                    text: error.errorDescription ?? error.headline,
                    detail: String(describing: error),
                    retry: { model.start() }
                )
            }
            .padding(.top, Theme.spacing12)
        } else if let summary = model.summary {
            VStack(alignment: .leading, spacing: Theme.spacing10) {
                if summary.wasCancelled {
                    MessageBanner(tone: .warning, text: "Cancelled — \(summary.headline)")
                } else if summary.failed > 0 {
                    MessageBanner(tone: .warning, text: "Finished with errors — \(summary.headline)")
                } else {
                    SuccessPill(text: summary.headline)
                }

                VStack(alignment: .leading, spacing: Theme.spacing4) {
                    ImportExportStat(label: "Rows read", value: ShortCount.exact(Int64(summary.rowsRead)))
                    ImportExportStat(label: "Inserted", value: ShortCount.exact(Int64(summary.inserted)))
                    ImportExportStat(label: "Upserted", value: ShortCount.exact(Int64(summary.upserted)))
                    ImportExportStat(
                        label: "Failed",
                        value: ShortCount.exact(Int64(summary.failed)),
                        tone: summary.failed > 0 ? Theme.errorText : Theme.textPrimary
                    )
                    ImportExportStat(label: "Elapsed", value: String(format: "%.1f s", summary.elapsed))
                }

                if !summary.errors.isEmpty {
                    HStack {
                        SectionLabel("FIRST \(min(20, summary.errors.count)) ERRORS")
                        Spacer()
                        Button("Copy") { model.copyErrors() }
                            .buttonStyle(.kalakiQuiet)
                            .help("Copy every collected error line")
                        Button("Export error report…") { model.exportErrorReport() }
                            .buttonStyle(.kalakiQuiet)
                            .help("Write the full error list as JSON")
                    }
                    ImportExportPanel(height: 128, background: Theme.errorBackground) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(summary.errors.prefix(20)) { error in
                                HStack(alignment: .top, spacing: Theme.spacing8) {
                                    Text("row \(error.row)")
                                        .font(Theme.monoTiny)
                                        .foregroundColor(Theme.errorTextSoft)
                                        .frame(width: 60, alignment: .trailing)
                                    Text(error.message)
                                        .font(Theme.monoSmall)
                                        .foregroundColor(Theme.errorText)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .textSelection(.enabled)
                }
            }
            .padding(.top, Theme.spacing8)
        } else {
            EmptyStateView(
                icon: "doc.text.magnifyingglass",
                title: "No summary",
                message: "The import produced no result. Run it again from step one."
            )
        }
    }

    // MARK: - Footer

    @ViewBuilder
    private var footer: some View {
        switch model.step {
        case .file, .mapping:
            HStack(spacing: Theme.spacing8) {
                if let reason = model.nextBlockingReason {
                    Text(reason)
                        .font(Theme.caption)
                        .foregroundColor(Theme.textSecondary)
                }
                Spacer()
                SecondaryButton("Cancel", shortcutText: "esc", action: close)
                    .keyboardShortcut(.cancelAction)
                if model.canGoBack {
                    SecondaryButton("Back", help: "Go back a step") { model.back() }
                }
                AccentButton("Next", prominent: true, help: model.nextBlockingReason ?? "Continue") {
                    model.next()
                }
                .disabled(!model.canGoNext)
            }
        case .options:
            HStack(spacing: Theme.spacing8) {
                if let reason = model.runBlockingReason {
                    Text(reason)
                        .font(Theme.caption)
                        .foregroundColor(Theme.textSecondary)
                }
                Spacer()
                SecondaryButton("Cancel", shortcutText: "esc", action: close)
                    .keyboardShortcut(.cancelAction)
                SecondaryButton("Back", help: "Go back a step") { model.back() }
                AccentButton(
                    "Import",
                    prominent: true,
                    help: model.runBlockingReason ?? "Stream the file into \(model.namespaceText)"
                ) {
                    model.start()
                }
                .disabled(!model.canRun)
            }
        case .running:
            HStack(spacing: Theme.spacing8) {
                Spacer()
                SecondaryButton("Cancel", help: "Stop after the batch in flight") { model.cancel() }
            }
        case .summary:
            HStack(spacing: Theme.spacing8) {
                Spacer()
                SecondaryButton("Import another file", help: "Start the wizard again") { model.startOver() }
                AccentButton("Done", prominent: true, action: close)
            }
        }
    }
}
