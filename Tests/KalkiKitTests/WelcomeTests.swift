import Foundation
import XCTest

@testable import KalkiKit

/// T10 — welcome window (design 2a / 2b · CONN-2, STATE-1, KEY).
///
/// Unit coverage for the pure logic, then the real self-test suite executed against the live
/// servers so `swift test --filter Welcome` proves the same things `--selftest welcome` does.
@MainActor
final class WelcomeTests: XCTestCase {

    // MARK: - Helpers

    private struct EphemeralSecretsBackend: SecretsBackend {
        final class Box: @unchecked Sendable { var values: [String: String] = [:] }
        let box = Box()
        func set(_ secret: String, for key: String) throws { box.values[key] = secret }
        func secret(for key: String) throws -> String? { box.values[key] }
        func delete(for key: String) throws { box.values[key] = nil }
        @discardableResult func deleteAll() -> Bool { box.values.removeAll(); return true }
        func keys() -> [String] { Array(box.values.keys) }
    }

    private func makeModel(
        in directory: URL,
        profiles: [ConnectionProfile] = []
    ) -> WelcomeViewModel {
        let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
        for profile in profiles { store.upsert(profile) }
        return WelcomeViewModel(
            profiles: store,
            secrets: SecretsStore(backend: EphemeralSecretsBackend()),
            hub: SessionHub(),
            toasts: ToastCenter()
        )
    }

    private func profile(
        _ name: String,
        uri: String = DevServers.standalone,
        environment: ConnectionEnvironment = .dev,
        readOnly: Bool = false,
        lastUsedAt: Date?
    ) -> ConnectionProfile {
        ConnectionProfile(
            name: name,
            environment: environment,
            isReadOnly: readOnly,
            uriString: uri,
            lastUsedAt: lastUsedAt
        )
    }

    // MARK: - Recents (CONN-2)

    func testRecentsAreOrderedByLastUsedAndCappedAtFive() {
        let now = Date()
        let rows = (0..<7).map { index in
            profile("conn-\(index)", lastUsedAt: now.addingTimeInterval(-Double(index) * 60))
        }

        let recents = WelcomeViewModel.recents(from: rows)

        XCTAssertEqual(recents.count, 5)
        XCTAssertEqual(recents.map(\.name), ["conn-0", "conn-1", "conn-2", "conn-3", "conn-4"])
    }

    /// A connection you just added has no `lastUsedAt` — nothing sets it until you open the
    /// connection, and the only place to open one is this list. It must therefore rank by
    /// `createdAt` and sort to the top, or adding your first connection leaves the window still
    /// claiming you have none.
    func testANeverUsedProfileStillAppearsAndSortsByCreatedAt() {
        let now = Date()
        let used = profile("used-an-hour-ago", lastUsedAt: now.addingTimeInterval(-3_600))
        var justAdded = profile("just-added", lastUsedAt: nil)
        justAdded.createdAt = now

        let recents = WelcomeViewModel.recents(from: [used, justAdded])

        XCTAssertEqual(recents.map(\.name), ["just-added", "used-an-hour-ago"])
    }

    func testStoreChangesRepublishToTheWindow() {
        TestEnv.withTemporaryDirectory { directory in
            let model = makeModel(in: directory)
            XCTAssertTrue(model.isEmpty)

            let saved = profile("local-dev", lastUsedAt: Date())
            model.profiles.upsert(saved)

            XCTAssertFalse(model.isEmpty)
            XCTAssertEqual(model.recents.map(\.id), [saved.id])
            XCTAssertEqual(model.selectedID, saved.id, "the first row is selected by default")

            model.profiles.remove(id: saved.id)
            XCTAssertTrue(model.isEmpty)
            XCTAssertNil(model.selectedID)
        }
    }

    func testPhasesAreDroppedWhenAProfileDisappears() {
        TestEnv.withTemporaryDirectory { directory in
            let gone = profile("gone", lastUsedAt: Date())
            let model = makeModel(in: directory, profiles: [gone])
            model.setPhase(.failed(.timeout), for: gone.id)
            XCTAssertNotNil(model.phase(for: gone.id).error)

            model.profiles.remove(id: gone.id)
            XCTAssertEqual(model.phase(for: gone.id), .idle)
        }
    }

    // MARK: - Keyboard selection (KEY)

