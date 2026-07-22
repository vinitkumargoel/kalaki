import Combine
import Foundation

/// The live namespace half of the palette index: every database, collection and view of every
/// **connected** session, with its real document count.
///
/// Two things force this to be a cache rather than an on-demand query:
///
/// * `listDatabases` + `listCollections` (with `$collStats` merged in) is tens of round trips on a
///   seeded server — far past the 100 ms open budget.
/// * Entries are pre-tokenized for ``PaletteFuzzy``; doing that work while the user waits would
///   blow the same budget from the other side.
///
/// So the index refreshes in the background whenever a session connects, and again (without
/// blocking) each time the palette opens. Every value in it came from a live MongoDB call — there
/// is no seeded or sample content anywhere in this type.
@MainActor
final class PaletteNamespaceIndex: ObservableObject {

    /// The app-wide index. Tests and self-tests construct their own against a private hub.
    static let shared = PaletteNamespaceIndex()

    /// Pre-tokenized rows for the COLLECTIONS and DATABASES sections.
    @Published private(set) var entries: [PaletteEntry] = []

    /// Rows for the CONNECTIONS section — every saved profile, connected or not.
    @Published private(set) var connectionEntries: [PaletteEntry] = []

    /// `true` while at least one connection is being read.
    @Published private(set) var isRefreshing = false

    /// Last background failure, shown inline by the palette rather than swallowed (STATE-3).
    @Published private(set) var lastError: String?

    /// When the namespace half last completed a refresh.
    @Published private(set) var refreshedAt: Date?

    private let hub: SessionHub
    private let profiles: ProfilesStore

    /// One connection's raw reading of the server.
    ///
    /// Rows are built from this in ``rebuildNamespaceEntries()`` rather than at fetch time,
    /// because whether a row names its connection depends on how many *other* connections are in
    /// the index — a fact that changes after a given connection has already been read.
    private struct Fetched {
        let connectionName: String
        /// Databases in server order, each with its own collections and views.
        let databases: [(name: String, collections: [CollectionInfo])]
    }

    private var fetched: [UUID: Fetched] = [:]
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var cancellables: Set<AnyCancellable> = []
    private var observedStates: [UUID: Bool] = [:]
    /// Set by ``installFixture(namespaces:connections:)``; freezes the namespace half so a
    /// harness-installed index is never overwritten by a hub update.
    private var usesFixture = false

    init(hub: SessionHub? = nil, profiles: ProfilesStore? = nil) {
        self.hub = hub ?? .shared
        self.profiles = profiles ?? .shared
        rebuildConnectionEntries()
    }

    deinit {
        for task in tasks.values { task.cancel() }
    }

    // MARK: - Observation

    /// Starts mirroring the hub: a connection that becomes connected is read immediately, one
    /// that goes away drops out of the index.
    func start() {
        guard cancellables.isEmpty else { return }

        hub.$connections
            .receive(on: RunLoop.main)
            .sink { [weak self] connections in
                self?.applyConnections(connections)
            }
            .store(in: &cancellables)

        profiles.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuildConnectionEntries()
            }
            .store(in: &cancellables)

