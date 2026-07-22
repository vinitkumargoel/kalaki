import Foundation
import SwiftUI

/// End-to-end self-tests for the workspace shell, run against the live dev servers through the
/// real view models.
///
///     swift run Kalaki --selftest workspace
///
/// Registration: the integrator adds `+ WorkspaceSelfTests.cases` to `Registry.selfTests`.
/// Every case drives ``WorkspaceModel`` / ``WorkspaceSidebarModel`` exactly as the UI does — no
/// fixtures, no stubbed sessions. Mutating cases work in `kalaki_test_t13`, which they drop.
enum WorkspaceSelfTests {

    static let area = "workspace"

    /// Scratch database for the mutating half — never `shop`/`analytics`/`logs`.
    static let scratchDatabase = "kalaki_test_t13"

    // MARK: - Harness

    /// An isolated workspace: private profile file, private hub, private toast/confirm centres,
    /// private layout file. Nothing here touches the user's real stores.
    @MainActor
    struct Harness {
        let model: WorkspaceModel
        let profiles: ProfilesStore
        let hub: SessionHub
        let toasts: ToastCenter
        let confirms: ConfirmCenter
        let layouts: WorkspaceStateStore
        let directory: URL

        var sidebar: WorkspaceSidebarModel { model.sidebar }

        func tearDown() async {
            model.sidebar.cancelAll()
            await hub.closeAll()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @MainActor
    static func makeHarness(profiles seeds: [ConnectionProfile]) -> Harness {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-t13-\(UUID().uuidString)", isDirectory: true)
        let store = ProfilesStore(
            directory: directory,
            fileName: "connections.json",
            purgesKeychainOnRemove: false
        )
        for profile in seeds { store.upsert(profile) }

        let hub = SessionHub()
        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600
        let confirms = ConfirmCenter()
        confirms.prodDelaySeconds = 0
        let layouts = WorkspaceStateStore(
            fileURL: directory.appendingPathComponent(WorkspaceStateStore.fileName)
        )
        let model = WorkspaceModel(
            hub: hub,
            profiles: store,
            toasts: toasts,
            confirms: confirms,
            layoutStore: layouts
        )
        return Harness(
            model: model,
            profiles: store,
            hub: hub,
            toasts: toasts,
            confirms: confirms,
            layouts: layouts,
            directory: directory
        )
    }

    static func profile(
        name: String,
        uri: String = DevServers.standalone,
        environment: ConnectionEnvironment = .dev,
        readOnly: Bool = false
    ) -> ConnectionProfile {
        var profile = ConnectionProfile(name: name, environment: environment, uriString: uri)
        profile.isReadOnly = readOnly
        profile.advanced.connectTimeoutMS = 8_000
        profile.advanced.socketTimeoutMS = 30_000
        return profile
    }

    /// Polls `condition` on the main actor until it holds or the budget runs out.
    @MainActor
    static func wait(
        _ label: String,
        seconds: Double = 30,
        until condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        throw SelfTestFailure("timed out after \(Int(seconds)) s waiting for \(label)")
    }

    /// `wait` for a condition that itself has to ask the server.
    @MainActor
    static func waitAsync(
        _ label: String,
        seconds: Double = 30,
        until condition: @MainActor () async -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        throw SelfTestFailure("timed out after \(Int(seconds)) s waiting for \(label)")
    }

    /// Answers the next destructive dialog, first checking its STATE-4 gates.
    @MainActor
    static func autoConfirm(
        _ confirms: ConfirmCenter,
        expectTypeToConfirm: String? = nil,
        outcome: ConfirmOutcome = .confirm
    ) -> Task<Void, Never> {
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(30)
            while Date() < deadline {
                if let request = confirms.current {
                    if let expected = expectTypeToConfirm {
                        // Prove the gate exists before answering it.
                        if request.typeToConfirm != expected { return }
                        if request.confirmEnabled(typed: "", prodUnlocked: true) { return }
                        if !request.confirmEnabled(typed: expected, prodUnlocked: true) { return }
                    }
                    confirms.resolve(outcome)
                    return
                }
                try? await Task.sleep(nanoseconds: 40_000_000)
            }
        }
    }

    // MARK: - Cases

    static var cases: [SelfTestCase] {
        treeCases + tabCases + statusCases + mutationCases + errorCases
    }

    // MARK: Tree (NAV-1, NAV-2, NAV-5, STATE-2)

