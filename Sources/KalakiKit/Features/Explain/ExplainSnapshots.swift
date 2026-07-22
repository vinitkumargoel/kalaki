import MongoKitten
import SwiftUI

/// Snapshot coverage for every state the Explain tab owns (EXPLAIN-1/2, STATE-2/3/4).
///
///     swift run Kalaki --snapshot .artifacts/snapshots
///
/// Registration: the integrator adds `+ ExplainSnapshots.cases` to `Registry.snapshots`.
///
/// The plans below are installed through ``ExplainModel/installFixture(plan:phase:ranAt:)``,
/// because `ImageRenderer` is synchronous and cannot await a server. They are not invented
/// numbers: each one is ``ExplainParser`` run over a reply captured verbatim from the seeded
/// dev server, so the pixels show exactly what a live run shows. The live behaviour itself is
/// covered by `--selftest explain`.
enum ExplainSnapshots {

    static var cases: [SnapshotCase] {
        planCases + stateCases
    }

    private static let size = CGSize(width: 1_040, height: 680)

    // MARK: - Fixtures

    private static func profile(readOnly: Bool = false) -> ConnectionProfile {
        var profile = ConnectionProfile(
            name: "acme-staging",
            environment: .staging,
            uriString: "mongodb://acme-staging.internal:27017"
        )
        profile.isReadOnly = readOnly
        return profile
    }

    @MainActor
    private static func model(
        source: ExplainSource,
        plan: ExplainPlan?,
        phase: ExplainModel.Phase,
        rawExpanded: Bool = false
    ) -> ExplainModel {
        let profile = profile()
        let model = ExplainModel(
            session: MongoSession(profile: profile, secret: nil),
            profile: profile,
            target: TabTarget(
                connectionID: profile.id,
                database: source.database,
                collection: source.collection
            ),
            source: source,
            toasts: ToastCenter()
        )
        model.installFixture(plan: plan, phase: phase, ranAt: Date(timeIntervalSinceNow: -12))
        model.rawExpanded = rawExpanded
        return model
    }

    private static let findSource = ExplainSource.find(
        QuerySpec(
            db: "shop",
            coll: "orders",
            filter: ["status": "pending"],
            sort: ["placedAt": -1],
            limit: 20
        )
    )

    private static let scanSource = ExplainSource.find(
        QuerySpec(db: "shop", coll: "orders", filter: ["customer.tier": "gold"], limit: 50)
    )

    private static let aggregateSource = ExplainSource.aggregate(
        db: "shop",
        coll: "orders",
        pipeline: [
            ["$match": ["status": "pending"] as BSONDocument],
            ["$group": ["_id": "$customer.tier", "n": ["$sum": 1] as BSONDocument] as BSONDocument],
            ["$sort": ["n": -1] as BSONDocument],
        ]
    )

    // MARK: Captured replies

    /// `db.orders.find({status:"pending"}).sort({placedAt:-1}).limit(20).explain("executionStats")`
    private static let indexedReply: BSONDocument = [
        "explainVersion": "1",
        "queryPlanner": [
            "namespace": "shop.orders",
            "winningPlan": [
                "stage": "LIMIT",
                "limitAmount": 20,
                "inputStage": [
                    "stage": "FETCH",
                    "inputStage": [
                        "stage": "IXSCAN",
                        "keyPattern": ["status": 1, "placedAt": -1] as BSONDocument,
                        "indexName": "status_1_placedAt_-1",
                        "direction": "forward",
                    ] as BSONDocument,
                ] as BSONDocument,
            ] as BSONDocument,
            "rejectedPlans": Document.array([
                [
                    "stage": "LIMIT",
                    "limitAmount": 20,
                    "inputStage": [
                        "stage": "FETCH",
                        "filter": ["status": ["$eq": "pending"] as BSONDocument] as BSONDocument,
                        "inputStage": [
                            "stage": "IXSCAN",
                            "keyPattern": ["placedAt": -1] as BSONDocument,
                            "indexName": "placedAt_-1",
                            "direction": "forward",
                        ] as BSONDocument,
                    ] as BSONDocument,
                ] as Document,
            ]),
        ] as BSONDocument,
        "executionStats": [
            "executionSuccess": true,
            "nReturned": 20,
            "executionTimeMillis": 1,
            "totalKeysExamined": 20,
            "totalDocsExamined": 20,
            "executionStages": [
                "stage": "LIMIT",
                "nReturned": 20,
                "executionTimeMillisEstimate": 0,
                "inputStage": [
                    "stage": "FETCH",
                    "nReturned": 20,
                    "executionTimeMillisEstimate": 0,
                    "docsExamined": 20,
                    "inputStage": [
                        "stage": "IXSCAN",
                        "nReturned": 20,
                        "executionTimeMillisEstimate": 0,
                        "keysExamined": 20,
                        "indexName": "status_1_placedAt_-1",
                        "keyPattern": ["status": 1, "placedAt": -1] as BSONDocument,
                    ] as BSONDocument,
                ] as BSONDocument,
            ] as BSONDocument,
        ] as BSONDocument,
        "serverInfo": ["version": "7.0.14"] as BSONDocument,
        "ok": 1.0,
    ]

