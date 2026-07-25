import Foundation
import MongoKitten
import XCTest

@testable import KalkiKit

// MARK: - Shape

/// The grouping key is the whole feature: get it wrong in either direction and the tab is either
/// a log dump (nothing folds) or a lie (different queries fold together). These documents are
/// `system.profile` entries captured verbatim from the dev standalone.
final class ProfilerShapeTests: XCTestCase {

    private func findEntry(
        tier: Primitive = "gold",
        lowerBound: Int = 10,
        namespace: String = "shop.orders",
        sort: BSONDocument? = ["placedAt": -1]
    ) throws -> ProfilerEntry {
        var command: BSONDocument = [
            "find": "orders",
            "filter": ["tier": tier, "n": ["$gt": lowerBound] as BSONDocument] as BSONDocument,
            "limit": 5,
            "lsid": ["id": "1a2b" as Primitive] as BSONDocument,
            "$db": "shop",
        ]
        if let sort { command["sort"] = sort }
        let document: BSONDocument = [
            "op": "query",
            "ns": namespace,
            "command": command,
            "keysExamined": 0,
            "docsExamined": 3_000,
            "nreturned": 5,
            "planSummary": "COLLSCAN",
            "millis": 612,
            "ts": Date(timeIntervalSince1970: 1_784_000_000),
        ]
        return try XCTUnwrap(ProfilerEntry(document: document))
    }

    func testValuesAreRemovedAndOperatorsKept() throws {
        let shape = ProfilerShape.of(try findEntry())
        XCTAssertEqual(shape.command, "find")
        XCTAssertEqual(shape.namespace, "shop.orders")
        XCTAssertEqual(shape.text, "find shop.orders { n: { $gt: ? }, tier: ? } sort { placedAt: -1 }")
    }

    func testDifferentValuesAreOneShape() throws {
        let gold = ProfilerShape.of(try findEntry(tier: "gold", lowerBound: 10))
        let silver = ProfilerShape.of(try findEntry(tier: "silver", lowerBound: 9_999))
        XCTAssertEqual(gold.text, silver.text)
    }

    /// Key order is not part of a query's identity to the planner, so it is not part of the shape.
    func testKeyOrderDoesNotSplitAShape() {
        let first = ProfilerShape.normalised(["b": 2, "a": 1])
        let second = ProfilerShape.normalised(["a": 9, "b": 8])
        XCTAssertEqual(ProfilerShape.render(first), ProfilerShape.render(second))
        XCTAssertEqual(ProfilerShape.render(first), "{ a: ?, b: ? }")
    }

    /// The sort's key order and directions *are* part of the shape — that is what an index has to
    /// match, and reordering it changes which index helps.
    func testSortDirectionSeparatesShapes() throws {
        let descending = ProfilerShape.of(try findEntry(sort: ["placedAt": -1]))
        let ascending = ProfilerShape.of(try findEntry(sort: ["placedAt": 1]))
        XCTAssertNotEqual(descending.text, ascending.text)
        XCTAssertTrue(ascending.text.hasSuffix("sort { placedAt: 1 }"))
    }

    func testDifferentNamespacesNeverFold() throws {
        let orders = ProfilerShape.of(try findEntry(namespace: "shop.orders"))
        let carts = ProfilerShape.of(try findEntry(namespace: "shop.carts"))
        XCTAssertNotEqual(orders.text, carts.text)
    }

    /// A three-element `$in` and a three-hundred-element `$in` are the same query.
    func testInArraysCollapse() {
        let small = ProfilerShape.normalised(["tier": ["$in": Document.array(["a", "b"])] as BSONDocument])
        let large = ProfilerShape.normalised([
            "tier": ["$in": Document.array(["a", "b", "c", "d", "e"])] as BSONDocument,
        ])
        XCTAssertEqual(ProfilerShape.render(small), ProfilerShape.render(large))
        XCTAssertEqual(ProfilerShape.render(small), "{ tier: { $in: [?] } }")
    }

