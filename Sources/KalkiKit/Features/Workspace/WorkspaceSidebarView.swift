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
            header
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

    // MARK: Header — traffic lights and the filter, in one 48 pt band (NAV-2)

    /// The filter lives *inside* the 48 pt header band rather than under it (visual.html §3).
    /// The old layout spent 48 pt on traffic-light clearance and then a further 34 on a filter
    /// row of its own, so the tree began 82 pt down a pane only 232 pt wide.
    ///
    /// The band is split top-to-bottom instead of centring the field the way the spec mock does,
    /// because this window hides its title bar: AppKit draws the close/minimise/zoom buttons in
    /// the top-left of this very pane, over roughly its first 21 pt. The field therefore takes
    /// the lower `sidebarRowHeight` of the band and the lane above it is left clear. A centred
    /// field would sit under the buttons.
    private var header: some View {
        SearchField(
            text: $sidebar.filterText,
            placeholder: "Filter databases…",
            command: .filterSidebar,
            sidebarStyle: true,
            staticRendering: staticRendering
        )
        .focused($filterFocused)
        .frame(height: Theme.sidebarRowHeight)
        .padding(.horizontal, Theme.gutterTight)
        .frame(height: Theme.sidebarHeaderHeight, alignment: .bottom)
        .onExitCommand { sidebar.clearFilter() }
    }

    // MARK: Tree

    @ViewBuilder
    private var tree: some View {
        if staticRendering {
            // `ImageRenderer` rasterises a `ScrollView` as empty, so the snapshot harness draws
            // the same rows in a plain stack. Only the container differs; every row is identical.
            VStack(alignment: .leading, spacing: 0) { treeRows }
                .padding(.horizontal, Self.pillInset)
                .padding(.vertical, Theme.gapInline)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
        } else {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) { treeRows }
                    .padding(.horizontal, Self.pillInset)
                    .padding(.vertical, Theme.gapInline)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .scrollContentBackground(.hidden)
            // NFR-2: the tree is walkable without a mouse — ↑/↓ move, →/← open and close,
            // ↩ activates the selected row exactly as a click on it would.
            .focusable()
            // …but the *pane* is not what gains focus, the row is. Without this AppKit draws its
            // system ring around the whole scroll view, which is both the wrong colour (§2 gives
            // focus to the accent) and the wrong answer to "where am I" — the selected row
            // already says that, and a box around 400 pt of sidebar says nothing.
            .focusEffectDisabled()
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
                Spacer().frame(height: Theme.gapInline)
            }
        }
    }

    /// STATE-1: no saved connections at all.
    private var noConnectionsRow: some View {
        VStack(alignment: .leading, spacing: Theme.gapLabel) {
            Text("No connections yet")
                .font(Theme.controlStrong)
                .foregroundColor(Theme.textSecondary)
            Text("Add a server to start exploring.")
                .font(Theme.caption)
                .foregroundColor(Theme.textTertiary)
        }
        .padding(.horizontal, Self.rowInset)
        .padding(.vertical, Theme.gutterTight)
        // Without this the row is the only thing in the tree, so the stack shrinks to fit it and
        // the enclosing frame centres it — the one empty state that did not start on the
        // sidebar's left edge.
        .frame(maxWidth: .infinity, alignment: .leading)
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
                    .padding(.leading, databaseIndent)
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
            HStack(spacing: Theme.gapLabel) {
                Disclosure(expanded: expanded, tinted: selected)
                connectionIndicator(state: state, node: node)
                    .frame(width: Theme.statusDotSize)
                HighlightedLabel(
                    text: profile.name,
                    matches: [],
                    font: Theme.bodyStrong,
                    color: selected ? Theme.accentDark : Theme.textPrimary
                )
                // The badges are a trailing column, not a suffix on the name. Pushed right by
                // this spacer they form a straight edge down the tree; left where they were,
                // they landed wherever each connection's name happened to end (visual.html §1,
                // "ragged badges"). A long name truncates instead — its full text is in the
                // tooltip and the accessibility label either way.
                Spacer(minLength: Theme.gapInline)
                HStack(spacing: Theme.gapLabel) {
                    if profile.isFavorite {
                        IconView(.star, size: Theme.iconChrome, label: "Favorite")
                            .foregroundColor(Theme.warningDot)
                    }
                    if profile.isReadOnly { ReadOnlyBadge() }
                    if let badge = EnvBadge(rawEnvironment: profile.environment.rawValue) { badge }
                }
                .layoutPriority(1)
            }
            .padding(.horizontal, Self.rowInset)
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
            HStack(spacing: Theme.gapLabel) {
                Disclosure(expanded: expanded, tinted: selected)
                IconView(.db, size: Theme.iconChrome)
                    .foregroundColor(selected ? Theme.accent : Theme.textSecondarySoft)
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
            .padding(.leading, databaseIndent)
            .padding(.trailing, Self.rowInset)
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
            HStack(spacing: Theme.gapLabel) {
                // visual.html §6: "the sidebar is where icons pay for themselves — database,
                // collection and view are three different things with names that look identical."
                // The database row above has carried its glyph all along; the rows underneath it,
                // which are the ones you actually pick between, had none.
                IconView(info.isView ? .view : .collection, size: Theme.iconChrome)
                    // §6 again: the selected row's glyph takes the accent, and that is the only
                    // time a non-state icon is coloured.
                    .foregroundColor(selected ? Theme.accent : Theme.textSecondarySoft)
                HighlightedLabel(
                    text: info.name,
                    matches: sidebar.highlight(info.name),
                    font: selected ? Theme.bodyStrong : Theme.body,
                    color: selected ? Theme.accentDark : Theme.textPrimarySoft
                )
                // The VIEW badge belongs in the same trailing column as the document counts and
                // the connection rows' env badges — it is what a view has *instead of* a count.
                // Left beside the name it trailed off wherever the name ended, which is the
                // ragged-badge defect one level down the tree.
                Spacer(minLength: Theme.gapInline)
                if info.isView { ViewBadge() }
                countLabel(info, selected: selected)
            }
            .padding(.leading, collectionIndent + Self.rowInset)
            .padding(.trailing, Self.rowInset)
            .frame(height: Theme.sidebarRowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(rowBackground(selected: selected))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
            IconView(.warning, size: Theme.iconChrome, label: "Statistics unavailable")
                .foregroundColor(Theme.warningText)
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
        HStack(alignment: .top, spacing: Theme.gapLabel) {
            IconView(.warning, size: Theme.iconChrome)
                .foregroundColor(Theme.errorText)
            VStack(alignment: .leading, spacing: Theme.stepMicro) {
                Text(message)
                    .font(Theme.caption)
                    .foregroundColor(Theme.errorText)
                    .fixedSize(horizontal: false, vertical: true)
                if retryable {
                    Button("Retry", action: retry)
                        .buttonStyle(.kalkiQuiet(tone: Theme.errorText))
                        .help("Try connecting again")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Self.rowInset)
        .padding(.vertical, Theme.gapInline)
        .padding(.leading, Self.indentStep)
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
            .padding(.leading, collectionIndent + Self.rowInset)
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
        VStack(alignment: .leading, spacing: Theme.gapLabel) {
            Text(text)
                .font(Theme.caption)
                .foregroundColor(Theme.textTertiary)
            Button(cta, action: action)
                .buttonStyle(.kalkiQuiet)
                .disabled(disabledReason != nil)
                .help(disabledReason ?? help)
        }
        .padding(.leading, collectionIndent + Self.rowInset)
        .padding(.vertical, Theme.gapInline)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func rowBackground(selected: Bool) -> some View {
        RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
            .fill(selected ? Theme.accentTint : Color.clear)
    }

    // MARK: The sidebar's left edge

    // Three constants, and every row in the tree is built from them. The sum that matters is
    // `pillInset + rowInset == Theme.gutterTight` — a top-level row's label lands exactly on the
    // sidebar's 12 pt edge, the same edge the filter field and the footer use, so the pane has
    // one left edge rather than the four it grew by hand.

    /// How far the selection pill is held off the pane's edges. Small on purpose: the pill is a
    /// highlight, not a card, and a wide inset makes a 232 pt pane feel narrower still.
    private static let pillInset = Theme.step1

    /// Inside the pill, between its edge and the row's first glyph.
    private static let rowInset = Theme.gapInline

    /// One level of tree depth. Wide enough that a child is unmistakably a child, and a whole
    /// step of the scale rather than a number chosen to make one screenshot look right.
    private static let indentStep = Theme.gutter

    /// Leading inset for a database row — one level in from its connection.
    private var databaseIndent: CGFloat { Self.rowInset + Self.indentStep }

    /// Two levels in. With the row inset this puts a collection's glyph at 40 pt and its label at
    /// 57 — the same two x's as the database row above it, whose disclosure chevron occupies the
    /// step the collection row does not need. That is visual.html §3's alignment: one glyph
    /// column and one label column down the whole tree, with only the carets sticking out to the
    /// left of it.
    ///
    /// The indent is padding *inside* the row, so the selection pill spans the full width the way
    /// every other row's does; indenting the pill itself would give the selected row a different
    /// right edge from the rows above and below it.
    private var collectionIndent: CGFloat { Self.indentStep * 2 }

    // MARK: Footer (NAV-3)

    private var footer: some View {
        Button {
            WorkspaceIntegration.requestNewConnection()
        } label: {
            // `Spacer` between the label and the hint, so ⌘N sits on the sidebar's trailing
            // edge under the tree's counts rather than trailing the words "New Connection".
            HStack(spacing: Theme.gapLabel) {
                IconView(.plus, size: Theme.iconChrome)
                Text("New Connection")
                    .font(Theme.control)
                Spacer(minLength: Theme.gapInline)
                if let hint = Shortcuts.display(for: .newConnection) { KeyHint(hint) }
            }
            .foregroundColor(Theme.textSecondary)
            .padding(.horizontal, Theme.gutterTight)
            .padding(.vertical, Theme.gapInline)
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
        // No outer `.frame`: the old 8 pt SF Symbol needed a 9 pt slot to sit in, but `IconView`
        // already frames itself to `size`, and a second narrower frame would centre a 12 pt glyph
        // in a 9 pt box — overflowing 1.5 pt each side into the row inset beside it.
        IconView(expanded ? .chevronDown : .chevronRight, size: Theme.iconRow)
            .foregroundColor(tinted ? Theme.accent : Theme.textTertiary)
    }
}
