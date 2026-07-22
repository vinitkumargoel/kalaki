import SwiftUI

/// Snapshot coverage for every state the workspace shell owns (design 1a frame, 2f sidebar).
///
///     swift run Kalaki --snapshot .artifacts/snapshots
///
/// Registration: the integrator adds `+ WorkspaceSnapshots.cases` to `Registry.snapshots`.
///
/// The tree data here is harness fixture data, installed through
/// ``WorkspaceSidebarModel/installFixtureTree(_:)``. `ImageRenderer` is synchronous, so a
/// snapshot cannot await a server; the *app* never uses these seams, and the live behaviour is
/// covered by `--selftest workspace` instead.
enum WorkspaceSnapshots {

    static var cases: [SnapshotCase] {
        frameCases + sidebarStateCases + chromeCases + sheetCases + dialogCases
    }

    // MARK: - Fixtures

    private static let stagingID = UUID(uuidString: "1A000000-0000-0000-0000-0000000000AA") ?? UUID()
    private static let prodID = UUID(uuidString: "1A000000-0000-0000-0000-0000000000BB") ?? UUID()
    private static let devID = UUID(uuidString: "1A000000-0000-0000-0000-0000000000CC") ?? UUID()

    private static func profiles() -> [ConnectionProfile] {
        var staging = ConnectionProfile(
            id: stagingID,
            name: "acme-staging",
            environment: .staging,
            uriString: "mongodb://acme-staging.internal:27017"
        )
        staging.advanced.defaultDatabase = "shop"

        var production = ConnectionProfile(
            id: prodID,
            name: "acme-prod",
            environment: .prod,
            uriString: "mongodb://acme-prod.internal:27017"
        )
        production.isReadOnly = true

        let development = ConnectionProfile(
            id: devID,
            name: "local-dev",
            environment: .dev,
            uriString: "mongodb://127.0.0.1:27017"
        )
        return [staging, production, development]
    }

    private static func stats(_ documents: Int64, indexes: Int, data: Int64) -> CollectionStats {
        CollectionStats(
            documentCount: documents,
            averageObjectSize: documents == 0 ? 0 : data / max(documents, 1),
            dataSize: data,
            storageSize: data,
            indexCount: indexes,
            totalIndexSize: data / 6
        )
    }

    private static func shopDatabase(phase: SidebarPhase = .loaded) -> SidebarDatabase {
        var database = SidebarDatabase(name: "shop", sizeOnDisk: 1_331_691_520, isEmptyDatabase: false)
        database.phase = phase
        database.refreshedAt = Date(timeIntervalSinceNow: -240)
        database.collections = [
            CollectionInfo(name: "carts", database: "shop", kind: .collection,
                           stats: stats(12_400, indexes: 3, data: 24_117_248)),
            CollectionInfo(name: "customers", database: "shop", kind: .collection,
                           stats: stats(88_200, indexes: 4, data: 132_120_576)),
            CollectionInfo(name: "inventory", database: "shop", kind: .collection,
                           stats: stats(4_100, indexes: 2, data: 8_388_608)),
            CollectionInfo(name: "orders", database: "shop", kind: .collection,
                           stats: stats(1_248_003, indexes: 6, data: 851_443_712)),
            CollectionInfo(name: "products", database: "shop", kind: .collection,
                           stats: stats(9_300, indexes: 3, data: 18_874_368)),
            CollectionInfo(name: "reviews", database: "shop", kind: .collection,
                           stats: stats(210_000, indexes: 3, data: 209_715_200)),
            CollectionInfo(name: "daily_revenue", database: "shop", kind: .view),
        ]
        return database
    }

    private static func stagingNode(
        phase: SidebarPhase = .loaded,
        shopPhase: SidebarPhase = .loaded
    ) -> SidebarConnection {
        var node = SidebarConnection(profileID: stagingID)
        node.phase = phase
        node.refreshedAt = Date(timeIntervalSinceNow: -240)
        node.databases = [
            shopDatabase(phase: shopPhase),
            SidebarDatabase(name: "analytics", sizeOnDisk: 12_439_552, isEmptyDatabase: false),
            SidebarDatabase(name: "logs", sizeOnDisk: 2_551_808, isEmptyDatabase: false),
        ]
        return node
    }

