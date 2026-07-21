import Foundation

/// Analyzed field lists per namespace, published for the query bar's field-name autocomplete
/// (QRY-5).
///
/// The query bar ships operator-only completion until a schema analysis has run; the moment the
/// user analyses `shop.orders`, this cache carries its real field paths — nothing invented, every
/// entry came out of a live `$sample`.
@MainActor
final class SchemaCache: ObservableObject {

    static let shared = SchemaCache()

    // MARK: - Types

    /// One completion candidate.
    struct Field: Hashable, Sendable, Identifiable {
        let path: String
        /// `str · int` — shown as the completion's detail text.
        let typeSummary: String
        let presenceFraction: Double
        let isMixedType: Bool

        var id: String { path }

        /// `63%` — the second detail column.
        var presenceText: String { SchemaFormat.percent(presenceFraction) }
    }

    /// What one analysis run contributed.
    struct Entry: Hashable, Sendable {
        let connectionID: UUID
        let namespace: String
        let fields: [Field]
        let sampledDocumentCount: Int
        let analysedAt: Date
    }

    private struct Key: Hashable {
        let connectionID: UUID
        let namespace: String
    }

    // MARK: - State

    /// Keyed by connection + namespace, so two servers with a `shop.orders` each stay separate.
    @Published private(set) var entriesByNamespace: [String: Entry] = [:]

    private var storage: [Key: Entry] = [:] {
        didSet {
            entriesByNamespace = Dictionary(
                storage.map { ($0.key.connectionID.uuidString + "/" + $0.key.namespace, $0.value) },
                uniquingKeysWith: { first, _ in first }
            )
        }
    }

    init() {}

    // MARK: - Writing

    /// Publishes the field list of a finished analysis.
    func store(_ result: SchemaAnalysisResult, connectionID: UUID) {
        var seen = Set<String>()
        var fields: [Field] = []
        for node in result.allNodes where node.kind == .field {
            guard seen.insert(node.queryPath).inserted else { continue }
            fields.append(
                Field(
                    path: node.queryPath,
                    typeSummary: node.typeSummary,
                    presenceFraction: node.presenceFraction,
                    isMixedType: node.isMixedType
                )
            )
        }
        storage[Key(connectionID: connectionID, namespace: result.namespace)] = Entry(
            connectionID: connectionID,
            namespace: result.namespace,
            fields: fields,
            sampledDocumentCount: result.sampledDocumentCount,
            analysedAt: result.analysedAt
        )
    }

    /// Drops one namespace's entry (a collection was dropped or renamed).
    func forget(connectionID: UUID, namespace: String) {
        storage[Key(connectionID: connectionID, namespace: namespace)] = nil
    }

    /// Drops everything a closed connection contributed.
    func forget(connectionID: UUID) {
        for key in storage.keys where key.connectionID == connectionID {
            storage[key] = nil
        }
    }

    func removeAll() {
        storage.removeAll()
    }

    // MARK: - Reading

    func entry(connectionID: UUID, namespace: String) -> Entry? {
        storage[Key(connectionID: connectionID, namespace: namespace)]
    }

    func fieldPaths(connectionID: UUID, namespace: String) -> [String] {
        entry(connectionID: connectionID, namespace: namespace)?.fields.map(\.path) ?? []
    }

    /// Autocomplete lookup: prefix matches first, then substring matches, each ordered by how
    /// common the field is in the sample.
    func completions(
        connectionID: UUID,
        namespace: String,
        prefix: String,
        limit: Int = 20
    ) -> [Field] {
        guard let fields = entry(connectionID: connectionID, namespace: namespace)?.fields else { return [] }
        let needle = prefix.lowercased()
        guard !needle.isEmpty else {
            return Array(fields.sorted { $0.presenceFraction > $1.presenceFraction }.prefix(limit))
        }
        let prefixed = fields.filter { $0.path.lowercased().hasPrefix(needle) }
        let contained = fields.filter {
            !$0.path.lowercased().hasPrefix(needle) && $0.path.lowercased().contains(needle)
        }
        let ranked = prefixed.sorted { $0.presenceFraction > $1.presenceFraction }
            + contained.sorted { $0.presenceFraction > $1.presenceFraction }
        return Array(ranked.prefix(limit))
    }
}
