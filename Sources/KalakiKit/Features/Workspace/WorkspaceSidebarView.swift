import SwiftUI

// MARK: - Highlighted label

/// Row label with the filter's matched characters emphasised (NAV-2 "highlights matches").
struct HighlightedLabel: View {
    let text: String
    let matches: [Int]
    var font: Font
    var color: Color

    var body: some View {
        Text(attributed)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var attributed: AttributedString {
        var string = AttributedString(text)
        string.font = font
        string.foregroundColor = color
        guard !matches.isEmpty else { return string }
        let indices = Set(matches)
        for (offset, character) in text.enumerated() where indices.contains(offset) {
            _ = character
            guard let start = string.index(
                string.startIndex,
                offsetByCharacters: offset,
                limitedBy: string.endIndex
            ),
            let end = string.index(start, offsetByCharacters: 1, limitedBy: string.endIndex) else { continue }
            string[start..<end].foregroundColor = Theme.accentDark
            string[start..<end].inlinePresentationIntent = .stronglyEmphasized
        }
        return string
    }
}

private extension AttributedString {
    func index(_ base: AttributedString.Index, offsetByCharacters distance: Int, limitedBy limit: AttributedString.Index) -> AttributedString.Index? {
        characters.index(base, offsetBy: distance, limitedBy: limit)
    }
}

// MARK: - Sidebar

/// The connection → database → collection tree (design 1a / 2f left pane; NAV-1…NAV-5).
struct WorkspaceSidebarView: View {

    @ObservedObject var model: WorkspaceModel
    @ObservedObject var sidebar: WorkspaceSidebarModel

    @FocusState private var filterFocused: Bool
    @FocusState private var treeFocused: Bool
    /// Static rendering is used by the snapshot harness: `ImageRenderer` cannot rasterise an
    /// AppKit-backed text editor.
    var staticRendering = false

