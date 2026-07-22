import Combine
import Foundation

/// Everything the app knows about saved connections (CONN-1/6/9, IMPEX-4/5).
///
/// Backed by `~/Library/Application Support/Kalki/connections.json`, written atomically after
/// every mutation. Secrets are never in this file — they live in ``KeychainVault`` and are
/// deleted with their profile.
@MainActor
final class ProfilesStore: ObservableObject {

    static let shared = ProfilesStore()

    // MARK: Published state

    /// Saved connections in user order.
    @Published private(set) var profiles: [ConnectionProfile] = []

    /// Groups the user created that currently hold no profiles (so an empty group survives).
    @Published private(set) var emptyGroups: [String] = []

    /// Last load/save failure, surfaced by the UI as a sticky STATE-3 toast. Cleared on the next
    /// successful write.
    @Published private(set) var lastError: String?

    /// Set when a corrupt `connections.json` was moved aside at launch, so the toast can offer
    /// "Show in Finder".
    @Published private(set) var quarantinedFileURL: URL?

    // MARK: Storage

    let fileURL: URL
    private let purgesKeychainOnRemove: Bool

    // MARK: Init

    init(
        directory: URL = KalkiStorage.defaultDirectory,
        fileName: String = KalkiStorage.connectionsFileName,
        purgesKeychainOnRemove: Bool = true
    ) {
        self.fileURL = directory.appendingPathComponent(fileName)
        self.purgesKeychainOnRemove = purgesKeychainOnRemove
        reload()
    }

    // MARK: - Persistence

    /// File envelope: `{version, profiles, groups}`.
    struct StoreFile: Codable {

        static let currentVersion = 1

        var version: Int
        var profiles: [ConnectionProfile]
        var groups: [String]

        init(version: Int = StoreFile.currentVersion, profiles: [ConnectionProfile], groups: [String]) {
            self.version = version
            self.profiles = profiles
            self.groups = groups
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decodeIfPresent(Int.self, forKey: .version) ?? StoreFile.currentVersion
            profiles = try container.decodeIfPresent([ConnectionProfile].self, forKey: .profiles) ?? []
            groups = try container.decodeIfPresent([String].self, forKey: .groups) ?? []
        }
    }

    static var fileVersion: Int { StoreFile.currentVersion }

