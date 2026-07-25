import SwiftUI

// MARK: - Toolbar (SHELL-1)

/// 48 pt toolbar: `db › collection` breadcrumb plus the tab-dispatched actions (design 1a).
struct WorkspaceToolbar: View {

    @ObservedObject var model: WorkspaceModel
    @ObservedObject var tabActions: TabActionHub

    var body: some View {
        HStack(spacing: Theme.gapInline) {
            breadcrumb
            // §9 puts the environment badge immediately after the breadcrumb, and §26 is why:
            // every destructive confirmation asks whether you know which server you are on, and
            // the honest place to answer that is beside the name of the thing you are about to
            // act on — not only in the sidebar, which the tab you are working in may have scrolled
            // far away from.
            if let profile = model.contextProfile,
               let badge = EnvBadge(rawEnvironment: profile.environment.rawValue) {
                badge
            }
            Spacer(minLength: Theme.gapInline)
            actions
        }
        // `gutter`, not a value of its own: the breadcrumb starts on the same x as the table's
        // row gutter, the table footer and the status bar, so the content pane reads as one
        // straight left edge instead of four (visual.html §3).
        .padding(.horizontal, Theme.gutter)
        .frame(height: Theme.toolbarHeight)
        .frame(maxWidth: .infinity)
        .background(Theme.toolbarBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
        }
    }

