import SwiftUI

/// Snapshot coverage for every state an Aggregation tab can be in (AGG-1 … AGG-5).
///
///     swift run Kalki --snapshot .artifacts/snapshots
///
/// Registration: the integrator adds `+ AggregationSnapshots.cases` to `Registry.snapshots`.
///
/// The stages, samples and pages come from ``AggregationPreviewFixtures`` and are installed
/// through ``AggregationModel/installPreviewState(stages:page:phase:previews:expanded:)``.
/// `ImageRenderer` is synchronous and cannot await a server; the app never touches that seam, and
/// the live behaviour these pictures stand for is proven by
/// `swift run Kalki --selftest aggregation`.
enum AggregationSnapshots {

    static var cases: [SnapshotCase] {
        tabCases + toolbarCases + builderCases + previewCases + rawCases + resultCases + sheetCases
    }

    private static let tabSize = CGSize(width: 1_200, height: 900)
    /// Widened from 980 when the toolbar gained its "Export ⌘⇧E" pill — at the old width the
    /// Run button ran off the right-hand edge, which would have hidden the very control these
    /// pictures exist to show.
    private static let toolbarSize = CGSize(width: 1_100, height: 48)
    private static let builderSize = CGSize(width: 480, height: 720)
    private static let headerSize = CGSize(width: 760, height: 44)
    private static let areaSize = CGSize(width: 760, height: 380)
    private static let cardSize = CGSize(width: 470, height: 260)

    // MARK: - Chrome