    func testSelectionMovesAndClamps() {
        TestEnv.withTemporaryDirectory { directory in
            let now = Date()
            let rows = (0..<3).map { index in
                profile("conn-\(index)", lastUsedAt: now.addingTimeInterval(-Double(index) * 60))
            }
            let model = makeModel(in: directory, profiles: rows)

            XCTAssertEqual(model.selectedID, rows[0].id)
            model.moveSelection(by: -1)
            XCTAssertEqual(model.selectedID, rows[0].id, "clamps at the top")
            model.moveSelection(by: 1)
            XCTAssertEqual(model.selectedID, rows[1].id)
            model.moveSelection(by: 1)
            model.moveSelection(by: 1)
            XCTAssertEqual(model.selectedID, rows[2].id, "clamps at the bottom")
            XCTAssertEqual(model.selectedProfile?.name, "conn-2")
        }
    }

    // MARK: - Paste (CONN-2 empty state)

    func testPasteAcceptsAConnectionStringAndRejectsJunk() {
        TestEnv.withTemporaryDirectory { directory in
            let model = makeModel(in: directory)

            var requests: [ConnectionEditorRequest] = []
            let previous = ConnectionEditorLaunch.provider
            ConnectionEditorLaunch.provider = { requests.append($0) }
            defer { ConnectionEditorLaunch.provider = previous }

            model.pasteboardText = { "  mongodb://127.0.0.1:27017/shop?replicaSet=rs0  " }
            XCTAssertTrue(model.pasteConnectionString())
            XCTAssertEqual(requests, [.new(prefilledURI: "mongodb://127.0.0.1:27017/shop?replicaSet=rs0")])
            XCTAssertNil(model.pasteError)

            let shakes = model.shakeToken
            model.pasteboardText = { "select * from orders" }
            XCTAssertFalse(model.pasteConnectionString())
            XCTAssertNotNil(model.pasteError)
            XCTAssertEqual(model.shakeToken, shakes + 1, "the button shakes on a bad paste")
            XCTAssertEqual(requests.count, 1, "junk must not reach the editor")

            model.pasteboardText = { nil }
            XCTAssertFalse(model.pasteConnectionString())
            XCTAssertEqual(model.pasteError, "The clipboard is empty.")

            model.clearPasteError()
            XCTAssertNil(model.pasteError)
        }
    }

    func testPasteReportsWhenNoEditorIsInstalled() {
        TestEnv.withTemporaryDirectory { directory in
            let model = makeModel(in: directory)
            let previous = ConnectionEditorLaunch.provider
            ConnectionEditorLaunch.provider = nil
            AppActions.shared.unregister(.newConnection)
            defer { ConnectionEditorLaunch.provider = previous }

            XCTAssertFalse(ConnectionEditorLaunch.isAvailable)
            XCTAssertFalse(model.handlePasted(DevServers.standalone))
            XCTAssertEqual(model.pasteError, ConnectionEditorLaunch.unavailableHelp)
        }
    }

    func testNewConnectionFallsBackToTheRegisteredCommand() throws {
        let previous = ConnectionEditorLaunch.provider
        ConnectionEditorLaunch.provider = nil
        defer {
            ConnectionEditorLaunch.provider = previous
            AppActions.shared.unregister(.newConnection)
        }

        var opened = 0
        AppActions.shared.register(.newConnection) { opened += 1 }
        XCTAssertTrue(ConnectionEditorLaunch.isAvailable)
        XCTAssertTrue(ConnectionEditorLaunch.present(.new(prefilledURI: nil)))
        XCTAssertEqual(opened, 1)

        // An edit request cannot be expressed as a command, so it must report failure rather
        // than silently opening a blank sheet.
        XCTAssertFalse(ConnectionEditorLaunch.present(.edit(profileID: UUID())))
    }

    // MARK: - Import (IMPEX-4)

    func testImportAddsProfilesAndReportsTheCount() throws {
        try TestEnv.withTemporaryDirectory { directory in
            let source = ProfilesStore(
                directory: directory.appendingPathComponent("source", isDirectory: true),
                purgesKeychainOnRemove: false
            )
            source.upsert(profile("imported-a", lastUsedAt: Date()))
            source.upsert(profile("imported-b", uri: DevServers.replicaSet, lastUsedAt: Date()))
            let exportURL = directory.appendingPathComponent("export.json")
            try source.export(ids: [], to: exportURL)

            let model = makeModel(in: directory.appendingPathComponent("target", isDirectory: true))
            model.chooseImportFile = { exportURL }

            model.beginImport()

            XCTAssertEqual(model.profiles.profiles.count, 2)
            XCTAssertEqual(Set(model.recents.map(\.name)), ["imported-a", "imported-b"])
            XCTAssertFalse(model.isEmpty)
        }
    }

