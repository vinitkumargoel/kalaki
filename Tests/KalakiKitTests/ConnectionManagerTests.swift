import CoreGraphics
import Foundation
import ImageIO
import XCTest

@testable import KalakiKit

/// T11 — connection manager (design 2c, CONN-3/9, IMPEX-4/5, CTX-8, STATE-1/4).
///
/// Pure logic is asserted directly; the live cases connect to the seeded dev server at
/// `mongodb://127.0.0.1:27017` and to the deliberate-failure endpoints. Nothing here touches the
/// user's real `connections.json`, sessions or login Keychain: every case builds its own store in
/// a temporary directory with an in-memory secrets backend.
@MainActor
final class ConnectionManagerTests: XCTestCase {

    // MARK: - Fixture

    private struct Fixture {
        let directory: URL
        let store: ProfilesStore
        let hub: SessionHub
        let secrets: SecretsStore
        let confirms: ConfirmCenter
        let model: ConnectionManagerModel
    }

    private var fixtures: [URL] = []

    private func makeFixture(_ label: String, seeded: Bool = true) -> Fixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-tests-manager-\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fixtures.append(directory)

        let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
        if seeded {
            for profile in ConnectionManagerFixtures.designSixProfiles() { store.upsert(profile) }
        }
        let hub = SessionHub()
        let secrets = SecretsStore(backend: InMemorySecretsBackend())
        let confirms = ConfirmCenter()
        confirms.prodDelaySeconds = 0

