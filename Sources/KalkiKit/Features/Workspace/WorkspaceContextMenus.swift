import SwiftUI

// The sidebar's full context menus (NAV-4): every level of the tree has one, and every item
// either performs a real action or is disabled with a truthful tooltip saying why.
//
// The items are built as **data** (``SidebarMenuItem``) rather than inline SwiftUI, for the same
// three reasons CTX-8 is: the descriptor backs both the live `.contextMenu` and the snapshot that
// proves it, a self-test can assert that the menu carries every item its PRD list requires and
// that none of them is dead, and every disabled item is forced to carry the reason it is disabled
// (ORCHESTRATION §6 — "a control either works or is `.disabled(true)` with a truthful `.help()`").

// MARK: - Descriptor

/// One entry in a sidebar or tab-strip context menu (CTX-1…CTX-4).
struct SidebarMenuItem: Identifiable {

    enum Kind: Equatable {
        case action
        /// Red, and always behind a ``ConfirmCenter`` dialog in the model that performs it.
        case destructive
        case separator
        /// Opens a submenu; `submenu` holds its entries.
        case submenu
    }

    let id: String
    let title: String
    var kind: Kind = .action
    /// `nil` when the item can run; otherwise the tooltip explaining why it cannot.
    var disabledReason: String?
    /// Tooltip shown when the item is enabled.
    var enabledHelp: String = ""
    var submenu: [SidebarMenuItem] = []
    var run: () -> Void = {}

    var isEnabled: Bool { disabledReason == nil && kind != .separator }

    /// The tooltip the menu actually shows: the reason when disabled, the description otherwise.
    var help: String { disabledReason ?? enabledHelp }

    static func separator(_ id: String) -> SidebarMenuItem {
        SidebarMenuItem(id: id, title: "", kind: .separator)
    }
}

// MARK: - Renderer

/// Draws a `[SidebarMenuItem]` as a real menu body. One place, so every level looks and behaves
/// the same and no item can be rendered without its tooltip.
struct SidebarMenuItems: View {

    let items: [SidebarMenuItem]

    var body: some View {
        ForEach(items) { item in
            switch item.kind {
            case .separator:
                Divider()
            case .submenu:
                Menu(item.title) { SidebarMenuItems(items: item.submenu) }
                    .disabled(!item.isEnabled)
                    .help(item.help)
            case .destructive:
                Button(item.title, role: .destructive, action: item.run)
                    .disabled(!item.isEnabled)
                    .help(item.help)
            case .action:
                Button(item.title, action: item.run)
                    .disabled(!item.isEnabled)
                    .help(item.help)
            }
        }
    }
}

// MARK: - Builders

@MainActor
enum SidebarMenus {

    static let readOnlyHelp =
        "This connection is read-only. Inserts, edits, deletes and schema changes are disabled."

    /// Aggregation / Schema / Indexes / Validation / Explain, in CTX-3 order.
    static let toolOrder: [TabKind] = [.aggregation, .schema, .indexes, .validation, .explain]

    // MARK: CTX-1 · connection

