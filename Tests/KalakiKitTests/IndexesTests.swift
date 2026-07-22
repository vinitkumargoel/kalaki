import Foundation
import MongoKitten
import XCTest

@testable import KalakiKit

// MARK: - Presentation rules (IDX-1)

final class IndexPresentationTests: XCTestCase {

    private func index(
        _ name: String,
        key: BSONDocument,
        unique: Bool = false,
        sparse: Bool = false,
        hidden: Bool = false,
        ttl: Int? = nil,
        partial: BSONDocument? = nil,
        collation: BSONDocument? = nil,
        usage: Int64? = nil,
        size: Int64? = nil
    ) -> IndexInfo {
        IndexInfo(
            name: name,
            key: key,
            isUnique: unique,
            isSparse: sparse,
            isHidden: hidden,
            expireAfterSeconds: ttl,
            partialFilterExpression: partial,
            collation: collation,
            usageCount: usage,
            usageSince: usage == nil ? nil : Date(timeIntervalSince1970: 1_700_000_000),
            sizeBytes: size
        )
    }

    func testKindIsReadFromTheKeyDocument() {
        XCTAssertEqual(IndexKind.of(index("_id_", key: ["_id": 1])), .identifier)
        XCTAssertEqual(IndexKind.of(index("a_1", key: ["a": 1])), .single)
        XCTAssertEqual(IndexKind.of(index("a_1_b_-1", key: ["a": 1, "b": -1])), .compound)
        XCTAssertEqual(IndexKind.of(index("t_text", key: ["t": "text"])), .text)
        XCTAssertEqual(IndexKind.of(index("g_2dsphere", key: ["g": "2dsphere"])), .geo2dsphere)
        XCTAssertEqual(IndexKind.of(index("g_2d", key: ["g": "2d"])), .geo2d)
        XCTAssertEqual(IndexKind.of(index("h_hashed", key: ["h": "hashed"])), .hashed)
        XCTAssertEqual(IndexKind.of(index("w", key: ["$**": 1])), .wildcard)
        XCTAssertEqual(IndexKind.of(index("w2", key: ["attributes.$**": 1])), .wildcard)
    }

    func testKeySpecUsesArrowsAndTypeSuffixes() {
        XCTAssertEqual(
            IndexPresentation.keySpec(index("i", key: ["status": 1, "placedAt": -1])),
            "status ↑ · placedAt ↓"
        )
        XCTAssertEqual(
            IndexPresentation.keySpec(index("i", key: ["notes": "text"])),
            "notes (text)"
        )
    }

    func testPropertyChipsCoverEveryOption() {
        let full = index(
            "i",
            key: ["a": 1],
            unique: true,
            sparse: true,
            hidden: true,
            ttl: 3_600,
            partial: ["state": "active"],
            collation: ["locale": "en", "strength": 2]
        )
        XCTAssertEqual(
            IndexPresentation.chips(for: full).map(\.label),
            ["UNIQUE", "TTL 3600s", "PARTIAL", "SPARSE", "HIDDEN", "CASE-INS"]
        )
        XCTAssertEqual(
            IndexPresentation.chips(for: full).first { $0.label == "HIDDEN" }?.tone,
            .warning
        )
        XCTAssertTrue(IndexPresentation.chips(for: index("plain", key: ["a": 1])).isEmpty)
    }

    func testStrengthThreeCollationIsNotCaseInsensitive() {
        XCTAssertFalse(IndexPresentation.isCaseInsensitive(["locale": "en", "strength": 3]))
        XCTAssertTrue(IndexPresentation.isCaseInsensitive(["locale": "en", "strength": 1]))
    }

    func testSummaryCountsIndexesBytesAndUnused() {
        let indexes = [
            index("_id_", key: ["_id": 1], usage: 10, size: 20_480),
            index("a_1", key: ["a": 1], usage: 0, size: 1_048_576),
            index("b_1", key: ["b": 1], usage: 5, size: 1_048_576),
        ]
        XCTAssertEqual(IndexPresentation.summary(indexes), "3 indexes · 2.02 MB · 1 unused")
        XCTAssertEqual(
            IndexPresentation.summary([index("_id_", key: ["_id": 1], usage: 1, size: 20_480)]),
            "1 index · 20 KB"
        )
    }

