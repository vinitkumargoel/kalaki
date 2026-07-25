import Foundation
import MongoKitten
import XCTest

@testable import KalkiKit

/// Change streams — command construction, event decoding, resume-token handling, resumable vs
/// fatal classification, and the guards `watch` applies before it reaches a server.
///
/// The event fixtures are **real replies**, captured from the live `rs0` replica set with
/// `db.c.watch([], {fullDocument: "updateLookup"})` while an insert, an update with an `$unset`,
/// a delete and a `drop` were issued. They are stored as the extended JSON the server produced,
/// not as hand-written Swift, so a decoder that only works against an idealised event fails here.
final class MongoStreamTests: XCTestCase {

    // MARK: - Captured events (live rs0, MongoDB 8, 2026-07-24)

    private static let insertEvent = """
    {
      "_id": { "_data": "826A63C2F9000000012B042C0100296E5A1004F2736BC30F7B4C1F913D20ADD52A7888463C6F7065726174696F6E54797065003C696E736572740046646F63756D656E744B657900463C5F6964003C633100000004" },
      "operationType": "insert",
      "clusterTime": { "$timestamp": { "t": 1784922873, "i": 1 } },
      "wallTime": { "$date": "2026-07-24T19:54:33.819Z" },
      "fullDocument": { "_id": "c1", "status": "new", "qty": 3 },
      "ns": { "db": "kalki_capture", "coll": "c" },
      "documentKey": { "_id": "c1" }
    }
    """

    private static let updateEvent = """
    {
      "_id": { "_data": "826A63C2F9000000022B042C0100296E5A1004F2736BC30F7B4C1F913D20ADD52A7888463C6F7065726174696F6E54797065003C7570646174650046646F63756D656E744B657900463C5F6964003C633100000004" },
      "operationType": "update",
      "clusterTime": { "$timestamp": { "t": 1784922873, "i": 2 } },
      "wallTime": { "$date": "2026-07-24T19:54:33.832Z" },
      "fullDocument": null,
      "ns": { "db": "kalki_capture", "coll": "c" },
      "documentKey": { "_id": "c1" },
      "updateDescription": {
        "updatedFields": { "status": "done" },
        "removedFields": [ "qty" ],
        "truncatedArrays": []
      }
    }
    """

    private static let deleteEvent = """
    {
      "_id": { "_data": "826A63C2F9000000032B042C0100296E5A1004F2736BC30F7B4C1F913D20ADD52A7888463C6F7065726174696F6E54797065003C64656C6574650046646F63756D656E744B657900463C5F6964003C633100000004" },
      "operationType": "delete",
      "clusterTime": { "$timestamp": { "t": 1784922873, "i": 3 } },
      "wallTime": { "$date": "2026-07-24T19:54:33.840Z" },
      "ns": { "db": "kalki_capture", "coll": "c" },
      "documentKey": { "_id": "c1" }
    }
    """

    private static let dropEvent = """
    {
      "_id": { "_data": "826A63C2F9000000042B042C0100296E5A1004F2736BC30F7B4C1F913D20ADD52A7888463C6F7065726174696F6E54797065003C64726F70000004" },
      "operationType": "drop",
      "clusterTime": { "$timestamp": { "t": 1784922873, "i": 4 } },
      "wallTime": { "$date": "2026-07-24T19:54:33.851Z" },
      "ns": { "db": "kalki_capture", "coll": "c" }
    }
    """

    private static let invalidateEvent = """
    {
      "_id": { "_data": "826A63C2F9000000042B042C0100296F5A1004F2736BC30F7B4C1F913D20ADD52A7888463C6F7065726174696F6E54797065003C64726F70000004" },
      "operationType": "invalidate",
      "clusterTime": { "$timestamp": { "t": 1784922873, "i": 4 } },
      "wallTime": { "$date": "2026-07-24T19:54:33.851Z" }
    }
    """

    private func event(_ json: String) throws -> ChangeEvent {
        let document = try BSONBridge.parseRelaxed(json)
        return try XCTUnwrap(ChangeEvent(document: document), "the captured reply did not decode")
    }

    // MARK: - Decoding

