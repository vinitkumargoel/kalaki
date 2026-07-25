import AppKit
import SwiftUI

/// The workspace window (design 1a): sidebar + toolbar + tab strip + content + status bar.
///
/// One `WorkspaceModel` per window (SHELL-4); sessions are shared through ``SessionHub``.
struct WorkspaceView: View {

    @StateObject private var model = WorkspaceModel()
    @ObservedObject private var hub = SessionHub.shared

    var body: some View {
        WorkspaceContentView(model: model, hub: hub)
    }
}

/// Split from ``WorkspaceView`` so snapshots and self-tests can inject a prepared model.
struct WorkspaceContentView: View {

    @ObservedObject var model: WorkspaceModel
    @ObservedObject var hub: SessionHub
    /// Snapshot mode: draw text fields as labels (`ImageRenderer` cannot rasterise editors).
    var staticRendering = false

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 0) {
            if !model.sidebarHidden {
                WorkspaceSidebarView(
                    model: model,
                    sidebar: model.sidebar,
                    staticRendering: staticRendering
                )
                .transition(.move(edge: .leading))
            }
            contentColumn
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.contentBackground)
        .sheet(item: $model.sheet) { sheet in sheetView(sheet) }
        .modifier(WorkspaceCommands(model: model))
        .onAppear { if !staticRendering { model.restoreLayout() } }
        .onDisappear { if !staticRendering { model.windowWillClose() } }
    }

    // MARK: Content column

    /// Tab strip *above* the toolbar (visual.html §3). The toolbar's breadcrumb names the active
    /// tab's database and collection, so drawing it above the strip put the caption above the
    /// picture. This is a deliberate departure from `design/Workspace Explorations.dc.html`,
    /// which has the two the other way round.
    private var contentColumn: some View {
        VStack(spacing: 0) {
            WorkspaceTabStrip(model: model, staticRendering: staticRendering)
            WorkspaceToolbar(model: model, tabActions: model.tabActions)
            // §9 puts the module band under the toolbar, not above it: the breadcrumb says which
            // collection, the band says which module of it — general to specific, downward.
            WorkspaceModuleBand(model: model)
            banners
            WorkspaceTabContentHost(model: model, hub: hub)
            WorkspaceStatusBar(model: model)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// STATE-6 reconnect strip and STATE-3 connection failure, directly under the toolbar.
    ///
    /// The failure strip shares the toolbar's fill, so without a rule of its own the two bands
    /// merge and the toolbar simply looks taller than its declared 48 pt whenever a connection
    /// is down. The hairline is what keeps the toolbar's height readable.
    @ViewBuilder
    private var banners: some View {
        if let reconnecting = model.reconnecting {
            ReconnectBanner(connectionName: reconnecting.name, attempt: reconnecting.attempt)
        } else if let failure = model.connectionError {
            ErrorBanner(
                text: failure.message,
                retry: failure.retryable
                    ? { model.profile(failure.id).map { model.connect($0) } }
                    : nil
            )
            .padding(.horizontal, Theme.gutter)
            .padding(.vertical, Theme.gapInline)
            .background(Theme.toolbarBackground)
            .overlay(alignment: .bottom) {
                Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
            }
        }
    }

    // MARK: Sheets

    @ViewBuilder
    private func sheetView(_ sheet: WorkspaceSheet) -> some View {
        switch sheet {
        case .createDatabase(let connectionID):
            if let profile = model.profile(connectionID) {
                CreateDatabaseSheet(
                    profileName: profile.name,
                    existingNames: model.sidebar.node(connectionID).databases.map(\.name),
                    create: { name, collection in
                        model.sheet = nil
                        model.createDatabase(profile: profile, name: name, firstCollection: collection)
                    },
                    cancel: { model.sheet = nil }
                )
            }

        case .newCollection(let key):
            CreateCollectionSheet(
                database: key.database,
                existingNames: existingCollectionNames(key),
                create: { name, options in
                    model.sheet = nil
                    model.newCollection(key: key, name: name, options: options)
                },
                cancel: { model.sheet = nil }
            )

        case .renameCollection(let key, let collection):
            RenameCollectionSheet(
                namespace: "\(key.database).\(collection)",
                currentName: collection,
                existingNames: existingCollectionNames(key),
                rename: { newName in
                    model.sheet = nil
                    model.renameCollection(key: key, from: collection, to: newName)
                },
                cancel: { model.sheet = nil }
            )

        case .cloneCollection(let key, let collection):
            CloneCollectionSheet(
                namespace: "\(key.database).\(collection)",
                sourceName: collection,
                existingNames: existingCollectionNames(key),
                documentCount: model.sidebar.collection(key, collection)?.stats?.documentCount,
                clone: { destination in
                    model.sheet = nil
                    model.cloneCollection(key: key, from: collection, to: destination)
                },
                cancel: { model.sheet = nil }
            )
        }
    }

    private func existingCollectionNames(_ key: DatabaseKey) -> [String] {
        model.sidebar.database(key)?.collections.map(\.name) ?? []
    }
}

// MARK: - Menu bar wiring (SHELL-5)

/// Attaches this window's handlers to the shared ``AppActions`` registry, so View / Go /
/// Collection menu items light up while a workspace window is key and go back to disabled — not
/// missing — when it is not.
private struct WorkspaceCommands: ViewModifier {

    @ObservedObject var model: WorkspaceModel

    /// This window's identity in the shared ``AppActions`` registry, so a second workspace
    /// window closing cannot take ⌘W away from the one still open.
    @State private var owner = AppActions.Owner()

    /// NFR-2: ⌘0 slides the sidebar; under Reduce Motion it simply appears.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .appAction(.newTab, enabled: model.canOpenNewTab) { model.newTab() }
            .appAction(.nextTab, enabled: model.tabs.count > 1) { model.nextTab() }
            .appAction(.previousTab, enabled: model.tabs.count > 1) { model.previousTab() }
            .appAction(.refresh) { model.refreshCurrent() }
            .appAction(.toggleSidebar) {
                withKalkiAnimation(.sidebarCollapse, reduceMotion: reduceMotion) {
                    model.sidebarHidden.toggle()
                }
                model.persistLayout()
            }
            .appAction(.filterSidebar, enabled: !model.sidebarHidden) {
                model.filterFocusRequests += 1
            }
            .appAction(.newCollection, enabled: canCreateCollection) {
                guard let key = databaseKey else { return }
                model.sheet = .newCollection(key: key)
            }
            .appAction(.insertDocument, enabled: canTabAction(.insert)) {
                model.tabActions.perform(.insert, tab: model.activeTabID)
            }
            .appAction(.exportData, enabled: canTabAction(.export)) {
                model.tabActions.perform(.export, tab: model.activeTabID)
            }
            .appAction(.importData, enabled: canTabAction(.importData)) {
                model.tabActions.perform(.importData, tab: model.activeTabID)
            }
            .onAppear { registerCloseTab() }
            .onDisappear { restoreCloseTab() }
    }

    /// ⌘W closes the focused tab, falling back to the window when no tab is open (PRD KEY).
    private func registerCloseTab() {
        AppActions.shared.register(.closeTab, owner: owner) {
            if let id = model.activeTabID {
                model.closeTab(id: id)
            } else {
                NSApp.keyWindow?.performClose(nil)
            }
        }
    }

    /// Hands ⌘W back to the shell's window-close default when this window goes away. Only this
    /// window's claim is lifted — the shell default underneath it stays.
    private func restoreCloseTab() {
        AppActions.shared.unregister(.closeTab, owner: owner)
    }

    private var databaseKey: DatabaseKey? {
        let target = model.activeTab?.target
            ?? model.sidebar.selection.map(WorkspaceModel.target(for:))
        guard let target, let database = target.database else { return nil }
        return DatabaseKey(connectionID: target.connectionID, database: database)
    }

    private var canCreateCollection: Bool {
        guard let key = databaseKey, let profile = model.profile(key.connectionID) else { return false }
        return !profile.isReadOnly && model.state(of: key.connectionID).isConnected
    }

    private func canTabAction(_ action: TabAction) -> Bool {
        if action == .insert || action == .importData, model.contextProfile?.isReadOnly == true {
            return false
        }
        return model.tabActions.canPerform(action, tab: model.activeTabID)
    }
}
