import SwiftUI

/// The query bar row from design 1a: `FILTER` label · mono editor · options summary ·
/// `Options ⌄` · accent `Run ⌘↩` (QRY-1), with the QRY-3 parse line underneath and the CTX-7
/// context menu on the whole row.
struct QueryBarView: View {

    @ObservedObject var model: DocumentsModel
    @ObservedObject private var settings = SettingsStore.shared
    /// QRY-5: the scan warning needs the index catalogue, which arrives after the first render.
    /// Without observing it the line would wait for an unrelated keystroke to appear.
    @ObservedObject private var indexHints = IndexHintCache.shared

    /// Drives the "Save Query…" name prompt (CTX-7).
    @State private var savePromptPresented = false
    @State private var saveName = ""

    /// NFR-2: the Options panel appears without sliding under Reduce Motion.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            barRow
            if let issue = model.issues[.filter] {
                parseErrorRow(issue)
            } else if let warning = model.filterScanWarning {
                scanWarningRow(warning)
            }
            if model.optionsExpanded {
                QueryOptionsPanel(model: model)
            }
        }
        .background(Theme.contentBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderHairlineWarm).frame(height: Theme.hairline)
        }
        // QRY-5: one `listIndexes` per collection, so completions can say which fields an index
        // actually covers. Catalogue metadata only — no documents are read.
        .onAppear { model.loadIndexHintsForAssist() }
        .contextMenu { QueryBarContextMenu(model: model, savePromptPresented: $savePromptPresented) }
        .sheet(isPresented: $savePromptPresented) {
            SaveQueryPrompt(name: $saveName) { name in
                model.saveCurrentQuery(name: name)
            }
        }
    }

    // MARK: Bar row

    private var barRow: some View {
        HStack(spacing: Theme.gapInline) {
            Text("FILTER")
                .font(Theme.uiFixed(10, .semibold))
                .kerning(0.4)
                .foregroundColor(Theme.textSecondarySoft)
                .accessibilityHidden(true)

            QueryEditorField(
                text: $model.draft.filterText,
                caret: $model.caretRequest,
                placeholder: QueryDraft.seededFilter,
                accessibilityLabel: "Filter for \(model.namespaceText)",
                isInvalid: model.issues[.filter] != nil,
                assist: model.assistContext(dialect: .findFilter),
                onSubmit: { if model.draft.isRunnable { model.run() } },
                onEscape: { if model.phase.isRunning { model.cancel() } }
            )

            if let summary = model.draft.optionsSummary, !model.optionsExpanded {
                Text(summary)
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 220, alignment: .trailing)
                    .help("Active query options — open Options to change them.")
            }

            optionsDisclosure

            exportCodeButton

            runButton
        }
        // visual.html §3 draws `.qbar` at the full `--gutter`, not the dense-chrome edge: the
        // FILTER label has to land on the same line as the breadcrumb above it and the status
        // bar below it. `gutterTight` is for the sidebar and the tab strip, and nothing else.
        .padding(.horizontal, Theme.gutter)
        .padding(.vertical, 9)
    }

    private var optionsDisclosure: some View {
        Button {
            withAnimation(Theme.motion(.easeOut(duration: 0.12), reduced: reduceMotion)) {
                model.optionsExpanded.toggle()
            }
        } label: {
            HStack(spacing: Theme.gapLabel) {
                Text("Options")
                    .font(Theme.control)
                Image(systemName: model.optionsExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundColor(model.hasOptionIssues ? Theme.errorText : Theme.textSecondary)
            .padding(.horizontal, Theme.gutterTight)
            .padding(.vertical, Theme.step1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(model.optionsExpanded
              ? "Hide projection, sort, skip, limit, collation and max time"
              : "Show projection, sort, skip, limit, collation and max time")
        .accessibilityLabel("Query options")
        .accessibilityValue(model.optionsExpanded ? "Expanded" : "Collapsed")
    }

    /// GAPS §3 "Export pipeline/query to language".
    ///
    /// An icon rather than a labelled pill: design 1a's bar is `FILTER · editor · Options ⌄ ·
    /// Run ⌘↩`, and a second word-button next to Run reads as a second primary action. The key
    /// hint lives in the tooltip instead, and the labelled entry is in the CTX-7 menu.
    private var exportCodeButton: some View {
        let offer = model.codeExportOffer
        return IconButton(
            systemName: "chevron.left.forwardslash.chevron.right",
            help: offer.isReady
                ? "\(offer.helpText) (\(Shortcuts.display(for: .exportCode) ?? ""))"
                : offer.helpText
        ) {
            model.exportToLanguage()
        }
        .disabled(!offer.isReady)
        .appAction(.exportCode, enabled: offer.isReady) { model.exportToLanguage() }
        .accessibilityLabel("Export query to a language")
    }

    @ViewBuilder
    private var runButton: some View {
        if model.phase.isRunning {
            Button(action: model.cancel) {
                HStack(spacing: Theme.gapLabel) {
                    Text("Cancel")
                    Text(Self.elapsedText(model.phase.elapsedMS ?? 0))
                        .font(Theme.keyHintFont)
                        .foregroundColor(.white.opacity(0.75))
                        .monospacedDigit()
                }
            }
            .buttonStyle(AccentButtonStyle())
            .help("Stop the running query")
            .accessibilityLabel("Cancel the running query")
        } else {
            AccentButton(
                "Run",
                command: .runQuery,
                help: model.draft.isRunnable
                    ? "Run this query against \(model.namespaceText)"
                    : "Fix the query before running it: \(model.firstIssueText ?? "the query is not valid")"
            ) {
                model.run()
            }
            .disabled(!model.draft.isRunnable)
        }
    }

    /// `1.4 s` once past a second, `240 ms` before that — the ticking Cancel label (QRY-4).
    static func elapsedText(_ milliseconds: Double) -> String {
        if milliseconds >= 1_000 {
            return String(format: "%.1f s", milliseconds / 1_000)
        }
        return "\(Int(milliseconds.rounded())) ms"
    }

    // MARK: Parse error (QRY-3)

    private func parseErrorRow(_ issue: QueryFieldIssue) -> some View {
        Button {
            model.caretRequest = issue.position
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Theme.gapLabel) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9))
                Text(issue.displayText)
                    .font(Theme.monoSmall)
                    .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
            }
            .foregroundColor(Theme.errorText)
            .padding(.horizontal, Theme.gutter)
            .padding(.bottom, Theme.step2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(issue.position == nil ? issue.message : "Move the caret to the problem")
        .accessibilityLabel("Filter error: \(issue.displayText)")
    }

    // MARK: Scan warning (QRY-5)

    /// The filter parses and will run — it will just read the whole collection doing it.
    ///
    /// Amber, not the burnt orange of ``parseErrorRow``, and it never touches ``QueryDraft/
    /// isRunnable``: this is advice about cost, and the answer to it is sometimes "yes, I know".
    private func scanWarningRow(_ warning: QueryPlanHint.ScanWarning) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.gapLabel) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 9))
            Text(warning.message)
                .font(Theme.monoSmall)
                .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .foregroundColor(Theme.warningText)
        .padding(.horizontal, Theme.gutter)
        .padding(.bottom, Theme.step2)
        .help(warning.advice)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(warning.message) \(warning.advice)")
    }
}

