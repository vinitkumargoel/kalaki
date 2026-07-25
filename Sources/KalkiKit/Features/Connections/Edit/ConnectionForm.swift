import Foundation

// MARK: - Tabs

/// The five tabs of the edit sheet (CONN-4, design 2d).
enum ConnectionEditTab: String, CaseIterable, Identifiable, Sendable {
    case general
    case authentication
    case tls
    case ssh
    case advanced

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .authentication: return "Authentication"
        case .tls: return "TLS/SSL"
        case .ssh: return "SSH Tunnel"
        case .advanced: return "Advanced"
        }
    }
}

// MARK: - Host row

/// One editable entry of the multi-host list on the General tab.
///
/// The port is held as text so a half-typed value ("270") is not silently thrown away, and
/// ``entry`` is `nil` for anything that cannot go into a connection string.
struct ConnectionHostRow: Identifiable, Equatable {

    let id: UUID
    var host: String
    var port: String

    init(id: UUID = UUID(), host: String = "", port: String = "") {
        self.id = id
        self.host = host
        self.port = port
    }

    init(entry: (host: String, port: Int?)) {
        self.init(host: entry.host, port: entry.port.map(String.init) ?? "")
    }

    /// The `(host, port)` pair this row contributes to the URI, or `nil` when it is unusable.
    var entry: (host: String, port: Int?)? {
        let trimmedHost = host.trimmingCharacters(in: .whitespaces)
        guard !trimmedHost.isEmpty else { return nil }
        let trimmedPort = port.trimmingCharacters(in: .whitespaces)
        guard !trimmedPort.isEmpty else { return (host: trimmedHost, port: nil) }
        guard let number = Int(trimmedPort), (1...65_535).contains(number) else { return nil }
        return (host: trimmedHost, port: number)
    }

    /// Inline complaint for this row, or `nil` when it is fine.
    var error: String? {
        let trimmedHost = host.trimmingCharacters(in: .whitespaces)
        let trimmedPort = port.trimmingCharacters(in: .whitespaces)
        if trimmedHost.isEmpty, trimmedPort.isEmpty { return nil }
        if trimmedHost.isEmpty { return "Enter a host name." }
        guard !trimmedPort.isEmpty else { return nil }
        guard let number = Int(trimmedPort) else { return "“\(trimmedPort)” is not a port number." }
        guard (1...65_535).contains(number) else { return "Port \(number) is out of range — use 1 to 65535." }
        return nil
    }

    /// Rows compare by content: the identity only exists so SwiftUI can track the field.
    static func == (lhs: ConnectionHostRow, rhs: ConnectionHostRow) -> Bool {
        lhs.host == rhs.host && lhs.port == rhs.port
    }
}

// MARK: - Option keys

/// URI option names Kalki models with a dedicated control. Everything else round-trips through
/// the Advanced tab's raw parameter editor, so nothing the user typed is ever dropped (CONN-4).
enum ConnectionOptionKey {
    static let replicaSet = "replicaSet"
    static let readPreference = "readPreference"
    static let connectTimeoutMS = "connectTimeoutMS"
    static let socketTimeoutMS = "socketTimeoutMS"
    static let appName = "appName"
    static let authSource = "authSource"
    static let authMechanism = "authMechanism"
    static let tls = "tls"
    static let ssl = "ssl"
    static let tlsAllowInvalidCertificates = "tlsAllowInvalidCertificates"
    static let tlsCAFile = "tlsCAFile"
    static let tlsCertificateKeyFile = "tlsCertificateKeyFile"

    /// Lowercased names the typed controls own — MongoDB option keys are case-insensitive.
    static let modelled: Set<String> = [
        replicaSet, readPreference, connectTimeoutMS, socketTimeoutMS, appName,
        authSource, authMechanism, tls, ssl, tlsAllowInvalidCertificates,
        tlsCAFile, tlsCertificateKeyFile,
    ].reduce(into: Set<String>()) { $0.insert($1.lowercased()) }

    static func isModelled(_ key: String) -> Bool { modelled.contains(key.lowercased()) }
}

// MARK: - Form

