import Foundation
import MongoKitten
import XCTest

@testable import KalakiKit

// MARK: - Level & action semantics (VALID-1)

final class ValidationRulesTests: XCTestCase {

    func testLevelsAndActionsRoundTripThroughTheServerStrings() {
        XCTAssertEqual(ValidationLevel.parse("moderate"), .moderate)
        XCTAssertEqual(ValidationLevel.parse("off"), .off)
        XCTAssertEqual(ValidationLevel.parse("STRICT"), .strict, "the server's casing must not matter")
        XCTAssertEqual(ValidationLevel.parse(nil), .strict, "MongoDB's own default")
        XCTAssertEqual(ValidationLevel.parse("nonsense"), .strict)

        XCTAssertEqual(ValidationAction.parse("warn"), .warn)
        XCTAssertEqual(ValidationAction.parse(nil), .error, "MongoDB's own default")
        XCTAssertEqual(ValidationAction.parse("Error"), .error)
    }

    func testEveryLevelAndActionExplainsItself() {
        for level in ValidationLevel.allCases {
            XCTAssertFalse(level.title.isEmpty)
            XCTAssertGreaterThan(level.help.count, 20, "\(level.rawValue) needs a real explanation")
        }
        for action in ValidationAction.allCases {
            XCTAssertFalse(action.title.isEmpty)
            XCTAssertGreaterThan(action.help.count, 20, "\(action.rawValue) needs a real explanation")
        }
        XCTAssertTrue(
            ValidationLevel.moderate.help.lowercased().contains("already violate"),
            "moderate's whole point is what it does to documents that already violate the rules"
        )
        XCTAssertTrue(
            ValidationAction.warn.help.lowercased().contains("log"),
            "warn's whole point is that the write is logged, not rejected"
        )
    }
}

// MARK: - Draft (VALID-1)

final class ValidationDraftTests: XCTestCase {

    private let validator: BSONDocument = [
        "$jsonSchema": [
            "bsonType": "object",
            "required": Document.array(["sku", "rating"]),
            "properties": [
                "sku": ["bsonType": "string"] as BSONDocument,
                "rating": ["bsonType": "int", "minimum": 1, "maximum": 5] as BSONDocument,
            ] as BSONDocument,
        ] as BSONDocument,
    ]

    func testASpecFromTheServerFillsTheEditor() {
        let draft = ValidationDraft(
            spec: ValidationSpec(level: "moderate", action: "error", validator: validator)
        )
        XCTAssertEqual(draft.level, .moderate)
        XCTAssertEqual(draft.action, .error)
        XCTAssertTrue(draft.text.contains("$jsonSchema"))
        XCTAssertFalse(draft.isEmptyValidator)
        // The text is what round-trips: JSON has one number literal, so a BSON int64 the server
        // stored comes back as an int32. `$jsonSchema` treats them identically, and the *text*
        // the user reads and re-applies is byte-stable, which is the property that matters.
        let reparsed = try? XCTUnwrap(draft.validatorDocument)
        XCTAssertEqual(
            reparsed.map(ValidationText.pretty),
            ValidationText.pretty(validator),
            "the editor must round-trip the server's copy"
        )
        XCTAssertEqual(ValidationText.requiredFields(in: try XCTUnwrap(reparsed)), ["sku", "rating"])
    }

    func testACollectionWithoutAValidatorStartsEmpty() {
        let draft = ValidationDraft(spec: ValidationSpec(level: "strict", action: "error", validator: nil))
        XCTAssertTrue(draft.text.isEmpty)
        XCTAssertTrue(draft.isEmptyValidator)
        XCTAssertNil(draft.spec?.validator.flatMap { $0.isEmpty ? nil : $0 })
    }

    func testEmptyDocumentCountsAsRemovingTheValidator() {
        for text in ["{}", "{ }", "  ", ""] {
            let draft = ValidationDraft(text: text, level: .strict, action: .error)
            XCTAssertTrue(draft.isEmptyValidator, "\(text.debugDescription) should read as empty")
        }
    }

    func testInvalidTextIsRejectedWithAPosition() {
        let draft = ValidationDraft(
            text: "{ \"$jsonSchema\": { \"bsonType\": \"object\" ",
            level: .strict,
            action: .error
        )
        XCTAssertFalse(draft.parsed.isValid)
        XCTAssertFalse(draft.parsed.message.isEmpty)
        XCTAssertNil(draft.validatorDocument)
        XCTAssertNil(draft.spec, "an unparseable draft can never become a collMod")
    }

