import SwiftUI

/// The connection manager window — design 2c, 880 × 580, resizable.
///
/// Toolbar (title, live search ⌘F, accent ＋ New ⌘N) · 176 pt rail (All / ★ Favorites / GROUPS /
/// Import-Export) · row list with the CTX-8 context menu · Keychain footer.
struct ConnectionManagerView: View {

    @StateObject private var model: ConnectionManagerModel
    @Environment(\.openWindow) private var openWindow

    @FocusState private var searchFocused: Bool
    @FocusState private var listFocused: Bool

    /// Swaps the editable fields and the pop-up menu for static chrome, so `ImageRenderer` can
    /// rasterise the window. The app always uses the live controls.
    private let staticRendering: Bool

    init(model: ConnectionManagerModel? = nil, staticRendering: Bool = false) {
        _model = StateObject(wrappedValue: model ?? ConnectionManagerModel())
        self.staticRendering = staticRendering
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar

            HStack(spacing: 0) {
                ConnectionRailView(model: model, staticRendering: staticRendering)
                list
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.contentBackground)
        .onAppear {
            model.onConnected = { id in
                WorkspaceLaunch.open(connectionID: id, hub: model.hub, openWindow: openWindow)
            }
            model.reconcileSelection()
        }
        .onDisappear { model.cancelAllConnects() }
        .appAction(.findInResults) { searchFocused = true }
        .appAction(.importConnections) { model.runImport() }
        .appAction(.exportConnections) { model.runExportAll() }
        .sheet(item: promptBinding) { _ in
            ConnectionGroupPromptSheet(model: model, staticRendering: staticRendering)
        }
    }

    // MARK: - Toolbar

    private var toolbar: some View {
        HStack(spacing: Theme.gapInline) {
            // Room for the hidden-title-bar window's traffic lights.
            Color.clear.frame(width: 52, height: 12).accessibilityHidden(true)

            Text("Connections")
                .font(Theme.title)
                .foregroundColor(Theme.textPrimary)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: Theme.gapRow)

            ConnectionSearchField(
                text: $model.searchText,
                focused: $searchFocused,
                staticRendering: staticRendering
            )
            .frame(width: 190)

            AccentButton(
                "＋ New",
                command: .newConnection,
                help: model.canCreateConnection
                    ? "Create a new connection"
                    : model.editorUnavailableHelp
            ) {
                model.newConnection()
            }
            // ⌘N is bound once, in the menu bar, to the app-wide `.newConnection` command that
            // the module installer registers — no second local binding for the same key.
            .disabled(!model.canCreateConnection)
        }
        .padding(.horizontal, Theme.gutter)
        .frame(height: Theme.toolbarHeight)
        .frame(maxWidth: .infinity)
        .background(Theme.tabStripBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderStrongWarm).frame(height: Theme.hairline)
        }
    }

    // MARK: - List

    @ViewBuilder
    private var list: some View {
        Group {
            if model.hasNoProfiles {
                noProfilesState
            } else if model.searchFoundNothing {
                noMatchesState
            } else if model.scopeIsEmpty {
                emptyScopeState
            } else {
                rows
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.contentBackground)
    }

    private var rowViews: some View {
        ForEach(model.visibleProfiles) { profile in
            ConnectionRowView(
                model: model,
                profile: profile,
                status: model.status(for: profile.id),
                isSelected: model.selectedID == profile.id
            )
            .id(profile.id)
        }
    }

    @ViewBuilder
    private var rows: some View {
        if staticRendering {
            // `ImageRenderer` gives a ScrollView no viewport, so nothing inside one is ever laid
            // out. The snapshot pass therefore stacks the same rows eagerly.
            VStack(spacing: Theme.stepMicro) { rowViews }
                .padding(.horizontal, ConnectionRowMetrics.listInset)
                .padding(.vertical, Theme.gapInline)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        } else {
            liveRows
        }
    }

    private var liveRows: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: Theme.stepMicro) { rowViews }
                    .padding(.horizontal, ConnectionRowMetrics.listInset)
                    .padding(.vertical, Theme.gapInline)
            }
            .focusable()
            .focusEffectDisabled()
            .focused($listFocused)
            .onMoveCommand { direction in
                switch direction {
                case .up: model.moveSelection(by: -1)
                case .down: model.moveSelection(by: 1)
                default: break
                }
                if let id = model.selectedID { proxy.scrollTo(id) }
            }
            .onKeyPress(.return) {
                model.openSelected()
                return .handled
            }
            .onKeyPress(.delete) {
                model.removeSelected()
                return .handled
            }
            .onKeyPress(.escape) {
                guard model.isSearching else { return .ignored }
                model.clearSearch()
                return .handled
            }
            .accessibilityLabel("Saved connections")
        }
    }

    // MARK: - Empty states (STATE-1)

    private var noProfilesState: some View {
        EmptyStateView(
            icon: "point.3.connected.trianglepath.dotted",
            title: "No connections yet",
            message: "Add a MongoDB connection to start exploring. Kalki keeps passwords in the "
                + "macOS Keychain, never in its own files.",
            cta: model.canCreateConnection
                ? .init("Add Connection", command: .newConnection) { model.newConnection() }
                : nil,
            secondary: .init("Import…") { model.runImport() },
            footnote: model.canCreateConnection ? nil : model.editorUnavailableHelp
        )
    }

    private var noMatchesState: some View {
        EmptyStateView(
            icon: "magnifyingglass",
            title: "No connections match “\(model.trimmedSearch)”",
            message: "Search looks at the name, the connection string, the group and the "
                + "environment badge.",
            cta: .init("Clear Search") { model.clearSearch() }
        )
    }

    private var emptyScopeState: some View {
        EmptyStateView(
            icon: model.rail == .favorites ? "star" : "folder",
            title: model.rail.title,
            message: model.scopeEmptyMessage,
            cta: .init("Show All Connections") {
                model.rail = .all
                model.reconcileSelection()
            }
        )
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: Theme.gapInline) {
            Text("Passwords and private keys are stored in the macOS Keychain — never in the export file.")
                .font(Theme.caption)
                .foregroundColor(Theme.textTertiary)
            Spacer()
            Text(countSummary)
                .font(Theme.monoSmall)
                .foregroundColor(Theme.textTertiary)
        }
        .padding(.horizontal, Theme.gutter)
        .frame(height: Theme.statusBarHeight)
        .frame(maxWidth: .infinity)
        .background(Theme.toolbarBackground)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
        }
    }

    private var countSummary: String {
        let shown = model.visibleProfiles.count
        let total = model.store.profiles.count
        let connected = model.store.profiles.filter { model.status(for: $0.id).isConnected }.count
        var text = shown == total ? "\(total)" : "\(shown) of \(total)"
        if connected > 0 { text += " · \(connected) open" }
        return text
    }

    // MARK: - Bindings

    private var promptBinding: Binding<ConnectionManagerModel.GroupPrompt?> {
        Binding(
            get: { model.groupPrompt },
            set: { if $0 == nil { model.cancelGroupPrompt() } }
        )
    }
}

