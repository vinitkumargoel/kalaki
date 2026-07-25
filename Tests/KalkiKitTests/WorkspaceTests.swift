import AppKit
import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import XCTest

@testable import KalkiKit

/// T13 — workspace shell (design 1a / 2f · SHELL-1…5, NAV-1…5, CTX-1…4, STATE-2/6/7).
///
/// Unit coverage for the pure logic (formatting, fuzzy filter, tab routing, layout persistence),
/// then the registered self-test suite executed for real so `swift test --filter Workspace`
/// proves the same things `--selftest workspace` does, plus a render of every snapshot case.
@MainActor
final class WorkspaceTests: XCTestCase {

    // MARK: - Fixtures

    private func makeHarness(
        _ profiles: [ConnectionProfile]
    ) -> WorkspaceSelfTests.Harness {
        WorkspaceSelfTests.makeHarness(profiles: profiles)
    }

    private func discard(_ harness: WorkspaceSelfTests.Harness) {
        harness.model.sidebar.cancelAll()
        try? FileManager.default.removeItem(at: harness.directory)
    }

    private func profile(
        _ name: String,
        uri: String = DevServers.standalone,
        environment: ConnectionEnvironment = .dev,
        readOnly: Bool = false
    ) -> ConnectionProfile {
        var profile = ConnectionProfile(name: name, environment: environment, uriString: uri)
        profile.isReadOnly = readOnly
        return profile
    }

    private func stats(_ documents: Int64, indexes: Int = 3, data: Int64 = 1_048_576) -> CollectionStats {
        CollectionStats(
            documentCount: documents,
            averageObjectSize: 512,
            dataSize: data,
            storageSize: data,
            indexCount: indexes,
            totalIndexSize: data / 4
        )
    }

    /// A `shop` subtree matching the design's numbers, so the tree logic can be tested without
    /// a server (the live path is covered by the self-test suite below).
    private func shopTree(connectionID: UUID) -> [UUID: SidebarConnection] {
        var shop = SidebarDatabase(name: "shop", sizeOnDisk: 1_331_691_520, isEmptyDatabase: false)
        shop.phase = .loaded
        shop.refreshedAt = Date()
        shop.collections = [
            CollectionInfo(name: "carts", database: "shop", kind: .collection, stats: stats(12_400)),
            CollectionInfo(name: "customers", database: "shop", kind: .collection, stats: stats(88_200)),
            CollectionInfo(name: "orders", database: "shop", kind: .collection, stats: stats(1_248_003, indexes: 6)),
            CollectionInfo(name: "daily_revenue", database: "shop", kind: .view),
        ]
        var analytics = SidebarDatabase(name: "analytics", sizeOnDisk: 12_439_552, isEmptyDatabase: false)
        analytics.phase = .loaded

        var node = SidebarConnection(profileID: connectionID)
        node.phase = .loaded
        node.databases = [shop, analytics]
        return [connectionID: node]
    }

    // MARK: - Short counts (NAV-1)

    func testShortCountsMatchTheDesignColumn() {
        XCTAssertEqual(ShortCount.text(842), "842")
        XCTAssertEqual(ShortCount.text(4_100), "4.1k")
        XCTAssertEqual(ShortCount.text(12_400), "12.4k")
        XCTAssertEqual(ShortCount.text(88_200), "88.2k")
        XCTAssertEqual(ShortCount.text(210_000), "210k")
        XCTAssertEqual(ShortCount.text(1_000), "1k")
        XCTAssertEqual(ShortCount.text(1_248_003), "1.2M")
        XCTAssertEqual(ShortCount.text(0), "0")
        XCTAssertEqual(ShortCount.text(-1), "—")
        XCTAssertEqual(ShortCount.exact(1_248_003).filter(\.isNumber), "1248003")
    }

    func testByteCountsMatchTheDesignFooter() {
        XCTAssertEqual(ByteCount.text(512), "512 B")
        XCTAssertEqual(ByteCount.text(851_443_712), "812 MB")
        XCTAssertEqual(ByteCount.text(1_331_691_520), "1.24 GB")
        XCTAssertEqual(ByteCount.text(0), "0 B")
    }

    func testRelativeTimeReportsStaleness() {
        let now = Date()
        XCTAssertNil(RelativeTime.text(since: nil, now: now))
        XCTAssertEqual(RelativeTime.text(since: now.addingTimeInterval(-2), now: now), "just now")
        XCTAssertEqual(RelativeTime.text(since: now.addingTimeInterval(-45), now: now), "45 s ago")
        XCTAssertEqual(RelativeTime.text(since: now.addingTimeInterval(-240), now: now), "4 min ago")
        XCTAssertEqual(RelativeTime.text(since: now.addingTimeInterval(-7_200), now: now), "2 h ago")
    }

