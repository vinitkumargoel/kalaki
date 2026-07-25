import SwiftUI

/// An Aggregation tab: the stage builder on the left, the standard results stack on the right
/// (AGG-1 … AGG-5), stacked at design 1a's density.
struct AggregationView: View {

    @StateObject private var model: AggregationModel

    @State private var saveName = ""
    @State private var viewName = ""

    /// `ImageRenderer` cannot rasterise `HSplitView` (it comes out as a hazard bar), so the
    /// snapshot harness renders the same two panes at a fixed split.
    /// See `EnvironmentValues.documentsStaticRendering`.
    @Environment(\.documentsStaticRendering) private var staticRendering

    init(context: TabContext) {
        _model = StateObject(wrappedValue: AggregationModel(context: context))
    }

    /// Direct initialiser for snapshots, previews and self-tests that build the model themselves.
    init(model: AggregationModel) {
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        VStack(spacing: 0) {
            AggregationToolbar(model: model)
            if staticRendering {
                HStack(spacing: 0) {
                    AggregationBuilderPane(model: model)
                        .frame(width: AggregationMetrics.stageColumnWidth)
                    Rectangle().fill(Theme.borderMid).frame(width: Theme.hairline)
                    resultsPane
                }
            } else {
                HSplitView {
                    AggregationBuilderPane(model: model)
                        .frame(minWidth: 360, idealWidth: AggregationMetrics.stageColumnWidth)

                    resultsPane
                        .frame(minWidth: 380)
                }
            }
        }
        .background(Theme.contentBackground)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        // Publishes the current pipeline to the ⌘K palette while this tab is on screen. Weak, so
        // a tab that closed without its `onDisappear` landing cannot answer for a live one.
        .codeExportTarget(tab: model.tabID) { [weak model] in model?.codeExportOffer }
        .sheet(item: $model.picker) { request in
            AggregationStagePicker(model: model, request: request)
        }
        .sheet(isPresented: $model.savePromptPresented) {
            SavePipelinePrompt(
                name: $saveName,
                namespaceText: model.namespaceText,
                stageSummary: model.stageSummary,
                save: { model.savePipeline(name: $0) }
            )
        }
        .sheet(isPresented: $model.createViewPromptPresented) {
            CreateViewPrompt(
                name: $viewName,
                database: model.database,
                viewOn: model.sourceCollection,
                mongoshCommand: model.mongoshCommand,
                create: { model.createView(named: $0) }
            )
        }
        .appAction(.runQuery, enabled: model.canRun) { model.run() }
        .appAction(.viewTable) { model.results.viewMode = .table }
        .appAction(.viewJSON) { model.results.viewMode = .json }
        .appAction(.viewTree) { model.results.viewMode = .tree }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Aggregation pipeline for \(model.namespaceText)")
    }

    private var resultsPane: some View {
        VStack(spacing: 0) {
            AggregationResultsHeader(model: model)
            AggregationResultsArea(model: model)
        }
    }
}

// MARK: - Toolbar

/// The row above the split: mode switcher, live-preview controls, saved-pipeline menu, the
/// AGG-5 actions and the Run / Cancel button.
struct AggregationToolbar: View {

    @ObservedObject var model: AggregationModel

    /// `Menu` and `Stepper` are AppKit-backed and rasterise as a hazard bar, so the snapshot
    /// harness draws their chrome as static labels instead.
    /// See `EnvironmentValues.documentsStaticRendering`.
    @Environment(\.documentsStaticRendering) private var staticRendering

    var body: some View {
        HStack(spacing: Theme.gapInline) {
            modeSwitcher

            livePreviewToggle

            sampleStepper

            Spacer(minLength: Theme.gapRow)

            if model.hasUnsavedChanges {
                Text("Unsaved")
                    .font(Theme.caption)
                    .foregroundColor(Theme.warningText)
                    .padding(.horizontal, Theme.stepChip)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusChip, style: .continuous)
                            .fill(Theme.warningBackground)
                    )
                    .help("This pipeline has changes that are not in a saved pipeline. "
                          + "It is kept as this collection's working draft, so closing the tab "
                          + "does not lose it.")
                    .accessibilityLabel("Unsaved changes")
            }

            loadMenu

            actionsMenu

            exportCodeButton

            explainButton