    func testSpecCarriesTheLevelAndActionThroughToCollMod() {
        var draft = ValidationDraft(text: "{ \"a\": { \"$exists\": true } }", level: .off, action: .warn)
        let spec = try? XCTUnwrap(draft.spec)
        XCTAssertEqual(spec?.level, "off")
        XCTAssertEqual(spec?.action, "warn")

        draft.level = .strict
        XCTAssertEqual(draft.spec?.level, "strict")
    }

    func testSummaryDescribesTheSchema() {
        let summary = ValidationText.summary(of: validator)
        XCTAssertTrue(summary.contains("$jsonSchema"))
        XCTAssertTrue(summary.contains("2"), "the summary should count required fields: \(summary)")

        let operatorOnly = ValidationText.summary(of: ["$and": Document.array([])])
        XCTAssertTrue(operatorOnly.contains("$and"), "a query-operator validator is described too")
    }

    func testRequiredFieldsAreReadFromTheSchema() {
        XCTAssertEqual(ValidationText.requiredFields(in: validator), ["sku", "rating"])
        XCTAssertTrue(ValidationText.requiredFields(in: ["a": 1]).isEmpty)
    }
}

// MARK: - Filters (VALID-2)

final class ValidationFilterTests: XCTestCase {

    private let validator: BSONDocument = ["$jsonSchema": ["required": Document.array(["email"])]]

    func testMatchingIsTheValidatorItself() {
        XCTAssertEqual(ValidationFilters.matching(validator), validator)
    }

    func testFailingIsTheComplement() {
        let failing = ValidationFilters.failing(validator)
        let nor = try? XCTUnwrap(failing["$nor"] as? Document)
        XCTAssertEqual(nor?.values.count, 1)
        XCTAssertEqual(nor?.values.first as? Document, validator)
    }

    func testTheTwoFiltersPartitionACollection() async throws {
        // Proved against the live server rather than by inspection: `$nor` over a `$jsonSchema`
        // is the only way to list pre-existing violators, and it has to be exact.
        let area = "t23validationfilters"
        try await TestEnv.withScratchDatabase(area: area) { db in
            let collection = db["partition"]
            try await collection.insertMany([
                ["email": "a@example.com"],
                ["email": "b@example.com"],
                ["nope": true],
            ])
            let matching = try await collection.count(ValidationFilters.matching(validator))
            let failing = try await collection.count(ValidationFilters.failing(validator))
            XCTAssertEqual(matching, 2)
            XCTAssertEqual(failing, 1)
            XCTAssertEqual(matching + failing, 3, "every document is on exactly one side")
        }
    }
}

// MARK: - Starter template (VALID-1 empty state)

final class ValidationTemplateTests: XCTestCase {

    func testSchemaIsBuiltFromTheSampledDocuments() {
        let documents: [BSONDocument] = (0 ..< 10).map { index in
            var document: BSONDocument = ["sku": "sku-\(index)", "rating": Int32(3)]
            if index < 2 { document["note"] = "rare" }
            return document
        }
        let schema = ValidationTemplate.schema(from: documents)
        let jsonSchema = try? XCTUnwrap(schema["$jsonSchema"] as? Document)
        XCTAssertEqual(jsonSchema?["bsonType"] as? String, "object")

        let required = ValidationText.requiredFields(in: schema)
        XCTAssertTrue(required.contains("sku"), "a field in every document must be required")
        XCTAssertTrue(required.contains("rating"))
        XCTAssertFalse(
            required.contains("note"),
            "a field present in 2 of 10 documents must not be required"
        )

        let properties = try? XCTUnwrap(jsonSchema?["properties"] as? Document)
        XCTAssertEqual((properties?["sku"] as? Document)?["bsonType"] as? String, "string")
        XCTAssertEqual((properties?["rating"] as? Document)?["bsonType"] as? String, "int")
    }

