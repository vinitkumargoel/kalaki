import Foundation

// MARK: - Enumerations

/// Deployment environment (CONN-1). Drives the PROD/STG/DEV badge and the extra confirmation
/// weight destructive dialogs gain on production (STATE-4).
enum ConnectionEnvironment: String, Codable, CaseIterable, Hashable, Sendable {
    case none
    case dev
    case staging
    case prod

    /// Badge text, or `nil` when no badge is shown.
    var badgeText: String? {
        switch self {
        case .none: return nil
        case .dev: return "DEV"
        case .staging: return "STG"
        case .prod: return "PROD"
        }
    }

    /// Menu / picker label.
    var title: String {
        switch self {
        case .none: return "None"
        case .dev: return "Development"
        case .staging: return "Staging"
        case .prod: return "Production"
        }
    }

    /// Production connections get the PROD banner and the 1.5 s confirm delay (STATE-4).
    var needsExtraConfirmationWeight: Bool { self == .prod }
}

/// The six row-bar colours from the approved design (screen 2c). The hex values are model
/// data — the colour *is* the profile's colour tag — and `Theme` maps them to `Color`.
enum ConnectionColorTag: String, Codable, CaseIterable, Hashable, Sendable {
    case neutral
    case amber
    case terracotta
    case sage
    case lilac
    case steel

    /// Row-bar / dot colour, exactly as designed in 2c.
    var hex: String {
        switch self {
        case .neutral: return "#C9C7C3"
        case .amber: return "#E0B13D"
        case .terracotta: return "#C0603A"
        case .sage: return "#8FB573"
        case .lilac: return "#9B8BC4"
        case .steel: return "#7A9BBF"
        }
    }

    /// Same colour as ``hex``, as the numeric literal `Theme`'s `Color(kalakiHex:)` takes.
    var hexValue: UInt32 {
        switch self {
        case .neutral: return 0xC9C7C3
        case .amber: return 0xE0B13D
        case .terracotta: return 0xC0603A
        case .sage: return 0x8FB573
        case .lilac: return 0x9B8BC4
        case .steel: return 0x7A9BBF
        }
    }

    var title: String {
        switch self {
        case .neutral: return "None"
        case .amber: return "Amber"
        case .terracotta: return "Terracotta"
        case .sage: return "Sage"
        case .lilac: return "Lilac"
        case .steel: return "Steel"
        }
    }

    /// Nearest tag for an imported hex colour (Compass favourites carry arbitrary hex).
    static func nearest(toHex hexString: String) -> ConnectionColorTag {
        guard let target = ConnectionColorTag.components(of: hexString) else { return .neutral }
        var best: (tag: ConnectionColorTag, distance: Double) = (.neutral, .greatestFiniteMagnitude)
        for tag in ConnectionColorTag.allCases {
            guard let candidate = ConnectionColorTag.components(of: tag.hex) else { continue }
            let distance = pow(candidate.0 - target.0, 2)
                + pow(candidate.1 - target.1, 2)
                + pow(candidate.2 - target.2, 2)
            if distance < best.distance { best = (tag, distance) }
        }
        return best.tag
    }

    private static func components(of hexString: String) -> (Double, Double, Double)? {
        var text = hexString.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("#") { text.removeFirst() }
        guard text.count == 6, let value = Int(text, radix: 16) else { return nil }
        return (
            Double((value >> 16) & 0xFF),
            Double((value >> 8) & 0xFF),
            Double(value & 0xFF)
        )
    }
}

/// Authentication method (CONN-4 Authentication tab).
enum AuthMethod: String, Codable, CaseIterable, Hashable, Sendable {
    case none
    case scramUserPass
    case x509
    case ldap
    case kerberos
    case awsIAM

    var title: String {
        switch self {
        case .none: return "None"
        case .scramUserPass: return "Username / Password (SCRAM)"
        case .x509: return "X.509"
        case .ldap: return "LDAP"
        case .kerberos: return "Kerberos"
        case .awsIAM: return "AWS IAM"
        }
    }

    /// Compact label used in the connection-row summary (`… · SCRAM`).
    var shortLabel: String {
        switch self {
        case .none: return "no auth"
        case .scramUserPass: return "SCRAM"
        case .x509: return "X.509"
        case .ldap: return "LDAP"
        case .kerberos: return "Kerberos"
        case .awsIAM: return "AWS IAM"
        }
    }