    /// Builds a workspace wired to fixture data. `layoutStore: nil` keeps snapshots off disk.
    @MainActor
    private static func makeModel(
        profileSeeds: [ConnectionProfile]? = nil,
        nodes: [UUID: SidebarConnection],
        expandedConnections: Set<UUID> = [stagingID],
        expandedDatabases: Set<DatabaseKey> = [DatabaseKey(connectionID: stagingID, database: "shop")],
        selection: SidebarSelection? = .collection(
            DatabaseKey(connectionID: stagingID, database: "shop"),
            "orders"
        ),
        states: [UUID: SessionState] = [stagingID: .connected],
        filter: String = "",
        tabs: [(TabKind, String?, String?)] = [(.documents, "shop", "orders")],
        progressText: String? = nil
    ) -> WorkspaceModel {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-t13-snapshots", isDirectory: true)
        let store = ProfilesStore(
            directory: directory,
            fileName: "connections-snapshot.json",
            purgesKeychainOnRemove: false
        )
        for profile in store.profiles { store.remove(id: profile.id) }
        for profile in profileSeeds ?? profiles() { store.upsert(profile) }

        let model = WorkspaceModel(
            hub: SessionHub(),
            profiles: store,
            toasts: ToastCenter(),
            confirms: ConfirmCenter(),
            layoutStore: nil
        )
        model.sidebar.installFixtureTree(nodes)
        model.sidebar.expandedConnections = expandedConnections
        model.sidebar.expandedDatabases = expandedDatabases
        model.sidebar.selection = selection
        model.sidebar.filterText = filter
        model.installFixtureChrome(
            states: states,
            serverInfos: [
                stagingID: ServerInfo(version: "8.0.4", topology: .standalone, uptimeSeconds: 86_400),
            ],
            progressText: progressText
        )
        for (kind, database, collection) in tabs {
            model.openTab(
                kind: kind,
                target: TabTarget(connectionID: stagingID, database: database, collection: collection),
                inNewTab: true
            )
        }
        return model
    }

    @MainActor
    private static func frame(_ model: WorkspaceModel) -> some View {
        WorkspaceContentView(model: model, hub: SessionHub(), staticRendering: true)
            .frame(width: Theme.workspaceWidth, height: Theme.workspaceHeight)
            .background(Theme.contentBackground)
    }

    private static let frameSize = CGSize(width: Theme.workspaceWidth, height: Theme.workspaceHeight)
    private static let sidebarSize = CGSize(width: Theme.sidebarWidth, height: 560)

    @MainActor
    private static func sidebarOnly(_ model: WorkspaceModel) -> some View {
        WorkspaceSidebarView(model: model, sidebar: model.sidebar, staticRendering: true)
            .frame(width: Theme.sidebarWidth, height: 560)
    }

    // MARK: - Whole frame (design 1a)

    private static var frameCases: [SnapshotCase] {
        [
            SnapshotCase(name: "workspace-frame-loaded", size: frameSize) {
                frame(makeModel(nodes: [stagingID: stagingNode()]))
            },

            SnapshotCase(name: "workspace-frame-no-tabs", size: frameSize) {
                frame(
                    makeModel(
                        nodes: [stagingID: stagingNode()],
                        selection: nil,
                        tabs: []
                    )
                )
            },

            SnapshotCase(name: "workspace-frame-no-connections", size: frameSize) {
                frame(
                    makeModel(
                        profileSeeds: [],
                        nodes: [:],
                        expandedConnections: [],
                        expandedDatabases: [],
                        selection: nil,
                        states: [:],
                        tabs: []
                    )
                )
            },

            // STATE-3 in the content area: the snapshot harness has no open session, which is
            // exactly what a tab whose connection dropped looks like.
            SnapshotCase(name: "workspace-frame-tab-disconnected", size: frameSize) {
                frame(
                    makeModel(
                        nodes: [stagingID: stagingNode()],
                        tabs: [(.documents, "shop", "orders"), (.overview, "analytics", nil)]
                    )
                )
            },

            SnapshotCase(name: "workspace-frame-reconnecting", size: frameSize) {
                frame(
                    makeModel(
                        nodes: [stagingID: stagingNode()],
                        states: [stagingID: .reconnecting(attempt: 2)]
                    )
                )
            },

            SnapshotCase(name: "workspace-frame-connection-error", size: frameSize) {
                frame(
                    makeModel(
                        nodes: [stagingID: stagingNode()],
                        states: [stagingID: .error(.network("Connection refused by acme-staging.internal:27017"))]
                    )
                )
            },

            SnapshotCase(name: "workspace-frame-cloning", size: frameSize) {
                frame(
                    makeModel(
                        nodes: [stagingID: stagingNode()],
                        progressText: "Cloning shop.orders → orders_2026 — 412k documents copied"
                    )
                )
            },
        ]
    }

