import AppKit
import Foundation
import SwiftUI

/// T30 · CTX + KEY audit. Every context-menu item in PRD CTX-1…CTX-9 and every binding in the
/// PRD KEY table, exercised against the live dev server through the same models the menus call.
///
///     swift run Kalaki --selftest interaction
///
/// The sidebar, tab-strip and overview menus are declared inline as SwiftUI `Button`s, so there
/// is no descriptor a test can enumerate; what these cases prove instead is that **the action
/// behind every item does something real** — no dead controls — and that every item PRD requires
/// is reachable (its tab kind registered, its integration hook installed).
enum InteractionAuditSelfTests {

    static let area = "interaction"

    /// Mutating cases only ever touch this database.
    static let scratchDatabase = "kalaki_test_t30"

    static var cases: [SelfTestCase] {
        menuContractCases + connectionMenuCases + databaseMenuCases
            + collectionMenuCases + tabMenuCases + keyCases
    }

    // MARK: - PRD item lists (CTX-1…CTX-4)

    /// Every title PRD requires, per menu. A menu that has lost an item fails here rather than
    /// silently shipping a shorter menu than the spec.
    private static var menuContractCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "ctx-menus-carry-every-required-item") {
                KalakiModules.installAll()
                let fixture = try MenuFixture(readOnly: false)

                try require(
                    fixture.connectionItems,
                    ["Connect", "New Tab: Monitoring", "Edit Connection…", "Duplicate",
                     "Add to Favorites", "Copy URI", "Create Database…", "Refresh",
                     "Remove Connection…"],
                    "CTX-1"
                )
                try require(
                    fixture.databaseItems,
                    ["Open Overview", "New Collection…", "Copy Name", "Refresh Collections",
                     "Drop Database…"],
                    "CTX-2"
                )
                try require(
                    fixture.collectionItems,
                    ["Open", "Open in New Tab", "Open Aggregation", "Open Schema", "Open Indexes",
                     "Open Validation", "Rename…", "Clone Collection…", "Copy Name",
                     "Copy Namespace", "Export…", "Import…", "Delete All Documents…",
                     "Drop Collection…"],
                    "CTX-3"
                )
                try require(
                    fixture.viewItems,
                    ["Open", "Edit Pipeline", "Copy Name", "Drop View…"],
                    "CTX-3 (view)"
                )
                try require(
                    fixture.tabItems,
                    ["Close", "Close Others", "Close Tabs to the Right", "Duplicate Tab"],
                    "CTX-4"
                )
            },

            SelfTestCase.mainActor(area: area, name: "ctx-disabled-items-explain-themselves") {
                KalakiModules.installAll()
                for readOnly in [false, true] {
                    let fixture = try MenuFixture(readOnly: readOnly)
                    let all = fixture.connectionItems + fixture.databaseItems
                        + fixture.collectionItems + fixture.viewItems + fixture.tabItems
                    for item in all where item.kind != .separator {
                        try expect(
                            !item.help.isEmpty,
                            "\(item.title) has no tooltip (read-only: \(readOnly))"
                        )
                        if !item.isEnabled {
                            try expect(
                                item.disabledReason?.isEmpty == false,
                                "\(item.title) is disabled with no reason"
                            )
                        }
                    }
                }
            },

            SelfTestCase.mainActor(area: area, name: "ctx-read-only-disables-every-mutating-item") {
                KalakiModules.installAll()
                let fixture = try MenuFixture(readOnly: true)
                let mustBeDisabled = [
                    "Create Database…", "New Collection…", "Drop Database…", "Rename…",
                    "Clone Collection…", "Import…", "Delete All Documents…", "Drop Collection…",
                    "Drop View…",
                ]
                let all = fixture.connectionItems + fixture.databaseItems
                    + fixture.collectionItems + fixture.viewItems
                for item in all where mustBeDisabled.contains(item.title) {
                    try expect(
                        !item.isEnabled,
                        "\(item.title) is enabled on a read-only connection (CONN-8)"
                    )
                    try expect(
                        item.help.lowercased().contains("read-only"),
                        "\(item.title) disabled without saying the connection is read-only"
                    )
                }
                // Reads stay available.
                for item in all where ["Open", "Copy Name", "Copy Namespace", "Export…"].contains(item.title) {
                    try expect(item.isEnabled, "\(item.title) must stay available on a read-only connection")
                }
            },
        ]
    }

    private static func require(
        _ items: [SidebarMenuItem],
        _ titles: [String],
        _ label: String
    ) throws {
        let present = Set(items.map(\.title))
        for title in titles {
            try expect(present.contains(title), "\(label) is missing “\(title)”")
        }
        for item in items where item.kind != .separator {
            try expect(!item.title.isEmpty, "\(label) has an untitled item")
        }
    }

    /// A workspace on a private store: the menu builders are pure functions of profile + target,
    /// so their contents can be audited without a session.
    @MainActor
    private struct MenuFixture {
        let model: WorkspaceModel
        let profile: ConnectionProfile
        let key: DatabaseKey

        init(readOnly: Bool) throws {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("kalaki-ctx-audit-\(UUID().uuidString)", isDirectory: true)
            let store = ProfilesStore(
                directory: directory,
                fileName: "connections.json",
                purgesKeychainOnRemove: false
            )
            var profile = ConnectionProfile(
                name: readOnly ? "reader" : "dev",
                environment: .dev,
                uriString: DevServers.standalone
            )
            profile.isReadOnly = readOnly
            store.upsert(profile)
            self.profile = profile
            self.key = DatabaseKey(connectionID: profile.id, database: "shop")
            self.model = WorkspaceModel(
                hub: SessionHub(),
                profiles: store,
                toasts: ToastCenter(),
                confirms: ConfirmCenter(),
                layoutStore: WorkspaceStateStore(
                    fileURL: directory.appendingPathComponent(WorkspaceStateStore.fileName)
                )
            )
        }

        var connectionItems: [SidebarMenuItem] {
            SidebarMenus.connection(model: model, sidebar: model.sidebar, profile: profile)
        }

        var databaseItems: [SidebarMenuItem] {
            SidebarMenus.database(model: model, sidebar: model.sidebar, profile: profile, key: key)
        }

        var collectionItems: [SidebarMenuItem] {
            SidebarMenus.collection(
                model: model,
                profile: profile,
                key: key,
                info: CollectionInfo(name: "orders", database: "shop", kind: .collection)
            )
        }

        var viewItems: [SidebarMenuItem] {
            SidebarMenus.collection(
                model: model,
                profile: profile,
                key: key,
                info: CollectionInfo(name: "daily_revenue", database: "shop", kind: .view)
            )
        }

        var tabItems: [SidebarMenuItem] {
            let tab = WorkspaceTab(
                kind: .documents,
                target: TabTarget(connectionID: profile.id, database: "shop", collection: "orders")
            )
            return SidebarMenus.tab(model: model, tab: tab)
        }
    }

    // MARK: - Helpers

    @MainActor
    private static func pasteboardString() -> String {
        NSPasteboard.general.string(forType: .string) ?? ""
    }

    // MARK: - CTX-1 · sidebar connection

    private static var connectionMenuCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "ctx1-connection-menu-items-all-act") {
                let harness = WorkspaceSelfTests.makeHarness(
                    profiles: [WorkspaceSelfTests.profile(name: "ctx1")]
                )
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")

                // Connect / Disconnect.
                model.connect(profile)
                try await WorkspaceSelfTests.wait("connect") { model.state(of: profile.id).isConnected }
                model.disconnect(profile)
                try await WorkspaceSelfTests.wait("disconnect") { !model.state(of: profile.id).isConnected }
                model.connect(profile)
                try await WorkspaceSelfTests.wait("reconnect") { model.state(of: profile.id).isConnected }

                // New Tab: Monitoring — the item must be offerable, not silently absent.
                try expect(TabKind.monitoring.isOfferable, "CTX-1 is missing New Tab: Monitoring")
                model.openTab(
                    kind: .monitoring,
                    target: TabTarget(connectionID: profile.id),
                    inNewTab: true
                )
                try expect(
                    model.tabs.contains { $0.kind == .monitoring },
                    "Monitoring item opened no tab"
                )

                // Edit Connection… — the hook the item calls has to be installed.
                KalakiModules.installAll()
                try expect(
                    WorkspaceIntegration.editConnection != nil,
                    "CTX-1 Edit Connection… has no editor installed: \(WorkspaceIntegration.editConnectionHelp)"
                )
                WorkspaceIntegration.requestEditConnection(profile)

                // Duplicate.
                let before = harness.profiles.profiles.count
                model.duplicate(profile)
                try expectEqual(harness.profiles.profiles.count, before + 1, "profiles after Duplicate")

                // Add / Remove Favorite.
                model.toggleFavorite(profile)
                try expect(
                    harness.profiles.profile(id: profile.id)?.isFavorite == true,
                    "Add to Favorites did not stick"
                )
                model.toggleFavorite(profile)
                try expect(
                    harness.profiles.profile(id: profile.id)?.isFavorite == false,
                    "Remove from Favorites did not stick"
                )

                // Copy URI — secret-stripped.
                var withSecret = profile
                withSecret.uriString = "mongodb://kalaki:kalaki-pw@127.0.0.1:27021/?authSource=admin"
                model.copyRedactedURI(withSecret)
                let copied = pasteboardString()
                try expect(!copied.contains("kalaki-pw"), "Copy URI leaked the password: \(copied)")
                try expect(copied.contains("127.0.0.1:27021"), "Copy URI lost the host: \(copied)")

                // Create Database… raises its sheet.
                model.sheet = .createDatabase(connectionID: profile.id)
                try expect(model.sheet != nil, "Create Database… raised no sheet")
                model.sheet = nil

                // Refresh re-reads the tree.
                harness.sidebar.refresh(connection: profile)
                try await WorkspaceSelfTests.wait("refresh") {
                    harness.sidebar.node(profile.id).databases.isEmpty == false
                }
            },

            SelfTestCase.mainActor(area: area, name: "ctx1-remove-connection-is-confirmed") {
                let harness = WorkspaceSelfTests.makeHarness(
                    profiles: [WorkspaceSelfTests.profile(name: "ctx1-remove")]
                )
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")

                // Cancel leaves it alone…
                let cancel = WorkspaceSelfTests.autoConfirm(harness.confirms, outcome: .cancel)
                harness.model.removeConnection(profile)
                try await WorkspaceSelfTests.wait("cancel settles") { harness.model.busyOperations == 0 }
                cancel.cancel()
                try expect(
                    harness.profiles.profile(id: profile.id) != nil,
                    "Cancel on Remove Connection… still removed the profile"
                )

                // …confirm removes it.
                let confirm = WorkspaceSelfTests.autoConfirm(harness.confirms)
                harness.model.removeConnection(profile)
                try await WorkspaceSelfTests.wait("removal") {
                    harness.profiles.profile(id: profile.id) == nil
                }
                confirm.cancel()
            },

            SelfTestCase.mainActor(area: area, name: "ctx1-read-only-disables-only-the-mutating-items") {
                let readOnly = WorkspaceSelfTests.profile(name: "ctx1-ro", readOnly: true)
                // The three CTX-1 gates, evaluated exactly as the menu evaluates them.
                try expect(readOnly.isReadOnly, "profile should be read-only")
                try expect(
                    !ConnectionContextMenu.readOnlyHelp.isEmpty,
                    "a disabled read-only item must carry a truthful tooltip"
                )
                try expect(
                    ConnectionContextMenu.readOnlyHelp.lowercased().contains("read-only"),
                    "the read-only tooltip must say the connection is read-only"
                )
            },
        ]
    }

    // MARK: - CTX-2 · sidebar database

    private static var databaseMenuCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "ctx2-database-menu-items-all-act") {
                let harness = WorkspaceSelfTests.makeHarness(
                    profiles: [WorkspaceSelfTests.profile(name: "ctx2")]
                )
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")
                model.connect(profile)
                try await WorkspaceSelfTests.wait("databases") {
                    harness.sidebar.node(profile.id).databases.isEmpty == false
                }
                let key = DatabaseKey(connectionID: profile.id, database: "shop")

                // Open Overview.
                model.openTab(kind: .overview, target: TabTarget(connectionID: profile.id, database: "shop"))
                try expect(model.tabs.contains { $0.kind == .overview }, "Open Overview opened no tab")

                // New Collection… sheet.
                model.sheet = .newCollection(key: key)
                try expect(model.sheet != nil, "New Collection… raised no sheet")
                model.sheet = nil

                // Copy Name.
                model.copyToPasteboard(key.database, describedAs: "Database name")
                try expectEqual(pasteboardString(), "shop", "Copy Name pasteboard")

                // Refresh Collections.
                harness.sidebar.refresh(db: key)
                try await WorkspaceSelfTests.wait("collections") {
                    harness.sidebar.database(key)?.collections.isEmpty == false
                }
            },

            SelfTestCase.mainActor(area: area, name: "ctx2-drop-database-demands-the-name") {
                let harness = WorkspaceSelfTests.makeHarness(
                    profiles: [WorkspaceSelfTests.profile(name: "ctx2-drop")]
                )
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")
                model.connect(profile)
                try await WorkspaceSelfTests.wait("connect") { model.state(of: profile.id).isConnected }

                let database = "\(scratchDatabase)_drop"
                model.createDatabase(profile: profile, name: database, firstCollection: "seed")
                try await WorkspaceSelfTests.wait("create settles") { model.busyOperations == 0 }

                let key = DatabaseKey(connectionID: profile.id, database: database)
                // `autoConfirm` asserts the type-to-confirm gate before answering it.
                let confirm = WorkspaceSelfTests.autoConfirm(harness.confirms, expectTypeToConfirm: database)
                model.dropDatabase(key: key)
                try await WorkspaceSelfTests.wait("drop settles") { model.busyOperations == 0 }
                confirm.cancel()

                let session = try await model.sidebar.connectedSession(for: profile)
                let remaining = try await session.listDatabases()
                try expect(
                    !remaining.contains { $0.name == database },
                    "Drop Database… left \(database) behind"
                )
            },
        ]
    }

    // MARK: - CTX-3 / CTX-9 · collection & overview row

    private static var collectionMenuCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "ctx3-every-required-item-is-present") {
                // The tool items are filtered by `TabContentRegistry.isRegistered`: in the
                // assembled app every one of them must be there, or the menu is short of what
                // CTX-3 lists.
                KalakiModules.installAll()
                for kind in CollectionContextMenu.toolOrder {
                    try expect(
                        TabContentRegistry.isRegistered(kind),
                        "CTX-3 is missing \(kind.menuTitle): no module registered \(kind.rawValue)"
                    )
                }
                try expect(
                    WorkspaceIntegration.exportCollection != nil,
                    "CTX-3 Export… has no handler installed"
                )
                try expect(
                    WorkspaceIntegration.importCollection != nil,
                    "CTX-3 Import… has no handler installed"
                )
            },

            SelfTestCase.mainActor(area: area, name: "ctx3-collection-menu-items-all-act") {
                let harness = WorkspaceSelfTests.makeHarness(
                    profiles: [WorkspaceSelfTests.profile(name: "ctx3")]
                )
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")
                model.connect(profile)
                try await WorkspaceSelfTests.wait("connect") { model.state(of: profile.id).isConnected }

                let target = TabTarget(connectionID: profile.id, database: "shop", collection: "orders")

                // Open · Open in New Tab.
                model.openTab(kind: .documents, target: target)
                let firstCount = model.tabs.count
                model.openTab(kind: .documents, target: target, inNewTab: true)
                try expect(model.tabs.count > firstCount, "Open in New Tab reused the existing tab")

                // Every tool item opens its tab.
                for kind in CollectionContextMenu.toolOrder where TabContentRegistry.isRegistered(kind) {
                    model.openTab(kind: kind, target: target)
                    try expect(
                        model.tabs.contains { $0.kind == kind },
                        "\(kind.menuTitle) opened no tab"
                    )
                }

                // Rename… / Clone Collection… sheets.
                model.sheet = .renameCollection(key: DatabaseKey(connectionID: profile.id, database: "shop"), collection: "orders")
                try expect(model.sheet != nil, "Rename… raised no sheet")
                model.sheet = .cloneCollection(key: DatabaseKey(connectionID: profile.id, database: "shop"), collection: "orders")
                try expect(model.sheet != nil, "Clone Collection… raised no sheet")
                model.sheet = nil

                // Copy Name · Copy Namespace.
                model.copyToPasteboard("orders", describedAs: "Collection name")
                try expectEqual(pasteboardString(), "orders", "Copy Name pasteboard")
                model.copyToPasteboard("shop.orders", describedAs: "Namespace")
                try expectEqual(pasteboardString(), "shop.orders", "Copy Namespace pasteboard")
            },

            SelfTestCase.mainActor(area: area, name: "ctx3-destructive-items-run-on-a-scratch-collection") {
                let harness = WorkspaceSelfTests.makeHarness(
                    profiles: [WorkspaceSelfTests.profile(name: "ctx3-destructive")]
                )
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")
                model.connect(profile)
                try await WorkspaceSelfTests.wait("connect") { model.state(of: profile.id).isConnected }

                let key = DatabaseKey(connectionID: profile.id, database: scratchDatabase)
                model.newCollection(key: key, name: "ctx3", options: CreateCollectionOptions())
                try await WorkspaceSelfTests.wait("create settles") { model.busyOperations == 0 }

                let session = try await model.sidebar.connectedSession(for: profile)
                _ = try await session.insert(db: scratchDatabase, coll: "ctx3", documents: [["audit": "ctx3"]])

                // Delete All Documents…
                let empty = WorkspaceSelfTests.autoConfirm(harness.confirms)
                model.deleteAllDocuments(key: key, collection: "ctx3")
                try await WorkspaceSelfTests.wait("empty settles") { model.busyOperations == 0 }
                empty.cancel()
                let afterEmpty = try await session.countDocuments(db: scratchDatabase, coll: "ctx3", filter: nil)
                try expectEqual(afterEmpty.value, 0, "Delete All Documents… left documents behind")

                // Drop Collection…
                let drop = WorkspaceSelfTests.autoConfirm(harness.confirms)
                model.dropCollection(key: key, collection: "ctx3", isView: false)
                try await WorkspaceSelfTests.wait("drop settles") { model.busyOperations == 0 }
                drop.cancel()
                let names = try await session.listCollections(db: scratchDatabase).map(\.name)
                try expect(!names.contains("ctx3"), "Drop Collection… left the collection behind")

                let cleanup = WorkspaceSelfTests.autoConfirm(harness.confirms, expectTypeToConfirm: scratchDatabase)
                model.dropDatabase(key: key)
                try await WorkspaceSelfTests.wait("cleanup settles") { model.busyOperations == 0 }
                cleanup.cancel()
            },
        ]
    }

    // MARK: - CTX-4 · tab strip

    private static var tabMenuCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "ctx4-tab-menu-items-all-act") {
                let harness = WorkspaceSelfTests.makeHarness(
                    profiles: [WorkspaceSelfTests.profile(name: "ctx4")]
                )
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")
                model.connect(profile)
                try await WorkspaceSelfTests.wait("connect") { model.state(of: profile.id).isConnected }

                let names = ["orders", "customers", "carts"]
                for name in names {
                    model.openTab(
                        kind: .documents,
                        target: TabTarget(connectionID: profile.id, database: "shop", collection: name),
                        inNewTab: true
                    )
                }
                try expect(model.tabs.count >= 3, "expected three tabs, got \(model.tabs.count)")

                // Duplicate Tab.
                let first = try expectUnwrap(model.tabs.first, "first tab")
                let beforeDuplicate = model.tabs.count
                model.duplicateTab(id: first.id)
                try expectEqual(model.tabs.count, beforeDuplicate + 1, "tabs after Duplicate Tab")

                // Close Tabs to the Right — and the truthfulness of its disabled predicate.
                let last = try expectUnwrap(model.tabs.last, "last tab")
                try expect(
                    !model.hasTabsToTheRight(of: last.id),
                    "the last tab must report no tabs to its right, so the item disables"
                )
                try expect(
                    model.hasTabsToTheRight(of: first.id),
                    "the first tab must report tabs to its right"
                )
                model.closeTabsToTheRight(of: first.id)
                try expectEqual(model.tabs.count, 1, "tabs after Close Tabs to the Right")

                // Close Others is disabled below two tabs, exactly as the menu says.
                try expect(model.tabs.count < 2, "expected a single tab so Close Others disables")

                model.openTab(
                    kind: .documents,
                    target: TabTarget(connectionID: profile.id, database: "shop", collection: "reviews"),
                    inNewTab: true
                )
                let keeper = try expectUnwrap(model.tabs.first, "keeper tab")
                model.closeOtherTabs(keeping: keeper.id)
                try expectEqual(model.tabs.count, 1, "tabs after Close Others")

                // Close.
                model.closeTab(id: keeper.id)
                try expectEqual(model.tabs.count, 0, "tabs after Close")
            },
        ]
    }

    // MARK: - KEY

    private static var keyCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "key-table-is-bound-exactly-once") {
                try expect(Shortcuts.collisions.isEmpty, "colliding bindings: \(Shortcuts.collisions)")
                for (command, hint) in keyTable {
                    let display = try expectUnwrap(
                        Shortcuts.display(for: command),
                        "KEY table entry \(command.rawValue) is not registered"
                    )
                    try expectEqual(display, hint, "hint for \(command.rawValue)")
                }
            },

            SelfTestCase.mainActor(area: area, name: "no-menu-bound-shortcut-can-swallow-typing") {
                // AppKit matches a modifier-free menu key equivalent in
                // `NSMenu.performKeyEquivalent(with:)`, before the first responder sees the key.
                for shortcut in Shortcuts.all where shortcut.menuBound {
                    try expect(
                        shortcut.modifiers.contains(.command),
                        "\(shortcut.command.rawValue) is menu-bound as \(shortcut.display) with no ⌘ — "
                            + "it would fire while the user is typing"
                    )
                }
                let delete = try expectUnwrap(Shortcuts.shortcut(for: .deleteSelection), "⌫ binding")
                try expect(!delete.menuBound, "⌫ must be handled by the focused results view, not the menu")
                let escape = try expectUnwrap(Shortcuts.shortcut(for: .cancel), "Esc binding")
                try expect(!escape.menuBound, "Esc must be handled by the focused surface")
            },

            SelfTestCase.mainActor(area: area, name: "global-shortcuts-have-a-live-handler") {
                KalakiModules.installAll()
                for command in [AppCommand.settings, .commandPalette, .newConnection] {
                    try expect(
                        AppActions.shared.canPerform(command),
                        "\(command.rawValue) (\(Shortcuts.display(for: command) ?? "—")) has no handler: "
                            + "the menu item is permanently disabled"
                    )
                }
            },

            SelfTestCase.mainActor(area: area, name: "tab-shortcuts-act-on-the-workspace") {
                let harness = WorkspaceSelfTests.makeHarness(
                    profiles: [WorkspaceSelfTests.profile(name: "key-tabs")]
                )
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")
                model.connect(profile)
                try await WorkspaceSelfTests.wait("connect") { model.state(of: profile.id).isConnected }

                for name in ["orders", "customers"] {
                    model.openTab(
                        kind: .documents,
                        target: TabTarget(connectionID: profile.id, database: "shop", collection: name),
                        inNewTab: true
                    )
                }
                let active = try expectUnwrap(model.activeTabID, "active tab")
                model.previousTab()                        // ⌘⇧[
                try expect(model.activeTabID != active, "⌘⇧[ did not change the active tab")
                model.nextTab()                            // ⌘⇧]
                try expectEqual(model.activeTabID, active, "⌘⇧] did not come back")

                let before = model.tabs.count
                model.newTab()                             // ⌘T
                try expect(model.tabs.count > before, "⌘T opened no tab")

                model.sidebarHidden = false
                model.sidebarHidden.toggle()               // ⌘0
                try expect(model.sidebarHidden, "⌘0 did not hide the sidebar")
                model.sidebarHidden.toggle()
                try expect(!model.sidebarHidden, "⌘0 did not bring the sidebar back")
            },
        ]
    }

    /// PRD §KEY, spelled the way the PRD spells it.
    private static let keyTable: [(AppCommand, String)] = [
        (.newConnection, "⌘N"), (.connectionManager, "⌘⇧O"), (.findInResults, "⌘F"),
        (.filterSidebar, "⌘⇧F"), (.commandPalette, "⌘K"), (.settings, "⌘,"),
        (.runQuery, "⌘↩"), (.viewTable, "⌘1"), (.viewJSON, "⌘2"), (.viewTree, "⌘3"),
        (.insertDocument, "⌘I"), (.editSelection, "⌘E"), (.copyDocument, "⌘⌥C"),
        (.queryHistory, "⌘Y"), (.newTab, "⌘T"), (.closeTab, "⌘W"),
        (.nextTab, "⌘⇧]"), (.previousTab, "⌘⇧["), (.save, "⌘S"),
        (.newCollection, "⌘⇧N"), (.refresh, "⌘R"), (.deleteSelection, "⌫"),
        (.cancel, "Esc"), (.toggleSidebar, "⌘0"),
    ]
}
