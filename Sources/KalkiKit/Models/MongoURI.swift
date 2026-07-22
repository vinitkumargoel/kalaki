import Foundation

// MARK: - Ordered options

/// A key/value list that keeps the order the user typed, allows duplicate keys and still
/// behaves like a dictionary at the call site (`uri.options["replicaSet"]`).
///
/// The shared contract in `tasks/README.md` types `MongoURI.options` as `[String: String]`.
/// A Swift `Dictionary` has no order, and "options order preserved" is an explicit acceptance
/// criterion for the string ⇄ form sync, so the concrete type is this order-preserving
/// equivalent: same subscript, same dictionary literal syntax, plus iteration in URI order.
struct OrderedOptions: Equatable, Hashable, Sequence, ExpressibleByDictionaryLiteral,
                       CustomStringConvertible {

    /// One `key=value` pair exactly as it appears in the query string.
    struct Option: Equatable, Hashable {
        var key: String
        var value: String

        init(key: String, value: String) {
            self.key = key
            self.value = value
        }
    }

    private(set) var pairs: [Option]

    init() { pairs = [] }

    init(_ pairs: [Option]) { self.pairs = pairs }

    init(dictionaryLiteral elements: (String, String)...) {
        pairs = elements.map { Option(key: $0.0, value: $0.1) }
    }

    /// Builds from an unordered dictionary, sorted by key so the result is deterministic.
    init(unordered dictionary: [String: String]) {
        pairs = dictionary.keys.sorted().map { Option(key: $0, value: dictionary[$0] ?? "") }
    }

    var isEmpty: Bool { pairs.isEmpty }
    var count: Int { pairs.count }
    var keys: [String] { pairs.map(\.key) }
    var values: [String] { pairs.map(\.value) }

    /// Lossy dictionary view (last write wins on duplicate keys) for APIs that demand one.
    var dictionary: [String: String] {
        var result: [String: String] = [:]
        for pair in pairs { result[pair.key] = pair.value }
        return result
    }

    /// Case-insensitive lookup — MongoDB URI option keys are case-insensitive.
    subscript(key: String) -> String? {
        get { pairs.first { $0.key.caseInsensitiveCompare(key) == .orderedSame }?.value }
        set {
            guard let newValue else {
                pairs.removeAll { $0.key.caseInsensitiveCompare(key) == .orderedSame }
                return
            }
            if let index = pairs.firstIndex(where: { $0.key.caseInsensitiveCompare(key) == .orderedSame }) {
                pairs[index].value = newValue
            } else {
                pairs.append(Option(key: key, value: newValue))
            }
        }
    }

    /// Appends without replacing an existing key — used by the parser so duplicates survive.
    mutating func append(key: String, value: String) {
        pairs.append(Option(key: key, value: value))
    }

    @discardableResult
    mutating func removeValue(forKey key: String) -> String? {
        let existing = self[key]
        self[key] = nil
        return existing
    }

    func makeIterator() -> AnyIterator<(key: String, value: String)> {
        var index = 0
        return AnyIterator {
            guard index < pairs.count else { return nil }
            defer { index += 1 }
            return (key: pairs[index].key, value: pairs[index].value)
        }
    }

    var description: String {
        pairs.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
    }
}

// MARK: - Errors

/// A parse failure with the character offset that caused it, so the edit sheet can show a
/// caret under the offending character (CONN-4 / QRY-3 style inline errors).
struct MongoURIError: LocalizedError, Equatable, CustomStringConvertible {

    enum Kind: Equatable {
        case empty
        case missingScheme
        case unsupportedScheme(String)
        case missingHost
        case emptyHost
        case invalidPort(String)
        case portOutOfRange(Int)
        case srvPortNotAllowed
        case srvRequiresSingleHost(Int)
        case emptyUsername
        case malformedOption(String)
        case emptyOptionKey
        case invalidPercentEncoding(String)
        case unbalancedIPv6Bracket
    }

    let kind: Kind

    /// Character offset into the parsed string, or `nil` when the failure has no position.
    let position: Int?

