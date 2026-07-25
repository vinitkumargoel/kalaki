import Foundation
import MongoKitten
import XCTest

@testable import KalkiKit

/// The database profiler — command construction, `system.profile` decoding, the derived scan
/// efficiency, the missing-collection case, and read-only enforcement.
///
/// The `system.profile` fixtures are **real documents**, captured from the live dev standalone
/// after `db.setProfilingLevel(2)` while an unindexed `find` and an `_id` update ran. They keep
/// the fields Kalki ignores (`locks`, `execStats`, `flowControl`) because a decoder that only
/// works on a trimmed document is not a decoder that works.
final class MongoProfilerTests: XCTestCase {

    // MARK: - Captured entries (live standalone, MongoDB 8, 2026-07-24)

    private static let collectionScanEntry = """
    {
      "op": "query",
      "ns": "kalki_capture2.w",
      "command": {
        "find": "w",
        "filter": { "v": 199 },
        "$db": "kalki_capture2"
      },
      "keysExamined": 0,
      "docsExamined": 200,
      "nBatches": 1,
      "cursorExhausted": true,
      "numYield": 0,
      "nreturned": 1,
      "queryHash": "112F1C95",
      "planCacheKey": "112F1C95",
      "queryFramework": "classic",
      "locks": { "Global": { "acquireCount": { "r": 1 } } },
      "flowControl": {},
      "responseLength": 129,
      "protocol": "op_msg",
      "millis": 4,
      "planSummary": "COLLSCAN",
      "planningTimeMicros": 63,
      "execStats": { "stage": "COLLSCAN", "nReturned": 1, "docsExamined": 200 },
      "ts": { "$date": "2026-07-24T19:54:51.911Z" },
      "client": "127.0.0.1",
      "appName": "mongosh 2.9.2",
      "allUsers": [],
      "user": ""
    }
    """

    private static let indexedUpdateEntry = """
    {
      "op": "update",
      "ns": "kalki_capture2.w",
      "command": { "q": { "_id": 1 }, "u": { "$set": { "v": 999 } }, "multi": false, "upsert": false },
      "keysExamined": 1,
      "docsExamined": 1,
      "nMatched": 1,
      "nModified": 1,
      "nUpserted": 0,
      "keysInserted": 0,
      "keysDeleted": 0,
      "numYield": 0,
      "locks": { "Global": { "acquireCount": { "w": 1 } } },
      "flowControl": { "acquireCount": 1 },
      "millis": 0,
      "planSummary": "IDHACK",
      "planningTimeMicros": 38,
      "execStats": { "stage": "UPDATE", "nReturned": 0 },
      "ts": { "$date": "2026-07-24T19:54:47.957Z" },
      "client": "127.0.0.1",
      "appName": "mongosh 2.9.2",
      "allUsers": [],
      "user": ""
    }
    """

    private func entry(_ json: String) throws -> ProfilerEntry {
        let document = try BSONBridge.parseRelaxed(json)
        return try XCTUnwrap(ProfilerEntry(document: document), "the captured entry did not decode")
    }

    // MARK: - Entry decoding

    func testDecodesACapturedCollectionScan() throws {
        let entry = try entry(Self.collectionScanEntry)
        XCTAssertEqual(entry.op, "query")
        XCTAssertEqual(entry.ns, "kalki_capture2.w")
        XCTAssertEqual(entry.collection, "w")
        XCTAssertEqual(entry.millis, 4)
        XCTAssertEqual(entry.planSummary, "COLLSCAN")
        XCTAssertEqual(entry.docsExamined, 200)
        XCTAssertEqual(entry.keysExamined, 0)
        XCTAssertEqual(entry.nreturned, 1)
        XCTAssertEqual(entry.client, "127.0.0.1")
        XCTAssertEqual(entry.appName, "mongosh 2.9.2")
        XCTAssertEqual(entry.user, "")
        XCTAssertEqual(entry.command.string(atPath: "find"), "w")
        XCTAssertEqual(entry.command.int64(atPath: "filter.v"), 199)
        XCTAssertEqual(entry.ts.timeIntervalSince1970, 1_784_922_891.911, accuracy: 0.002)
    }

