import Combine
import Foundation

// MARK: - Tree state

/// Load state of one level of the sidebar tree (STATE-2 / STATE-3).
enum SidebarPhase: Equatable {
    /// Never expanded.
    case idle
    /// Connecting or listing — the row shows a spinner, its children show skeleton rows.
    case loading
    case loaded
    /// Classified failure. `retryable` decides whether the row offers Retry.
    case failed(message: String, retryable: Bool)

    var isLoading: Bool { self == .loading }

    var failure: (message: String, retryable: Bool)? {
        if case .failed(let message, let retryable) = self { return (message, retryable) }
        return nil
    }
}

/// One database under a connection.
struct SidebarDatabase: Identifiable, Equatable {
    var name: String
    var sizeOnDisk: Int64
    var isEmptyDatabase: Bool
    var collections: [CollectionInfo] = []
    var phase: SidebarPhase = .idle
    /// When the collection list and its counts were last read (STATE-7).
    var refreshedAt: Date?

    var id: String { name }
}

/// One saved connection's subtree.
struct SidebarConnection: Identifiable, Equatable {
    var profileID: UUID
    var databases: [SidebarDatabase] = []
    var phase: SidebarPhase = .idle
    var refreshedAt: Date?

    var id: UUID { profileID }

    func database(_ name: String) -> SidebarDatabase? { databases.first { $0.name == name } }
}

/// Identifies a database row across connections.
struct DatabaseKey: Hashable, Codable, Sendable {
    var connectionID: UUID
    var database: String
}

/// What the sidebar currently highlights (NAV-1 accent tint).
enum SidebarSelection: Hashable {
    case connection(UUID)
    case database(DatabaseKey)
    case collection(DatabaseKey, String)

    var connectionID: UUID {
        switch self {
        case .connection(let id): return id
        case .database(let key): return key.connectionID
        case .collection(let key, _): return key.connectionID
        }
    }

    var database: String? {
        switch self {
        case .connection: return nil
        case .database(let key): return key.database
        case .collection(let key, _): return key.database
        }
    }

    var collection: String? {
        if case .collection(_, let name) = self { return name }
        return nil
    }
}

// MARK: - Model

/// Live state of the connection → database → collection tree (NAV-1…NAV-5).
///
/// Everything here comes from the server: `listDatabases` for the middle level, `listCollections`
/// (with `$collStats` merged in by ``MongoSession``) for the leaves and their counts. Nothing is
/// pre-populated and nothing is cached across a refresh.
@MainActor
final class WorkspaceSidebarModel: ObservableObject {

    /// Per-connection subtrees, keyed by profile id. Row order comes from `ProfilesStore`.
    @Published private(set) var nodes: [UUID: SidebarConnection] = [:]

    @Published var expandedConnections: Set<UUID> = []
    @Published var expandedDatabases: Set<DatabaseKey> = []

    /// NAV-2 filter text. Empty means "show everything".
    @Published var filterText: String = ""

    /// NAV-1 selection.
    @Published var selection: SidebarSelection?

    /// Number of in-flight sidebar loads — feeds the status bar's activity region (STATE-8).
    @Published private(set) var activeLoads: Int = 0

    private let hub: SessionHub
    private let profiles: ProfilesStore
    /// Read when a session is opened, so the auto-reconnect preference reaches the driver.
    private let settings: SettingsStore
    private var loadTasks: [String: Task<Void, Never>] = [:]

    /// `settings` has no default value on purpose: a default argument is evaluated in a
    /// nonisolated context, and `SettingsStore.shared` is main-actor isolated (an error under the
    /// Swift 6 language mode). Callers pass `.shared` from their own main-actor context instead.
    init(hub: SessionHub, profiles: ProfilesStore, settings: SettingsStore) {
        self.hub = hub
        self.profiles = profiles
        self.settings = settings
    }

    /// The shared settings store with an otherwise explicit wiring.
    convenience init(hub: SessionHub, profiles: ProfilesStore) {
        self.init(hub: hub, profiles: profiles, settings: .shared)
    }

    /// App default: the shared hub, profile store and settings.
    convenience init() {
        self.init(hub: .shared, profiles: .shared, settings: .shared)
    }

    deinit {
        for task in loadTasks.values { task.cancel() }
    }

    // MARK: - Reading

    func node(_ id: UUID) -> SidebarConnection {
        nodes[id] ?? SidebarConnection(profileID: id)
    }

    func database(_ key: DatabaseKey) -> SidebarDatabase? {
        nodes[key.connectionID]?.database(key.database)
    }

