import Foundation
import SwiftUI

/// Cross-feature self-tests owned by the wave integrator.
///
///     swift run Kalaki --selftest integration
///
/// Each feature area proves its own screen; these cases prove the **seams between them** — the
/// journey a user actually takes (welcome → new connection → test → save → connect → workspace),
/// the module-installation hook that fills every window, and the fact that a settings change
/// reaches already-open windows with no restart.
///
/// Everything runs against the live dev servers through the real view models, over throwaway
/// stores, so no case touches the user's `connections.json`, Keychain or preferences.
enum IntegrationSelfTests {

    static let area = "integration"

    static var cases: [SelfTestCase] {
        [
            endToEndJourneyCase,
            moduleInstallationCase,
            liveSettingsCase,
        ]
    }

    // MARK: - Harness

    /// Secrets that live and die with one case.
    private struct EphemeralSecretsBackend: SecretsBackend {
        final class Box: @unchecked Sendable { var values: [String: String] = [:] }
        let box = Box()
        func set(_ secret: String, for key: String) throws { box.values[key] = secret }
        func secret(for key: String) throws -> String? { box.values[key] }
        func delete(for key: String) throws { box.values[key] = nil }
        @discardableResult func deleteAll() -> Bool { box.values.removeAll(); return true }
        func keys() -> [String] { Array(box.values.keys) }
    }

    /// Records what the welcome window handed to the workspace.
    private final class LaunchRecorder: @unchecked Sendable {
        var openedIDs: [UUID] = []
        var dismissCount = 0
    }