    /// A write has no `nreturned`; the server writes `nMatched` instead. Reading only the first
    /// name would report every update as "returned nothing", which reads as the worst possible
    /// efficiency for the most efficient plan there is.
    func testDecodesACapturedUpdateThroughItsFieldAliases() throws {
        let entry = try entry(Self.indexedUpdateEntry)
        XCTAssertEqual(entry.op, "update")
        XCTAssertEqual(entry.planSummary, "IDHACK")
        XCTAssertEqual(entry.nreturned, 1, "nMatched stands in for nreturned on a write")
        XCTAssertEqual(entry.keysExamined, 1)
        XCTAssertEqual(entry.docsExamined, 1)
        XCTAssertEqual(entry.efficiency.verdict, .ideal)
        XCTAssertFalse(entry.efficiency.isCollectionScan)
        XCTAssertEqual(entry.command.int64(atPath: "q._id"), 1)
    }

    func testDecodesPre30FieldNames() throws {
        // Servers before 3.0 wrote `nscanned` (keys) and `nscannedObjects` (documents).
        let entry = try XCTUnwrap(
            ProfilerEntry(document: [
                "ts": Date(timeIntervalSince1970: 1_700_000_000),
                "op": "query",
                "ns": "old.things",
                "millis": 12,
                "nscanned": 40,
                "nscannedObjects": 30,
                "nreturned": 2,
            ])
        )
        XCTAssertEqual(entry.keysExamined, 40)
        XCTAssertEqual(entry.docsExamined, 30)
    }

    func testDecodesUserNamesArray() throws {
        let entry = try XCTUnwrap(
            ProfilerEntry(document: [
                "ts": Date(timeIntervalSince1970: 1_700_000_000),
                "op": "command",
                "ns": "shop.orders",
                "userNames": Document.array([["user": "app_rw", "db": "admin"] as Document]),
            ])
        )
        XCTAssertEqual(entry.user, "app_rw")
    }

    func testRejectsDocumentsWithNoTimestamp() {
        XCTAssertNil(ProfilerEntry(document: ["op": "query", "ns": "shop.orders"]))
        XCTAssertNil(ProfilerEntry(document: [:]))
    }

    func testIdentityDistinguishesTwoEntriesInTheSameMillisecond() throws {
        let first = try entry(Self.collectionScanEntry)
        var second = first
        second.ns = "kalki_capture2.other"
        XCTAssertNotEqual(first.id, second.id)
    }

    // MARK: - Efficiency

    func testEfficiencyThresholds() {
        // ratio 1 — every document read was returned.
        XCTAssertEqual(ScanEfficiency(docsExamined: 50, keysExamined: 50, returned: 50).verdict, .ideal)
        // ratio 5 — some over-read.
        XCTAssertEqual(ScanEfficiency(docsExamined: 50, keysExamined: 50, returned: 10).verdict, .acceptable)
        // ratio 50.
        XCTAssertEqual(ScanEfficiency(docsExamined: 500, keysExamined: 0, returned: 10).verdict, .wasteful)
        // ratio 200 — the shape an index would fix.
        XCTAssertEqual(ScanEfficiency(docsExamined: 200, keysExamined: 0, returned: 1).verdict, .severe)
        // Nothing examined at all is not a judgement.
        XCTAssertEqual(ScanEfficiency(docsExamined: 0, keysExamined: 0, returned: 0).verdict, .unknown)
        XCTAssertNil(ScanEfficiency(docsExamined: 0, keysExamined: 0, returned: 0).documentsPerReturn)
    }

    /// The worst case there is: a scan that returned nothing. Dividing by zero and calling it
    /// "unknown" would hide exactly the query the user opened the profiler to find.
    func testAScanThatReturnedNothingIsSevere() {
        let efficiency = ScanEfficiency(docsExamined: 50_000, keysExamined: 0, returned: 0)
        XCTAssertEqual(efficiency.documentsPerReturn, 50_000)
        XCTAssertEqual(efficiency.verdict, .severe)
        XCTAssertTrue(efficiency.isCollectionScan)
        XCTAssertEqual(efficiency.summary, "50000 examined → 0 returned (50000×)")
    }