    static func connection(
        model: WorkspaceModel,
        sidebar: WorkspaceSidebarModel,
        profile: ConnectionProfile
    ) -> [SidebarMenuItem] {
        let connected = model.state(of: profile.id).isConnected
        var items: [SidebarMenuItem] = [
            connected
                ? SidebarMenuItem(
                    id: "disconnect",
                    title: "Disconnect",
                    enabledHelp: "Close the session and its tabs",
                    run: { model.disconnect(profile) }
                )
                : SidebarMenuItem(
                    id: "connect",
                    title: "Connect",
                    enabledHelp: "Open a session to \(profile.name)",
                    run: { model.connect(profile) }
                )
        ]

        items.append(
            SidebarMenuItem(
                id: "monitoring",
                title: "New Tab: Monitoring",
                disabledReason: TabKind.monitoring.isOfferable
                    ? nil
                    : "The monitoring module is not installed in this build.",
                enabledHelp: "Watch server status, current operations and slow queries",
                run: {
                    model.openTab(
                        kind: .monitoring,
                        target: TabTarget(connectionID: profile.id),
                        inNewTab: true
                    )
                }
            )
        )

        items.append(.separator("sep-edit"))
        items.append(
            SidebarMenuItem(
                id: "edit",
                title: "Edit Connection…",
                enabledHelp: WorkspaceIntegration.editConnectionHelp,
                run: { WorkspaceIntegration.requestEditConnection(profile) }
            )
        )
        items.append(
            SidebarMenuItem(
                id: "duplicate",
                title: "Duplicate",
                enabledHelp: "Create a copy of this connection",
                run: { model.duplicate(profile) }
            )
        )
        items.append(
            SidebarMenuItem(
                id: "favorite",
                title: profile.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                enabledHelp: profile.isFavorite
                    ? "Stop showing this connection under ★ Favorites"
                    : "Show this connection under ★ Favorites",
                run: { model.toggleFavorite(profile) }
            )
        )
        items.append(
            SidebarMenuItem(
                id: "copy-uri",
                title: "Copy URI",
                enabledHelp: "Copies the connection string with the password removed",
                run: { model.copyRedactedURI(profile) }
            )
        )

        items.append(.separator("sep-create"))
        items.append(
            SidebarMenuItem(
                id: "create-database",
                title: "Create Database…",
                disabledReason: profile.isReadOnly ? readOnlyHelp : nil,
                enabledHelp: "Create a database and its first collection",
                run: { model.sheet = .createDatabase(connectionID: profile.id) }
            )
        )
        items.append(
            SidebarMenuItem(
                id: "refresh",
                title: "Refresh",
                enabledHelp: "Re-read the databases on this server",
                run: { sidebar.refresh(connection: profile) }
            )
        )

        items.append(.separator("sep-remove"))
        items.append(
            SidebarMenuItem(
                id: "remove",
                title: "Remove Connection…",
                kind: .destructive,
                enabledHelp: "Delete this connection and its Keychain secrets from this Mac",
                run: { model.removeConnection(profile) }
            )
        )
        return items
    }

    // MARK: CTX-2 · database

    static func database(
        model: WorkspaceModel,
        sidebar: WorkspaceSidebarModel,
        profile: ConnectionProfile,
        key: DatabaseKey
    ) -> [SidebarMenuItem] {
        let target = TabTarget(connectionID: key.connectionID, database: key.database)
        return [
            SidebarMenuItem(
                id: "open-overview",
                title: "Open Overview",
                enabledHelp: "Show collections, sizes and index totals for \(key.database)",
                run: { model.openTab(kind: .overview, target: target) }
            ),
            SidebarMenuItem(
                id: "open-overview-new-tab",
                title: "Open Overview in New Tab",
                enabledHelp: "Show the overview without replacing the current tab",
                run: { model.openTab(kind: .overview, target: target, inNewTab: true) }
            ),
            .separator("sep-new"),
            SidebarMenuItem(
                id: "new-collection",
                title: "New Collection…",
                disabledReason: profile.isReadOnly ? readOnlyHelp : nil,
                enabledHelp: "Create a collection in \(key.database)",
                run: { model.sheet = .newCollection(key: key) }
            ),
            SidebarMenuItem(
                id: "copy-name",
                title: "Copy Name",
                enabledHelp: "Copy “\(key.database)”",
                run: { model.copyToPasteboard(key.database, describedAs: "Database name") }
            ),
            SidebarMenuItem(
                id: "refresh",
                title: "Refresh Collections",
                enabledHelp: "Re-read the collections in \(key.database)",
                run: { sidebar.refresh(db: key) }
            ),
            .separator("sep-drop"),
            SidebarMenuItem(
                id: "drop-database",
                title: "Drop Database…",
                kind: .destructive,
                disabledReason: profile.isReadOnly ? readOnlyHelp : nil,
                enabledHelp: "Type the database name to confirm",
                run: { model.dropDatabase(key: key) }
            ),
        ]
    }

    // MARK: CTX-3 · collection / view