    @ViewBuilder
    private var breadcrumb: some View {
        let crumbs = model.breadcrumb
        if crumbs.isEmpty {
            Text(model.contextProfile?.name ?? "No connection selected")
                .font(Theme.body)
                .foregroundColor(Theme.textSecondary)
                .accessibilityLabel("Current location: \(model.contextProfile?.name ?? "none")")
        } else {
            HStack(spacing: Theme.gapInline) {
                ForEach(Array(crumbs.enumerated()), id: \.offset) { index, crumb in
                    if index > 0 {
                        Text("›")
                            .font(Theme.body)
                            .foregroundColor(Theme.statusIdle)
                            .accessibilityHidden(true)
                    }
                    Text(crumb)
                        .font(index == crumbs.count - 1 ? Theme.bodyStrong : Theme.body)
                        .foregroundColor(index == crumbs.count - 1 ? Theme.textPrimary : Theme.textSecondary)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Current location: \(crumbs.joined(separator: ", "))")
        }
    }

    private var actions: some View {
        HStack(spacing: Theme.gapInline) {
            SecondaryButton(
                "Insert",
                command: .insertDocument,
                help: helpText(for: .insert, enabled: canPerform(.insert))
            ) {
                tabActions.perform(.insert, tab: model.activeTabID)
            }
            .disabled(!canPerform(.insert))

            // §9's toolbar reads Insert · Import… · Export… — import sat only in the menu bar,
            // which is the one place a user looking at a half-empty collection will not look.
            SecondaryButton(
                "Import…",
                help: helpText(for: .importData, enabled: canPerform(.importData))
            ) {
                tabActions.perform(.importData, tab: model.activeTabID)
            }
            .disabled(!canPerform(.importData))

            SecondaryButton("Export…", help: helpText(for: .export, enabled: canPerform(.export))) {
                tabActions.perform(.export, tab: model.activeTabID)
            }
            .disabled(!canPerform(.export))

            IconButton(.refresh, help: refreshHelp) {
                model.refreshCurrent()
            }
        }
    }

    private func canPerform(_ action: TabAction) -> Bool {
        guard let profile = model.contextProfile else { return false }
        if action == .insert && profile.isReadOnly { return false }
        return tabActions.canPerform(action, tab: model.activeTabID)
    }

    private func helpText(for action: TabAction, enabled: Bool) -> String {
        if enabled { return action.title }
        if action == .insert, model.contextProfile?.isReadOnly == true {
            return ConnectionContextMenu.readOnlyHelp
        }
        return action.unavailableHelp
    }

    private var refreshHelp: String {
        let hint = Shortcuts.display(for: .refresh).map { " (\($0))" } ?? ""
        return "Refresh the current view and its sidebar counts" + hint
    }
}

// MARK: - Tab strip (SHELL-2, CTX-4)

/// visual.html §9's module band: the seven things you can do to the collection this tab is on,
/// with the active one in the accent under an accent rule.
///
/// This is the product's primary navigation, and the reason the tab strip above it stays one tab
/// per *collection*: a tab is "where I am", the band is "what I'm doing there". Clicking a module
/// therefore changes this tab rather than opening another — see
/// ``WorkspaceModel/switchActiveTab(to:)``.
///
/// The band shows glyph + word, following §6's specimen of it (line 1474) rather than §9's own
/// simplified shell mock, which omits the glyphs the icon section exists to justify. §6 also
/// draws a live dot after "Live"; that needs a running-tail signal the shell has no seam for
/// today, so the band does not claim one.
struct WorkspaceModuleBand: View {

    @ObservedObject var model: WorkspaceModel

    /// The modules a tab of this scope can hold, or `nil` when the active tab is not on a
    /// collection at all — a database overview or the server monitor has no module band, because
    /// there is nothing to switch between.
    private var modules: [TabKind]? {
        guard let tab = model.activeTab, tab.kind.scope == .collection else { return nil }
        let offerable = TabKind.collectionModules.filter { $0.isOfferable || $0 == tab.kind }
        return offerable.count > 1 ? offerable : nil
    }

    var body: some View {
        if let modules, let active = model.activeTab?.kind {
            HStack(spacing: Theme.step4) {
                ForEach(modules) { kind in
                    moduleButton(kind, isActive: kind == active)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.gutter)
            .frame(height: Theme.moduleBandHeight)
            .frame(maxWidth: .infinity)
            .background(Theme.contentBackground)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Modules")
        }
    }

    private func moduleButton(_ kind: TabKind, isActive: Bool) -> some View {
        Button {
            model.switchActiveTab(to: kind)
        } label: {
            HStack(spacing: Theme.gapTight) {
                IconView(kind.icon, size: Theme.iconChrome)
                Text(kind.bandTitle)
                    .font(isActive ? Theme.bodyStrong : Theme.body)
            }
            .foregroundColor(isActive ? Theme.accent : Theme.textSecondary)
            .frame(height: Theme.moduleBandHeight, alignment: .center)
            // The rule sits on the band's own bottom border rather than above it, so the active
            // module's underline and the band's edge are one line, not two.
            .overlay(alignment: .bottom) {
                Rectangle()
                    .fill(isActive ? Theme.accent : Color.clear)
                    .frame(height: Theme.moduleBandRule)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isActive ? kind.displayName : "Switch this tab to \(kind.displayName)")
        .accessibilityLabel(kind.displayName)
        .accessibilityAddTraits(isActive ? [.isButton, .isSelected] : .isButton)
    }
}

/// 34 pt document-style tab strip (design 1a).
///
/// Drawn *above* the toolbar (visual.html §3). The toolbar's breadcrumb describes the active
/// tab, so the tab has to come first for the two to read as one statement; the previous order
/// put the description above the thing it described.
struct WorkspaceTabStrip: View {

    @ObservedObject var model: WorkspaceModel
    /// Snapshot mode: `ImageRenderer` rasterises a `ScrollView` as empty, so the harness lays the
    /// same tabs out in a plain row.
    var staticRendering = false


    /// 26 pt — the strip's 34 less one `gapInline`, so the tab sits on the strip's bottom edge
    /// with a consistent shoulder above it rather than an arbitrary 5 pt inset.
    private static let tabHeight = Theme.tabStripHeight - Theme.gapInline

    var body: some View {
        Group {
            if staticRendering {
                strip
            } else {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        strip
                    }
                    .onChange(of: model.activeTabID) {
                        guard let id = model.activeTabID else { return }
                        // §5: scroll position never animates, and ⌃⇥ through a long tab strip is
                        // why — the strip would still be gliding to the last tab while the user
                        // is two tabs further on.
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
        .frame(height: Theme.tabStripHeight)
        .frame(maxWidth: .infinity)
        .background(Theme.tabStripBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Open tabs")
    }

    private var strip: some View {
        HStack(alignment: .bottom, spacing: Theme.stepMicro) {
            ForEach(model.tabs) { tab in
                tabView(tab)
                    .id(tab.id)
            }
            newTabButton
            Spacer(minLength: 0)
        }
        // Dense chrome takes `gutterTight`, not the window `gutter`: the strip is a narrow band
        // of controls, and 16 pt here would push the first tab off the sidebar's rhythm.
        .padding(.horizontal, Theme.gutterTight)
        .frame(height: Theme.tabStripHeight, alignment: .bottom)
    }

    @ViewBuilder
    private func tabView(_ tab: WorkspaceTab) -> some View {
        // Drag-reorder is interactive-only; `ImageRenderer` draws a drag source as a
        // "not allowed" badge, so the snapshot harness renders the tab without it.
        if staticRendering {
            tabBody(tab)
        } else {
            tabBody(tab)
                .draggable(tab.id.uuidString)
                .dropDestination(for: String.self) { items, _ in
                    guard let raw = items.first, let dragged = UUID(uuidString: raw) else { return false }
                    model.moveTab(id: dragged, before: tab.id)
                    return true
                }
        }
    }

    private func tabBody(_ tab: WorkspaceTab) -> some View {
        let active = tab.id == model.activeTabID

        return HStack(spacing: Theme.gapInline) {
            Text(tab.title)
                .font(active ? Theme.controlStrong : Theme.control)
                .foregroundColor(active ? Theme.textPrimary : Theme.textSecondary)
                .lineLimit(1)
            if tab.isView { ViewBadge() }
            Button {
                model.closeTab(id: tab.id)
            } label: {
                IconView(.close, size: Theme.iconChrome)
                    .foregroundColor(active ? Theme.shortcutHint : Theme.textQuaternary)
            }
            .buttonStyle(.plain)
            .help("Close \(tab.title)\(Shortcuts.display(for: .closeTab).map { " (\($0))" } ?? "")")
            .accessibilityLabel("Close tab \(tab.title)")
        }
        .padding(.horizontal, Theme.gutterTight)
        .frame(height: Self.tabHeight)
        .background(tabBackground(active: active))
        .contentShape(Rectangle())
        .onTapGesture { model.focus(tabID: tab.id) }
        .help(tab.subtitle)
        .accessibilityLabel("\(tab.subtitle)\(active ? ", selected" : "")")
        .accessibilityAddTraits(active ? [.isSelected, .isButton] : .isButton)
        .contextMenu { TabContextMenu(model: model, tab: tab) }
    }

    @ViewBuilder
    private func tabBackground(active: Bool) -> some View {
        if active {
            UnevenRoundedRectangle(
                topLeadingRadius: Theme.radiusCard,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: Theme.radiusCard,
                style: .continuous
            )
            .fill(Theme.contentBackground)
            .overlay(
                UnevenRoundedRectangle(
                    topLeadingRadius: Theme.radiusCard,
                    bottomLeadingRadius: 0,
                    bottomTrailingRadius: 0,
                    topTrailingRadius: Theme.radiusCard,
                    style: .continuous
                )
                .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
            )
        } else {
            Color.clear
        }
    }

    private var newTabButton: some View {
        Button {
            model.newTab()
        } label: {
            IconView(.plus, size: Theme.iconChrome)
                .foregroundColor(Theme.textTertiary)
                .padding(.horizontal, Theme.gutterTight)
                .frame(height: Self.tabHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.canOpenNewTab)
        .help(model.canOpenNewTab
              ? "Duplicate the current tab\(Shortcuts.display(for: .newTab).map { " (\($0))" } ?? "")"
              : "Select a collection in the sidebar first")
        .accessibilityLabel("New tab")
    }
}

// MARK: - Status bar (SHELL-3)

/// 26 pt status bar: connection identity on the left, tab context on the right (design 1a).
///
/// Both halves are live state — session, environment, read-only flag, then the active tab's own
/// numbers (`orders · 1.2M docs · 6 indexes · 812 MB`). Nothing here repeats the window title,
/// which is what visual.html §3 asks a status bar to stop doing.
struct WorkspaceStatusBar: View {

    @ObservedObject var model: WorkspaceModel

    var body: some View {
        HStack(spacing: Theme.gapInline) {
            StatusDot(model.statusConnectionState, size: Theme.statusDotSizeSmall)
            Text(model.statusConnectionText)
                .font(Theme.footnote)
                .foregroundColor(Theme.textSecondary)
            if let profile = model.contextProfile {
                if let badge = EnvBadge(rawEnvironment: profile.environment.rawValue) { badge }
                if profile.isReadOnly { ReadOnlyBadge() }
            }

            Spacer(minLength: Theme.gapInline)

            if model.isBusy {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityLabel("Working")
            }
            // STATE-8: work that outstays 10 s gets a way out, named so it is obvious what stops.
            if let overdue = model.longRunningActivity {
                Button("Cancel") { model.cancelLongRunningActivity() }
                    .buttonStyle(.kalkiQuiet)
                    .help("Stop “\(overdue)”, which has been running for more than 10 seconds")
                    .accessibilityLabel("Cancel \(overdue)")
            }
            if let progress = model.progressText {
                Text(progress)
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
            } else if let context = model.statusContextText {
                Text(context)
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
        }
        // Same `gutter` as the toolbar above it, so the status dot sits directly under the
        // breadcrumb's first character.
        .padding(.horizontal, Theme.gutter)
        .frame(height: Theme.statusBarHeight)
        .frame(maxWidth: .infinity)
        .background(Theme.toolbarBackground)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Tab content host

/// Renders the active tab's content, keeping background tabs alive so their state survives
/// (SHELL-2 "tabs preserve their state while open").
struct WorkspaceTabContentHost: View {

    @ObservedObject var model: WorkspaceModel
    @ObservedObject var hub: SessionHub

    var body: some View {
        ZStack {
            Theme.contentBackground
            if model.tabs.isEmpty {
                noTabsState
            } else {
                ForEach(model.tabs) { tab in
                    if model.materialisedTabs.contains(tab.id) {
                        content(for: tab)
                            .opacity(tab.id == model.activeTabID ? 1 : 0)
                            .allowsHitTesting(tab.id == model.activeTabID)
                            .accessibilityHidden(tab.id != model.activeTabID)
                            // A background tab stays materialised so its query, page and scroll
                            // survive (SHELL-2) — but it must not answer ⌘↩, ⌘E, ⌘1–3 or ⌫ for
                            // the tab the user is looking at.
                            .environment(\.appActionScopeActive, tab.id == model.activeTabID)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private func content(for tab: WorkspaceTab) -> some View {
        if let profile = model.profile(tab.target.connectionID),
           let session = hub.session(id: tab.target.connectionID) {
            let context = TabContext(
                tabID: tab.id,
                kind: tab.kind,
                target: tab.target,
                session: session,
                profile: profile,
                actions: model.tabActions,
                coordinator: model
            )
            if let view = TabContentRegistry.makeView(for: context) {
                view
            } else {
                TabModuleUnavailableView(kind: tab.kind, namespace: tab.target.namespace)
            }
        } else {
            TabDisconnectedView(model: model, tab: tab)
        }
    }

    /// STATE-1: the window has no tabs open.
    private var noTabsState: some View {
        EmptyStateView(
            // The old `square.on.square` was a stack-of-windows metaphor. §6's nearest mapping
            // for it is `.copy`, which would put a duplicate-document glyph above "No tab open";
            // what is missing here is a document, so the medallion says so.
            icon: .doc,
            title: "No tab open",
            message: "Pick a collection in the sidebar to open it, or expand a connection to browse its databases.",
            cta: model.canOpenNewTab
                ? .init("Open Tab", command: .newTab) { model.newTab() }
                : nil
        )
    }
}

/// Honest runtime state for a tab kind whose content module is not part of this build.
///
/// Not a placeholder screen: it names the missing module, offers a working way out, and cannot
/// be reached for any kind a module has registered.
struct TabModuleUnavailableView: View {
    let kind: TabKind
    let namespace: String

    @ObservedObject private var actions = AppActions.shared

    var body: some View {
        EmptyStateView(
            icon: kind.icon,
            title: "\(kind.owningModule) is not installed",
            message: "This build of Kalki does not include the \(kind.owningModule.lowercased()) module. "
                + "The workspace shell, sidebar and tab routing are.",
            cta: .init("Open Component Gallery", command: .componentGallery) {
                actions.perform(.componentGallery)
            },
            footnote: namespace.isEmpty ? nil : namespace
        )
        .background(Theme.contentBackground)
    }
}

/// STATE-3 for a tab whose connection has gone away.
struct TabDisconnectedView: View {
    @ObservedObject var model: WorkspaceModel
    let tab: WorkspaceTab

    var body: some View {
        EmptyStateView(
            icon: .connection,
            title: "Not connected",
            message: "This tab's connection is closed. Reconnect to load \(tab.target.namespace) again.",
            cta: model.profile(tab.target.connectionID).map { profile in
                .init("Connect") { model.connect(profile) }
            },
            secondary: .init("Close Tab") { model.closeTab(id: tab.id) }
        )
        .background(Theme.contentBackground)
    }
}