    var body: some View {
        VStack(spacing: 0) {
            trafficLightHeader
            filterRow
            tree
            footer
        }
        .frame(width: Theme.sidebarWidth)
        .background(Theme.sidebarBackground)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Theme.borderStrong).frame(width: Theme.hairline)
        }
        .onChange(of: model.filterFocusRequests) { filterFocused = true }
    }

    // MARK: Header

    /// 48 pt of clearance so the hidden-title-bar window's traffic lights sit in the sidebar.
    private var trafficLightHeader: some View {
        Color.clear
            .frame(height: Theme.sidebarHeaderHeight)
            .accessibilityHidden(true)
    }

    // MARK: Filter (NAV-2)

    private var filterRow: some View {
        SearchField(
            text: $sidebar.filterText,
            placeholder: "Filter databases…",
            command: .filterSidebar,
            sidebarStyle: true,
            staticRendering: staticRendering
        )
        .focused($filterFocused)
        .padding(.horizontal, Theme.spacing10)
        .padding(.bottom, Theme.spacing8)
        .onExitCommand { sidebar.clearFilter() }
    }

    // MARK: Tree

    @ViewBuilder
    private var tree: some View {
        if staticRendering {
            // `ImageRenderer` rasterises a `ScrollView` as empty, so the snapshot harness draws
            // the same rows in a plain stack. Only the container differs; every row is identical.
            VStack(alignment: .leading, spacing: 0) { treeRows }
                .padding(.horizontal, Theme.spacing6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
        } else {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) { treeRows }
                    .padding(.horizontal, Theme.spacing6)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .scrollContentBackground(.hidden)
            // NFR-2: the tree is walkable without a mouse — ↑/↓ move, →/← open and close,
            // ↩ activates the selected row exactly as a click on it would.
            .focusable()
            .focused($treeFocused)
            .onMoveCommand { direction in handleMove(direction) }
            .onKeyPress(.return) {
                guard treeFocused else { return .ignored }
                return activateSelection() ? .handled : .ignored
            }
            .accessibilityLabel("Connection tree")
            .accessibilityHint("Up and down arrows move between rows, right and left open and close them")
        }
    }

    // MARK: Keyboard (NFR-2)

    private func handleMove(_ direction: MoveCommandDirection) {
        switch direction {
        case .up: sidebar.move(.up, profiles: model.profiles)
        case .down: sidebar.move(.down, profiles: model.profiles)
        case .left: sidebar.move(.left, profiles: model.profiles)
        case .right: sidebar.move(.right, profiles: model.profiles)
        @unknown default: break
        }
    }

    /// ↩ on the selection. Returns `false` when there is nothing to open, so the key falls through.
    private func activateSelection() -> Bool {
        switch sidebar.selection {
        case .connection(let id):
            guard let profile = model.profile(id) else { return false }
            sidebar.toggle(connection: profile)
            return true
        case .database(let key):
            sidebar.toggle(database: key)
            model.openTab(kind: .overview, target: TabTarget(connectionID: key.connectionID, database: key.database))
            return true
        case .collection(let key, let name):
            model.openTab(
                kind: .documents,
                target: TabTarget(connectionID: key.connectionID, database: key.database, collection: name)
            )
            return true
        case nil:
            return false
        }
    }

    @ViewBuilder
    private var treeRows: some View {
        if model.profiles.isEmpty {
            noConnectionsRow
        } else {
            ForEach(model.profiles) { profile in
                connectionSection(profile)
                Spacer().frame(height: Theme.spacing8)
            }
        }
    }

    /// STATE-1: no saved connections at all.
    private var noConnectionsRow: some View {
        VStack(alignment: .leading, spacing: Theme.spacing6) {
            Text("No connections yet")
                .font(Theme.controlStrong)
                .foregroundColor(Theme.textSecondary)
            Text("Add a server to start exploring.")
                .font(Theme.caption)
                .foregroundColor(Theme.textTertiary)
        }
        .padding(.horizontal, Theme.spacing6)
        .padding(.vertical, Theme.spacing10)
    }

    // MARK: Connection level

    @ViewBuilder
    private func connectionSection(_ profile: ConnectionProfile) -> some View {
        let node = sidebar.node(profile.id)
        let expanded = sidebar.isExpanded(connection: profile.id)

        connectionRow(profile, node: node, expanded: expanded)

        if expanded {
            if node.phase.isLoading, node.databases.isEmpty {
                SkeletonRows(shape: .sidebarTree, rows: 3)
                    .frame(height: Theme.sidebarRowHeight * 3)
                    .padding(.leading, Theme.spacing20)
            } else if let failure = node.phase.failure {
                errorRow(message: failure.message, retryable: failure.retryable) {
                    sidebar.loadDatabases(profile: profile, force: true)
                }
            } else if node.databases.isEmpty, node.phase == .loaded {
                // STATE-1 "connected but zero databases": explanation plus the one way out.
                emptyRow(
                    "No databases on this server",
                    cta: "Create Database…",
                    disabledReason: profile.isReadOnly ? ConnectionContextMenu.readOnlyHelp : nil,
                    help: "Create a database and its first collection on \(profile.name)"
                ) {
                    model.sheet = .createDatabase(connectionID: profile.id)
                }
            } else {
                let databases = sidebar.visibleDatabases(for: profile.id)
                if databases.isEmpty {
                    emptyRow("No database matches “\(sidebar.filterText)”")
                }
                ForEach(databases) { database in
                    databaseSection(profile: profile, database: database)
                }
            }
        }
    }

    private func connectionRow(
        _ profile: ConnectionProfile,
        node: SidebarConnection,
        expanded: Bool
    ) -> some View {
        let state = model.state(of: profile.id)
        let selected = sidebar.selection == .connection(profile.id)

        return Button {
            sidebar.selection = .connection(profile.id)
            sidebar.toggle(connection: profile)
        } label: {
            HStack(spacing: Theme.spacing6) {
                Disclosure(expanded: expanded, tinted: selected)
                connectionIndicator(state: state, node: node)
                HighlightedLabel(
                    text: profile.name,
                    matches: [],
                    font: Theme.bodyStrong,
                    color: selected ? Theme.accentDark : Theme.textPrimary
                )
                if let badge = EnvBadge(rawEnvironment: profile.environment.rawValue) { badge }
                if profile.isReadOnly { ReadOnlyBadge() }
                if profile.isFavorite {
                    Image(systemName: "star.fill")
                        .font(Theme.badgeSmall)
                        .foregroundColor(Theme.warningDot)
                        .accessibilityLabel("Favorite")
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.spacing6)
            .frame(height: Theme.sidebarGroupRowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground(selected: selected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(profile.name) — \(MongoURIRewriter.redacted(profile.uriString))")
        .accessibilityLabel("\(profile.name), \(state.label)\(profile.isReadOnly ? ", read-only" : "")")
        .contextMenu { ConnectionContextMenu(model: model, sidebar: sidebar, profile: profile) }
    }

    @ViewBuilder
    private func connectionIndicator(state: SessionState, node: SidebarConnection) -> some View {
        if node.phase.isLoading || state.isBusy {
            ProgressView()
                .controlSize(.mini)
                .frame(width: Theme.statusDotSize, height: Theme.statusDotSize)
                .accessibilityLabel(state.isBusy ? state.label : "Loading databases")
        } else {
            StatusDot(dotState(for: state, node: node))
        }
    }

    private func dotState(for state: SessionState, node: SidebarConnection) -> StatusState {
        if node.phase.failure != nil { return .error }
        switch state {
        case .connected: return .connected
        case .connecting: return .connecting
        case .reconnecting: return .reconnecting
        case .error: return .error
        case .disconnected: return .idle
        }
    }

    // MARK: Database level

    @ViewBuilder
    private func databaseSection(profile: ConnectionProfile, database: SidebarDatabase) -> some View {
        let key = DatabaseKey(connectionID: profile.id, database: database.name)
        let expanded = sidebar.isEffectivelyExpanded(database: key)

        databaseRow(profile: profile, database: database, key: key, expanded: expanded)

        if expanded {
            if database.phase.isLoading, database.collections.isEmpty {
                SkeletonRows(shape: .sidebarTree, rows: 4)
                    .frame(height: Theme.sidebarRowHeight * 4)
                    .padding(.leading, collectionIndent)
            } else if let failure = database.phase.failure {
                errorRow(message: failure.message, retryable: failure.retryable) {
                    sidebar.loadCollections(key, force: true)
                }
            } else {
                let collections = sidebar.visibleCollections(for: key)
                if collections.isEmpty, database.phase == .loaded {
                    if sidebar.filterText.isEmpty {
                        // STATE-1 "empty database": the sidebar carries the same CTA as the
                        // overview screen (DBOV-6), so the tree is never a dead end.
                        emptyRow(
                            "No collections",
                            cta: "New Collection…",
                            disabledReason: profile.isReadOnly ? ConnectionContextMenu.readOnlyHelp : nil,
                            help: "Create a collection in \(database.name)"
                        ) {
                            model.sheet = .newCollection(key: key)
                        }
                    } else {
                        emptyRow("No match in \(database.name)")
                    }
                }
                ForEach(collections) { info in
                    collectionRow(profile: profile, key: key, info: info)
                }
            }
        }
    }

    private func databaseRow(
        profile: ConnectionProfile,
        database: SidebarDatabase,
        key: DatabaseKey,
        expanded: Bool
    ) -> some View {
        let selected = sidebar.selection == .database(key)

        return Button {
            sidebar.selection = .database(key)
            sidebar.toggle(database: key)
            model.openTab(kind: .overview, target: TabTarget(connectionID: profile.id, database: database.name))
        } label: {
            HStack(spacing: Theme.spacing6) {
                Disclosure(expanded: expanded, tinted: selected)
                Image(systemName: "cylinder.split.1x2")
                    .font(Theme.caption)
                    .foregroundColor(selected ? Theme.accent : Theme.textSecondarySoft)
                    .accessibilityHidden(true)
                HighlightedLabel(
                    text: database.name,
                    matches: sidebar.highlight(database.name),
                    font: expanded || selected ? Theme.bodyStrong : Theme.body,
                    color: selected ? Theme.accentDark : Theme.textPrimarySoft
                )
                Spacer(minLength: 0)
                if database.phase.isLoading, !database.collections.isEmpty {
                    ProgressView().controlSize(.mini)
                }
            }
            .padding(.leading, Theme.spacing20)
            .padding(.trailing, Theme.spacing6)
            .frame(height: Theme.sidebarRowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground(selected: selected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(databaseHelp(database))
        .accessibilityLabel("Database \(database.name)")
        .contextMenu {
            DatabaseContextMenu(model: model, sidebar: sidebar, profile: profile, key: key)
        }
    }

    private func databaseHelp(_ database: SidebarDatabase) -> String {
        var parts = [database.name]
        if database.sizeOnDisk > 0 { parts.append(ByteCount.text(database.sizeOnDisk) + " on disk") }
        if let stale = RelativeTime.text(since: database.refreshedAt) {
            parts.append("collections refreshed \(stale)")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Collection level

    private func collectionRow(profile: ConnectionProfile, key: DatabaseKey, info: CollectionInfo) -> some View {
        let selected = sidebar.selection == .collection(key, info.name)

        return Button {
            sidebar.selection = .collection(key, info.name)
            model.openTab(
                kind: .documents,
                target: TabTarget(connectionID: key.connectionID, database: key.database, collection: info.name),
                inNewTab: NSEvent.modifierFlags.contains(.command)
            )
        } label: {
            HStack(spacing: Theme.spacing6) {
                HighlightedLabel(
                    text: info.name,
                    matches: sidebar.highlight(info.name),
                    font: selected ? Theme.bodyStrong : Theme.body,
                    color: selected ? Theme.accentDark : Theme.textPrimarySoft
                )
                if info.isView { ViewBadge() }
                Spacer(minLength: Theme.spacing6)
                countLabel(info, selected: selected)
            }
            .padding(.leading, Theme.spacing6)
            .padding(.trailing, Theme.spacing8)
            .frame(height: Theme.sidebarRowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground(selected: selected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, collectionIndent)
        .help(collectionHelp(info))
        .accessibilityLabel(accessibilityLabel(for: info))
        .contextMenu {
            CollectionContextMenu(model: model, sidebar: sidebar, profile: profile, key: key, info: info)
        }
    }

    @ViewBuilder
    private func countLabel(_ info: CollectionInfo, selected: Bool) -> some View {
        if info.isView {
            EmptyView()
        } else if let stats = info.stats {
            Text(ShortCount.text(stats.documentCount))
                .font(Theme.monoSmall)
                .foregroundColor(selected ? Theme.accent : Theme.textTertiary)
                .accessibilityLabel("\(ShortCount.exact(stats.documentCount)) documents")
        } else if info.statsError != nil {
            Image(systemName: "exclamationmark.triangle")
                .font(Theme.monoTiny)
                .foregroundColor(Theme.warningText)
                .accessibilityLabel("Statistics unavailable")
        } else {
            RoundedRectangle(cornerRadius: Theme.radiusBadgeSmall, style: .continuous)
                .fill(Theme.borderMid)
                .frame(width: 26, height: 7)
                .accessibilityLabel("Loading count")
        }
    }

    private func collectionHelp(_ info: CollectionInfo) -> String {
        if info.isView { return "\(info.namespace) — MongoDB view" }
        guard let stats = info.stats else {
            return info.statsError.map { "\(info.namespace) — statistics unavailable: \($0)" }
                ?? "\(info.namespace) — loading statistics"
        }
        return "\(info.namespace) · \(ShortCount.exact(stats.documentCount)) documents · "
            + "\(stats.indexCount) indexes · \(ByteCount.text(stats.dataSize)) data"
    }

    private func accessibilityLabel(for info: CollectionInfo) -> String {
        if info.isView { return "View \(info.name)" }
        guard let stats = info.stats else { return "Collection \(info.name)" }
        return "Collection \(info.name), \(ShortCount.exact(stats.documentCount)) documents"
    }

    // MARK: Shared rows

    /// STATE-3 inline error row with a Retry affordance.
    private func errorRow(message: String, retryable: Bool, retry: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: Theme.spacing6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(Theme.badge)
                .foregroundColor(Theme.errorText)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(message)
                    .font(Theme.caption)
                    .foregroundColor(Theme.errorText)
                    .fixedSize(horizontal: false, vertical: true)
                if retryable {
                    Button("Retry", action: retry)
                        .buttonStyle(.kalakiQuiet(tone: Theme.errorText))
                        .help("Try connecting again")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.spacing8)
        .padding(.vertical, Theme.spacing6)
        .padding(.leading, Theme.spacing12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .fill(Theme.errorBackground)
        )
        .accessibilityElement(children: .contain)
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text)
            .font(Theme.caption)
            .foregroundColor(Theme.textTertiary)
            .padding(.leading, collectionIndent)
            .frame(height: Theme.sidebarRowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// STATE-1 empty row with a primary CTA. `disabledReason` non-nil disables the button and
    /// becomes its tooltip, so a read-only connection shows a truthful reason instead of a
    /// control that silently does nothing.
    private func emptyRow(
        _ text: String,
        cta: String,
        disabledReason: String?,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: Theme.spacing4) {
            Text(text)
                .font(Theme.caption)
                .foregroundColor(Theme.textTertiary)
            Button(cta, action: action)
                .buttonStyle(.kalakiQuiet)
                .disabled(disabledReason != nil)
                .help(disabledReason ?? help)
        }
        .padding(.leading, collectionIndent)
        .padding(.vertical, Theme.spacing6)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func rowBackground(selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
            .fill(selected ? Theme.accentTint : Color.clear)
    }

    /// 34 pt in the design — the database indent plus the disclosure/icon pair.
    private var collectionIndent: CGFloat { Theme.spacing20 + Theme.spacing14 }

    // MARK: Footer (NAV-3)

    private var footer: some View {
        Button {
            WorkspaceIntegration.requestNewConnection()
        } label: {
            HStack(spacing: Theme.spacing6) {
                Image(systemName: "plus")
                    .font(Theme.caption)
                    .accessibilityHidden(true)
                Text("New Connection")
                    .font(Theme.control)
                Spacer()
                if let hint = Shortcuts.display(for: .newConnection) { KeyHint(hint) }
            }
            .foregroundColor(Theme.textSecondary)
            .padding(.horizontal, Theme.spacing12)
            .padding(.vertical, Theme.spacing8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(WorkspaceIntegration.newConnection == nil
              ? "Opens the connection manager, where a new connection is added"
              : "Add a new connection")
        .accessibilityLabel("New connection")
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.borderStrong).frame(height: Theme.hairline)
        }
    }
}

// MARK: - Disclosure triangle

/// The 9 pt ▸/▾ used throughout the tree (design 1a).
private struct Disclosure: View {
    let expanded: Bool
    var tinted: Bool = false

    var body: some View {
        Image(systemName: expanded ? "chevron.down" : "chevron.right")
            .font(Theme.uiFixed(8, .semibold))
            .foregroundColor(tinted ? Theme.accent : Theme.textTertiary)
            .frame(width: 9)
            .accessibilityHidden(true)
    }
}