    func testTypesMapToMongoDBAliases() {
        XCTAssertEqual(ValidationTemplate.jsonSchemaType(ObjectId()), "objectId")
        XCTAssertEqual(ValidationTemplate.jsonSchemaType("text"), "string")
        XCTAssertEqual(ValidationTemplate.jsonSchemaType(Int32(1)), "int")
        XCTAssertEqual(ValidationTemplate.jsonSchemaType(1 as Int), "long")
        XCTAssertEqual(ValidationTemplate.jsonSchemaType(1.5), "double")
        XCTAssertEqual(ValidationTemplate.jsonSchemaType(true), "bool")
        XCTAssertEqual(ValidationTemplate.jsonSchemaType(Date()), "date")
        XCTAssertEqual(ValidationTemplate.jsonSchemaType(Null()), "null")
        XCTAssertEqual(ValidationTemplate.jsonSchemaType(Document.array([1, 2])), "array")
        XCTAssertEqual(ValidationTemplate.jsonSchemaType(["a": 1] as Document), "object")
    }

    func testAnEmptyCollectionStillProducesAUsableSkeleton() {
        let schema = ValidationTemplate.schema(from: [])
        XCTAssertNotNil(schema["$jsonSchema"])
        XCTAssertEqual(ValidationDraft(text: ValidationText.pretty(schema), level: .strict, action: .error)
            .parsed.isValid, true)
    }

    func testTheFieldListIsCapped() {
        let wide: BSONDocument = {
            var document: BSONDocument = [:]
            for index in 0 ..< 50 { document["field\(index)"] = index }
            return document
        }()
        let schema = ValidationTemplate.schema(from: [wide])
        let properties = try? XCTUnwrap((schema["$jsonSchema"] as? Document)?["properties"] as? Document)
        XCTAssertEqual(properties?.keys.count, ValidationTemplate.maximumFields)
    }
}

// MARK: - Draft store & hand-off (STATE-9, VALID-2)

@MainActor
final class ValidationHandoffTests: XCTestCase {

    override func tearDown() {
        ValidationQueryHandoff.reset()
        super.tearDown()
    }

    func testParkedDraftsAreKeyedByNamespaceAndConnection() {
        let store = ValidationDraftStore()
        let connection = UUID()
        let key = ValidationDraftStore.key(connectionID: connection, database: "shop", collection: "reviews")
        let other = ValidationDraftStore.key(connectionID: connection, database: "shop", collection: "orders")
        XCTAssertNotEqual(key, other)

        let draft = ValidationDraft(text: "{}", level: .off, action: .warn)
        store.park(draft, key: key)
        XCTAssertEqual(store.peek(key: key), draft)
        XCTAssertNil(store.peek(key: other))
        XCTAssertEqual(store.take(key: key), draft)
        XCTAssertNil(store.peek(key: key), "taking a draft consumes it")
    }

    func testRequestsQueueUntilADocumentsTabInstallsASink() {
        ValidationQueryHandoff.reset()
        let connection = UUID()
        let request = ValidationQueryHandoff.Request(
            connectionID: connection,
            database: "shop",
            collection: "reviews",
            kind: .failing,
            filter: ["$nor": Document.array([])]
        )
        XCTAssertFalse(ValidationQueryHandoff.isLive)
        XCTAssertFalse(ValidationQueryHandoff.send(request), "nothing to deliver to yet")

        let taken = ValidationQueryHandoff.takePending(
            connectionID: connection,
            database: "shop",
            collection: "reviews"
        )
        XCTAssertEqual(taken?.id, request.id)
        XCTAssertNil(
            ValidationQueryHandoff.takePending(
                connectionID: connection,
                database: "shop",
                collection: "reviews"
            ),
            "a queued request is delivered once"
        )
    }

    func testALiveSinkReceivesTheRequestImmediately() {
        ValidationQueryHandoff.reset()
        var received: [ValidationQueryHandoff.Request] = []
        ValidationQueryHandoff.seedDocumentsFilter = { received.append($0) }
        defer { ValidationQueryHandoff.reset() }

        let request = ValidationQueryHandoff.Request(
            connectionID: UUID(),
            database: "shop",
            collection: "reviews",
            kind: .matching,
            filter: ["a": 1]
        )
        XCTAssertTrue(ValidationQueryHandoff.isLive)
        XCTAssertTrue(ValidationQueryHandoff.send(request))
        XCTAssertEqual(received.count, 1)
        XCTAssertEqual(ValidationQueryHandoff.lastRequest?.id, request.id)
    }

    func testBannerCopyDistinguishesTheTwoDirections() {
        XCTAssertTrue(
            ValidationQueryHandoff.Request.Kind.failing.bannerText.contains("failing validation")
        )
        XCTAssertTrue(
            ValidationQueryHandoff.Request.Kind.matching.bannerText.contains("satisfy")
        )
        XCTAssertEqual(ValidationQueryHandoff.Request.Kind.failing.buttonTitle, "Show failing")
    }
}