    /// An update is recorded as `{ q, u }`, not `{ filter }`.
    func testUpdatePredicateComesFromQ() throws {
        let document: BSONDocument = [
            "op": "update",
            "ns": "shop.orders",
            "command": [
                "q": ["n": 7] as BSONDocument,
                "u": ["$set": ["tier": "silver"] as BSONDocument] as BSONDocument,
                "multi": false,
                "upsert": false,
            ] as BSONDocument,
            "keysExamined": 0,
            "docsExamined": 8,
            "nMatched": 1,
            "planSummary": "COLLSCAN",
            "millis": 0,
            "ts": Date(),
        ]
        let entry = try XCTUnwrap(ProfilerEntry(document: document))
        let shape = ProfilerShape.of(entry)
        XCTAssertEqual(shape.command, "update")
        XCTAssertEqual(shape.text, "update shop.orders { n: ? }")
    }

    /// `op: "command"` hides the real command name in the first key.
    func testAggregateNameAndStagesAreRecovered() throws {
        let document: BSONDocument = [
            "op": "command",
            "ns": "shop.orders",
            "command": [
                "aggregate": "orders",
                "pipeline": Document.array([
                    ["$match": ["customer.tier": "gold"] as BSONDocument] as Document,
                    ["$group": ["_id": "$status"] as BSONDocument] as Document,
                ]),
                "$db": "shop",
            ] as BSONDocument,
            "keysExamined": 0,
            "docsExamined": 60_000,
            "nreturned": 4,
            "planSummary": "COLLSCAN",
            "millis": 412,
            "ts": Date(),
        ]
        let entry = try XCTUnwrap(ProfilerEntry(document: document))
        let shape = ProfilerShape.of(entry)
        XCTAssertEqual(shape.command, "aggregate")
        XCTAssertEqual(shape.stages, ["$match", "$group"])
        XCTAssertEqual(shape.text, "aggregate shop.orders { customer.tier: ? } [$match, $group]")
    }

    /// A `$sort` after a `$group` sorts computed rows; no index on the collection can serve it, so
    /// it must not appear in the shape as if one could.
    func testSortAfterAReshapingStageIsNotClaimed() throws {
        let document: BSONDocument = [
            "op": "command",
            "ns": "shop.orders",
            "command": [
                "aggregate": "orders",
                "pipeline": Document.array([
                    ["$match": ["status": "paid"] as BSONDocument] as Document,
                    ["$group": ["_id": "$status"] as BSONDocument] as Document,
                    ["$sort": ["n": -1] as BSONDocument] as Document,
                ]),
            ] as BSONDocument,
            "millis": 10,
            "ts": Date(),
        ]
        let entry = try XCTUnwrap(ProfilerEntry(document: document))
        XCTAssertNil(ProfilerShape.of(entry).sort)
    }

    func testAnInsertHasNoPredicateAndIsNotIndexable() throws {
        let document: BSONDocument = [
            "op": "insert",
            "ns": "shop.orders",
            "command": ["insert": "orders", "ordered": true] as BSONDocument,
            "millis": 1,
            "ts": Date(),
        ]
        let entry = try XCTUnwrap(ProfilerEntry(document: document))
        let shape = ProfilerShape.of(entry)
        XCTAssertNil(shape.predicate)
        XCTAssertFalse(shape.isIndexableRead)
        XCTAssertEqual(shape.text, "insert shop.orders")
    }
}

// MARK: - Grouping

final class ProfilerGroupingTests: XCTestCase {

    private func entry(
        tier: String,
        millis: Int,
        docsExamined: Int64 = 3_000,
        returned: Int64 = 5,
        secondsAgo: Double = 0,
        namespace: String = "shop.orders"
    ) throws -> ProfilerEntry {
        let document: BSONDocument = [
            "op": "query",
            "ns": namespace,
            "command": [
                "find": "orders",
                "filter": ["tier": tier] as BSONDocument,
            ] as BSONDocument,
            "keysExamined": 0,
            "docsExamined": Int(docsExamined),
            "nreturned": Int(returned),
            "planSummary": "COLLSCAN",
            "millis": millis,
            "ts": Date(timeIntervalSince1970: 1_784_000_000 - secondsAgo),
        ]
        return try XCTUnwrap(ProfilerEntry(document: document))
    }

