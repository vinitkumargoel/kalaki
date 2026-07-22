import Foundation
import MongoKitten
import XCTest

@testable import KalakiKit

/// T30 safety-dimension audit (CONN-8, STATE-4).
final class SafetyAuditTests: XCTestCase {

    private static let scratch = DevServers.scratchDatabase(forTask: "t30safety")

    private func session(readOnly: Bool) -> MongoSession {
        MongoSession(
            target: MongoTarget(
                id: UUID(),
                name: readOnly ? "t30-ro" : "t30-rw",
                uri: DevServers.standalone,
                isReadOnly: readOnly
            )
        )
    }

    /// CONN-8 service layer: an aggregation whose pipeline writes must be refused on a
    /// read-only profile even when it is routed through the plain `aggregate` entry point.
    func testAggregateWithWriteStageIsBlockedOnReadOnlyProfile() async throws {
        let ro = session(readOnly: true)
        defer { Task { await ro.disconnect() } }
        let target = "t30_out_probe"

        for stage in [
            ["$out": target] as BSONDocument,
            ["$merge": ["into": target] as Document] as BSONDocument,
        ] {
            do {
                _ = try await ro.aggregate(
                    db: Self.scratch,
                    coll: "seed",
                    pipeline: [["$limit": 1], stage]
                )
                XCTFail("aggregate accepted a write stage on a read-only profile: \(stage)")
            } catch KalakiError.readOnlyProfile {
                // expected
            } catch {
                XCTFail("aggregate(\(stage)) failed with \(type(of: error)): \(error) — expected KalakiError.readOnlyProfile")
            }
        }
    }

    /// The two AGG-5 write entry points are also guarded.
    func testWritePipelineAndCreateViewAreBlockedOnReadOnlyProfile() async throws {
        let ro = session(readOnly: true)
        defer { Task { await ro.disconnect() } }

        do {
            _ = try await ro.runWritePipeline(
                db: Self.scratch,
                coll: "seed",
                pipeline: [["$out": "copy"]],
                destination: (database: Self.scratch, collection: "copy")
            )
            XCTFail("runWritePipeline was allowed on a read-only profile")
        } catch KalakiError.readOnlyProfile {}

        do {
            try await ro.createView(db: Self.scratch, name: "v", viewOn: "seed", pipeline: [])
            XCTFail("createView was allowed on a read-only profile")
        } catch KalakiError.readOnlyProfile {}
    }
}

// MARK: - Server-side permission denial (STATE-3 / CONN-8 second line of defence)

extension SafetyAuditTests {

    private func readerSession() -> MongoSession {
        MongoSession(
            target: MongoTarget(
                id: UUID(),
                name: "t30-reader",
                uri: DevServers.authReader,
                connectTimeoutMS: 5_000,
                socketTimeoutMS: 5_000
            )
        )
    }

    /// The `reader` server user is read-only on `shop`. A profile that is *not* flagged read-only
    /// in Kalaki therefore reaches the server and must come back as a classified
    /// ``KalakiError/permissionDenied`` — not a crash, not a silent no-op, not a raw driver error.
    func testServerReadOnlyUserProducesClassifiedPermissionDenied() async throws {
        let session = readerSession()
        defer { Task { await session.disconnect() } }
        try await session.connect()

        // Reads it is allowed to do still work (the `reader` user holds `read` on `shop`).
        _ = try await session.runQuery(QuerySpec(db: "shop", coll: "orders", filter: [:], limit: 1))

        func expectDenied(_ label: String, _ body: () async throws -> Void) async {
            do {
                try await body()
                XCTFail("\(label) succeeded as the read-only server user")
            } catch let error as KalakiError {
                guard case .permissionDenied = error else {
                    return XCTFail("\(label) classified as \(error) — expected permissionDenied")
                }
                XCTAssertFalse(error.isRetryable, "\(label): permission denied must not offer Retry")
                XCTAssertTrue(error.isAuthenticationProblem, "\(label): must read as an identity problem")
                XCTAssertFalse(
                    error.localizedDescription.isEmpty,
                    "\(label): permission denied surfaced without a message"
                )
            } catch {
                XCTFail("\(label) threw an unclassified \(type(of: error)): \(error)")
            }
        }

        await expectDenied("insert") {
            _ = try await session.insert(db: "shop", coll: "orders", documents: [["t30": true]])
        }
        await expectDenied("deleteMany") {
            _ = try await session.deleteMany(db: "shop", coll: "orders", filter: ["t30": true])
        }
        await expectDenied("createIndex") {
            try await session.createIndex(db: "shop", coll: "orders", keys: ["t30": 1])
        }
        await expectDenied("dropCollection") {
            try await session.dropCollection(db: "shop", coll: "orders")
        }
        await expectDenied("createCollection") {
            try await session.createCollection(db: "shop", name: "t30_denied")
        }
    }
}

