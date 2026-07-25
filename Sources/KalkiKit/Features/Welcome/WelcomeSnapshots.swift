import Foundation
import SwiftUI

// MARK: - Harness fixtures

/// Profiles and view models used by the snapshot harness and the SwiftUI previews.
///
/// These are **not** app data: nothing here is reachable from the running app, the stores are
/// created in a throwaway temporary directory, and every URI is one of the real dev endpoints
/// from `DevServers` so the rendered rows show strings the app genuinely connects to.
@MainActor
enum WelcomeSnapshotFixtures {

    /// Fixed clock so "2 d ago" renders identically on every run.
    nonisolated static let now = Date(timeIntervalSince1970: 1_770_000_000)

    /// Secrets backend that never touches the real Keychain (a snapshot run must not prompt).
    private struct EphemeralSecretsBackend: SecretsBackend {
        final class Box: @unchecked Sendable { var values: [String: String] = [:] }
        let box = Box()
        func set(_ secret: String, for key: String) throws { box.values[key] = secret }
        func secret(for key: String) throws -> String? { box.values[key] }
        func delete(for key: String) throws { box.values[key] = nil }
        @discardableResult func deleteAll() -> Bool { box.values.removeAll(); return true }
        func keys() -> [String] { Array(box.values.keys) }
    }

    /// An isolated store in a fresh temporary directory.
    static func makeStore(_ profiles: [ConnectionProfile] = []) -> ProfilesStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalki-welcome-fixture-\(UUID().uuidString)", isDirectory: true)
        let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
        for profile in profiles { store.upsert(profile) }
        return store
    }

    /// Puts the process into the state the running app is in: the shell commands the welcome
    /// footer links to are registered, and the connection editor is installed. A snapshot then
    /// shows the window as the user sees it rather than with its links disabled.
    static func installShellEnvironment(editorAvailable: Bool = true) {
        AppActions.shared.register(.connectionManager) {}
        ConnectionEditorLaunch.provider = editorAvailable ? { _ in } : nil
        // `ConnectionEditorLaunch.isAvailable` is `provider != nil || canPerform(.newConnection)`,
        // so nilling the provider alone does not produce the unavailable state — the menu-bar
        // command would still service the click. Both routes have to be closed or the
        // `editor-unavailable` snapshot renders an identical copy of the ordinary empty state.
        if editorAvailable {
            AppActions.shared.register(.newConnection) {}
        } else {
            AppActions.shared.unregister(.newConnection)
        }
    }

    static func makeModel(_ profiles: [ConnectionProfile] = [], editorAvailable: Bool = true) -> WelcomeViewModel {
        installShellEnvironment(editorAvailable: editorAvailable)
        return WelcomeViewModel(
            profiles: makeStore(profiles),
            secrets: SecretsStore(backend: EphemeralSecretsBackend()),
            hub: SessionHub(),
            toasts: ToastCenter()
        )
    }

    // MARK: Profiles (real dev-server endpoints)

    static var localDev: ConnectionProfile {
        var profile = ConnectionProfile(
            name: "local-dev",
            environment: .dev,
            colorTag: .steel,
            uriString: DevServers.standalone,
            lastUsedAt: now.addingTimeInterval(-90)
        )
        profile.advanced.defaultDatabase = DevServers.Seeded.shop
        return profile
    }

    static var replicaStaging: ConnectionProfile {
        ConnectionProfile(
            name: "rs0-staging",
            environment: .staging,
            colorTag: .amber,
            uriString: DevServers.replicaSet,
            lastUsedAt: now.addingTimeInterval(-4 * 3600)
        )
    }

    static var authProd: ConnectionProfile {
        var profile = ConnectionProfile(
            name: "auth-prod",
            environment: .prod,
            colorTag: .terracotta,
            isReadOnly: true,
            uriString: "mongodb://reader@127.0.0.1:27021/?authSource=admin",
            lastUsedAt: now.addingTimeInterval(-2 * 86_400)
        )
        profile.authMethod = .scramUserPass
        profile.username = "reader"
        profile.authDatabase = "admin"
        return profile
    }

    static var populated: [ConnectionProfile] { [localDev, replicaStaging, authProd] }

    /// Model with the three rows, first one selected — the 2a default.
    static func populatedModel() -> WelcomeViewModel {
        let model = makeModel(populated)
        model.selectedID = model.recents.first?.id
        return model
    }

    /// The 2a default with the selection moved down one row by the keyboard.
    static func movedSelectionModel() -> WelcomeViewModel {
        let model = populatedModel()
        model.moveSelection(by: 1)
        return model
    }

    /// The 2a default mid-connect on the selected row.
    static func connectingModel() -> WelcomeViewModel {
        let model = populatedModel()
        if let id = model.selectedID { model.setPhase(.connecting, for: id) }
        return model
    }

    /// The 2a default after the selected row failed with the live refusal error.
    static func failedModel() -> WelcomeViewModel {
        let model = populatedModel()
        if let id = model.selectedID { model.setPhase(.failed(refusedError), for: id) }
        return model
    }

    static func emptyModel(editorAvailable: Bool = true) -> WelcomeViewModel {
        makeModel(editorAvailable: editorAvailable)
    }

    /// The 2b state after a paste that was not a MongoDB connection string.
    static func pasteFailureModel() -> WelcomeViewModel {
        let model = emptyModel()
        model.handlePasted("not a connection string")
        return model
    }

    /// The connection-refused error the live `mongodb://127.0.0.1:27099` endpoint produces —
    /// built through the same classifier the service layer uses, so the chip shows real copy.
    static let refusedError = MongoErrorClassifier.fromPOSIX(.ECONNREFUSED)
}