    func testAThousandInstancesReadAsOneRow() throws {
        let entries = try (0 ..< 1_000).map { try entry(tier: "tier-\($0)", millis: $0 % 50) }
        let groups = ProfilerGrouping.groups(from: entries)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].count, 1_000)
        XCTAssertEqual(groups[0].docsExamined, 3_000_000)
        XCTAssertEqual(groups[0].returned, 5_000)
        XCTAssertEqual(groups[0].maxMillis, 49)
        XCTAssertEqual(groups[0].id, groups[0].shape.text)
    }

    func testTheSlowestRunIsKeptWhole() throws {
        let entries = [
            try entry(tier: "a", millis: 12),
            try entry(tier: "b", millis: 940),
            try entry(tier: "c", millis: 30),
        ]
        let group = try XCTUnwrap(ProfilerGrouping.groups(from: entries).first)
        XCTAssertEqual(group.maxMillis, 940)
        XCTAssertEqual(group.slowest.millis, 940)
        XCTAssertEqual(
            (group.slowest.command["filter"] as? BSONDocument)?["tier"] as? String,
            "b",
            "the slowest run must keep its real values, for Explain"
        )
        XCTAssertEqual(group.averageMillis, 982.0 / 3, accuracy: 0.001)
    }

    func testDistinctNamespacesStayDistinct() throws {
        let entries = [
            try entry(tier: "a", millis: 1, namespace: "shop.orders"),
            try entry(tier: "a", millis: 1, namespace: "shop.carts"),
        ]
        XCTAssertEqual(ProfilerGrouping.groups(from: entries).count, 2)
    }

    func testUngroupedRowsHaveDistinctIdentities() throws {
        let entries = try (0 ..< 5).map { _ in try entry(tier: "gold", millis: 4) }
        let rows = ProfilerGrouping.rows(from: entries)
        XCTAssertEqual(rows.count, 5)
        XCTAssertEqual(Set(rows.map(\.id)).count, 5)
        XCTAssertEqual(ProfilerGrouping.groups(from: entries).count, 1)
    }

    func testPlanChangesAreBothRecorded() throws {
        var scan = try entry(tier: "a", millis: 900)
        var indexed = try entry(tier: "b", millis: 4)
        scan.planSummary = "COLLSCAN"
        indexed.planSummary = "IXSCAN { tier: 1 }"
        let group = try XCTUnwrap(ProfilerGrouping.groups(from: [scan, indexed]).first)
        XCTAssertEqual(group.planSummaries, ["COLLSCAN", "IXSCAN { tier: 1 }"])
        XCTAssertEqual(group.planSummaryText, "COLLSCAN / IXSCAN { tier: 1 }")
    }

    // MARK: Sorting

    func testSortOrdersAreTotalAndDistinct() throws {
        let slowRare = try entry(tier: "slow", millis: 900, docsExamined: 100, returned: 90)
        let fastWasteful = try entry(tier: "waste", millis: 5, docsExamined: 90_000, returned: 1)
        var frequent: [ProfilerEntry] = []
        for _ in 0 ..< 30 { frequent.append(try entry(tier: "hot", millis: 2, docsExamined: 2, returned: 1)) }

        // Three distinct shapes: different filters would fold, so vary the namespace instead.
        let groups = ProfilerGrouping.groups(from: [slowRare] )
            + ProfilerGrouping.groups(from: [fastWasteful]).map { renamed($0, to: "shop.b") }
            + ProfilerGrouping.groups(from: frequent).map { renamed($0, to: "shop.c") }

        XCTAssertEqual(ProfilerSort.duration.sorted(groups).first?.maxMillis, 900)
        XCTAssertEqual(ProfilerSort.waste.sorted(groups).first?.efficiency.docsExamined, 90_000)
        XCTAssertEqual(ProfilerSort.count.sorted(groups).first?.count, 30)
        XCTAssertEqual(
            ProfilerSort.duration.sorted(groups).map(\.id),
            ProfilerSort.duration.sorted(groups.reversed()).map(\.id),
            "the order must not depend on input order"
        )
    }

    private func renamed(_ group: ProfilerGroup, to namespace: String) -> ProfilerGroup {
        var shape = group.shape
        shape.namespace = namespace
        shape.text = namespace + " " + shape.text
        return ProfilerGroup(
            id: shape.text,
            shape: shape,
            count: group.count,
            totalMillis: group.totalMillis,
            maxMillis: group.maxMillis,
            lastSeen: group.lastSeen,
            docsExamined: group.docsExamined,
            keysExamined: group.keysExamined,
            returned: group.returned,
            planSummaries: group.planSummaries,
            slowest: group.slowest
        )
    }

    // MARK: Filtering

    func testFilterMatchesNamespaceShapeAndPlan() throws {
        let group = try XCTUnwrap(ProfilerGrouping.groups(from: [try entry(tier: "a", millis: 1)]).first)
        XCTAssertTrue(group.matches(""))
        XCTAssertTrue(group.matches("orders"))
        XCTAssertTrue(group.matches("COLLSCAN"))
        XCTAssertTrue(group.matches("tier"))
        XCTAssertFalse(group.matches("carts"))
    }
}