    // MARK: - Fuzzy filter (NAV-2)

    func testFuzzyFilterMatchesSubsequencesAndReportsHighlightIndices() {
        XCTAssertEqual(FuzzyFilter.match("ordr", in: "orders")?.indices, [0, 1, 2, 4])
        XCTAssertNil(FuzzyFilter.match("ordr", in: "customers"))
        XCTAssertTrue(FuzzyFilter.matches("SHOP", in: "shop"))
        XCTAssertTrue(FuzzyFilter.matches("", in: "anything"))
        XCTAssertNil(FuzzyFilter.match("orders", in: "ord"))

        let prefix = FuzzyFilter.match("ord", in: "orders")
        let scattered = FuzzyFilter.match("ord", in: "no_records")
        XCTAssertGreaterThan(prefix?.score ?? 0, scattered?.score ?? 0, "a prefix match must rank higher")
    }

    func testFilterNarrowsTheTreeAndKeepsMatchingDatabasesOpen() {
        let harness = makeHarness([profile("dev")])
        defer { discard(harness) }
        guard let profile = harness.profiles.profiles.first else { return XCTFail("no profile") }
        let sidebar = harness.model.sidebar
        sidebar.installFixtureTree(shopTree(connectionID: profile.id))
        let key = DatabaseKey(connectionID: profile.id, database: "shop")

        sidebar.filterText = "ordr"
        XCTAssertEqual(sidebar.visibleCollections(for: key).map(\.name), ["orders"])
        XCTAssertEqual(sidebar.visibleDatabases(for: profile.id).map(\.name), ["shop"])
        XCTAssertTrue(sidebar.isEffectivelyExpanded(database: key), "matches are drawn open while filtering")
        XCTAssertFalse(sidebar.highlight("orders").isEmpty)

        // A database-name match keeps all of its collections visible.
        sidebar.filterText = "shop"
        XCTAssertEqual(sidebar.visibleCollections(for: key).count, 4)

        sidebar.filterText = "zzz"
        XCTAssertTrue(sidebar.visibleDatabases(for: profile.id).isEmpty)

        sidebar.clearFilter()
        XCTAssertEqual(sidebar.visibleCollections(for: key).count, 4)
        XCTAssertTrue(sidebar.highlight("orders").isEmpty)
    }

    // MARK: - Tab vocabulary (SHELL-2)

    func testTabTargetNormalisationMakesTabsComparable() {
        let id = UUID()
        let full = TabTarget(connectionID: id, database: "shop", collection: "orders")
        XCTAssertEqual(full.namespace, "shop.orders")
        XCTAssertEqual(full.normalised(for: .overview).collection, nil)
        XCTAssertEqual(full.normalised(for: .monitoring).database, nil)
        XCTAssertTrue(full.isComplete(for: .documents))
        XCTAssertFalse(TabTarget(connectionID: id, database: "shop").isComplete(for: .documents))
        XCTAssertFalse(TabTarget(connectionID: id).isComplete(for: .overview))
        XCTAssertTrue(TabTarget(connectionID: id).isComplete(for: .monitoring))

        let tab = WorkspaceTab(kind: .overview, target: full)
        XCTAssertEqual(tab.title, "shop")
        XCTAssertEqual(tab.subtitle, "Database overview · shop")
        XCTAssertTrue(tab.matches(kind: .overview, target: TabTarget(connectionID: id, database: "shop")))
        XCTAssertFalse(tab.matches(kind: .documents, target: full))
    }

    func testOnlyRegisteredKindsAreOfferableSoNoPlaceholderTabsExist() {
        let installed = TabContentRegistry.registeredKinds
        defer {
            TabContentRegistry.reset()
            for kind in installed { TabContentRegistry.register(kind) { _ in AnyView(EmptyView()) } }
        }
        TabContentRegistry.reset()

        XCTAssertTrue(TabKind.documents.isOfferable, "NAV-3 navigation kinds are always offerable")
        XCTAssertTrue(TabKind.overview.isOfferable)
        XCTAssertFalse(TabKind.schema.isOfferable)
        XCTAssertFalse(TabKind.monitoring.isOfferable)

        TabContentRegistry.register(.schema) { _ in AnyView(Text("schema")) }
        XCTAssertTrue(TabKind.schema.isOfferable)
        XCTAssertTrue(TabContentRegistry.registeredKinds.contains(.schema))
    }