    func testImportOfAnUnreadableFileReportsAnErrorAndChangesNothing() throws {
        try TestEnv.withTemporaryDirectory { directory in
            let bad = directory.appendingPathComponent("nope.json")
            try Data("not json".utf8).write(to: bad)

            let model = makeModel(in: directory)
            XCTAssertEqual(model.importProfiles(from: bad), 0)
            XCTAssertTrue(model.profiles.profiles.isEmpty)
        }
    }

    // MARK: - Target construction (CONN-6)

    func testTargetCarriesNoSecretAndKeepsProfileFlags() {
        var profile = ConnectionProfile(
            name: "auth-prod",
            environment: .prod,
            isReadOnly: true,
            uriString: "mongodb://reader@127.0.0.1:27021/?authSource=admin",
            lastUsedAt: Date()
        )
        profile.authMethod = .scramUserPass
        profile.username = "reader"
        profile.authDatabase = "admin"

        let target = WelcomeViewModel.target(for: profile)

        XCTAssertTrue(target.isReadOnly)
        XCTAssertTrue(target.isProduction)
        XCTAssertEqual(target.id, profile.id)
        XCTAssertFalse(target.uri.contains("reader-pw"))
        XCTAssertTrue(target.uri.contains("reader@"))
        XCTAssertTrue(target.uri.contains("authSource=admin"))
    }

    // MARK: - Keychain probe (CONN-6)

    /// Building the window must not block on `securityd`.
    ///
    /// `SecretsStore.hasSecret` is a synchronous `SecItemCopyMatching`, and it used to run inside
    /// `WelcomeViewModel.init`. In a process that cannot be granted Keychain authorisation that
    /// call never returns, so the whole welcome window — and every `--snapshot` run, whose render
    /// loop is synchronous and reaches `shell-welcome` — hung there indefinitely.
    ///
    /// This pins the fix from both ends: the probe has not happened when `init` returns, and it
    /// has happened one main-actor turn later.
    func testTheKeychainIsNotConsultedWhileTheWindowIsBeingBuilt() async {
        let backend = CountingSecretsBackend()
        let profile = ConnectionProfile(
            name: "auth-prod",
            uriString: "mongodb://reader@127.0.0.1:27021/?authSource=admin",
            lastUsedAt: Date()
        )
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalki-tests-\(UUID().uuidString)", isDirectory: true)
        let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
        store.upsert(profile)

        let model = await WelcomeViewModel(
            profiles: store,
            secrets: SecretsStore(backend: backend),
            hub: SessionHub(),
            toasts: ToastCenter()
        )

        XCTAssertEqual(backend.reads, 0, "init must not reach the Keychain")
        await MainActor.run {
            XCTAssertEqual(model.recents.count, 1, "the rows are ready before the Keychain answers")
        }

        // One main-actor turn is all the deferred probe needs.
        await Task.yield()
        await MainActor.run {
            XCTAssertTrue(model.hasStoredPassword(profile.id), "the mask must arrive a turn later")
        }
        XCTAssertGreaterThan(backend.reads, 0)
    }

    /// Records how many times the Keychain would have been hit, and always says "yes, there is a
    /// secret" so the deferred resolution is observable.
    private final class CountingSecretsBackend: SecretsBackend, @unchecked Sendable {
        private(set) var reads = 0

        func set(_ secret: String, for key: String) throws {}
        func secret(for key: String) throws -> String? {
            reads += 1
            return "stored"
        }
        func delete(for key: String) throws {}
        @discardableResult func deleteAll() -> Bool { true }
        func keys() -> [String] { [] }
    }

    // MARK: - Relative time (design 2a)

    func testRelativeTimeMatchesTheDesignStamps() {
        let now = Date(timeIntervalSince1970: 1_770_000_000)
        func text(_ seconds: TimeInterval) -> String {
            WelcomeRelativeTime.text(for: now.addingTimeInterval(-seconds), now: now)
        }

        XCTAssertEqual(text(5), "just now")
        XCTAssertEqual(text(90), "1 min ago")
        XCTAssertEqual(text(3 * 3600), "3 h ago")
        XCTAssertEqual(text(2 * 86_400), "2 d ago")
        XCTAssertEqual(text(5 * 86_400), "5 d ago")
        XCTAssertEqual(text(20 * 86_400), "2 w ago")
        XCTAssertEqual(text(90 * 86_400), "3 mo ago")
        XCTAssertEqual(text(800 * 86_400), "2 y ago")
        XCTAssertEqual(text(-60), "just now", "a clock skewed into the future must not read '-1 min ago'")
    }

    // MARK: - Row geometry (visual.html §6)