// MARK: - Efficiency and insight

/// The classification the insight column shows. `ScanEfficiency` owns the ratio thresholds; this
/// covers the reading of them, which is what decides whether a user is told to add an index.
final class ProfilerInsightTests: XCTestCase {

    private func efficiency(docs: Int64, keys: Int64, returned: Int64) -> ScanEfficiency {
        ScanEfficiency(docsExamined: docs, keysExamined: keys, returned: returned)
    }

    func testAWastefulCollectionScanIsAMissingIndex() {
        let insight = ProfilerAdvice.insight(
            planSummary: "COLLSCAN",
            efficiency: efficiency(docs: 3_000, keys: 0, returned: 5),
            millis: 612,
            slowMS: 100,
            hasIndexOnConstrainedField: false
        )
        XCTAssertEqual(insight, .missingIndex)
        XCTAssertTrue(insight.isFlagged)
    }

    /// The same numbers, but an index already starts on a field the filter constrains: the fix is
    /// not another index, it is finding out why the planner passed on this one.
    func testAScanWithAUsableIndexReadsAsUnused() {
        XCTAssertEqual(
            ProfilerAdvice.insight(
                planSummary: "COLLSCAN",
                efficiency: efficiency(docs: 3_000, keys: 0, returned: 5),
                millis: 612,
                slowMS: 100,
                hasIndexOnConstrainedField: true
            ),
            .unusedIndex
        )
    }

    /// An unread index catalogue must not soften the verdict: the server itself reported a scan.
    func testUnknownIndexCatalogueStillReadsAsMissingIndex() {
        XCTAssertEqual(
            ProfilerAdvice.insight(
                planSummary: "COLLSCAN",
                efficiency: efficiency(docs: 3_000, keys: 0, returned: 5),
                millis: 612,
                slowMS: 100,
                hasIndexOnConstrainedField: nil
            ),
            .missingIndex
        )
    }

    func testAnIndexThatExaminesFarTooMuchIsAPoorIndex() {
        XCTAssertEqual(
            ProfilerAdvice.insight(
                planSummary: "IXSCAN { status: 1 }",
                efficiency: efficiency(docs: 40_000, keys: 40_000, returned: 12),
                millis: 300,
                slowMS: 100,
                hasIndexOnConstrainedField: true
            ),
            .inefficientIndex
        )
    }

    /// A scan that returns most of what it reads is a full read, not a missing index — but above
    /// the floor it is still worth naming.
    func testAFullReadIsNotFlaggedAsAMissingIndex() {
        XCTAssertEqual(
            ProfilerAdvice.insight(
                planSummary: "COLLSCAN",
                efficiency: efficiency(docs: 50_000, keys: 0, returned: 50_000),
                millis: 40,
                slowMS: 100,
                hasIndexOnConstrainedField: false
            ),
            .collectionScan
        )
    }

    func testATinyScanIsNotWorthInterruptingAnyoneOver() {
        XCTAssertEqual(
            ProfilerAdvice.insight(
                planSummary: "COLLSCAN",
                efficiency: efficiency(docs: 40, keys: 0, returned: 40),
                millis: 0,
                slowMS: 100,
                hasIndexOnConstrainedField: false
            ),
            .healthy
        )
    }

    func testEfficientAndStillSlowReadsAsSlow() {
        XCTAssertEqual(
            ProfilerAdvice.insight(
                planSummary: "IXSCAN { placedAt: -1 }",
                efficiency: efficiency(docs: 50, keys: 50, returned: 50),
                millis: 4_200,
                slowMS: 100,
                hasIndexOnConstrainedField: true
            ),
            .slow
        )
    }