    // MARK: - Sidebar states (NAV-1/2, STATE-2/3)

    private static var sidebarStateCases: [SnapshotCase] {
        [
            SnapshotCase(name: "workspace-sidebar-loaded", size: sidebarSize) {
                sidebarOnly(makeModel(nodes: [stagingID: stagingNode()]))
            },

            SnapshotCase(name: "workspace-sidebar-connecting", size: sidebarSize) {
                sidebarOnly(
                    makeModel(
                        nodes: [stagingID: SidebarConnection(profileID: stagingID, databases: [], phase: .loading)],
                        expandedDatabases: [],
                        selection: .connection(stagingID),
                        states: [stagingID: .connecting],
                        tabs: []
                    )
                )
            },

            SnapshotCase(name: "workspace-sidebar-collections-loading", size: sidebarSize) {
                sidebarOnly(
                    makeModel(
                        nodes: [
                            stagingID: {
                                var node = stagingNode()
                                node.databases[0].collections = []
                                node.databases[0].phase = .loading
                                return node
                            }(),
                        ],
                        selection: .database(DatabaseKey(connectionID: stagingID, database: "shop")),
                        tabs: []
                    )
                )
            },

            SnapshotCase(name: "workspace-sidebar-connection-error", size: sidebarSize) {
                sidebarOnly(
                    makeModel(
                        nodes: [
                            stagingID: SidebarConnection(
                                profileID: stagingID,
                                databases: [],
                                phase: .failed(
                                    message: "Network unreachable: connection refused by "
                                        + "acme-staging.internal:27017.",
                                    retryable: true
                                )
                            ),
                        ],
                        expandedDatabases: [],
                        selection: .connection(stagingID),
                        states: [stagingID: .error(.network("Connection refused"))],
                        tabs: []
                    )
                )
            },

            SnapshotCase(name: "workspace-sidebar-filtered", size: sidebarSize) {
                sidebarOnly(makeModel(nodes: [stagingID: stagingNode()], filter: "ord", tabs: []))
            },

            SnapshotCase(name: "workspace-sidebar-empty-database", size: sidebarSize) {
                sidebarOnly(
                    makeModel(
                        nodes: [
                            stagingID: {
                                var node = stagingNode()
                                node.databases[0].collections = []
                                node.databases[0].phase = .loaded
                                return node
                            }(),
                        ],
                        selection: .database(DatabaseKey(connectionID: stagingID, database: "shop")),
                        tabs: []
                    )
                )
            },

            // STATE-1 "connected but zero databases" — reached against a fresh server that has
            // only the admin databases filtered out.
            SnapshotCase(name: "workspace-sidebar-no-databases", size: sidebarSize) {
                sidebarOnly(
                    makeModel(
                        nodes: [
                            stagingID: {
                                var node = SidebarConnection(profileID: stagingID)
                                node.phase = .loaded
                                node.databases = []
                                return node
                            }(),
                        ],
                        expandedDatabases: [],
                        selection: .connection(stagingID),
                        tabs: []
                    )
                )
            },

            SnapshotCase(name: "workspace-sidebar-prod-readonly", size: sidebarSize) {
                sidebarOnly(
                    makeModel(
                        nodes: [
                            stagingID: stagingNode(),
                            prodID: SidebarConnection(profileID: prodID, databases: [], phase: .idle),
                        ],
                        expandedConnections: [stagingID],
                        expandedDatabases: [],
                        selection: .connection(prodID),
                        states: [stagingID: .connected, prodID: .disconnected],
                        tabs: []
                    )
                )
            },

            SnapshotCase(name: "workspace-sidebar-stats-unavailable", size: sidebarSize) {
                sidebarOnly(
                    makeModel(
                        nodes: [
                            stagingID: {
                                var node = stagingNode()
                                node.databases[0].collections = node.databases[0].collections.map { info in
                                    var copy = info
                                    if !copy.isView {
                                        copy.stats = nil
                                        copy.statsError = "not authorized on shop to execute $collStats"
                                    }
                                    return copy
                                }
                                return node
                            }(),
                        ],
                        tabs: []
                    )
                )
            },
        ]
    }