extension SafetyAuditTests {

    /// A read the server user is not entitled to must also land as a classified
    /// ``KalakiError/permissionDenied`` — the reader user holds `read` on `shop` only.
    func testUnentitledReadIsClassifiedNotCrashed() async throws {
        let session = readerSession()
        defer { Task { await session.disconnect() } }
        try await session.connect()

        do {
            _ = try await session.runQuery(QuerySpec(db: "config", coll: "system.sessions", limit: 1))
            XCTFail("the reader user read a database it has no role on")
        } catch let error as KalakiError {
            guard case .permissionDenied = error else {
                return XCTFail("unentitled read classified as \(error) — expected permissionDenied")
            }
        }
    }
}

// MARK: - STATE-4 dialog variants

@MainActor
final class ConfirmVariantTests: XCTestCase {

    /// Every queued destructive request must still be answered by the user. Resolving one may
    /// never resolve the next one for them.
    func testQueuedDialogsAdvanceWithoutSelfCancelling() async {
        let center = ConfirmCenter()
        center.prodDelaySeconds = 0

        async let first = center.destructive(title: "One", message: "m", confirmLabel: "Drop One")
        await Task.yield()
        async let second = center.destructive(title: "Two", message: "m", confirmLabel: "Drop Two")
        await Task.yield()

        XCTAssertEqual(center.current?.title, "One")
        XCTAssertEqual(center.queuedCount, 1)

        center.resolve(.confirm)
        XCTAssertEqual(center.current?.title, "Two", "the queued dialog did not become current")
        XCTAssertEqual(center.queuedCount, 0)

        center.resolve(.cancel)
        XCTAssertNil(center.current)

        let results = await (first, second)
        XCTAssertTrue(results.0)
        XCTAssertFalse(results.1, "Cancel must return false")
    }

    /// STATE-4 gates are pure functions of the request, so the dialog view and the tests agree.
    func testTypeToConfirmAndProdGates() {
        let typed = ConfirmRequest(
            style: .destructive,
            title: "Drop database shop?",
            message: "m",
            confirmLabel: "Drop Database",
            typeToConfirm: "shop"
        ) { _ in }
        XCTAssertFalse(typed.confirmEnabled(typed: "", prodUnlocked: false))
        XCTAssertFalse(typed.confirmEnabled(typed: "sho", prodUnlocked: false))
        XCTAssertFalse(typed.confirmEnabled(typed: "SHOP", prodUnlocked: false))
        XCTAssertTrue(typed.confirmEnabled(typed: "shop", prodUnlocked: false))

        let prod = ConfirmRequest(
            style: .destructive,
            title: "Drop database shop?",
            message: "m",
            confirmLabel: "Drop Database",
            typeToConfirm: "shop",
            prodWeight: true
        ) { _ in }
        XCTAssertFalse(prod.confirmEnabled(typed: "shop", prodUnlocked: false), "PROD beat not enforced")
        XCTAssertFalse(prod.confirmEnabled(typed: "", prodUnlocked: true), "type gate not enforced")
        XCTAssertTrue(prod.confirmEnabled(typed: "shop", prodUnlocked: true))
    }

    /// Dismissing by any route is a Cancel, and a resolved request can never resolve twice.
    func testCancelIsAlwaysSafeAndResolvesOnce() async {
        let center = ConfirmCenter()
        async let answer = center.destructive(title: "Drop", message: "m", confirmLabel: "Drop It")
        await Task.yield()

        let request = center.current
        center.cancelCurrent()
        let confirmed = await answer
        XCTAssertFalse(confirmed)
        XCTAssertTrue(request?.isResolved ?? false)

        // A second resolution of the same request must be ignored rather than resuming the
        // continuation twice (which would trap).
        request?.finish(.confirm)
        center.cancelCurrent()
    }

