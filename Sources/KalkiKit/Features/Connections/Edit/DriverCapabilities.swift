import Foundation

/// What the bundled MongoDB driver can actually perform — the one place the editor's pickers,
/// its inline warnings and the connection test all read from.
///
/// Kalki models more of MongoDB's connection surface than MongoKitten implements. Deleting the
/// extra model would be the wrong fix: the driver fork that enables these is a planned
/// subproject (GAPS.md §1.2 and §1.3), and a user who already saved an X.509 profile must still
/// be able to load it, edit it and save it unchanged. So the model stays and the *UI* is gated
/// here — visible, disabled, and explicit about why.
///
/// Verified by reading the vendored driver in `.build/checkouts/MongoKitten/`:
///
/// - `Sources/MongoClient/Authenticate.swift:7–44` — `authenticate(to:serverHandshake:with:)`
///   switches over `ConnectionSettings.Authentication` and handles only `.auto`, `.scramSha1`,
///   `.scramSha256` and `.mongoDBCR`. `.auto` itself resolves to SCRAM-SHA-1/-256 or throws;
///   line 33 raises `MongoAuthenticationError(reason: .unsupportedAuthenticationMechanism)` for
///   everything else. There is no MONGODB-X509, PLAIN, GSSAPI or MONGODB-AWS path at all.
/// - `Sources/MongoClient/Connection.swift:206–212` — the channel initialiser starts from
///   `TLSConfiguration.clientDefault` and sets `trustRoots` from `sslCaCertificate` /
///   `sslCaCertificatePath`. That is the whole TLS configuration: `certificateChain` and
///   `privateKey` are never assigned, so a client certificate is loaded by nobody.
/// - `Sources/MongoCore/Primitives/ConnectionSettings.swift:293–305` — `tlsCAFile` is parsed
///   into `sslCaCertificatePath`, which is why the CA field genuinely works. The `tlsInsecure`
///   branch beside it is commented out, `tlsAllowInvalidCertificates` is not parsed at all, and
///   the `sslVerify` value that *is* parsed lands in `verifySSLCertificates`, which nothing reads.
///
/// After a driver bump, re-read those three places before relaxing anything below.
enum DriverCapabilities {

    /// How the UI names the driver when it explains a limit.
    static let driverName = "MongoKitten"

    /// Appended to a disabled entry in a pop-up menu: macOS does not reliably show a tooltip on a
    /// disabled menu item, so the menu has to read honestly on its own.
    static let unavailableSuffix = " — unavailable"

    // MARK: - Authentication

    /// The method the editor steers an unsupported profile towards.
    static let fallbackMethod: AuthMethod = .scramUserPass

    /// Whether `Authenticate.swift` can actually perform this method.
    static func supports(_ method: AuthMethod) -> Bool {
        switch method {
        case .none, .scramUserPass:
            return true
        case .x509, .ldap, .kerberos, .awsIAM:
            return false
        }
    }

    /// Tooltip for a disabled entry in the Method pop-up. `nil` when the method works.
    static func unavailabilityNote(for method: AuthMethod) -> String? {
        guard !supports(method) else { return nil }
        let mechanism = method.uriMechanism.map { " (\($0))" } ?? ""
        return "The bundled \(driverName) driver authenticates with SCRAM only. "
            + "\(method.title)\(mechanism) support is planned."
    }

    /// Persistent banner copy for a profile that *already* selects a dead mechanism.
    ///
    /// It has to say three things: the connection will fail, what to pick instead, and that the
    /// setting is not being taken away — otherwise the honest thing looks like data loss.
    static func selectionWarning(for method: AuthMethod) -> String? {
        guard !supports(method) else { return nil }
        return "\(method.title) will not connect: the bundled \(driverName) driver authenticates "
            + "with SCRAM only, so the handshake fails before any query runs. Switch to "
            + "“\(fallbackMethod.title)” to connect today — this setting is kept either way."
    }

    /// What the connection test says to do about it (second line of the failure panel).
    static func remedy(for method: AuthMethod) -> String? {
        guard !supports(method) else { return nil }
        return "Switch to “\(fallbackMethod.title)” to connect today; the setting is kept."
    }