    func testUnregisteredKindsCanNeverBeOpened() {
        let installed = TabContentRegistry.registeredKinds
        defer {
            TabContentRegistry.reset()
            for kind in installed { TabContentRegistry.register(kind) { _ in AnyView(EmptyView()) } }
        }
        TabContentRegistry.reset()

        let harness = makeHarness([profile("dev")])
        defer { discard(harness) }
        guard let profile = harness.profiles.profiles.first else { return XCTFail("no profile") }

        harness.model.openTab(
            kind: .schema,
            target: TabTarget(connectionID: profile.id, database: "shop", collection: "orders")
        )
        XCTAssertTrue(harness.model.tabs.isEmpty, "the shell refuses to create a tab it cannot fill")

        // An incomplete target is refused too — an Overview tab needs a database.
        harness.model.openTab(kind: .overview, target: TabTarget(connectionID: profile.id))
        XCTAssertTrue(harness.model.tabs.isEmpty)
    }

    func testTabsOpenFocusDuplicateAndClose() {
        let harness = makeHarness([profile("dev")])
        defer { discard(harness) }
        guard let profile = harness.profiles.profiles.first else { return XCTFail("no profile") }
        let model = harness.model
        let orders = TabTarget(connectionID: profile.id, database: "shop", collection: "orders")

        model.openTab(kind: .documents, target: orders)
        model.openTab(kind: .documents, target: orders)
        XCTAssertEqual(model.tabs.count, 1, "re-opening the same namespace focuses the existing tab")

        model.openTab(kind: .documents, target: orders, inNewTab: true)
        XCTAssertEqual(model.tabs.count, 2, "⌘-click always opens a second tab")

        for name in ["products", "customers"] {
            model.openTab(
                kind: .documents,
                target: TabTarget(connectionID: profile.id, database: "shop", collection: name)
            )
        }
        XCTAssertEqual(model.tabs.map(\.title), ["orders", "orders", "products", "customers"])

        model.nextTab()
        XCTAssertEqual(model.activeTab?.title, "orders", "next wraps around")
        model.previousTab()
        XCTAssertEqual(model.activeTab?.title, "customers")

        guard let active = model.activeTabID else { return XCTFail("no active tab") }
        model.duplicateTab(id: active)
        XCTAssertEqual(model.tabs.count, 5)

        guard let head = model.tabs.first?.id else { return XCTFail("no head tab") }
        XCTAssertTrue(model.hasTabsToTheRight(of: head))
        model.closeTabsToTheRight(of: head)
        XCTAssertEqual(model.tabs.count, 1, "CTX-4 Close Tabs to the Right")
        XCTAssertEqual(model.activeTabID, head, "focus falls back to a surviving tab")

        model.closeTab(id: head)
        XCTAssertTrue(model.tabs.isEmpty)
        XCTAssertNil(model.activeTabID)

        // With no tab left, ⌘T falls back to the sidebar selection the closed tab synchronised.
        XCTAssertTrue(model.canOpenNewTab)
        model.newTab()
        XCTAssertEqual(model.tabs.count, 1)
        XCTAssertEqual(model.activeTab?.title, "orders")
    }

    func testClosingOthersAndReorderingKeepsTheStripConsistent() {
        let harness = makeHarness([profile("dev")])
        defer { discard(harness) }
        guard let profile = harness.profiles.profiles.first else { return XCTFail("no profile") }
        let model = harness.model
        for name in ["orders", "products", "customers"] {
            model.openTab(
                kind: .documents,
                target: TabTarget(connectionID: profile.id, database: "shop", collection: name)
            )
        }
        guard let last = model.tabs.last?.id, let first = model.tabs.first?.id else {
            return XCTFail("tabs missing")
        }

        model.moveTab(id: last, before: first)
        XCTAssertEqual(model.tabs.map(\.title), ["customers", "orders", "products"])
        model.moveTab(id: last, before: last)
        XCTAssertEqual(model.tabs.map(\.title), ["customers", "orders", "products"], "self-drop is a no-op")

        model.closeOtherTabs(keeping: last)
        XCTAssertEqual(model.tabs.map(\.title), ["customers"])
        XCTAssertEqual(model.activeTabID, last)
        XCTAssertEqual(model.materialisedTabs, [last], "closed tabs release their content")
    }

