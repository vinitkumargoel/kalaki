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
    static func settings(for target: MongoTarget, secret: String?) throws -> ConnectionSettings {
        let uri = injectingSecret(secret, into: target.uri)
        var settings: ConnectionSettings
        do {
            settings = try ConnectionSettings(uri)
        } catch {
            throw KalakiError.parse(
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