    func testSummaryOmitsSizeWhenTheServerReportedNone() {
        XCTAssertEqual(IndexPresentation.summary([index("a_1", key: ["a": 1])]), "1 index")
    }

    func testUsageTextAndUnusedRule() {
        let used = index("a_1", key: ["a": 1], usage: 1_284)
        XCTAssertEqual(IndexPresentation.usageCount(used), "1,284 ops")
        XCTAssertNotNil(IndexPresentation.usageSince(used))
        XCTAssertFalse(UnusedIndexRule.isUnused(used))

        let unused = index("b_1", key: ["b": 1], usage: 0)
        XCTAssertTrue(UnusedIndexRule.isUnused(unused))

        // `_id_` cannot be dropped, so it is never advertised as unused.
        XCTAssertFalse(UnusedIndexRule.isUnused(index("_id_", key: ["_id": 1], usage: 0)))
        // No `$indexStats` reading at all is not evidence of disuse.
        XCTAssertFalse(UnusedIndexRule.isUnused(index("c_1", key: ["c": 1], usage: nil)))
        XCTAssertEqual(IndexPresentation.usageCount(index("c_1", key: ["c": 1])), "—")
    }

    func testMongoshCommandRoundTripsEveryOption() {
        let full = index(
            "orders_lookup",
            key: ["status": 1, "placedAt": -1],
            unique: true,
            sparse: true,
            hidden: true,
            ttl: 60,
            partial: ["state": "active"],
            collation: ["locale": "en", "strength": 2]
        )
        let command = IndexPresentation.createIndexCommand(collection: "orders", index: full)
        XCTAssertTrue(command.hasPrefix("db.orders.createIndex({"), command)
        XCTAssertTrue(command.contains("\"status\":1"), command)
        XCTAssertTrue(command.contains("\"placedAt\":-1"), command)
        XCTAssertTrue(command.contains("name: \"orders_lookup\""), command)
        XCTAssertTrue(command.contains("unique: true"), command)
        XCTAssertTrue(command.contains("sparse: true"), command)
        XCTAssertTrue(command.contains("hidden: true"), command)
        XCTAssertTrue(command.contains("expireAfterSeconds: 60"), command)
        XCTAssertTrue(command.contains("partialFilterExpression: {"), command)
        XCTAssertTrue(command.contains("collation: {"), command)
    }

    func testMongoshCommandQuotesAwkwardCollectionNames() {
        let command = IndexPresentation.createIndexCommand(
            collection: "order-archive",
            index: index("a_1", key: ["a": 1])
        )
        XCTAssertTrue(command.hasPrefix("db.getCollection(\"order-archive\").createIndex("), command)
    }
}

// MARK: - Create sheet rules (IDX-2)

@MainActor
final class CreateIndexModelTests: XCTestCase {

    private func makeModel(existing: [String] = []) -> CreateIndexModel {
        let profile = ConnectionProfile(name: "t22", environment: .dev, uriString: DevServers.standalone)
        return CreateIndexModel(
            session: MongoSession(profile: profile, secret: nil),
            database: "kalaki_test_t22",
            collection: "orders",
            existingNames: existing
        )
    }

    func testKeyDocumentPreservesRowOrderAndDirection() throws {
        let model = makeModel()
        model.rows = [
            CreateIndexModel.FieldRow(name: "status"),
            CreateIndexModel.FieldRow(name: "placedAt", descending: true),
        ]
        let keys = try XCTUnwrap(model.keys)
        XCTAssertEqual(Array(keys.pairs).map(\.key), ["status", "placedAt"])
        XCTAssertEqual(keys["status"] as? Int, 1)
        XCTAssertEqual(keys["placedAt"] as? Int, -1)
        XCTAssertEqual(model.autoName, "status_1_placedAt_-1")
    }