// MARK: - Search field

/// The toolbar search from design 2c, with an external focus binding so ⌘F can put the caret in
/// it. (`UI/Components/SearchField` owns the same chrome but keeps its focus state private.)
struct ConnectionSearchField: View {

    @Binding var text: String
    var focused: FocusState<Bool>.Binding
    var staticRendering: Bool = false

    var body: some View {
        HStack(spacing: Theme.gapTight) {
            Image(systemName: "magnifyingglass")
                .font(Theme.control)
                .foregroundColor(Theme.textSecondarySoft)
                .accessibilityHidden(true)

            if staticRendering {
                Text(text.isEmpty ? "Search" : text)
                    .font(Theme.control)
                    .foregroundColor(text.isEmpty ? Theme.textTertiary : Theme.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Search connections")
            } else {
                TextField("Search", text: $text)
                    .textFieldStyle(.plain)
                    .font(Theme.control)
                    .foregroundColor(Theme.textPrimary)
                    .focused(focused)
                    .accessibilityLabel("Search connections")
            }

            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(Theme.control)
                        .foregroundColor(Theme.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Clear the search (Esc)")
                .accessibilityLabel("Clear the search")
            } else if let hint = Shortcuts.display(for: .findInResults) {
                KeyHint(hint)
            }
        }
        .padding(.horizontal, Theme.gutterTight)
        .padding(.vertical, Theme.gapLabel)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .fill(Theme.contentBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .strokeBorder(Theme.inputBorder, lineWidth: Theme.hairline)
        )
    }
}

// MARK: - Module installation

/// Registers the manager as the connections window's content (the `AppSceneContent` seam).
@MainActor
enum ConnectionManagerModule {
    static func install() {
        AppSceneContent.connections = { AnyView(ConnectionManagerView()) }
    }
}