    init(_ kind: Kind, position: Int? = nil) {
        self.kind = kind
        self.position = position
    }

    /// Sentence-case message shown inline in burnt orange.
    var message: String {
        switch kind {
        case .empty:
            return "Enter a connection string."
        case .missingScheme:
            return "Connection string must start with mongodb:// or mongodb+srv://."
        case .unsupportedScheme(let scheme):
            return "Unsupported scheme “\(scheme)” — use mongodb:// or mongodb+srv://."
        case .missingHost:
            return "Connection string has no host."
        case .emptyHost:
            return "Empty host in the host list."
        case .invalidPort(let text):
            return "“\(text)” is not a valid port number."
        case .portOutOfRange(let port):
            return "Port \(port) is out of range — use 1 to 65535."
        case .srvPortNotAllowed:
            return "A mongodb+srv:// connection string cannot specify a port."
        case .srvRequiresSingleHost(let count):
            return "A mongodb+srv:// connection string takes one host, found \(count)."
        case .emptyUsername:
            return "A password was given without a username."
        case .malformedOption(let text):
            return "Option “\(text)” must be written as key=value."
        case .emptyOptionKey:
            return "An option is missing its name."
        case .invalidPercentEncoding(let text):
            return "“\(text)” is not a valid percent-escape."
        case .unbalancedIPv6Bracket:
            return "IPv6 host is missing its closing bracket."
        }
    }

    var errorDescription: String? { message }
    var description: String {
        guard let position else { return message }
        return "\(message) (at character \(position))"
    }
}

// MARK: - MongoURI

/// Round-trippable MongoDB connection string: `init(parsing:)` then `.string` reproduces the
/// input, and every component is independently editable — this is the engine behind the
/// two-way connection-string ⇄ form sync in the edit sheet (CONN-4).
///
/// `description` is deliberately the **redacted** form so an accidental log line can never
/// leak a password (NFR-4).
struct MongoURI: Equatable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {

    static let standardScheme = "mongodb"
    static let srvScheme = "mongodb+srv"

    /// The mask used wherever a password is displayed.
    static let passwordMask = "••••••••"

    /// The port a MongoDB host uses when the string does not name one.
    static let defaultPort = 27_017

    /// `mongodb` or `mongodb+srv`. Optional per the shared contract; never `nil` after parsing.
    var scheme: String?
    var username: String?
    var password: String?
    var defaultDatabase: String?
    var hosts: [(host: String, port: Int?)]
    var options: OrderedOptions

    /// True when the source string had a `/` after the host list — `mongodb://h/?x=1` keeps its
    /// slash even though the database is empty, so round-tripping is byte-exact.
    var includesPathSeparator: Bool

    // MARK: Init

    init(
        scheme: String? = MongoURI.standardScheme,
        username: String? = nil,
        password: String? = nil,
        hosts: [(host: String, port: Int?)] = [],
        defaultDatabase: String? = nil,
        options: OrderedOptions = OrderedOptions(),
        includesPathSeparator: Bool = false
    ) {
        self.scheme = scheme
        self.username = username
        self.password = password
        self.hosts = hosts
        self.defaultDatabase = defaultDatabase
        self.options = options
        self.includesPathSeparator = includesPathSeparator
    }

    /// True when the scheme is `mongodb+srv`. Setting it rewrites the scheme.
    var isSRV: Bool {
        get { (scheme ?? "").lowercased() == Self.srvScheme }
        set { scheme = newValue ? Self.srvScheme : Self.standardScheme }
    }

    // MARK: Parsing

    /// Parses a connection string, throwing ``MongoURIError`` with a character position.
    init(parsing input: String) throws {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MongoURIError(.empty, position: 0) }

        let characters = Array(trimmed)

        // ---- scheme -------------------------------------------------------------------
        guard let separator = trimmed.range(of: "://") else {
            throw MongoURIError(.missingScheme, position: 0)
        }
        let schemeText = String(trimmed[trimmed.startIndex..<separator.lowerBound])
        let normalisedScheme = schemeText.lowercased()
        guard normalisedScheme == Self.standardScheme || normalisedScheme == Self.srvScheme else {
            throw MongoURIError(.unsupportedScheme(schemeText), position: 0)
        }
        let srv = normalisedScheme == Self.srvScheme
        let bodyStart = trimmed.distance(from: trimmed.startIndex, to: separator.upperBound)