    func testMovingRowsReordersTheKey() throws {
        let model = makeModel()
        model.rows = [
            CreateIndexModel.FieldRow(name: "a"),
            CreateIndexModel.FieldRow(name: "b"),
        ]
        model.move(model.rows[1], by: -1)
        XCTAssertEqual(model.rows.map(\.name), ["b", "a"])
        XCTAssertFalse(model.canMove(model.rows[0], by: -1))
        XCTAssertEqual(try XCTUnwrap(model.keys).pairs.map(\.key).first, "b")
    }

    func testSpecialTypesBuildTheRightKeyValue() throws {
        let model = makeModel()
        model.mode = .special
        model.specialType = .text
        model.specialField = "notes"
        XCTAssertEqual(try XCTUnwrap(model.keys)["notes"] as? String, "text")
        XCTAssertEqual(model.autoName, "notes_text")

        model.specialType = .wildcard
        model.specialField = "attributes.$**"
        XCTAssertEqual(try XCTUnwrap(model.keys)["attributes.$**"] as? Int, 1)
    }

    func testValidationCatchesEmptyDuplicateAndClashingNames() {
        let model = makeModel(existing: ["a_1"])
        model.rows = [CreateIndexModel.FieldRow(name: "")]
        XCTAssertNotNil(model.validationError)

        model.rows = [CreateIndexModel.FieldRow(name: "a"), CreateIndexModel.FieldRow(name: "a")]
        XCTAssertEqual(model.validationError, "The same field cannot appear twice in one index.")

        model.rows = [CreateIndexModel.FieldRow(name: "a")]
        XCTAssertEqual(model.validationError, "orders already has an index named a_1.")

        model.nameOverride = "custom"
        XCTAssertNil(model.validationError)
        XCTAssertTrue(model.canSubmit)
    }

    func testPartialFilterMustParse() {
        let model = makeModel()
        model.rows = [CreateIndexModel.FieldRow(name: "a")]
        model.partialEnabled = true
        model.partialText = "{ oops"
        XCTAssertNotNil(model.validationError)
        model.partialText = "{ \"state\": \"active\" }"
        XCTAssertNil(model.validationError)
        XCTAssertEqual(model.makeOptions()?.partialFilterExpression?.string(atPath: "state"), "active")
    }

    func testPartialFilterAndSparseAreMutuallyExclusive() {
        let model = makeModel()
        model.rows = [CreateIndexModel.FieldRow(name: "a")]
        model.partialEnabled = true
        model.partialText = "{ \"state\": \"active\" }"
        model.sparse = true
        XCTAssertEqual(
            model.validationError,
            "MongoDB does not allow partialFilterExpression together with sparse — "
                + "a partial filter already decides which documents are indexed."
        )
        model.sparse = false
        XCTAssertNil(model.validationError)
    }

    func testTTLIsGatedOnASingleDateField() {
        let model = makeModel()
        model.rows = [
            CreateIndexModel.FieldRow(name: "a"),
            CreateIndexModel.FieldRow(name: "b"),
        ]
        XCTAssertNotNil(model.ttlBlockedReason)

        model.rows = [CreateIndexModel.FieldRow(name: "createdAt")]
        XCTAssertTrue(model.ttlAvailable, model.ttlBlockedReason ?? "")

        model.mode = .special
        XCTAssertNotNil(model.ttlBlockedReason)
    }

    func testTTLSecondsMustBePositive() {
        let model = makeModel()
        model.rows = [CreateIndexModel.FieldRow(name: "createdAt")]
        model.ttlEnabled = true
        model.ttlSecondsText = "0"
        XCTAssertNotNil(model.validationError)
        model.ttlSecondsText = "3600"
        XCTAssertNil(model.validationError)
        XCTAssertEqual(model.makeOptions()?.expireAfterSeconds, 3_600)
    }

