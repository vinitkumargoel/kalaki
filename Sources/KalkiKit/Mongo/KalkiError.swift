import Foundation
import MongoCore
import MongoKitten

/// Every failure the service layer can produce, already classified for STATE-3 surfaces.
///
/// CONN-5 requires connection failures to be told apart with distinct copy (auth vs network vs
/// timeout vs TLS). That classification happens exactly once, here and in
/// ``MongoErrorClassifier`` — no view or view model is allowed to re-sniff a driver error.
public enum KalkiError: Error, LocalizedError, Equatable, Sendable {

    /// A filter / pipeline / document literal could not be parsed. `position` is a 0-based
    /// offset in the *characters* of the source text, for the caret under the query bar.
    case parse(String, position: Int?)

    /// Credentials, auth source or mechanism are wrong — the server was reached.
    case auth(String)

    /// The server could not be reached at all: DNS failure, refused connection, dead route.
    case network(String)

    /// A deadline elapsed: connect timeout, `maxTimeMS`, or a Kalki-side operation deadline.
    case timeout

    /// TLS negotiation or certificate validation failed.
    case tls(String)

    /// Authenticated, but the user lacks the required role/privilege.
    case permissionDenied(String)

    /// The profile is marked read-only and a mutating operation was attempted (CONN-8).
    case readOnlyProfile

    /// Any other server-reported failure, carrying the server's own code and message.
    case server(code: Int?, message: String)

    /// The operation was cancelled by the user or superseded.
    case cancelled

    // MARK: - Presentation

    public var errorDescription: String? {
        switch self {
        case .parse(let message, let position):
            if let position { return "\(message) (at character \(position + 1))" }
            return message
        case .auth(let message):
            return "Authentication failed. \(message)"
        case .network(let message):
            return "Server unreachable. \(message)"
        case .timeout:
            return "The operation timed out."
        case .tls(let message):
            return "TLS error. \(message)"
        case .permissionDenied(let message):
            return "Permission denied. \(message)"
        case .readOnlyProfile:
            return "This connection is read-only. Kalki blocked a write before it reached the server."
        case .server(let code, let message):
            if let code { return "Server error \(code): \(message)" }
            return "Server error: \(message)"
        case .cancelled:
            return "Cancelled."
        }
    }

    /// Short headline for an error banner or the test-connection failure panel.
    public var headline: String {
        switch self {
        case .parse: return "Cannot parse"
        case .auth: return "Authentication failed"
        case .network: return "Network unreachable"
        case .timeout: return "Timed out"
        case .tls: return "TLS error"
        case .permissionDenied: return "Permission denied"
        case .readOnlyProfile: return "Read-only connection"
        case .server: return "Server error"
        case .cancelled: return "Cancelled"
        }
    }

    /// Whether offering "Retry" makes sense on the surface showing this error.
    public var isRetryable: Bool {
        switch self {
        case .network, .timeout, .server: return true
        case .parse, .auth, .tls, .permissionDenied, .readOnlyProfile, .cancelled: return false
        }
    }

    /// Whether the failure is about who the user is rather than whether the server is reachable —
    /// drives which phase the CONN-5 test panel reports as the failing one.
    public var isAuthenticationProblem: Bool {
        switch self {
        case .auth, .permissionDenied: return true
        default: return false
        }
    }

    /// Whether the session should attempt to reconnect after this failure (CONN-7).
    public var indicatesLostConnection: Bool {
        switch self {
        case .network, .timeout: return true
        default: return false
        }
    }
}

/// Turns driver, POSIX and server errors into ``KalkiError`` values.
///
/// MongoKitten collapses every connect failure into `MongoError(.cannotConnect,
/// reason: .noAvailableHosts)`, which is useless for CONN-5's four distinct messages. Kalki
/// therefore probes DNS and TCP itself (``MongoReachabilityProbe``) before handing the URI to
/// the driver, and this classifier merges both sources of truth.
enum MongoErrorClassifier {

    /// MongoDB server error codes Kalki treats specially.
    enum ServerCode {
        static let unauthorized = 13
        static let authenticationFailed = 18
        static let maxTimeMSExpired = 50
        static let cursorNotFound = 43
        static let hostUnreachable = 6
        static let hostNotFound = 7
        static let networkTimeout = 89
        static let socketException = 9001
        static let atlasAuthFailed = 8000
        static let userNotFound = 11
    }

    /// Maps a server reply's `code`/`errmsg` onto a ``KalkiError``.
    static func fromServerReply(code: Int?, codeName: String?, message: String) -> KalkiError {
        let text = message.isEmpty ? (codeName ?? "The server rejected the command") : message
        switch code {
        case ServerCode.authenticationFailed, ServerCode.atlasAuthFailed, ServerCode.userNotFound:
            return .auth(text)
        case ServerCode.unauthorized:
            // Code 13 covers two very different situations. "requires authentication" means the
            // server enforces auth and this client sent no credentials — an auth problem the user
            // fixes by supplying a username and password (CONN-5). Everything else is a genuine
            // privilege problem the user fixes by asking for a role (STATE-3).
            if text.localizedCaseInsensitiveContains("requires authentication")
                || text.localizedCaseInsensitiveContains("command requires authentication") {
                return .auth("The server requires authentication and this connection has no credentials.")
            }
            return .permissionDenied(text)
        case ServerCode.maxTimeMSExpired, ServerCode.networkTimeout:
            return .timeout
        case ServerCode.hostUnreachable, ServerCode.hostNotFound, ServerCode.socketException:
            return .network(text)
        default:
            if let codeName, codeName == "Unauthorized" { return .permissionDenied(text) }
            if let codeName, codeName == "AuthenticationFailed" { return .auth(text) }
            return .server(code: code, message: text)
        }
    }