    /// `ImageRenderer` cannot rasterise the AppKit-backed mono editor, `HSplitView`, `Menu` or
    /// `Stepper`, so every case renders with `documentsStaticRendering` on.
    /// See `EnvironmentValues.documentsStaticRendering`.
    ///
    /// The result renderers are installed first so the loaded pictures show the real Table / JSON
    /// / Tree output rather than the honest "not installed" state.
    @MainActor
    private static func frame<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        installRenderers()
        return content()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Theme.contentBackground)
            .environment(\.documentsStaticRendering, true)
    }

    /// Idempotent; the same calls `KalkiModules.installAll()` makes in the app.
    @MainActor
    private static func installRenderers() {
        DocumentsTableModule.install()
        DocumentJSONModule.install()
        DocumentTreeModule.install()
    }

    // MARK: - Whole tab

    private static var tabCases: [SnapshotCase] {
        [
            SnapshotCase(name: "aggregation-tab-loaded", size: tabSize) {
                frame { AggregationView(model: AggregationPreviewFixtures.loadedModel()) }
            },

            SnapshotCase(name: "aggregation-tab-empty", size: tabSize) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(stages: [], page: nil, phase: .idle)
                return frame { AggregationView(model: model) }
            },

            SnapshotCase(name: "aggregation-tab-read-only", size: tabSize) {
                let model = AggregationPreviewFixtures.model(readOnly: true)
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.writeStages,
                    page: nil,
                    phase: .idle
                )
                return frame { AggregationView(model: model) }
            },
        ]
    }

    // MARK: - Toolbar (AGG-2, AGG-3, AGG-4)

    private static var toolbarCases: [SnapshotCase] {
        [
            SnapshotCase(name: "aggregation-toolbar-idle", size: toolbarSize) {
                let model = AggregationPreviewFixtures.model(
                    store: AggregationPreviewFixtures.store(seeded: true)
                )
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.designStages,
                    page: nil,
                    phase: .idle
                )
                return frame { AggregationToolbar(model: model) }
            },

            SnapshotCase(name: "aggregation-toolbar-running", size: toolbarSize) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.designStages,
                    page: nil,
                    phase: .running(elapsedMS: 1_840)
                )
                return frame { AggregationToolbar(model: model) }
            },

            SnapshotCase(name: "aggregation-toolbar-unsaved", size: toolbarSize) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.designStages,
                    page: nil,
                    phase: .idle
                )
                // An edit is what makes a tab dirty, so make one.
                model.setEnabled(false, forStage: model.pipeline.stages[2].id)
                return frame { AggregationToolbar(model: model) }
            },

            SnapshotCase(name: "aggregation-toolbar-writes", size: toolbarSize) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.writeStages,
                    page: nil,
                    phase: .idle
                )
                return frame { AggregationToolbar(model: model) }
            },

            SnapshotCase(name: "aggregation-toolbar-live-preview-off", size: toolbarSize) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.designStages,
                    page: nil,
                    phase: .idle
                )
                model.livePreviewEnabled = false
                model.sampleSize = 25
                return frame { AggregationToolbar(model: model) }
            },

            // GAPS §3 "Export to language": both halves of the enabled/disabled pair, because a
            // control that is only ever pictured working hides the tooltip that explains it.
            SnapshotCase(name: "aggregation-toolbar-export-enabled", size: toolbarSize) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.designStages,
                    page: AggregationPreviewFixtures.page(
                        AggregationPreviewFixtures.groupedDocuments()
                    ),
                    phase: .loaded
                )
                return frame { AggregationToolbar(model: model) }
            },

            SnapshotCase(name: "aggregation-toolbar-export-disabled", size: toolbarSize) {
                let model = AggregationPreviewFixtures.model()
                // A stage that does not parse: Export, Explain and Run are all refused, each
                // with its own reason in the tooltip.
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.brokenStages,
                    page: nil,
                    phase: .idle
                )
                return frame { AggregationToolbar(model: model) }
            },
        ]
    }

    // MARK: - Stage list (AGG-1)

    private static var builderCases: [SnapshotCase] {
        [
            SnapshotCase(name: "aggregation-stages-loaded", size: builderSize) {
                frame { AggregationBuilderPane(model: AggregationPreviewFixtures.loadedModel()) }
            },

            SnapshotCase(name: "aggregation-stages-empty", size: builderSize) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(stages: [], page: nil, phase: .idle)
                return frame { AggregationBuilderPane(model: model) }
            },

            SnapshotCase(name: "aggregation-stages-parse-error", size: builderSize) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.brokenStages,
                    page: nil,
                    phase: .idle
                )
                return frame { AggregationBuilderPane(model: model) }
            },

            SnapshotCase(name: "aggregation-stages-writes", size: builderSize) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.writeStages,
                    page: nil,
                    phase: .idle
                )
                return frame { AggregationBuilderPane(model: model) }
            },

            SnapshotCase(name: "aggregation-stages-editing-view", size: builderSize) {
                let model = AggregationPreviewFixtures.model(collection: "daily_revenue")
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.viewStages,
                    page: nil,
                    phase: .idle,
                    editingView: (name: "daily_revenue", viewOn: "orders")
                )
                return frame { AggregationBuilderPane(model: model) }
            },

            SnapshotCase(name: "aggregation-stage-disabled", size: cardSize) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.designStages,
                    page: nil,
                    phase: .idle
                )
                model.setEnabled(false, forStage: model.pipeline.stages[0].id)
                return frame {
                    AggregationStageCard(model: model, stage: model.pipeline.stages[0], position: 1)
                        .padding(AggregationMetrics.listPadding)
                }
            },
        ]
    }

    // MARK: - Per-stage preview (AGG-2)

    private static var previewCases: [SnapshotCase] {
        [
            SnapshotCase(name: "aggregation-preview-documents", size: cardSize) {
                let model = AggregationPreviewFixtures.loadedModel()
                return frame {
                    AggregationStageCard(model: model, stage: model.pipeline.stages[0], position: 1)
                        .padding(AggregationMetrics.listPadding)
                }
            },

            SnapshotCase(name: "aggregation-preview-loading", size: cardSize) {
                let model = AggregationPreviewFixtures.model()
                let stages = AggregationPreviewFixtures.designStages
                model.installPreviewState(
                    stages: stages,
                    page: nil,
                    phase: .idle,
                    previews: [stages[1].id: AggregationStagePreview(isLoading: true)],
                    expanded: [stages[1].id]
                )
                return frame {
                    AggregationStageCard(model: model, stage: model.pipeline.stages[1], position: 2)
                        .padding(AggregationMetrics.listPadding)
                }
            },

            SnapshotCase(name: "aggregation-preview-error", size: cardSize) {
                let model = AggregationPreviewFixtures.model()
                let stages = AggregationPreviewFixtures.designStages
                model.installPreviewState(
                    stages: stages,
                    page: nil,
                    phase: .idle,
                    previews: [
                        stages[1].id: AggregationStagePreview(
                            isLoading: false,
                            documents: [],
                            elapsedMS: 0,
                            error: .server(
                                code: 168,
                                message: "Unrecognized expression '$sumOf'"
                            ),
                            hasResult: true
                        ),
                    ],
                    expanded: [stages[1].id]
                )
                return frame {
                    AggregationStageCard(model: model, stage: model.pipeline.stages[1], position: 2)
                        .padding(AggregationMetrics.listPadding)
                }
            },

            SnapshotCase(name: "aggregation-preview-empty", size: cardSize) {
                let model = AggregationPreviewFixtures.model()
                let stages = AggregationPreviewFixtures.designStages
                model.installPreviewState(
                    stages: stages,
                    page: nil,
                    phase: .idle,
                    previews: [
                        stages[0].id: AggregationStagePreview(
                            isLoading: false,
                            documents: [],
                            elapsedMS: 12,
                            error: nil,
                            hasResult: true
                        ),
                    ],
                    expanded: [stages[0].id]
                )
                return frame {
                    AggregationStageCard(model: model, stage: model.pipeline.stages[0], position: 1)
                        .padding(AggregationMetrics.listPadding)
                }
            },

            SnapshotCase(name: "aggregation-preview-write-stage", size: cardSize) {
                let model = AggregationPreviewFixtures.model()
                let stages = AggregationPreviewFixtures.writeStages
                model.installPreviewState(
                    stages: stages,
                    page: nil,
                    phase: .idle,
                    previews: [:],
                    expanded: [stages[2].id]
                )
                return frame {
                    AggregationStageCard(model: model, stage: model.pipeline.stages[2], position: 3)
                        .padding(AggregationMetrics.listPadding)
                }
            },

            SnapshotCase(name: "aggregation-preview-off", size: cardSize) {
                let model = AggregationPreviewFixtures.model()
                let stages = AggregationPreviewFixtures.designStages
                model.installPreviewState(
                    stages: stages,
                    page: nil,
                    phase: .idle,
                    previews: [:],
                    expanded: [stages[0].id]
                )
                model.livePreviewEnabled = false
                return frame {
                    AggregationStageCard(model: model, stage: model.pipeline.stages[0], position: 1)
                        .padding(AggregationMetrics.listPadding)
                }
            },
        ]
    }

    // MARK: - Raw mode (AGG-3)

    private static var rawCases: [SnapshotCase] {
        [
            SnapshotCase(name: "aggregation-raw-mode", size: builderSize) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.designStages,
                    page: nil,
                    phase: .idle
                )
                model.setMode(.raw)
                return frame { AggregationBuilderPane(model: model) }
            },

            SnapshotCase(name: "aggregation-raw-parse-error", size: builderSize) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.designStages,
                    page: nil,
                    phase: .idle
                )
                model.setMode(.raw)
                model.rawText = "[\n  { $match: { status: \"pending\" } },\n  { $sort: { total: -1 }\n]"
                model.validateRawText()
                return frame { AggregationBuilderPane(model: model) }
            },
        ]
    }

    // MARK: - Results (AGG-4, STATE-1/2/3)

    private static var resultCases: [SnapshotCase] {
        [
            SnapshotCase(name: "aggregation-results-header", size: headerSize) {
                frame { AggregationResultsHeader(model: AggregationPreviewFixtures.loadedModel()) }
            },

            SnapshotCase(name: "aggregation-results-header-explain", size: headerSize) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.designStages,
                    page: AggregationPreviewFixtures.explainPage(),
                    phase: .loaded,
                    explain: true
                )
                return frame { AggregationResultsHeader(model: model) }
            },

            SnapshotCase(name: "aggregation-results-idle", size: areaSize) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.designStages,
                    page: nil,
                    phase: .idle
                )
                return frame { AggregationResultsArea(model: model) }
            },

            SnapshotCase(name: "aggregation-results-loading", size: areaSize) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.designStages,
                    page: nil,
                    phase: .running(elapsedMS: 640)
                )
                return frame { AggregationResultsArea(model: model) }
            },

            SnapshotCase(name: "aggregation-results-empty", size: areaSize) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.designStages,
                    page: AggregationPreviewFixtures.page([], executionMS: 88),
                    phase: .loaded
                )
                return frame { AggregationResultsArea(model: model) }
            },

            SnapshotCase(name: "aggregation-results-error", size: areaSize) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.designStages,
                    page: nil,
                    phase: .error(
                        .server(
                            code: 292,
                            message: "Sort exceeded memory limit of 104857600 bytes, "
                                + "but did not opt in to external sorting."
                        )
                    )
                )
                return frame { AggregationResultsArea(model: model) }
            },
        ]
    }

    // MARK: - Sheets and dialogs (AGG-1, AGG-5, STATE-4, STATE-9)

    private static var sheetCases: [SnapshotCase] {
        [
            SnapshotCase(name: "aggregation-operator-picker", size: CGSize(width: 440, height: 460)) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.designStages,
                    page: nil,
                    phase: .idle
                )
                return AggregationStagePicker(
                    model: model,
                    request: AggregationPickerRequest(afterStageID: nil)
                )
                .environment(\.documentsStaticRendering, true)
            },

            SnapshotCase(name: "aggregation-operator-picker-search", size: CGSize(width: 440, height: 460)) {
                let model = AggregationPreviewFixtures.model()
                model.installPreviewState(
                    stages: AggregationPreviewFixtures.designStages,
                    page: nil,
                    phase: .idle
                )
                return AggregationStagePicker(
                    model: model,
                    request: AggregationPickerRequest(afterStageID: nil),
                    initialQuery: "$vectorSearch"
                )
                .environment(\.documentsStaticRendering, true)
            },

            SnapshotCase(name: "aggregation-save-prompt", size: CGSize(width: 420, height: 240)) {
                SavePipelinePrompt(
                    name: .constant("Pending by customer"),
                    namespaceText: "shop.orders",
                    stageSummary: "3 stages · $match → $group → $sort",
                    save: { _ in }
                )
                .environment(\.documentsStaticRendering, true)
            },

            SnapshotCase(name: "aggregation-create-view-prompt", size: CGSize(width: 460, height: 300)) {
                CreateViewPrompt(
                    name: .constant("pending_by_customer"),
                    database: "shop",
                    viewOn: "orders",
                    mongoshCommand: BSONBridge.mongoshCommand(
                        database: "shop",
                        collection: "orders",
                        pipeline: AggregationPreviewFixtures.designStages.compactMap { $0.status.document }
                    ),
                    create: { _ in }
                )
                .environment(\.documentsStaticRendering, true)
            },

            SnapshotCase(name: "aggregation-write-warning", size: CGSize(width: 520, height: 320)) {
                ConfirmDialogView(
                    request: ConfirmRequest(
                        style: .destructive,
                        title: "Run a pipeline that writes to shop.pending_by_tier?",
                        message: "$out writes the pipeline's output to shop.pending_by_tier. "
                            + "Everything already in that collection is replaced.",
                        confirmLabel: "Replace collection",
                        countText: BSONBridge.mongoshCommand(
                            database: "shop",
                            collection: "orders",
                            pipeline: AggregationPreviewFixtures.writeStages.compactMap { $0.status.document }
                        ),
                        resolve: { _ in }
                    ),
                    resolve: { _ in }
                )
                .environment(\.documentsStaticRendering, true)
            },

            SnapshotCase(name: "aggregation-unsaved-changes", size: CGSize(width: 520, height: 240)) {
                ConfirmDialogView(
                    request: ConfirmRequest(
                        style: .unsavedChanges,
                        title: "Save changes to this pipeline?",
                        message: "Your changes will be lost if you don't save them.",
                        confirmLabel: "Save",
                        resolve: { _ in }
                    ),
                    resolve: { _ in }
                )
                .environment(\.documentsStaticRendering, true)
            },
        ]
    }
}