    func testCollationShortcutAndFullDisclosureAgree() throws {
        let model = makeModel()
        model.rows = [CreateIndexModel.FieldRow(name: "email")]
        XCTAssertNil(model.makeCollation())

        model.caseInsensitive = true
        XCTAssertEqual(model.makeCollation()?.string(atPath: "locale"), "en")
        XCTAssertEqual(model.makeCollation()?.int64(atPath: "strength"), 2)

        model.showsFullCollation = true
        model.collationLocale = "de"
        model.collationStrength = 3
        XCTAssertEqual(model.makeCollation()?.string(atPath: "locale"), "de")
        XCTAssertEqual(model.makeCollation()?.int64(atPath: "strength"), 3)
        XCTAssertFalse(IndexPresentation.isCaseInsensitive(try XCTUnwrap(model.makeCollation())))
    }

    func testWildcardPatternMustEndInDoubleStar() {
        let model = makeModel()
        model.mode = .special
        model.specialType = .wildcard
        model.specialField = "attributes"
        XCTAssertNotNil(model.validationError)
        model.specialField = "attributes.$**"
        XCTAssertNil(model.validationError)
    }

    func testFieldPathCollectionWalksNestedDocuments() {
        var paths: [String] = []
        var seen: Set<String> = []
        var dates: Set<String> = []
        let document: BSONDocument = [
            "placedAt": Date(),
            "customer": ["email": "a@b.c", "address": ["city": "Nairobi"]] as BSONDocument,
        ]
        CreateIndexModel.collectPaths(document, prefix: "", into: &paths, seen: &seen, dates: &dates)
        XCTAssertTrue(paths.contains("customer.email"))
        XCTAssertTrue(paths.contains("customer.address.city"))
        XCTAssertEqual(dates, ["placedAt"])
    }

    func testServerErrorsAreShownVerbatim() {
        XCTAssertEqual(
            CreateIndexModel.verbatim(.server(code: 11_000, message: "E11000 duplicate key error")),
            "Server error 11000: E11000 duplicate key error"
        )
        XCTAssertEqual(
            CreateIndexModel.verbatim(.server(code: nil, message: "index build failed")),
            "index build failed"
        )
    }
}

// MARK: - Live behaviour (IDX-1/3)

final class IndexesLiveTests: XCTestCase {

    /// The seeded `unused_shipping_coupon` must be the only index nothing has touched, once the
    /// queries that use the other five have run.
    func testUnusedDetectionFindsOnlyTheSeededUnusedIndex() async throws {
        let profile = ConnectionProfile(name: "t22-live", environment: .dev, uriString: DevServers.standalone)
        let session = MongoSession(profile: profile, secret: nil)
        defer { Task { await session.disconnect() } }

        let shop = DevServers.Seeded.shop
        let warmups: [QuerySpec] = [
            QuerySpec(db: shop, coll: "orders", sort: ["placedAt": -1], limit: 1),
            QuerySpec(db: shop, coll: "orders", filter: ["status": "paid"], sort: ["placedAt": -1], limit: 1),
            QuerySpec(db: shop, coll: "orders", filter: ["orderNumber": 100_000], limit: 1),
            QuerySpec(
                db: shop,
                coll: "orders",
                filter: ["customer.email": ["$gt": ""] as BSONDocument],
                projection: ["customer.email": 1],
                limit: 1
            ),
        ]
        for query in warmups { _ = try await session.runQuery(query) }

        let indexes = try await session.listIndexes(db: shop, coll: "orders")
        XCTAssertEqual(indexes.count, 6, "the seeded shop.orders has six indexes")
        XCTAssertEqual(UnusedIndexRule.unused(in: indexes).map(\.name), ["unused_shipping_coupon"])
        XCTAssertTrue(indexes.allSatisfy { $0.usageCount != nil }, "$indexStats was not merged")
        XCTAssertTrue(indexes.allSatisfy { $0.sizeBytes != nil }, "$collStats sizes were not merged")
    }