    static func collection(
        model: WorkspaceModel,
        profile: ConnectionProfile,
        key: DatabaseKey,
        info: CollectionInfo
    ) -> [SidebarMenuItem] {
        let target = TabTarget(
            connectionID: key.connectionID,
            database: key.database,
            collection: info.name
        )
        func mutationReason() -> String? { profile.isReadOnly ? readOnlyHelp : nil }

        var items: [SidebarMenuItem] = [
            SidebarMenuItem(
                id: "open",
                title: "Open",
                enabledHelp: "Browse the documents in \(info.namespace)",
                run: { model.openTab(kind: .documents, target: target) }
            ),
            SidebarMenuItem(
                id: "open-new-tab",
                title: "Open in New Tab",
                enabledHelp: "Browse \(info.namespace) without replacing the current tab",
                run: { model.openTab(kind: .documents, target: target, inNewTab: true) }
            ),
        ]

        // Tool tabs. A kind whose module is absent stays visible and disabled, so the menu never
        // silently drops an item CTX-3 requires.
        let kinds = toolOrder.filter { !info.isView || $0 == .aggregation }
        if !kinds.isEmpty {
            items.append(.separator("sep-tools"))
            for kind in kinds {
                let registered = TabContentRegistry.isRegistered(kind)
                items.append(
                    SidebarMenuItem(
                        id: "tool-\(kind.rawValue)",
                        title: info.isView && kind == .aggregation ? "Edit Pipeline" : kind.menuTitle,
                        disabledReason: registered
                            ? nil
                            : "The \(kind.rawValue) module is not installed in this build.",
                        enabledHelp: "Open \(info.namespace) in a \(kind.rawValue) tab",
                        run: { model.openTab(kind: kind, target: target) }
                    )
                )
            }
        }

        if !info.isView {
            items.append(.separator("sep-rename"))
            items.append(
                SidebarMenuItem(
                    id: "rename",
                    title: "Rename…",
                    disabledReason: mutationReason(),
                    enabledHelp: "Rename this collection",
                    run: { model.sheet = .renameCollection(key: key, collection: info.name) }
                )
            )
            items.append(
                SidebarMenuItem(
                    id: "clone",
                    title: "Clone Collection…",
                    disabledReason: mutationReason(),
                    enabledHelp: "Server-side copy into a new collection",
                    run: { model.sheet = .cloneCollection(key: key, collection: info.name) }
                )
            )
        }

        items.append(.separator("sep-copy"))
        items.append(
            SidebarMenuItem(
                id: "copy-name",
                title: "Copy Name",
                enabledHelp: "Copy “\(info.name)”",
                run: { model.copyToPasteboard(info.name, describedAs: "Collection name") }
            )
        )
        items.append(
            SidebarMenuItem(
                id: "copy-namespace",
                title: "Copy Namespace",
                enabledHelp: "Copy “\(info.namespace)”",
                run: { model.copyToPasteboard(info.namespace, describedAs: "Namespace") }
            )
        )

        items.append(.separator("sep-transfer"))
        items.append(
            SidebarMenuItem(
                id: "export",
                title: "Export…",
                disabledReason: WorkspaceIntegration.exportCollection == nil
                    ? "Export is available once the import/export module is installed."
                    : nil,
                enabledHelp: "Export this collection",
                run: { WorkspaceIntegration.exportCollection?(target) }
            )
        )
        items.append(
            SidebarMenuItem(
                id: "import",
                title: "Import…",
                disabledReason: importReason(readOnly: profile.isReadOnly),
                enabledHelp: "Import documents into this collection",
                run: { WorkspaceIntegration.importCollection?(target) }
            )
        )

        items.append(.separator("sep-destructive"))
        if info.isView {
            items.append(
                SidebarMenuItem(
                    id: "drop-view",
                    title: "Drop View…",
                    kind: .destructive,
                    disabledReason: mutationReason(),
                    enabledHelp: "Delete this view definition",
                    run: { model.dropCollection(key: key, collection: info.name, isView: true) }
                )
            )
        } else {
            items.append(
                SidebarMenuItem(
                    id: "delete-all",
                    title: "Delete All Documents…",
                    kind: .destructive,
                    disabledReason: mutationReason(),
                    enabledHelp: "Empty the collection, keeping its indexes",
                    run: { model.deleteAllDocuments(key: key, collection: info.name) }
                )
            )
            items.append(
                SidebarMenuItem(
                    id: "drop-collection",
                    title: "Drop Collection…",
                    kind: .destructive,
                    disabledReason: mutationReason(),
                    enabledHelp: "Delete the collection, its documents and its indexes",
                    run: { model.dropCollection(key: key, collection: info.name, isView: false) }
                )
            )
        }
        return items
    }