    private static var treeCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "sidebar-expands-to-live-databases") {
                let harness = makeHarness(profiles: [profile(name: "dev")])
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")

                harness.sidebar.toggle(connection: profile)
                try expect(harness.sidebar.isExpanded(connection: profile.id), "row expanded immediately")

                try await wait("databases to load") {
                    harness.sidebar.node(profile.id).phase == .loaded
                }
                let names = harness.sidebar.node(profile.id).databases.map(\.name)
                for expected in ["shop", "analytics", "logs", "playground"] {
                    try expect(names.contains(expected), "listDatabases contained \(expected); got \(names)")
                }
                try expect(harness.model.state(of: profile.id).isConnected, "session connected on demand")
            },

            SelfTestCase.mainActor(area: area, name: "sidebar-loads-live-collection-counts") {
                let harness = makeHarness(profiles: [profile(name: "dev")])
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")

                harness.sidebar.expand(profile: profile)
                try await wait("databases") { harness.sidebar.node(profile.id).phase == .loaded }

                let key = DatabaseKey(connectionID: profile.id, database: DevServers.Seeded.shop)
                harness.sidebar.expand(database: key)
                try await wait("collections") { harness.sidebar.database(key)?.phase == .loaded }

                let collections = try expectUnwrap(harness.sidebar.database(key)?.collections, "collections")
                let orders = try expectUnwrap(
                    collections.first { $0.name == DevServers.Seeded.ordersCollection },
                    "shop.orders in the tree"
                )
                let stats = try expectUnwrap(orders.stats, "orders $collStats")
                try expect(
                    stats.documentCount >= Int64(DevServers.Seeded.ordersMinimumCount),
                    "orders count \(stats.documentCount) is at least \(DevServers.Seeded.ordersMinimumCount)"
                )
                try expectEqual(ShortCount.text(stats.documentCount).hasSuffix("M"), true, "short count uses M")

                let view = try expectUnwrap(
                    collections.first { $0.name == "daily_revenue" },
                    "daily_revenue view in the tree"
                )
                try expect(view.isView, "daily_revenue is typed as a view")
                try expect(harness.sidebar.database(key)?.refreshedAt != nil, "staleness stamp recorded")
            },

            SelfTestCase.mainActor(area: area, name: "sidebar-filter-narrows-live-tree") {
                let harness = makeHarness(profiles: [profile(name: "dev")])
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")

                harness.sidebar.expand(profile: profile)
                try await wait("databases") { harness.sidebar.node(profile.id).phase == .loaded }
                let key = DatabaseKey(connectionID: profile.id, database: DevServers.Seeded.shop)
                harness.sidebar.expand(database: key)
                try await wait("collections") { harness.sidebar.database(key)?.phase == .loaded }

                harness.sidebar.filterText = "ordr"
                let visible = harness.sidebar.visibleCollections(for: key).map(\.name)
                try expect(visible.contains("orders"), "fuzzy 'ordr' still finds orders; got \(visible)")
                try expect(!visible.contains("customers"), "unrelated collections are filtered out")
                try expect(!harness.sidebar.highlight("orders").isEmpty, "match indices drive the highlight")
                try expect(
                    harness.sidebar.isEffectivelyExpanded(database: key),
                    "matching databases open while filtering"
                )

                harness.sidebar.clearFilter()
                try expectEqual(
                    harness.sidebar.visibleCollections(for: key).count,
                    harness.sidebar.database(key)?.collections.count ?? -1,
                    "Esc restores the whole tree"
                )
            },