    /// Maps any thrown value onto a ``KalkiError``.
    ///
    /// Driver error types that live in the un-exported `MongoClient` module (for example
    /// `MongoAuthenticationError`) are matched by reflected type name and by their `code`
    /// children rather than by `as?`, because Kalki cannot import that module without editing
    /// `Package.swift`.
    static func classify(_ error: Error) -> KalkiError {
        if let kalki = error as? KalkiError { return kalki }
        // A tunnel failure is already classified and already carries its "SSH tunnel:" prefix.
        // It has to be recognised here explicitly: falling through to the reflection below would
        // reduce it to a struct dump and lose the one thing the user needs — that the fault was
        // the tunnel, not the database (CONN-4).
        if let tunnel = error as? SSHTunnelFailure { return tunnel.kalkiError }
        if error is CancellationError { return .cancelled }

        if let mongo = error as? MongoError {
            switch mongo.kind {
            case .authenticationFailure:
                return .auth(mongo.reason?.description ?? "The server rejected the credentials.")
            case .queryTimeout:
                return .timeout
            case .cannotConnect:
                return .network(mongo.reason?.description ?? "No host could be reached.")
            default:
                break
            }
            if mongo.reason == .scramFailure {
                return .auth("The server rejected the credentials or the authentication database.")
            }
            // The reason matters more than the kind for a connection that died mid-flight.
            // A `kill -9` of the server during a query arrives as
            // `MongoError(kind: .queryFailure, reason: .connectionClosed)`, and classifying that
            // by kind alone produced `.server(code: nil, …)`: the session then stayed `.connected`
            // (`indicatesLostConnection` is false for `.server`), so CONN-7 never reconnected, the
            // sidebar dot stayed green over a dead server, and the user was told "Server error"
            // about a server that no longer exists.
            switch mongo.reason {
            case .connectionClosed:
                return .network("The connection to the server was closed.")
            case .noAvailableHosts, .noHostSpecified:
                return .network(mongo.reason?.description ?? "No host could be reached.")
            case .handshakeFailed:
                return .network("The server never completed the MongoDB handshake.")
            case .invalidReplyType:
                return .network("The server sent a reply Kalki could not read; the connection was closed.")
            default:
                break
            }
        }

        // Reflected inspection: server error replies and auth errors from un-exported modules.
        if let reply = reflectServerError(error) {
            return fromServerReply(code: reply.code, codeName: reply.codeName, message: reply.message)
        }

        let typeName = String(reflecting: type(of: error))
        let description = String(describing: error)

        if typeName.contains("NIOSSL") || description.contains("certificate") || description.contains("handshake failed") {
            return .tls(description)
        }
        if typeName.contains("MongoAuthenticationError") {
            return .auth(description)
        }
        if let posix = error as? POSIXError {
            return fromPOSIX(posix.code)
        }
        if let ioError = error as? IOError {
            return fromPOSIX(POSIXErrorCode(rawValue: ioError.errnoCode) ?? .EIO)
        }
        if error is NIOConnectionError || typeName.contains("NIOConnectionError") {
            return .network("No listed host accepted a connection.")
        }
        if description.localizedCaseInsensitiveContains("timed out") || description.localizedCaseInsensitiveContains("timeout") {
            return .timeout
        }
        return .server(code: nil, message: description)
    }

    /// Maps a POSIX socket errno onto the CONN-5 buckets.
    static func fromPOSIX(_ code: POSIXErrorCode) -> KalkiError {
        switch code {
        case .ECONNREFUSED:
            return .network("Connection refused — nothing is listening on that host and port.")
        case .ETIMEDOUT:
            return .timeout
        case .EHOSTUNREACH, .ENETUNREACH, .EHOSTDOWN, .ENETDOWN:
            return .network("The host is unreachable from this machine.")
        case .ECONNRESET, .EPIPE, .ENOTCONN:
            return .network("The connection was reset by the server.")
        default:
            return .network(String(cString: strerror(code.rawValue)))
        }
    }

    /// Pulls `code` / `codeName` / `errmsg` out of an error value by reflection, covering both
    /// `MongoGenericErrorReply` (four scalar children) and `MongoServerError` (a `document`).
    static func reflectServerError(_ error: Error) -> (code: Int?, codeName: String?, message: String)? {
        let mirror = Mirror(reflecting: error)
        var code: Int?
        var codeName: String?
        var message: String?
        var sawReplyShape = false

        for child in mirror.children {
            switch child.label {
            case "code":
                sawReplyShape = true
                code = child.value as? Int ?? (child.value as? Int32).map(Int.init)
            case "codeName":
                codeName = child.value as? String
            case "errorMessage", "errmsg":
                sawReplyShape = true
                message = child.value as? String
            case "document":
                if let document = child.value as? Document {
                    return (
                        code: (document["code"] as? Int) ?? (document["code"] as? Int32).map(Int.init),
                        codeName: document["codeName"] as? String,
                        message: (document["errmsg"] as? String) ?? "The server rejected the command"
                    )
                }
            default:
                break
            }
        }

        guard sawReplyShape else { return nil }
        return (code, codeName, message ?? codeName ?? "The server rejected the command")
    }
}
