import SwiftUI

/// A Documents tab: query bar (QRY-1/2/3), results header (VIEW-1, QRY-4) and the results area
/// (STATE-1/2/3), stacked exactly as design 1a lays them out under the tab strip.
struct DocumentsView: View {

    @StateObject private var model: DocumentsModel

    init(context: TabContext) {
        _model = StateObject(wrappedValue: DocumentsModel(context: context))
    }

    /// Direct initialiser for snapshots, previews and self-tests that build the model themselves.
    init(model: DocumentsModel) {
        _model = StateObject(wrappedValue: model)
    }

    var body: some View {
        VStack(spacing: 0) {
            QueryBarView(model: model)
                .popover(isPresented: $model.historyPresented, arrowEdge: .bottom) {
                    QueryHistoryPopover(model: model)
                }
            ResultsHeaderView(model: model)
            DocumentResultsArea(model: model)
        }
        .background(Theme.contentBackground)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        // Publishes the current find to the ⌘K palette while this tab is on screen.
        .codeExportTarget(tab: model.tabID) { [weak model] in model?.codeExportOffer }
        .appAction(.runQuery, enabled: model.draft.isRunnable && !model.phase.isRunning) {
            model.run()
        }
        .appAction(.queryHistory) {
            model.historyPresented.toggle()
        }
        .appAction(.viewTable) { model.viewMode = .table }
        .appAction(.viewJSON) { model.viewMode = .json }
        .appAction(.viewTree) { model.viewMode = .tree }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Documents in \(model.namespaceText)")
    }
}

/// Installs the Documents tab content (SHELL-2 / NAV-3).
///
/// The wave integrator calls this from `KalkiModules.installAll()`; it is idempotent, so
/// self-tests and smoke steps call it too.
enum DocumentsModule {

    @MainActor
    static func install() {
        TabContentRegistry.register(.documents) { context in
            AnyView(DocumentsView(context: context))
        }
    }
}