    func testClickingASidebarRowOpensItsNaturalTab() {
        // Which kinds a sidebar row can open depends on what has registered tab content, so pin
        // it: install every module rather than depending on whichever test class ran first.
        KalkiModules.installAll()
        let harness = makeHarness([profile("dev")])
        defer { discard(harness) }
        guard let profile = harness.profiles.profiles.first else { return XCTFail("no profile") }
        let model = harness.model
        let key = DatabaseKey(connectionID: profile.id, database: "shop")

        model.openTab(for: .database(key))
        XCTAssertEqual(model.activeTab?.kind, .overview, "a database opens Overview")

        model.openTab(for: .collection(key, "orders"))
        XCTAssertEqual(model.activeTab?.kind, .documents, "a collection opens Documents")
        XCTAssertEqual(model.sidebar.selection, .collection(key, "orders"), "selection follows the tab")
        XCTAssertEqual(model.breadcrumb, ["shop", "orders"])

        // A connection row opens Monitoring, which registers its tab content in `installAll()`.
        model.openTab(for: .connection(profile.id))
        XCTAssertEqual(model.activeTab?.kind, .monitoring, "a connection opens Monitoring")
        XCTAssertEqual(model.tabs.count, 3)
    }

    // MARK: - Chrome (SHELL-1/SHELL-3, STATE-6)

    func testStatusBarAndBannersFollowTheSessionState() {
        let harness = makeHarness([profile("prod-ish", environment: .prod, readOnly: true)])
        defer { discard(harness) }
        guard let profile = harness.profiles.profiles.first else { return XCTFail("no profile") }
        let model = harness.model
        model.sidebar.installFixtureTree(shopTree(connectionID: profile.id))
        model.sidebar.selection = .collection(
            DatabaseKey(connectionID: profile.id, database: "shop"),
            "orders"
        )

        model.installFixtureChrome(states: [profile.id: .connected])
        XCTAssertEqual(model.statusConnectionState, .connected)
        XCTAssertEqual(model.statusConnectionText, "Connected · prod-ish")
        XCTAssertNil(model.reconnecting)
        XCTAssertNil(model.connectionError)
        XCTAssertEqual(model.statusContextText, "orders · 1.2M docs · 6 indexes · 1 MB")

        model.installFixtureChrome(states: [profile.id: .reconnecting(attempt: 3)])
        XCTAssertEqual(model.statusConnectionState, .reconnecting)
        XCTAssertEqual(model.reconnecting?.attempt, 3)
        XCTAssertEqual(model.statusConnectionText, "Reconnecting (attempt 3) · prod-ish")

        model.installFixtureChrome(states: [profile.id: .error(.network("refused"))])
        XCTAssertEqual(model.statusConnectionState, .error)
        XCTAssertEqual(model.connectionError?.retryable, true)
        XCTAssertNil(model.reconnecting)

        // STATE-6: coming back from reconnecting posts the "Reconnected" toast exactly once.
        model.installFixtureChrome(states: [profile.id: .reconnecting(attempt: 1)])
        model.installFixtureChrome(states: [profile.id: .connected])
        XCTAssertTrue(
            harness.toasts.toasts.contains { $0.message.contains("Reconnected to prod-ish") },
            "reconnect success is announced"
        )
    }

    func testDatabaseSummaryReadsLikeTheDesignHeader() {
        let harness = makeHarness([profile("dev")])
        defer { discard(harness) }
        guard let profile = harness.profiles.profiles.first else { return XCTFail("no profile") }
        harness.model.sidebar.installFixtureTree(shopTree(connectionID: profile.id))
        let key = DatabaseKey(connectionID: profile.id, database: "shop")
        guard let database = harness.model.sidebar.database(key) else { return XCTFail("no shop") }

        let summary = WorkspaceModel.databaseSummary(database)
        XCTAssertEqual(summary, "shop · 3 collections · 1 view · 1.3M docs · 3 MB data")
    }

