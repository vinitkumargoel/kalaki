import Foundation

/// End-to-end proof that the connection manager (design 2c) really works, driven through the
/// real ``ConnectionManagerModel`` against the live dev servers.
///
/// Run: `swift run Kalaki --selftest connection-manager`
enum ConnectionManagerSelfTests {

    static let area = "connection-manager"

    static var cases: [SelfTestCase] {
        [
            // MARK: Rail, search, counts

            SelfTestCase.mainActor(area: area, name: "rail-counts-and-search-filter-live-store") {
                let harness = ConnectionManagerHarness(label: "rail")
                let model = harness.model

                try expectEqual(model.count(for: .all), 6, "All count")
                try expectEqual(model.count(for: .favorites), 2, "Favorites count")
                try expectEqual(model.count(for: .group("Acme")), 4, "Acme count")
                try expectEqual(model.count(for: .group("Personal")), 2, "Personal count")
                try expectEqual(
                    model.railItems.map(\.title), ["All", "Favorites", "Acme", "Personal"],
                    "rail items"
                )

                model.rail = .favorites
                try expectEqual(model.visibleProfiles.count, 2, "favorites rows")
                try expect(
                    model.visibleProfiles.allSatisfy(\.isFavorite),
                    "a non-favorite leaked into the Favorites scope"
                )

                model.rail = .group("Personal")
                try expectEqual(
                    model.visibleProfiles.map(\.name).sorted(), ["local-dev", "side-project"],
                    "Personal group rows"
                )

                // Search narrows within the rail scope, and searches URI as well as name.
                model.rail = .all
                model.searchText = "analytics"
                try expectEqual(model.visibleProfiles.map(\.name), ["acme-analytics"], "search by name")

                model.searchText = "27021"
                try expectEqual(model.visibleProfiles.map(\.name), ["acme-prod"], "search by URI host/port")

                model.searchText = "PROD"
                try expectEqual(model.visibleProfiles.map(\.name), ["acme-prod"], "search by env badge")

                model.searchText = "Personal"
                try expectEqual(model.visibleProfiles.count, 2, "search by group")

                model.rail = .group("Acme")
                try expectEqual(model.visibleProfiles.count, 0, "search must intersect the rail scope")
                try expect(model.searchFoundNothing, "zero-hit state not reported")

                model.clearSearch()
                try expectEqual(model.visibleProfiles.count, 4, "clearing the search restores the scope")
                harness.cleanUp()
            },

            // MARK: Keyboard flow

            SelfTestCase.mainActor(area: area, name: "keyboard-selection-walks-visible-rows") {
                let harness = ConnectionManagerHarness(label: "keys")
                let model = harness.model
                let names = model.visibleProfiles.map(\.name)

                model.select(model.visibleProfiles[0].id)
                model.moveSelection(by: 1)
                try expectEqual(model.selectedProfile?.name, names[1], "↓ from the first row")
                model.moveSelection(by: -1)
                try expectEqual(model.selectedProfile?.name, names[0], "↑ back to the first row")
                model.moveSelection(by: -1)
                try expectEqual(model.selectedProfile?.name, names[0], "↑ must clamp at the top")

                model.select(model.visibleProfiles.last?.id)
                model.moveSelection(by: 1)
                try expectEqual(model.selectedProfile?.name, names.last, "↓ must clamp at the bottom")

                // A rail change must not leave the selection pointing outside the visible rows.
                model.rail = .favorites
                model.reconcileSelection()
                try expect(
                    model.visibleProfiles.contains { $0.id == model.selectedID },
                    "selection survived outside the visible rows"
                )
                harness.cleanUp()
            },

            // MARK: Favourites, duplicate, groups (CONN-9)

            SelfTestCase.mainActor(area: area, name: "favorite-duplicate-and-group-move-persist") {
                let harness = ConnectionManagerHarness(label: "crud")
                let model = harness.model
                let store = harness.store

                let target = try expectUnwrap(store.profiles.first { $0.name == "acme-dev" }, "acme-dev")
                try expect(!target.isFavorite, "acme-dev started as a favorite")

                model.toggleFavorite(target)
                try expect(
                    try expectUnwrap(store.profile(id: target.id), "reloaded profile").isFavorite,
                    "favorite did not stick"
                )
                try expectEqual(model.count(for: .favorites), 3, "favorites count after starring")

                model.duplicate(target)
                let copy = try expectUnwrap(store.profiles.first { $0.name == "acme-dev copy" }, "duplicate")
                try expectEqual(copy.uriString, target.uriString, "duplicate URI")
                try expect(!copy.isFavorite, "a duplicate must not inherit the star")
                try expectEqual(model.selectedID, copy.id, "the duplicate should be selected")

                model.move(copy, toGroup: "Personal")
                try expectEqual(
                    try expectUnwrap(store.profile(id: copy.id), "moved profile").group, "Personal",
                    "group after move"
                )
                try expectEqual(model.count(for: .group("Personal")), 3, "Personal count after move")

                model.move(copy, toGroup: nil)
                try expect(
                    try expectUnwrap(store.profile(id: copy.id), "ungrouped profile").group == nil,
                    "ungrouping failed"
                )

                // New Group… prompt.
                model.beginNewGroup(for: copy)
                try expect(model.groupPrompt != nil, "prompt did not open")
                model.groupPrompt?.name = "  "
                try expect(model.groupNameProblem("  ") != nil, "blank name accepted")
                try expect(!model.commitGroupPrompt(), "blank name committed")
                model.groupPrompt?.name = "Acme"
                try expect(model.groupNameProblem("Acme") != nil, "duplicate group name accepted")
                model.groupPrompt?.name = "Labs"
                try expect(model.commitGroupPrompt(), "valid group name rejected")
                try expect(store.allGroups.contains("Labs"), "group not created")
                try expectEqual(model.count(for: .group("Labs")), 1, "the profile did not move in")
                try expectEqual(model.rail, .group("Labs"), "the rail should follow the new group")

                // The whole thing survives a reload from disk.
                let reloaded = ProfilesStore(directory: harness.directory, purgesKeychainOnRemove: false)
                try expectEqual(reloaded.profiles.count, 7, "profiles on disk")
                try expect(reloaded.allGroups.contains("Labs"), "group not persisted")
                harness.cleanUp()
            },

            // MARK: CTX-8

            SelfTestCase.mainActor(area: area, name: "context-menu-covers-ctx-8") {
                let harness = ConnectionManagerHarness(label: "menu")
                let model = harness.model
                let profile = try expectUnwrap(harness.store.profiles.first, "first profile")

                let items = model.menuItems(for: profile)
                try expectEqual(
                    items.map(\.command),
                    [.open, .edit, .duplicate, .favorite, .moveToGroup, .exportOne, .remove],
                    "CTX-8 order"
                )
                try expect(
                    items.allSatisfy { !$0.help.isEmpty },
                    "every menu item needs a tooltip, even the enabled ones"
                )
                try expect(
                    items.first { $0.command == .remove }?.isDestructive == true,
                    "Remove… must be marked destructive"
                )
                try expect(
                    items.first { $0.command == .favorite }?.title == "Remove from Favorites",
                    "the favourite item must reflect the profile's current state"
                )

                let groups = try expectUnwrap(
                    items.first { $0.command == .moveToGroup }?.submenu, "Move to Group submenu"
                )
                try expectEqual(
                    groups.map(\.title), ["No Group", "Acme", "Personal", "New Group…"],
                    "Move to Group entries"
                )
                try expect(
                    groups.first { $0.title == "Acme" }?.isCurrent == true,
                    "the profile's own group should be ticked"
                )

                // Every disabled item explains itself (never a dead control).
                for item in items where !item.isEnabled {
                    try expect(item.help.count > 20, "disabled item '\(item.title)' has no explanation")
                }
                harness.cleanUp()
            },

            // MARK: Import / export (IMPEX-4 / IMPEX-5)

            SelfTestCase.mainActor(area: area, name: "export-import-round-trip-carries-no-secrets") {
                let harness = ConnectionManagerHarness(label: "impex")
                let model = harness.model
                let file = harness.directory.appendingPathComponent("export.json")

                // A password exists for one profile — it must not reach the file.
                let secretOwner = try expectUnwrap(
                    harness.store.profiles.first { $0.name == "acme-prod" }, "acme-prod"
                )
                harness.secrets.set("super-secret-pw", profileID: secretOwner.id)
                try expect(harness.secrets.hasSecret(profileID: secretOwner.id), "secret was not stored")

                model.export(ids: [], to: file)
                let text = try String(contentsOf: file, encoding: .utf8)
                try expect(!text.contains("super-secret-pw"), "the export leaked a password")
                try expect(!text.contains("kalaki-pw"), "the export leaked a URI password")
                try expect(text.contains("\"containsSecrets\" : false"), "export envelope must say so")

                let fresh = ProfilesStore(
                    directory: harness.directory.appendingPathComponent("imported", isDirectory: true),
                    purgesKeychainOnRemove: false
                )
                let importModel = ConnectionManagerModel(
                    store: fresh, hub: SessionHub(), secrets: harness.secrets,
                    toasts: ToastCenter(), confirms: ConfirmCenter()
                )
                importModel.importProfiles(from: file)
                try expectEqual(fresh.profiles.count, 6, "imported profile count")
                try expectEqual(
                    Set(fresh.profiles.map(\.name)), Set(harness.store.profiles.map(\.name)),
                    "imported names"
                )
                try expectEqual(Set(fresh.allGroups), ["Acme", "Personal"], "imported groups")
                try expect(
                    fresh.profiles.allSatisfy { $0.parsedURI?.password == nil },
                    "an imported profile carries a password"
                )

                // Compass favourites are accepted too (IMPEX-4 best effort).
                let compass = harness.directory.appendingPathComponent("compass.json")
                try Data(ConnectionManagerHarness.compassExportJSON.utf8).write(to: compass)
                let summary = try fresh.importSummary(from: compass)
                try expectEqual(summary.format, .compass, "detected format")
                try expectEqual(summary.imported, 2, "imported from Compass")
                try expectEqual(summary.skipped, 1, "unparseable Compass entry should be skipped")
                let message = ConnectionManagerModel.importMessage(summary)
                try expect(message.contains("2 connections"), "toast copy: \(message)")
                try expect(message.contains("1 entry skipped"), "toast copy: \(message)")
                harness.cleanUp()
            },

            // MARK: Live open (CONN-3 / CONN-7)

            SelfTestCase.mainActor(area: area, name: "open-connects-to-the-live-server") {
                let harness = ConnectionManagerHarness(label: "open")
                let model = harness.model
                let profile = try expectUnwrap(
                    harness.store.profiles.first { $0.name == "local-dev" }, "local-dev"
                )
                try expectEqual(model.status(for: profile.id), .idle, "status before opening")

                var opened: UUID?
                model.onConnected = { opened = $0 }
                model.open(profile)
                try await harness.wait(until: { model.status(for: profile.id) == .connected }, label: "connect")

                try expectEqual(model.status(for: profile.id), .connected, "status after opening")
                try expectEqual(opened, profile.id, "the workspace hand-off did not fire")
                try expect(
                    harness.store.profile(id: profile.id)?.lastUsedAt != nil,
                    "opening must record lastUsedAt (CONN-2 recents)"
                )
                try expect(harness.hub.connectedCount == 1, "the hub should hold one open session")

                // …and the indicator drops when the session goes away.
                await harness.hub.close(id: profile.id)
                try expectEqual(model.status(for: profile.id), .idle, "status after the session dropped")
                harness.cleanUp()
            },

            SelfTestCase.mainActor(area: area, name: "open-failure-shows-a-classified-error") {
                let harness = ConnectionManagerHarness(label: "fail")
                let model = harness.model

                var broken = ConnectionProfile(name: "nothing-listening", environment: .dev)
                broken.uriString = DevServers.refused
                broken.group = "Personal"
                harness.store.upsert(broken)

                model.open(broken)
                try await harness.wait(
                    until: { model.rowFailures[broken.id] != nil },
                    label: "classified failure",
                    timeout: 40
                )
                let failure = try expectUnwrap(model.rowFailures[broken.id], "row failure")
                try expect(
                    failure.headline == "Network unreachable" || failure.headline == "Timed out",
                    "a refused connection must classify as network/timeout, got '\(failure.headline)'"
                )
                try expect(!failure.detail.isEmpty, "the error chip needs a detail line for its popover")
                guard case .failed = model.status(for: broken.id) else {
                    throw SelfTestFailure("row status is not .failed after a failed open")
                }

                model.dismissFailure(id: broken.id)
                try expectEqual(model.status(for: broken.id), .idle, "dismissing the chip")
                harness.cleanUp()
            },

            // MARK: Remove (CONN-6 / CONN-9 / STATE-4)

            SelfTestCase.mainActor(area: area, name: "remove-confirms-and-purges-secrets") {
                let harness = ConnectionManagerHarness(label: "remove")
                let model = harness.model
                let profile = try expectUnwrap(
                    harness.store.profiles.first { $0.name == "acme-prod" }, "acme-prod"
                )
                harness.secrets.set("pw-to-be-purged", profileID: profile.id)
                try expect(harness.secrets.hasSecret(profileID: profile.id), "secret was not stored")

                let removal = Task { await model.remove(profile) }
                try await harness.wait(until: { harness.confirms.current != nil }, label: "confirm dialog")

                let request = try expectUnwrap(harness.confirms.current, "confirmation request")
                try expect(request.prodWeight, "a prod profile must get the STATE-4 PROD weight")
                try expect(request.title.contains("acme-prod"), "the dialog must name the connection")
                try expect(
                    request.message.contains("Keychain"),
                    "the dialog must say the Keychain secret goes too"
                )

                // Cancelling changes nothing.
                harness.confirms.resolve(.cancel)
                await removal.value
                try expect(harness.store.profile(id: profile.id) != nil, "Cancel removed the profile anyway")
                try expect(harness.secrets.hasSecret(profileID: profile.id), "Cancel purged the secret anyway")

                let confirmed = Task { await model.remove(profile) }
                try await harness.wait(until: { harness.confirms.current != nil }, label: "confirm dialog again")
                harness.confirms.resolve(.confirm)
                await confirmed.value

                try expect(harness.store.profile(id: profile.id) == nil, "the profile was not removed")
                try expect(
                    !harness.secrets.hasSecret(profileID: profile.id),
                    "CONN-6: removing a profile must delete its secrets"
                )
                try expectEqual(harness.store.profiles.count, 5, "profile count after removal")
                try expect(
                    model.visibleProfiles.contains { $0.id == model.selectedID },
                    "the selection was left dangling after a removal"
                )
                harness.cleanUp()
            },

            // MARK: Copy

            SelfTestCase.mainActor(area: area, name: "row-summary-and-relative-time-read-as-designed") {
                let harness = ConnectionManagerHarness(label: "copy")
                let model = harness.model

                let staging = try expectUnwrap(
                    harness.store.profiles.first { $0.name == "acme-staging" }, "acme-staging"
                )
                let summary = model.summary(for: staging)
                try expect(summary.contains("rs0"), "the summary must carry the replica set: \(summary)")
                try expect(summary.contains(" · "), "the summary must be middle-dot separated: \(summary)")
                try expect(!summary.contains("kalaki-pw"), "the summary leaked a password: \(summary)")

                let now = Date(timeIntervalSince1970: 1_800_000_000)
                try expectEqual(ConnectionRelativeTime.text(for: nil, now: now), "never opened", "nil")
                try expectEqual(
                    ConnectionRelativeTime.text(for: now.addingTimeInterval(-30), now: now), "just now", "30 s"
                )
                try expectEqual(
                    ConnectionRelativeTime.text(for: now.addingTimeInterval(-6 * 3600), now: now), "6 h ago", "6 h"
                )
                try expectEqual(
                    ConnectionRelativeTime.text(for: now.addingTimeInterval(-2 * 86_400), now: now), "2 d ago", "2 d"
                )
                try expectEqual(
                    ConnectionRelativeTime.text(for: now.addingTimeInterval(-21 * 86_400), now: now), "3 w ago", "3 w"
                )
                try expectEqual(
                    ConnectionRelativeTime.text(for: now.addingTimeInterval(-60 * 86_400), now: now), "2 mo ago", "2 mo"
                )
                harness.cleanUp()
            },
        ]
    }
}