            SelfTestCase.mainActor(area: area, name: "sidebar-refresh-rereads-counts") {
                let harness = makeHarness(profiles: [profile(name: "dev")])
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")

                harness.sidebar.expand(profile: profile)
                try await wait("databases") { harness.sidebar.node(profile.id).phase == .loaded }
                let key = DatabaseKey(connectionID: profile.id, database: DevServers.Seeded.shop)
                harness.sidebar.expand(database: key)
                try await wait("collections") { harness.sidebar.database(key)?.phase == .loaded }

                let first = try expectUnwrap(harness.sidebar.database(key)?.refreshedAt, "first stamp")
                harness.sidebar.refresh(db: key)
                try await wait("refreshed collections") {
                    (harness.sidebar.database(key)?.refreshedAt).map { $0 > first } ?? false
                }
                try expect(
                    harness.sidebar.database(key)?.collections.isEmpty == false,
                    "refresh kept the collection list populated"
                )
            },
        ]
    }

    // MARK: Tabs (SHELL-2, CTX-4, SET-1)

    private static var tabCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "tabs-open-focus-duplicate-close") {
                let harness = makeHarness(profiles: [profile(name: "dev")])
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")
                let model = harness.model

                let orders = TabTarget(connectionID: profile.id, database: "shop", collection: "orders")
                let customers = TabTarget(connectionID: profile.id, database: "shop", collection: "customers")

                model.openTab(kind: .documents, target: orders)
                model.openTab(kind: .documents, target: orders)
                try expectEqual(model.tabs.count, 1, "re-opening the same namespace focuses the tab")

                model.openTab(kind: .documents, target: orders, inNewTab: true)
                try expectEqual(model.tabs.count, 2, "⌘-click opens a second tab")

                model.openTab(kind: .documents, target: customers)
                try expectEqual(model.tabs.count, 3, "a different collection opens its own tab")
                try expectEqual(model.activeTab?.title, "customers", "the new tab takes focus")

                model.nextTab()
                model.previousTab()
                try expectEqual(model.activeTab?.title, "customers", "next then previous returns")

                let keep = try expectUnwrap(model.activeTabID, "active tab")
                model.duplicateTab(id: keep)
                try expectEqual(model.tabs.count, 4, "CTX-4 Duplicate Tab")

                let survivor = try expectUnwrap(model.activeTabID, "duplicated tab")
                model.closeOtherTabs(keeping: survivor)
                try expectEqual(model.tabs.count, 1, "CTX-4 Close Others")

                model.closeTab(id: survivor)
                try expectEqual(model.tabs.count, 0, "CTX-4 Close")
                try expect(model.activeTabID == nil, "no tab is active once the last one closes")
            },

            // STATE-9: a tab whose content registered a close guard is not closed silently.
            SelfTestCase.mainActor(area: area, name: "closing-a-dirty-tab-asks-first") {
                let harness = makeHarness(profiles: [profile(name: "dev")])
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")
                let model = harness.model
                let confirms = harness.confirms
                let target = TabTarget(connectionID: profile.id, database: "shop", collection: "orders")

                // A clean tab closes with no dialog at all.
                model.openTab(kind: .aggregation, target: target)
                let cleanID = try expectUnwrap(model.activeTabID, "aggregation tab")
                model.tabActions.registerCloseGuard(for: cleanID) { .close }
                model.closeTab(id: cleanID)
                try expectEqual(model.tabs.count, 0, "a tab with nothing unsaved closes immediately")
                try expect(confirms.current == nil, "and raises no dialog")

                // A dirty tab raises the STATE-9 dialog; Cancel keeps it open.
                model.openTab(kind: .aggregation, target: target)
                let dirtyID = try expectUnwrap(model.activeTabID, "aggregation tab")
                var savesRequested = 0
                model.tabActions.registerCloseGuard(for: dirtyID) {
                    .confirm(itemName: "this pipeline") {
                        savesRequested += 1
                        return true
                    }
                }
                try expect(model.tabActions.hasUnsavedWork(tab: dirtyID), "the guard reports dirty work")

                model.closeTab(id: dirtyID)
                try await wait("the unsaved-changes dialog") { confirms.current != nil }
                let request = try expectUnwrap(confirms.current, "dialog")
                try expectEqual(request.style, .unsavedChanges, "STATE-9 dialog style")
                confirms.resolve(.cancel)
                try await wait("cancel to settle") { confirms.current == nil }
                try expectEqual(model.tabs.count, 1, "Cancel leaves the tab open")
                try expectEqual(savesRequested, 0, "Cancel does not save")

                // Save runs the tab's own save and, because this guard reports it finished,
                // closes the tab.
                model.closeTab(id: dirtyID)
                try await wait("the second dialog") { confirms.current != nil }
                confirms.resolve(.save)
                try await wait("the tab to close") { model.tabs.isEmpty }
                try expectEqual(savesRequested, 1, "Save ran the tab's save once")
            },

            SelfTestCase.mainActor(area: area, name: "tabs-close-to-the-right-and-reorder") {
                let harness = makeHarness(profiles: [profile(name: "dev")])
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")
                let model = harness.model

                for name in ["orders", "products", "customers"] {
                    model.openTab(
                        kind: .documents,
                        target: TabTarget(connectionID: profile.id, database: "shop", collection: name)
                    )
                }
                try expectEqual(model.tabs.map(\.title), ["orders", "products", "customers"], "tab order")

                let last = try expectUnwrap(model.tabs.last?.id, "last tab")
                let first = try expectUnwrap(model.tabs.first?.id, "first tab")
                model.moveTab(id: last, before: first)
                try expectEqual(model.tabs.map(\.title), ["customers", "orders", "products"], "reordered")

                model.moveTab(id: last, before: last)
                try expectEqual(model.tabs.count, 3, "dropping a tab on itself is a no-op")

                let head = try expectUnwrap(model.tabs.first?.id, "head tab")
                try expect(model.hasTabsToTheRight(of: head), "there are tabs to the right")
                model.closeTabsToTheRight(of: head)
                try expectEqual(model.tabs.map(\.title), ["customers"], "CTX-4 Close Tabs to the Right")
            },

            SelfTestCase.mainActor(area: area, name: "tabs-persist-across-relaunch") {
                let harness = makeHarness(profiles: [profile(name: "dev")])
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")

                harness.model.openTab(
                    kind: .documents,
                    target: TabTarget(connectionID: profile.id, database: "shop", collection: "orders")
                )
                harness.model.openTab(
                    kind: .overview,
                    target: TabTarget(connectionID: profile.id, database: "analytics")
                )
                harness.sidebar.expandedConnections.insert(profile.id)
                harness.sidebar.expandedDatabases.insert(
                    DatabaseKey(connectionID: profile.id, database: "shop")
                )

                let layout = harness.model.layoutSnapshot()
                try harness.layouts.saveNow(layout)

                let reopened = WorkspaceModel(
                    hub: harness.hub,
                    profiles: harness.profiles,
                    toasts: harness.toasts,
                    confirms: harness.confirms,
                    layoutStore: harness.layouts
                )
                reopened.restoreLayout(harness.layouts.load())

                try expectEqual(reopened.tabs.count, 2, "both tabs restored")
                try expectEqual(reopened.tabs.map(\.title), ["orders", "analytics"], "titles restored")
                try expectEqual(reopened.activeTab?.kind, .overview, "active tab restored")
                try expect(
                    reopened.sidebar.isExpanded(connection: profile.id),
                    "sidebar expansion restored"
                )
                try await wait("restored expansion reloads live databases") {
                    reopened.sidebar.node(profile.id).databases.isEmpty == false
                }
                reopened.sidebar.cancelAll()
            },

            SelfTestCase.mainActor(area: area, name: "tab-registry-is-the-extension-point") {
                let installed = TabContentRegistry.registeredKinds
                defer {
                    TabContentRegistry.reset()
                    for kind in installed { TabContentRegistry.register(kind) { _ in AnyView(EmptyView()) } }
                }
                TabContentRegistry.reset()

                try expect(!TabKind.schema.isOfferable, "an unclaimed kind is offered nowhere")
                try expect(TabKind.documents.isOfferable, "navigation kinds are always offerable")

                TabContentRegistry.register(.schema) { _ in AnyView(Text("schema")) }
                try expect(TabKind.schema.isOfferable, "registering makes the kind offerable")
                try expect(
                    TabContentRegistry.registeredKinds.contains(.schema),
                    "registry reports the installed kind"
                )
            },
        ]
    }

    // MARK: Status bar (SHELL-3)

    private static var statusCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "status-bar-reads-live-stats") {
                let harness = makeHarness(profiles: [profile(name: "dev", environment: .staging)])
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")
                let model = harness.model

                model.sidebar.expand(profile: profile)
                try await wait("databases") { model.sidebar.node(profile.id).phase == .loaded }
                let key = DatabaseKey(connectionID: profile.id, database: DevServers.Seeded.shop)
                model.sidebar.expand(database: key)
                try await wait("collections") { model.sidebar.database(key)?.phase == .loaded }

                model.sidebar.selection = .collection(key, DevServers.Seeded.ordersCollection)
                let text = try expectUnwrap(model.statusContextText, "collection status text")
                try expect(text.hasPrefix("orders · "), "status text names the collection; got \(text)")
                try expect(text.contains("docs"), "status text carries the live document count")
                try expect(text.contains("index"), "status text carries the live index count")
                try expectEqual(model.statusConnectionState, .connected, "status dot")
                try expect(
                    model.statusConnectionText.hasPrefix("Connected · "),
                    "status bar says Connected · <name>"
                )

                model.sidebar.selection = .database(key)
                let databaseText = try expectUnwrap(model.statusContextText, "database status text")
                try expect(databaseText.contains("collections"), "database summary counts collections")
                try expectEqual(model.breadcrumb, ["shop"], "breadcrumb follows the selection")

                // A tab that publishes its own status wins over the derived one (SHELL-3).
                model.openTab(
                    kind: .documents,
                    target: TabTarget(connectionID: profile.id, database: "shop", collection: "orders")
                )
                let tabID = try expectUnwrap(model.activeTabID, "active tab")
                model.tabActions.setStatusText("1–50 of ~1,248,003 · 24 ms", for: tabID)
                try expectEqual(
                    model.statusContextText,
                    "1–50 of ~1,248,003 · 24 ms",
                    "the active tab owns the right-hand status text"
                )
                try expectEqual(model.breadcrumb, ["shop", "orders"], "breadcrumb follows the tab")
            },

            SelfTestCase.mainActor(area: area, name: "toolbar-actions-dispatch-to-the-active-tab") {
                let harness = makeHarness(profiles: [profile(name: "dev")])
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")
                let model = harness.model

                model.openTab(
                    kind: .documents,
                    target: TabTarget(connectionID: profile.id, database: "shop", collection: "orders")
                )
                let tabID = try expectUnwrap(model.activeTabID, "active tab")

                try expect(
                    !model.tabActions.canPerform(.insert, tab: tabID),
                    "Insert stays disabled while no module claims it"
                )

                var inserted = 0
                model.tabActions.register(.insert, for: tabID) { inserted += 1 }
                try expect(model.tabActions.canPerform(.insert, tab: tabID), "registering enables Insert")
                model.tabActions.perform(.insert, tab: tabID)
                try expectEqual(inserted, 1, "the toolbar dispatched to the tab")

                model.closeTab(id: tabID)
                try expect(
                    !model.tabActions.canPerform(.insert, tab: tabID),
                    "closing a tab detaches its handlers"
                )
            },
        ]
    }

    // MARK: Mutations (CTX-1/2/3, STATE-4)

    private static var mutationCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "create-database-and-drop-with-type-to-confirm") {
                let harness = makeHarness(profiles: [profile(name: "dev")])
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")
                let model = harness.model

                model.sidebar.expand(profile: profile)
                try await wait("databases") { model.sidebar.node(profile.id).phase == .loaded }

                model.createDatabase(profile: profile, name: scratchDatabase, firstCollection: "seed")
                try await wait("scratch database appears") {
                    model.sidebar.node(profile.id).databases.contains { $0.name == scratchDatabase }
                }

                let key = DatabaseKey(connectionID: profile.id, database: scratchDatabase)
                model.sidebar.expand(database: key)
                try await wait("scratch collections") { model.sidebar.database(key)?.phase == .loaded }
                try expect(
                    model.sidebar.database(key)?.collections.contains { $0.name == "seed" } == true,
                    "the first collection was created with the database"
                )

                let confirm = autoConfirm(harness.confirms, expectTypeToConfirm: scratchDatabase)
                model.dropDatabase(key: key)
                _ = await confirm.value
                try await wait("scratch database dropped") {
                    !model.sidebar.node(profile.id).databases.contains { $0.name == scratchDatabase }
                }

                // Confirm against the server, not just the tree.
                let session = try await model.sidebar.connectedSession(for: profile)
                let remaining = try await session.listDatabases().map(\.name)
                try expect(
                    !remaining.contains(scratchDatabase),
                    "the server no longer lists \(scratchDatabase); got \(remaining)"
                )
            },

            SelfTestCase.mainActor(area: area, name: "collection-lifecycle-create-clone-rename-empty-drop") {
                let harness = makeHarness(profiles: [profile(name: "dev")])
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")
                let model = harness.model
                let key = DatabaseKey(connectionID: profile.id, database: scratchDatabase)

                model.sidebar.expand(profile: profile)
                try await wait("databases") { model.sidebar.node(profile.id).phase == .loaded }

                let session = try await model.sidebar.connectedSession(for: profile)
                // Start from a known-clean scratch database.
                try? await session.dropDatabase(name: scratchDatabase)
                model.createDatabase(profile: profile, name: scratchDatabase, firstCollection: "seed")
                try await wait("scratch database in the tree", seconds: 40) {
                    model.sidebar.database(key)?.phase == .loaded
                }

                model.newCollection(key: key, name: "widgets", options: CreateCollectionOptions())
                try await wait("widgets created") {
                    model.sidebar.database(key)?.collections.contains { $0.name == "widgets" } == true
                }
                _ = try await session.insert(
                    db: scratchDatabase,
                    coll: "widgets",
                    documents: [["n": 1], ["n": 2], ["n": 3]]
                )

                model.cloneCollection(key: key, from: "widgets", to: "widgets_copy")
                try await wait("clone finished", seconds: 60) {
                    model.sidebar.database(key)?.collections.contains { $0.name == "widgets_copy" } == true
                }
                let cloned = try await session.countDocuments(
                    db: scratchDatabase, coll: "widgets_copy", filter: nil, timeoutMS: 5_000
                )
                try expectEqual(cloned.value, 3, "clone copied every document")

                model.renameCollection(key: key, from: "widgets_copy", to: "widgets_renamed")
                try await wait("rename applied") {
                    model.sidebar.database(key)?.collections.contains { $0.name == "widgets_renamed" } == true
                }

                let emptyConfirm = autoConfirm(harness.confirms)
                model.deleteAllDocuments(key: key, collection: "widgets_renamed")
                _ = await emptyConfirm.value
                try await waitAsync("documents deleted", seconds: 30) {
                    let count = try? await session.countDocuments(
                        db: scratchDatabase, coll: "widgets_renamed", filter: nil, timeoutMS: 5_000
                    )
                    return count?.value == 0
                }

                let dropConfirm = autoConfirm(harness.confirms)
                model.dropCollection(key: key, collection: "widgets_renamed", isView: false)
                _ = await dropConfirm.value
                try await wait("collection dropped") {
                    model.sidebar.database(key)?.collections.contains { $0.name == "widgets_renamed" } == false
                }

                try await session.dropDatabase(name: scratchDatabase)
            },

            SelfTestCase.mainActor(area: area, name: "cancelling-a-destructive-dialog-changes-nothing") {
                let harness = makeHarness(profiles: [profile(name: "dev")])
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")
                let model = harness.model
                let key = DatabaseKey(connectionID: profile.id, database: DevServers.Seeded.shop)

                model.sidebar.expand(profile: profile)
                try await wait("databases") { model.sidebar.node(profile.id).phase == .loaded }

                let cancel = autoConfirm(harness.confirms, outcome: .cancel)
                model.dropDatabase(key: key)
                _ = await cancel.value
                try await wait("operation settled") { model.busyOperations == 0 }

                let session = try await model.sidebar.connectedSession(for: profile)
                let names = try await session.listDatabases().map(\.name)
                try expect(names.contains(DevServers.Seeded.shop), "shop survived a cancelled drop")
            },

            SelfTestCase.mainActor(area: area, name: "read-only-profile-refuses-mutations") {
                let harness = makeHarness(profiles: [profile(name: "reader", readOnly: true)])
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")
                let model = harness.model

                model.sidebar.expand(profile: profile)
                try await wait("databases") { model.sidebar.node(profile.id).phase == .loaded }

                let session = try await model.sidebar.connectedSession(for: profile)
                do {
                    try await session.createCollection(db: scratchDatabase, name: "nope")
                    throw SelfTestFailure("a read-only profile created a collection")
                } catch let error as KalakiError {
                    guard case .readOnlyProfile = error else {
                        throw SelfTestFailure("expected readOnlyProfile, got \(error)")
                    }
                }
            },
        ]
    }

    // MARK: Errors (STATE-3, STATE-6)

    private static var errorCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "unreachable-connection-shows-a-retryable-row") {
                let harness = makeHarness(profiles: [profile(name: "offline", uri: DevServers.refused)])
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")

                harness.sidebar.toggle(connection: profile)
                try await wait("failure classified", seconds: 40) {
                    harness.sidebar.node(profile.id).phase.failure != nil
                }
                let failure = try expectUnwrap(harness.sidebar.node(profile.id).phase.failure, "failure")
                try expect(failure.retryable, "a refused connection offers Retry")
                try expect(!failure.message.isEmpty, "the row carries the classified message")
                try expect(
                    harness.model.connectionError == nil || harness.model.connectionError?.retryable == true,
                    "the banner agrees with the row"
                )
            },

            SelfTestCase.mainActor(area: area, name: "auth-failure-is-classified-not-retried-forever") {
                let harness = makeHarness(
                    profiles: [profile(name: "auth", uri: DevServers.authMissingCredentials)]
                )
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")

                harness.sidebar.toggle(connection: profile)
                try await wait("auth failure", seconds: 40) {
                    harness.sidebar.node(profile.id).phase.failure != nil
                }
                let failure = try expectUnwrap(harness.sidebar.node(profile.id).phase.failure, "failure")
                try expect(!failure.retryable, "an auth failure is not offered as a retry")
            },
        ]
    }
}
