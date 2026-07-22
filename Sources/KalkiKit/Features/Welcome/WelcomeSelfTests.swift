import Foundation

/// End-to-end proof that the welcome window works against the live servers, driven through the
/// real ``WelcomeViewModel`` — no view stubs, no fake sessions.
///
/// Run with `swift run Kalki --selftest welcome`.
/// Register with `+ WelcomeSelfTests.cases` in `Support/Registry.swift`.
enum WelcomeSelfTests {

    static let area = "welcome"

    static var cases: [SelfTestCase] {
        [
            connectsAndOpensWorkspaceCase,
            keyboardFlowConnectsCase,
            refusedServerClassifiesCase,
            authFailureClassifiesCase,
            cancelLeavesNoSpinnerCase,
            recentsComeFromStoreCase,
            pasteAndImportCase,
        ]
    }

    // MARK: - Harness plumbing

    /// A welcome model over a throwaway store, so a self-test never touches the user's
    /// `connections.json` or the real Keychain.
    private struct Harness {
        let model: WelcomeViewModel
        let hub: SessionHub
        let directory: URL
        /// Connection ids handed to the (stubbed) workspace opener.
        let opened: Recorder

        final class Recorder: @unchecked Sendable {
            var openedIDs: [UUID] = []
            var dismissCount = 0
        }
    }

    private struct EphemeralSecretsBackend: SecretsBackend {
        final class Box: @unchecked Sendable { var values: [String: String] = [:] }
        let box = Box()
        func set(_ secret: String, for key: String) throws { box.values[key] = secret }
        func secret(for key: String) throws -> String? { box.values[key] }
        func delete(for key: String) throws { box.values[key] = nil }
        @discardableResult func deleteAll() -> Bool { box.values.removeAll(); return true }
        func keys() -> [String] { Array(box.values.keys) }
    }

    @MainActor
    private static func makeHarness(_ profiles: [ConnectionProfile]) -> Harness {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalki-welcome-selftest-\(UUID().uuidString)", isDirectory: true)
        let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
        for profile in profiles { store.upsert(profile) }

        let hub = SessionHub()
        let model = WelcomeViewModel(
            profiles: store,
            secrets: SecretsStore(backend: EphemeralSecretsBackend()),
            hub: hub,
            toasts: ToastCenter()
        )
        let recorder = Harness.Recorder()
        model.openWorkspace = { id in recorder.openedIDs.append(id) }
        model.dismissWelcome = { recorder.dismissCount += 1 }
        return Harness(model: model, hub: hub, directory: directory, opened: recorder)
    }

