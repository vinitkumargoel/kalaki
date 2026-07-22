import Foundation
import MongoKitten

/// Which fields are indexed, per collection (QRY-5).
///
/// The direct answer to "only the indexes we have": a field you can filter on quickly is a
/// different thing from a field that merely exists, and the completion panel should not present
/// them as equals. This is deliberately a mirror of ``SchemaCache`` — same keying, same
/// forgetting, same `@Published` shape — because the two are read together and a second design
/// for the same job would only be one more thing to keep in step.
///
/// It holds *metadata* only: index names and key order. It never reads a document.
@MainActor
final class IndexHintCache: ObservableObject {

    static let shared = IndexHintCache()

    // MARK: - Types

    struct Entry: Hashable, Sendable {
        let connectionID: UUID
        let namespace: String
        let keyPaths: [IndexKeyPath]
        let fetchedAt: Date
    }

    private struct Key: Hashable {
        let connectionID: UUID
        let namespace: String
    }

    // MARK: - State

    @Published private(set) var entriesByNamespace: [String: Entry] = [:]

    private var storage: [Key: Entry] = [:] {
        didSet {
            entriesByNamespace = Dictionary(
                storage.map { ($0.key.connectionID.uuidString + "/" + $0.key.namespace, $0.value) },
                uniquingKeysWith: { first, _ in first }
            )
        }
    }

    /// Namespaces with a fetch in flight, so a burst of keystrokes cannot start a burst of
    /// `listIndexes` calls.
    private var inFlight: Set<Key> = []

    init() {}

    // MARK: - Writing

    /// Publishes an index list. Called by the Indexes tab whenever it loads — which is free, and
    /// covers the common case where the user has already looked at the indexes.
    func store(_ indexes: [IndexInfo], connectionID: UUID, namespace: String) {
        storage[Key(connectionID: connectionID, namespace: namespace)] = Entry(
            connectionID: connectionID,
            namespace: namespace,
            keyPaths: Self.keyPaths(from: indexes),
            fetchedAt: Date()
        )
    }

    /// Flattens index key documents into one path-per-field list.
    ///
    /// Position within the key is preserved because it is the whole point: in
    /// `{ status: 1, placedAt: -1 }`, `status` can be filtered on alone and `placedAt` cannot.
    ///
    /// `nonisolated` because it is a pure transform — the cache is main-actor isolated, but this
    /// needs nothing from it and callers should not have to hop actors to flatten a key spec.
    nonisolated static func keyPaths(from indexes: [IndexInfo]) -> [IndexKeyPath] {
        indexes.flatMap { index in
            index.key.pairs.enumerated().map { position, pair in
                IndexKeyPath(
                    path: pair.key,
                    indexName: index.name,
                    position: position,
                    isUnique: index.isUnique,
                    isHidden: index.isHidden
                )
            }
        }
    }

    func forget(connectionID: UUID, namespace: String) {
        storage[Key(connectionID: connectionID, namespace: namespace)] = nil
    }

    func forget(connectionID: UUID) {
        for key in storage.keys where key.connectionID == connectionID {
            storage[key] = nil
        }
    }

    func removeAll() {
        storage.removeAll()
        inFlight.removeAll()
    }

    // MARK: - Reading

    func entry(connectionID: UUID, namespace: String) -> Entry? {
        storage[Key(connectionID: connectionID, namespace: namespace)]
    }

    func keyPaths(connectionID: UUID, namespace: String) -> [IndexKeyPath] {
        entry(connectionID: connectionID, namespace: namespace)?.keyPaths ?? []
    }

    /// `true` when this collection's indexes have never been fetched.
    func isUnknown(connectionID: UUID, namespace: String) -> Bool {
        entry(connectionID: connectionID, namespace: namespace) == nil
    }

    // MARK: - Fetching

    /// Fetches `listIndexes` once per collection, on first focus of a query editor.
    ///
    /// This *is* a server call the user did not explicitly ask for, which is why it is limited to
    /// exactly one per collection per session and reads only catalogue metadata — no documents,
    /// nothing that touches the data. It is also the one thing that makes index-aware suggestions
    /// possible at all.
    func loadIfNeeded(
        connectionID: UUID,
        namespace: String,
        session: MongoSession,
        database: String,
        collection: String
    ) {
        let key = Key(connectionID: connectionID, namespace: namespace)
        guard storage[key] == nil, !inFlight.contains(key) else { return }
        inFlight.insert(key)

        Task { [weak self] in
            defer { self?.inFlight.remove(key) }
            do {
                let indexes = try await session.listIndexes(db: database, coll: collection)
                self?.store(indexes, connectionID: connectionID, namespace: namespace)
            } catch is CancellationError {
                return
            } catch {
                // Suggestions still work; they simply carry no index badges. Not worth
                // interrupting the user over — a failed catalogue read is visible in the Indexes
                // tab, which is where it belongs.
                return
            }
        }
    }
}