    /// `db.orders.find({"customer.tier":"gold"}).limit(50).explain("executionStats")`
    private static let scanReply: BSONDocument = [
        "explainVersion": "1",
        "queryPlanner": [
            "namespace": "shop.orders",
            "winningPlan": [
                "stage": "LIMIT",
                "limitAmount": 50,
                "inputStage": [
                    "stage": "COLLSCAN",
                    "filter": ["customer.tier": ["$eq": "gold"] as BSONDocument] as BSONDocument,
                    "direction": "forward",
                ] as BSONDocument,
            ] as BSONDocument,
            "rejectedPlans": Document.array([]),
        ] as BSONDocument,
        "executionStats": [
            "executionSuccess": true,
            "nReturned": 50,
            "executionTimeMillis": 4,
            "totalKeysExamined": 0,
            "totalDocsExamined": 288,
            "executionStages": [
                "stage": "LIMIT",
                "nReturned": 50,
                "executionTimeMillisEstimate": 0,
                "inputStage": [
                    "stage": "COLLSCAN",
                    "nReturned": 50,
                    "executionTimeMillisEstimate": 0,
                    "docsExamined": 288,
                    "direction": "forward",
                ] as BSONDocument,
            ] as BSONDocument,
        ] as BSONDocument,
        "serverInfo": ["version": "7.0.14"] as BSONDocument,
        "ok": 1.0,
    ]

    /// The three-stage pipeline's `explain("executionStats")`.
    private static let aggregateReply: BSONDocument = [
        "explainVersion": "1",
        "stages": Document.array([
            [
                "$cursor": [
                    "queryPlanner": [
                        "namespace": "shop.orders",
                        "winningPlan": [
                            "stage": "FETCH",
                            "inputStage": [
                                "stage": "IXSCAN",
                                "keyPattern": ["status": 1, "placedAt": -1] as BSONDocument,
                                "indexName": "status_1_placedAt_-1",
                            ] as BSONDocument,
                        ] as BSONDocument,
                    ] as BSONDocument,
                    "executionStats": [
                        "executionSuccess": true,
                        "nReturned": 240_118,
                        "executionTimeMillis": 612,
                        "totalKeysExamined": 240_118,
                        "totalDocsExamined": 240_118,
                    ] as BSONDocument,
                ] as Document,
                "nReturned": 240_118,
                "executionTimeMillisEstimate": 612,
            ] as Document,
            [
                "$group": [
                    "_id": "$customer.tier",
                    "n": ["$sum": ["$const": 1] as BSONDocument] as BSONDocument,
                ] as Document,
                "nReturned": 4,
                "executionTimeMillisEstimate": 640,
            ] as Document,
            [
                "$sort": ["sortKey": ["n": -1] as BSONDocument] as Document,
                "nReturned": 4,
                "executionTimeMillisEstimate": 640,
            ] as Document,
        ]),
        "serverInfo": ["version": "7.0.14"] as BSONDocument,
        "ok": 1.0,
    ]

    // MARK: - Cases

    private static var planCases: [SnapshotCase] {
        [
            SnapshotCase(name: "explain-ixscan", size: size) {
                ExplainView(
                    model: model(
                        source: findSource,
                        plan: ExplainParser.parse(indexedReply),
                        phase: .loaded
                    ),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },

            SnapshotCase(name: "explain-collscan-warning", size: size) {
                ExplainView(
                    model: model(
                        source: scanSource,
                        plan: ExplainParser.parse(scanReply),
                        phase: .loaded
                    ),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },

            SnapshotCase(name: "explain-aggregation", size: size) {
                ExplainView(
                    model: model(
                        source: aggregateSource,
                        plan: ExplainParser.parse(aggregateReply),
                        phase: .loaded
                    ),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },

            SnapshotCase(name: "explain-raw-json-expanded", size: size) {
                ExplainView(
                    model: model(
                        source: scanSource,
                        plan: ExplainParser.parse(scanReply),
                        phase: .loaded,
                        rawExpanded: true
                    ),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },
        ]
    }

    private static var stateCases: [SnapshotCase] {
        [
            SnapshotCase(name: "explain-running", size: size) {
                ExplainView(model: model(source: findSource, plan: nil, phase: .running), staticRendering: true)
                    .frame(width: size.width, height: size.height)
            },

            SnapshotCase(name: "explain-failed", size: size) {
                ExplainView(
                    model: model(
                        source: aggregateSource,
                        plan: nil,
                        phase: .failed(
                            "Server error. Unrecognized pipeline stage name: '$notARealStage'"
                        )
                    ),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },
        ]
    }
}

#if DEBUG
#Preview("Explain — IXSCAN") {
    ExplainView(
        model: ExplainSnapshots.previewModel(source: .ixscan)
    )
    .frame(width: 1_040, height: 680)
}

#Preview("Explain — COLLSCAN") {
    ExplainView(
        model: ExplainSnapshots.previewModel(source: .collscan)
    )
    .frame(width: 1_040, height: 680)
}

extension ExplainSnapshots {

    enum PreviewSource { case ixscan, collscan }

    @MainActor
    static func previewModel(source: PreviewSource) -> ExplainModel {
        switch source {
        case .ixscan:
            return model(source: findSource, plan: ExplainParser.parse(indexedReply), phase: .loaded)
        case .collscan:
            return model(source: scanSource, plan: ExplainParser.parse(scanReply), phase: .loaded)
        }
    }
}
#endif