    /// Best-effort teardown: closes every live session this case opened and deletes its
    /// temporary store. Scheduled on the main actor so a case body can `defer` it.
    @MainActor
    private static func tearDown(_ harness: Harness) {
        let hub = harness.hub
        let directory = harness.directory
        harness.model.cancelAllConnects()
        Task { @MainActor in
            await hub.closeAll()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    private static func profile(
        name: String,
        uri: String,
        environment: ConnectionEnvironment = .dev,
        lastUsedAt: Date = Date()
    ) -> ConnectionProfile {
        ConnectionProfile(
            name: name,
            environment: environment,
            uriString: uri,
            lastUsedAt: lastUsedAt
        )
    }

    // MARK: - Cases

    /// The happy path: a recent row connects to the seeded dev server, the profile is touched,
    /// a workspace window is asked for, and the welcome window dismisses itself (CONN-2).
    private static var connectsAndOpensWorkspaceCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "connect-recent-opens-live-workspace") {
            let seed = profile(
                name: "local-dev",
                uri: DevServers.standalone(database: DevServers.Seeded.shop),
                lastUsedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
            let harness = makeHarness([seed])
            defer { tearDown(harness) }

            try expectEqual(harness.model.recents.count, 1, "recent rows")
            try expectEqual(harness.model.selectedID, seed.id, "first row selected")

            let connected = await harness.model.performConnect(seed)
            try expect(connected, "connect failed: \(String(describing: harness.model.phase(for: seed.id)))")
            try expectEqual(harness.model.phase(for: seed.id), .idle, "row phase after success")

            // The session is real and usable.
            let session = try expectUnwrap(harness.hub.session(id: seed.id), "session in hub")
            try expect(harness.hub.state(id: seed.id).isConnected, "hub state is not connected")
            let databases = try await session.listDatabases()
            try expect(
                databases.contains { $0.name == DevServers.Seeded.shop },
                "live listDatabases did not include shop: \(databases.map(\.name))"
            )

            // The window handed off and closed (CONN-2).
            try expectEqual(harness.opened.openedIDs, [seed.id], "workspace opened for the profile")
            try expectEqual(harness.opened.dismissCount, 1, "welcome dismissals")
            try expectEqual(harness.hub.activeConnectionID, seed.id, "active connection")

            // lastUsedAt was advanced, so the row rises to the top of RECENT next launch.
            let stored = try expectUnwrap(harness.model.profiles.profile(id: seed.id), "stored profile")
            let touched = try expectUnwrap(stored.lastUsedAt, "lastUsedAt")
            try expect(
                touched.timeIntervalSince1970 > 1_700_000_000,
                "lastUsedAt was not advanced (\(touched))"
            )
        }
    }

    /// Keyboard-only flow: ↓ moves the selection, ↩ connects that row (KEY).
    private static var keyboardFlowConnectsCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "keyboard-down-then-return-connects") {
            let older = profile(
                name: "rs0-staging",
                uri: DevServers.replicaSet,
                environment: .staging,
                lastUsedAt: Date().addingTimeInterval(-86_400)
            )
            let newer = profile(
                name: "local-dev",
                uri: DevServers.standalone,
                lastUsedAt: Date()
            )
            let harness = makeHarness([older, newer])
            defer { tearDown(harness) }

            try expectEqual(harness.model.recents.map(\.name), ["local-dev", "rs0-staging"], "row order")
            try expectEqual(harness.model.selectedID, newer.id, "initial selection")

            harness.model.moveSelection(by: 1)
            try expectEqual(harness.model.selectedID, older.id, "selection after ↓")
            harness.model.moveSelection(by: 1)
            try expectEqual(harness.model.selectedID, older.id, "selection clamps at the last row")

            // ↩ — the same call the Connect button and the Return shortcut make.
            let target = try expectUnwrap(harness.model.selectedProfile, "selected profile")
            let connected = await harness.model.performConnect(target)
            try expect(connected, "connect failed: \(String(describing: harness.model.phase(for: target.id)))")

            let session = try expectUnwrap(harness.hub.session(id: older.id), "session")
            let info = try await session.serverInfo()
            try expectEqual(info.setName, "rs0", "replica set name reported by the live server")
            try expectEqual(harness.opened.openedIDs, [older.id], "workspace opened for the selected row")
        }
    }

    /// Failure path: a stopped/absent server produces a network error on the row (CONN-5,
    /// STATE-3) and never opens a workspace.
    private static var refusedServerClassifiesCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "refused-server-shows-network-error-chip") {
            let dead = profile(name: "dead-server", uri: DevServers.refused)
            let harness = makeHarness([dead])
            defer { tearDown(harness) }

            let connected = await harness.model.performConnect(dead)
            try expect(!connected, "connecting to \(DevServers.refused) unexpectedly succeeded")

            let error = try expectUnwrap(harness.model.phase(for: dead.id).error, "row error")
            guard case .network = error else {
                throw SelfTestFailure("expected .network, got \(error) (\(error.headline))")
            }
            try expectEqual(error.headline, "Network unreachable", "chip headline")
            try expect(error.isRetryable, "a network failure must offer Retry")
            try expect(harness.opened.openedIDs.isEmpty, "a failed connection must not open a workspace")
            try expectEqual(harness.opened.dismissCount, 0, "a failed connection must not close welcome")

            // The popover's Dismiss clears the chip.
            harness.model.clearError(dead.id)
            try expectEqual(harness.model.phase(for: dead.id), .idle, "phase after dismissing the chip")
        }
    }

    /// The auth-enforcing server with no credentials must classify as auth, not network — the
    /// distinct copy CONN-5 requires.
    private static var authFailureClassifiesCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "missing-credentials-shows-auth-error-chip") {
            let locked = profile(name: "auth-server", uri: DevServers.authMissingCredentials, environment: .prod)
            let harness = makeHarness([locked])
            defer { tearDown(harness) }

            let connected = await harness.model.performConnect(locked)
            try expect(!connected, "connecting without credentials unexpectedly succeeded")

            let error = try expectUnwrap(harness.model.phase(for: locked.id).error, "row error")
            guard case .auth = error else {
                throw SelfTestFailure("expected .auth, got \(error) (\(error.headline))")
            }
            try expectEqual(error.headline, "Authentication failed", "chip headline")
            try expect(!error.isRetryable, "an auth failure must not offer a bare Retry")
        }
    }

    /// Esc during a connection leaves the row idle rather than spinning forever, and no session
    /// is left half-open (NFR-3).
    private static var cancelLeavesNoSpinnerCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "cancelling-a-connect-clears-the-spinner") {
            let slow = profile(name: "black-hole", uri: DevServers.timingOut)
            let harness = makeHarness([slow])
            defer { tearDown(harness) }

            harness.model.connect(slow)
            try expectEqual(harness.model.phase(for: slow.id), .connecting, "phase while connecting")
            try expect(harness.model.isConnecting, "isConnecting must be true while a row spins")

            harness.model.cancelConnect(slow.id)
            try expectEqual(harness.model.phase(for: slow.id), .idle, "phase after cancel")
            try expect(!harness.model.isConnecting, "isConnecting must clear after cancel")
            try expect(harness.opened.openedIDs.isEmpty, "cancel must not open a workspace")
        }
    }

    /// RECENT is real persisted state: profiles saved to disk, reloaded, ordered by lastUsedAt
    /// and capped at five (CONN-2).
    private static var recentsComeFromStoreCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "recents-are-persisted-state") {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("kalki-welcome-selftest-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            for index in 0..<7 {
                store.upsert(
                    profile(
                        name: "conn-\(index)",
                        uri: DevServers.standalone,
                        lastUsedAt: Date().addingTimeInterval(-Double(index) * 3600)
                    )
                )
            }
            // A profile that has never been connected to still belongs in RECENT, ranked by when
            // it was created — otherwise adding your first connection leaves the window insisting
            // you have none, with no way to reach the one you just made.
            store.upsert(
                ConnectionProfile(name: "never-used", uriString: DevServers.standalone, lastUsedAt: nil)
            )

            // A second store over the same directory reads what was written — nothing in memory.
            let reloaded = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            let model = WelcomeViewModel(
                profiles: reloaded,
                secrets: SecretsStore(backend: EphemeralSecretsBackend()),
                hub: SessionHub(),
                toasts: ToastCenter()
            )

            try expectEqual(model.recents.count, 5, "RECENT is capped at five")
            // "never-used" was created just now, so it is the most recent thing the user did;
            // conn-0…conn-3 follow on lastUsedAt, and conn-4…conn-6 fall off the five-row cap.
            try expectEqual(
                model.recents.map(\.name),
                ["never-used", "conn-0", "conn-1", "conn-2", "conn-3"],
                "RECENT order (newest first)"
            )
            try expect(!model.isEmpty, "the empty state must not show when profiles exist")

            // Connecting one of them republishes the list through the store's publisher.
            let last = try expectUnwrap(model.recents.last, "last row")
            reloaded.touch(id: last.id, at: Date().addingTimeInterval(60))
            try expectEqual(model.recents.first?.id, last.id, "touched profile rises to the top")
        }
    }

    /// The 2b actions: a pasted URI reaches the editor, junk shakes with an inline error, and a
    /// Kalki export really imports (CONN-2, IMPEX-4).
    private static var pasteAndImportCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "paste-and-import-populate-the-window") {
            let harness = makeHarness([])
            defer { tearDown(harness) }
            try expect(harness.model.isEmpty, "a fresh store must render the empty state")

            // Paste — the editor seam receives the parsed URI.
            let previousProvider = ConnectionEditorLaunch.provider
            defer { ConnectionEditorLaunch.provider = previousProvider }
            final class Box: @unchecked Sendable { var requests: [ConnectionEditorRequest] = [] }
            let box = Box()
            ConnectionEditorLaunch.provider = { box.requests.append($0) }

            try expect(
                harness.model.handlePasted(DevServers.authRoot),
                "a valid URI must be accepted, got error: \(harness.model.pasteError ?? "none")"
            )
            try expectEqual(
                box.requests,
                [.new(prefilledURI: DevServers.authRoot)],
                "editor request"
            )
            try expect(harness.model.pasteError == nil, "a good paste must clear the inline error")

            let shakesBefore = harness.model.shakeToken
            try expect(!harness.model.handlePasted("http://example.com"), "junk must be rejected")
            try expect(harness.model.pasteError != nil, "junk must produce an inline error")
            try expectEqual(harness.model.shakeToken, shakesBefore + 1, "shake token")
            try expectEqual(box.requests.count, 1, "junk must not open the editor")

            // Import — a real export file written by the real exporter.
            let exportDirectory = harness.directory.appendingPathComponent("export", isDirectory: true)
            try FileManager.default.createDirectory(at: exportDirectory, withIntermediateDirectories: true)
            let exportURL = exportDirectory.appendingPathComponent("kalki-connections.json")

            let source = ProfilesStore(
                directory: exportDirectory.appendingPathComponent("source", isDirectory: true),
                purgesKeychainOnRemove: false
            )
            source.upsert(profile(name: "imported-dev", uri: DevServers.standalone))
            source.upsert(profile(name: "imported-rs", uri: DevServers.replicaSet, environment: .staging))
            try source.export(ids: [], to: exportURL)

            let imported = harness.model.importProfiles(from: exportURL)
            try expectEqual(imported, 2, "imported profile count")
            try expectEqual(harness.model.recents.count, 2, "RECENT after import")
            try expect(!harness.model.isEmpty, "the window must leave the empty state after import")

            // And the imported rows connect for real.
            let dev = try expectUnwrap(
                harness.model.recents.first { $0.name == "imported-dev" },
                "imported-dev row"
            )
            let connected = await harness.model.performConnect(dev)
            try expect(connected, "imported profile failed to connect: \(String(describing: harness.model.phase(for: dev.id)))")
        }
    }
}