    func testNoCountersReadAsUnmeasured() {
        XCTAssertEqual(
            ProfilerAdvice.insight(
                planSummary: nil,
                efficiency: efficiency(docs: 0, keys: 0, returned: 0),
                millis: 2,
                slowMS: 100,
                hasIndexOnConstrainedField: nil
            ),
            .unmeasured
        )
    }

    /// Zero returned is the worst case, not an unknown one — that is the query being hunted.
    func testExaminedManyReturnedNoneIsSevere() {
        let scan = efficiency(docs: 240_000, keys: 0, returned: 0)
        XCTAssertEqual(scan.verdict, .severe)
        XCTAssertEqual(
            ProfilerAdvice.insight(
                planSummary: "COLLSCAN",
                efficiency: scan,
                millis: 900,
                slowMS: 100,
                hasIndexOnConstrainedField: false
            ),
            .missingIndex
        )
    }

    func testSeverityOrdersWorstFirst() {
        XCTAssertGreaterThan(ProfilerInsight.missingIndex.severity, ProfilerInsight.inefficientIndex.severity)
        XCTAssertGreaterThan(ProfilerInsight.inefficientIndex.severity, ProfilerInsight.unusedIndex.severity)
        XCTAssertGreaterThan(ProfilerInsight.collectionScan.severity, ProfilerInsight.slow.severity)
        XCTAssertFalse(ProfilerInsight.collectionScan.isFlagged)
        XCTAssertTrue(ProfilerInsight.unusedIndex.isFlagged)
    }

    // MARK: Index catalogue reading

    func testAnIndexOnTheFilteredFieldIsRecognised() {
        let indexes = [
            IndexKeyPath(path: "status", indexName: "status_1", position: 0, isUnique: false, isHidden: false),
        ]
        XCTAssertEqual(
            ProfilerAdvice.hasIndexOnConstrainedField(predicate: ["status": "?"], indexes: indexes),
            true
        )
        XCTAssertEqual(
            ProfilerAdvice.hasIndexOnConstrainedField(predicate: ["tier": "?"], indexes: indexes),
            false
        )
    }

    /// A non-leading key cannot start an index scan, and a hidden index is invisible to the
    /// planner — neither counts as "there is already an index for this".
    func testTrailingAndHiddenKeysDoNotCount() {
        let trailing = [
            IndexKeyPath(path: "status", indexName: "s_1_p_-1", position: 0, isUnique: false, isHidden: false),
            IndexKeyPath(path: "placedAt", indexName: "s_1_p_-1", position: 1, isUnique: false, isHidden: false),
        ]
        XCTAssertEqual(
            ProfilerAdvice.hasIndexOnConstrainedField(predicate: ["placedAt": "?"], indexes: trailing),
            false
        )
        let hidden = [
            IndexKeyPath(path: "tier", indexName: "tier_1", position: 0, isUnique: false, isHidden: true),
        ]
        XCTAssertEqual(
            ProfilerAdvice.hasIndexOnConstrainedField(predicate: ["tier": "?"], indexes: hidden),
            false
        )
    }

    func testAnEmptyCatalogueIsUnknownRatherThanFalse() {
        XCTAssertNil(ProfilerAdvice.hasIndexOnConstrainedField(predicate: ["tier": "?"], indexes: []))
    }
}

// MARK: - Index suggestion

/// The advice is the reason to build this tab, and a wrong index costs writes and disk forever —
/// so these cover the refusals as carefully as the suggestions.
final class ProfilerIndexAdvisorTests: XCTestCase {

    private func shape(
        filter: BSONDocument,
        sort: BSONDocument? = nil,
        command: String = "find",
        namespace: String = "shop.orders"
    ) -> ProfilerShape {
        let predicate = ProfilerShape.normalised(filter)
        return ProfilerShape(
            command: command,
            namespace: namespace,
            predicate: predicate,
            sort: sort,
            stages: [],
            text: ProfilerShape.signature(
                command: command,
                namespace: namespace,
                predicate: predicate,
                sort: sort,
                stages: []
            )
        )
    }

