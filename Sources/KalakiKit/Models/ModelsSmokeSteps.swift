import Foundation

/// Smoke coverage for the persistence layer inside the booted app: the real shared stores load
/// from the real `~/Library/Application Support/Kalaki` without error, and the Keychain answers
/// from inside the GUI process.
///
/// Read-only by design — nothing here writes to the user's files.
enum ModelsSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "models/shared-stores-load") {
                try expect(
                    ProfilesStore.shared.lastError == nil,
                    "ProfilesStore failed to load: \(ProfilesStore.shared.lastError ?? "")"
                )
                try expect(
                    HistoryStore.shared.lastError == nil,
                    "HistoryStore failed to load: \(HistoryStore.shared.lastError ?? "")"
                )
                let limit = SettingsStore.shared.defaultQueryLimit
                try expect(limit > 0, "SettingsStore reported a nonsensical query limit: \(limit)")
            },

            SmokeStep(name: "models/keychain-answers-in-app") {
                let previousService = KeychainVault.serviceName
                KeychainVault.serviceName = "app.kalaki.secrets.smoke"
                defer {
                    KeychainVault.deleteAll()
                    KeychainVault.serviceName = previousService
                }
                let key = KeychainVault.key(profileID: UUID(), field: .password)
                try KeychainVault.setSecret("smoke", for: key)
                try expectEqual(KeychainVault.secret(for: key), "smoke", "secret read back in-app")
                try KeychainVault.deleteSecret(for: key)
                try expect(KeychainVault.secret(for: key) == nil, "secret survived deletion")
            },
        ]
    }
}