    /// The classified failure Kalki raises *instead of* letting the driver reach its opaque
    /// `unsupportedAuthenticationMechanism` seconds into a handshake. `nil` when the method works.
    ///
    /// Classified as ``KalkiError/auth(_:)`` because that is what it is — the mechanism, not the
    /// network, is the problem — and the message names the mechanism so the raw details are
    /// useful on their own.
    static func connectionFailure(for method: AuthMethod) -> KalkiError? {
        guard !supports(method) else { return nil }
        let mechanism = method.uriMechanism.map { " (\($0))" } ?? ""
        return .auth(
            "\(method.title)\(mechanism) is not implemented by the bundled \(driverName) driver, "
                + "which performs SCRAM-SHA-1 and SCRAM-SHA-256 only. Nothing was sent to the server."
        )
    }

    // MARK: - TLS

    /// The TLS controls the editor offers, split by whether the driver honours them.
    enum TLSFeature: String, CaseIterable, Hashable, Sendable {
        case certificateAuthorityFile
        case clientCertificate
        case clientKey
        case clientKeyPassphrase
        case allowInvalidCertificates

        /// How a sentence refers to this setting.
        var phrase: String {
            switch self {
            case .certificateAuthorityFile: return "the CA file"
            case .clientCertificate: return "the client certificate"
            case .clientKey: return "the client key"
            case .clientKeyPassphrase: return "the client key passphrase"
            case .allowInvalidCertificates: return "“Allow invalid certificates”"
            }
        }
    }

    /// Whether the driver reads this setting when it builds its `TLSConfiguration`.
    ///
    /// The CA file is the one that works — over-disabling here would be as dishonest as the
    /// original over-promising.
    static func supports(_ feature: TLSFeature) -> Bool {
        switch feature {
        case .certificateAuthorityFile:
            return true
        case .clientCertificate, .clientKey, .clientKeyPassphrase, .allowInvalidCertificates:
            return false
        }
    }

    /// Tooltip for a disabled TLS control. `nil` when the control works.
    static func unavailabilityNote(for feature: TLSFeature) -> String? {
        switch feature {
        case .certificateAuthorityFile:
            return nil
        case .clientCertificate:
            return "The bundled \(driverName) driver builds its TLS configuration from the CA file "
                + "alone — it never loads a client certificate chain. Mutual TLS is planned."
        case .clientKey:
            return "The bundled \(driverName) driver never loads a client private key, so this "
                + "file would go unread. Mutual TLS is planned."
        case .clientKeyPassphrase:
            return "There is no client key to unlock: the bundled \(driverName) driver never "
                + "loads one. Mutual TLS is planned."
        case .allowInvalidCertificates:
            return "The bundled \(driverName) driver always verifies the server certificate — its "
                + "tlsInsecure handling is commented out and tlsAllowInvalidCertificates is never "
                + "parsed. Turning verification off is planned."
        }
    }

    /// The ignored TLS settings a form has actually switched on, in tab order.
    ///
    /// Only meaningful with TLS enabled — with TLS off the driver builds no TLS configuration at
    /// all and there is nothing to be misled about. The key passphrase is shared with the SSH tab,
    /// so it only counts as a *TLS* setting when there is a certificate or key for it to unlock.
    static func ignoredTLSSettings(in form: ConnectionForm) -> [TLSFeature] {
        guard form.tlsEnabled else { return [] }
        var found: [TLSFeature] = []
        let hasClientMaterial = !form.tlsCertificatePath.isEmpty || !form.tlsKeyPath.isEmpty
        if !form.tlsCertificatePath.isEmpty { found.append(.clientCertificate) }
        if !form.tlsKeyPath.isEmpty { found.append(.clientKey) }
        if hasClientMaterial, !form.keyPassphrase.isEmpty { found.append(.clientKeyPassphrase) }
        if form.tlsAllowInvalidCertificates { found.append(.allowInvalidCertificates) }
        return found
    }

    /// Persistent banner copy for a profile carrying TLS settings the driver drops on the floor.
    static func warning(forIgnored features: [TLSFeature]) -> String? {
        guard !features.isEmpty else { return nil }
        let list = englishList(features.map(\.phrase))
        return "The bundled \(driverName) driver ignores \(list): it builds its TLS configuration "
            + "from the CA file alone. The connection is made as if \(features.count == 1 ? "it were" : "they were") "
            + "not set — the values are still saved."
    }

    /// `a`, `a and b`, `a, b and c`.
    private static func englishList(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        default: return items.dropLast().joined(separator: ", ") + " and " + (items.last ?? "")
        }
    }
}