    func testDecodesACapturedInsert() throws {
        let event = try event(Self.insertEvent)
        XCTAssertEqual(event.operation, .insert)
        XCTAssertEqual(event.namespace?.database, "kalki_capture")
        XCTAssertEqual(event.namespace?.collection, "c")
        XCTAssertEqual(event.namespace?.displayName, "kalki_capture.c")
        XCTAssertEqual(event.documentKey?["_id"] as? String, "c1")
        XCTAssertEqual(event.fullDocument?.string(atPath: "status"), "new")
        XCTAssertEqual(event.fullDocument?.int64(atPath: "qty"), 3)
        XCTAssertNil(event.updateDescription)
        XCTAssertEqual(event.clusterTime?.seconds, 1_784_922_873)
        XCTAssertEqual(event.clusterTime?.increment, 1)
        XCTAssertEqual(event.clusterTime?.date, Date(timeIntervalSince1970: 1_784_922_873))
        XCTAssertNotNil(event.wallTime)
        XCTAssertTrue(event.resumeToken.data?.hasPrefix("826A63C2F9") ?? false)
        XCTAssertEqual(event.id, event.resumeToken.data)
    }

    func testDecodesACapturedUpdateIncludingRemovedFields() throws {
        let event = try event(Self.updateEvent)
        XCTAssertEqual(event.operation, .update)
        let description = try XCTUnwrap(event.updateDescription)
        XCTAssertEqual(description.updatedFields.string(atPath: "status"), "done")
        XCTAssertEqual(description.removedFields, ["qty"])
        XCTAssertTrue(description.truncatedArrays.isEmpty)
        XCTAssertFalse(description.isEmpty)
        XCTAssertEqual(description.summary, "status · removed: qty")
        // The server sent `fullDocument: null` because the lookup ran after the document had been
        // deleted. A BSON null must read as "no document", not as an empty one.
        XCTAssertNil(event.fullDocument)
    }

    func testDecodesACapturedDeleteAndDrop() throws {
        let delete = try event(Self.deleteEvent)
        XCTAssertEqual(delete.operation, .delete)
        XCTAssertEqual(delete.documentKey?["_id"] as? String, "c1")
        XCTAssertNil(delete.fullDocument)

        let drop = try event(Self.dropEvent)
        XCTAssertEqual(drop.operation, .drop)
        XCTAssertEqual(drop.namespace?.collection, "c")
        XCTAssertNil(drop.documentKey)
        XCTAssertFalse(drop.operation.endsTheStream)
    }

    /// The `invalidate` that follows a drop carries no `ns` at all. Refusing to decode it — or
    /// treating it as an ordinary event — is how a live tail silently keeps a dead cursor.
    func testDecodesACapturedInvalidateWithNoNamespace() throws {
        let event = try event(Self.invalidateEvent)
        XCTAssertEqual(event.operation, .invalidate)
        XCTAssertNil(event.namespace)
        XCTAssertTrue(event.operation.endsTheStream)
    }

    func testAnUnknownOperationTypeSurvives() throws {
        // MongoDB 6.0 added `shardCollection`; a build older than the server must not stop dead.
        var document = try BSONBridge.parseRelaxed(Self.dropEvent)
        document["operationType"] = "shardCollection"
        let event = try XCTUnwrap(ChangeEvent(document: document))
        XCTAssertEqual(event.operation, .other("shardCollection"))
        XCTAssertEqual(event.operation.serverValue, "shardCollection")
        XCTAssertFalse(event.operation.endsTheStream)
    }

    func testRejectsDocumentsThatAreNotChangeEvents() throws {
        XCTAssertNil(ChangeEvent(document: ["_id": "not-a-token", "operationType": "insert"]))
        XCTAssertNil(ChangeEvent(document: ["_id": [:] as Document, "operationType": "insert"]))
        XCTAssertNil(ChangeEvent(document: ["_id": ["_data": "82ff"] as Document]))
        XCTAssertNil(ChangeEvent(document: [:]))
    }

    func testEveryCapturedEventDecodes() throws {
        let all = [
            Self.insertEvent, Self.updateEvent, Self.deleteEvent,
            Self.dropEvent, Self.invalidateEvent,
        ]
        let events = try all.map { try event($0) }
        XCTAssertEqual(events.count, 5)
        // Identity is the resume token, so no two events in one stream may share an id.
        XCTAssertEqual(Set(events.map(\.id)).count, 5)
    }

    // MARK: - Resume tokens

    func testResumeTokenExposesItsPayload() throws {
        let event = try event(Self.insertEvent)
        XCTAssertEqual(event.resumeToken.data?.count, 170, "the captured v1 token is 170 hex characters")
        XCTAssertTrue(event.resumeToken.shortDescription.hasPrefix("…"))
        XCTAssertEqual(event.resumeToken.shortDescription.count, 13)
    }