        // ---- split authority / path / query --------------------------------------------
        var authorityEnd = characters.count
        var index = bodyStart
        while index < characters.count {
            if characters[index] == "/" || characters[index] == "?" {
                authorityEnd = index
                break
            }
            index += 1
        }

        // ---- userinfo -------------------------------------------------------------------
        var hostStart = bodyStart
        var parsedUsername: String?
        var parsedPassword: String?
        if let atIndex = characters[bodyStart..<authorityEnd].lastIndex(of: "@") {
            let userinfo = Array(characters[bodyStart..<atIndex])
            let colon = userinfo.firstIndex(of: ":")
            let userText = String(colon.map { userinfo[0..<$0] } ?? userinfo[0...])
            parsedUsername = try Self.percentDecode(userText, at: bodyStart)
            if let colon {
                let passwordText = String(userinfo[(colon + 1)...])
                parsedPassword = try Self.percentDecode(passwordText, at: bodyStart + colon + 1)
            }
            if (parsedUsername ?? "").isEmpty {
                throw MongoURIError(.emptyUsername, position: bodyStart)
            }
            hostStart = atIndex + 1
        }

        // ---- hosts ----------------------------------------------------------------------
        let hostSection = Array(characters[hostStart..<authorityEnd])
        guard !hostSection.isEmpty else { throw MongoURIError(.missingHost, position: hostStart) }

        var parsedHosts: [(host: String, port: Int?)] = []
        var cursor = 0
        while cursor <= hostSection.count {
            var end = cursor
            while end < hostSection.count, hostSection[end] != "," { end += 1 }
            let element = String(hostSection[cursor..<end])
            parsedHosts.append(try Self.parseHost(element, at: hostStart + cursor, srv: srv))
            if end >= hostSection.count { break }
            cursor = end + 1
        }
        if srv, parsedHosts.count != 1 {
            throw MongoURIError(.srvRequiresSingleHost(parsedHosts.count), position: hostStart)
        }

        // ---- path / query ----------------------------------------------------------------
        var parsedDatabase: String?
        var hasSlash = false
        var parsedOptions = OrderedOptions()

        if authorityEnd < characters.count {
            var queryStart: Int?
            var pathEnd = characters.count

            if characters[authorityEnd] == "/" {
                hasSlash = true
                var scan = authorityEnd + 1
                while scan < characters.count, characters[scan] != "?" { scan += 1 }
                pathEnd = scan
                if scan < characters.count { queryStart = scan + 1 }
                let dbText = String(characters[(authorityEnd + 1)..<pathEnd])
                if !dbText.isEmpty {
                    parsedDatabase = try Self.percentDecode(dbText, at: authorityEnd + 1)
                }
            } else {
                queryStart = authorityEnd + 1
            }

            if let queryStart {
                let query = Array(characters[queryStart...])
                var segmentStart = 0
                while segmentStart <= query.count {
                    var segmentEnd = segmentStart
                    while segmentEnd < query.count, query[segmentEnd] != "&" { segmentEnd += 1 }
                    let segment = String(query[segmentStart..<segmentEnd])
                    if !segment.isEmpty {
                        guard let equals = segment.firstIndex(of: "=") else {
                            throw MongoURIError(
                                .malformedOption(segment),
                                position: queryStart + segmentStart
                            )
                        }
                        let rawKey = String(segment[segment.startIndex..<equals])
                        let rawValue = String(segment[segment.index(after: equals)...])
                        if rawKey.isEmpty {
                            throw MongoURIError(.emptyOptionKey, position: queryStart + segmentStart)
                        }
                        let key = try Self.percentDecode(rawKey, at: queryStart + segmentStart)
                        let value = try Self.percentDecode(
                            rawValue,
                            at: queryStart + segmentStart + rawKey.count + 1
                        )
                        parsedOptions.append(key: key, value: value)
                    }
                    if segmentEnd >= query.count { break }
                    segmentStart = segmentEnd + 1
                }
            }
        }