    private static func importReason(readOnly: Bool) -> String? {
        if readOnly { return readOnlyHelp }
        return WorkspaceIntegration.importCollection == nil
            ? "Import is available once the import/export module is installed."
            : nil
    }

    // MARK: CTX-4 · tab strip

    static func tab(model: WorkspaceModel, tab: WorkspaceTab) -> [SidebarMenuItem] {
        let others = model.tabs.count > 1
        let toTheRight = model.hasTabsToTheRight(of: tab.id)
        return [
            SidebarMenuItem(
                id: "close",
                title: "Close",
                enabledHelp: "Close this tab",
                run: { model.closeTab(id: tab.id) }
            ),
            SidebarMenuItem(
                id: "close-others",
                title: "Close Others",
                disabledReason: others ? nil : "This is the only open tab",
                enabledHelp: "Close every tab except this one",
                run: { model.closeOtherTabs(keeping: tab.id) }
            ),
            SidebarMenuItem(
                id: "close-right",
                title: "Close Tabs to the Right",
                disabledReason: toTheRight ? nil : "This is the last tab — nothing to its right",
                enabledHelp: "Close the tabs after this one",
                run: { model.closeTabsToTheRight(of: tab.id) }
            ),
            .separator("sep-duplicate"),
            SidebarMenuItem(
                id: "duplicate",
                title: "Duplicate Tab",
                enabledHelp: "Open a second tab on the same target",
                run: { model.duplicateTab(id: tab.id) }
            ),
        ]
    }
}

// MARK: - Menu views

/// Right-click menu on a sidebar connection row (CTX-1).
struct ConnectionContextMenu: View {

    @ObservedObject var model: WorkspaceModel
    @ObservedObject var sidebar: WorkspaceSidebarModel
    let profile: ConnectionProfile

    var body: some View {
        SidebarMenuItems(
            items: SidebarMenus.connection(model: model, sidebar: sidebar, profile: profile)
        )
    }

    static var readOnlyHelp: String { SidebarMenus.readOnlyHelp }
}

/// Right-click menu on a sidebar database row (CTX-2).
struct DatabaseContextMenu: View {

    @ObservedObject var model: WorkspaceModel
    @ObservedObject var sidebar: WorkspaceSidebarModel
    let profile: ConnectionProfile
    let key: DatabaseKey

    var body: some View {
        SidebarMenuItems(
            items: SidebarMenus.database(model: model, sidebar: sidebar, profile: profile, key: key)
        )
    }
}

/// Right-click menu on a sidebar collection or view row (CTX-3).
struct CollectionContextMenu: View {

    @ObservedObject var model: WorkspaceModel
    @ObservedObject var sidebar: WorkspaceSidebarModel
    let profile: ConnectionProfile
    let key: DatabaseKey
    let info: CollectionInfo

    var body: some View {
        SidebarMenuItems(
            items: SidebarMenus.collection(model: model, profile: profile, key: key, info: info)
        )
    }

    static var toolOrder: [TabKind] { SidebarMenus.toolOrder }
}

/// Right-click menu on a tab (CTX-4).
struct TabContextMenu: View {

    @ObservedObject var model: WorkspaceModel
    let tab: WorkspaceTab

    var body: some View {
        SidebarMenuItems(items: SidebarMenus.tab(model: model, tab: tab))
    }
}
