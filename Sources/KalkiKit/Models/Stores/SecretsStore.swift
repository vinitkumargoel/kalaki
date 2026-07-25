import Combine
import Foundation

/// Where a secret can live. The Keychain is the only persistent home (CONN-6); the in-memory
/// fallback exists solely so a user who denies Keychain access can still finish the session.
enum SecretStorageLocation: Equatable, Sendable {
    case keychain
    /// Kept in memory for this launch only, with the reason the Keychain refused.
    case sessionOnly(reason: String)

    var isPersistent: Bool { self == .keychain }
}

/// The persistence behind ``SecretsStore``. Injectable so the denial path can be tested without
/// asking the user to click Deny.
protocol SecretsBackend {
    func set(_ secret: String, for key: String) throws
    func secret(for key: String) throws -> String?
    /// Whether a secret exists, for backends where that is cheaper than reading it.
    func hasSecret(for key: String) throws -> Bool
    func delete(for key: String) throws
    @discardableResult func deleteAll() -> Bool
    func keys() -> [String]
}

extension SecretsBackend {
    /// For an in-memory backend a read costs nothing, so presence is just a read. Only the
    /// Keychain needs to override this, because there a read is a decrypt.
    func hasSecret(for key: String) throws -> Bool { try secret(for: key) != nil }
}

/// Production backend: the real macOS Keychain.
struct KeychainSecretsBackend: SecretsBackend {
    func set(_ secret: String, for key: String) throws { try KeychainVault.setSecret(secret, for: key) }
    func secret(for key: String) throws -> String? { try KeychainVault.secretResult(for: key) }
    func hasSecret(for key: String) throws -> Bool { try KeychainVault.hasSecretResult(for: key) }
    func delete(for key: String) throws { try KeychainVault.deleteSecret(for: key) }
    @discardableResult func deleteAll() -> Bool { KeychainVault.deleteAll() }
    func keys() -> [String] { KeychainVault.storedKeys() }
}

/// The app's single door to secrets.
///
/// Writes go to the Keychain. If the Keychain refuses — the user clicked Deny, or it is locked —
/// the secret is held in memory for this launch only and ``lastWarning`` carries the copy for the
/// warning toast, so the connection still works and the user is told the truth (CONN-6, STATE-3).
@MainActor
final class SecretsStore: ObservableObject {

    static let shared = SecretsStore()

    /// Keys currently held in memory because the Keychain was unavailable.
    @Published private(set) var sessionOnlyKeys: Set<String> = []

    /// Copy for the warning toast, cleared once a write succeeds persistently.
    @Published private(set) var lastWarning: String?

    private let backend: SecretsBackend
    private var sessionSecrets: [String: String] = [:]

    init(backend: SecretsBackend = KeychainSecretsBackend()) {
        self.backend = backend
    }

    // MARK: - Access

    /// Stores a secret, reporting where it actually landed.
    @discardableResult
    func set(_ secret: String, profileID: UUID, field: KeychainVault.Field = .password) -> SecretStorageLocation {
        let key = KeychainVault.key(profileID: profileID, field: field)
        guard !secret.isEmpty else {
            forget(profileID: profileID, field: field)
            return .keychain
        }
        do {
            try backend.set(secret, for: key)
            sessionSecrets.removeValue(forKey: key)
            sessionOnlyKeys.remove(key)
            lastWarning = nil
            return .keychain
        } catch {
            sessionSecrets[key] = secret
            sessionOnlyKeys.insert(key)
            let reason = error.localizedDescription
            lastWarning = "\(field.title) could not be saved to the Keychain — "
                + "it will be used for this session only. \(reason)"
            return .sessionOnly(reason: reason)
        }
    }

    /// Reads a secret, preferring the Keychain and falling back to this session's memory.
    func secret(profileID: UUID, field: KeychainVault.Field = .password) -> String? {
        let key = KeychainVault.key(profileID: profileID, field: field)
        if let stored = (try? backend.secret(for: key)) ?? nil { return stored }
        return sessionSecrets[key]
    }

    /// Whether a secret is on file. Deliberately *not* `secret(...) != nil`: this is asked from
    /// display-string builders and from view-model construction, which must stay cheap and must
    /// never be able to raise a Keychain panel. The backend answers from the item's presence, so
    /// nothing is decrypted to produce a yes or a no.
    func hasSecret(profileID: UUID, field: KeychainVault.Field = .password) -> Bool {
        let key = KeychainVault.key(profileID: profileID, field: field)
        if let stored = try? backend.hasSecret(for: key), stored { return true }
        return sessionSecrets[key] != nil
    }

    /// True when this profile's secret only exists in memory — the UI shows a warning note.
    func isSessionOnly(profileID: UUID, field: KeychainVault.Field = .password) -> Bool {
        sessionOnlyKeys.contains(KeychainVault.key(profileID: profileID, field: field))
    }

    // MARK: - Removal

    func forget(profileID: UUID, field: KeychainVault.Field) {
        let key = KeychainVault.key(profileID: profileID, field: field)
        try? backend.delete(for: key)
        sessionSecrets.removeValue(forKey: key)
        sessionOnlyKeys.remove(key)
    }

    /// Called when a profile is deleted (CONN-6).
    func forgetAll(profileID: UUID) {
        for field in KeychainVault.Field.allCases { forget(profileID: profileID, field: field) }
    }

    /// "Forget all Keychain secrets…" (SET-5). Returns the number of stored items removed.
    @discardableResult
    func forgetEverything() -> Int {
        let count = backend.keys().count + sessionSecrets.count
        backend.deleteAll()
        sessionSecrets.removeAll()
        sessionOnlyKeys.removeAll()
        lastWarning = nil
        return count
    }

    /// Dismisses the session-only warning after the toast has been shown.
    func clearWarning() { lastWarning = nil }
}