    @MainActor
    private static func wait(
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

    // MARK: - The journey

    /// Welcome → ＋ New Connection (pasted URI) → Test Connection → Save → Connect → workspace
    /// window opens on the real `shop` / `analytics` / `logs` / `playground` tree with live counts.
    private static var endToEndJourneyCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "welcome-new-connection-test-save-connect-workspace") {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("kalaki-integration-\(UUID().uuidString)", isDirectory: true)
            let profiles = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            let secrets = SecretsStore(backend: EphemeralSecretsBackend())
            let toasts = ToastCenter()
            toasts.autoDismissSeconds = 3_600
            let confirms = ConfirmCenter()
            confirms.prodDelaySeconds = 0
            let hub = SessionHub()
            let layouts = WorkspaceStateStore(
                fileURL: directory.appendingPathComponent(WorkspaceStateStore.fileName)
            )
            defer {
                Task { @MainActor in
                    await hub.closeAll()
                    try? FileManager.default.removeItem(at: directory)
                }
            }

            // 1. Welcome starts empty — nothing has ever been connected from this store.
            let welcome = WelcomeViewModel(
                profiles: profiles,
                secrets: secrets,
                hub: hub,
                toasts: toasts
            )
            let launches = LaunchRecorder()
            welcome.openWorkspace = { launches.openedIDs.append($0) }
            welcome.dismissWelcome = { launches.dismissCount += 1 }
            try expect(welcome.isEmpty, "a fresh store shows the welcome empty state (STATE-1)")

            // 2. "＋ New Connection" with a pasted connection string opens the editor pre-filled.
            let editor = ConnectionEditViewModel(
                request: ConnectionEditRequest(profile: nil, prefilledURI: DevServers.standalone),
                profiles: profiles,
                secrets: secrets,
                toasts: toasts,
                confirms: confirms
            )
            editor.binding(\.name).wrappedValue = "integration-dev"
            try expect(
                editor.connectionStringError == nil,
                "the pasted URI parsed: \(String(describing: editor.connectionStringError))"
            )
            try expectEqual(
                editor.form.hostRows.first?.host, "127.0.0.1",
                "host parsed out of the pasted string"
            )

            // 3. Test Connection reaches the live server.
            try expect(editor.canTest, "Test Connection is enabled for a valid form")
            editor.runTest()
            try await wait("the connection test to finish", seconds: 45) {
                if case .testing = editor.test { return false }
                if case .idle = editor.test { return false }
                return true
            }
            guard case .success(let success) = editor.test else {
                throw SelfTestFailure("connection test did not succeed: \(editor.test)")
            }
            try expect(!success.version.isEmpty, "the success pill names a real server version")

            // 4. Save writes the profile (and no password, because there is none).
            try expect(editor.canSave, "Save is enabled once the form is valid")
            try expect(editor.save(), "save() reported failure")
            let saved = try expectUnwrap(
                profiles.profiles.first(where: { $0.name == "integration-dev" }),
                "the saved profile in the store"
            )
            try expect(
                !saved.uriString.contains("@"),
                "the stored URI carries no credentials: \(saved.uriString)"
            )

            // 5. Connect from the welcome window: the session opens, the row is touched, and the
            //    workspace is handed the connection id while the welcome window closes (CONN-2).
            welcome.refresh()
            let connected = await welcome.performConnect(saved)
            try expect(connected, "welcome connect failed: \(String(describing: welcome.phases[saved.id]))")
            try expectEqual(launches.openedIDs, [saved.id], "workspace launched for the new connection")
            try expect(launches.dismissCount == 1, "the welcome window closed once the workspace opened")
            try expect(
                welcome.recents.contains(where: { $0.id == saved.id }),
                "the connection is now in RECENT"
            )

            // 6. The workspace window binds to that same connection and shows the live tree.
            let workspace = WorkspaceModel(
                hub: hub,
                profiles: profiles,
                toasts: toasts,
                confirms: confirms,
                layoutStore: layouts
            )
            let sidebar = workspace.sidebar
            sidebar.expand(profile: saved)
            try await wait("the database list") { sidebar.node(saved.id).phase == .loaded }
            let databases = sidebar.node(saved.id).databases.map(\.name)
            for expected in [
                DevServers.Seeded.shop, DevServers.Seeded.analytics,
                DevServers.Seeded.logs, DevServers.Seeded.playground,
            ] {
                try expect(databases.contains(expected), "tree contains \(expected); got \(databases)")
            }

            let key = DatabaseKey(connectionID: saved.id, database: DevServers.Seeded.shop)
            sidebar.expand(database: key)
            try await wait("shop's collections") { sidebar.database(key)?.phase == .loaded }
            let collections = try expectUnwrap(sidebar.database(key)?.collections, "shop collections")
            let orders = try expectUnwrap(
                collections.first { $0.name == DevServers.Seeded.ordersCollection },
                "shop.orders"
            )
            let stats = try expectUnwrap(orders.stats, "live $collStats for shop.orders")
            try expect(
                stats.documentCount >= Int64(DevServers.Seeded.ordersMinimumCount),
                "orders count \(stats.documentCount) is a real count"
            )

            // 7. Opening the collection makes a tab, exactly as clicking it does (NAV-3).
            workspace.openTab(
                kind: .documents,
                target: TabTarget(
                    connectionID: saved.id,
                    database: DevServers.Seeded.shop,
                    collection: DevServers.Seeded.ordersCollection
                )
            )
            try expectEqual(workspace.breadcrumb, ["shop", "orders"], "toolbar breadcrumb")
            try expect(workspace.state(of: saved.id).isConnected, "the session stayed connected")

            sidebar.cancelAll()
        }
    }

    // MARK: - Module installation

    /// The hook the app calls before its first scene body: every window gets its real content,
    /// and the app-wide commands the feature modules own are registered.
    private static var moduleInstallationCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "module-installation-fills-every-window") {
            KalakiModules.installAll()

            try expect(AppSceneContent.welcome?() != nil, "welcome window content")
            try expect(AppSceneContent.connections?() != nil, "connections window content")
            try expect(AppSceneContent.workspace?() != nil, "workspace window content")

            try expect(
                ConnectionEditorLaunch.isAvailable,
                "the connection editor seam is unresolved, so ＋ New would be dead"
            )
            try expect(
                AppActions.shared.canPerform(.newConnection),
                "File ▸ New Connection… is not registered"
            )
            try expect(
                AppActions.shared.canPerform(.settings),
                "Kalaki ▸ Settings… (⌘,) is not registered"
            )

            // The workspace's own fallbacks now point at the real editor rather than the manager.
            try expect(WorkspaceIntegration.editConnection != nil, "workspace edit-connection hook")
            try expect(WorkspaceIntegration.newConnection != nil, "workspace new-connection hook")

            // Every menu binding still has exactly one owner (no duplicate ⌘N after wiring).
            let bound = Shortcuts.all.filter(\.menuBound)
            var seen: Set<String> = []
            for shortcut in bound {
                let key = "\(shortcut.modifiers.rawValue)-\(shortcut.character)"
                try expect(seen.insert(key).inserted, "two commands share \(shortcut.display)")
            }
        }
    }

    // MARK: - Live settings

    /// SET-2 must reach windows that are already open — the bridge subscribes, it does not poll
    /// and it does not need a relaunch.
    private static var liveSettingsCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "settings-changes-reach-open-windows-live") {
            let store = SettingsStore(defaults: InMemoryDefaults())
            defer {
                AppearanceBridge.stop()
                ThemeSettings.resetToDefaults()
                AppearanceBridge.start()
            }

            AppearanceBridge.start(settings: store)
            let evergreen = Theme.accent
            try expectEqual(ThemeSettings.accent, .evergreen, "accent starts at the shipped default")
            try expectEqual(Theme.rowHeight, 28, "standard density row height")

            // No explicit `apply` — this is the subscription an open window relies on.
            store.accentColor = .plum
            store.rowDensity = .compact
            try await wait("the appearance bridge to publish") { ThemeSettings.accent == .plum }

            try expect(Theme.accent != evergreen, "Theme.accent did not retint")
            try expectEqual(Theme.rowHeight, 24, "compact density reached Theme without a restart")
        }
    }
}