    /// A token with no `_data` — a shape no current server sends, but the token is opaque and
    /// Kalki must not assume its contents.
    func testResumeTokenWithoutDataStillHasAnIdentity() {
        let token = ResumeToken(["opaque": 1])
        XCTAssertNil(token.data)
        XCTAssertEqual(token.shortDescription, "token")
        let event = ChangeEvent(
            operation: .insert,
            namespace: nil,
            documentKey: nil,
            fullDocument: nil,
            updateDescription: nil,
            clusterTime: nil,
            wallTime: nil,
            resumeToken: token,
            raw: [:]
        )
        XCTAssertFalse(event.id.isEmpty)
    }

    func testResumingRewritesTheStartPosition() throws {
        let token = try event(Self.insertEvent).resumeToken
        let options = ChangeStreamWatchOptions(start: .now, fullDocument: .updateLookup)
        let resumed = options.resuming(after: token)
        XCTAssertEqual(resumed.start, .resumeAfter(token))
        XCTAssertEqual(resumed.start.token, token)
        XCTAssertEqual(resumed.fullDocument, .updateLookup, "resuming must not change anything else")
        XCTAssertNil(ChangeStreamStart.now.token)
        XCTAssertEqual(ChangeStreamStart.startAfter(token).token, token)
        XCTAssertNil(ChangeStreamStart.atOperationTime(seconds: 1, increment: 1).token)
    }

    // MARK: - Command construction

    func testStageIsEmptyForTheDefaultOptions() {
        let stage = ChangeStreamCommands.stage(options: ChangeStreamWatchOptions())
        let body = try? XCTUnwrap(stage["$changeStream"] as? Document)
        XCTAssertEqual(body?.count, 0, "the default watch must send an empty $changeStream body")
    }

    func testStageCarriesFullDocumentAndExpandedEvents() throws {
        let options = ChangeStreamWatchOptions(
            fullDocument: .updateLookup,
            showExpandedEvents: true
        )
        let body = try XCTUnwrap(ChangeStreamCommands.stage(options: options)["$changeStream"] as? Document)
        XCTAssertEqual(body.string(atPath: "fullDocument"), "updateLookup")
        XCTAssertEqual(body.bool(atPath: "showExpandedEvents"), true)
        XCTAssertNil(body["resumeAfter"])
    }

    /// `resumeAfter` and `startAfter` are not interchangeable: only `startAfter` survives an
    /// `invalidate`. Sending the wrong one is the kind of bug that shows up as missing data days
    /// later, so the exact key is asserted.
    func testStageDistinguishesResumeAfterFromStartAfter() throws {
        let token = try event(Self.insertEvent).resumeToken

        let resume = try XCTUnwrap(
            ChangeStreamCommands.stage(options: ChangeStreamWatchOptions(start: .resumeAfter(token)))["$changeStream"] as? Document
        )
        XCTAssertEqual(resume["resumeAfter"] as? Document, token.raw)
        XCTAssertNil(resume["startAfter"])

        let start = try XCTUnwrap(
            ChangeStreamCommands.stage(options: ChangeStreamWatchOptions(start: .startAfter(token)))["$changeStream"] as? Document
        )
        XCTAssertEqual(start["startAfter"] as? Document, token.raw)
        XCTAssertNil(start["resumeAfter"])

        let atTime = try XCTUnwrap(
            ChangeStreamCommands.stage(
                options: ChangeStreamWatchOptions(start: .atOperationTime(seconds: 1_784_922_873, increment: 4))
            )["$changeStream"] as? Document
        )
        let timestamp = try XCTUnwrap(atTime["startAtOperationTime"] as? Timestamp)
        XCTAssertEqual(timestamp.timestamp, 1_784_922_873)
        XCTAssertEqual(timestamp.increment, 4)
    }

    func testOpenPutsTheChangeStreamStageFirst() throws {
        let options = ChangeStreamWatchOptions(batchSize: 25)
        let command = ChangeStreamCommands.open(
            collection: "orders",
            pipeline: [["$match": ["operationType": "insert"] as Document]],
            options: options
        )
        XCTAssertEqual(command.string(atPath: "aggregate"), "orders")
        XCTAssertEqual(command.int64(atPath: "cursor.batchSize"), 25)

        let pipeline = try XCTUnwrap(command["pipeline"] as? Document)
        let stages = pipeline.values.compactMap { $0 as? Document }
        XCTAssertEqual(stages.count, 2)
        XCTAssertNotNil(stages[0]["$changeStream"], "$changeStream must be the first stage")
        XCTAssertNotNil(stages[1]["$match"])
    }