    // MARK: - Chrome pieces

    private static var chromeCases: [SnapshotCase] {
        [
            SnapshotCase(name: "workspace-tabstrip", size: CGSize(width: 720, height: 34)) {
                tabStripPage()
            },

            SnapshotCase(name: "workspace-toolbar", size: CGSize(width: 900, height: 48)) {
                toolbarPage()
            },

            SnapshotCase(name: "workspace-statusbar-connected", size: CGSize(width: 900, height: 26)) {
                WorkspaceStatusBar(model: makeModel(nodes: [stagingID: stagingNode()]))
                    .frame(width: 900)
            },

            SnapshotCase(name: "workspace-statusbar-reconnecting", size: CGSize(width: 900, height: 26)) {
                WorkspaceStatusBar(
                    model: makeModel(
                        nodes: [stagingID: stagingNode()],
                        states: [stagingID: .reconnecting(attempt: 3)]
                    )
                )
                .frame(width: 900)
            },

            // STATE-8: work past the 10 s threshold offers a way out next to the spinner.
            SnapshotCase(name: "workspace-statusbar-long-running", size: CGSize(width: 900, height: 26)) {
                let model = makeModel(nodes: [stagingID: stagingNode()])
                model.installFixtureChrome(
                    states: [stagingID: .connected],
                    progressText: "Cloning shop.orders → orders_copy — 412k documents copied",
                    busyOperations: 1,
                    longRunningActivity: "Cloning shop.orders"
                )
                return WorkspaceStatusBar(model: model).frame(width: 900)
            },

            SnapshotCase(name: "workspace-statusbar-readonly-prod", size: CGSize(width: 900, height: 26)) {
                WorkspaceStatusBar(
                    model: makeModel(
                        nodes: [prodID: SidebarConnection(profileID: prodID, phase: .loaded)],
                        expandedConnections: [prodID],
                        expandedDatabases: [],
                        selection: .connection(prodID),
                        states: [prodID: .connected],
                        tabs: []
                    )
                )
                .frame(width: 900)
            },

            SnapshotCase(name: "workspace-tab-unavailable", size: CGSize(width: 760, height: 420)) {
                TabModuleUnavailableView(kind: .schema, namespace: "shop.orders")
                    .frame(width: 760, height: 420)
            },
        ]
    }

    // MARK: - Sheets (CTX-1/2/3)