    /// The two fixed tracks are the whole fix for the column jump and the ragged badges. If
    /// either width can be edited away, the badges stop forming a column and selecting a row
    /// starts shifting the layout under the pointer again — so both are pinned here.
    func testTheRecentRowReservesItsBadgeAndActionTracks() {
        XCTAssertEqual(WelcomeLayout.badgeColumn, 84)
        XCTAssertEqual(WelcomeLayout.actionColumn, 96)
        XCTAssertEqual(WelcomeLayout.rowHeight, 44)

        // The action track has to hold the longest thing that ever lands in it. `Connect ↩` at
        // Theme.control with its accent padding is the widest; the relative stamps are far
        // shorter, which is why they can share the track without moving anything.
        XCTAssertGreaterThan(WelcomeLayout.actionColumn, WelcomeLayout.badgeColumn)
    }

    /// Every stamp the idle row can show has to fit the reserved action track rather than widen
    /// it — otherwise "3 mo ago" and "4 h ago" would sit at different x positions.
    func testEveryRelativeStampIsShortEnoughForTheActionTrack() {
        let now = Date(timeIntervalSince1970: 1_770_000_000)
        let samples: [TimeInterval] = [5, 90, 3 * 3600, 2 * 86_400, 20 * 86_400, 90 * 86_400, 800 * 86_400]
        for seconds in samples {
            let stamp = WelcomeRelativeTime.text(for: now.addingTimeInterval(-seconds), now: now)
            XCTAssertLessThanOrEqual(
                stamp.count, 10,
                "\(stamp) is too long for a \(WelcomeLayout.actionColumn) pt track"
            )
        }
    }

    // MARK: - Snapshot driver
    //
    // `testEverySnapshotCaseRendersRealPixels` below renders in memory and asserts the pixels are
    // not blank. This one *writes the PNGs* to `.artifacts/snapshots`, which is what makes a
    // layout change reviewable by eye without waiting for `swift run Kalki --snapshot` to walk
    // every registered area. Mirrors the driver in `OverviewTests`.