    var usesUsername: Bool { self != .none && self != .x509 }
    var usesPassword: Bool { self == .scramUserPass || self == .ldap }

    /// The `authMechanism` URI value, when the method pins one.
    var uriMechanism: String? {
        switch self {
        case .none, .scramUserPass: return nil
        case .x509: return "MONGODB-X509"
        case .ldap: return "PLAIN"
        case .kerberos: return "GSSAPI"
        case .awsIAM: return "MONGODB-AWS"
        }
    }
}

/// SCRAM mechanism radio (CONN-4).
enum AuthMechanism: String, Codable, CaseIterable, Hashable, Sendable {
    case `default`
    case scramSHA1
    case scramSHA256

    var title: String {
        switch self {
        case .default: return "Default"
        case .scramSHA1: return "SCRAM-SHA-1"
        case .scramSHA256: return "SCRAM-SHA-256"
        }
    }

    var uriValue: String? {
        switch self {
        case .default: return nil
        case .scramSHA1: return "SCRAM-SHA-1"
        case .scramSHA256: return "SCRAM-SHA-256"
        }
    }
}

/// Read preference (CONN-4 Advanced, SET-5).
enum ReadPreference: String, Codable, CaseIterable, Hashable, Sendable {
    case primary
    case primaryPreferred
    case secondary
    case secondaryPreferred
    case nearest

    var uriValue: String { rawValue }

    var title: String {
        switch self {
        case .primary: return "Primary"
        case .primaryPreferred: return "Primary preferred"
        case .secondary: return "Secondary"
        case .secondaryPreferred: return "Secondary preferred"
        case .nearest: return "Nearest"
        }
    }
}

// MARK: - Sub-configurations

/// TLS/SSL tab (CONN-4).
struct TLSConfiguration: Codable, Hashable, Sendable {
    var isEnabled: Bool = false
    var caPath: String?
    var certificatePath: String?
    var keyPath: String?
    var allowInvalidCertificates: Bool = false

    init(
        isEnabled: Bool = false,
        caPath: String? = nil,
        certificatePath: String? = nil,
        keyPath: String? = nil,
        allowInvalidCertificates: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.caPath = caPath
        self.certificatePath = certificatePath
        self.keyPath = keyPath
        self.allowInvalidCertificates = allowInvalidCertificates
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        caPath = try container.decodeIfPresent(String.self, forKey: .caPath)
        certificatePath = try container.decodeIfPresent(String.self, forKey: .certificatePath)
        keyPath = try container.decodeIfPresent(String.self, forKey: .keyPath)
        allowInvalidCertificates =
            try container.decodeIfPresent(Bool.self, forKey: .allowInvalidCertificates) ?? false
    }
}

/// SSH tunnel tab (CONN-4).
struct SSHConfiguration: Codable, Hashable, Sendable {

    enum AuthKind: String, Codable, CaseIterable, Hashable, Sendable {
        case password
        case privateKey

        var title: String {
            switch self {
            case .password: return "Password"
            case .privateKey: return "Private key"
            }
        }
    }

    var isEnabled: Bool = false
    var host: String = ""
    var port: Int = 22
    var user: String = ""
    var authKind: AuthKind = .password
    var privateKeyPath: String?

    init(
        isEnabled: Bool = false,
        host: String = "",
        port: Int = 22,
        user: String = "",
        authKind: AuthKind = .password,
        privateKeyPath: String? = nil
    ) {
        self.isEnabled = isEnabled
        self.host = host
        self.port = port
        self.user = user
        self.authKind = authKind
        self.privateKeyPath = privateKeyPath
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        host = try container.decodeIfPresent(String.self, forKey: .host) ?? ""
        port = try container.decodeIfPresent(Int.self, forKey: .port) ?? 22
        user = try container.decodeIfPresent(String.self, forKey: .user) ?? ""
        authKind = try container.decodeIfPresent(AuthKind.self, forKey: .authKind) ?? .password
        privateKeyPath = try container.decodeIfPresent(String.self, forKey: .privateKeyPath)
    }
}