    func testEqualityThenSortThenRange() throws {
        let suggestion = try XCTUnwrap(
            ProfilerIndexAdvisor.suggestion(
                for: shape(
                    filter: ["tier": "gold", "n": ["$gt": 10] as BSONDocument],
                    sort: ["placedAt": -1]
                )
            )
        )
        XCTAssertEqual(suggestion.keys.map(\.field), ["tier", "placedAt", "n"])
        XCTAssertEqual(suggestion.keyText, "{ tier: 1, placedAt: -1, n: 1 }")
        XCTAssertEqual(suggestion.mongoshText, "db.orders.createIndex({ tier: 1, placedAt: -1, n: 1 })")
        XCTAssertEqual(suggestion.keyDocument["tier"] as? Int, 1)
        XCTAssertTrue(suggestion.rationale.lowercased().hasPrefix("equality on tier"))
        XCTAssertTrue(suggestion.rationale.contains("then the sort on placedAt"))
        XCTAssertTrue(suggestion.rationale.contains("then the range on n"))
    }

    func testEqualityOnly() throws {
        let suggestion = try XCTUnwrap(
            ProfilerIndexAdvisor.suggestion(for: shape(filter: ["status": "paid"]))
        )
        XCTAssertEqual(suggestion.keyText, "{ status: 1 }")
    }

    func testInIsTreatedAsEquality() throws {
        let suggestion = try XCTUnwrap(
            ProfilerIndexAdvisor.suggestion(
                for: shape(filter: ["status": ["$in": Document.array(["paid", "pending"])] as BSONDocument])
            )
        )
        XCTAssertEqual(suggestion.keyText, "{ status: 1 }")
    }

    /// A field that is both sorted on and matched exactly belongs in the key once.
    func testASortedEqualityFieldIsNotDuplicated() throws {
        let suggestion = try XCTUnwrap(
            ProfilerIndexAdvisor.suggestion(for: shape(filter: ["status": "paid"], sort: ["status": 1]))
        )
        XCTAssertEqual(suggestion.keys.count, 1)
    }

    func testACollectionWithAnAwkwardNameUsesBracketSyntax() throws {
        let suggestion = try XCTUnwrap(
            ProfilerIndexAdvisor.suggestion(
                for: shape(filter: ["status": "paid"], namespace: "shop.my-orders")
            )
        )
        XCTAssertEqual(
            suggestion.mongoshText,
            "db.getCollection(\"my-orders\").createIndex({ status: 1 })"
        )
    }

    func testKeysAreCappedAndTheRationaleSaysSo() throws {
        let suggestion = try XCTUnwrap(
            ProfilerIndexAdvisor.suggestion(
                for: shape(
                    filter: ["a": 1, "b": 2, "c": 3, "d": 4, "e": 5],
                    sort: ["f": -1]
                )
            )
        )
        XCTAssertEqual(suggestion.keys.count, ProfilerIndexAdvisor.maximumKeys)
        XCTAssertTrue(suggestion.rationale.contains("Trimmed"))
    }

    // MARK: Refusals

    func testTopLevelOperatorsAreRefused() {
        for key in ["$or", "$and", "$nor", "$expr", "$text", "$where"] {
            let filter: BSONDocument = [key: Document.array([["a": 1] as Document])]
            XCTAssertNil(
                ProfilerIndexAdvisor.suggestion(for: shape(filter: filter)),
                "\(key) must not produce a guessed index"
            )
        }
    }

    /// A negation reads almost the whole collection whatever index exists — putting it in a key
    /// would be advice that does not work.
    func testUnusableOperatorsAreDroppedNotIndexed() throws {
        let suggestion = try XCTUnwrap(
            ProfilerIndexAdvisor.suggestion(for: shape(filter: ["status": "paid", "tier": ["$ne": "gold"] as BSONDocument]))
        )
        XCTAssertEqual(suggestion.keys.map(\.field), ["status"])
    }

    func testAFilterOfOnlyUnusableOperatorsSuggestsNothing() {
        XCTAssertNil(
            ProfilerIndexAdvisor.suggestion(for: shape(filter: ["tier": ["$exists": true] as BSONDocument]))
        )
    }

    func testAnUnknownOperatorAbandonsTheWholeSuggestion() {
        XCTAssertNil(
            ProfilerIndexAdvisor.suggestion(
                for: shape(filter: ["loc": ["$notAnOperatorWeKnow": 1] as BSONDocument])
            )
        )
    }

    func testAnEmptyFilterSuggestsNothing() {
        XCTAssertNil(ProfilerIndexAdvisor.suggestion(for: shape(filter: [:])))
    }