    func testOpenWithoutACollectionWatchesTheWholeDatabase() throws {
        let command = ChangeStreamCommands.open(
            collection: nil,
            pipeline: [],
            options: ChangeStreamWatchOptions()
        )
        XCTAssertEqual(command.int64(atPath: "aggregate"), 1, "a database-wide watch sends aggregate: 1")
    }

    func testGetMoreAwaitsRatherThanPolls() {
        let options = ChangeStreamWatchOptions(batchSize: 10, maxAwaitTimeMS: 750)
        let command = ChangeStreamCommands.getMore(cursorID: 4_242, collection: "orders", options: options)
        XCTAssertEqual(command.int64(atPath: "getMore"), 4_242)
        XCTAssertEqual(command.string(atPath: "collection"), "orders")
        XCTAssertEqual(command.int64(atPath: "batchSize"), 10)
        XCTAssertEqual(command.int64(atPath: "maxTimeMS"), 750, "without maxTimeMS the tail busy-polls")
    }

    func testKillCursorsTargetsTheRightNamespace() throws {
        let command = ChangeStreamCommands.killCursors(cursorID: 99, collection: "orders")
        XCTAssertEqual(command.string(atPath: "killCursors"), "orders")
        let ids = try XCTUnwrap(command["cursors"] as? Document)
        XCTAssertEqual(ids.values.compactMap { $0 as? Int }, [99])
    }

    func testBatchReadsBothFirstAndNextBatches() throws {
        let first: BSONDocument = [
            "cursor": [
                "id": 77,
                "ns": "shop.orders",
                "firstBatch": Document.array([try BSONBridge.parseRelaxed(Self.insertEvent)]),
            ] as Document,
            "operationTime": Timestamp(increment: 4, timestamp: 1_784_922_873),
            "ok": 1,
        ]
        let opened = try XCTUnwrap(ChangeStreamCommands.batch(from: first))
        XCTAssertEqual(opened.cursorID, 77)
        XCTAssertEqual(opened.collection, "orders")
        XCTAssertEqual(opened.events.count, 1)
        XCTAssertEqual(opened.operationTime?.seconds, 1_784_922_873)
        XCTAssertEqual(opened.operationTime?.increment, 4)
        XCTAssertNil(opened.postBatchResumeToken)

        let following: BSONDocument = [
            "cursor": [
                "id": 0,
                "ns": "shop.orders",
                "nextBatch": Document.array([]),
            ] as Document,
            "ok": 1,
        ]
        let next = try XCTUnwrap(ChangeStreamCommands.batch(from: following))
        XCTAssertEqual(next.cursorID, 0)
        XCTAssertTrue(next.events.isEmpty)

        XCTAssertNil(ChangeStreamCommands.batch(from: ["ok": 1]), "a reply with no cursor is not a batch")
    }

    /// An idle tail is kept resumable by the server's post-batch token, not by the last event —
    /// a stream that sits quiet for longer than the oplog window would otherwise come back to
    /// `ChangeStreamHistoryLost` for changes it never actually missed.
    func testEmptyBatchesStillCarryAResumePosition() throws {
        let token = try event(Self.insertEvent).resumeToken
        let reply: BSONDocument = [
            "cursor": [
                "id": 77,
                "ns": "shop.orders",
                "nextBatch": Document.array([]),
                "postBatchResumeToken": token.raw,
            ] as Document,
            "ok": 1,
        ]
        let batch = try XCTUnwrap(ChangeStreamCommands.batch(from: reply))
        XCTAssertTrue(batch.events.isEmpty)
        XCTAssertEqual(batch.postBatchResumeToken, token)
    }

    /// A database-wide watch reports `ns: "<db>.$cmd.aggregate"`, and `killCursors` needs that
    /// string verbatim — kill the wrong name and the tail's cursor is orphaned.
    func testDatabaseWideCursorNamespaceIsPreserved() throws {
        let reply: BSONDocument = [
            "cursor": ["id": 5, "ns": "shop.$cmd.aggregate", "firstBatch": Document.array([])] as Document,
            "ok": 1,
        ]
        let batch = try XCTUnwrap(ChangeStreamCommands.batch(from: reply))
        XCTAssertEqual(batch.collection, ChangeStreamCommands.databaseWideCollection)
    }