    func testTheWorseOfTheTwoRatiosDecides() {
        // An index that reads 5 000 keys to return 10 documents is inefficient even though the
        // documents-examined ratio looks perfect.
        let efficiency = ScanEfficiency(docsExamined: 10, keysExamined: 5_000, returned: 10)
        XCTAssertEqual(efficiency.documentsPerReturn, 1)
        XCTAssertEqual(efficiency.keysPerReturn, 500)
        XCTAssertEqual(efficiency.verdict, .severe)
        XCTAssertFalse(efficiency.isCollectionScan, "keys were read, so an index was used")
    }

    func testCollectionScanDetection() {
        XCTAssertTrue(ScanEfficiency(docsExamined: 1, keysExamined: 0, returned: 1).isCollectionScan)
        XCTAssertFalse(ScanEfficiency(docsExamined: 1, keysExamined: 1, returned: 1).isCollectionScan)
        XCTAssertFalse(ScanEfficiency(docsExamined: 0, keysExamined: 0, returned: 0).isCollectionScan)
    }

    func testNegativeCountersAreClamped() {
        let efficiency = ScanEfficiency(docsExamined: -5, keysExamined: -1, returned: -2)
        XCTAssertEqual(efficiency.docsExamined, 0)
        XCTAssertEqual(efficiency.keysExamined, 0)
        XCTAssertEqual(efficiency.returned, 0)
        XCTAssertEqual(efficiency.verdict, .unknown)
    }

    // MARK: - Status

    func testStatusDecodesTheServerReply() {
        // The exact reply `db.getProfilingStatus()` produced on the dev standalone at level 2.
        let status = ProfilingStatus(
            database: "shop",
            reply: ["was": 2, "slowms": 100, "sampleRate": 1, "ok": 1]
        )
        XCTAssertEqual(status.level, .all)
        XCTAssertEqual(status.slowMS, 100)
        XCTAssertEqual(status.sampleRate, 1)
        XCTAssertTrue(status.isRecording)
        XCTAssertEqual(status.summary, "All operations")
    }

    func testStatusSummaryExplainsTheSlowThresholdAndSampling() {
        let sampled = ProfilingStatus(
            database: "shop",
            reply: ["was": 1, "slowms": 250, "sampleRate": 0.42, "ok": 1]
        )
        XCTAssertEqual(sampled.level, .slow)
        XCTAssertEqual(sampled.summary, "Slow operations only · over 250 ms · 42% sampled")

        let off = ProfilingStatus(database: "shop", reply: ["was": 0, "slowms": 100, "ok": 1])
        XCTAssertEqual(off.level, .off)
        XCTAssertFalse(off.isRecording)
        XCTAssertEqual(off.summary, "Off")
        XCTAssertEqual(off.sampleRate, 1, "a server with no sampleRate means everything")
    }

    func testAnUnknownLevelDegradesToOff() {
        // Defensive: a level Kalki does not know must never be reported as "recording".
        let status = ProfilingStatus(database: "shop", reply: ["was": 7, "slowms": 100, "ok": 1])
        XCTAssertEqual(status.level, .off)
    }

    // MARK: - Command construction

    func testReadStatusUsesMinusOne() {
        XCTAssertEqual(ProfilerCommands.readStatus.int64(atPath: "profile"), -1)
        XCTAssertEqual(ProfilerCommands.readStatus.count, 1, "reading the level must change nothing")
    }

    /// `slowms` and `sampleRate` are server-wide. Sending them unasked would re-assert settings
    /// the user never touched, on every database they visit.
    func testSetLevelOnlySendsWhatTheCallerAskedFor() {
        let bare = ProfilerCommands.setLevel(.all, slowMS: nil, sampleRate: nil)
        XCTAssertEqual(bare.int64(atPath: "profile"), 2)
        XCTAssertEqual(bare.count, 1)
        XCTAssertNil(bare["slowms"])
        XCTAssertNil(bare["sampleRate"])

        let full = ProfilerCommands.setLevel(.slow, slowMS: 250, sampleRate: 0.5)
        XCTAssertEqual(full.int64(atPath: "profile"), 1)
        XCTAssertEqual(full.int64(atPath: "slowms"), 250)
        XCTAssertEqual(full.double(atPath: "sampleRate"), 0.5)

        XCTAssertEqual(ProfilerCommands.setLevel(.off, slowMS: nil, sampleRate: nil).int64(atPath: "profile"), 0)
    }