// MARK: - Cases

/// Snapshot coverage for the welcome window (design 2a / 2b).
///
/// Register with `+ WelcomeSnapshots.cases` in `Support/Registry.swift`.
enum WelcomeSnapshots {

    private static let windowSize = CGSize(width: Theme.welcomeWidth, height: Theme.welcomeHeight)
    private static let fixedNow = WelcomeSnapshotFixtures.now

    static var cases: [SnapshotCase] {
        [
            SnapshotCase(name: "welcome-recents", size: windowSize) {
                WelcomeView(model: WelcomeSnapshotFixtures.populatedModel(), now: fixedNow)
            },

            SnapshotCase(name: "welcome-recents-selection-moved", size: windowSize) {
                WelcomeView(model: WelcomeSnapshotFixtures.movedSelectionModel(), now: fixedNow)
            },

            SnapshotCase(name: "welcome-recents-connecting", size: windowSize) {
                WelcomeView(model: WelcomeSnapshotFixtures.connectingModel(), now: fixedNow)
            },

            SnapshotCase(name: "welcome-recents-error", size: windowSize) {
                WelcomeView(model: WelcomeSnapshotFixtures.failedModel(), now: fixedNow)
            },

            SnapshotCase(name: "welcome-error-details", size: CGSize(width: 380, height: 220)) {
                ConnectionErrorDetails(
                    error: WelcomeSnapshotFixtures.refusedError,
                    retry: {},
                    dismiss: {}
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Theme.sheetBackground)
            },

            SnapshotCase(name: "welcome-empty", size: windowSize) {
                WelcomeView(model: WelcomeSnapshotFixtures.emptyModel(), now: fixedNow)
            },

            SnapshotCase(name: "welcome-empty-paste-error", size: windowSize) {
                WelcomeView(model: WelcomeSnapshotFixtures.pasteFailureModel(), now: fixedNow)
            },

            SnapshotCase(name: "welcome-empty-editor-unavailable", size: windowSize) {
                WelcomeView(model: WelcomeSnapshotFixtures.emptyModel(editorAvailable: false), now: fixedNow)
            },
        ]
    }
}
