import Foundation
import MongoKitten

/// Fixture pipelines and result pages for `#Preview` blocks and the snapshot harness **only**.
///
/// `ImageRenderer` is synchronous and cannot await a server, so a picture of the "loaded" state
/// has to be handed its documents. They arrive through
/// ``AggregationModel/installPreviewState(stages:page:phase:previews:expanded:)``, a seam the
/// running app never calls — in the app every stage preview, every result row and every number
/// in the header comes from `MongoSession`. The live behaviour these images stand for is proven
/// by `swift run Kalaki --selftest aggregation`.
///
/// The shapes below mirror `shop.orders` and the seeded `shop.daily_revenue` view exactly, so a
/// snapshot and a real screen look the same.
@MainActor
enum AggregationPreviewFixtures {

    static let connectionID = UUID(uuidString: "20000000-0000-0000-0000-0000000000AA") ?? UUID()
    static let tabID = UUID(uuidString: "20000000-0000-0000-0000-0000000000BB") ?? UUID()

    // MARK: - Environment

    static func profile(
        readOnly: Bool = false,
        environment: ConnectionEnvironment = .staging
    ) -> ConnectionProfile {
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

    static func target(collection: String = "orders") -> TabTarget {
        TabTarget(connectionID: connectionID, database: "shop", collection: collection)
    }

    /// A store rooted in a throwaway directory, so the Load menu renders the same list on every
    /// machine rather than whatever the developer happens to have saved.
    static func store(seeded: Bool = true) -> PipelineStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-aggregation-fixture-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let store = PipelineStore(directory: directory, fileName: PipelineStore.fileName)
        guard seeded else { return store }
        let namespace = CollectionNamespace(database: "shop", collection: "orders")
        store.upsert(
            SavedPipeline(
                name: "Pending by customer",
                namespace: namespace,
                stages: designStages.map { SavedPipelineStage(text: $0.text, isEnabled: $0.isEnabled) }
            )
        )
        store.upsert(
            SavedPipeline(
                name: "Revenue by day",
                namespace: namespace,
                stages: viewStages.map { SavedPipelineStage(text: $0.text, isEnabled: $0.isEnabled) }
            )
        )
        return store
    }

    /// A model that never talks to a server: it is not `start()`ed, and every state a snapshot
    /// needs is installed directly.
    static func model(
        collection: String = "orders",
        readOnly: Bool = false,
        environment: ConnectionEnvironment = .staging,
        store: PipelineStore? = nil,
        confirms: ConfirmCenter? = nil
    ) -> AggregationModel {
        let profile = profile(readOnly: readOnly, environment: environment)
        return AggregationModel(
            tabID: tabID,
            target: target(collection: collection),
            database: "shop",
            collection: collection,
            session: MongoSession(target: profile.mongoTarget),
            profile: profile,
            settings: SettingsStore.shared,
            store: store ?? self.store(seeded: false),
            toasts: ToastCenter(),
            confirms: confirms ?? ConfirmCenter()
        )
    }

    // MARK: - Pipelines

    /// The pipeline the design implies: `$match` → `$group` → `$sort`.
    static var designStages: [AggregationStage] {
        [
            AggregationStage(text: "{ $match: { status: \"pending\" } }"),
            AggregationStage(
                text: """
                {
                  $group: {
                    _id: "$customer.email",
                    total: { $sum: "$total" },
                    orders: { $sum: 1 }
                  }
                }
                """
            ),
            AggregationStage(text: "{ $sort: { total: -1 } }"),
        ]
    }

    /// The seeded `shop.daily_revenue` view's own stages.
    static var viewStages: [AggregationStage] {
        [
            AggregationStage(text: "{ $match: { paid: true } }"),
            AggregationStage(
                text: """
                {
                  $group: {
                    _id: { $dateToString: { format: "%Y-%m-%d", date: "$placedAt" } },
                    revenue: { $sum: { $toDecimal: "$total" } },
                    orders: { $sum: 1 }
                  }
                }
                """
            ),
            AggregationStage(text: "{ $sort: { _id: -1 } }"),
        ]
    }

    /// A pipeline that writes, for the AGG-5 warning states.
    static var writeStages: [AggregationStage] {
        [
            AggregationStage(text: "{ $match: { status: \"pending\" } }"),
            AggregationStage(text: "{ $group: { _id: \"$customer.tier\", orders: { $sum: 1 } } }"),
            AggregationStage(text: "{ $out: \"pending_by_tier\" }"),
        ]
    }

