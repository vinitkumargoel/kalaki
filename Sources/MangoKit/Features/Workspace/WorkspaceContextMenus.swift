import SwiftUI

// The sidebar's full context menus (NAV-4): every level of the tree has one, and every item
// either performs a real action or is `.disabled` with a truthful `.help()` saying why.

// MARK: - CTX-1 · connection

/// Right-click menu on a sidebar connection row (CTX-1). Every item performs a real action.
struct ConnectionContextMenu: View {

    @ObservedObject var model: WorkspaceModel
    @ObservedObject var sidebar: WorkspaceSidebarModel
    let profile: ConnectionProfile

    var body: some View {
        let connected = model.state(of: profile.id).isConnected

        if connected {
            Button("Disconnect") { model.disconnect(profile) }
        } else {
            Button("Connect") { model.connect(profile) }
        }

        if TabKind.monitoring.isOfferable {
            Button(TabKind.monitoring.menuTitle) {
                model.openTab(kind: .monitoring, target: TabTarget(connectionID: profile.id), inNewTab: true)
            }
        }

        Divider()

        Button("Edit Connection…") { WorkspaceIntegration.requestEditConnection(profile) }
            .help(WorkspaceIntegration.editConnectionHelp)
        Button("Duplicate") { model.duplicate(profile) }
        Button(profile.isFavorite ? "Remove from Favorites" : "Add to Favorites") {
            model.toggleFavorite(profile)
        }
        Button("Copy URI") { model.copyRedactedURI(profile) }
            .help("Copies the connection string with the password removed")

        Divider()

        Button("Create Database…") { model.sheet = .createDatabase(connectionID: profile.id) }
            .disabled(profile.isReadOnly)
            .help(profile.isReadOnly ? Self.readOnlyHelp : "Create a database and its first collection")
        Button("Refresh") { sidebar.refresh(connection: profile) }

        Divider()

        Button("Remove Connection…", role: .destructive) { model.removeConnection(profile) }
    }

    static let readOnlyHelp =
        "This connection is read-only. Inserts, edits, deletes and schema changes are disabled."
}

// MARK: - CTX-2 · database

/// Right-click menu on a sidebar database row (CTX-2).
struct DatabaseContextMenu: View {

    @ObservedObject var model: WorkspaceModel
    @ObservedObject var sidebar: WorkspaceSidebarModel
    let profile: ConnectionProfile
    let key: DatabaseKey

    var body: some View {
        Button("Open Overview") {
            model.openTab(
                kind: .overview,
                target: TabTarget(connectionID: key.connectionID, database: key.database)
            )
        }
        Button("Open Overview in New Tab") {
            model.openTab(
                kind: .overview,
                target: TabTarget(connectionID: key.connectionID, database: key.database),
                inNewTab: true
            )
        }

        Divider()

        Button("New Collection…") { model.sheet = .newCollection(key: key) }
            .disabled(profile.isReadOnly)
            .help(profile.isReadOnly ? ConnectionContextMenu.readOnlyHelp : "Create a collection in \(key.database)")

        Button("Copy Name") { model.copyToPasteboard(key.database, describedAs: "Database name") }
        Button("Refresh Collections") { sidebar.refresh(db: key) }

        Divider()

        Button("Drop Database…", role: .destructive) { model.dropDatabase(key: key) }
            .disabled(profile.isReadOnly)
            .help(profile.isReadOnly ? ConnectionContextMenu.readOnlyHelp : "Type the database name to confirm")
    }
}

// MARK: - CTX-3 · collection / view

/// Right-click menu on a sidebar collection or view row (CTX-3).
struct CollectionContextMenu: View {

    @ObservedObject var model: WorkspaceModel
    @ObservedObject var sidebar: WorkspaceSidebarModel
    let profile: ConnectionProfile
    let key: DatabaseKey
    let info: CollectionInfo

    private var target: TabTarget {
        TabTarget(connectionID: key.connectionID, database: key.database, collection: info.name)
    }