    func testAnInsertShapeSuggestsNothing() {
        XCTAssertNil(
            ProfilerIndexAdvisor.suggestion(for: shape(filter: ["a": 1], command: "insert"))
        )
    }
}

// MARK: - Confirmation gating (STATE-4)

@MainActor
final class ProfilerConfirmationTests: XCTestCase {

    private func profile(_ environment: ConnectionEnvironment) -> ConnectionProfile {
        ConnectionProfile(name: "p", environment: environment, uriString: "mongodb://127.0.0.1:27017")
    }

    func testTurningItOffNeverAsks() {
        for environment in ConnectionEnvironment.allCases {
            XCTAssertNil(
                ProfilerModel.confirmCopy(
                    for: .off,
                    database: "shop",
                    profile: profile(environment),
                    current: nil
                )
            )
        }
    }

    func testLevelTwoAlwaysAsks() throws {
        let copy = try XCTUnwrap(
            ProfilerModel.confirmCopy(for: .all, database: "shop", profile: profile(.dev), current: nil)
        )
        XCTAssertTrue(copy.title.contains("every operation"))
        XCTAssertTrue(copy.message.contains("system.profile"))
        XCTAssertEqual(copy.confirmLabel, "Record Everything")
    }

    /// Slow-only is the setting to leave on, so it asks only where switching it on is a production
    /// decision.
    func testSlowOnlyAsksOnlyOnProduction() throws {
        XCTAssertNil(
            ProfilerModel.confirmCopy(for: .slow, database: "shop", profile: profile(.dev), current: nil)
        )
        XCTAssertNil(
            ProfilerModel.confirmCopy(for: .slow, database: "shop", profile: profile(.staging), current: nil)
        )
        let copy = try XCTUnwrap(
            ProfilerModel.confirmCopy(for: .slow, database: "shop", profile: profile(.prod), current: nil)
        )
        XCTAssertTrue(copy.message.contains("production"))
    }

    func testTheCurrentSettingIsQuotedBackInTheDialog() throws {
        let copy = try XCTUnwrap(
            ProfilerModel.confirmCopy(
                for: .all,
                database: "shop",
                profile: profile(.prod),
                current: ProfilingStatus(database: "shop", level: .slow, slowMS: 100)
            )
        )
        XCTAssertEqual(copy.countText, "Currently: Slow operations only · over 100 ms")
    }
}

// MARK: - Model state (no server)

@MainActor
final class ProfilerModelStateTests: XCTestCase {

    private func model(
        level: ProfilingStatus.Level,
        entries: [ProfilerEntry] = [],
        readOnly: Bool = false
    ) -> ProfilerModel {
        var profile = ConnectionProfile(
            name: "p",
            environment: .dev,
            uriString: "mongodb://127.0.0.1:27017"
        )
        profile.isReadOnly = readOnly
        let model = ProfilerModel(
            session: MongoSession(profile: profile, secret: nil),
            profile: profile,
            target: TabTarget(connectionID: profile.id, database: "shop"),
            database: "shop",
            toasts: ToastCenter(),
            confirms: ConfirmCenter(),
            indexHints: IndexHintCache()
        )
        model.installFixture(
            status: ProfilingStatus(database: "shop", level: level, slowMS: 100),
            entries: entries,
            phase: .loaded
        )
        return model
    }

    func testReadOnlyBlocksTheSwitchAndSaysWhy() {
        let model = model(level: .off, readOnly: true)
        XCTAssertFalse(model.canChangeLevel)
        XCTAssertEqual(
            model.levelChangeBlockedReason?.contains("read-only"),
            true
        )
        model.requestLevel(.all)
        XCTAssertEqual(model.status?.level, .off, "a blocked request must not change local state")
    }

    func testRecordingEverythingCarriesAStandingWarning() {
        XCTAssertNotNil(model(level: .all).levelWarning)
        XCTAssertNil(model(level: .slow).levelWarning)
        XCTAssertNil(model(level: .off).levelWarning)
    }

    func testEmptyStateExplainsHowToTurnItOn() {
        let model = model(level: .off)
        XCTAssertTrue(model.isProfilingOff)
        XCTAssertTrue(model.emptyStateTitle.contains("Profiling is off"))
        XCTAssertTrue(model.emptyStateMessage.contains("system.profile"))
    }