        self.init(
            scheme: normalisedScheme,
            username: parsedUsername,
            password: parsedPassword,
            hosts: parsedHosts,
            defaultDatabase: parsedDatabase,
            options: parsedOptions,
            includesPathSeparator: hasSlash
        )
    }

    private static func parseHost(
        _ element: String,
        at position: Int,
        srv: Bool
    ) throws -> (host: String, port: Int?) {
        let text = element.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { throw MongoURIError(.emptyHost, position: position) }

        var hostText = text
        var portText: String?

        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else {
                throw MongoURIError(.unbalancedIPv6Bracket, position: position)
            }
            hostText = String(text[text.index(after: text.startIndex)..<close])
            let rest = String(text[text.index(after: close)...])
            if rest.hasPrefix(":") { portText = String(rest.dropFirst()) } else if !rest.isEmpty {
                throw MongoURIError(.invalidPort(rest), position: position)
            }
        } else if let colon = text.lastIndex(of: ":") {
            hostText = String(text[text.startIndex..<colon])
            portText = String(text[text.index(after: colon)...])
        }

        let host = try percentDecode(hostText, at: position)
        guard !host.isEmpty else { throw MongoURIError(.emptyHost, position: position) }

        guard let portText else { return (host: host, port: nil) }
        if srv { throw MongoURIError(.srvPortNotAllowed, position: position + hostText.count + 1) }
        guard !portText.isEmpty, portText.allSatisfy(\.isNumber), let port = Int(portText) else {
            throw MongoURIError(.invalidPort(portText), position: position + hostText.count + 1)
        }
        guard (1...65_535).contains(port) else {
            throw MongoURIError(.portOutOfRange(port), position: position + hostText.count + 1)
        }
        return (host: host, port: port)
    }

    // MARK: Rendering

    /// The canonical connection string. Percent-escapes are re-applied exactly, so
    /// `MongoURI(parsing: s).string == s` for any canonical `s`.
    var string: String { render(password: password.map { Self.encode($0, allowed: Self.userinfoAllowed) }) }

    /// Same string with the password replaced by ``passwordMask`` — what the UI shows and what
    /// ever reaches a log (NFR-4).
    var redactedString: String { render(password: password == nil ? nil : Self.passwordMask) }

    /// A copy with no password at all — the form persisted to `connections.json` (CONN-6).
    var secretStripped: MongoURI {
        var copy = self
        copy.password = nil
        return copy
    }

    /// A copy carrying `secret` as its password, used to build the string handed to the driver.
    func withPassword(_ secret: String?) -> MongoURI {
        var copy = self
        copy.password = secret
        return copy
    }

    /// Host list without credentials or options, e.g. `mongodb://127.0.0.1:27017` — the mono
    /// summary shown in connection rows (CONN-3).
    var hostsOnlyString: String {
        var copy = self
        copy.username = nil
        copy.password = nil
        copy.defaultDatabase = nil
        copy.options = OrderedOptions()
        copy.includesPathSeparator = false
        return copy.string
    }

    /// `127.0.0.1:27017, 127.0.0.1:27018` — hosts as the form's host list shows them.
    var hostsDisplay: String {
        hosts.map { Self.renderHost($0) }.joined(separator: ", ")
    }

    var description: String { redactedString }
    var debugDescription: String { redactedString }

    private func render(password renderedPassword: String?) -> String {
        var out = (isSRV ? Self.srvScheme : Self.standardScheme) + "://"

        if let username, !username.isEmpty {
            out += Self.encode(username, allowed: Self.userinfoAllowed)
            if let renderedPassword { out += ":" + renderedPassword }
            out += "@"
        }

        out += hosts.map { Self.renderHost($0) }.joined(separator: ",")

        let database = defaultDatabase ?? ""
        let needsSlash = !database.isEmpty || includesPathSeparator || !options.isEmpty
        if needsSlash {
            out += "/"
            if !database.isEmpty { out += Self.encode(database, allowed: Self.pathAllowed) }
        }

        if !options.isEmpty {
            out += "?" + options.map {
                Self.encode($0.key, allowed: Self.queryAllowed)
                    + "=" + Self.encode($0.value, allowed: Self.queryAllowed)
            }.joined(separator: "&")
        }
        return out
    }

    private static func renderHost(_ entry: (host: String, port: Int?)) -> String {
        // A colon in the hostname means an IPv6 literal, which the URI form brackets.
        let name = entry.host.contains(":") ? "[\(entry.host)]" : encode(entry.host, allowed: hostAllowed)
        guard let port = entry.port else { return name }
        return "\(name):\(port)"
    }

    // MARK: Percent coding

    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    private static let subDelimiters = CharacterSet(charactersIn: "!$&'()*+,;=")

    private static let userinfoAllowed = unreserved
    private static let hostAllowed = unreserved
    private static let pathAllowed = unreserved.union(subDelimiters)
    private static let queryAllowed = unreserved

    static func encode(_ text: String, allowed: CharacterSet) -> String {
        text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    /// Percent-decodes and reports the offset of a malformed escape instead of silently
    /// returning `nil`.
    static func percentDecode(_ text: String, at offset: Int) throws -> String {
        guard text.contains("%") else { return text }
        let characters = Array(text)
        var bytes: [UInt8] = []
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if character == "%" {
                guard index + 2 < characters.count,
                      let high = characters[index + 1].hexDigitValue,
                      let low = characters[index + 2].hexDigitValue else {
                    let snippet = String(characters[index..<min(index + 3, characters.count)])
                    throw MongoURIError(.invalidPercentEncoding(snippet), position: offset + index)
                }
                bytes.append(UInt8(high << 4 | low))
                index += 3
            } else {
                bytes.append(contentsOf: Array(String(character).utf8))
                index += 1
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: Equatable / Hashable (tuple array blocks synthesis)

    static func == (lhs: MongoURI, rhs: MongoURI) -> Bool {
        lhs.scheme?.lowercased() == rhs.scheme?.lowercased()
            && lhs.username == rhs.username
            && lhs.password == rhs.password
            && lhs.defaultDatabase == rhs.defaultDatabase
            && lhs.options == rhs.options
            && lhs.includesPathSeparator == rhs.includesPathSeparator
            && lhs.hosts.count == rhs.hosts.count
            && zip(lhs.hosts, rhs.hosts).allSatisfy { $0.host == $1.host && $0.port == $1.port }
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(scheme?.lowercased())
        hasher.combine(username)
        hasher.combine(password)
        hasher.combine(defaultDatabase)
        hasher.combine(options)
        hasher.combine(includesPathSeparator)
        for entry in hosts {
            hasher.combine(entry.host)
            hasher.combine(entry.port)
        }
    }
}

// MARK: - Convenience

extension MongoURI {

    /// Non-throwing parse for display paths that must not care about validity.
    static func parse(_ text: String) -> MongoURI? { try? MongoURI(parsing: text) }

    /// Redacts a raw string without the caller having to handle parse failures. Unparseable
    /// input is returned unchanged **only** when it contains no `@`, otherwise the userinfo is
    /// blanked defensively so a malformed string still cannot leak a password.
    static func redact(_ text: String) -> String {
        if let uri = try? MongoURI(parsing: text) { return uri.redactedString }
        guard let at = text.lastIndex(of: "@"),
              let schemeEnd = text.range(of: "://") else { return text }
        let userinfo = text[schemeEnd.upperBound..<at]
        guard let colon = userinfo.firstIndex(of: ":") else { return text }
        return text.replacingCharacters(
            in: userinfo.index(after: colon)..<at,
            with: passwordMask
        )
    }

    /// The port a host resolves to, filling in MongoDB's default.
    func resolvedPort(forHostAt index: Int) -> Int {
        guard hosts.indices.contains(index) else { return Self.defaultPort }
        return hosts[index].port ?? Self.defaultPort
    }
}
