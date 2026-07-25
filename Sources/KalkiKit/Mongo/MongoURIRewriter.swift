import Foundation
import MongoCore

/// Builds the `ConnectionSettings` a session actually connects with.
///
/// Saved profiles store the URI **without** the password (CONN-6, NFR-4); the secret comes from
/// the Keychain at connect time and is spliced back in here — the only place in the app where
/// the two are ever combined.
enum MongoURIRewriter {

    /// Injects `secret` as the password of `uri`'s user-info section.
    ///
    /// Handles all three shapes a stored URI can have: no user info at all, `user@` with the
    /// password stripped, and `user:something@` (the password is replaced).
    static func injectingSecret(_ secret: String?, into uri: String) -> String {
        guard let secret, !secret.isEmpty else { return uri }
        guard let schemeRange = uri.range(of: "://") else { return uri }

        let afterScheme = schemeRange.upperBound
        let authorityEnd = uri[afterScheme...].firstIndex(where: { $0 == "/" || $0 == "?" }) ?? uri.endIndex
        let authority = uri[afterScheme ..< authorityEnd]
        guard let atIndex = authority.lastIndex(of: "@") else { return uri }

        let userInfo = authority[authority.startIndex ..< atIndex]
        let username = userInfo.firstIndex(of: ":").map { String(userInfo[userInfo.startIndex ..< $0]) }
            ?? String(userInfo)
        guard !username.isEmpty else { return uri }

        let encoded = percentEncoded(secret)
        return String(uri[uri.startIndex ..< afterScheme])
            + username + ":" + encoded
            + String(uri[atIndex...])
    }

    /// Percent-encodes a secret for the user-info section (RFC 3986 `userinfo` minus `:`).
    static func percentEncoded(_ secret: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~!$&'()*+,;=")
        return secret.addingPercentEncoding(withAllowedCharacters: allowed) ?? secret
    }

    /// Full settings for a target: secret injected, timeouts and app name applied, and a target
    /// database guaranteed (MongoKitten refuses to connect without one).
    ///
    /// `overrideURI` is the tunnel path: ``MongoSession`` hands in the loopback-rebound string so
    /// the profile's own URI stays the record of what the user asked for.
    static func settings(
        for target: MongoTarget,
        secret: String?,
        overrideURI: String? = nil
    ) throws -> ConnectionSettings {
        let uri = injectingSecret(secret, into: overrideURI ?? target.uri)
        var settings: ConnectionSettings
        do {
            settings = try ConnectionSettings(uri)
        } catch {
            throw KalkiError.parse(
                "That connection string is not valid: \(String(describing: error))",
                position: nil
            )
        }
        if settings.targetDatabase == nil || settings.targetDatabase?.isEmpty == true {
            settings.targetDatabase = target.defaultDatabase ?? "admin"
        }
        settings.connectTimeout = TimeInterval(target.connectTimeoutMS) / 1000
        settings.socketTimeout = TimeInterval(target.socketTimeoutMS) / 1000
        settings.applicationName = target.applicationName
        // The default of 1 serialises the concurrent `$collStats` fan-out in `listCollections`.
        settings.maximumNumberOfConnections = max(settings.maximumNumberOfConnections, 4)
        return settings
    }

    // MARK: - SSH tunnel surgery (CONN-4)

    /// What has to be forwarded, and what the user has to be told about it.
    struct TunnelPlan: Equatable {
        /// Every seed host in the URI, in order. One `-L` is opened per entry so that a replica
        /// set's whole seed list is reachable and not just the first member.
        var remotes: [SSHEndpoint]
        /// True when the rewritten URI must name exactly one host and carry
        /// `directConnection=true`.
        var pinsToOneNode: Bool
        /// Sentences the connection surface shows so the pinning is never a silent surprise.
        var notes: [String]
    }