// MARK: - Harness

/// A disposable manager wired to a scratch profile store, an isolated session hub and an
/// in-memory secrets backend, so a self-test never touches the user's real connections,
/// the app's live sessions or the login Keychain.
@MainActor
final class ConnectionManagerHarness {

    let directory: URL
    let store: ProfilesStore
    let hub: SessionHub
    let secrets: SecretsStore
    let toasts: ToastCenter
    let confirms: ConfirmCenter
    let model: ConnectionManagerModel

    init(label: String) {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-selftest-manager-\(label)-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
        hub = SessionHub()
        secrets = SecretsStore(backend: InMemorySecretsBackend())
        toasts = ToastCenter()
        confirms = ConfirmCenter()
        confirms.prodDelaySeconds = 0

        for profile in ConnectionManagerFixtures.designSixProfiles() {
            store.upsert(profile)
        }

        model = ConnectionManagerModel(
            store: store, hub: hub, secrets: secrets, toasts: toasts, confirms: confirms
        )
    }

    /// Polls `condition` on the main actor until it holds or `timeout` seconds elapse.
    func wait(
        until condition: @MainActor () -> Bool,
        label: String,
        timeout: TimeInterval = 20
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        throw SelfTestFailure("timed out after \(Int(timeout)) s waiting for \(label)")
    }

