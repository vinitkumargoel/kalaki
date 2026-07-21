import SwiftUI

// MARK: - Registry

/// Where the result-view modules plug themselves in.
///
/// The query bar owns execution, paging and the VIEW-1 switcher; the three renderings are
/// separate modules (table, JSON, tree). Each registers itself from its own file:
///
/// ```swift
/// // Sources/MangoKit/Features/Documents/Table/DocumentsTableModule.swift
/// enum DocumentsTableModule {
///     @MainActor static func install() {
///         DocumentResultViewRegistry.register(.table) { model in
///             AnyView(DocumentsTableView(model: model))
///         }
///     }
/// }
/// ```
///
/// A mode nobody registered renders an honest "not installed" state and its segment carries a
/// tooltip saying so — there is no placeholder table.
@MainActor
enum DocumentResultViewRegistry {

    private static var providers: [DocumentViewMode: (DocumentsModel) -> AnyView] = [:]

    static func register(_ mode: DocumentViewMode, view: @escaping (DocumentsModel) -> AnyView) {
        providers[mode] = view
    }

    static func isRegistered(_ mode: DocumentViewMode) -> Bool { providers[mode] != nil }

    static var registeredModes: Set<DocumentViewMode> { Set(providers.keys) }

    static func makeView(for mode: DocumentViewMode, model: DocumentsModel) -> AnyView? {
        providers[mode].map { $0(model) }
    }

    /// Test / self-test isolation.
    static func reset() { providers.removeAll() }
}

// MARK: - Results area

/// Everything below the results header: skeleton rows while the first page loads (STATE-2), the
/// burnt-orange error banner with Copy error + Retry (STATE-3), the zero-result empty state
/// (STATE-1), or the registered result view.
struct DocumentResultsArea: View {

    @ObservedObject var model: DocumentsModel

    var body: some View {
        ZStack {
            Theme.contentBackground
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var content: some View {
        if let error = model.phase.error {
            errorState(error)
        } else if model.phase.isRunning, model.page == nil {
            loadingState
        } else if model.isEmptyResult {
            emptyState
        } else if let view = DocumentResultViewRegistry.makeView(for: model.viewMode, model: model) {
            view
        } else if model.page != nil {
            notInstalledState
        } else {
            loadingState
        }
    }

    // MARK: STATE-2

    /// Skeleton rows in the shape of the table — never a centred spinner.
    private var loadingState: some View {
        SkeletonRows(
            shape: .table(columns: skeletonColumns),
            rows: 12,
            showsHeader: true
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityLabel("Loading documents")
    }

    /// Reuses the last page's column widths so the skeleton matches the table it replaces.
    private var skeletonColumns: [CGFloat?] {
        let fields = model.visibleColumns
        guard !fields.isEmpty else { return [150, 96, 90, 56, 170, 150, nil] }
        return fields.prefix(8).map { field in
            model.columnWidths[field.field] ?? (field.field == "_id" ? 150 : 110)
        } + [nil]
    }

    // MARK: STATE-3

    private func errorState(_ error: MangoError) -> some View {
        VStack(spacing: 0) {
            ErrorBanner(
                text: error.localizedDescription,
                detail: model.mongoshCommand,
                retry: error.isRetryable ? { model.retry() } : nil
            )
            .padding(Theme.spacing12)

            HStack(spacing: Theme.spacing8) {
                SecondaryButton("Copy error") { model.copyError() }
                if !error.isRetryable {
                    SecondaryButton("Run again") { model.retry() }
                }
                Spacer()
            }
            .padding(.horizontal, Theme.spacing12)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: STATE-1

    private var emptyState: some View {
        EmptyStateView(
            icon: "line.3.horizontal.decrease.circle",
            title: "No documents match",
            message: "Nothing in \(model.namespaceText) matches this filter. Clear it to see the whole collection.",
            cta: .init("Clear filter") { model.clearFilter() },
            footnote: QueryHistoryFormat.filterText(
                QueryHistoryEntry(
                    namespace: model.namespace,
                    filterText: model.draft.filterText,
                    durationMS: 0,
                    resultCount: 0
                )
            )
        )
    }

    // MARK: Missing module

    private var notInstalledState: some View {
        EmptyStateView(
            icon: "square.dashed",
            title: "\(model.viewMode.owningModule) is not installed",
            message: "This build of Mango does not include the \(model.viewMode.title.lowercased()) "
                + "renderer. The query bar, execution, paging and history are.",
            footnote: "\(model.documents.count) document(s) loaded from \(model.namespaceText)"
        )
    }
}
