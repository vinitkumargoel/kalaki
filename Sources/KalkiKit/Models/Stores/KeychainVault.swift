import Foundation
import Security

/// Every secret Kalki stores lives here and nowhere else (CONN-6, NFR-4): generic-password
/// items in the real macOS Keychain, service `com.kalkidb.secrets`, account
/// `<profileID>.<field>`.
///
/// Nothing in this type is fatal. A denied or locked Keychain returns `nil` / throws a
/// ``KeychainError`` the caller turns into a warning toast and a session-only secret.
enum KeychainVault {

    /// Keychain service. Tests point this at their own service so a `deleteAll()` can never
    /// touch the user's real secrets.
    static var serviceName = "com.kalkidb.secrets"

    /// The secret kinds a profile can own.
    enum Field: String, CaseIterable, Sendable {
        case password
        case sshPassword
        case keyPassphrase

        var title: String {
            switch self {
            case .password: return "Password"
            case .sshPassword: return "SSH password"
            case .keyPassphrase: return "Key passphrase"
            }
        }
    }

    /// A `SecItem` failure, carrying the OSStatus so the UI can distinguish "user clicked Deny"
    /// from "keychain is locked".
    struct KeychainError: LocalizedError, Equatable {
        let status: OSStatus
        let operation: String

        var errorDescription: String? {
            let detail = SecCopyErrorMessageString(status, nil) as String? ?? "OSStatus \(status)"
            return "Keychain \(operation) failed: \(detail)"
        }

        /// The user denied access, or the keychain is locked / unavailable — the caller should
        /// degrade to a session-only secret and warn.
        var isAccessDenied: Bool {
            status == errSecAuthFailed
                || status == errSecInteractionNotAllowed
                || status == errSecUserCanceled
                || status == errSecInteractionRequired
        }
    }

    // MARK: - Keys

    /// `"<profileID>.<field>"` — the account under which a secret is filed.
    static func key(profileID: UUID, field: Field) -> String {
        "\(profileID.uuidString).\(field.rawValue)"
    }

    // MARK: - CRUD

    /// Stores (or replaces) a secret. An empty string deletes the item instead of writing it.
    static func setSecret(_ secret: String, for key: String) throws {
        guard !secret.isEmpty else {
            try deleteSecret(for: key)
            return
        }
        let data = Data(secret.utf8)
        let query = baseQuery(account: key)

        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            [kSecValueData as String: data] as CFDictionary
        )
        if updateStatus == errSecSuccess { return }
        if updateStatus != errSecItemNotFound {
            throw KeychainError(status: updateStatus, operation: "update")
        }

        var insert = query
        insert[kSecValueData as String] = data
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlocked
        insert[kSecAttrLabel as String] = "Kalki — \(key)"
        let addStatus = SecItemAdd(insert as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw KeychainError(status: addStatus, operation: "save")
        }
    }

    /// Reads a secret. Returns `nil` when the item is absent **or** unreadable; use
    /// ``secretResult(for:)`` when the caller needs to tell those apart.
    static func secret(for key: String) -> String? {
        try? secretResult(for: key)
    }

    /// Reads a secret, throwing when the Keychain refused (denied / locked) rather than when the
    /// item simply does not exist (that returns `nil`).
    static func secretResult(for key: String) throws -> String? {
        var query = baseQuery(account: key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else { return nil }
            return String(decoding: data, as: UTF8.self)
        case errSecItemNotFound:
            return nil
        default:
            throw KeychainError(status: status, operation: "read")
        }
    }

    /// Deletes one secret. Deleting something that is not there succeeds.
    static func deleteSecret(for key: String) throws {
        let status = SecItemDelete(baseQuery(account: key) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status, operation: "delete")
        }
    }

    /// Removes every secret belonging to a profile — called whenever a profile is removed
    /// (CONN-6). Best effort: a failure on one field never blocks the others.
    static func deleteSecrets(profileID: UUID) {
        for field in Field.allCases {
            try? deleteSecret(for: key(profileID: profileID, field: field))
        }
    }

    /// "Forget all Keychain secrets…" (SET-5). Removes every item Kalki owns in this service.
    ///
    /// A single `SecItemDelete` scoped to the service only removes one item per call on the
    /// file-based keychain, so this enumerates and deletes until nothing is left.
    /// Returns `true` when the service really is empty afterwards.
    @discardableResult
    static func deleteAll() -> Bool {
        var remaining = storedKeys()
        var passes = 0
        while !remaining.isEmpty, passes < 64 {
            for key in remaining { try? deleteSecret(for: key) }
            remaining = storedKeys()
            passes += 1
        }
        return remaining.isEmpty
    }

    /// Whether a profile currently has a stored password — drives the masked password field
    /// and the "stored in the macOS Keychain" note.
    static func hasSecret(profileID: UUID, field: Field = .password) -> Bool {
        (try? hasSecretResult(for: key(profileID: profileID, field: field))) ?? false
    }

    /// Whether an item exists, **without reading it**.
    ///
    /// This asks for attributes and explicitly *not* `kSecValueData`. That distinction is not a
    /// micro-optimisation: requesting the data makes securityd decrypt the item, and decrypting an
    /// item whose ACL does not already name this binary puts up the "wants to access your
    /// keychain" panel. A question as small as "is there a password on file?" must never be able
    /// to raise a dialog — the answer is in the item's presence, not in its contents.
    ///
    /// `kSecUseAuthenticationUISkip` closes the other half of the same hole. Without it, a process
    /// that cannot show or answer that panel — a self-test, a snapshot render, `swift run` — waits
    /// on securityd forever, and a presence check silently becomes a hang. With it the call
    /// returns `errSecInteractionNotAllowed`, which ``KeychainError/isAccessDenied`` already
    /// classifies, so the caller degrades honestly instead of stopping.
    static func hasSecretResult(for key: String) throws -> Bool {
        var query = baseQuery(account: key)
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = false
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecUseAuthenticationUI as String] = kSecUseAuthenticationUISkip

        let status = SecItemCopyMatching(query as CFDictionary, nil)
        switch status {
        case errSecSuccess:
            return true
        case errSecItemNotFound:
            return false
        default:
            throw KeychainError(status: status, operation: "presence check")
        }
    }

    /// Accounts Kalki owns in this service, sorted — used by the self-tests and by
    /// "Forget all secrets" to report how many items were removed.
    static func storedKeys() -> [String] {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let entries = item as? [[String: Any]] else { return [] }
        return entries.compactMap { $0[kSecAttrAccount as String] as? String }.sorted()
    }

    // MARK: - Private

    private static func baseQuery(account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
        ]
    }
}
