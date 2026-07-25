import Combine
import Foundation

/// The app-wide registry of live ``MongoSession`` actors (CONN-7: "multiple simultaneous live
/// connections … per-connection session with state").
///
/// One session exists per profile id for as long as the connection is open. The hub subscribes to
/// each session's `AsyncStream<SessionState>` and republishes it as `@Published` state, so the
/// sidebar dot, the status bar and any banner all read the same value without any of them holding
/// the actor. Views never construct a `MongoSession` themselves — that would let two windows open
/// two pools for the same profile.
///
/// `ObservableObject` comes from Combine, not SwiftUI: nothing under `Mongo/` imports SwiftUI.
@MainActor
public final class SessionHub: ObservableObject {

    /// The hub the app uses. Tests and self-tests create their own instances instead, so they
    /// never disturb the running app's connections.
    public static let shared = SessionHub()

    /// One open connection, in the shape a list row wants it.
    public struct Connection: Identifiable, Sendable, Equatable {
        public let id: UUID
        public var target: MongoTarget
        public var state: SessionState
        public var serverInfo: ServerInfo?
        /// When the connection was first opened, for "connected 3 min ago" copy.
        public var openedAt: Date
        /// Caveats the session wants shown next to this connection — today, the replica-set
        /// pinning an SSH tunnel forces (CONN-4). Empty for an ordinary direct connection.
        public var notes: [String] = []

        public var name: String { target.name }
        public var isReadOnly: Bool { target.isReadOnly }
        public var isProduction: Bool { target.isProduction }
        /// Password-free connection string, safe to show or log (NFR-4).
        public var redactedURI: String { MongoURIRewriter.redacted(target.uri) }
        /// `kalki@bastion:22` when this connection runs through an SSH tunnel (CONN-4).
        public var tunnelSummary: String? { target.ssh?.summary }
    }

    /// Open connections, in the order they were opened.
    @Published public private(set) var connections: [Connection] = []

    /// The connection the workspace is currently showing. Cleared when that one closes.
    @Published public var activeConnectionID: UUID?

    private struct Record {
        let session: MongoSession
        var observer: Task<Void, Never>?
    }

    private var records: [UUID: Record] = [:]

    public init() {}

    // MARK: - Lookup

    /// The live session for `id`, or `nil` when that profile has no open connection.
    public func session(id: UUID) -> MongoSession? { records[id]?.session }

    public func connection(id: UUID) -> Connection? { connections.first { $0.id == id } }

    public func state(id: UUID) -> SessionState { connection(id: id)?.state ?? .disconnected }

    /// The session the workspace is pointed at.
    public var activeSession: MongoSession? { activeConnectionID.flatMap(session(id:)) }

    public var activeConnection: Connection? { activeConnectionID.flatMap(connection(id:)) }

    /// How many sessions are actually connected right now (SHELL-3 status bar).
    public var connectedCount: Int { connections.filter { $0.state.isConnected }.count }

    public var isEmpty: Bool { connections.isEmpty }

    // MARK: - Opening

    /// Returns the existing session for `target.id`, or creates (but does not connect) one.
    ///
    /// Creating is idempotent: calling this twice for the same profile hands back the same actor,
    /// which is the whole point of routing through the hub.
    @discardableResult
    public func open(
        _ target: MongoTarget,
        secret: String? = nil,
        sshSecret: String? = nil
    ) -> MongoSession {
        if let existing = records[target.id]?.session {
            update(id: target.id) { $0.target = target }
            return existing
        }

        let session = MongoSession(target: target, secret: secret, sshSecret: sshSecret)
        records[target.id] = Record(session: session, observer: nil)
        connections.append(
            Connection(id: target.id, target: target, state: .disconnected, serverInfo: nil, openedAt: Date())
        )
        if activeConnectionID == nil { activeConnectionID = target.id }
        startObserving(id: target.id, session: session)
        return session
    }

    /// Opens (if needed) and connects, making the connection active on success.
    ///
    /// Throws the classified ``KalkiError`` so the caller can put it on a STATE-3 surface; the
    /// session's own state is `.error(...)` either way, so a late observer still sees the failure.
    @discardableResult
    public func connect(
        _ target: MongoTarget,
        secret: String? = nil,
        sshSecret: String? = nil
    ) async throws -> MongoSession {
        let session = open(target, secret: secret, sshSecret: sshSecret)
        do {
            try await session.connect()
        } catch {
            // The state stream is asynchronous, so publish the outcome synchronously as well:
            // a caller that awaited `connect` must never observe a stale `.connecting`.
            await refresh(id: target.id, session: session)
            throw error
        }
        await refresh(id: target.id, session: session)
        activeConnectionID = target.id
        return session
    }

    /// Reconnects an already-open connection — the "Retry" affordance on a connection error.
    @discardableResult
    public func reconnect(id: UUID) async throws -> MongoSession {
        guard let record = records[id] else {
            throw KalkiError.network("That connection is no longer open.")
        }
        await record.session.disconnect()
        do {
            try await record.session.connect()
        } catch {
            await refresh(id: id, session: record.session)
            throw error
        }
        await refresh(id: id, session: record.session)
        return record.session
    }

    // MARK: - Closing

    /// Disconnects and forgets one connection. Safe to call for an unknown id.
    public func close(id: UUID) async {
        guard let record = records.removeValue(forKey: id) else { return }
        record.observer?.cancel()
        await record.session.disconnect()
        connections.removeAll { $0.id == id }
        if activeConnectionID == id { activeConnectionID = connections.first?.id }
    }

    /// Disconnects everything — app termination, and "Disconnect all" in the menu.
    public func closeAll() async {
        for id in Array(records.keys) { await close(id: id) }
        connections.removeAll()
        activeConnectionID = nil
    }

    // MARK: - State plumbing

    /// Mirrors one session's state stream into `connections`.
    private func startObserving(id: UUID, session: MongoSession) {
        let task = Task { [weak self] in
            let stream = await session.stateStream()
            for await state in stream {
                guard let self else { return }
                if Task.isCancelled { return }
                await self.apply(state: state, id: id, session: session)
            }
        }
        records[id]?.observer = task
    }

    /// Pulls the session's authoritative state and server info into the published row.
    private func refresh(id: UUID, session: MongoSession) async {
        let state = await session.state
        await apply(state: state, id: id, session: session)
    }

    private func apply(state: SessionState, id: UUID, session: MongoSession) async {
        let info = state.isConnected ? await session.serverInfoIfKnown : nil
        let notes = await session.notes
        update(id: id) { connection in
            connection.state = state
            connection.notes = notes
            if let info { connection.serverInfo = info }
        }
    }

    private func update(id: UUID, _ change: (inout Connection) -> Void) {
        guard let index = connections.firstIndex(where: { $0.id == id }) else { return }
        var connection = connections[index]
        change(&connection)
        guard connection != connections[index] else { return }
        connections[index] = connection
    }
}
