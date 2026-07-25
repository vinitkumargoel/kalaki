import SwiftUI

/// The database-overview tab (design 2f) — DBOV-1…6, CTX-9, STATE-1/2/3/4/7.
///
/// Everything on screen is one live `listCollections` + `$collStats` snapshot: the header totals
/// are the sum of the rows beneath them, so the two can never disagree.
struct DatabaseOverviewView: View {

    @StateObject private var model: DatabaseOverviewModel

    /// `ImageRenderer` gives a `ScrollView` no viewport, so nothing inside one is ever laid out.
    /// The snapshot pass therefore stacks the very same rows eagerly.
    private let staticRendering: Bool

    init(context: TabContext) {
        _model = StateObject(wrappedValue: DatabaseOverviewModel(context: context))
        staticRendering = false
    }

    /// Verification seam: renders a model the harness has already loaded.
    init(model: DatabaseOverviewModel, staticRendering: Bool = false) {
        _model = StateObject(wrappedValue: model)
        self.staticRendering = staticRendering
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let operation = model.operation {
                OverviewOperationStrip(
                    operation: operation,
                    cancel: { model.cancelOperation() },
                    staticRendering: staticRendering
                )
            }
            if let warning = model.statsUnavailableText {
                MessageBanner(tone: .warning, text: warning, retryTitle: "Retry") { model.refresh() }
            }
            content
        }
        .background(Theme.contentBackground)
        // ⌘⇧N itself is registered once per window by the shell (`WorkspaceCommands`), keyed off
        // the active tab's database — registering it again here would take the binding away from
        // the window when this tab closes. The header button's KeyHint is therefore truthful
        // without a second registration.
        .sheet(item: $model.sheet) { sheet in sheetContent(sheet) }
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Database overview for \(model.database)")
    }

    // MARK: - Header (DBOV-1)

    /// DBOV-1 plus the staleness stamp DBOV-2 used to give its own strip.
    ///
    /// The strip below this bar carried `Stats refreshed 4 min ago —` and a `refresh` link that
    /// ran the same load as the ⟳ sitting a few points to the right of it. Folding the stamp in
    /// beside that button keeps the information, drops the duplicate control, and returns 24 pt
    /// of vertical space to the table (visual.html §5).
    private var header: some View {
        HStack(spacing: Theme.gapInline) {
            Text(model.database)
                .font(Theme.bodyStrong)
                .foregroundColor(Theme.textPrimary)
                .lineLimit(1)

            MonoText(model.summaryText, color: Theme.textSecondarySoft, size: 11)
                .layoutPriority(1)

            Spacer(minLength: Theme.gapInline)

            Text(model.stalenessText)
                .font(Theme.footnote)
                .foregroundColor(Theme.textTertiary)
                .lineLimit(1)
                .help("How old these numbers are. Use ⟳ to read them again.")
                .accessibilityLabel("Statistics \(model.stalenessText)")

            refreshControl

            AccentButton("＋ New Collection", command: .newCollection) {
                model.sheet = .createCollection
            }
            .disabled(model.isReadOnly)
            .help(model.mutationHelp("Create a collection in \(model.database)"))
        }
        .padding(.horizontal, OverviewLayout.rowPadding)
        .frame(height: Theme.toolbarHeight)
        .frame(maxWidth: .infinity)
        .background(Theme.toolbarBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
        }
    }

    /// DBOV-2: a manual refresh replaces the ⟳ with a brief spinner and updates the table in
    /// place — the skeleton is reserved for the very first load.
    @ViewBuilder
    private var refreshControl: some View {
        if model.phase == .refreshing || model.busyOperations > 0 {
            // `ImageRenderer` cannot rasterise a spinner, so the snapshot pass draws the same
            // glyph the button carries, dimmed, rather than a hazard bar.
            Group {
                if staticRendering {
                    Image(systemName: "arrow.clockwise")
                        .font(Theme.control)
                        .foregroundColor(Theme.textTertiary)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: 26, height: 20)
            .help("Refreshing statistics…")
            .accessibilityLabel("Refreshing statistics")
        } else {
            IconButton(systemName: "arrow.clockwise", help: "Refresh statistics") { model.refresh() }
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if model.phase.isLoadingFirstTime, model.collections.isEmpty {
            loadingState
        } else if let error = model.errorMessage {
            errorState(error)
        } else if model.isEmptyDatabase {
            emptyState
        } else {
            table
        }
    }

    /// STATE-2: skeleton rows in the shape of the stats table, never a centred spinner.
    private var loadingState: some View {
        VStack(spacing: 0) {
            OverviewTableHeader(model: model)
            SkeletonRows(shape: .statsTable, rows: OverviewLayout.skeletonRows)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.contentBackgroundAlt)
    }

    /// STATE-3: the whole listing failed — burnt orange, with a retry that re-runs the load.
    private func errorState(_ message: String) -> some View {
        VStack(spacing: 0) {
            ErrorBanner(text: message, retry: { model.refresh() })
                .padding(OverviewLayout.rowPadding)
            EmptyStateView(
                icon: "exclamationmark.triangle",
                title: "Statistics unavailable",
                message: "Kalki could not read the collection list for \(model.database) from "
                    + "\(model.profile.name).",
                cta: .init("Retry") { model.refresh() }
            )
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.contentBackgroundAlt)
    }

    /// DBOV-6 / STATE-1.
    private var emptyState: some View {
        EmptyStateView(
            icon: "tray",
            title: "No collections in \(model.database)",
            message: model.isReadOnly
                ? "This database exists but holds no collections yet."
                : "This database exists but holds no collections yet. Create the first one to start "
                    + "inserting documents.",
            cta: model.isReadOnly
                ? nil
                : .init("＋ New Collection", command: .newCollection) { model.sheet = .createCollection },
            footnote: model.isReadOnly ? DatabaseOverviewModel.readOnlyHelp : nil
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.contentBackgroundAlt)
    }

    /// Header, rows, and a totals row that gives the table a bottom edge.
    ///
    /// Without the footer a six-row listing ended at row six and the remaining ~650 pt of the tab
    /// was unstyled white with nothing to say whether that was the end of the data or the start of
    /// a rendering fault. The footer is pinned below the scroll area, not appended to the rows, so
    /// it closes the table whether the listing is short or scrolled (visual.html §5).
    private var table: some View {
        VStack(spacing: 0) {
            OverviewTableHeader(model: model)
            rows
                .background(Theme.contentBackgroundAlt)
            OverviewTableFooter(totals: model.totals)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var rowViews: some View {
        ForEach(model.collections) { info in
            OverviewRow(model: model, info: info, staticRendering: staticRendering)
        }
    }

    @ViewBuilder
    private var rows: some View {
        if staticRendering {
            VStack(spacing: 0) { rowViews }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            // NFR-2: the table takes focus so ↑/↓ move the selection and ↩ opens it — the whole
            // overview is reachable without a mouse.
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) { rowViews }
                }
                .focusable()
                .focusEffectDisabled()
                .onMoveCommand { direction in
                    switch direction {
                    case .up: model.moveSelection(by: -1)
                    case .down: model.moveSelection(by: 1)
                    default: break
                    }
                    if let name = model.selectedCollection {
                        proxy.scrollTo(model.database + "." + name)
                    }
                }
                .onKeyPress(.return) {
                    model.openSelected()
                    return .handled
                }
                .accessibilityLabel("Collections in \(model.database)")
            }
        }
    }

    // MARK: - Sheets (DBOV-4/5)

    @ViewBuilder
    private func sheetContent(_ sheet: OverviewSheet) -> some View {
        switch sheet {
        case .createCollection:
            CreateCollectionSheet(
                database: model.database,
                existingNames: model.existingNames,
                create: { name, options in model.createCollection(name: name, options: options) },
                cancel: { model.sheet = nil }
            )

        case .rename(let name):
            if let info = model.collection(named: name) {
                RenameCollectionSheet(
                    namespace: info.namespace,
                    currentName: info.name,
                    existingNames: model.existingNames,
                    rename: { newName in model.rename(info, to: newName) },
                    cancel: { model.sheet = nil }
                )
            }

        case .clone(let name):
            if let info = model.collection(named: name) {
                CloneCollectionSheet(
                    namespace: info.namespace,
                    sourceName: info.name,
                    existingNames: model.existingNames,
                    documentCount: info.stats?.documentCount,
                    clone: { destination in model.clone(info, to: destination) },
                    cancel: { model.sheet = nil }
                )
            }
        }
    }
}
