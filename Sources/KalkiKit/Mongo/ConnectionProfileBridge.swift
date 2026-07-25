import Foundation

/// Adapts T02's `ConnectionProfile` to the service layer's ``MongoTarget``.
///
/// The conformance lives here rather than in `Models/` on purpose: `Mongo/` may depend on
/// `Models/`, but the service layer must stay usable (and testable) with a bare `MongoTarget`, so
/// the dependency only ever points this way. This is the entire integration surface between the
/// two — `MongoSession(profile:secret:)` compiles because of these ten lines.
extension ConnectionProfile: MongoConnectionDescribing {

    /// Everything ``MongoSession`` needs, taken from the profile and its advanced options.
    ///
    /// The URI is the stored, password-free one (CONN-6/NFR-4); the secret is passed separately
    /// and spliced in by ``MongoURIRewriter`` at connect time.
    public var mongoTarget: MongoTarget {
        MongoTarget(
            id: id,
            name: name,
            uri: uriString,
            isReadOnly: isReadOnly,
            isProduction: environment == .prod,
            defaultDatabase: advanced.defaultDatabase,
            connectTimeoutMS: advanced.connectTimeoutMS ?? 10_000,
            socketTimeoutMS: advanced.socketTimeoutMS ?? 30_000,
            applicationName: advanced.appName ?? "Kalki",
            // Matches `SettingsStore.Defaults.maxReconnectAttempts`; call sites that can reach the
            // main actor should prefer `mongoTarget(applying:)` so the user's setting wins.
            maximumReconnectAttempts: 5,
            ssh: sshTunnelOptions
        )
    }

    /// The SSH tab, in the shape the service layer wants (CONN-4).
    ///
    /// `nil` unless the toggle is on *and* the two fields that make a tunnel possible are filled
    /// in. An enabled-but-blank configuration would otherwise become an ssh invocation with no
    /// destination, which fails with a message about the wrong thing; the edit sheet already
    /// validates both fields, so this is the belt for a profile edited by hand on disk.
    var sshTunnelOptions: SSHTunnelOptions? {
        guard ssh.isEnabled else { return nil }
        let host = ssh.host.trimmingCharacters(in: .whitespaces)
        let user = ssh.user.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty, !user.isEmpty else { return nil }
        return SSHTunnelOptions(
            host: host,
            port: ssh.port,
            user: user,
            authKind: ssh.authKind == .password ? .password : .privateKey,
            privateKeyPath: ssh.privateKeyPath
        )
    }

    /// The same target with the user's auto-reconnect preference applied (CONN-7 / STATE-6).
    ///
    /// `mongoTarget` has to stay non-isolated — the service layer builds targets off the main
    /// actor — so the Settings values are folded in here, at the main-actor call sites that open
    /// sessions. Without this the Settings › Connections toggle and stepper wrote to disk and
    /// changed nothing: every session reconnected five times regardless.
    @MainActor
    func mongoTarget(applying settings: SettingsStore) -> MongoTarget {
        var target = mongoTarget
        target.maximumReconnectAttempts = settings.autoReconnectEnabled
            ? max(0, settings.maxReconnectAttempts)
            : 0
        return target
    }
}