/// Advanced tab (CONN-4). `extraOptions` holds any URI parameter Kalaki does not model
/// explicitly, so nothing the user typed is ever silently dropped.
struct AdvancedOptions: Codable, Hashable, Sendable {
    var replicaSet: String?
    var readPreference: ReadPreference?
    var defaultDatabase: String?
    var connectTimeoutMS: Int?
    var socketTimeoutMS: Int?
    var appName: String?
    var extraOptions: [String: String] = [:]

    init(
        replicaSet: String? = nil,
        readPreference: ReadPreference? = nil,
        defaultDatabase: String? = nil,
        connectTimeoutMS: Int? = nil,
        socketTimeoutMS: Int? = nil,
        appName: String? = nil,
        extraOptions: [String: String] = [:]
    ) {
        self.replicaSet = replicaSet
        self.readPreference = readPreference
        self.defaultDatabase = defaultDatabase
        self.connectTimeoutMS = connectTimeoutMS
        self.socketTimeoutMS = socketTimeoutMS
        self.appName = appName
        self.extraOptions = extraOptions
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        replicaSet = try container.decodeIfPresent(String.self, forKey: .replicaSet)
        readPreference = try container.decodeIfPresent(ReadPreference.self, forKey: .readPreference)
        defaultDatabase = try container.decodeIfPresent(String.self, forKey: .defaultDatabase)
        connectTimeoutMS = try container.decodeIfPresent(Int.self, forKey: .connectTimeoutMS)
        socketTimeoutMS = try container.decodeIfPresent(Int.self, forKey: .socketTimeoutMS)
        appName = try container.decodeIfPresent(String.self, forKey: .appName)
        extraOptions = try container.decodeIfPresent([String: String].self, forKey: .extraOptions) ?? [:]
    }
}

// MARK: - ConnectionProfile

/// A saved connection (CONN-1). Persisted to `connections.json` **without secrets** — the
/// password, SSH password and key passphrase live only in the Keychain (CONN-6 / NFR-4).
struct ConnectionProfile: Codable, Identifiable, Hashable, Sendable {

    var id: UUID
    var name: String
    var environment: ConnectionEnvironment
    var colorTag: ConnectionColorTag
    var group: String?
    var isFavorite: Bool
    var isReadOnly: Bool

    /// Canonical, secret-stripped connection string (`MongoURI.secretStripped.string`).
    var uriString: String

    /// Cached `mongodb+srv` flag so a row can render without re-parsing.
    var isSRV: Bool

    var authMethod: AuthMethod
    var username: String?
    var authDatabase: String?
    var authMechanism: AuthMechanism

    var tls: TLSConfiguration
    var ssh: SSHConfiguration
    var advanced: AdvancedOptions

    var lastUsedAt: Date?
    var createdAt: Date

    // MARK: Init

    init(
        id: UUID = UUID(),
        name: String,
        environment: ConnectionEnvironment = .none,
        colorTag: ConnectionColorTag = .neutral,
        group: String? = nil,
        isFavorite: Bool = false,
        isReadOnly: Bool = false,
        uriString: String = "mongodb://localhost:27017",
        isSRV: Bool = false,
        authMethod: AuthMethod = .none,
        username: String? = nil,
        authDatabase: String? = nil,
        authMechanism: AuthMechanism = .default,
        tls: TLSConfiguration = TLSConfiguration(),
        ssh: SSHConfiguration = SSHConfiguration(),
        advanced: AdvancedOptions = AdvancedOptions(),
        lastUsedAt: Date? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.environment = environment
        self.colorTag = colorTag
        self.group = group
        self.isFavorite = isFavorite
        self.isReadOnly = isReadOnly
        self.uriString = uriString
        self.isSRV = isSRV
        self.authMethod = authMethod
        self.username = username
        self.authDatabase = authDatabase
        self.authMechanism = authMechanism
        self.tls = tls
        self.ssh = ssh
        self.advanced = advanced
        self.lastUsedAt = lastUsedAt
        self.createdAt = createdAt
    }