    func testToolbarActionsDispatchToTheActiveTabOnly() {
        let harness = makeHarness([profile("dev")])
        defer { discard(harness) }
        guard let profile = harness.profiles.profiles.first else { return XCTFail("no profile") }
        let model = harness.model
        model.openTab(
            kind: .documents,
            target: TabTarget(connectionID: profile.id, database: "shop", collection: "orders")
        )
        guard let tab = model.activeTabID else { return XCTFail("no tab") }

        XCTAssertFalse(model.tabActions.canPerform(.insert, tab: tab), "unclaimed actions stay disabled")
        XCTAssertNil(model.tabActions.statusText(for: tab))

        var inserts = 0
        model.tabActions.register(.insert, for: tab) { inserts += 1 }
        model.tabActions.setStatusText("1–50 of ~1,248,003 · 24 ms", for: tab)
        XCTAssertTrue(model.tabActions.canPerform(.insert, tab: tab))
        model.tabActions.perform(.insert, tab: tab)
        model.tabActions.perform(.export, tab: tab)
        XCTAssertEqual(inserts, 1, "only registered actions fire")
        XCTAssertEqual(model.statusContextText, "1–50 of ~1,248,003 · 24 ms")

        model.closeTab(id: tab)
        XCTAssertFalse(model.tabActions.canPerform(.insert, tab: tab))
        XCTAssertNil(model.tabActions.statusText(for: tab))
    }

    func testTabActionsProtocolDrivesTheChrome() {
        final class FakeContent: TabActions {
            var tabStatusText: String? = "shop.orders · view"
            var performed: [TabAction] = []
            func supportedTabActions() -> Set<TabAction> { [.refresh, .export] }
            func performTabAction(_ action: TabAction) { performed.append(action) }
        }
        let hub = TabActionHub()
        let tab = UUID()
        let content = FakeContent()
        hub.attach(content, to: tab)

        XCTAssertEqual(hub.statusText(for: tab), "shop.orders · view")
        XCTAssertTrue(hub.canPerform(.refresh, tab: tab))
        XCTAssertFalse(hub.canPerform(.insert, tab: tab))
        hub.perform(.refresh, tab: tab)
        hub.perform(.insert, tab: tab)
        XCTAssertEqual(content.performed, [.refresh], "an unsupported action is never delivered")

        content.tabStatusText = nil
        hub.synchronize(tab: tab)
        XCTAssertNil(hub.statusText(for: tab))
        hub.detach(tab: tab)
        XCTAssertFalse(hub.canPerform(.refresh, tab: tab))
    }

    // MARK: - Layout persistence (SET-1)

    func testLayoutSurvivesARelaunchAndDropsDeletedProfiles() throws {
        let harness = makeHarness([profile("dev")])
        defer { discard(harness) }
        guard let profile = harness.profiles.profiles.first else { return XCTFail("no profile") }
        let model = harness.model

        model.openTab(
            kind: .documents,
            target: TabTarget(connectionID: profile.id, database: "shop", collection: "orders")
        )
        model.openTab(kind: .overview, target: TabTarget(connectionID: profile.id, database: "analytics"))
        model.sidebar.expandedConnections.insert(profile.id)
        model.sidebar.expandedDatabases.insert(DatabaseKey(connectionID: profile.id, database: "shop"))
        model.sidebarHidden = true

        try harness.layouts.saveNow(model.layoutSnapshot())
        let reloaded = harness.layouts.load()
        XCTAssertEqual(reloaded.tabs.count, 2)
        XCTAssertEqual(reloaded.version, WorkspaceLayout.currentVersion)
        XCTAssertTrue(reloaded.sidebarHidden)

        let reopened = WorkspaceModel(
            hub: harness.hub,
            profiles: harness.profiles,
            toasts: harness.toasts,
            confirms: harness.confirms,
            layoutStore: harness.layouts
        )
        reopened.restoreLayout(reloaded)
        XCTAssertEqual(reopened.tabs.map(\.title), ["orders", "analytics"])
        XCTAssertEqual(reopened.activeTab?.kind, .overview)
        XCTAssertTrue(reopened.sidebar.isExpanded(connection: profile.id))
        XCTAssertTrue(reopened.sidebarHidden)
        reopened.sidebar.cancelAll()

        // A layout referring to a deleted profile restores nothing rather than a broken tab.
        let pruned = reloaded.pruned(toKnownProfiles: [])
        XCTAssertTrue(pruned.tabs.isEmpty)
        XCTAssertTrue(pruned.expandedConnections.isEmpty)
        XCTAssertNil(pruned.activeTabID)
    }