    func collection(_ key: DatabaseKey, _ name: String) -> CollectionInfo? {
        database(key)?.collections.first { $0.name == name }
    }

    func isExpanded(connection id: UUID) -> Bool { expandedConnections.contains(id) }
    func isExpanded(database key: DatabaseKey) -> Bool { expandedDatabases.contains(key) }

    // MARK: - Connection level (NAV-3: expand connects on demand)

    /// Collapses an expanded connection, or expands it — connecting first when needed.
    func toggle(connection profile: ConnectionProfile) {
        if expandedConnections.contains(profile.id) {
            expandedConnections.remove(profile.id)
        } else {
            expandedConnections.insert(profile.id)
            if node(profile.id).databases.isEmpty {
                loadDatabases(profile: profile)
            }
        }
    }

    /// Expands (connecting on demand) without collapsing an already-open connection.
    func expand(profile: ConnectionProfile, reload: Bool = false) {
        expandedConnections.insert(profile.id)
        if reload || node(profile.id).databases.isEmpty {
            loadDatabases(profile: profile, force: reload)
        }
    }

    /// Connects if necessary, then lists databases (NAV-1 / NAV-5).
    func loadDatabases(profile: ConnectionProfile, force: Bool = false) {
        let key = "db:\(profile.id.uuidString)"
        if !force, loadTasks[key] != nil { return }
        loadTasks[key]?.cancel()

        update(profile.id) { $0.phase = .loading }
        beginLoad()

        loadTasks[key] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.loadTasks[key] = nil
                self.endLoad()
            }
            do {
                let session = try await self.connectedSession(for: profile)
                let infos = try await session.listDatabases()
                if Task.isCancelled { return }
                self.applyDatabases(infos, to: profile.id)
            } catch {
                if Task.isCancelled { return }
                self.applyFailure(error, to: profile.id)
            }
        }
    }

    /// Returns the live session for a profile, opening and connecting it if needed.
    func connectedSession(for profile: ConnectionProfile) async throws -> MongoSession {
        if let session = hub.session(id: profile.id), hub.state(id: profile.id).isConnected {
            return session
        }
        let secret = SecretsStore.shared.secret(profileID: profile.id)
        // `mongoTarget(applying:)` folds in the Settings › Connections auto-reconnect preference
        // (CONN-7 / STATE-6) — the plain `mongoTarget` ignores it.
        return try await hub.connect(profile.mongoTarget(applying: settings), secret: secret)
    }

    private func applyDatabases(_ infos: [DatabaseInfo], to id: UUID) {
        update(id) { node in
            let existing = Dictionary(uniqueKeysWithValues: node.databases.map { ($0.name, $0) })
            node.databases = infos.map { info in
                var database = existing[info.name] ?? SidebarDatabase(
                    name: info.name,
                    sizeOnDisk: info.sizeOnDisk,
                    isEmptyDatabase: info.isEmpty
                )
                database.sizeOnDisk = info.sizeOnDisk
                database.isEmptyDatabase = info.isEmpty
                return database
            }
            node.phase = .loaded
            node.refreshedAt = Date()
        }
        // Re-read collections for every database still on screen, so counts follow NAV-5.
        for key in expandedDatabases where key.connectionID == id {
            if nodes[id]?.database(key.database) != nil {
                loadCollections(key, force: true)
            }
        }
    }

    private func applyFailure(_ error: Error, to id: UUID) {
        let kalaki = error as? KalakiError
        update(id) { node in
            node.phase = .failed(
                message: kalaki?.errorDescription ?? error.localizedDescription,
                retryable: kalaki?.isRetryable ?? true
            )
        }
    }

    /// Disconnects a connection and drops its subtree (CTX-1 Disconnect).
    func disconnect(profileID: UUID) async {
        expandedConnections.remove(profileID)
        expandedDatabases = expandedDatabases.filter { $0.connectionID != profileID }
        nodes[profileID] = SidebarConnection(profileID: profileID)
        if selection?.connectionID == profileID { selection = nil }
        await hub.close(id: profileID)
    }

    /// Forgets a removed profile's subtree (CTX-1 Remove Connection).
    func forget(profileID: UUID) {
        nodes[profileID] = nil
        expandedConnections.remove(profileID)
        expandedDatabases = expandedDatabases.filter { $0.connectionID != profileID }
        if selection?.connectionID == profileID { selection = nil }
    }

    // MARK: - Database level

    func toggle(database key: DatabaseKey) {
        if expandedDatabases.contains(key) {
            expandedDatabases.remove(key)
        } else {
            expandedDatabases.insert(key)
            if database(key)?.collections.isEmpty ?? true {
                loadCollections(key)
            }
        }
    }

    func expand(database key: DatabaseKey) {
        expandedDatabases.insert(key)
        if database(key)?.collections.isEmpty ?? true {
            loadCollections(key)
        }
    }

    /// Lists collections and merges their `$collStats` counts (NAV-1 short counts, NAV-5).
    func loadCollections(_ key: DatabaseKey, force: Bool = false) {
        let taskKey = "coll:\(key.connectionID.uuidString):\(key.database)"
        if !force, loadTasks[taskKey] != nil { return }
        loadTasks[taskKey]?.cancel()

        guard let profile = profiles.profile(id: key.connectionID) else { return }
        updateDatabase(key) { $0.phase = .loading }
        beginLoad()

        loadTasks[taskKey] = Task { [weak self] in
            guard let self else { return }
            defer {
                self.loadTasks[taskKey] = nil
                self.endLoad()
            }
            do {
                let session = try await self.connectedSession(for: profile)
                let infos = try await session.listCollections(db: key.database)
                if Task.isCancelled { return }
                self.updateDatabase(key) { database in
                    database.collections = infos.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                    database.phase = .loaded
                    database.refreshedAt = Date()
                }
            } catch {
                if Task.isCancelled { return }
                let kalaki = error as? KalakiError
                self.updateDatabase(key) { database in
                    database.phase = .failed(
                        message: kalaki?.errorDescription ?? error.localizedDescription,
                        retryable: kalaki?.isRetryable ?? true
                    )
                }
            }
        }
    }

    /// NAV-5 entry point for the rest of the app: re-read one database's collections and counts
    /// after an insert / delete / import / drop changed them.
    func refresh(db key: DatabaseKey) {
        guard nodes[key.connectionID]?.database(key.database) != nil else { return }
        loadCollections(key, force: true)
    }

    /// NAV-5 for a whole connection: re-read the database list (and every open database).
    func refresh(connection profile: ConnectionProfile) {
        loadDatabases(profile: profile, force: true)
    }

    /// Drops a database out of the tree after `dropDatabase` (CTX-2).
    func removeDatabase(_ key: DatabaseKey) {
        update(key.connectionID) { $0.databases.removeAll { $0.name == key.database } }
        expandedDatabases.remove(key)
        if selection?.database == key.database, selection?.connectionID == key.connectionID {
            selection = .connection(key.connectionID)
        }
    }

    // MARK: - Filtering (NAV-2)

    /// The databases to draw for a connection, given the live filter.
    ///
    /// A database survives when its own name matches or when at least one of its collections
    /// does; in the latter case only the matching collections are drawn, which is what makes the
    /// filter read as a search rather than a hide.
    func visibleDatabases(for connectionID: UUID) -> [SidebarDatabase] {
        let needle = filterText.trimmingCharacters(in: .whitespaces)
        let all = node(connectionID).databases
        guard !needle.isEmpty else { return all }
        return all.filter { database in
            if FuzzyFilter.matches(needle, in: database.name) { return true }
            return database.collections.contains { FuzzyFilter.matches(needle, in: $0.name) }
        }
    }

    /// The collections to draw for a database, given the live filter.
    func visibleCollections(for key: DatabaseKey) -> [CollectionInfo] {
        let all = database(key)?.collections ?? []
        let needle = filterText.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return all }
        if FuzzyFilter.matches(needle, in: key.database) { return all }
        return all.filter { FuzzyFilter.matches(needle, in: $0.name) }
    }

    /// While filtering, every loaded database is drawn open so matches are actually visible.
    func isEffectivelyExpanded(database key: DatabaseKey) -> Bool {
        if !filterText.trimmingCharacters(in: .whitespaces).isEmpty,
           database(key)?.collections.isEmpty == false {
            return true
        }
        return expandedDatabases.contains(key)
    }

    /// Highlight indices for a row label under the current filter (NAV-2 "highlights matches").
    func highlight(_ text: String) -> [Int] {
        let needle = filterText.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return [] }
        return FuzzyFilter.match(needle, in: text)?.indices ?? []
    }

    /// Esc clears the filter (NAV-2).
    func clearFilter() { filterText = "" }

    // MARK: - Keyboard navigation (NFR-2)

    /// One arrow key in the tree.
    enum Move { case up, down, left, right }

    /// The tree flattened to the rows the user can land on, in the order they are drawn.
    ///
    /// The view builds its rows from exactly these calls (`visibleDatabases`,
    /// `isEffectivelyExpanded`, `visibleCollections`), so the keyboard walks the same list the
    /// eye does — skeleton, error and empty rows are not selectable and are correctly absent.
    func visibleRows(profiles: [ConnectionProfile]) -> [SidebarSelection] {
        var rows: [SidebarSelection] = []
        for profile in profiles {
            rows.append(.connection(profile.id))
            guard isExpanded(connection: profile.id) else { continue }
            for database in visibleDatabases(for: profile.id) {
                let key = DatabaseKey(connectionID: profile.id, database: database.name)
                rows.append(.database(key))
                guard isEffectivelyExpanded(database: key) else { continue }
                for info in visibleCollections(for: key) {
                    rows.append(.collection(key, info.name))
                }
            }
        }
        return rows
    }

    /// Moves the selection for an arrow key. Returns `true` when the key was consumed, so the
    /// view can let an unhandled key fall through.
    ///
    /// ↑/↓ walk the flattened rows; → opens a closed node (loading its children on demand) or
    /// steps into the first child; ← closes an open node or steps out to its parent.
    @discardableResult
    func move(_ direction: Move, profiles: [ConnectionProfile]) -> Bool {
        let rows = visibleRows(profiles: profiles)
        guard !rows.isEmpty else { return false }
        guard let current = selection, let index = rows.firstIndex(of: current) else {
            // Nothing (or something no longer drawn) is selected: land on the first row.
            selection = rows.first
            return true
        }

        switch direction {
        case .up:
            guard index > 0 else { return false }
            selection = rows[index - 1]
        case .down:
            guard index + 1 < rows.count else { return false }
            selection = rows[index + 1]
        case .right:
            return expandOrDescend(current, profiles: profiles, rows: rows, index: index)
        case .left:
            return collapseOrAscend(current, rows: rows, index: index)
        }
        return true
    }

    private func expandOrDescend(
        _ current: SidebarSelection,
        profiles: [ConnectionProfile],
        rows: [SidebarSelection],
        index: Int
    ) -> Bool {
        switch current {
        case .connection(let id):
            guard let profile = profiles.first(where: { $0.id == id }) else { return false }
            if !isExpanded(connection: id) {
                expand(profile: profile)
                return true
            }
        case .database(let key):
            if !isEffectivelyExpanded(database: key) {
                expand(database: key)
                return true
            }
        case .collection:
            return false
        }
        // Already open: step onto the first child, if it is drawn.
        guard index + 1 < rows.count, depth(of: rows[index + 1]) > depth(of: current) else { return false }
        selection = rows[index + 1]
        return true
    }

    private func collapseOrAscend(_ current: SidebarSelection, rows: [SidebarSelection], index: Int) -> Bool {
        switch current {
        case .connection(let id):
            guard isExpanded(connection: id) else { return false }
            expandedConnections.remove(id)
            return true
        case .database(let key):
            if isEffectivelyExpanded(database: key), expandedDatabases.contains(key) {
                expandedDatabases.remove(key)
                return true
            }
            selection = .connection(key.connectionID)
            return true
        case .collection(let key, _):
            selection = .database(key)
            return true
        }
    }

    private func depth(of selection: SidebarSelection) -> Int {
        switch selection {
        case .connection: return 0
        case .database: return 1
        case .collection: return 2
        }
    }

    // MARK: - Mutation helpers

    private func update(_ id: UUID, _ change: (inout SidebarConnection) -> Void) {
        var node = nodes[id] ?? SidebarConnection(profileID: id)
        change(&node)
        nodes[id] = node
    }

    private func updateDatabase(_ key: DatabaseKey, _ change: (inout SidebarDatabase) -> Void) {
        update(key.connectionID) { node in
            guard let index = node.databases.firstIndex(where: { $0.name == key.database }) else { return }
            change(&node.databases[index])
        }
    }

    private func beginLoad() { activeLoads += 1 }
    private func endLoad() { activeLoads = max(0, activeLoads - 1) }

    /// Verification-harness seam: installs a fixed tree so a snapshot case can render a state
    /// that needs a server without one. Never called from app code — the app's tree is only ever
    /// filled by ``loadDatabases(profile:force:)`` and ``loadCollections(_:force:)``.
    func installFixtureTree(_ fixture: [UUID: SidebarConnection]) {
        nodes = fixture
    }

    /// Cancels every in-flight sidebar load (window closing, NFR-3 clean cancellation).
    func cancelAll() {
        for task in loadTasks.values { task.cancel() }
        loadTasks.removeAll()
        activeLoads = 0
    }
}