    /// Builds a profile from a connection string, deriving every field the URI carries and
    /// dropping the password (which the caller stores in the Keychain).
    init(name: String, uri: MongoURI, environment: ConnectionEnvironment = .none) {
        var stripped = uri.secretStripped

        var advanced = AdvancedOptions()
        advanced.replicaSet = stripped.options["replicaSet"]
        advanced.readPreference = stripped.options["readPreference"].flatMap(ReadPreference.init(rawValue:))
        advanced.defaultDatabase = stripped.defaultDatabase
        advanced.connectTimeoutMS = stripped.options["connectTimeoutMS"].flatMap(Int.init)
        advanced.socketTimeoutMS = stripped.options["socketTimeoutMS"].flatMap(Int.init)
        advanced.appName = stripped.options["appName"]

        var extra: [String: String] = [:]
        let modelled: Set<String> = [
            "replicaset", "readpreference", "connecttimeoutms", "sockettimeoutms",
            "appname", "authsource", "authmechanism", "tls", "ssl",
            "tlsallowinvalidcertificates", "tlscafile", "tlscertificatekeyfile",
        ]
        for (key, value) in stripped.options where !modelled.contains(key.lowercased()) {
            extra[key] = value
        }
        advanced.extraOptions = extra

        var tls = TLSConfiguration()
        let tlsValue = stripped.options["tls"] ?? stripped.options["ssl"]
        tls.isEnabled = tlsValue.map { $0.lowercased() == "true" } ?? uri.isSRV
        tls.caPath = stripped.options["tlsCAFile"]
        tls.certificatePath = stripped.options["tlsCertificateKeyFile"]
        tls.allowInvalidCertificates =
            (stripped.options["tlsAllowInvalidCertificates"]?.lowercased() == "true")

        let mechanismValue = stripped.options["authMechanism"]?.uppercased()
        let method: AuthMethod
        switch mechanismValue {
        case "MONGODB-X509": method = .x509
        case "PLAIN": method = .ldap
        case "GSSAPI": method = .kerberos
        case "MONGODB-AWS": method = .awsIAM
        default: method = (uri.username?.isEmpty == false) ? .scramUserPass : .none
        }

        let mechanism: AuthMechanism
        switch mechanismValue {
        case "SCRAM-SHA-1": mechanism = .scramSHA1
        case "SCRAM-SHA-256": mechanism = .scramSHA256
        default: mechanism = .default
        }

        stripped.password = nil

        self.init(
            name: name,
            environment: environment,
            uriString: stripped.string,
            isSRV: stripped.isSRV,
            authMethod: method,
            username: stripped.username,
            authDatabase: stripped.options["authSource"],
            authMechanism: mechanism,
            tls: tls,
            advanced: advanced
        )
    }

    // MARK: Codable (tolerant — an older or newer file never breaks the store)

    enum CodingKeys: String, CodingKey {
        case id, name, environment, colorTag, group, isFavorite, isReadOnly
        case uriString, isSRV, authMethod, username, authDatabase, authMechanism
        case tls, ssh, advanced, lastUsedAt, createdAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? "Untitled connection"
        environment = try container.decodeIfPresent(ConnectionEnvironment.self, forKey: .environment) ?? .none
        colorTag = try container.decodeIfPresent(ConnectionColorTag.self, forKey: .colorTag) ?? .neutral
        group = try container.decodeIfPresent(String.self, forKey: .group)
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
        isReadOnly = try container.decodeIfPresent(Bool.self, forKey: .isReadOnly) ?? false
        uriString = try container.decodeIfPresent(String.self, forKey: .uriString) ?? "mongodb://localhost:27017"
        isSRV = try container.decodeIfPresent(Bool.self, forKey: .isSRV) ?? uriString.hasPrefix("mongodb+srv://")
        authMethod = try container.decodeIfPresent(AuthMethod.self, forKey: .authMethod) ?? .none
        username = try container.decodeIfPresent(String.self, forKey: .username)
        authDatabase = try container.decodeIfPresent(String.self, forKey: .authDatabase)
        authMechanism = try container.decodeIfPresent(AuthMechanism.self, forKey: .authMechanism) ?? .default
        tls = try container.decodeIfPresent(TLSConfiguration.self, forKey: .tls) ?? TLSConfiguration()
        ssh = try container.decodeIfPresent(SSHConfiguration.self, forKey: .ssh) ?? SSHConfiguration()
        advanced = try container.decodeIfPresent(AdvancedOptions.self, forKey: .advanced) ?? AdvancedOptions()
        lastUsedAt = try container.decodeIfPresent(Date.self, forKey: .lastUsedAt)
        createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
    }

    // MARK: Derived