    func testAnUnreadableLayoutFileIsQuarantinedNotFatal() throws {
        try TestEnv.withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent(WorkspaceStateStore.fileName)
            try Data("{ not json".utf8).write(to: url)
            let store = WorkspaceStateStore(fileURL: url)
            XCTAssertEqual(store.load(), .empty)
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: url.path),
                "the corrupt file is moved aside so the next save starts clean"
            )
        }
    }

    func testRestoreIsIdempotent() throws {
        let harness = makeHarness([profile("dev")])
        defer { discard(harness) }
        guard let profile = harness.profiles.profiles.first else { return XCTFail("no profile") }
        var layout = WorkspaceLayout()
        layout.tabs = [
            WorkspaceTab(
                kind: .documents,
                target: TabTarget(connectionID: profile.id, database: "shop", collection: "orders")
            ),
        ]
        harness.model.restoreLayout(layout)
        harness.model.restoreLayout(layout)
        XCTAssertEqual(harness.model.tabs.count, 1, "a second restore does not duplicate tabs")
        harness.model.sidebar.cancelAll()
    }

    // MARK: - Read-only (CTX-1/2/3 gating)

    func testReadOnlyProfilesCarryTheExplanatoryHelpText() {
        XCTAssertTrue(ConnectionContextMenu.readOnlyHelp.contains("read-only"))
        XCTAssertFalse(TabAction.export.unavailableHelp.isEmpty)
        XCTAssertFalse(TabAction.insert.unavailableHelp.isEmpty)
        for kind in TabKind.allCases {
            XCTAssertFalse(kind.menuTitle.isEmpty)
            XCTAssertFalse(kind.icon.elements.isEmpty, "\(kind) has a glyph that draws nothing")
            XCTAssertFalse(kind.owningModule.isEmpty)
        }
    }

    func testCopyURIRedactsTheirPassword() {
        let harness = makeHarness([
            profile("secret", uri: "mongodb://user:hunter2@127.0.0.1:27017/?authSource=admin"),
        ])
        defer { discard(harness) }
        guard let profile = harness.profiles.profiles.first else { return XCTFail("no profile") }
        harness.model.copyRedactedURI(profile)

        let copied = NSPasteboard.general.string(forType: .string) ?? ""
        XCTAssertFalse(copied.contains("hunter2"), "the password never reaches the pasteboard: \(copied)")
        XCTAssertTrue(copied.contains("127.0.0.1:27017"))
    }

    // MARK: - The registered self-test suite, run for real

    func testWorkspaceSelfTestsPassAgainstTheLiveServers() async throws {
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            WorkspaceSelfTests.cases,
            area: WorkspaceSelfTests.area,
            emit: { lines.append($0) }
        )
        for line in lines { print(line) }
        XCTAssertEqual(report.total, WorkspaceSelfTests.cases.count)
        XCTAssertTrue(report.allPassed, lines.joined(separator: "\n"))
    }

    // MARK: - Smoke steps

    /// The steps the booted app runs (`KALKI_SMOKE=1 swift run Kalki`) once the integrator adds
    /// `WorkspaceSmokeSteps.cases` to the registry. Running them here proves they are real checks
    /// against the live server, not just declarations.
    func testWorkspaceSmokeStepsPass() async throws {
        let installed = AppSceneContent.workspace
        defer { AppSceneContent.workspace = installed }
        for step in WorkspaceSmokeSteps.cases {
            try await step.run()
        }
        XCTAssertNotNil(AppSceneContent.workspace)
    }

    // MARK: - Chrome geometry (visual.html §2.3, §3)

    /// The three chrome bands, measured off a real render rather than asserted from the same
    /// constants the views use — a `.frame(height:)` that something else then pads is exactly
    /// the failure visual.html §2.3 asks us to guard against, and only pixels can catch it.
    ///
    /// It also pins the band *order*: the tab strip is above the toolbar (visual.html §3), so
    /// the breadcrumb sits with the tab it describes. Reverting that order fails here.
    func testChromeBandsMeasureTheirDeclaredHeightsInTheRightOrder() throws {
        let bands = try chromeBands(of: "workspace-frame-loaded")
        try assertChromeGeometry(bands, in: "workspace-frame-loaded")
    }

    /// STATE-3: the failure strip shares the toolbar's fill, so without a rule of its own the two
    /// merge and the toolbar reads as roughly 90 pt. Measuring proves the toolbar keeps its 48
    /// while a banner is showing.
    func testTheConnectionErrorStripDoesNotInflateTheToolbar() throws {
        let bands = try chromeBands(of: "workspace-frame-connection-error")
        try assertChromeGeometry(bands, in: "workspace-frame-connection-error")
    }

    private func assertChromeGeometry(
        _ bands: [ChromeBand],
        in caseName: String,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws {
        let strip = try XCTUnwrap(bands.first, file: file, line: line)
        XCTAssertTrue(
            strip.colour.matches(Theme.tabStripBackground),
            "\(caseName): the tab strip must be the first band in the content column, "
                + "so the toolbar's breadcrumb sits with the tab it describes — found \(strip.colour)",
            file: file, line: line
        )
        XCTAssertEqual(strip.height, Theme.tabStripHeight, accuracy: 0.5,
                       "\(caseName): tab strip", file: file, line: line)

        let toolbar = try XCTUnwrap(bands.dropFirst().first, file: file, line: line)
        XCTAssertTrue(
            toolbar.colour.matches(Theme.toolbarBackground),
            "\(caseName): the toolbar must follow the strip — found \(toolbar.colour)",
            file: file, line: line
        )
        XCTAssertEqual(toolbar.height, Theme.toolbarHeight, accuracy: 0.5,
                       "\(caseName): toolbar — nothing may add padding on top of a fixed height",
                       file: file, line: line)

        let status = try XCTUnwrap(bands.last, file: file, line: line)
        XCTAssertTrue(status.colour.matches(Theme.toolbarBackground), file: file, line: line)
        XCTAssertEqual(status.height, Theme.statusBarHeight, accuracy: 0.5,
                       "\(caseName): status bar", file: file, line: line)
    }

    /// One run of flat colour down a column of the rendered frame.
    private struct ChromeBand {
        let colour: SampleRGB
        /// Points, not pixels — the render is 2x. The flat run plus the one hairline every band
        /// rules itself with (the toolbar and the strip along their bottom edge, the status bar
        /// along its top), which is the height the eye reads.
        let height: CGFloat
    }

    private func chromeBands(of caseName: String) throws -> [ChromeBand] {
        let snapshot = try XCTUnwrap(
            WorkspaceSnapshots.cases.first { $0.name == caseName },
            "no snapshot case named \(caseName)"
        )
        let pixels = try SamplePixels(pngData: SnapshotRunner.renderPNG(snapshot))
        let scale = SnapshotRunner.defaultScale

        // Right of the sidebar and the breadcrumb, left of the toolbar's action buttons: a
        // column that crosses every band and no glyph in any of them.
        let x = Int((Theme.sidebarWidth + Theme.workspaceWidth) / 2 * scale)

        // Collect flat runs, then keep only the ones thick enough to be a band. A hairline or an
        // antialiased glyph edge is at most a point; the shortest real band is the 26 pt status
        // bar, so `gutter` is a safe floor and needs no number of its own.
        var runs: [(colour: SampleRGB, start: Int, end: Int)] = []
        var start = 0
        var colour = pixels.rgb(x: x, y: 0)
        for y in 1..<pixels.height where pixels.rgb(x: x, y: y) != colour {
            runs.append((colour, start, y))
            start = y
            colour = pixels.rgb(x: x, y: y)
        }
        runs.append((colour, start, pixels.height))

        let floor = Int(Theme.gutter * scale)
        return runs
            .filter { $0.end - $0.start >= floor }
            .map {
                ChromeBand(
                    colour: $0.colour,
                    height: CGFloat($0.end - $0.start) / scale + Theme.hairline
                )
            }
    }

    // MARK: - Snapshots

    func testEverySnapshotCaseRendersRealPixels() throws {
        XCTAssertEqual(
            Set(WorkspaceSnapshots.cases.map(\.name)).count,
            WorkspaceSnapshots.cases.count,
            "snapshot names must be unique"
        )
        let directory = KalkiVersions.sourceRoot
            .appendingPathComponent(".artifacts/snapshots", isDirectory: true)
        for snapshot in WorkspaceSnapshots.cases {
            let data = try SnapshotRunner.renderPNG(snapshot)
            let pixels = try SnapshotRunner.inspect(imageData: data)
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name) rendered blank")
            XCTAssertGreaterThan(pixels.distinctColors, 16, "\(snapshot.name) looks empty")
            XCTAssertEqual(pixels.width, Int(snapshot.size.width * SnapshotRunner.defaultScale))
            // Leave the PNGs on disk so the render is reviewable, exactly as
            // `swift run Kalki --snapshot .artifacts/snapshots` writes them.
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(
                to: directory.appendingPathComponent(snapshot.name).appendingPathExtension("png")
            )
        }
    }

    // MARK: - SHELL-4 · landing inside the connection you just opened

    /// Regression: `WorkspaceLaunch.open` publishes the connection through
    /// `SessionHub.activeConnectionID`, but nothing in the workspace read it — so connecting from
    /// the welcome window or the connection manager opened a workspace on an empty tree with
    /// nothing selected, which reads to the user as "it didn't navigate inside".
    func testActiveConnectionSetBeforeTheWindowExistsIsFocusedOnOpen() async throws {
        let seed = WorkspaceSelfTests.profile(name: "dev")
        let harness = makeHarness([seed])
        defer { discard(harness) }
        let profile = try XCTUnwrap(harness.profiles.profiles.first)

        // The welcome window sets this *before* the workspace window (and its model) exists.
        harness.hub.activeConnectionID = profile.id
        let model = WorkspaceModel(
            hub: harness.hub,
            profiles: harness.profiles,
            toasts: harness.toasts,
            confirms: harness.confirms,
            layoutStore: nil
        )
        defer { model.sidebar.cancelAll() }

        XCTAssertEqual(
            model.sidebar.selection?.connectionID,
            profile.id,
            "a workspace opened for an active connection must select it"
        )
        XCTAssertTrue(
            model.sidebar.isExpanded(connection: profile.id),
            "…and expand it, so the window lands inside the connection"
        )
    }

    /// The other direction: a workspace window that is already open must follow when the manager
    /// or the palette opens a different connection.
    func testAlreadyOpenWorkspaceFollowsTheActiveConnection() async throws {
        let harness = makeHarness([
            WorkspaceSelfTests.profile(name: "first"),
            WorkspaceSelfTests.profile(name: "second"),
        ])
        defer { discard(harness) }
        let second = try XCTUnwrap(harness.profiles.profiles.first { $0.name == "second" })

        XCTAssertNil(harness.model.sidebar.selection, "nothing selected before a connection opens")

        // Exactly what WorkspaceLaunch.open does for an existing window.
        WorkspaceLaunch.open(connectionID: second.id, hub: harness.hub)

        // The observer hops through RunLoop.main, so let it drain.
        try await Task.sleep(nanoseconds: 200_000_000)

        XCTAssertEqual(
            harness.model.sidebar.selection?.connectionID,
            second.id,
            "an open workspace must follow the connection the user just opened"
        )
        XCTAssertTrue(harness.model.sidebar.isExpanded(connection: second.id))
    }
}