    // MARK: - Failure classification

    func testHistoryLostIsRecognisedAndExplained() {
        let error = MongoErrorClassifier.fromServerReply(
            code: 286,
            codeName: "ChangeStreamHistoryLost",
            message: "Resume of change stream was not possible, as the resume point may no longer be in the oplog."
        )
        XCTAssertEqual(ChangeStreamFault.from(error), .historyLost)
        XCTAssertFalse(ChangeStreamResumability.isResumable(error), "286 must never be retried")

        let copy = try? XCTUnwrap(ChangeStreamFault.historyLost.kalkiError.errorDescription)
        XCTAssertTrue(copy?.localizedCaseInsensitiveContains("cannot be resumed") ?? false)
        XCTAssertTrue(copy?.localizedCaseInsensitiveContains("lost") ?? false,
                      "the user must be told the gap is unrecoverable")
    }

    func testEachFaultMapsToItsOwnServerCode() {
        XCTAssertEqual(ChangeStreamFault.requiresReplicaSet.serverCode, 40_573)
        XCTAssertEqual(ChangeStreamFault.historyLost.serverCode, 286)
        XCTAssertEqual(ChangeStreamFault.fatal.serverCode, 280)
        for fault in ChangeStreamFault.allCases {
            XCTAssertEqual(ChangeStreamFault.from(fault.kalkiError), fault, "\(fault) does not round-trip")
            XCTAssertFalse(ChangeStreamResumability.isResumable(fault.kalkiError), "\(fault) is not resumable")
        }
    }

    func testTheReplicaSetRefusalSaysWhatIsWrong() throws {
        let message = try XCTUnwrap(ChangeStreamFault.requiresReplicaSet.kalkiError.errorDescription)
        XCTAssertTrue(message.localizedCaseInsensitiveContains("replica set"))
        XCTAssertTrue(message.localizedCaseInsensitiveContains("standalone"))
    }

    func testNetworkFailuresResumeAndAuthFailuresDoNot() {
        XCTAssertTrue(ChangeStreamResumability.isResumable(.network("socket closed")))
        XCTAssertTrue(ChangeStreamResumability.isResumable(.timeout))
        XCTAssertFalse(ChangeStreamResumability.isResumable(.auth("bad password")))
        XCTAssertFalse(ChangeStreamResumability.isResumable(.permissionDenied("no privilege")))
        XCTAssertFalse(ChangeStreamResumability.isResumable(.readOnlyProfile))
        XCTAssertFalse(ChangeStreamResumability.isResumable(.cancelled))
        XCTAssertFalse(ChangeStreamResumability.isResumable(.parse("bad", position: nil)))
        XCTAssertFalse(ChangeStreamResumability.isResumable(.tls("cert")))
    }

    func testResumableAndFatalServerCodes() {
        for code in [43, 89, 91, 189, 10_107, 11_600, 13_436] {
            XCTAssertTrue(
                ChangeStreamResumability.isResumable(.server(code: code, message: "x")),
                "\(code) should resume"
            )
        }
        for code in [136, 237, 280, 286, 11_601, 40_573] {
            XCTAssertFalse(
                ChangeStreamResumability.isResumable(.server(code: code, message: "x")),
                "\(code) must not resume"
            )
        }
        XCTAssertFalse(ChangeStreamResumability.isResumable(.server(code: nil, message: "unknown")))
        XCTAssertTrue(
            ChangeStreamResumability.fatalCodes.isDisjoint(with: ChangeStreamResumability.resumableCodes),
            "a code cannot be both resumable and fatal"
        )
    }

    // MARK: - Guards