    /// The stored URI, parsed. `nil` only if the file was edited by hand into invalid shape.
    var parsedURI: MongoURI? { MongoURI.parse(uriString) }

    /// What the UI shows: the stored (already secret-free) string, with a mask where a password
    /// is known to exist in the Keychain.
    func displayURI(hasStoredPassword: Bool) -> String {
        guard hasStoredPassword, var uri = parsedURI, uri.username?.isEmpty == false else {
            return uriString
        }
        uri.password = ""
        return uri.redactedString
    }

    /// The string handed to the driver, with the Keychain secret injected and every modelled
    /// form field re-applied. Never logged — log `uriString` instead (NFR-4).
    func resolvedURIString(password: String?) -> String {
        guard var uri = parsedURI else { return uriString }

        if let replicaSet = advanced.replicaSet, !replicaSet.isEmpty {
            uri.options["replicaSet"] = replicaSet
        }
        if let readPreference = advanced.readPreference {
            uri.options["readPreference"] = readPreference.uriValue
        }
        if let connectTimeoutMS = advanced.connectTimeoutMS {
            uri.options["connectTimeoutMS"] = String(connectTimeoutMS)
        }
        if let socketTimeoutMS = advanced.socketTimeoutMS {
            uri.options["socketTimeoutMS"] = String(socketTimeoutMS)
        }
        if let appName = advanced.appName, !appName.isEmpty {
            uri.options["appName"] = appName
        }
        if let authDatabase, !authDatabase.isEmpty {
            uri.options["authSource"] = authDatabase
        }
        if let mechanism = authMethod.uriMechanism {
            uri.options["authMechanism"] = mechanism
        } else if let mechanism = authMechanism.uriValue {
            uri.options["authMechanism"] = mechanism
        }
        if tls.isEnabled { uri.options["tls"] = "true" }
        if tls.allowInvalidCertificates { uri.options["tlsAllowInvalidCertificates"] = "true" }
        if let caPath = tls.caPath, !caPath.isEmpty { uri.options["tlsCAFile"] = caPath }
        if let certPath = tls.certificatePath, !certPath.isEmpty {
            uri.options["tlsCertificateKeyFile"] = certPath
        }
        for (key, value) in advanced.extraOptions.sorted(by: { $0.key < $1.key }) {
            uri.options[key] = value
        }
        if let defaultDatabase = advanced.defaultDatabase, !defaultDatabase.isEmpty {
            uri.defaultDatabase = defaultDatabase
        }
        if let username, !username.isEmpty { uri.username = username }
        uri.password = (password?.isEmpty == false) ? password : nil
        return uri.string
    }

    /// Mono summary in the connection row: `URI · replicaSet · authMethod` (CONN-3).
    var summary: String {
        var parts: [String] = [parsedURI?.hostsOnlyString ?? uriString]
        if let replicaSet = advanced.replicaSet, !replicaSet.isEmpty { parts.append(replicaSet) }
        if ssh.isEnabled { parts.append("SSH tunnel") }
        if authMethod != .none || !ssh.isEnabled { parts.append(authMethod.shortLabel) }
        return parts.joined(separator: " · ")
    }

    /// A copy ready to be saved as a new profile (CONN-9 duplicate).
    func duplicated(nameSuffix: String = " copy") -> ConnectionProfile {
        var copy = self
        copy.id = UUID()
        copy.name = name + nameSuffix
        copy.isFavorite = false
        copy.lastUsedAt = nil
        copy.createdAt = Date()
        return copy
    }

    /// Defence in depth for exports: guarantees no password can ride along in the URI even if
    /// one was ever written into `uriString` by an older build or a hand-edited file (IMPEX-5).
    func exportSanitised() -> ConnectionProfile {
        var copy = self
        if let uri = parsedURI, uri.password != nil {
            copy.uriString = uri.secretStripped.string
        }
        return copy
    }

    /// A profile is usable once it has a name and a parseable URI with at least one host.
    var validationError: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the connection a name." }
        do {
            let uri = try MongoURI(parsing: uriString)
            if uri.hosts.isEmpty { return "Add at least one host." }
        } catch let error as MongoURIError {
            return error.message
        } catch {
            return error.localizedDescription
        }
        return nil
    }

    var isValid: Bool { validationError == nil }
}