        let model = ConnectionManagerModel(
            store: store, hub: hub, secrets: secrets, toasts: ToastCenter(), confirms: confirms
        )
        return Fixture(
            directory: directory, store: store, hub: hub,
            secrets: secrets, confirms: confirms, model: model
        )
    }

    override func tearDown() async throws {
        for url in fixtures { try? FileManager.default.removeItem(at: url) }
        fixtures.removeAll()
        try await super.tearDown()
    }

    // MARK: - Relative time (design 2c right column)

    func testRelativeTimeMatchesTheDesignVocabulary() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func text(_ seconds: TimeInterval) -> String {
            ConnectionRelativeTime.text(for: now.addingTimeInterval(-seconds), now: now)
        }

        XCTAssertEqual(ConnectionRelativeTime.text(for: nil, now: now), "never opened")
        XCTAssertEqual(text(0), "just now")
        XCTAssertEqual(text(59), "just now")
        XCTAssertEqual(text(60), "1 min ago")
        XCTAssertEqual(text(59 * 60), "59 min ago")
        XCTAssertEqual(text(3600), "1 h ago")
        XCTAssertEqual(text(6 * 3600), "6 h ago")
        XCTAssertEqual(text(23 * 3600), "23 h ago")
        XCTAssertEqual(text(86_400), "1 d ago")
        XCTAssertEqual(text(2 * 86_400), "2 d ago")
        XCTAssertEqual(text(6 * 86_400), "6 d ago")
        XCTAssertEqual(text(7 * 86_400), "1 w ago")
        XCTAssertEqual(text(21 * 86_400), "3 w ago")
        XCTAssertEqual(text(30 * 86_400), "1 mo ago")
        XCTAssertEqual(text(60 * 86_400), "2 mo ago")
        XCTAssertEqual(text(400 * 86_400), "1 y ago")
        // A clock skew into the future must never render a negative age.
        XCTAssertEqual(ConnectionRelativeTime.text(for: now.addingTimeInterval(600), now: now), "just now")

        XCTAssertEqual(ConnectionRelativeTime.spoken(for: nil, now: now), "Never opened")
        XCTAssertEqual(
            ConnectionRelativeTime.spoken(for: now.addingTimeInterval(-86_400), now: now),
            "Last opened 1 day ago"
        )
        XCTAssertEqual(ConnectionRelativeTime.plural(1, "connection"), "1 connection")
        XCTAssertEqual(ConnectionRelativeTime.plural(4, "connection"), "4 connections")
    }

    // MARK: - Rail + search (CONN-3)

    func testRailScopesAndCountsMatchTheStore() {
        let fixture = makeFixture("rail")
        let model = fixture.model

        XCTAssertEqual(model.railItems.map(\.title), ["All", "Favorites", "Acme", "Personal"])
        XCTAssertEqual(model.count(for: .all), 6)
        XCTAssertEqual(model.count(for: .favorites), 2)
        XCTAssertEqual(model.count(for: .group("Acme")), 4)
        XCTAssertEqual(model.count(for: .group("Personal")), 2)

        model.rail = .group("Personal")
        XCTAssertEqual(model.visibleProfiles.map(\.name).sorted(), ["local-dev", "side-project"])
        XCTAssertFalse(model.scopeIsEmpty)
    }

    func testSearchIntersectsTheRailScopeAndSearchesEveryField() {
        let fixture = makeFixture("search")
        let model = fixture.model

        model.searchText = "acme"
        XCTAssertEqual(model.visibleProfiles.count, 4, "name match")

        model.searchText = "27021"
        XCTAssertEqual(model.visibleProfiles.map(\.name), ["acme-prod"], "URI match")

        model.searchText = "stg"
        XCTAssertEqual(
            Set(model.visibleProfiles.map(\.name)), ["acme-staging", "acme-analytics"], "env badge match"
        )

        model.searchText = "personal"
        XCTAssertEqual(model.visibleProfiles.count, 2, "group match")

        model.rail = .group("Acme")
        model.searchText = "local-dev"
        XCTAssertTrue(model.visibleProfiles.isEmpty, "search must not escape the rail scope")
        XCTAssertTrue(model.searchFoundNothing)

        model.clearSearch()
        XCTAssertFalse(model.isSearching)
        XCTAssertEqual(model.visibleProfiles.count, 4)
    }

    func testEmptyStatesAreDistinguishable() {
        let empty = makeFixture("empty", seeded: false).model
        XCTAssertTrue(empty.hasNoProfiles)
        XCTAssertFalse(empty.searchFoundNothing)

        let model = makeFixture("scopes").model
        model.store.createGroup("Archive")
        model.rail = .group("Archive")
        XCTAssertTrue(model.scopeIsEmpty)
        XCTAssertTrue(model.scopeEmptyMessage.contains("Archive"))

        model.rail = .all
        model.searchText = "nothing-here"
        XCTAssertTrue(model.searchFoundNothing)
        XCTAssertFalse(model.scopeIsEmpty)
    }

    // MARK: - Keyboard

    func testSelectionMovesAndClamps() {
        let model = makeFixture("keys").model
        let names = model.visibleProfiles.map(\.name)

        model.select(nil)
        XCTAssertTrue(model.moveSelection(by: 1))
        XCTAssertEqual(model.selectedProfile?.name, names.first)

        model.moveSelection(by: 1)
        XCTAssertEqual(model.selectedProfile?.name, names[1])
        model.moveSelection(by: -5)
        XCTAssertEqual(model.selectedProfile?.name, names.first)
        model.moveSelection(by: 99)
        XCTAssertEqual(model.selectedProfile?.name, names.last)

        model.rail = .favorites
        model.reconcileSelection()
        XCTAssertTrue(model.visibleProfiles.contains { $0.id == model.selectedID })
    }

    // MARK: - CONN-9

    func testDuplicateFavoriteAndGroupMovePersistToDisk() {
        let fixture = makeFixture("crud")
        let model = fixture.model
        guard let dev = fixture.store.profiles.first(where: { $0.name == "acme-dev" }) else {
            return XCTFail("fixture missing acme-dev")
        }

        model.toggleFavorite(dev)
        XCTAssertEqual(fixture.store.profile(id: dev.id)?.isFavorite, true)

        model.duplicate(dev)
        guard let copy = fixture.store.profiles.first(where: { $0.name == "acme-dev copy" }) else {
            return XCTFail("duplicate not created")
        }
        XCTAssertEqual(copy.uriString, dev.uriString)
        XCTAssertFalse(copy.isFavorite)
        XCTAssertEqual(model.selectedID, copy.id)

        model.move(copy, toGroup: "Personal")
        XCTAssertEqual(fixture.store.profile(id: copy.id)?.group, "Personal")
        model.move(copy, toGroup: nil)
        XCTAssertNil(fixture.store.profile(id: copy.id)?.group)

        let reloaded = ProfilesStore(directory: fixture.directory, purgesKeychainOnRemove: false)
        XCTAssertEqual(reloaded.profiles.count, 7)
        XCTAssertEqual(reloaded.profiles.first(where: { $0.id == dev.id })?.isFavorite, true)
    }

    func testGroupPromptValidatesAndCreates() {
        let fixture = makeFixture("groups")
        let model = fixture.model
        guard let profile = fixture.store.profiles.first else { return XCTFail("no profiles") }

        model.beginNewGroup(for: profile)
        XCTAssertNotNil(model.groupPrompt)

        XCTAssertNotNil(model.groupNameProblem(""))
        XCTAssertNotNil(model.groupNameProblem("   "))
        XCTAssertNotNil(model.groupNameProblem("Acme"), "an existing group must be rejected")
        XCTAssertNil(model.groupNameProblem("Labs"))

        model.groupPrompt?.name = "Acme"
        XCTAssertFalse(model.commitGroupPrompt())
        XCTAssertNotNil(model.groupPrompt, "an invalid commit must leave the prompt up")

        model.groupPrompt?.name = "  Labs  "
        XCTAssertTrue(model.commitGroupPrompt())
        XCTAssertNil(model.groupPrompt)
        XCTAssertTrue(fixture.store.allGroups.contains("Labs"))
        XCTAssertEqual(fixture.store.profile(id: profile.id)?.group, "Labs")
        XCTAssertEqual(model.rail, .group("Labs"))
    }

    // MARK: - CTX-8

    func testContextMenuIsCompleteAndSelfExplaining() {
        let fixture = makeFixture("menu")
        let model = fixture.model
        guard let profile = fixture.store.profiles.first else { return XCTFail("no profiles") }

        let items = model.menuItems(for: profile)
        XCTAssertEqual(
            items.map(\.command),
            [.open, .edit, .duplicate, .favorite, .moveToGroup, .exportOne, .remove]
        )
        XCTAssertEqual(items.count, ConnectionRowCommand.allCases.count)
        XCTAssertTrue(items.allSatisfy { !$0.help.isEmpty })
        XCTAssertEqual(items.first { $0.command == .remove }?.isDestructive, true)

        let groups = items.first { $0.command == .moveToGroup }?.submenu ?? []
        XCTAssertEqual(groups.map(\.title), ["No Group", "Acme", "Personal", "New Group…"])
        XCTAssertEqual(groups.first { $0.title == "Acme" }?.isCurrent, true)

        // With no editor module installed, Edit… is disabled — and says why.
        model.renderedEditorAvailability = false
        let disabled = model.menuItems(for: profile).first { $0.command == .edit }
        XCTAssertEqual(disabled?.isEnabled, false)
        XCTAssertTrue((disabled?.help.count ?? 0) > 20)

        model.renderedEditorAvailability = true
        XCTAssertEqual(model.menuItems(for: profile).first { $0.command == .edit }?.isEnabled, true)
    }

    // MARK: - IMPEX-4 / IMPEX-5

    func testExportNeverContainsSecretsAndRoundTrips() throws {
        let fixture = makeFixture("export")
        let model = fixture.model
        guard let prod = fixture.store.profiles.first(where: { $0.name == "acme-prod" }) else {
            return XCTFail("fixture missing acme-prod")
        }
        fixture.secrets.set("hunter2-should-never-be-exported", profileID: prod.id)

        let file = fixture.directory.appendingPathComponent("all.json")
        model.export(ids: [], to: file)

        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains("hunter2-should-never-be-exported"), "IMPEX-5 violated")
        XCTAssertFalse(text.contains("kalaki-pw"), "the URI password leaked into the export")
        XCTAssertTrue(text.contains("\"containsSecrets\" : false"))

        let target = fixture.directory.appendingPathComponent("target", isDirectory: true)
        let fresh = ProfilesStore(directory: target, purgesKeychainOnRemove: false)
        XCTAssertEqual(try fresh.importProfiles(from: file), 6)
        XCTAssertEqual(
            Set(fresh.profiles.map(\.name)), Set(fixture.store.profiles.map(\.name))
        )
        XCTAssertEqual(Set(fresh.allGroups), ["Acme", "Personal"])
        XCTAssertTrue(fresh.profiles.allSatisfy { $0.parsedURI?.password == nil })

        // Exporting a subset writes only that subset.
        let single = fixture.directory.appendingPathComponent("one.json")
        model.export(ids: [prod.id], to: single)
        let onlyOne = ProfilesStore(
            directory: fixture.directory.appendingPathComponent("one", isDirectory: true),
            purgesKeychainOnRemove: false
        )
        XCTAssertEqual(try onlyOne.importProfiles(from: single), 1)
        XCTAssertEqual(onlyOne.profiles.first?.name, "acme-prod")
    }

    func testCompassImportIsMappedAndReported() throws {
        let fixture = makeFixture("compass", seeded: false)
        let file = fixture.directory.appendingPathComponent("compass.json")
        try Data(ConnectionManagerHarness.compassExportJSON.utf8).write(to: file)

        let summary = try fixture.store.importSummary(from: file)
        XCTAssertEqual(summary.format, .compass)
        XCTAssertEqual(summary.imported, 2)
        XCTAssertEqual(summary.skipped, 1)

        let message = ConnectionManagerModel.importMessage(summary)
        XCTAssertTrue(message.contains("2 connections"), message)
        XCTAssertTrue(message.contains("Compass favorites"), message)
        XCTAssertTrue(message.contains("1 entry skipped"), message)
    }

    func testSuggestedExportNamesAreUsable() {
        let fixture = makeFixture("names")
        let model = fixture.model
        XCTAssertEqual(model.suggestedExportName(ids: []), "kalaki-connections.json")

        guard let profile = fixture.store.profiles.first else { return XCTFail("no profiles") }
        let name = model.suggestedExportName(ids: [profile.id])
        XCTAssertTrue(name.hasSuffix(".kalaki-connections.json"), name)
        XCTAssertTrue(name.hasPrefix("acme-staging"), name)

        var awkward = profile
        awkward.id = UUID()
        awkward.name = "prod/../etc:passwd"
        fixture.store.upsert(awkward)
        let safe = model.suggestedExportName(ids: [awkward.id])
        XCTAssertFalse(safe.contains("/"), safe)
        XCTAssertFalse(safe.contains(":"), safe)
    }

    // MARK: - Row copy

    func testRowSummaryIsSecretFreeAndCarriesTheDesignedParts() {
        let fixture = makeFixture("summary")
        let model = fixture.model
        guard let staging = fixture.store.profiles.first(where: { $0.name == "acme-staging" }),
              let dev = fixture.store.profiles.first(where: { $0.name == "acme-dev" }) else {
            return XCTFail("fixture incomplete")
        }

        let stagingSummary = model.summary(for: staging)
        XCTAssertTrue(stagingSummary.contains("rs0"), stagingSummary)
        XCTAssertTrue(stagingSummary.contains(" · "), stagingSummary)
        XCTAssertFalse(stagingSummary.contains("kalaki-pw"), stagingSummary)

        let devSummary = model.summary(for: dev)
        XCTAssertTrue(devSummary.contains("SSH tunnel"), devSummary)

        // A stored password shows as a mask, never as the secret.
        fixture.secrets.set("s3cr3t", profileID: staging.id)
        var withUser = staging
        withUser.username = "app_rw"
        withUser.uriString = "mongodb://app_rw@127.0.0.1:27017"
        fixture.store.upsert(withUser)
        let masked = model.summary(for: withUser)
        XCTAssertFalse(masked.contains("s3cr3t"), masked)
    }

    // MARK: - STATE-4 removal (CONN-6 / CONN-9)

    func testRemoveIsConfirmedProdWeightedAndPurgesSecrets() async {
        let fixture = makeFixture("remove")
        let model = fixture.model
        guard let prod = fixture.store.profiles.first(where: { $0.name == "acme-prod" }) else {
            return XCTFail("fixture missing acme-prod")
        }
        fixture.secrets.set("to-be-purged", profileID: prod.id)

        // Cancel leaves everything alone.
        let cancelled = Task { await model.remove(prod) }
        await waitFor("confirmation dialog") { fixture.confirms.current != nil }
        XCTAssertEqual(fixture.confirms.current?.prodWeight, true, "STATE-4 PROD weight missing")
        XCTAssertEqual(fixture.confirms.current?.confirmLabel, "Remove “acme-prod”")
        XCTAssertTrue(fixture.confirms.current?.title.contains("acme-prod") == true)
        XCTAssertTrue(fixture.confirms.current?.message.contains("Keychain") == true)
        fixture.confirms.resolve(.cancel)
        await cancelled.value
        XCTAssertNotNil(fixture.store.profile(id: prod.id))
        XCTAssertTrue(fixture.secrets.hasSecret(profileID: prod.id))

        // Confirm removes the profile and its secrets.
        let confirmed = Task { await model.remove(prod) }
        await waitFor("confirmation dialog") { fixture.confirms.current != nil }
        fixture.confirms.resolve(.confirm)
        await confirmed.value
        XCTAssertNil(fixture.store.profile(id: prod.id))
        XCTAssertFalse(fixture.secrets.hasSecret(profileID: prod.id), "CONN-6 violated")
        XCTAssertEqual(fixture.store.profiles.count, 5)
        XCTAssertTrue(model.visibleProfiles.contains { $0.id == model.selectedID })

        // A non-production profile gets the same dialog without the PROD weight.
        guard let dev = fixture.store.profiles.first(where: { $0.environment != .prod }) else {
            return XCTFail("no non-prod profile left")
        }
        let plain = Task { await model.remove(dev) }
        await waitFor("confirmation dialog") { fixture.confirms.current != nil }
        XCTAssertEqual(fixture.confirms.current?.prodWeight, false)
        fixture.confirms.resolve(.cancel)
        await plain.value
    }

    /// The real Keychain path used by `ProfilesStore.remove` — skipped, loudly, when this machine
    /// will not let an unsigned test binary write to the login Keychain.
    func testRemovePurgesTheRealKeychainItem() throws {
        let id = UUID()
        let key = KeychainVault.key(profileID: id, field: .password)
        do {
            try KeychainVault.setSecret("kalaki-t11-real-keychain-probe", for: key)
        } catch {
            throw XCTSkip("Keychain unavailable in this environment: \(error)")
        }
        XCTAssertTrue(KeychainVault.hasSecret(profileID: id))

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-tests-manager-keychain-\(UUID().uuidString)", isDirectory: true)
        fixtures.append(directory)
        let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: true)
        var profile = ConnectionProfile(name: "keychain-probe", uriString: DevServers.standalone)
        profile.id = id
        store.upsert(profile)

        store.remove(id: id)
        XCTAssertFalse(KeychainVault.hasSecret(profileID: id), "CONN-6: the Keychain item survived")
        XCTAssertNil(KeychainVault.secret(for: key))
    }

    // MARK: - Live open (CONN-3 / CONN-7) — hits mongodb://127.0.0.1:27017

    func testOpenConnectsToTheLiveServerAndDropsWhenTheSessionCloses() async {
        let fixture = makeFixture("open")
        let model = fixture.model
        guard let local = fixture.store.profiles.first(where: { $0.name == "local-dev" }) else {
            return XCTFail("fixture missing local-dev")
        }
        XCTAssertEqual(model.status(for: local.id), .idle)

        var handedOff: UUID?
        model.onConnected = { handedOff = $0 }
        model.open(local)

        await waitFor("live connection", timeout: 30) { model.status(for: local.id) == .connected }
        XCTAssertEqual(model.status(for: local.id), .connected)
        XCTAssertEqual(handedOff, local.id)
        XCTAssertNotNil(fixture.store.profile(id: local.id)?.lastUsedAt)
        XCTAssertEqual(fixture.hub.connectedCount, 1)

        await fixture.hub.close(id: local.id)
        XCTAssertEqual(model.status(for: local.id), .idle, "the indicator must follow the session")
        XCTAssertEqual(fixture.hub.connectedCount, 0)
    }

    func testOpenFailureIsClassifiedForTheRowChip() async {
        let fixture = makeFixture("open-fail", seeded: false)
        let model = fixture.model

        var refused = ConnectionProfile(name: "refused", uriString: DevServers.refused)
        refused.environment = .dev
        fixture.store.upsert(refused)

        model.open(refused)
        await waitFor("classified failure", timeout: 40) { model.rowFailures[refused.id] != nil }

        guard let failure = model.rowFailures[refused.id] else { return XCTFail("no failure recorded") }
        XCTAssertTrue(
            ["Network unreachable", "Timed out"].contains(failure.headline),
            "unexpected classification: \(failure.headline)"
        )
        XCTAssertFalse(failure.detail.isEmpty)
        if case .failed = model.status(for: refused.id) {} else {
            XCTFail("row status is not .failed")
        }

        model.dismissFailure(id: refused.id)
        XCTAssertEqual(model.status(for: refused.id), .idle)
    }

    // MARK: - Harness parity

    /// Runs the `--selftest connection-manager` suite through the very runner the CLI uses, so a
    /// regression fails `swift test` too.
    func testSelfTestSuitePasses() async {
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            ConnectionManagerSelfTests.cases,
            area: ConnectionManagerSelfTests.area,
            emit: { line in
                lines.append(line)
                print(line)
            }
        )
        XCTAssertEqual(report.total, ConnectionManagerSelfTests.cases.count)
        XCTAssertTrue(
            report.allPassed,
            "self-test failures:\n" + report.failures.map { "\($0.id): \($0.failureText ?? "")" }
                .joined(separator: "\n")
        )
        XCTAssertFalse(lines.isEmpty)
    }

    /// Renders every registered manager snapshot and proves each one drew real pixels.
    func testSnapshotsRenderNonBlank() throws {
        let directory = URL(fileURLWithPath: ".artifacts/snapshots", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        XCTAssertEqual(
            Set(ConnectionManagerSnapshots.cases.map(\.name)).count,
            ConnectionManagerSnapshots.cases.count,
            "duplicate snapshot names"
        )

        for snapshot in ConnectionManagerSnapshots.cases {
            XCTAssertTrue(
                snapshot.name.hasPrefix("connection-manager-"),
                "snapshot \(snapshot.name) is outside this task's namespace"
            )
            let url = try SnapshotRunner.write(snapshot, to: directory)
            let pixels = try SnapshotRunner.inspect(imageData: try Data(contentsOf: url))
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name) rendered blank")
            XCTAssertGreaterThan(
                pixels.distinctColors, 8,
                "\(snapshot.name) rendered only \(pixels.distinctColors) colours"
            )
            print("snapshot \(snapshot.name): \(pixels.width)×\(pixels.height), \(pixels.distinctColors) colours")

            // Chrome alone can carry a snapshot past "not blank", so the window cases also have to
            // prove the row list itself drew: crop the area right of the 176 pt rail.
            guard snapshot.size.width == Theme.connectionsWidth else { continue }
            let listPixels = try Self.inspectListArea(of: url)
            XCTAssertGreaterThan(
                listPixels.distinctColors, 4,
                "\(snapshot.name) drew an empty content area (\(listPixels.distinctColors) colours)"
            )
        }
    }

    /// Pixel stats for the list column of a rendered window snapshot.
    private static func inspectListArea(of url: URL) throws -> SnapshotPixels {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw SnapshotError.renderProducedNoImage(url.lastPathComponent)
        }
        let railWidth = Int(Double(image.width) * 200.0 / Theme.connectionsWidth)
        let top = Int(Double(image.height) * 60.0 / Theme.connectionsHeight)
        let bottom = Int(Double(image.height) * 520.0 / Theme.connectionsHeight)
        let rect = CGRect(
            x: railWidth, y: top,
            width: image.width - railWidth, height: bottom - top
        )
        guard let cropped = image.cropping(to: rect) else {
            throw SnapshotError.renderProducedNoImage(url.lastPathComponent)
        }
        return try SnapshotRunner.inspect(image: cropped)
    }

    /// The smoke steps this task contributes must pass in-process too.
    func testSmokeStepsPass() async throws {
        for step in ConnectionManagerSmokeSteps.cases {
            do {
                try await step.run()
            } catch {
                XCTFail("smoke step \(step.name) failed: \(error)")
            }
        }
    }

    // MARK: - Helpers

    private func waitFor(
        _ label: String,
        timeout: TimeInterval = 10,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("timed out after \(Int(timeout)) s waiting for \(label)")
    }
}