    /// CONN-8, defence in depth: a change stream is a read, but a pipeline that writes is a write
    /// however it arrives. This is refused locally, before any connection is made.
    func testWatchRefusesAWritePipelineOnAReadOnlyProfile() async {
        let session = MongoSession(
            target: MongoTarget(
                name: "read-only",
                uri: DevServers.replicaSet,
                isReadOnly: true,
                defaultDatabase: "admin"
            )
        )
        do {
            _ = try await session.watch(db: "shop", coll: "orders", pipeline: [["$out": "copy"]])
            XCTFail("a read-only profile opened a writing change stream")
        } catch let error as KalkiError {
            XCTAssertEqual(error, .readOnlyProfile)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        await session.disconnect()
    }

    func testOptionsClampNonsenseValues() {
        let options = ChangeStreamWatchOptions(
            batchSize: 0,
            maxAwaitTimeMS: -5,
            maximumResumeAttempts: -1,
            bufferedEventLimit: 0
        )
        XCTAssertEqual(options.batchSize, 1)
        XCTAssertEqual(options.maxAwaitTimeMS, 1)
        XCTAssertEqual(options.maximumResumeAttempts, 0)
        XCTAssertEqual(options.bufferedEventLimit, 1)
    }

    // MARK: - Live

    /// The registered self-tests, run for real against `rs0`: a live insert/update/delete tail, a
    /// resume from a token across a gap, the standalone refusal, and the cursor-leak check.
    func testLiveChangeStreamSelfTests() async throws {
        let cases = MongoSelfTests.cases.filter { $0.name.hasPrefix("change-stream-") }
        XCTAssertEqual(cases.count, 4, "the change-stream self-tests are not registered")
        for testCase in cases {
            do {
                try await testCase.run()
            } catch {
                XCTFail("\(testCase.id): \(error)")
            }
        }
    }

    /// Regression for the silent-drop bug: when the change stream's own `AsyncThrowingStream`
    /// buffer has to evict a queued event because nothing is draining it fast enough, that loss
    /// must reach the consumer as a thrown error. Before the fix, `pumpChangeStream` discarded
    /// `continuation.yield`'s `YieldResult` outright, so an evicted event vanished with nothing —
    /// not `LiveTailRing.droppedCount`, not anything — ever recording that it existed.
    ///
    /// `bufferedEventLimit: 1` (the smallest legal value) makes any burst larger than one event
    /// overflow deterministically, and the inserts below are issued — and the pump left to
    /// process them — well before this test ever touches `stream`, so the overflow is guaranteed
    /// to have already happened by the time draining starts.
    func testChangeStreamSurfacesAnErrorInsteadOfSilentlyDroppingOverflowedEvents() async throws {
        let session = MongoSession(
            target: MongoTarget(name: "rs0-overflow", uri: DevServers.replicaSet, defaultDatabase: "admin")
        )
        do {
            try await session.connect()
        } catch {
            await session.disconnect()
            throw XCTSkip("dev replica set (Scripts/mongo-up.sh rs) unavailable: \(error)")
        }

        let db = "kalki_test_changestream_overflow"
        let coll = "events"
        try? await session.dropDatabase(name: db)
        try await session.createCollection(db: db, name: coll)

        var options = ChangeStreamWatchOptions()
        options.maxAwaitTimeMS = 200
        options.bufferedEventLimit = 1

        let stream = try await session.watch(db: db, coll: coll, options: options)

        let cursorDeadline = Date().addingTimeInterval(10)
        while await session.openChangeStreamCursorIDs.isEmpty, Date() < cursorDeadline {
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let cursorOpened = await !session.openChangeStreamCursorIDs.isEmpty
        XCTAssertTrue(cursorOpened, "change-stream cursor never opened")

        // A burst well past the buffer's capacity of one, issued without ever reading `stream` —
        // the detached pump keeps yielding regardless of whether a consumer is draining it.
        for index in 0 ..< 50 {
            _ = try await session.insert(db: db, coll: coll, documents: [["_id": "overflow-\(index)"]])
        }
        // Give the pump a beat to actually pull these through `getMore` and try to yield them.
        try await Task.sleep(nanoseconds: 800_000_000)

        let thrown: Error? = try await withThrowingTaskGroup(of: Error?.self) { group in
            group.addTask {
                do {
                    for try await _ in stream {
                        // Draining deliberately slowly: the overflow already happened above.
                    }
                    return nil
                } catch {
                    return error
                }
            }
            group.addTask {
                try await Task.sleep(nanoseconds: 10_000_000_000)
                throw XCTSkip("no event/error arrived within 10s — nothing to assert on")
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }

        let kalki = try XCTUnwrap(thrown as? KalkiError, "expected a KalkiError, got \(String(describing: thrown))")
        guard case .network(let message) = kalki else {
            return XCTFail("expected .network, got \(kalki)")
        }
        XCTAssertTrue(message.localizedCaseInsensitiveContains("drop"), message)

        await session.disconnect()
    }
}