    /// DBOV-5 / STATE-4: the drop-collection type-to-confirm threshold is a shared rule, so the
    /// sidebar and the overview cannot disagree about when typing is required.
    func testDropCollectionTypeToConfirmThreshold() {
        XCTAssertEqual(DatabaseOverviewModel.typeToConfirmThreshold, 10_000)
        XCTAssertEqual(
            DocumentEditMetrics.typeToConfirmThreshold,
            DatabaseOverviewModel.typeToConfirmThreshold,
            "bulk delete and drop collection must use the same threshold"
        )
    }
}

// MARK: - Live-count destructive dialogs (STATE-4 / CRUD-5)

@MainActor
final class DestructiveLiveCountTests: XCTestCase {

    /// The number in a live-count confirmation must be the number *now*. Another client writing
    /// between the sheet opening and the confirm has to move the count in the dialog, otherwise
    /// the user approves a delete whose size they were told wrong.
    func testDeleteManyCountIsRetakenAfterAnotherClientWrites() async throws {
        let harness = try await DocumentEditSelfTests.makeHarness(filter: "{ status: \"paid\" }")
        defer { Task { await harness.tearDown() } }

        let bulk = BulkDeleteModel(mutations: harness.mutations)
        bulk.refreshMatchCount(debounce: 0)
        try await waitUntil("the first live count") { bulk.match.count != nil }
        XCTAssertEqual(bulk.match.count, 2, "the seed has two paid orders")
        XCTAssertEqual(bulk.confirmLabel, "Delete 2 Documents")

        // A second client adds three more matches while the sheet sits open.
        _ = try await harness.control.insert(
            db: harness.database,
            coll: harness.collection,
            documents: (0..<3).map { index in ["status": "paid", "late": Int32(index)] }
        )

        let log = DocumentEditSelfTests.ConfirmLog()
        DocumentEditSelfTests.answer(harness.confirms, with: .confirm, log: log)
        let ran = await bulk.run(confirms: harness.confirms)
        XCTAssertTrue(ran, "the delete did not run — \(harness.toastText)")

        let request = try XCTUnwrap(log.last, "no confirmation was presented")
        XCTAssertEqual(
            request.confirmLabel,
            "Delete 5 Documents",
            "the dialog quoted a stale count after another client wrote"
        )
        let remaining = try await harness.control.countDocuments(
            db: harness.database,
            coll: harness.collection,
            filter: ["status": "paid"],
            timeoutMS: 5_000
        )
        XCTAssertEqual(remaining.value, 0, "the delete left matching documents behind")
    }

    // MARK: - STATE-4: the confirm button names its object

    func testDropLabelNamesTheObject() {
        XCTAssertEqual(ConfirmRequest.dropLabel("orders"), "Drop \u{201C}orders\u{201D}")
        XCTAssertEqual(ConfirmRequest.dropLabel("shop"), "Drop \u{201C}shop\u{201D}")
        XCTAssertEqual(
            ConfirmRequest.dropLabel("status_1_placedAt_-1"),
            "Drop \u{201C}status_1_placedAt_-1\u{201D}",
            "a 20-character index name still fits and must not be truncated"
        )
    }

    /// A pathological identifier cannot be allowed to stretch the button past the dialog; the
    /// full name stays in the title, the message and the type-to-confirm field.
    func testDropLabelTruncatesPathologicalNames() {
        let long = "customer_id_1_created_at_-1_status_1_region_1"
        let label = ConfirmRequest.dropLabel(long)
        XCTAssertLessThanOrEqual(ConfirmRequest.truncatedObjectName(long).count, 22)
        XCTAssertTrue(label.contains("\u{2026}"), "expected a middle ellipsis, got \(label)")
        XCTAssertTrue(label.hasPrefix("Drop \u{201C}customer_id"), label)
        XCTAssertTrue(label.hasSuffix(long.suffix(7) + "\u{201D}"), label)
        // Short names are never touched.
        XCTAssertEqual(ConfirmRequest.truncatedObjectName("orders"), "orders")
    }

    /// The strongest gate must be present exactly when the count is unknown — an uncountable
    /// collection is the likeliest to be enormous.
    func testUnknownMatchCountStillDemandsTheTypedName() {
        XCTAssertEqual(BulkDeleteModel.typeToConfirm(collection: "orders", count: nil), "orders")
        XCTAssertNil(BulkDeleteModel.typeToConfirm(collection: "orders", count: 10))
    }

    private func waitUntil(
        _ label: String,
        seconds: Double = 20,
        _ condition: () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return XCTFail("timed out waiting for \(label)") }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }
}