/// Everything the edit sheet edits, and the engine behind the connection-string ⇄ form
/// two-way sync (CONN-4).
///
/// The invariant that makes the sync lossless: **the URI is the storage**, not a rendering.
/// Every string-expressible control reads and writes ``MongoURI`` components directly — typed
/// fields are computed properties over `uri.options`, so option order, duplicate keys and the
/// user's own spelling of a key all survive a round trip through the form. Fields that have no
/// URI equivalent (name, environment, colour, group, read-only, SSH, certificate paths) are
/// stored beside the URI and simply do not participate in the string.
///
/// The password is held separately and never written into ``uri``: the string field shows
/// ``MongoURI/passwordMask`` and `connections.json` stores the password-free form (CONN-6).
struct ConnectionForm: Equatable {

    // MARK: Identity

    var id: UUID
    var createdAt: Date
    var lastUsedAt: Date?

    // MARK: Fields with no URI representation

    var name: String
    var environment: ConnectionEnvironment
    var colorTag: ConnectionColorTag
    var group: String
    var isFavorite: Bool
    var isReadOnly: Bool

    /// Client key file. `tlsCertificateKeyFile` covers cert+key in a URI, so a separate key file
    /// only lives here.
    var tlsKeyPath: String

    var ssh: SSHConfiguration

    // MARK: Secrets (Keychain-backed, never in the URI or connections.json)

    var password: String
    var sshPassword: String
    var keyPassphrase: String

    // MARK: URI storage

    /// Hosts, edited as rows. Kept out of ``base`` so a half-typed row cannot destroy the URI.
    var hostRows: [ConnectionHostRow]

    /// Scheme, user, database and options. Its `hosts` array is always empty and its `password`
    /// always `nil` — ``uri`` splices both in.
    private var base: MongoURI

    /// Raw `key=value` lines for every option the typed controls do not own (Advanced tab).
    /// Stored as typed so an in-progress line is not reformatted under the cursor.
    var extraOptionsDraft: String

    // MARK: - Init