            runButton
        }
        .padding(.horizontal, Theme.gutterTight)
        .frame(height: Theme.toolbarHeight - 8)
        .background(Theme.contentBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderHairlineWarm).frame(height: Theme.hairline)
        }
    }

    // MARK: AGG-3

    private var modeSwitcher: some View {
        HStack(spacing: 0) {
            ForEach(AggregationEditorMode.allCases) { mode in
                let isSelected = model.mode == mode
                Button {
                    model.setMode(mode)
                } label: {
                    Text(mode.title)
                        .font(Theme.uiFixed(11, .semibold))
                        .foregroundColor(isSelected ? Theme.textPrimary : Theme.textSecondary)
                        .padding(.horizontal, Theme.gutterTight)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(isSelected ? Theme.contentBackground : Color.clear)
                                .shadow(color: isSelected ? Color.black.opacity(0.12) : .clear, radius: 1, y: 1)
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(mode == .raw
                      ? "Edit the whole pipeline as one array literal"
                      : "Edit the pipeline as a list of stage cards")
                .accessibilityLabel("\(mode.title) editor")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.segmentedBackground))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pipeline editor mode")
    }

    // MARK: AGG-2

    private var livePreviewToggle: some View {
        Toggle(isOn: $model.livePreviewEnabled) {
            Text("Live preview")
                .font(Theme.control)
                .foregroundColor(Theme.textSecondary)
        }
        .toggleStyle(.checkbox)
        .help(model.livePreviewEnabled
              ? "Sample each expanded stage \(Int(AggregationModel.previewDebounceSeconds * 1_000)) ms "
                + "after you stop typing. Turn this off for heavy pipelines."
              : "Stage previews are off. Turn this on to sample each expanded stage as you type.")
        .accessibilityLabel("Live stage preview")
    }

    private var sampleStepper: some View {
        HStack(spacing: Theme.gapLabel) {
            Text("Sample")
                .font(Theme.control)
                .foregroundColor(Theme.textSecondary)
            Text("\(model.sampleSize)")
                .font(Theme.monoData)
                .foregroundColor(Theme.textPrimarySoft)
                .monospacedDigit()
                .frame(minWidth: 18, alignment: .trailing)
            if !staticRendering {
                Stepper(
                    "Documents sampled per stage",
                    value: $model.sampleSize,
                    in: AggregationModel.sampleSizeRange
                )
                .labelsHidden()
                .help("How many documents each stage preview shows "
                      + "(1–\(AggregationModel.sampleSizeRange.upperBound)).")
                .accessibilityLabel("Documents sampled per stage")
                .accessibilityValue("\(model.sampleSize)")
            }
        }
        .disabled(!model.livePreviewEnabled)
        .opacity(model.livePreviewEnabled ? 1 : 0.55)
    }

    // MARK: AGG-5

    @ViewBuilder
    private var loadMenu: some View {
        if staticRendering {
            menuLabel("Load")
        } else {
            liveLoadMenu
        }
    }

    private var liveLoadMenu: some View {
        Menu {
            if model.savedPipelines.isEmpty {
                Button("No saved pipelines for \(model.namespaceText)") {}
                    .disabled(true)
                    .help("Save a pipeline first — it then appears here.")
            } else {
                ForEach(model.savedPipelines) { saved in
                    Button("\(saved.name)  ·  \(saved.summary)") { model.load(saved) }
                }
                Divider()
                Menu("Delete Saved Pipeline") {
                    ForEach(model.savedPipelines) { saved in
                        Button(saved.name) { model.removeSavedPipeline(id: saved.id) }
                    }
                }
            }
        } label: {
            Text("Load")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Load a pipeline you saved for \(model.namespaceText)")
        .accessibilityLabel("Load a saved pipeline")
    }

    /// The chrome a `Menu` label draws, so a snapshot shows the control rather than a hazard bar.
    private func menuLabel(_ text: String) -> some View {
        HStack(spacing: Theme.gapLabel) {
            Text(text)
                .font(Theme.control)
                .foregroundColor(Theme.textPrimarySoft)
            Image(systemName: "chevron.down")
                .font(.system(size: 8, weight: .semibold))
                .foregroundColor(Theme.textSecondary)
        }
    }

    @ViewBuilder
    private var actionsMenu: some View {
        if staticRendering {
            Image(systemName: "ellipsis.circle")
                .font(Theme.control)
                .foregroundColor(Theme.textPrimarySoft)
                .accessibilityLabel("Pipeline actions")
        } else {
            liveActionsMenu
        }
    }

    private var liveActionsMenu: some View {
        Menu {
            Button("Save Pipeline…") { model.savePromptPresented = true }
                .disabled(model.pipeline.stages.isEmpty)
                .help(model.pipeline.stages.isEmpty
                      ? "Add a stage before saving"
                      : "Store this pipeline under a name for \(model.namespaceText)")

            Button("Copy as mongosh") { model.copyMongoshCommand() }
                .help("Copy db.\(model.sourceCollection).aggregate([…]) to the clipboard")

            // Same action as the toolbar pill, for the right-click habit (CTX). Disabled with
            // its reason rather than hidden when the pipeline does not compile.
            Button(AppCommand.exportCode.title + "  " + (Shortcuts.display(for: .exportCode) ?? "")) { model.exportToLanguage() }
                .disabled(!model.canExportCode)
                .help(model.codeExportOffer.helpText)

            Divider()

            Button("Create View…") { model.createViewPromptPresented = true }
                .disabled(model.createViewBlockedReason != nil)
                .help(model.createViewBlockedReason
                      ?? "Store this pipeline on the server as a view over \(model.sourceCollection)")
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Pipeline actions: save, copy as mongosh, export to a language, create view")
        .accessibilityLabel("Pipeline actions")
    }

    /// GAPS §3 "Export pipeline/query to language" — the toolbar's own affordance, so the feature
    /// is not hidden behind a ⋯ menu the way "Copy as mongosh" is.
    ///
    /// The pipeline it exports is ``AggregationModel/executablePipeline``: the compiled stages
    /// *plus* the AGG-4 page window the session appends, so the snippet returns the rows on
    /// screen rather than the whole collection.
    private var exportCodeButton: some View {
        let offer = model.codeExportOffer
        return SecondaryButton(
            "Export",
            command: .exportCode,
            help: offer.helpText
        ) {
            model.exportToLanguage()
        }
        .disabled(!offer.isReady)
        .appAction(.exportCode, enabled: offer.isReady) { model.exportToLanguage() }
        .accessibilityLabel("Export pipeline to a language")
    }

    private var explainButton: some View {
        SecondaryButton(
            "Explain",
            help: model.canExplain
                ? "Ask the server how it would execute this pipeline"
                : explainBlockedHelp
        ) {
            model.explain()
        }
        .disabled(!model.canExplain)
    }

    private var explainBlockedHelp: String {
        if model.pipeline.writesToServer {
            return "A pipeline that writes with $out or $merge cannot be explained safely."
        }
        return model.runBlockedReason ?? "Build a valid pipeline first."
    }

    @ViewBuilder
    private var runButton: some View {
        if model.phase.isRunning {
            Button(action: model.cancel) {
                HStack(spacing: Theme.gapInline) {
                    Text("Cancel")
                    Text(QueryBarView.elapsedText(model.phase.elapsedMS ?? 0))
                        .font(Theme.keyHintFont)
                        .foregroundColor(.white.opacity(0.75))
                        .monospacedDigit()
                }
            }
            .buttonStyle(AccentButtonStyle())
            .help("Stop the running pipeline")
            .accessibilityLabel("Cancel the running pipeline")
        } else {
            AccentButton(
                model.pipeline.writesToServer ? "Run & write" : "Run",
                command: .runQuery,
                help: model.runBlockedReason
                    ?? (model.pipeline.writesToServer
                        ? "Run this pipeline — it writes to the server, so Kalki asks first"
                        : "Run this pipeline against \(model.database).\(model.sourceCollection)")
            ) {
                model.run()
            }
            .disabled(!model.canRun)
        }
    }
}

// MARK: - Builder pane

/// The left half of the split: the stage list (AGG-1) or the raw array editor (AGG-3).
struct AggregationBuilderPane: View {

    @ObservedObject var model: AggregationModel

    var body: some View {
        VStack(spacing: 0) {
            sourceRow
            if model.mode == .stages {
                stageList
            } else {
                rawEditor
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.contentBackgroundAlt)
    }

    // MARK: Source row

    private var sourceRow: some View {
        HStack(spacing: Theme.gapInline) {
            Text("SOURCE")
                .font(Theme.uiFixed(9, .semibold))
                .kerning(0.4)
                .foregroundColor(Theme.textSecondarySoft)

            Text("\(model.database).\(model.sourceCollection)")
                .font(Theme.monoData)
                .foregroundColor(Theme.textPrimarySoft)
                .lineLimit(1)
                .truncationMode(.middle)

            if let editingViewName = model.editingViewName {
                ViewBadge()
                Text("editing \(editingViewName)")
                    .font(Theme.caption)
                    .foregroundColor(Theme.textSecondary)
                    .help("This tab was opened on the view \(editingViewName); its stored pipeline "
                          + "was loaded and runs against \(model.sourceCollection).")
            }

            if model.isReadOnly { ReadOnlyBadge() }

            Spacer(minLength: 0)

            Text(model.stageSummary)
                .font(Theme.caption)
                .foregroundColor(Theme.textSecondary)
        }
        .padding(.horizontal, AggregationMetrics.listPadding)
        .frame(height: AggregationMetrics.headerHeight)
        .background(Theme.contentBackgroundAlt)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderHairlineWarm).frame(height: Theme.hairline)
        }
    }

    // MARK: AGG-1 stage list

    private var stageList: some View {
        AggregationScroll {
            // Not lazy: a pipeline is a handful of stages, every card must exist for the
            // drag-reorder drop targets, and `ImageRenderer` never materialises a lazy stack.
            VStack(alignment: .leading, spacing: AggregationMetrics.cardSpacing) {
                ForEach(Array(model.pipeline.stages.enumerated()), id: \.element.id) { entry in
                    AggregationStageCard(model: model, stage: entry.element, position: entry.offset + 1)
                }

                if model.pipeline.stages.isEmpty { emptyStageHint }

                addStageButton
            }
            .padding(AggregationMetrics.listPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var emptyStageHint: some View {
        Text("A pipeline is a list of stages. Add $match to narrow the documents, $group to "
             + "summarize them, $sort to order the result.")
            .font(Theme.footnote)
            .foregroundColor(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.vertical, Theme.step2)
    }

    private var addStageButton: some View {
        Button {
            model.picker = AggregationPickerRequest(afterStageID: model.pipeline.stages.last?.id)
        } label: {
            HStack(spacing: Theme.gapInline) {
                Image(systemName: "plus")
                    .font(.system(size: 10, weight: .semibold))
                Text("Add Stage")
                    .font(Theme.control)
            }
            .foregroundColor(Theme.accent)
            .padding(.horizontal, Theme.gutterTight)
            .padding(.vertical, Theme.step2)
            .frame(maxWidth: .infinity, alignment: .center)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                    .strokeBorder(
                        Theme.borderStrong,
                        style: StrokeStyle(lineWidth: Theme.hairline, dash: [4, 3])
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Choose a stage operator to append to the pipeline")
        .accessibilityLabel("Add stage")
    }

    // MARK: AGG-3 raw editor

    private var rawEditor: some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            Text("The whole pipeline, including disabled stages. Switching back to Stages parses "
                 + "this text; a stage that does not parse keeps you here.")
                .font(Theme.caption)
                .foregroundColor(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            BSONEditorBox(
                text: Binding(
                    get: { model.rawText },
                    set: { model.rawText = $0; model.validateRawText() }
                ),
                accessibilityLabel: "Whole pipeline for \(model.namespaceText)",
                isInvalid: model.rawError != nil,
                height: AggregationMetrics.rawEditorMinimumHeight
            )

            if let issue = model.rawError {
                HStack(alignment: .firstTextBaseline, spacing: Theme.gapInline) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 9))
                    Text(issue.displayText)
                        .font(Theme.monoSmall)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .foregroundColor(Theme.errorText)
                .accessibilityLabel("Pipeline error: \(issue.displayText)")
            } else {
                HStack(spacing: Theme.gapInline) {
                    Image(systemName: "checkmark.circle")
                        .font(Theme.caption)
                    Text("\(model.pipeline.stages.count) stage(s) parsed")
                        .font(Theme.caption)
                    Spacer(minLength: 0)
                }
                .foregroundColor(Theme.successText)
            }

            Spacer(minLength: 0)
        }
        .padding(AggregationMetrics.listPadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }
}

// MARK: - Module

/// Installs the Aggregation tab content (SHELL-2 / CTX-3).
///
/// The wave integrator calls this from `KalkiModules.installAll()`; it is idempotent, so
/// self-tests and smoke steps call it too.
enum AggregationModule {

    @MainActor
    static func install() {
        TabContentRegistry.register(.aggregation) { context in
            AnyView(AggregationView(context: context))
        }
    }
}
