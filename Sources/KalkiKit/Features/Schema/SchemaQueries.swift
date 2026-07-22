import Foundation
import MongoKitten

// MARK: - Filter building

/// The three filter shapes SCHEMA-4 seeds into the Documents tab.
enum SchemaQueryBuilder {

    /// `{ field: value }`
    static func equals(path: String, value: Primitive) -> BSONDocument {
        [path: value]
    }

    /// `{ field: { $exists: true } }`
    static func exists(path: String) -> BSONDocument {
        [path: ["$exists": true] as BSONDocument]
    }

    /// `{ field: { $exists: false } }` — the complement, offered because a 63 % presence row
    /// makes the reader want the other 37 %.
    static func missing(path: String) -> BSONDocument {
        [path: ["$exists": false] as BSONDocument]
    }

    /// `{ field: { $type: "string" } }`
    static func type(path: String, alias: String) -> BSONDocument {
        [path: ["$type": alias] as BSONDocument]
    }

    /// mongosh literal syntax, exactly what the query bar accepts and
    /// ``BSONBridge/parseRelaxed(_:)`` round-trips.
    static func text(_ filter: BSONDocument) -> String {
        BSONBridge.extendedJSON(value: filter, flavor: .shell, pretty: false)
    }
}

/// One "Query this" action offered by a row, a type segment or a value chip (SCHEMA-4).
struct SchemaQueryAction: Identifiable, Hashable, Sendable {

    enum Shape: String, Hashable, Sendable {
        case equals
        case exists
        case missing
        case type
    }

    let shape: Shape
    /// Menu/button wording.
    let title: String
    /// The filter itself.
    let filter: BSONDocument
    /// Field the filter is about, for the toast and the handoff record.
    let path: String

    var id: String { shape.rawValue + "\u{1}" + path + "\u{1}" + filterText }

    /// `{ status: "pending" }` — mono text shown in the menu subtitle and copied to the clipboard.
    var filterText: String { SchemaQueryBuilder.text(filter) }

    var help: String {
        switch shape {
        case .equals: return "Open Documents filtered to \(filterText)"
        case .exists: return "Open Documents where \(path) is present"
        case .missing: return "Open Documents where \(path) is missing"
        case .type: return "Open Documents where \(path) has this BSON type"
        }
    }

    // MARK: Factories

    static func equals(path: String, value: SchemaSampleValue) -> SchemaQueryAction? {
        guard let primitive = value.primitive else { return nil }
        return SchemaQueryAction(
            shape: .equals,
            title: "Query \(path) = \(value.display)",
            filter: SchemaQueryBuilder.equals(path: path, value: primitive),
            path: path
        )
    }

    static func exists(path: String) -> SchemaQueryAction {
        SchemaQueryAction(
            shape: .exists,
            title: "Query \(path) exists",
            filter: SchemaQueryBuilder.exists(path: path),
            path: path
        )
    }

    static func missing(path: String) -> SchemaQueryAction {
        SchemaQueryAction(
            shape: .missing,
            title: "Query \(path) missing",
            filter: SchemaQueryBuilder.missing(path: path),
            path: path
        )
    }

    static func type(path: String, share: SchemaTypeShare) -> SchemaQueryAction {
        SchemaQueryAction(
            shape: .type,
            title: "Query \(path) of type \(SchemaTypeVocabulary.fullName(for: share.typeName))",
            filter: SchemaQueryBuilder.type(path: path, alias: share.mongoTypeAlias),
            path: path
        )
    }

    /// Everything a field row offers, in menu order.
    static func actions(for node: SchemaFieldNode) -> [SchemaQueryAction] {
        var actions: [SchemaQueryAction] = [.exists(path: node.queryPath)]
        if node.presenceFraction < 0.999 || node.kind == .arrayElement {
            actions.append(.missing(path: node.queryPath))
        }
        actions.append(contentsOf: node.types.map { .type(path: node.queryPath, share: $0) })
        return actions
    }
}

// MARK: - Handoff to the Documents tab

/// The seam SCHEMA-4 uses to seed a filter into the Documents tab (QRY-1).
///
/// The Documents module installs ``seedDocumentsFilter`` when it is part of the build; until then
/// every request is queued in ``pending`` and the schema tab tells the truth about what it did
/// (the filter goes to the clipboard and the Documents tab still opens). Nothing here is a
/// placeholder: the request is real, it is retained, and a Documents tab that opens afterwards
/// drains it through ``takePending(connectionID:database:collection:)``.
@MainActor
enum SchemaQueryHandoff {

    /// One seeded filter.
    struct Request: Identifiable, Hashable, Sendable {
        let id: UUID
        let connectionID: UUID
        let database: String
        let collection: String
        let filter: BSONDocument
        /// mongosh literal text for the query bar.
        let filterText: String
        /// Field the filter came from.
        let path: String
        let createdAt: Date

        var namespace: String { database + "." + collection }

        init(
            id: UUID = UUID(),
            connectionID: UUID,
            database: String,
            collection: String,
            filter: BSONDocument,
            path: String,
            createdAt: Date = Date()
        ) {
            self.id = id
            self.connectionID = connectionID
            self.database = database
            self.collection = collection
            self.filter = filter
            self.filterText = SchemaQueryBuilder.text(filter)
            self.path = path
            self.createdAt = createdAt
        }
    }

    /// Installed by the Documents module: seed the query bar with this filter and run it.
    static var seedDocumentsFilter: ((Request) -> Void)?

    /// Requests nobody has consumed yet, newest last. Bounded so a long session cannot grow it.
    private(set) static var pending: [Request] = []

    /// The most recent request, whether or not a handler took it — the self-tests assert on this.
    private(set) static var lastRequest: Request?

    /// `true` when a Documents module is installed and will actually run the filter.
    static var isLive: Bool { seedDocumentsFilter != nil }

    /// Sends a filter. Returns `true` when a live Documents module took it.
    @discardableResult
    static func send(_ request: Request) -> Bool {
        lastRequest = request
        if let seedDocumentsFilter {
            seedDocumentsFilter(request)
            return true
        }
        pending.append(request)
        if pending.count > 32 { pending.removeFirst(pending.count - 32) }
        return false
    }

    /// Drains the newest queued request for a namespace — called by a Documents tab as it opens.
    static func takePending(connectionID: UUID, database: String, collection: String) -> Request? {
        guard let index = pending.lastIndex(where: {
            $0.connectionID == connectionID && $0.database == database && $0.collection == collection
        }) else { return nil }
        return pending.remove(at: index)
    }

    /// Test/self-test isolation.
    static func reset() {
        seedDocumentsFilter = nil
        pending = []
        lastRequest = nil
    }
}
