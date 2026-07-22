import SwiftUI

/// Snapshot coverage for every state the query bar, results header and results area can be in.
///
///     swift run Kalaki --snapshot .artifacts/snapshots
///
/// Registration: the integrator adds `+ DocumentsSnapshots.cases` to `Registry.snapshots`.
///
/// The pages, counts and history rows come from ``DocumentsPreviewFixtures`` and are installed
/// through ``DocumentsModel/installPreviewState(page:count:phase:stats:)``. `ImageRenderer` is
/// synchronous and cannot await a server; the app never touches either seam, and the live
/// behaviour these pictures stand for is proven by `swift run Kalaki --selftest documents`.
enum DocumentsSnapshots {

    static var cases: [SnapshotCase] {
        barCases + optionCases + headerCases + resultCases + historyCases
    }

    private static let barSize = CGSize(width: 900, height: 96)
    private static let optionsSize = CGSize(width: 900, height: 300)
    private static let headerSize = CGSize(width: 900, height: 60)
    private static let areaSize = CGSize(width: 900, height: 420)
    private static let tabSize = CGSize(width: 900, height: 560)

    // MARK: - Chrome

    /// Wraps a case in the page background and turns on static rendering, because
    /// `ImageRenderer` cannot rasterise the AppKit-backed query editor.
    /// See `EnvironmentValues.documentsStaticRendering`.
    private static func frame<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .background(Theme.contentBackground)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Theme.contentBackground)
            .environment(\.documentsStaticRendering, true)
    }

    // MARK: - Query bar (QRY-1, QRY-3, QRY-4)

    private static var barCases: [SnapshotCase] {
        [
            SnapshotCase(name: "documents-bar-idle", size: barSize) {
                let model = DocumentsPreviewFixtures.model(filter: QueryDraft.seededFilter)
                model.installPreviewState(page: DocumentsPreviewFixtures.page())
                return frame { QueryBarView(model: model) }
            },

            SnapshotCase(name: "documents-bar-with-filter", size: barSize) {
                let model = DocumentsPreviewFixtures.loadedModel()
                model.draft.sortText = "{ placedAt: -1 }"
                model.draft.limitText = "25"
                return frame { QueryBarView(model: model) }
            },

            SnapshotCase(name: "documents-bar-parse-error", size: barSize) {
                let model = DocumentsPreviewFixtures.model(filter: "{ status: \"pending\", total: { $gt: }")
                model.installPreviewState(page: DocumentsPreviewFixtures.page())
                return frame { QueryBarView(model: model) }
            },

            SnapshotCase(name: "documents-bar-running", size: barSize) {
                let model = DocumentsPreviewFixtures.model()
                model.installPreviewState(page: nil, phase: .running(elapsedMS: 1_420))
                return frame { QueryBarView(model: model) }
            },
        ]
    }

    // MARK: - Options panel (QRY-2)

    private static var optionCases: [SnapshotCase] {
        [
            SnapshotCase(name: "documents-options-expanded", size: optionsSize) {
                let model = DocumentsPreviewFixtures.loadedModel()
                model.draft.projectionText = "{ _id: 1, status: 1, total: 1 }"
                model.draft.sortText = "{ placedAt: -1 }"
                model.draft.limitText = "25"
                model.draft.maxTimeMSText = "15000"
                model.optionsExpanded = true
                return frame { QueryBarView(model: model) }
            },

            SnapshotCase(name: "documents-options-invalid", size: optionsSize) {
                let model = DocumentsPreviewFixtures.loadedModel()
                model.draft.sortText = "{ placedAt: "
                model.draft.limitText = "many"
                model.draft.collationText = "{ locale: }"
                model.optionsExpanded = true
                return frame { QueryBarView(model: model) }
            },

            SnapshotCase(name: "documents-save-prompt", size: CGSize(width: 420, height: 240)) {
                SaveQueryPromptSnapshot()
            },
        ]
    }

    // MARK: - Results header (QRY-4, VIEW-1)

    private static var headerCases: [SnapshotCase] {
        [
            SnapshotCase(name: "documents-results-header-first-page", size: headerSize) {
                let model = DocumentsPreviewFixtures.loadedModel()
                return frame { ResultsHeaderView(model: model) }
            },

            SnapshotCase(name: "documents-results-header-mid-page", size: headerSize) {
                let model = DocumentsPreviewFixtures.model()
                model.installPreviewState(
                    page: DocumentsPreviewFixtures.page(skip: 150, limit: 50),
                    count: CountResult(value: 1_248_003, isEstimate: true, strategy: .capped, elapsedMS: 61),
                    phase: .loaded,
                    stats: DocumentsPreviewFixtures.stats()
                )
                model.viewMode = .json
                return frame { ResultsHeaderView(model: model) }
            },

            SnapshotCase(name: "documents-results-header-exact-count", size: headerSize) {
                let model = DocumentsPreviewFixtures.model(filter: "{ status: \"refunded\" }")
                model.installPreviewState(
                    page: DocumentsPreviewFixtures.page(),
                    count: CountResult(value: 312, isEstimate: false, strategy: .exact, elapsedMS: 9),
                    phase: .loaded,
                    stats: DocumentsPreviewFixtures.stats()
                )
                model.viewMode = .tree
                return frame { ResultsHeaderView(model: model) }
            },
        ]
    }

    // MARK: - Results area (STATE-1/2/3, VIEW-1)

    private static var resultCases: [SnapshotCase] {
        [
            SnapshotCase(name: "documents-loading-skeleton", size: areaSize) {
                let model = DocumentsPreviewFixtures.model()
                model.installPreviewState(page: nil, phase: .running(elapsedMS: 320))
                return DocumentResultsArea(model: model)
                    .environment(\.documentsStaticRendering, true)
            },

            SnapshotCase(name: "documents-empty-result", size: areaSize) {
                let model = DocumentsPreviewFixtures.model(filter: "{ status: \"cancelled\" }")
                model.installPreviewState(
                    page: QueryPage(docs: [], executionMS: 11, page: PageSpec(skip: 0, limit: 50)),
                    count: CountResult(value: 0, isEstimate: false, strategy: .exact, elapsedMS: 6),
                    phase: .loaded,
                    stats: DocumentsPreviewFixtures.stats()
                )
                return DocumentResultsArea(model: model)
                    .environment(\.documentsStaticRendering, true)
            },

            // STATE-1 distinguishes three zero-row states. `documents-empty-result` above is the
            // filtered "no matches" one; these two are the other branches of
            // `DocumentsModel.emptyResultKind`, which had no picture before.
            SnapshotCase(name: "documents-empty-collection", size: areaSize) {
                let model = DocumentsPreviewFixtures.model(filter: "{ }")
                model.installPreviewState(
                    page: QueryPage(docs: [], executionMS: 4, page: PageSpec(skip: 0, limit: 50)),
                    count: CountResult(value: 0, isEstimate: false, strategy: .exact, elapsedMS: 2),
                    phase: .loaded,
                    stats: DocumentsPreviewFixtures.stats()
                )
                return DocumentResultsArea(model: model)
                    .environment(\.documentsStaticRendering, true)
            },

            SnapshotCase(name: "documents-empty-collection-read-only", size: areaSize) {
                let model = DocumentsPreviewFixtures.model(filter: "{ }", readOnly: true)
                model.installPreviewState(
                    page: QueryPage(docs: [], executionMS: 4, page: PageSpec(skip: 0, limit: 50)),
                    count: CountResult(value: 0, isEstimate: false, strategy: .exact, elapsedMS: 2),
                    phase: .loaded,
                    stats: DocumentsPreviewFixtures.stats()
                )
                return DocumentResultsArea(model: model)
                    .environment(\.documentsStaticRendering, true)
            },

            SnapshotCase(name: "documents-past-last-page", size: areaSize) {
                let model = DocumentsPreviewFixtures.model(filter: "{ }")
                model.draft.skipText = "900000"
                model.installPreviewState(
                    page: QueryPage(docs: [], executionMS: 37, page: PageSpec(skip: 900_000, limit: 25)),
                    count: CountResult(value: 1_248_003, isEstimate: true, strategy: .capped, elapsedMS: 58),
                    phase: .loaded,
                    stats: DocumentsPreviewFixtures.stats()
                )
                return DocumentResultsArea(model: model)
                    .environment(\.documentsStaticRendering, true)
            },

            SnapshotCase(name: "documents-error-banner", size: areaSize) {
                let model = DocumentsPreviewFixtures.model(filter: "{ total: { $gt: 100 } }")
                model.installPreviewState(
                    page: nil,
                    phase: .error(.timeout),
                    stats: DocumentsPreviewFixtures.stats()
                )
                return DocumentResultsArea(model: model)
                    .environment(\.documentsStaticRendering, true)
            },

            SnapshotCase(name: "documents-error-permission-denied", size: areaSize) {
                let model = DocumentsPreviewFixtures.model(readOnly: true)
                model.installPreviewState(
                    page: nil,
                    phase: .error(.permissionDenied("not authorized on shop to execute command find")),
                    stats: DocumentsPreviewFixtures.stats()
                )
                return DocumentResultsArea(model: model)
                    .environment(\.documentsStaticRendering, true)
            },

            SnapshotCase(name: "documents-view-not-installed", size: areaSize) {
                let model = DocumentsPreviewFixtures.loadedModel()
                return DocumentResultsArea(model: model)
                    .environment(\.documentsStaticRendering, true)
            },

            SnapshotCase(name: "documents-tab-loaded", size: tabSize) {
                let model = DocumentsPreviewFixtures.loadedModel()
                model.draft.sortText = "{ placedAt: -1 }"
                return VStack(spacing: 0) {
                    QueryBarView(model: model)
                    ResultsHeaderView(model: model)
                    DocumentResultsArea(model: model)
                }
                .background(Theme.contentBackground)
                .environment(\.documentsStaticRendering, true)
            },
        ]
    }

    // MARK: - History (QRY-6, CTX-7)

    private static var historyCases: [SnapshotCase] {
        [
            SnapshotCase(name: "documents-history-popover", size: CGSize(width: 460, height: 440)) {
                let model = DocumentsPreviewFixtures.model(history: DocumentsPreviewFixtures.historyStore())
                model.installPreviewState(
                    page: DocumentsPreviewFixtures.page(),
                    count: CountResult(value: 1_248_003, isEstimate: true, strategy: .capped, elapsedMS: 61)
                )
                return QueryHistoryPopover(model: model)
                    .environment(\.documentsStaticRendering, true)
            },

            SnapshotCase(name: "documents-history-empty", size: CGSize(width: 460, height: 300)) {
                let model = DocumentsPreviewFixtures.model(
                    history: DocumentsPreviewFixtures.historyStore(seeded: false)
                )
                return QueryHistoryPopover(model: model)
                    .environment(\.documentsStaticRendering, true)
            },
        ]
    }
}

/// The save-query sheet, rendered with a name already typed so the enabled Save button is visible.
private struct SaveQueryPromptSnapshot: View {
    @State private var name = "Unfulfilled high-value"

    var body: some View {
        SaveQueryPrompt(name: $name) { _ in }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.sheetBackground)
            .environment(\.documentsStaticRendering, true)
    }
}