    func testAutoRefreshCannotGoBelowTheTwoSecondFloor() {
        XCTAssertEqual(ProfilerModel.minimumRefreshInterval, 2)
        XCTAssertEqual(model(level: .off).refreshIntervalSeconds, 2)
    }

    func testFixtureEntriesGroupAndFlagThroughTheModel() throws {
        let document: BSONDocument = [
            "op": "query",
            "ns": "shop.orders",
            "command": [
                "find": "orders",
                "filter": ["tier": "gold"] as BSONDocument,
            ] as BSONDocument,
            "keysExamined": 0,
            "docsExamined": 60_000,
            "nreturned": 3,
            "planSummary": "COLLSCAN",
            "millis": 700,
            "ts": Date(),
        ]
        let entry = try XCTUnwrap(ProfilerEntry(document: document))
        let model = model(level: .slow, entries: [entry, entry, entry])

        XCTAssertEqual(model.rows.count, 1)
        let group = try XCTUnwrap(model.rows.first)
        XCTAssertEqual(group.count, 3)
        XCTAssertEqual(model.insight(for: group), .missingIndex)
        XCTAssertEqual(model.flaggedCount, 1)
        XCTAssertEqual(model.suggestion(for: group)?.keyText, "{ tier: 1 }")

        model.isGrouped = false
        XCTAssertEqual(model.rows.count, 3)

        model.filterText = "carts"
        XCTAssertTrue(model.rows.isEmpty)
    }

    /// Nothing in this tab may open a tab it cannot open: with no coordinator, Explain is disabled
    /// and the tooltip says why.
    func testExplainIsDisabledWithoutAWorkspace() throws {
        let document: BSONDocument = [
            "op": "query",
            "ns": "shop.orders",
            "command": ["find": "orders", "filter": ["tier": "gold"] as BSONDocument] as BSONDocument,
            "keysExamined": 0,
            "docsExamined": 10,
            "nreturned": 1,
            "planSummary": "COLLSCAN",
            "millis": 1,
            "ts": Date(),
        ]
        let entry = try XCTUnwrap(ProfilerEntry(document: document))
        let model = model(level: .slow, entries: [entry])
        let group = try XCTUnwrap(model.rows.first)
        XCTAssertFalse(model.canExplain(group))
        XCTAssertFalse(model.explainHelp(group).isEmpty)
    }
}

// MARK: - Self-test suite

/// Runs every registered `profiler` self-test through the real runner, so the evidence
/// `swift run Kalki --selftest profiler` prints is produced under `swift test` while
/// `Support/Registry.swift` (integrator-owned) has not yet been wired up.
final class ProfilerSelfTestSuite: XCTestCase {

    func testAllProfilerSelfTestsPass() async {
        let report = await SelfTestRunner.run(
            ProfilerSelfTests.cases,
            area: ProfilerSelfTests.area,
            emit: { print($0) }
        )
        XCTAssertGreaterThan(report.total, 0, "no self-test cases were selected")
        XCTAssertTrue(
            report.allPassed,
            "self-test failures:\n" + report.failures.map { "\($0.id): \($0.failureText ?? "")" }
                .joined(separator: "\n")
        )
    }
}

// MARK: - Snapshots

@MainActor
final class ProfilerSnapshotTests: XCTestCase {

    private var directory: URL {
        KalkiVersions.sourceRoot.appendingPathComponent(".artifacts/snapshots", isDirectory: true)
    }

    func testEveryStateRendersSomethingReal() throws {
        let cases = ProfilerSnapshots.cases
        XCTAssertGreaterThanOrEqual(cases.count, 7, "every profiler state needs a snapshot")

        var names: Set<String> = []
        for snapshot in cases {
            XCTAssertTrue(names.insert(snapshot.name).inserted, "duplicate snapshot \(snapshot.name)")
            XCTAssertTrue(snapshot.name.hasPrefix("profiler-"), "unexpected name \(snapshot.name)")

            let url = try SnapshotRunner.write(snapshot, to: directory)
            let pixels = try SnapshotRunner.inspect(imageData: Data(contentsOf: url))
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name) rendered blank")
            XCTAssertGreaterThan(pixels.distinctColors, 20, "\(snapshot.name) rendered almost nothing")
            print("SNAPSHOT \(snapshot.name) \(pixels.width)x\(pixels.height) colors=\(pixels.distinctColors)")
        }
    }
}
