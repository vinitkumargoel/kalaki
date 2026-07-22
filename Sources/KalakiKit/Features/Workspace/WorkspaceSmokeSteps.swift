import AppKit
import Foundation

/// Smoke coverage for the workspace shell inside the *booted* app
/// (`KALAKI_SMOKE=1 swift run Kalaki`): the module is installed into the scene seam, tab routing
/// works in the running process, and the sidebar really reaches the live dev server.
///
/// Register with `+ WorkspaceSmokeSteps.cases` in `Support/Registry.swift`.
enum WorkspaceSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "workspace/module-installed") {
                // Idempotent; this is the app's own installation hook, so the step checks the
                // wiring the running app uses rather than a private shortcut.
                KalakiModules.installAll()
                try expect(
                    AppSceneContent.workspace != nil,
                    "AppSceneContent.workspace is nil — KalakiModules.installAll() never ran"
                )
            },

            SmokeStep(name: "workspace/tab-routing-works-in-the-booted-app") {
                let harness = WorkspaceSelfTests.makeHarness(
                    profiles: [WorkspaceSelfTests.profile(name: "smoke")]
                )
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")
                let model = harness.model

                let orders = TabTarget(
                    connectionID: profile.id,
                    database: DevServers.Seeded.shop,
                    collection: DevServers.Seeded.ordersCollection
                )
                model.openTab(kind: .documents, target: orders)
                model.openTab(kind: .documents, target: orders)
                try expectEqual(model.tabs.count, 1, "opening the same namespace twice focuses one tab")
                try expectEqual(model.breadcrumb, ["shop", "orders"], "toolbar breadcrumb")

                let tabID = try expectUnwrap(model.activeTabID, "active tab")
                model.closeTab(id: tabID)
                try expectEqual(model.tabs.count, 0, "⌘W closed the tab")
            },

            SmokeStep(name: "workspace/sidebar-reads-the-live-server") {
                let harness = WorkspaceSelfTests.makeHarness(
                    profiles: [WorkspaceSelfTests.profile(name: "smoke")]
                )
                defer { Task { await harness.tearDown() } }
                let profile = try expectUnwrap(harness.profiles.profiles.first, "seeded profile")

                harness.sidebar.expand(profile: profile)
                try await WorkspaceSelfTests.wait("live databases", seconds: 30) {
                    harness.sidebar.node(profile.id).phase == .loaded
                }
                let names = harness.sidebar.node(profile.id).databases.map(\.name)
                try expect(
                    names.contains(DevServers.Seeded.shop),
                    "listDatabases did not include \(DevServers.Seeded.shop); got \(names)"
                )
                try expect(
                    harness.model.state(of: profile.id).isConnected,
                    "the sidebar connected on demand"
                )
            },
        ]
    }
}