    /// Create → hide → unhide → drop, entirely inside `kalaki_test_t22`.
    func testIndexLifecycleInTheScratchDatabase() async throws {
        let scratch = TestEnv.scratchName("t22-lifecycle")
        let profile = ConnectionProfile(name: "t22-scratch", environment: .dev, uriString: DevServers.standalone)
        let session = MongoSession(profile: profile, secret: nil)

        do {
            try? await session.dropCollection(db: scratch, coll: "widgets")
            try await session.createCollection(db: scratch, name: "widgets")
            _ = try await session.insert(
                db: scratch,
                coll: "widgets",
                documents: [["name": "a", "createdAt": Date()], ["name": "b", "createdAt": Date()]]
            )

            var options = CreateIndexOptions()
            options.name = "lifecycle_1"
            options.partialFilterExpression = ["name": "a"]
            try await session.createIndex(db: scratch, coll: "widgets", keys: ["name": 1], options: options)

            var live = try await session.listIndexes(db: scratch, coll: "widgets")
            let created = try XCTUnwrap(live.first { $0.name == "lifecycle_1" })
            XCTAssertEqual(created.partialFilterExpression?.string(atPath: "name"), "a")
            XCTAssertEqual(IndexKind.of(created), .single)
            XCTAssertTrue(IndexPresentation.chips(for: created).contains { $0.label == "PARTIAL" })

            try await session.setIndexHidden(db: scratch, coll: "widgets", name: "lifecycle_1", hidden: true)
            live = try await session.listIndexes(db: scratch, coll: "widgets")
            XCTAssertTrue(try XCTUnwrap(live.first { $0.name == "lifecycle_1" }).isHidden)

            try await session.setIndexHidden(db: scratch, coll: "widgets", name: "lifecycle_1", hidden: false)
            live = try await session.listIndexes(db: scratch, coll: "widgets")
            XCTAssertFalse(try XCTUnwrap(live.first { $0.name == "lifecycle_1" }).isHidden)

            try await session.dropIndex(db: scratch, coll: "widgets", name: "lifecycle_1")
            live = try await session.listIndexes(db: scratch, coll: "widgets")
            XCTAssertNil(live.first { $0.name == "lifecycle_1" })
            XCTAssertEqual(live.map(\.name), ["_id_"])

            try await session.dropDatabase(name: scratch)
            await session.disconnect()
        } catch {
            try? await session.dropDatabase(name: scratch)
            await session.disconnect()
            throw error
        }
    }
}

// MARK: - Self-test suite

/// Runs every registered `indexes` self-test through the real runner, so the same evidence
/// `swift run Kalaki --selftest indexes` prints is produced under `swift test` while
/// `Support/Registry.swift` (integrator-owned) has not yet been wired up.
final class IndexesSelfTestSuite: XCTestCase {

    func testAllIndexesSelfTestsPass() async {
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            IndexesSelfTests.cases,
            area: IndexesSelfTests.area,
            emit: { line in
                lines.append(line)
                print(line)
            }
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

/// Renders every `indexes` snapshot case and checks real pixels.
@MainActor
final class IndexesSnapshotTests: XCTestCase {

    private var directory: URL {
        KalakiVersions.sourceRoot.appendingPathComponent(".artifacts/snapshots", isDirectory: true)
    }

    func testEveryStateRendersSomethingReal() throws {
        let cases = IndexesSnapshots.cases
        XCTAssertGreaterThanOrEqual(cases.count, 17, "every IDX state needs a snapshot")

        var names: Set<String> = []
        for snapshot in cases {
            XCTAssertTrue(names.insert(snapshot.name).inserted, "duplicate snapshot name \(snapshot.name)")
            XCTAssertTrue(snapshot.name.hasPrefix("indexes-"), "unexpected name \(snapshot.name)")

            let url = try SnapshotRunner.write(snapshot, to: directory)
            let pixels = try SnapshotRunner.inspect(imageData: Data(contentsOf: url))
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name) rendered blank")
            XCTAssertGreaterThan(pixels.distinctColors, 20, "\(snapshot.name) rendered almost nothing")
            print("SNAPSHOT \(snapshot.name) \(pixels.width)x\(pixels.height) colors=\(pixels.distinctColors)")
        }
    }
}
