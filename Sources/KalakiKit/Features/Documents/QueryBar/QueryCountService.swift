import Foundation
import MongoKitten

/// Counting and collection statistics for the results header and the status bar.
///
/// `MongoSession.countDocuments` already implements SET-3's *exact, then estimate* strategy
/// (exact `$match`+`$count` inside the budget, falling back to a metadata or capped count). The
/// second SET-3 choice — *always estimate* — never pays for the exact pass, so it is composed
/// here out of the session's public aggregation API rather than duplicated in the service layer.
enum QueryCountService {

    /// Counts documents matching `spec.filter` under the user's SET-3 strategy.
    ///
    /// - Parameters:
    ///   - budgetMS: how long the exact count may take before degrading to an estimate.
    static func count(
        session: MongoSession,
        spec: QuerySpec,
        strategy: CountStrategySetting,
        budgetMS: Int
    ) async throws -> CountResult {
        switch strategy {
        case .exactThenEstimate:
            return try await session.countDocuments(
                db: spec.db,
                coll: spec.coll,
                filter: spec.filter,
                timeoutMS: max(1, budgetMS)
            )
        case .alwaysEstimate:
            return try await estimate(session: session, spec: spec, budgetMS: budgetMS)
        }
    }

    /// The cheap paths only: collection metadata when there is no filter, a capped `$count`
    /// otherwise. Never scans more than ``MongoSession/cappedCountLimit`` documents.
    static func estimate(
        session: MongoSession,
        spec: QuerySpec,
        budgetMS: Int
    ) async throws -> CountResult {
        let clock = ContinuousClock()
        let start = clock.now
        func elapsed() -> Double {
            let duration = clock.now - start
            return Double(duration.components.seconds) * 1_000
                + Double(duration.components.attoseconds) / 1e15
        }

        let filter = spec.filter ?? [:]
        if filter.isEmpty {
            let stats = try await collectionStats(session: session, db: spec.db, coll: spec.coll)
            return CountResult(
                value: stats.documentCount,
                isEstimate: true,
                strategy: .metadata,
                elapsedMS: elapsed()
            )
        }

        let cap = MongoSession.cappedCountLimit
        let page = try await session.aggregate(
            db: spec.db,
            coll: spec.coll,
            pipeline: [
                ["$match": filter],
                ["$limit": cap],
                ["$count": "n"],
            ],
            page: PageSpec(skip: 0, limit: 1),
            maxTimeMS: max(1, budgetMS)
        )
        let value = page.docs.first?.int64(atPath: "n") ?? 0
        return CountResult(
            value: value,
            isEstimate: true,
            strategy: .capped,
            elapsedMS: elapsed()
        )
    }

    /// `$collStats` for one collection — the numbers behind
    /// `orders · 1.2M docs · 6 indexes · 812 MB` (SHELL-3).
    static func collectionStats(
        session: MongoSession,
        db: String,
        coll: String
    ) async throws -> CollectionStats {
        let page = try await session.aggregate(
            db: db,
            coll: coll,
            pipeline: [["$collStats": ["storageStats": [:] as BSONDocument, "count": [:] as BSONDocument]]],
            page: PageSpec(skip: 0, limit: 1)
        )
        guard let first = page.docs.first else {
            throw KalakiError.server(code: nil, message: "The server returned no statistics for this collection.")
        }
        return CollectionStats(
            documentCount: first.int64(atPath: "storageStats.count") ?? first.int64(atPath: "count") ?? 0,
            averageObjectSize: first.int64(atPath: "storageStats.avgObjSize") ?? 0,
            dataSize: first.int64(atPath: "storageStats.size") ?? 0,
            storageSize: first.int64(atPath: "storageStats.storageSize") ?? 0,
            indexCount: Int(first.int64(atPath: "storageStats.nindexes") ?? 0),
            totalIndexSize: first.int64(atPath: "storageStats.totalIndexSize") ?? 0
        )
    }

    /// `orders · 1.2M docs · 6 indexes · 812 MB` (SHELL-3 collection context).
    static func statusText(collection: String, stats: CollectionStats) -> String {
        "\(collection) · \(ShortCount.text(stats.documentCount)) docs · "
            + "\(stats.indexCount) \(stats.indexCount == 1 ? "index" : "indexes") · "
            + ByteCount.text(stats.dataSize)
    }
}