    private static var sheetCases: [SnapshotCase] {
        [
            SnapshotCase(name: "workspace-sheet-create-database", size: CGSize(width: 520, height: 320)) {
                sheetPage {
                    CreateDatabaseSheet(
                        profileName: "acme-staging",
                        existingNames: ["shop", "analytics", "logs"],
                        create: { _, _ in },
                        cancel: {}
                    )
                }
            },

            SnapshotCase(name: "workspace-sheet-new-collection", size: CGSize(width: 520, height: 360)) {
                sheetPage {
                    CreateCollectionSheet(
                        database: "shop",
                        existingNames: ["orders"],
                        create: { _, _ in },
                        cancel: {},
                        staticRendering: true
                    )
                }
            },

            SnapshotCase(name: "workspace-sheet-rename-collection", size: CGSize(width: 520, height: 260)) {
                sheetPage {
                    RenameCollectionSheet(
                        namespace: "shop.orders",
                        currentName: "orders",
                        existingNames: ["orders", "products"],
                        rename: { _ in },
                        cancel: {}
                    )
                }
            },

            SnapshotCase(name: "workspace-sheet-clone-collection", size: CGSize(width: 520, height: 280)) {
                sheetPage {
                    CloneCollectionSheet(
                        namespace: "shop.orders",
                        sourceName: "orders",
                        existingNames: ["orders"],
                        documentCount: 1_248_003,
                        clone: { _ in },
                        cancel: {}
                    )
                }
            },
        ]
    }

    /// Four tabs with the *first* one focused — the strip's own selection styling, independent of
    /// which tab `makeModel` happened to open last.
    @MainActor
    private static func tabStripPage() -> some View {
        let model = makeModel(
            nodes: [stagingID: stagingNode()],
            tabs: [
                (.documents, "shop", "orders"),
                (.documents, "shop", "products"),
                (.documents, "shop", "customers"),
                (.overview, "analytics", nil),
            ]
        )
        if let first = model.tabs.first { model.focus(tabID: first.id) }
        return WorkspaceTabStrip(model: model, staticRendering: true).frame(width: 720)
    }

    @MainActor
    private static func toolbarPage() -> some View {
        let model = makeModel(nodes: [stagingID: stagingNode()])
        return WorkspaceToolbar(model: model, tabActions: model.tabActions).frame(width: 900)
    }

    private static func sheetPage<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(Theme.spacing20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.sheetScrim)
    }

    // MARK: - Destructive dialogs (STATE-4)

    private static var dialogCases: [SnapshotCase] {
        [
            SnapshotCase(name: "workspace-confirm-drop-database", size: CGSize(width: 520, height: 360)) {
                sheetPage {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .destructive,
                            title: "Drop database “shop”?",
                            message: "Every collection, document and index in this database is permanently "
                                + "deleted from acme-staging. This cannot be undone.",
                            confirmLabel: "Drop “shop”",
                            countText: "7 collections will be deleted",
                            typeToConfirm: "shop",
                            prodWeight: false
                        ) { _ in },
                        resolve: { _ in }
                    )
                }
            },

            SnapshotCase(name: "workspace-confirm-drop-database-prod", size: CGSize(width: 520, height: 400)) {
                sheetPage {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .destructive,
                            title: "Drop database “shop”?",
                            message: "Every collection, document and index in this database is permanently "
                                + "deleted from acme-prod. This cannot be undone.",
                            confirmLabel: "Drop “shop”",
                            countText: "7 collections will be deleted",
                            typeToConfirm: "shop",
                            prodWeight: true
                        ) { _ in },
                        resolve: { _ in },
                        initialInput: "shop",
                        prodUnlocked: false
                    )
                }
            },

            SnapshotCase(name: "workspace-confirm-delete-all-documents", size: CGSize(width: 520, height: 320)) {
                sheetPage {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .destructive,
                            title: "Delete every document in “orders”?",
                            message: "The collection and its indexes stay; every document in it is "
                                + "permanently deleted from acme-staging.",
                            confirmLabel: "Delete 1,248,003 Documents",
                            countText: "1,248,003 documents will be deleted"
                        ) { _ in },
                        resolve: { _ in }
                    )
                }
            },

            SnapshotCase(name: "workspace-confirm-remove-connection", size: CGSize(width: 520, height: 300)) {
                sheetPage {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .destructive,
                            title: "Remove “acme-prod”?",
                            message: "The saved connection and its Keychain secrets are deleted from this Mac. "
                                + "Nothing on the server is changed.",
                            confirmLabel: "Remove “acme-prod”",
                            prodWeight: true
                        ) { _ in },
                        resolve: { _ in },
                        prodUnlocked: true
                    )
                }
            },
        ]
    }
}