    /// The design pipeline with a deliberate syntax error in the `$group` body.
    static var brokenStages: [AggregationStage] {
        var stages = designStages
        stages[1] = AggregationStage(
            text: "{ $group: { _id: \"$customer.email\", total: { $sum: } } }"
        )
        return stages
    }

    // MARK: - Result pages

    /// Grouped output of the design pipeline, shaped exactly as the server returns it.
    static func groupedDocuments() -> [BSONDocument] {
        let rows: [(String, String, Int32)] = [
            ("ava.silva6190@example.com", "5947.79", 4),
            ("noah.fischer2044@example.com", "5612.40", 5),
            ("mia.oconnell8871@example.com", "5488.05", 3),
            ("liam.novak3310@example.com", "5301.62", 6),
            ("emma.deluca7725@example.com", "5144.18", 4),
            ("oliver.bergstrom901@example.com", "4988.73", 5),
            ("sofia.marchetti4417@example.com", "4870.55", 3),
            ("lucas.andersen6602@example.com", "4712.09", 4),
        ]
        return rows.map { row in
            var document = BSONDocument()
            document["_id"] = row.0
            document["total"] = (try? BSONBridge.makeDecimal128(row.1)) ?? row.1
            document["orders"] = row.2
            return document
        }
    }

    /// A sample of raw `shop.orders` documents, for the `$match` stage preview.
    static func orderDocuments() -> [BSONDocument] {
        let rows: [(String, String, String, String)] = [
            ("ORD-4820117", "pending", "1284.50", "ava.silva6190@example.com"),
            ("ORD-4820118", "pending", "89.99", "noah.fischer2044@example.com"),
            ("ORD-4820121", "pending", "2410.00", "mia.oconnell8871@example.com"),
            ("ORD-4820129", "pending", "377.25", "liam.novak3310@example.com"),
            ("ORD-4820133", "pending", "612.80", "emma.deluca7725@example.com"),
        ]
        return rows.enumerated().map { index, row in
            var customer = BSONDocument()
            customer["email"] = row.3
            customer["tier"] = index % 3 == 0 ? "gold" : "silver"

            var document = BSONDocument()
            document["_id"] = ObjectId()
            document["orderNumber"] = row.0
            document["status"] = row.1
            document["total"] = (try? BSONBridge.makeDecimal128(row.2)) ?? row.2
            document["customer"] = customer
            document["paid"] = index % 2 == 0
            return document
        }
    }

    /// A one-document page shaped like `explain("executionStats")` on an aggregation.
    static func explainPage() -> QueryPage {
        var queryPlanner = BSONDocument()
        queryPlanner["namespace"] = "shop.orders"
        queryPlanner["indexFilterSet"] = false

        var cursorStage = BSONDocument()
        cursorStage["queryPlanner"] = queryPlanner

        var first = BSONDocument()
        first["$cursor"] = cursorStage

        var group = BSONDocument()
        group["$group"] = ["_id": "$customer.email"] as BSONDocument

        var plan = BSONDocument()
        plan["stages"] = Document.array([first, group])
        plan["serverInfo"] = ["version": "7.0.14"] as BSONDocument
        plan["ok"] = 1.0
        return QueryPage(docs: [plan], executionMS: 0, page: PageSpec(skip: 0, limit: 1))
    }

    static func page(
        _ documents: [BSONDocument],
        skip: Int = 0,
        limit: Int = 50,
        executionMS: Double = 214
    ) -> QueryPage {
        QueryPage(docs: documents, executionMS: executionMS, page: PageSpec(skip: skip, limit: limit))
    }

    // MARK: - Assembled states

    /// Design pipeline, loaded results, the `$match` and `$group` previews open.
    static func loadedModel() -> AggregationModel {
        let model = model()
        let stages = designStages
        model.installPreviewState(
            stages: stages,
            page: page(groupedDocuments()),
            phase: .loaded,
            previews: [
                stages[0].id: AggregationStagePreview(
                    isLoading: false,
                    documents: orderDocuments(),
                    elapsedMS: 31,
                    error: nil,
                    hasResult: true
                ),
                stages[1].id: AggregationStagePreview(
                    isLoading: false,
                    documents: Array(groupedDocuments().prefix(4)),
                    elapsedMS: 198,
                    error: nil,
                    hasResult: true
                ),
            ],
            expanded: [stages[0].id, stages[1].id]
        )
        return model
    }
}