    /// Decides whether `uri` can be tunnelled at all, and how.
    ///
    /// Two combinations are refused outright rather than half-supported:
    ///
    /// * **TLS.** MongoKitten's channel initialiser passes the address it dials as the TLS
    ///   verification name — `NIOSSLClientHandler(context:serverHostname: host.hostname)` in
    ///   `MongoClient/Connection.swift`, connecting to that same `host.hostname` and `host.port`.
    ///   There is no seam for "dial 127.0.0.1 but verify mongo.internal", so rebinding the URI
    ///   would either fail the handshake or, if verification were relaxed to make it pass, quietly
    ///   turn an encrypted connection into an unauthenticated one. Refusing is the only honest
    ///   option until the driver is forked to take a separate SNI name.
    /// * **`mongodb+srv://`.** The real member hostnames only exist in a DNS SRV record, so there
    ///   is nothing to forward: the SRV name itself usually has no A record, and Atlas — the main
    ///   consumer of SRV — mandates TLS anyway, which the rule above already blocks.
    static func tunnelPlan(for uri: String) throws -> TunnelPlan {
        let parsed: MongoURI
        do {
            parsed = try MongoURI(parsing: uri)
        } catch let error as MongoURIError {
            throw KalkiError.parse("SSH tunnel: \(error.message)", position: error.position)
        }

        if parsed.isSRV {
            throw SSHTunnelFailure(
                .unsupportedCombination,
                "SSH tunnel: a mongodb+srv:// connection string finds its servers through a DNS "
                    + "SRV lookup, so there is no fixed host for Kalki to forward. Use the "
                    + "mongodb:// form that lists the member host names."
            )
        }
        if usesTLS(parsed) {
            throw SSHTunnelFailure(
                .unsupportedCombination,
                "SSH tunnel: Kalki will not combine TLS with an SSH tunnel. The driver verifies "
                    + "the server certificate against the address it dials, and dialling "
                    + "127.0.0.1 through the tunnel would either fail that check or silently skip "
                    + "it. Turn off TLS for this connection, or connect without the tunnel."
            )
        }

        let remotes = parsed.hosts.map {
            SSHEndpoint(host: $0.host, port: $0.port ?? MongoURI.defaultPort)
        }
        guard !remotes.isEmpty else {
            throw SSHTunnelFailure(
                .unsupportedCombination,
                "SSH tunnel: the connection string names no host to forward."
            )
        }

        // A replica set is the trap. The driver learns the members' real hostnames from the hello
        // reply and then dials those names directly, which no loopback forward can satisfy — so a
        // tunnelled set has to be pinned to a single node with `directConnection=true`. The URI
        // options spec forbids that flag alongside several seeds, hence the single-host rewrite.
        let replicaSet = parsed.options["replicaSet"]
        let pins = !(replicaSet ?? "").isEmpty || remotes.count > 1

        var notes: [String] = []
        if pins {
            let name = (replicaSet?.isEmpty == false) ? " “\(replicaSet ?? "")”" : ""
            notes.append(
                "This connection is tunnelled over SSH, so it is pinned to one member of the "
                    + "replica set\(name) (directConnection=true). Failover and secondary reads "
                    + "are not available through the tunnel."
            )
        }
        return TunnelPlan(remotes: remotes, pinsToOneNode: pins, notes: notes)
    }

    /// True when the driver will negotiate TLS for this URI.
    ///
    /// `mongodb+srv://` implies TLS unless the string turns it off explicitly, which is exactly
    /// how MongoKitten's `ConnectionSettings(_:)` reads it.
    static func usesTLS(_ uri: MongoURI) -> Bool {
        for key in ["tls", "ssl"] {
            guard let raw = uri.options[key] else { continue }
            return !["0", "false"].contains(raw.lowercased())
        }
        return uri.isSRV
    }

    /// Replaces `uri`'s host list with the tunnel's loopback endpoints.
    ///
    /// `endpoints` is positional: entry *n* stands in for seed *n*, which is what makes a
    /// multi-host rewrite meaningful. When `pinToOneNode` is set only the first endpoint survives
    /// and `directConnection=true` replaces the `replicaSet` option — see ``tunnelPlan(for:)`` for
    /// why. A `mongodb+srv://` source is downgraded to `mongodb://` because the rewritten string
    /// names literal addresses and ports and must not trigger another SRV lookup.
    static func rebindingHosts(
        _ uri: String,
        to endpoints: [SSHEndpoint],
        pinToOneNode: Bool = false
    ) throws -> String {
        guard !endpoints.isEmpty else {
            throw SSHTunnelFailure(
                .unsupportedCombination,
                "SSH tunnel: no local endpoint was allocated for the connection string."
            )
        }
        var parsed: MongoURI
        do {
            parsed = try MongoURI(parsing: uri)
        } catch let error as MongoURIError {
            throw KalkiError.parse("SSH tunnel: \(error.message)", position: error.position)
        }
        guard pinToOneNode || endpoints.count == parsed.hosts.count else {
            throw SSHTunnelFailure(
                .unsupportedCombination,
                "SSH tunnel: \(endpoints.count) forward(s) were opened for "
                    + "\(parsed.hosts.count) host(s) in the connection string."
            )
        }

        let chosen = pinToOneNode ? Array(endpoints.prefix(1)) : endpoints
        parsed.hosts = chosen.map { (host: $0.host, port: Optional($0.port)) }
        // The scheme has to lose `+srv` before the port is rendered: an SRV string may not carry
        // one, and the loopback endpoint is nothing but a port.
        if parsed.isSRV { parsed.isSRV = false }
        if pinToOneNode {
            parsed.options.removeValue(forKey: "replicaSet")
            parsed.options["directConnection"] = "true"
        }
        return parsed.string
    }

    /// The URI with any password replaced by `***`, safe for logs and the UI (NFR-4).
    static func redacted(_ uri: String) -> String {
        guard let schemeRange = uri.range(of: "://") else { return uri }
        let afterScheme = schemeRange.upperBound
        let authorityEnd = uri[afterScheme...].firstIndex(where: { $0 == "/" || $0 == "?" }) ?? uri.endIndex
        let authority = uri[afterScheme ..< authorityEnd]
        guard let atIndex = authority.lastIndex(of: "@") else { return uri }
        let userInfo = authority[authority.startIndex ..< atIndex]
        guard let colonIndex = userInfo.firstIndex(of: ":") else { return uri }
        let username = userInfo[userInfo.startIndex ..< colonIndex]
        return String(uri[uri.startIndex ..< afterScheme]) + username + ":***" + String(uri[atIndex...])
    }
}