// MARK: - CTX-7

/// Context menu on the query bar: Copy as mongosh Command · Clear Filter · History ▸ ·
/// Save Query… (CTX-7, QRY-7).
struct QueryBarContextMenu: View {

    @ObservedObject var model: DocumentsModel
    @Binding var savePromptPresented: Bool

    var body: some View {
        Button("Copy as mongosh Command") { model.copyMongoshCommand() }

        // CTX-7 · GAPS §3. Always drawn, disabled with the reason when the filter or an option
        // does not parse — the PRD's rule is a live item or an explained dead one, never a
        // missing one.
        Button(AppCommand.exportCode.title + "  " + (Shortcuts.display(for: .exportCode) ?? "")) { model.exportToLanguage() }
            .disabled(!model.canExportCode)
            .help(model.codeExportOffer.helpText)

        let filterIsSeed = model.draft.filterText
            .trimmingCharacters(in: .whitespacesAndNewlines) == QueryDraft.seededFilter
        Button("Clear Filter") { model.clearFilter() }
            .disabled(filterIsSeed)
            .help(filterIsSeed ? "The filter is already empty" : "Reset the filter to { }")

        Menu("History") {
            if model.recentHistory.isEmpty {
                Text("No queries run against this collection yet")
            } else {
                ForEach(model.recentHistory) { entry in
                    Button(QueryHistoryFormat.menuTitle(entry)) { model.apply(entry) }
                }
                Divider()
                Button("Show All… \(Shortcuts.display(for: .queryHistory) ?? "")") {
                    model.historyPresented = true
                }
                Button("Clear History") { model.clearHistory() }
            }
        }

        Divider()

        Button("Save Query…") { savePromptPresented = true }
    }
}

// MARK: - Save prompt

/// Names a query before pinning it (QRY-6 "saved queries have names").
struct SaveQueryPrompt: View {

    @Binding var name: String
    let save: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.documentsStaticRendering) private var staticRendering

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapRow) {
            Text("Save query")
                .font(Theme.sheetTitle)
                .foregroundColor(Theme.textPrimary)

            Text("Saved queries appear in the history popover for this collection.")
                .font(Theme.footnote)
                .foregroundColor(Theme.textSecondary)

            if staticRendering {
                // See `EnvironmentValues.documentsStaticRendering`.
                Text(name)
                    .frame(width: 300, alignment: .leading)
                    .kalkiField()
                    .accessibilityLabel("Query name")
            } else {
                TextField("Recent shipped orders", text: $name)
                    .kalkiField()
                    .frame(width: 300)
                    .onSubmit(commit)
                    .accessibilityLabel("Query name")
            }

            HStack(spacing: Theme.gapInline) {
                Spacer()
                SecondaryButton("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                AccentButton(
                    "Save",
                    command: .save,
                    help: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "Type a name before saving this query"
                        : "Save this query as “\(name)”",
                    action: commit
                )
                .keyboardShortcut("s", modifiers: .command)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Theme.padSheet)
        .frame(width: 380)
        .background(Theme.sheetBackground)
    }

    private func commit() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        save(trimmed)
        name = ""
        dismiss()
    }
}

// MARK: - Convenience

extension DocumentsModel {
    /// `true` when something other than the filter fails validation, so the Options disclosure
    /// can carry the error tone.
    var hasOptionIssues: Bool { issues.keys.contains { $0 != .filter } }

    /// The first validation message, used in the disabled Run tooltip.
    var firstIssueText: String? {
        guard let (field, issue) = draft.firstIssue() else { return nil }
        return field == .filter ? issue.displayText : "\(field.label) — \(issue.displayText)"
    }
}