// MARK: - Pixel sampling

/// One pixel, in the same device-RGB space `SnapshotRunner` measures in.
struct SampleRGB: Equatable, CustomStringConvertible {
    let red: UInt8
    let green: UInt8
    let blue: UInt8

    var description: String { String(format: "#%02X%02X%02X", red, green, blue) }

    /// Device RGB and sRGB agree to within a count or two on this display path, and a fill can
    /// pick up a rounding step on the way through `ImageRenderer`. A band's identity is never in
    /// doubt at this tolerance — the chrome fills are 6 counts apart at their closest
    /// (`#F7F6F5` toolbar against `#F1F0EE` tab strip).
    func matches(_ colour: Color, tolerance: Int = 2) -> Bool {
        guard let expected = SampleRGB(colour) else { return false }
        return abs(Int(red) - Int(expected.red)) <= tolerance
            && abs(Int(green) - Int(expected.green)) <= tolerance
            && abs(Int(blue) - Int(expected.blue)) <= tolerance
    }

    init(red: UInt8, green: UInt8, blue: UInt8) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    init?(_ colour: Color) {
        guard let srgb = NSColor(colour).usingColorSpace(.sRGB) else { return nil }
        self.init(
            red: UInt8((srgb.redComponent * 255).rounded()),
            green: UInt8((srgb.greenComponent * 255).rounded()),
            blue: UInt8((srgb.blueComponent * 255).rounded())
        )
    }
}

/// A decoded snapshot, redrawn into the same RGBA8 buffer `SnapshotRunner.inspect` uses so a
/// sampled colour means the same thing in both places.
struct SamplePixels {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    enum Failure: Error { case notDecodable, noContext }

    init(pngData: Data) throws {
        guard let source = CGImageSourceCreateWithData(pngData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw Failure.notDecodable
        }
        width = image.width
        height = image.height
        bytes = try Self.redraw(image, width: width, height: height)
    }

    private static func redraw(_ image: CGImage, width: Int, height: Int) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: width * 4 * height)
        try buffer.withUnsafeMutableBytes { raw -> Void in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                throw Failure.noContext
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return buffer
    }

    /// `y` counts down from the top of the image, the way the layout does.
    func rgb(x: Int, y: Int) -> SampleRGB {
        let offset = y * width * 4 + x * 4
        return SampleRGB(red: bytes[offset], green: bytes[offset + 1], blue: bytes[offset + 2])
    }
}