    func testWelcomeSnapshotsAreWrittenForReview() throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".artifacts", isDirectory: true)
            .appendingPathComponent("snapshots", isDirectory: true)
        let result = SnapshotRunner.writeAll(WelcomeSnapshots.cases, to: directory, emit: { _ in })
        XCTAssertTrue(result.failures.isEmpty, "\(result.failures)")
        XCTAssertEqual(result.written.count, WelcomeSnapshots.cases.count)
        for url in result.written {
            let pixels = try SnapshotRunner.inspect(imageData: try Data(contentsOf: url))
            XCTAssertFalse(pixels.isBlank, "\(url.lastPathComponent) rendered blank")
        }
    }

    // MARK: - Window policy (CONN-2 / SET-1)

    func testWelcomeShowsAtLaunchUnlessAWorkspaceRestores() {
        XCTAssertTrue(WelcomeWindowPolicy.shouldShowAtLaunch(restoresWindows: false, restorableWorkspaceCount: 0))
        XCTAssertTrue(WelcomeWindowPolicy.shouldShowAtLaunch(restoresWindows: false, restorableWorkspaceCount: 3))
        XCTAssertTrue(WelcomeWindowPolicy.shouldShowAtLaunch(restoresWindows: true, restorableWorkspaceCount: 0))
        XCTAssertFalse(WelcomeWindowPolicy.shouldShowAtLaunch(restoresWindows: true, restorableWorkspaceCount: 1))
    }

    // MARK: - Live connection flow (CONN-2 → CONN-5)

    func testConnectingARecentOpensAWorkspaceAndTouchesTheProfile() async throws {
        try await withLiveModel { model, recorder, hub in
            let seed = profile(
                "local-dev",
                uri: DevServers.standalone(database: DevServers.Seeded.shop),
                lastUsedAt: Date(timeIntervalSince1970: 1_700_000_000)
            )
            model.profiles.upsert(seed)

            let connected = await model.performConnect(seed)
            XCTAssertTrue(connected, "phase: \(model.phase(for: seed.id))")
            XCTAssertEqual(model.phase(for: seed.id), .idle)
            XCTAssertEqual(recorder.openedIDs, [seed.id])
            XCTAssertEqual(recorder.dismissCount, 1)
            XCTAssertTrue(hub.state(id: seed.id).isConnected)
            XCTAssertEqual(hub.activeConnectionID, seed.id)

            let session = try XCTUnwrap(hub.session(id: seed.id))
            let databases = try await session.listDatabases()
            XCTAssertTrue(databases.contains { $0.name == DevServers.Seeded.shop })

            let stored = try XCTUnwrap(model.profiles.profile(id: seed.id))
            XCTAssertGreaterThan(try XCTUnwrap(stored.lastUsedAt).timeIntervalSince1970, 1_700_000_000)
        }
    }

    func testFailedConnectionShowsAClassifiedErrorAndOpensNothing() async throws {
        try await withLiveModel { model, recorder, _ in
            let dead = profile("dead", uri: DevServers.refused, lastUsedAt: Date())
            model.profiles.upsert(dead)

            let connected = await model.performConnect(dead)
            XCTAssertFalse(connected)

            let error = try XCTUnwrap(model.phase(for: dead.id).error)
            guard case .network = error else {
                return XCTFail("expected .network, got \(error)")
            }
            XCTAssertEqual(error.headline, "Network unreachable")
            XCTAssertTrue(error.isRetryable)
            XCTAssertTrue(recorder.openedIDs.isEmpty)
            XCTAssertEqual(recorder.dismissCount, 0)

            model.clearError(dead.id)
            XCTAssertEqual(model.phase(for: dead.id), .idle)
        }
    }

    func testMissingCredentialsClassifyAsAuthenticationNotNetwork() async throws {
        try await withLiveModel { model, _, _ in
            let locked = profile(
                "auth-server",
                uri: DevServers.authMissingCredentials,
                environment: .prod,
                lastUsedAt: Date()
            )
            model.profiles.upsert(locked)

            let connected = await model.performConnect(locked)
            XCTAssertFalse(connected)
            let error = try XCTUnwrap(model.phase(for: locked.id).error)
            guard case .auth = error else {
                return XCTFail("expected .auth, got \(error)")
            }
            XCTAssertFalse(error.isRetryable)
        }
    }

    func testCancellingAConnectionClearsTheSpinner() async throws {
        try await withLiveModel { model, recorder, _ in
            let slow = profile("black-hole", uri: DevServers.timingOut, lastUsedAt: Date())
            model.profiles.upsert(slow)

            model.connect(slow)
            XCTAssertEqual(model.phase(for: slow.id), .connecting)
            XCTAssertTrue(model.isConnecting)

            model.cancelConnect(slow.id)
            XCTAssertEqual(model.phase(for: slow.id), .idle)
            XCTAssertFalse(model.isConnecting)
            XCTAssertTrue(recorder.openedIDs.isEmpty)
        }
    }

    // MARK: - The registered self-test suite, run for real

    func testWelcomeSelfTestsPassAgainstTheLiveServers() async throws {
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            WelcomeSelfTests.cases,
            area: WelcomeSelfTests.area,
            emit: { lines.append($0) }
        )
        XCTAssertEqual(report.total, WelcomeSelfTests.cases.count)
        XCTAssertTrue(report.allPassed, lines.joined(separator: "\n"))
    }

    // MARK: - Snapshots

    func testEverySnapshotCaseRendersRealPixels() throws {
        XCTAssertEqual(
            Set(WelcomeSnapshots.cases.map(\.name)).count,
            WelcomeSnapshots.cases.count,
            "snapshot names must be unique"
        )
        for snapshot in WelcomeSnapshots.cases {
            let data = try SnapshotRunner.renderPNG(snapshot)
            let pixels = try SnapshotRunner.inspect(imageData: data)
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name) rendered blank")
            XCTAssertGreaterThan(pixels.distinctColors, 16, "\(snapshot.name) looks empty")
            XCTAssertEqual(pixels.width, Int(snapshot.size.width * SnapshotRunner.defaultScale))
        }
        ConnectionEditorLaunch.reset()
    }

    // MARK: - Live harness

    private final class Recorder {
        var openedIDs: [UUID] = []
        var dismissCount = 0
    }

    /// Builds a model over a throwaway store with the window-opening edges recorded, and always
    /// closes the sessions it opened.
    private func withLiveModel(
        _ body: (WelcomeViewModel, Recorder, SessionHub) async throws -> Void
    ) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalki-tests-\(UUID().uuidString)", isDirectory: true)
        let hub = SessionHub()
        let model = WelcomeViewModel(
            profiles: ProfilesStore(directory: directory, purgesKeychainOnRemove: false),
            secrets: SecretsStore(backend: EphemeralSecretsBackend()),
            hub: hub,
            toasts: ToastCenter()
        )
        let recorder = Recorder()
        model.openWorkspace = { recorder.openedIDs.append($0) }
        model.dismissWelcome = { recorder.dismissCount += 1 }

        do {
            try await body(model, recorder, hub)
        } catch {
            model.cancelAllConnects()
            await hub.closeAll()
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        model.cancelAllConnects()
        await hub.closeAll()
        try? FileManager.default.removeItem(at: directory)
    }
}