// MARK: - Live server (VALID-1)

final class ValidationLiveTests: XCTestCase {

    private func session(readOnly: Bool = false) -> MongoSession {
        MongoSession(
            profile: ValidationSelfTests.profile(name: "validation-tests", readOnly: readOnly),
            secret: nil
        )
    }

    func testSeededReviewsValidatorIsReadable() async throws {
        let session = session()
        defer { Task { await session.disconnect() } }
        let spec = try await session.validation(db: "shop", coll: "reviews")
        XCTAssertEqual(spec.level, "moderate")
        XCTAssertEqual(spec.action, "error")
        let validator = try XCTUnwrap(spec.validator)
        XCTAssertNotNil(validator["$jsonSchema"])
        XCTAssertEqual(ValidationText.requiredFields(in: validator), ["sku", "rating", "body"])
    }

    func testCollModRoundTripsThroughAScratchCollection() async throws {
        let session = session()
        let database = ValidationSelfTests.scratchDatabase
        let collection = "collmod_roundtrip"
        defer {
            Task {
                try? await session.dropDatabase(name: database)
                await session.disconnect()
            }
        }
        try? await session.dropCollection(db: database, coll: collection)
        try await session.createCollection(db: database, name: collection)

        let draft = ValidationDraft(
            text: ValidationSelfTests.emailValidatorText,
            level: .moderate,
            action: .warn
        )
        let spec = try XCTUnwrap(draft.spec)
        try await session.collMod(db: database, coll: collection, validation: spec)

        let stored = try await session.validation(db: database, coll: collection)
        XCTAssertEqual(stored.level, "moderate")
        XCTAssertEqual(stored.action, "warn")
        XCTAssertEqual(
            ValidationText.requiredFields(in: try XCTUnwrap(stored.validator)),
            ["email"]
        )
        // And the editor re-loads what the server stored without drifting.
        XCTAssertEqual(ValidationDraft(spec: stored).level, .moderate)
        XCTAssertEqual(ValidationDraft(spec: stored).action, .warn)
    }

    func testReadOnlyProfileRefusesCollModBeforeTouchingTheWire() async {
        let session = session(readOnly: true)
        defer { Task { await session.disconnect() } }
        await TestEnv.assertThrows(
            {
                try await session.collMod(
                    db: ValidationSelfTests.scratchDatabase,
                    coll: "never_created",
                    validation: ValidationSpec(level: "off", action: "warn", validator: [:])
                )
            },
            "a read-only connection must not be able to change a validator"
        )
    }
}

// MARK: - Self-test suite

/// Runs every registered `validation` self-test through the real runner, so the same evidence
/// `swift run Kalaki --selftest validation` prints is produced under `swift test` while
/// `Support/Registry.swift` (integrator-owned) has not yet been wired up.
final class ValidationSelfTestSuite: XCTestCase {

    func testAllValidationSelfTestsPass() async {
        let report = await SelfTestRunner.run(
            ValidationSelfTests.cases,
            area: ValidationSelfTests.area,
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
final class ValidationSnapshotTests: XCTestCase {

    private var directory: URL {
        KalakiVersions.sourceRoot.appendingPathComponent(".artifacts/snapshots", isDirectory: true)
    }

    func testEveryStateRendersSomethingReal() throws {
        let cases = ValidationSnapshots.cases
        XCTAssertGreaterThanOrEqual(cases.count, 9, "every VALID state needs a snapshot")

        var names: Set<String> = []
        for snapshot in cases {
            XCTAssertTrue(names.insert(snapshot.name).inserted, "duplicate snapshot \(snapshot.name)")
            XCTAssertTrue(snapshot.name.hasPrefix("validation-"), "unexpected name \(snapshot.name)")

            let url = try SnapshotRunner.write(snapshot, to: directory)
            let pixels = try SnapshotRunner.inspect(imageData: Data(contentsOf: url))
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name) rendered blank")
            XCTAssertGreaterThan(pixels.distinctColors, 20, "\(snapshot.name) rendered almost nothing")
            print("SNAPSHOT \(snapshot.name) \(pixels.width)x\(pixels.height) colors=\(pixels.distinctColors)")
        }
    }
}