    func cleanUp() {
        model.cancelAllConnects()
        try? FileManager.default.removeItem(at: directory)
    }

    /// A Compass favourites export with one deliberately unusable entry.
    static let compassExportJSON = """
    {
      "connections": [
        {
          "favorite": { "name": "compass-local", "color": "color3" },
          "connectionOptions": { "connectionString": "mongodb://127.0.0.1:27017/?readPreference=primary" }
        },
        {
          "favorite": { "name": "compass-atlas", "color": "#7A9BBF" },
          "connectionOptions": { "connectionString": "mongodb+srv://cluster0.hx2f1.mongodb.net/" }
        },
        {
          "favorite": { "name": "broken" },
          "connectionOptions": { "connectionString": "not a mongodb uri" }
        }
      ]
    }
    """
}

/// Secrets backend used by the self-tests and snapshots: same contract as the Keychain, no
/// login-keychain side effects and no authorisation prompts in an unattended run.
final class InMemorySecretsBackend: SecretsBackend, @unchecked Sendable {

    private var storage: [String: String] = [:]

    func set(_ secret: String, for key: String) throws { storage[key] = secret }
    func secret(for key: String) throws -> String? { storage[key] }
    func delete(for key: String) throws { storage.removeValue(forKey: key) }

    @discardableResult
    func deleteAll() -> Bool {
        storage.removeAll()
        return true
    }

    func keys() -> [String] { Array(storage.keys) }
}