    /// Reads the store from disk. A corrupt file is moved aside and the store starts empty —
    /// never a crash, always a reported error (STATE-3).
    func reload() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            profiles = []
            emptyGroups = []
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let file = try KalkiStorage.makeDecoder().decode(StoreFile.self, from: data)
            profiles = file.profiles
            emptyGroups = file.groups.filter { name in
                !file.profiles.contains { $0.group == name }
            }
            lastError = nil
            quarantinedFileURL = nil
        } catch {
            profiles = []
            emptyGroups = []
            let backup = try? KalkiStorage.quarantineCorruptFile(at: fileURL)
            quarantinedFileURL = backup
            if let backup {
                lastError = "Connections file could not be read and was moved to "
                    + "\(backup.lastPathComponent). Starting with an empty list."
            } else {
                lastError = "Connections file could not be read: \(error.localizedDescription)"
            }
        }
    }

    /// Writes the store. Failures land in ``lastError`` rather than being swallowed.
    func save() {
        let file = StoreFile(profiles: profiles, groups: allGroups)
        do {
            let data = try KalkiStorage.makeEncoder().encode(file)
            try KalkiStorage.writeAtomically(data, to: fileURL)
            lastError = nil
        } catch {
            lastError = "Connections could not be saved: \(error.localizedDescription)"
        }
    }

    // MARK: - Mutations

    /// Inserts or replaces a profile, keeping its position when it already exists.
    func upsert(_ profile: ConnectionProfile) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        if let group = profile.group, !group.isEmpty {
            emptyGroups.removeAll { $0 == group }
        }
        save()
    }

    /// Removes a profile and purges its Keychain secrets (CONN-6).
    func remove(id: UUID) {
        guard profiles.contains(where: { $0.id == id }) else { return }
        profiles.removeAll { $0.id == id }
        if purgesKeychainOnRemove { KeychainVault.deleteSecrets(profileID: id) }
        save()
    }

    func remove(ids: [UUID]) {
        for id in ids { remove(id: id) }
    }

    /// CONN-9 duplicate. Returns the new profile so the caller can select it.
    @discardableResult
    func duplicate(id: UUID) -> ConnectionProfile? {
        guard let original = profiles.first(where: { $0.id == id }) else { return nil }
        let copy = original.duplicated()
        if let index = profiles.firstIndex(where: { $0.id == id }) {
            profiles.insert(copy, at: profiles.index(after: index))
        } else {
            profiles.append(copy)
        }
        save()
        return copy
    }

    /// Records that a connection was opened — drives the welcome window's recents (CONN-2).
    func touch(id: UUID, at date: Date = Date()) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].lastUsedAt = date
        save()
    }

    func setFavorite(_ isFavorite: Bool, id: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].isFavorite = isFavorite
        save()
    }

    func toggleFavorite(id: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].isFavorite.toggle()
        save()
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        profiles.move(fromOffsets: source, toOffset: destination)
        save()
    }

    // MARK: - Groups (CONN-9)

    /// Groups in use, plus explicitly created empty ones, sorted.
    var allGroups: [String] {
        let used = Set(profiles.compactMap { profile -> String? in
            guard let group = profile.group, !group.isEmpty else { return nil }
            return group
        })
        return Array(used.union(emptyGroups)).sorted()
    }

    func createGroup(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, !allGroups.contains(trimmed) else { return }
        emptyGroups.append(trimmed)
        save()
    }

    func renameGroup(from oldName: String, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != oldName else { return }
        for index in profiles.indices where profiles[index].group == oldName {
            profiles[index].group = trimmed
        }
        emptyGroups = emptyGroups.map { $0 == oldName ? trimmed : $0 }
        save()
    }

    /// Removes a group; its profiles become ungrouped (never deleted).
    func removeGroup(_ name: String) {
        for index in profiles.indices where profiles[index].group == name {
            profiles[index].group = nil
        }
        emptyGroups.removeAll { $0 == name }
        save()
    }

    func profiles(inGroup group: String) -> [ConnectionProfile] {
        profiles.filter { $0.group == group }
    }

    // MARK: - Queries

    func profile(id: UUID) -> ConnectionProfile? { profiles.first { $0.id == id } }

    var favorites: [ConnectionProfile] { profiles.filter(\.isFavorite) }

    // MARK: - Duplicates (CONN-1)

    /// What makes two profiles "the same server" for duplicate detection: the host list, the
    /// database you land in, and who you land as.
    ///
    /// Deliberately not the raw `uriString` — that differs on option order and on options that do
    /// not change which data you are looking at, so comparing it would miss real duplicates. Also
    /// deliberately not the hosts alone: one server with two default databases, or with a
    /// read-only user beside an admin user, are genuinely different connections and must not be
    /// flagged. An unparseable URI falls back to the trimmed raw string.
    nonisolated static func endpointIdentity(of profile: ConnectionProfile) -> String {
        guard let uri = profile.parsedURI else {
            return profile.uriString.trimmingCharacters(in: .whitespaces).lowercased()
        }
        let hosts = uri.hosts
            .map { "\($0.host.lowercased()):\($0.port.map(String.init) ?? "")" }
            .sorted()
            .joined(separator: ",")
        let database = (uri.defaultDatabase ?? "").lowercased()
        let user = (profile.username ?? uri.username ?? "").lowercased()
        return "\(uri.isSRV ? "srv" : "std")|\(hosts)|\(database)|\(user)"
    }

    /// An already-saved profile pointing at the same place as `profile`, if there is one.
    /// `profile`'s own id is always excluded, so editing a connection never flags itself.
    func profileWithSameEndpoint(as profile: ConnectionProfile) -> ConnectionProfile? {
        let identity = Self.endpointIdentity(of: profile)
        return profiles.first { $0.id != profile.id && Self.endpointIdentity(of: $0) == identity }
    }

    /// `name` if it is free, else the first `name 2`, `name 3`, … that is.
    ///
    /// Names are labels, not keys, so a collision is resolved silently rather than blocking the
    /// save — but two identically named rows in the sidebar are indistinguishable, which is its
    /// own bug. `excluding` is the profile being edited, so re-saving it keeps its own name.
    func uniqueName(_ name: String, excluding id: UUID? = nil) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        let taken = Set(
            profiles
                .filter { $0.id != id }
                .map { $0.name.trimmingCharacters(in: .whitespaces).lowercased() }
        )
        guard taken.contains(trimmed.lowercased()) else { return trimmed }

        var suffix = 2
        while taken.contains("\(trimmed) \(suffix)".lowercased()) { suffix += 1 }
        return "\(trimmed) \(suffix)"
    }

    /// When a profile last mattered to the user: used, else created.
    ///
    /// A profile only gets a `lastUsedAt` once a connection to it is opened, and — on the welcome
    /// window — the only way to open one is to pick it out of this very list. Treating "never used"
    /// as "infinitely old" therefore dead-ends the first run: the connection you just added is
    /// saved correctly and still never appears. Falling back to `createdAt` is what makes a
    /// just-added connection the most recent thing you have done.
    nonisolated static func recency(of profile: ConnectionProfile) -> Date {
        profile.lastUsedAt ?? profile.createdAt
    }

    /// Top `limit` by ``recency(of:)``, most recent first — the welcome window list (CONN-2).
    /// Pure, so it can be tested without a store.
    nonisolated static func recents(
        from profiles: [ConnectionProfile],
        limit: Int = 5
    ) -> [ConnectionProfile] {
        profiles
            .sorted { recency(of: $0) > recency(of: $1) }
            .prefix(limit)
            .map { $0 }
    }

    func recents(limit: Int = 5) -> [ConnectionProfile] {
        Self.recents(from: profiles, limit: limit)
    }

    /// Live search over name, URI, group and environment badge (CONN-3 ⌘F).
    func search(_ text: String) -> [ConnectionProfile] {
        let needle = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return profiles }
        return profiles.filter { profile in
            profile.name.lowercased().contains(needle)
                || profile.uriString.lowercased().contains(needle)
                || (profile.group ?? "").lowercased().contains(needle)
                || (profile.environment.badgeText ?? "").lowercased().contains(needle)
        }
    }

    // MARK: - Export (IMPEX-4 / IMPEX-5)

    /// The Kalki export envelope. Contains profiles only — never a password, key or passphrase.
    struct ExportFile: Codable {

        static let currentVersion = 1

        var version: Int
        var generator: String
        var exportedAt: Date
        var containsSecrets: Bool
        var profiles: [ConnectionProfile]
    }

    static var exportVersion: Int { ExportFile.currentVersion }

    /// Writes the selected profiles (all of them when `ids` is empty) as Kalki JSON.
    /// Every profile is run through ``ConnectionProfile/exportSanitised()`` first, so the file
    /// cannot contain secret material (IMPEX-5).
    func export(ids: [UUID], to url: URL) throws {
        let selected = ids.isEmpty
            ? profiles
            : ids.compactMap { id in profiles.first { $0.id == id } }
        let file = ExportFile(
            version: ExportFile.currentVersion,
            generator: "Kalki",
            exportedAt: Date(),
            containsSecrets: false,
            profiles: selected.map { $0.exportSanitised() }
        )
        let data = try KalkiStorage.makeEncoder().encode(file)
        try KalkiStorage.writeAtomically(data, to: url)
    }

    // MARK: - Import (IMPEX-4)

    /// What an import produced, for the summary toast.
    struct ImportSummary: Equatable {
        /// `kalki`, `compass` or `generic`.
        var format: Format
        var imported: Int
        /// Entries that could not be mapped (unparseable URI, missing fields).
        var skipped: Int
        /// Ids that collided with an existing profile and were re-issued.
        var reidentified: Int

        enum Format: String, Equatable {
            case kalki
            case compass
            case generic

            var title: String {
                switch self {
                case .kalki: return "Kalki export"
                case .compass: return "Compass favorites"
                case .generic: return "connection list"
                }
            }
        }
    }

    enum ImportError: LocalizedError {
        case unreadable(String)
        case unrecognisedFormat

        var errorDescription: String? {
            switch self {
            case .unreadable(let detail): return "The file could not be read: \(detail)"
            case .unrecognisedFormat:
                return "This is not a Kalki export or a Compass favorites file."
            }
        }
    }

    /// Contract entry point: imports and returns how many profiles were added.
    @discardableResult
    func importProfiles(from url: URL) throws -> Int {
        try importSummary(from: url).imported
    }

    /// Full import with a summary. Merges by id; a colliding id gets a fresh UUID so an import
    /// never silently overwrites an existing connection.
    @discardableResult
    func importSummary(from url: URL) throws -> ImportSummary {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            throw ImportError.unreadable(error.localizedDescription)
        }

        var summary: ImportSummary
        var incoming: [ConnectionProfile]

        if let kalki = try? KalkiStorage.makeDecoder().decode(ExportFile.self, from: data),
           !kalki.profiles.isEmpty {
            incoming = kalki.profiles
            summary = ImportSummary(format: .kalki, imported: 0, skipped: 0, reidentified: 0)
        } else if let store = try? KalkiStorage.makeDecoder().decode(StoreFile.self, from: data),
                  !store.profiles.isEmpty {
            incoming = store.profiles
            summary = ImportSummary(format: .kalki, imported: 0, skipped: 0, reidentified: 0)
        } else {
            let object = try? JSONSerialization.jsonObject(with: data)
            let (profiles, skipped, format) = try Self.mapForeignExport(object)
            incoming = profiles
            summary = ImportSummary(format: format, imported: 0, skipped: skipped, reidentified: 0)
        }

        for var profile in incoming {
            profile.uriString = profile.exportSanitised().uriString
            if profiles.contains(where: { $0.id == profile.id }) {
                profile.id = UUID()
                summary.reidentified += 1
            }
            profiles.append(profile)
            summary.imported += 1
            if let group = profile.group, !group.isEmpty {
                emptyGroups.removeAll { $0 == group }
            }
        }
        save()
        return summary
    }

    /// Best-effort mapping of a Compass favorites export, or of any simple
    /// `[{name, uri}]`-shaped connection list. Unknown fields are skipped and counted.
    private static func mapForeignExport(
        _ object: Any?
    ) throws -> ([ConnectionProfile], Int, ImportSummary.Format) {

        /// Compass writes `{"connections": [...]}`; some versions write a bare array.
        let entries: [[String: Any]]
        var format: ImportSummary.Format = .generic

        if let dictionary = object as? [String: Any] {
            if let connections = dictionary["connections"] as? [[String: Any]] {
                entries = connections
                format = .compass
            } else if let favorites = dictionary["favorites"] as? [[String: Any]] {
                entries = favorites
                format = .compass
            } else {
                throw ImportError.unrecognisedFormat
            }
        } else if let array = object as? [[String: Any]] {
            entries = array
        } else {
            throw ImportError.unrecognisedFormat
        }

        var profiles: [ConnectionProfile] = []
        var skipped = 0

        for entry in entries {
            let favorite = entry["favorite"] as? [String: Any]
            let connectionOptions = entry["connectionOptions"] as? [String: Any]

            let uriText = (connectionOptions?["connectionString"] as? String)
                ?? (entry["connectionString"] as? String)
                ?? (entry["uri"] as? String)
                ?? (entry["url"] as? String)

            guard let uriText, let uri = try? MongoURI(parsing: uriText) else {
                skipped += 1
                continue
            }
            if format == .generic, connectionOptions != nil || favorite != nil {
                format = .compass
            }

            let name = (favorite?["name"] as? String)
                ?? (entry["name"] as? String)
                ?? uri.hosts.first?.host
                ?? "Imported connection"

            var profile = ConnectionProfile(name: name, uri: uri)
            if let colorText = favorite?["color"] as? String {
                profile.colorTag = Self.mapImportedColor(colorText)
            }
            if let isFavorite = entry["isFavorite"] as? Bool { profile.isFavorite = isFavorite }
            if favorite != nil { profile.isFavorite = true }
            if let group = (favorite?["group"] as? String) ?? (entry["group"] as? String) {
                profile.group = group
            }
            profiles.append(profile)
        }

        if profiles.isEmpty, skipped == 0 { throw ImportError.unrecognisedFormat }
        return (profiles, skipped, format)
    }

    /// Compass colours arrive either as hex or as its palette names.
    private static func mapImportedColor(_ text: String) -> ConnectionColorTag {
        switch text.lowercased() {
        case "color1", "red", "pink": return .terracotta
        case "color2", "orange", "yellow": return .amber
        case "color3", "green": return .sage
        case "color4", "purple", "iris": return .lilac
        case "color5", "blue", "cyan": return .steel
        case "color6", "gray", "grey", "no color": return .neutral
        default:
            return text.hasPrefix("#") ? ConnectionColorTag.nearest(toHex: text) : .neutral
        }
    }
}