    var body: some View {
        Button("Open") { model.openTab(kind: .documents, target: target) }
        Button("Open in New Tab") { model.openTab(kind: .documents, target: target, inNewTab: true) }

        toolKinds

        if !info.isView {
            Divider()
            Button("Rename…") { model.sheet = .renameCollection(key: key, collection: info.name) }
                .disabled(profile.isReadOnly)
                .help(mutationHelp("Rename this collection"))
            Button("Clone Collection…") { model.sheet = .cloneCollection(key: key, collection: info.name) }
                .disabled(profile.isReadOnly)
                .help(mutationHelp("Server-side copy into a new collection"))
        }

        Divider()

        Button("Copy Name") { model.copyToPasteboard(info.name, describedAs: "Collection name") }
        Button("Copy Namespace") { model.copyToPasteboard(info.namespace, describedAs: "Namespace") }

        Divider()

        Button("Export…") {
            WorkspaceIntegration.exportCollection?(target)
        }
        .disabled(WorkspaceIntegration.exportCollection == nil)
        .help(WorkspaceIntegration.exportCollection == nil
              ? "Export is available once the import/export module is installed."
              : "Export this collection")

        Button("Import…") {
            WorkspaceIntegration.importCollection?(target)
        }
        .disabled(WorkspaceIntegration.importCollection == nil || profile.isReadOnly)
        .help(importHelp)

        Divider()

        if info.isView {
            Button("Drop View…", role: .destructive) {
                model.dropCollection(key: key, collection: info.name, isView: true)
            }
            .disabled(profile.isReadOnly)
            .help(mutationHelp("Delete this view definition"))
        } else {
            Button("Delete All Documents…", role: .destructive) {
                model.deleteAllDocuments(key: key, collection: info.name)
            }
            .disabled(profile.isReadOnly)
            .help(mutationHelp("Empty the collection, keeping its indexes"))

            Button("Drop Collection…", role: .destructive) {
                model.dropCollection(key: key, collection: info.name, isView: false)
            }
            .disabled(profile.isReadOnly)
            .help(mutationHelp("Delete the collection, its documents and its indexes"))
        }
    }

    /// Aggregation / Schema / Indexes / Validation / Explain — only the kinds a module has
    /// actually registered, so an unclaimed tab kind never appears (SHELL-2).
    @ViewBuilder
    private var toolKinds: some View {
        let kinds = CollectionContextMenu.toolOrder.filter { kind in
            TabContentRegistry.isRegistered(kind) && (!info.isView || kind == .aggregation)
        }
        if !kinds.isEmpty {
            Divider()
            ForEach(kinds) { kind in
                Button(info.isView && kind == .aggregation ? "Edit Pipeline" : kind.menuTitle) {
                    model.openTab(kind: kind, target: target)
                }
            }
        }
    }

    static let toolOrder: [TabKind] = [.aggregation, .schema, .indexes, .validation, .explain]

    private func mutationHelp(_ text: String) -> String {
        profile.isReadOnly ? ConnectionContextMenu.readOnlyHelp : text
    }

    private var importHelp: String {
        if profile.isReadOnly { return ConnectionContextMenu.readOnlyHelp }
        return WorkspaceIntegration.importCollection == nil
            ? "Import is available once the import/export module is installed."
            : "Import documents into this collection"
    }
}

// MARK: - CTX-4 · tab strip

/// Right-click menu on a tab (CTX-4).
struct TabContextMenu: View {

    @ObservedObject var model: WorkspaceModel
    let tab: WorkspaceTab

    var body: some View {
        Button("Close") { model.closeTab(id: tab.id) }
        Button("Close Others") { model.closeOtherTabs(keeping: tab.id) }
            .disabled(model.tabs.count < 2)
        Button("Close Tabs to the Right") { model.closeTabsToTheRight(of: tab.id) }
            .disabled(!model.hasTabsToTheRight(of: tab.id))
        Divider()
        Button("Duplicate Tab") { model.duplicateTab(id: tab.id) }
    }
}