    func testEntriesReadsSystemProfileNewestFirst() throws {
        let command = ProfilerCommands.entries(database: "shop", filter: nil, limit: 25)
        XCTAssertEqual(command.string(atPath: "find"), "system.profile")
        XCTAssertEqual(command.int64(atPath: "limit"), 25)
        XCTAssertEqual(command.int64(atPath: "batchSize"), 25)
        // $natural, not ts: system.profile is capped, so reverse insertion order is free and a
        // `ts` sort would be an unindexed in-memory sort of the whole collection.
        let sort = try XCTUnwrap(command["sort"] as? Document)
        XCTAssertEqual(sort.int64(atPath: "$natural"), -1)
        XCTAssertNil(sort["ts"])
    }

    func testEntriesExcludeKalkisOwnReads() throws {
        let filter = try XCTUnwrap(
            ProfilerCommands.entries(database: "shop", filter: nil, limit: 10)["filter"] as? Document
        )
        XCTAssertEqual(filter.string(atPath: "ns.$ne"), "shop.system.profile")
    }

    func testAUserFilterIsAndedWithTheExclusion() throws {
        let command = ProfilerCommands.entries(
            database: "shop",
            filter: ["millis": ["$gt": 100] as Document],
            limit: 10
        )
        let filter = try XCTUnwrap(command["filter"] as? Document)
        let clauses = try XCTUnwrap(filter["$and"] as? Document).values.compactMap { $0 as? Document }
        XCTAssertEqual(clauses.count, 2)
        XCTAssertEqual(clauses[0].int64(atPath: "millis.$gt"), 100)
        XCTAssertEqual(clauses[1].string(atPath: "ns.$ne"), "shop.system.profile")

        // An empty filter must not produce a pointless `$and`.
        let empty = ProfilerCommands.effectiveFilter(database: "shop", userFilter: [:])
        XCTAssertNil(empty["$and"])
    }

    func testLimitIsAlwaysPositive() {
        XCTAssertEqual(ProfilerCommands.entries(database: "shop", filter: nil, limit: 0).int64(atPath: "limit"), 1)
        XCTAssertEqual(ProfilerCommands.entries(database: "shop", filter: nil, limit: -3).int64(atPath: "limit"), 1)
    }

    func testMissingProfileCollectionIsRecognised() {
        XCTAssertTrue(ProfilerCommands.isMissingProfileCollection(.server(code: 26, message: "ns not found")))
        XCTAssertTrue(ProfilerCommands.isMissingProfileCollection(.server(code: nil, message: "ns not found")))
        XCTAssertFalse(ProfilerCommands.isMissingProfileCollection(.server(code: 13, message: "unauthorized")))
        XCTAssertFalse(ProfilerCommands.isMissingProfileCollection(.permissionDenied("no privilege")))
        XCTAssertFalse(ProfilerCommands.isMissingProfileCollection(.timeout))
    }

    // MARK: - Read-only enforcement (CONN-8)

    /// Turning the profiler on is a write to server configuration that outlives the app, so it is
    /// blocked before a connection is even attempted. Reading the level is not.
    func testSetProfilingLevelIsBlockedOnAReadOnlyProfile() async {
        let session = MongoSession(
            target: MongoTarget(
                name: "read-only",
                uri: DevServers.standalone,
                isReadOnly: true,
                defaultDatabase: "admin"
            )
        )
        for level in ProfilingStatus.Level.allCases {
            do {
                _ = try await session.setProfilingLevel(db: "shop", level: level, slowMS: 50)
                XCTFail("a read-only profile set the profiler to \(level)")
            } catch let error as KalkiError {
                XCTAssertEqual(error, .readOnlyProfile)
            } catch {
                XCTFail("unexpected error: \(error)")
            }
        }
        await session.disconnect()
    }

    // MARK: - Live

    /// The registered self-tests, run for real against the seeded standalone: enable profiling on
    /// a scratch database, run an unindexed query, read the entry back, restore the level.
    func testLiveProfilerSelfTests() async throws {
        let cases = MongoSelfTests.cases.filter { $0.name.hasPrefix("profiler-") }
        XCTAssertEqual(cases.count, 3, "the profiler self-tests are not registered")
        for testCase in cases {
            do {
                try await testCase.run()
            } catch {
                XCTFail("\(testCase.id): \(error)")
            }
        }
    }
}