        applyConnections(hub.connections)
    }

    private func applyConnections(_ connections: [SessionHub.Connection]) {
        let live = Set(connections.map(\.id))

        for id in fetched.keys where !live.contains(id) {
            fetched[id] = nil
            tasks[id]?.cancel()
            tasks[id] = nil
            observedStates[id] = nil
        }

        for connection in connections {
            let wasConnected = observedStates[connection.id] ?? false
            let isConnected = connection.state.isConnected
            observedStates[connection.id] = isConnected

            if isConnected, !wasConnected {
                refresh(connectionID: connection.id)
            } else if !isConnected, wasConnected {
                fetched[connection.id] = nil
            }
        }

        rebuildNamespaceEntries()
        rebuildConnectionEntries()
    }

    // MARK: - Refreshing

    /// Re-reads every connected session. Fire-and-forget: the palette never waits on it.
    func refreshAll() {
        for connection in hub.connections where connection.state.isConnected {
            refresh(connectionID: connection.id)
        }
    }

    /// Re-reads one session's databases and collections.
    func refresh(connectionID: UUID) {
        guard let session = hub.session(id: connectionID),
              hub.state(id: connectionID).isConnected else { return }

        tasks[connectionID]?.cancel()
        isRefreshing = true

        let profile = profiles.profile(id: connectionID)
        let connectionName = hub.connection(id: connectionID)?.name ?? profile?.name ?? "connection"

        tasks[connectionID] = Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    self?.tasks[connectionID] = nil
                    self?.isRefreshing = self?.tasks.isEmpty == false
                }
            }
            do {
                let databases = try await session.listDatabases()
                if Task.isCancelled { return }

                var read: [(name: String, collections: [CollectionInfo])] = []
                read.reserveCapacity(databases.count)

                for database in databases {
                    if Task.isCancelled { return }
                    let collections = (try? await session.listCollections(db: database.name)) ?? []
                    read.append((name: database.name, collections: collections))
                }

                if Task.isCancelled { return }
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.fetched[connectionID] = Fetched(connectionName: connectionName, databases: read)
                    self.lastError = nil
                    self.refreshedAt = Date()
                    self.rebuildNamespaceEntries()
                }
            } catch {
                if Task.isCancelled { return }
                let message = (error as? KalakiError)?.errorDescription ?? error.localizedDescription
                await MainActor.run { [weak self] in
                    self?.lastError = "\(connectionName): \(message)"
                }
            }
        }
    }

    /// Cancels every in-flight read (window closing, test teardown).
    func cancelAll() {
        for task in tasks.values { task.cancel() }
        tasks.removeAll()
        isRefreshing = false
    }

    // MARK: - Entry construction

    private func rebuildNamespaceEntries() {
        guard !usesFixture else { return }

        // With a second server in the index, every row names its connection — otherwise two
        // servers that both have `shop.orders` would produce two indistinguishable rows.
        let showsConnectionName = fetched.count > 1

        var built: [PaletteEntry] = []
        built.reserveCapacity(fetched.values.reduce(0) { $0 + $1.databases.count * 8 })

        for (connectionID, data) in fetched.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
            for database in data.databases {
                built.append(
                    Self.databaseEntry(
                        connectionID: connectionID,
                        connectionName: data.connectionName,
                        database: database.name,
                        collectionCount: database.collections.count,
                        showsConnectionName: showsConnectionName
                    )
                )
                for info in database.collections {
                    built.append(
                        Self.collectionEntry(
                            connectionID: connectionID,
                            connectionName: data.connectionName,
                            info: info,
                            showsConnectionName: showsConnectionName
                        )
                    )
                }
            }
        }

        entries = built
    }

    private func rebuildConnectionEntries() {
        connectionEntries = profiles.profiles.map { profile in
            Self.connectionEntry(profile: profile, state: hub.state(id: profile.id))
        }
    }

    static func collectionEntry(
        connectionID: UUID,
        connectionName: String,
        info: CollectionInfo,
        showsConnectionName: Bool
    ) -> PaletteEntry {
        var badges: [PaletteBadge] = []
        switch info.kind {
        case .view: badges.append(.view)
        case .timeseries: badges.append(.timeSeries)
        case .collection: break
        }

        var detail: String?
        if info.kind != .view, let stats = info.stats {
            detail = "\(ShortCount.text(stats.documentCount)) docs"
        }
        if showsConnectionName {
            detail = detail.map { "\($0) · \(connectionName)" } ?? connectionName
        }

        let namespace = info.database + "." + info.name
        return PaletteEntry(
            id: "ns:\(connectionID.uuidString):\(namespace)",
            section: .collections,
            title: namespace,
            detail: detail,
            badges: badges,
            symbol: info.isView ? "eye" : "tablecells",
            accessibilityLabel: "\(info.isView ? "View" : "Collection") \(namespace) on \(connectionName)"
                + (detail.map { ", \($0)" } ?? ""),
            payload: .collection(
                TabTarget(connectionID: connectionID, database: info.database, collection: info.name),
                isView: info.isView
            )
        )
    }

    static func databaseEntry(
        connectionID: UUID,
        connectionName: String,
        database: String,
        collectionCount: Int,
        showsConnectionName: Bool
    ) -> PaletteEntry {
        var detail = "\(collectionCount) collection\(collectionCount == 1 ? "" : "s")"
        if showsConnectionName { detail += " · \(connectionName)" }
        return PaletteEntry(
            id: "db:\(connectionID.uuidString):\(database)",
            section: .databases,
            title: database,
            detail: detail,
            symbol: "cylinder",
            accessibilityLabel: "Database \(database) on \(connectionName), \(detail)",
            payload: .database(TabTarget(connectionID: connectionID, database: database))
        )
    }

    static func connectionEntry(profile: ConnectionProfile, state: SessionState) -> PaletteEntry {
        var badges: [PaletteBadge] = []
        if let tone = EnvBadge.Tone.parse(profile.environment.rawValue) { badges.append(.environment(tone)) }
        if profile.isReadOnly { badges.append(.readOnly) }

        let detail = state.isConnected
            ? "connected"
            : MongoURIRewriter.redacted(profile.uriString)

        return PaletteEntry(
            id: "conn:\(profile.id.uuidString)",
            section: .connections,
            title: profile.name,
            detail: detail,
            badges: badges,
            symbol: state.isConnected ? "bolt.horizontal.circle.fill" : "bolt.horizontal.circle",
            accessibilityLabel: "Connection \(profile.name), \(state.isConnected ? "connected" : "not connected")",
            payload: .connection(profile.id)
        )
    }

    // MARK: - Harness seam

    /// Verification seam: installs pre-built namespace rows so a snapshot case can draw the
    /// overlay without a server, and so the 2 000-entry performance case has an index to filter.
    /// Never called from app code — the app's index is only ever filled by ``refresh(connectionID:)``.
    func installFixture(namespaces: [PaletteEntry], connections: [PaletteEntry] = []) {
        usesFixture = true
        fetched.removeAll()
        entries = namespaces
        if !connections.isEmpty { connectionEntries = connections }
        refreshedAt = Date()
    }
}
