import SwiftUI

// MARK: - Results header (AGG-4, VIEW-1)

/// The same header row a Documents tab uses — Table / JSON / Tree with its `⌘1–3` hint on the
/// left, the range and paging on the right — driven by the aggregation's own page rather than a
/// find (AGG-4).
struct AggregationResultsHeader: View {

    @ObservedObject var model: AggregationModel

    var body: some View {
        HStack(spacing: Theme.gapInline) {
            viewSwitcher

            Text("⌘1–3")
                .font(Theme.keyHintFont)
                .foregroundColor(Theme.shortcutHint)
                .accessibilityHidden(true)

            if model.isShowingExplain {
                OutlineBadge(
                    text: "EXPLAIN",
                    accessibilityText: "Showing an explain plan",
                    help: "The result area is showing the server's execution plan for this "
                        + "pipeline, not its documents. Run the pipeline to go back to documents."
                )
            }

            OutlineBadge(
                text: "COMPUTED",
                accessibilityText: "Aggregation output is computed",
                help: "Aggregation output is computed by the server, not stored, so editing and "
                    + "deleting rows is disabled here. Open the collection in a Documents tab to "
                    + "change the underlying documents."
            )

            Spacer(minLength: Theme.gapRow)

            rangeText

            pagingControls
        }
        .padding(.horizontal, Theme.gutterTight)
        .frame(height: 32)
        .background(Theme.contentBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderHairlineWarm).frame(height: Theme.hairline)
        }
    }

    private var viewSwitcher: some View {
        HStack(spacing: 0) {
            ForEach(DocumentViewMode.allCases) { mode in
                segment(mode)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.segmentedBackground)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Result view")
    }

    private func segment(_ mode: DocumentViewMode) -> some View {
        let isSelected = model.results.viewMode == mode
        let isInstalled = DocumentResultViewRegistry.isRegistered(mode)
        return Button {
            model.results.viewMode = mode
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
        .help(isInstalled
              ? "Show results as \(mode.title.lowercased()) (\(Shortcuts.display(for: mode.command) ?? ""))"
              : "\(mode.owningModule) is not installed in this build.")
        .accessibilityLabel("\(mode.title) view")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    @ViewBuilder
    private var rangeText: some View {
        if let text = model.resultRangeText {
            Text(text)
                .font(Theme.mono(11))
                .foregroundColor(Theme.textSecondary)
                .monospacedDigit()
                .lineLimit(1)
                .help("Documents in this page of the pipeline's output, and how long the server took.")
                .accessibilityLabel("Results \(text)")
        } else if model.phase.isRunning {
            Text("Running… \(QueryBarView.elapsedText(model.phase.elapsedMS ?? 0))")
                .font(Theme.mono(11))
                .foregroundColor(Theme.textSecondary)
                .monospacedDigit()
        }
    }

    private var pagingControls: some View {
        HStack(spacing: Theme.gapInline) {
            Button(action: model.previousPage) {
                Image(systemName: "chevron.left").font(Theme.control)
            }
            .buttonStyle(.plain)
            .foregroundColor(model.canGoPreviousPage ? Theme.textPrimarySoft : Theme.statusIdle)
            .disabled(!model.canGoPreviousPage)
            .help(model.canGoPreviousPage ? "Previous page" : "You are on the first page")
            .accessibilityLabel("Previous page")

            Button(action: model.nextPage) {
                Image(systemName: "chevron.right").font(Theme.control)
            }
            .buttonStyle(.plain)
            .foregroundColor(model.canGoNextPage ? Theme.textPrimarySoft : Theme.statusIdle)
            .disabled(!model.canGoNextPage)
            .help(model.canGoNextPage ? "Next page" : "You are on the last page")
            .accessibilityLabel("Next page")
        }
    }
}

// MARK: - Results area (STATE-1/2/3)

/// Skeleton rows while the pipeline runs, the burnt-orange banner when it fails, an honest empty
/// state when it returns nothing, and otherwise the registered Table / JSON / Tree renderer
/// drawing the aggregation's page.
struct AggregationResultsArea: View {

    @ObservedObject var model: AggregationModel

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
        } else if model.page == nil {
            idleState
        } else if model.page?.docs.isEmpty == true {
            emptyState
        } else if let view = DocumentResultViewRegistry.makeView(
            for: model.results.viewMode,
            model: model.results
        ) {
            view
        } else {
            notInstalledState
        }
    }

    private var loadingState: some View {
        SkeletonRows(shape: .table(columns: [150, 110, 110, 90, nil]), rows: 12, showsHeader: true)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .accessibilityLabel("Running the pipeline")
    }

    private var idleState: some View {
        EmptyStateView(
            icon: "arrow.triangle.branch",
            title: "Nothing has run yet",
            message: "Build the pipeline on the left, then press Run to execute it against "
                + "\(model.database).\(model.sourceCollection).",
            footnote: model.mongoshCommand
        )
    }

    private var emptyState: some View {
        EmptyStateView(
            icon: "line.3.horizontal.decrease.circle",
            title: model.isShowingExplain ? "The plan came back empty" : "The pipeline returned no documents",
            message: "Nothing survived the \(model.pipeline.enabledStages.count) enabled stage(s). "
                + "Disable the narrowing stages one at a time, or open a stage preview to see "
                + "where the documents stop.",
            footnote: model.mongoshCommand
        )
    }

    private func errorState(_ error: KalkiError) -> some View {
        VStack(spacing: 0) {
            ErrorBanner(
                text: error.localizedDescription,
                detail: model.mongoshCommand,
                retry: error.isRetryable ? { model.retry() } : nil
            )
            .padding(Theme.gutterTight)

            HStack(spacing: Theme.gapInline) {
                SecondaryButton("Copy error") { model.copyError() }
                if !error.isRetryable {
                    SecondaryButton("Run again") { model.retry() }
                }
                Spacer()
            }
            .padding(.horizontal, Theme.gutterTight)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var notInstalledState: some View {
        EmptyStateView(
            icon: "square.dashed",
            title: "\(model.results.viewMode.owningModule) is not installed",
            message: "This build of Kalki does not include the "
                + "\(model.results.viewMode.title.lowercased()) renderer. The pipeline builder, "
                + "per-stage previews and execution are.",
            footnote: "\(model.page?.docs.count ?? 0) document(s) returned by the pipeline"
        )
    }
}
