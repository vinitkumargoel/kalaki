import Foundation
import MongoKitten

/// Fixture documents for `#Preview` blocks and the snapshot harness **only**.
///
/// `ImageRenderer` is synchronous, so a snapshot cannot await a server; the same is true of a
/// SwiftUI preview. These values are installed through
/// ``DocumentsModel/installPreviewState(page:count:phase:stats:)``, which the running app never
/// calls — every number the app shows comes from `MongoSession`. The live behaviour these images
/// stand in for is covered by `swift run Kalaki --selftest documents`.
@MainActor
enum DocumentsPreviewFixtures {

    static let connectionID = UUID(uuidString: "14000000-0000-0000-0000-0000000000AA") ?? UUID()
    static let tabID = UUID(uuidString: "14000000-0000-0000-0000-0000000000BB") ?? UUID()

    static func profile(readOnly: Bool = false, environment: ConnectionEnvironment = .staging) -> ConnectionProfile {
        var profile = ConnectionProfile(
            id: connectionID,
            name: "acme-staging",
            environment: environment,
            uriString: "mongodb://acme-staging.internal:27017"
        )
        profile.isReadOnly = readOnly
        profile.advanced.defaultDatabase = "shop"
        return profile
    }

    static func target() -> TabTarget {
        TabTarget(connectionID: connectionID, database: "shop", collection: "orders")
    }

    /// A model with no session traffic: it is never started, so nothing is ever sent.
    static func model(
        filter: String = "{ status: \"pending\", total: { $gt: 100 } }",
        readOnly: Bool = false,
        history: HistoryStore? = nil
    ) -> DocumentsModel {
        let profile = profile(readOnly: readOnly)
        let model = DocumentsModel(
            tabID: tabID,
            target: target(),
            database: "shop",
            collection: "orders",
            session: MongoSession(target: profile.mongoTarget),
            profile: profile,
            settings: SettingsStore.shared,
            history: history ?? HistoryStore.shared,
            toasts: ToastCenter.shared
        )
        model.draft.filterText = filter
        return model
    }

    /// A throwaway history store in a scratch directory, so the history popover renders the same
    /// picture on every machine instead of whatever the developer happens to have run.
    static func historyStore(seeded: Bool = true) -> HistoryStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-documents-fixture-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = HistoryStore(directory: directory, fileName: "history.json", retentionLimit: { 200 })
        guard seeded else { return store }

        let namespace = CollectionNamespace(database: "shop", collection: "orders")
        let seeds: [(String, QueryOptionsSnapshot, Double, Int, TimeInterval)] = [
            ("{ status: \"pending\", total: { $gt: 100 } }", QueryOptionsSnapshot(sortText: "{ placedAt: -1 }"), 24, 50, -90),
            ("{ customer.name: /ann/i }", QueryOptionsSnapshot(limit: 25), 412, 25, -1_800),
            ("{ placedAt: { $gte: ISODate(\"2024-05-01\") } }", QueryOptionsSnapshot(), 61, 50, -7_200),
            ("{ }", QueryOptionsSnapshot(), 8, 50, -86_400),
        ]
        for seed in seeds {
            store.record(
                QueryHistoryEntry(
                    namespace: namespace,
                    filterText: seed.0,
                    options: seed.1,
                    executedAt: Date(timeIntervalSinceNow: seed.4),
                    durationMS: seed.2,
                    resultCount: seed.3,
                    profileID: connectionID
                )
            )
        }
        store.upsertSavedQuery(
            SavedQuery(
                name: "Unfulfilled high-value",
                namespace: namespace,
                filterText: "{ status: \"pending\", total: { $gt: 500 } }",
                options: QueryOptionsSnapshot(sortText: "{ total: -1 }", limit: 100)
            )
        )
        return store
    }

    /// Loaded state: a page of orders, an estimated count and collection stats.
    static func loadedModel() -> DocumentsModel {
        let model = model()
        model.installPreviewState(
            page: page(),
            count: CountResult(value: 1_248_003, isEstimate: true, strategy: .capped, elapsedMS: 61),
            phase: .loaded,
            stats: stats()
        )
        return model
    }

    static func stats() -> CollectionStats {
        CollectionStats(
            documentCount: 1_248_003,
            averageObjectSize: 682,
            dataSize: 851_443_712,
            storageSize: 903_872_512,
            indexCount: 6,
            totalIndexSize: 141_557_760
        )
    }

    static func page(skip: Int = 0, limit: Int = 50) -> QueryPage {
        QueryPage(docs: documents(), executionMS: 24, page: PageSpec(skip: skip, limit: limit))
    }

    static func documents() -> [BSONDocument] {
        let statuses = ["pending", "paid", "shipped", "refunded"]
        let base = Date(timeIntervalSince1970: 1_716_000_000)
        return (0 ..< 8).map { index in
            var document: BSONDocument = [:]
            document["_id"] = ObjectId()
            document["status"] = statuses[index % statuses.count]
            document["total"] = Double(120 + index * 37) + 0.5
            document["items"] = BSONDocument.array([1, 2, 3].prefix(1 + index % 3).map { $0 as Primitive })
            document["customer"] = ["id": index, "name": "Customer \(index)"] as BSONDocument
            document["placedAt"] = base.addingTimeInterval(Double(index) * 3_600)
            document["paid"] = index % 2 == 0
            document["coupon"] = index % 3 == 0 ? Null() : "SPRING\(index)" as Primitive
            return document
        }
    }
}