    init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        lastUsedAt: Date? = nil,
        name: String = "",
        environment: ConnectionEnvironment = .none,
        colorTag: ConnectionColorTag = .neutral,
        group: String = "",
        isFavorite: Bool = false,
        isReadOnly: Bool = false,
        tlsKeyPath: String = "",
        ssh: SSHConfiguration = SSHConfiguration(),
        password: String = "",
        sshPassword: String = "",
        keyPassphrase: String = "",
        uri: MongoURI = ConnectionForm.defaultURI
    ) {
        self.id = id
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
        self.name = name
        self.environment = environment
        self.colorTag = colorTag
        self.group = group
        self.isFavorite = isFavorite
        self.isReadOnly = isReadOnly
        self.tlsKeyPath = tlsKeyPath
        self.ssh = ssh
        self.password = password
        self.sshPassword = sshPassword
        self.keyPassphrase = keyPassphrase

        var stripped = uri
        stripped.password = nil
        self.hostRows = stripped.hosts.map(ConnectionHostRow.init(entry:))
        stripped.hosts = []
        self.base = stripped
        self.extraOptionsDraft = ConnectionForm.render(extraOptionsOf: stripped.options)
        if let carried = uri.password, !carried.isEmpty, carried != MongoURI.passwordMask {
            self.password = carried
        }
    }

    /// The connection string a brand-new profile starts from.
    static let defaultURI = MongoURI(hosts: [(host: "localhost", port: 27_017)])

    // MARK: - The URI

    /// The complete, password-free connection string model: `base` with the host rows spliced in.
    var uri: MongoURI {
        var copy = base
        copy.hosts = hostRows.compactMap(\.entry)
        return copy
    }

    /// Canonical, password-free string — what `connections.json` stores (CONN-6).
    var storedConnectionString: String { uri.string }

    /// The string the field shows: password replaced by ``MongoURI/passwordMask``.
    var displayConnectionString: String {
        guard !password.isEmpty, !(base.username ?? "").isEmpty else { return uri.string }
        var copy = uri
        copy.password = ""
        return copy.redactedString
    }

    /// The string a driver would use, with the real password spliced back in. Never logged.
    var resolvedConnectionString: String {
        guard !password.isEmpty, !(base.username ?? "").isEmpty else { return uri.string }
        return uri.withPassword(password).string
    }

    /// Applies an edited connection string to every form field (CONN-4 string → form).
    ///
    /// The password is only adopted when it actually changed: a string still carrying the mask
    /// means the user edited something else and the stored secret must survive.
    /// Throws ``MongoURIError`` (with a character position) and leaves the form untouched.
    mutating func apply(connectionString text: String) throws {
        let parsed = try MongoURI(parsing: text)

        if let typed = parsed.password {
            if typed != MongoURI.passwordMask { password = typed }
        } else {
            password = ""
        }

        var stripped = parsed
        stripped.password = nil
        hostRows = reconcileHostRows(with: stripped.hosts)
        stripped.hosts = []
        base = stripped
        extraOptionsDraft = ConnectionForm.render(extraOptionsOf: stripped.options)
    }

    /// Keeps a row's identity (and therefore the focused text field) when its host is unchanged.
    private func reconcileHostRows(with entries: [(host: String, port: Int?)]) -> [ConnectionHostRow] {
        entries.enumerated().map { index, entry in
            let existing = hostRows.indices.contains(index) ? hostRows[index] : nil
            return ConnectionHostRow(
                id: existing?.id ?? UUID(),
                host: entry.host,
                port: entry.port.map(String.init) ?? ""
            )
        }
    }

    // MARK: - Options plumbing

    /// Reads an option, treating an empty value as absent.
    private func option(_ key: String) -> String? {
        guard let value = base.options[key], !value.isEmpty else { return nil }
        return value
    }

    /// Writes an option in place (order preserved) or removes it when `value` is nil/empty.
    private mutating func setOption(_ key: String, _ value: String?) {
        if let value, !value.isEmpty {
            base.options[key] = value
        } else {
            base.options[key] = nil
        }
    }

    // MARK: - General tab

    var isSRV: Bool {
        get { base.isSRV }
        set {
            guard newValue != base.isSRV else { return }
            base.isSRV = newValue
            // A mongodb+srv:// string takes exactly one host and no port.
            if newValue {
                let first = hostRows.first ?? ConnectionHostRow(host: "")
                hostRows = [ConnectionHostRow(id: first.id, host: first.host, port: "")]
            }
        }
    }

    var defaultDatabase: String {
        get { base.defaultDatabase ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespaces)
            base.defaultDatabase = trimmed.isEmpty ? nil : trimmed
            if trimmed.isEmpty { base.includesPathSeparator = !base.options.isEmpty }
        }
    }

    mutating func addHostRow() {
        hostRows.append(ConnectionHostRow(host: "", port: ""))
    }

    mutating func removeHostRow(id: UUID) {
        guard hostRows.count > 1 else { return }
        hostRows.removeAll { $0.id == id }
    }

    // MARK: - Authentication tab

    var username: String {
        get { base.username ?? "" }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespaces)
            base.username = trimmed.isEmpty ? nil : trimmed
            if trimmed.isEmpty { password = "" }
        }
    }

    var authDatabase: String {
        get { option(ConnectionOptionKey.authSource) ?? "" }
        set { setOption(ConnectionOptionKey.authSource, newValue.trimmingCharacters(in: .whitespaces)) }
    }

    /// The raw `authMechanism` option value, uppercased, or `nil`.
    private var mechanismOption: String? { option(ConnectionOptionKey.authMechanism)?.uppercased() }

    /// Authentication method (CONN-4). Derived from the mechanism option and whether the string
    /// carries a username, exactly as `ConnectionProfile.init(name:uri:)` derives it.
    var authMethod: AuthMethod {
        get {
            switch mechanismOption {
            case "MONGODB-X509": return .x509
            case "PLAIN": return .ldap
            case "GSSAPI": return .kerberos
            case "MONGODB-AWS": return .awsIAM
            default: return (base.username?.isEmpty == false) ? .scramUserPass : .none
            }
        }
        set {
            switch newValue {
            case .none:
                setOption(ConnectionOptionKey.authMechanism, nil)
                base.username = nil
                password = ""
            case .scramUserPass:
                // Keep an explicit SCRAM radio, drop a mechanism belonging to another method.
                if let mechanism = mechanismOption,
                   mechanism != "SCRAM-SHA-1", mechanism != "SCRAM-SHA-256" {
                    setOption(ConnectionOptionKey.authMechanism, nil)
                }
            default:
                setOption(ConnectionOptionKey.authMechanism, newValue.uriMechanism)
                if !newValue.usesPassword { password = "" }
                if !newValue.usesUsername { base.username = nil }
            }
        }
    }

    /// SCRAM mechanism radio. Only meaningful for the username/password method.
    var authMechanism: AuthMechanism {
        get {
            switch mechanismOption {
            case "SCRAM-SHA-1": return .scramSHA1
            case "SCRAM-SHA-256": return .scramSHA256
            default: return .default
            }
        }
        set {
            guard authMethod == .scramUserPass || authMethod == .none else { return }
            setOption(ConnectionOptionKey.authMechanism, newValue.uriValue)
        }
    }

    /// How the failure panel names the mechanism actually in play (CONN-5 copy).
    var mechanismLabel: String {
        if let mechanism = mechanismOption, !mechanism.isEmpty { return mechanism }
        return authMethod.shortLabel
    }

    // MARK: - TLS tab

    var tlsEnabled: Bool {
        get { (option(ConnectionOptionKey.tls) ?? option(ConnectionOptionKey.ssl))?.lowercased() == "true" }
        set {
            setOption(ConnectionOptionKey.ssl, nil)
            setOption(ConnectionOptionKey.tls, newValue ? "true" : nil)
            if !newValue {
                setOption(ConnectionOptionKey.tlsAllowInvalidCertificates, nil)
                setOption(ConnectionOptionKey.tlsCAFile, nil)
                setOption(ConnectionOptionKey.tlsCertificateKeyFile, nil)
                tlsKeyPath = ""
                keyPassphrase = ""
            }
        }
    }

    var tlsAllowInvalidCertificates: Bool {
        get { option(ConnectionOptionKey.tlsAllowInvalidCertificates)?.lowercased() == "true" }
        set { setOption(ConnectionOptionKey.tlsAllowInvalidCertificates, newValue ? "true" : nil) }
    }

    var tlsCAPath: String {
        get { option(ConnectionOptionKey.tlsCAFile) ?? "" }
        set { setOption(ConnectionOptionKey.tlsCAFile, newValue) }
    }

    var tlsCertificatePath: String {
        get { option(ConnectionOptionKey.tlsCertificateKeyFile) ?? "" }
        set { setOption(ConnectionOptionKey.tlsCertificateKeyFile, newValue) }
    }

    // MARK: - Advanced tab

    var replicaSet: String {
        get { option(ConnectionOptionKey.replicaSet) ?? "" }
        set { setOption(ConnectionOptionKey.replicaSet, newValue.trimmingCharacters(in: .whitespaces)) }
    }

    var readPreference: ReadPreference? {
        get { option(ConnectionOptionKey.readPreference).flatMap(ReadPreference.init(rawValue:)) }
        set { setOption(ConnectionOptionKey.readPreference, newValue?.uriValue) }
    }

    var connectTimeoutText: String {
        get { option(ConnectionOptionKey.connectTimeoutMS) ?? "" }
        set { setOption(ConnectionOptionKey.connectTimeoutMS, newValue.trimmingCharacters(in: .whitespaces)) }
    }

    var socketTimeoutText: String {
        get { option(ConnectionOptionKey.socketTimeoutMS) ?? "" }
        set { setOption(ConnectionOptionKey.socketTimeoutMS, newValue.trimmingCharacters(in: .whitespaces)) }
    }

    var appName: String {
        get { option(ConnectionOptionKey.appName) ?? "" }
        set { setOption(ConnectionOptionKey.appName, newValue.trimmingCharacters(in: .whitespaces)) }
    }

    var connectTimeoutMS: Int? { Int(connectTimeoutText) }
    var socketTimeoutMS: Int? { Int(socketTimeoutText) }

    /// Applies the Advanced tab's raw editor to the URI, keeping every modelled option where it
    /// is and replacing the rest with what the user typed.
    /// Returns the lines that are not `key=value`, so the editor can complain inline.
    @discardableResult
    mutating func applyExtraOptionsDraft() -> [String] {
        let (pairs, invalid) = ConnectionForm.parse(extraOptions: extraOptionsDraft)
        var rebuilt = OrderedOptions()
        for pair in base.options where ConnectionOptionKey.isModelled(pair.key) {
            rebuilt.append(key: pair.key, value: pair.value)
        }
        for pair in pairs { rebuilt.append(key: pair.key, value: pair.value) }
        base.options = rebuilt
        if base.defaultDatabase == nil, rebuilt.isEmpty { base.includesPathSeparator = false }
        return invalid
    }

    var extraOptionsError: String? {
        let invalid = ConnectionForm.parse(extraOptions: extraOptionsDraft).invalid
        guard let first = invalid.first else { return nil }
        if invalid.count == 1 { return "“\(first)” must be written as key=value." }
        return "\(invalid.count) parameters are not written as key=value, starting with “\(first)”."
    }

    /// `key=value` lines for every option no typed control owns.
    static func render(extraOptionsOf options: OrderedOptions) -> String {
        options
            .filter { !ConnectionOptionKey.isModelled($0.key) }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: "\n")
    }

    /// Splits a raw editor's text into pairs and unusable lines.
    static func parse(
        extraOptions text: String
    ) -> (pairs: [(key: String, value: String)], invalid: [String]) {
        var pairs: [(key: String, value: String)] = []
        var invalid: [String] = []
        for rawLine in text.split(whereSeparator: { $0 == "\n" || $0 == "&" }) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            guard let equals = line.firstIndex(of: "=") else {
                invalid.append(line)
                continue
            }
            let key = String(line[line.startIndex..<equals]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: equals)...]).trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else {
                invalid.append(line)
                continue
            }
            pairs.append((key: key, value: value))
        }
        return (pairs, invalid)
    }

    // MARK: - Validation

    /// The first reason this connection cannot be saved, or `nil` when it is ready.
    var validationError: String? {
        if name.trimmingCharacters(in: .whitespaces).isEmpty { return "Give the connection a name." }
        if let rowError = hostRows.compactMap(\.error).first { return rowError }
        if hostRows.compactMap(\.entry).isEmpty { return "Add at least one host." }
        if isSRV, hostRows.compactMap(\.entry).count != 1 {
            return "A mongodb+srv:// connection takes exactly one host."
        }
        if let extraOptionsError { return extraOptionsError }
        if authMethod.usesUsername, username.isEmpty {
            return "\(authMethod.title) needs a username."
        }
        if !connectTimeoutText.isEmpty, Int(connectTimeoutText) == nil {
            return "Connect timeout must be a whole number of milliseconds."
        }
        if !socketTimeoutText.isEmpty, Int(socketTimeoutText) == nil {
            return "Socket timeout must be a whole number of milliseconds."
        }
        if ssh.isEnabled {
            if ssh.host.trimmingCharacters(in: .whitespaces).isEmpty { return "Enter the SSH tunnel host." }
            if ssh.user.trimmingCharacters(in: .whitespaces).isEmpty { return "Enter the SSH tunnel user." }
            if !(1...65_535).contains(ssh.port) { return "SSH port must be between 1 and 65535." }
            if ssh.authKind == .privateKey, (ssh.privateKeyPath ?? "").isEmpty {
                return "Choose the SSH private key file."
            }
        }
        return nil
    }

    var isValid: Bool { validationError == nil }

    /// Hosts as the test panel names them: `127.0.0.1:27018, 127.0.0.1:27019`.
    var hostsSummary: String {
        let entries = hostRows.compactMap(\.entry)
        guard !entries.isEmpty else { return "no host" }
        return entries.map { entry in
            guard let port = entry.port else { return entry.host }
            return "\(entry.host):\(port)"
        }.joined(separator: ", ")
    }

    // MARK: - Profile bridge

    /// Loads a saved profile. `resolvedURIString` is used rather than the raw stored string so a
    /// profile whose typed fields were set elsewhere (an import, an older build) still arrives
    /// with every option present in the URI.
    init(profile: ConnectionProfile, password: String = "", sshPassword: String = "", keyPassphrase: String = "") {
        let resolved = profile.resolvedURIString(password: nil)
        let parsed = MongoURI.parse(resolved) ?? MongoURI.parse(profile.uriString) ?? ConnectionForm.defaultURI

        self.init(
            id: profile.id,
            createdAt: profile.createdAt,
            lastUsedAt: profile.lastUsedAt,
            name: profile.name,
            environment: profile.environment,
            colorTag: profile.colorTag,
            group: profile.group ?? "",
            isFavorite: profile.isFavorite,
            isReadOnly: profile.isReadOnly,
            tlsKeyPath: profile.tls.keyPath ?? "",
            ssh: profile.ssh,
            password: password,
            sshPassword: sshPassword,
            keyPassphrase: keyPassphrase,
            uri: parsed
        )
    }

    /// The profile this form saves (CONN-1). Secret-free by construction.
    func makeProfile() -> ConnectionProfile {
        let canonical = uri
        var tls = TLSConfiguration()
        tls.isEnabled = tlsEnabled
        tls.caPath = tlsCAPath.isEmpty ? nil : tlsCAPath
        tls.certificatePath = tlsCertificatePath.isEmpty ? nil : tlsCertificatePath
        tls.keyPath = tlsKeyPath.isEmpty ? nil : tlsKeyPath
        tls.allowInvalidCertificates = tlsAllowInvalidCertificates

        var advanced = AdvancedOptions()
        advanced.replicaSet = replicaSet.isEmpty ? nil : replicaSet
        advanced.readPreference = readPreference
        advanced.defaultDatabase = defaultDatabase.isEmpty ? nil : defaultDatabase
        advanced.connectTimeoutMS = connectTimeoutMS
        advanced.socketTimeoutMS = socketTimeoutMS
        advanced.appName = appName.isEmpty ? nil : appName
        advanced.extraOptions = canonical.options.pairs
            .filter { !ConnectionOptionKey.isModelled($0.key) }
            .reduce(into: [String: String]()) { $0[$1.key] = $1.value }

        return ConnectionProfile(
            id: id,
            name: name.trimmingCharacters(in: .whitespaces),
            environment: environment,
            colorTag: colorTag,
            group: group.trimmingCharacters(in: .whitespaces).isEmpty
                ? nil
                : group.trimmingCharacters(in: .whitespaces),
            isFavorite: isFavorite,
            isReadOnly: isReadOnly,
            uriString: canonical.string,
            isSRV: canonical.isSRV,
            authMethod: authMethod,
            username: username.isEmpty ? nil : username,
            authDatabase: authDatabase.isEmpty ? nil : authDatabase,
            authMechanism: authMechanism,
            tls: tls,
            ssh: ssh,
            advanced: advanced,
            lastUsedAt: lastUsedAt,
            createdAt: createdAt
        )
    }

    /// The target a live connection test uses — built from what is on screen right now, not from
    /// the saved profile (CONN-5).
    ///
    /// Must carry `ssh:` exactly as the real profile does (``makeProfile()`` nine lines above),
    /// or Test Connection probes the bare MongoDB host instead of going through the bastion — a
    /// bastion-only host would then read as "unreachable" when Connect works fine.
    var testTarget: MongoTarget {
        MongoTarget(
            id: id,
            name: name.isEmpty ? "New connection" : name,
            uri: storedConnectionString,
            isReadOnly: isReadOnly,
            isProduction: environment == .prod,
            defaultDatabase: defaultDatabase.isEmpty ? nil : defaultDatabase,
            connectTimeoutMS: connectTimeoutMS ?? 10_000,
            socketTimeoutMS: socketTimeoutMS ?? 30_000,
            applicationName: appName.isEmpty ? "Kalki" : appName,
            ssh: makeProfile().sshTunnelOptions
        )
    }
}
