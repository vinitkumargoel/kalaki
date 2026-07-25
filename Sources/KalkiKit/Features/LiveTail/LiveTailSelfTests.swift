import Foundation
import MongoKitten

/// End-to-end self-tests for the Live Tail tab, run against the live replica set through the real
/// view model (GAPS §4a).
///
///     swift run Kalki --selftest live-tail
///
/// Registration: the integrator adds `+ LiveTailSelfTests.cases` to `Registry.selfTests`.
///
/// **These need `rs0` (27018/27019/27020).** Change streams read the oplog, and the 27017
/// standalone has none — that refusal is itself one of the cases below. Everything mutating
/// happens in `kalki_test_livetail`, which each case drops on the way out; `shop` is never
/// touched.
///
/// The case that matters most is `stop-releases-the-server-cursor`: it asserts against the
/// server's own `metrics.cursor.open.total`, because a leaked change-stream cursor on a
/// customer's production server is the worst bug this feature could ship with, and "we cancelled
/// the Task" is not evidence that the cursor went away.
enum LiveTailSelfTests {

    static let area = "live-tail"

    /// Scratch database. Never `shop` — these cases insert, update, delete and drop.
    static let scratchDatabase = DevServers.scratchDatabase(forTask: "livetail")

    // MARK: - Harness

    static func profile(
        name: String = "live-tail-rs0",
        uri: String = DevServers.replicaSet,
        readOnly: Bool = false
    ) -> ConnectionProfile {
        var profile = ConnectionProfile(name: name, environment: .dev, uriString: uri)
        profile.isReadOnly = readOnly
        profile.advanced.connectTimeoutMS = 8_000
        profile.advanced.socketTimeoutMS = 60_000
        return profile
    }

    @MainActor
    struct Harness {
        let model: LiveTailModel
        let session: MongoSession
        let toasts: ToastCenter
        let database: String
        let collection: String

        /// Writes that the tail is expected to report.
        func insert(_ documents: [BSONDocument]) async throws {
            _ = try await session.insert(db: database, coll: collection, documents: documents)
        }

        func setFields(id: Primitive, _ fields: BSONDocument) async throws {
            _ = try await session.setFields(db: database, coll: collection, id: id, fields: fields)
        }

        func delete(ids: [Primitive]) async throws {
            _ = try await session.deleteByIDs(db: database, coll: collection, ids: ids)
        }

        /// Always awaited, never fire-and-forget: a case that returns while its cursor is still
        /// open would make the *next* case's cursor arithmetic wrong.
        func tearDown() async {
            model.stop()
            try? await session.dropDatabase(name: database)
            await session.disconnect()
        }
    }

    /// Builds a connected session, a fresh scratch collection and a model bound to it.
    @MainActor
    static func makeHarness(
        collection: String,
        capacity: Int = LiveTailRing.defaultCapacity,
        uri: String = DevServers.replicaSet,
        readOnly: Bool = false
    ) async throws -> Harness {
        let profile = self.profile(uri: uri, readOnly: readOnly)
        let session = MongoSession(profile: profile, secret: nil)
        try await session.connect()
        // Created up front so the watch has a namespace: a change stream on a collection that
        // does not exist yet is legal but reports nothing until the first write creates it, which
        // would make every timing assertion below depend on the order of two unrelated commands.
        try? await session.dropCollection(db: scratchDatabase, coll: collection)
        try await session.createCollection(db: scratchDatabase, name: collection)

        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600
        let model = LiveTailModel(
            session: session,
            profile: profile,
            target: TabTarget(
                connectionID: profile.id,
                database: scratchDatabase,
                collection: collection
            ),
            toasts: toasts
        )
        model.setBufferCapacity(capacity)
        return Harness(
            model: model,
            session: session,
            toasts: toasts,
            database: scratchDatabase,
            collection: collection
        )
    }

    // MARK: - Waiting

    /// Polls a condition rather than sleeping a fixed amount, and fails instead of hanging.
    @MainActor
    static func waitFor(
        _ label: String,
        seconds: Double = 20,
        until condition: @MainActor () async throws -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if try await condition() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw SelfTestFailure("\(label) (waited \(seconds) s)")
    }

    /// Waits for the model's *published* list to reach `count`.
    ///
    /// Deliberately does not call `flushNow()`: the coalescing beat is part of what is under test,
    /// and a helper that forced a flush would hide a beat that had stopped running.
    @MainActor
    static func waitForEvents(_ model: LiveTailModel, count: Int, seconds: Double = 20) async throws {
        try await waitFor(
            "only \(model.events.count) of \(count) events reached the buffer",
            seconds: seconds
        ) {
            model.events.count >= count
        }
    }

    /// Waits until the tail's cursor exists on the server, so writes are not issued into the gap
    /// before the cursor opened — a change stream starts "now", and an insert that lands first is
    /// legitimately never reported.
    @MainActor
    static func waitForCursor(_ harness: Harness, seconds: Double = 15) async throws {
        try await waitFor("the change-stream cursor never opened", seconds: seconds) {
            await !harness.session.openChangeStreamCursorIDs.isEmpty
        }
    }

    /// `metrics.cursor.open.total` — the server's own count, which is how a leak is proved.
    static func openCursorTotal(_ session: MongoSession) async throws -> Int64 {
        try await session.rawServerStatus().int64(atPath: "metrics.cursor.open.total") ?? 0
    }

    // MARK: - Cases

    static var cases: [SelfTestCase] {
        streamingCases + bufferCases + lifecycleCases + failureCases
    }

    // MARK: Streaming

    private static var streamingCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "starts-stopped-and-opens-no-cursor") {
                // A tab existing is not a reason to hold a server cursor. This is the whole
                // difference between a live tail you can leave open and one you cannot.
                let harness = try await makeHarness(collection: "idle")
                do {
                    harness.model.onAppear()
                    try expectEqual(harness.model.phase, .stopped, "initial phase")
                    try expectEqual(harness.model.statusLabel, "Stopped", "initial status label")
                    try expectEqual(await harness.session.liveChangeStreamCount, 0, "open tails")
                    try expect(harness.model.events.isEmpty, "an idle tail must buffer nothing")

                    // Give the model a beat to prove it does not start on its own.
                    try await Task.sleep(nanoseconds: 500_000_000)
                    try expectEqual(await harness.session.liveChangeStreamCount, 0, "open tails after a beat")
                    await harness.tearDown()
                } catch {
                    await harness.tearDown()
                    throw error
                }
            },

            SelfTestCase.mainActor(area: area, name: "delivers-insert-update-delete-newest-first") {
                let harness = try await makeHarness(collection: "events")
                do {
                    harness.model.onAppear()
                    harness.model.looksUpFullDocument = true
                    harness.model.start()
                    try await waitForCursor(harness)
                    try expectEqual(harness.model.phase, .streaming, "phase once the cursor is open")

                    try await harness.insert([["_id": "e1", "status": "new", "qty": 3]])
                    try await harness.setFields(id: "e1", ["status": "done"])
                    try await harness.delete(ids: ["e1"])

                    try await waitForEvents(harness.model, count: 3)

                    // The list is newest first, which is the order the feature is specified in.
                    let operations = harness.model.events.map(\.operation)
                    try expectEqual(operations, [.delete, .update, .insert], "operations, newest first")

                    let insert = try expectUnwrap(harness.model.events.last, "the insert")
                    try expectEqual(insert.namespace?.database, harness.database, "event database")
                    try expectEqual(insert.namespace?.collection, harness.collection, "event collection")
                    try expectEqual(insert.documentKey?["_id"] as? String, "e1", "documentKey")
                    try expectEqual(
                        insert.fullDocument?.string(atPath: "status"),
                        "new",
                        "fullDocument on the insert"
                    )
                    try expectEqual(
                        LiveTailSummary.keyText(for: insert),
                        "e1",
                        "the key column shows the _id"
                    )
                    try expect(
                        LiveTailSummary.text(for: insert).contains("status"),
                        "the insert summary must name the fields: \(LiveTailSummary.text(for: insert))"
                    )

                    let update = harness.model.events[1]
                    try expectEqual(update.operation, .update, "middle operation")
                    try expectEqual(
                        LiveTailSummary.text(for: update),
                        "status",
                        "the update summary is the server's own updateDescription"
                    )

                    let delete = harness.model.events[0]
                    try expectEqual(
                        LiveTailSummary.text(for: delete),
                        "document deleted",
                        "the delete summary"
                    )
                    try expect(delete.fullDocument == nil, "a delete cannot carry a fullDocument")

                    // Every event carries a distinct resume token — the tail's identity and its
                    // recovery position both depend on it.
                    try expectEqual(
                        Set(harness.model.events.map(\.id)).count,
                        3,
                        "distinct event identities"
                    )
                    try expectEqual(harness.model.eventsSinceStart, 3, "events since start")
                    try expect(
                        harness.model.tabStatusText?.contains("streaming") == true,
                        "status bar text: \(String(describing: harness.model.tabStatusText))"
                    )
                    await harness.tearDown()
                } catch {
                    await harness.tearDown()
                    throw error
                }
            },

            SelfTestCase.mainActor(area: area, name: "server-side-match-excludes-operations") {
                // The filter must be applied by the *server*: a client-side filter would pay for
                // every write on the collection and then throw it away.
                let harness = try await makeHarness(collection: "filtered")
                do {
                    harness.model.onAppear()
                    harness.model.filter.operations = [.insert]
                    try expect(harness.model.filterError == nil, "the operation filter must parse")

                    let stages = try harness.model.filter.pipeline()
                    try expectEqual(stages.count, 1, "one $match stage")
                    try expectEqual(
                        stages[0].string(atPath: "$match.operationType.$in.0"),
                        "insert",
                        "the $in list the server receives"
                    )

                    harness.model.start()
                    try await waitForCursor(harness)

                    try await harness.insert([["_id": "f1"], ["_id": "f2"]])
                    try await harness.delete(ids: ["f1"])
                    try await harness.insert([["_id": "f3"]])

                    try await waitForEvents(harness.model, count: 3)
                    // Give the excluded delete every chance to turn up before asserting it did not.
                    try await Task.sleep(nanoseconds: 1_500_000_000)

                    try expectEqual(harness.model.events.count, 3, "events delivered")
                    try expect(
                        harness.model.events.allSatisfy { $0.operation == .insert },
                        "a delete slipped past the server-side filter: "
                            + "\(harness.model.events.map { $0.operation.serverValue })"
                    )
                    try expectEqual(
                        harness.model.events.compactMap { $0.documentKey?["_id"] as? String },
                        ["f3", "f2", "f1"],
                        "document keys, newest first"
                    )
                    await harness.tearDown()
                } catch {
                    await harness.tearDown()
                    throw error
                }
            },
        ]
    }

    // MARK: Ring buffer

    private static var bufferCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "ring-buffer-drops-oldest-at-the-cap") {
                // The correctness crux: a busy collection must cost a fixed amount of memory, and
                // the events it costs must be the *newest* ones.
                let capacity = LiveTailRing.minimumCapacity
                let harness = try await makeHarness(collection: "overflow", capacity: capacity)
                do {
                    harness.model.onAppear()
                    harness.model.start()
                    try await waitForCursor(harness)
                    try expectEqual(harness.model.bufferCapacity, capacity, "buffer cap")

                    let total = capacity + 40
                    let documents: [BSONDocument] = (0..<total).map { ["_id": $0, "n": $0] }
                    // One batch, so the events arrive faster than the display beat — which is the
                    // condition the ring exists for.
                    try await harness.insert(documents)

                    try await waitFor("the ring never reached its cap", seconds: 30) {
                        harness.model.bufferedCount >= capacity && harness.model.droppedCount >= 40
                    }
                    harness.model.flushNow()

                    try expectEqual(harness.model.bufferedCount, capacity, "buffered events")
                    try expectEqual(harness.model.events.count, capacity, "published rows")
                    try expectEqual(harness.model.droppedCount, total - capacity, "dropped events")
                    try expectEqual(harness.model.eventsSinceStart, total, "events seen")

                    // Newest kept, oldest dropped.
                    try expectEqual(
                        harness.model.events.first?.documentKey?["_id"] as? Int,
                        total - 1,
                        "newest retained _id"
                    )
                    try expectEqual(
                        harness.model.events.last?.documentKey?["_id"] as? Int,
                        total - capacity,
                        "oldest retained _id"
                    )
                    let notice = try expectUnwrap(harness.model.dropNotice, "the drop notice")
                    try expect(
                        notice.contains("dropped"),
                        "the notice must say events were dropped: \(notice)"
                    )
                    await harness.tearDown()
                } catch {
                    await harness.tearDown()
                    throw error
                }
            },

            SelfTestCase.mainActor(area: area, name: "clear-empties-the-buffer-without-closing-the-cursor") {
                let harness = try await makeHarness(collection: "cleared")
                do {
                    harness.model.onAppear()
                    harness.model.start()
                    try await waitForCursor(harness)
                    let cursorID = try expectUnwrap(
                        await harness.session.openChangeStreamCursorIDs.first,
                        "cursor id"
                    )

                    try await harness.insert([["_id": "c1"], ["_id": "c2"]])
                    try await waitForEvents(harness.model, count: 2)

                    harness.model.clear()
                    try expect(harness.model.events.isEmpty, "the buffer was not emptied")
                    try expectEqual(harness.model.bufferedCount, 0, "buffered after clear")
                    try expectEqual(harness.model.droppedCount, 0, "drops after clear")
                    try expectEqual(harness.model.phase, .streaming, "clear must not stop the tail")
                    try expectEqual(
                        await harness.session.openChangeStreamCursorIDs,
                        [cursorID],
                        "clear must leave the cursor alone"
                    )

                    // Still live: the next write shows up in the emptied buffer.
                    try await harness.insert([["_id": "c3"]])
                    try await waitForEvents(harness.model, count: 1)
                    try expectEqual(
                        harness.model.events.first?.documentKey?["_id"] as? String,
                        "c3",
                        "the event after clearing"
                    )
                    await harness.tearDown()
                } catch {
                    await harness.tearDown()
                    throw error
                }
            },

            SelfTestCase.mainActor(area: area, name: "pause-freezes-the-display-and-keeps-the-cursor") {
                // Pause and Stop are different promises: Pause holds the list still, Stop closes
                // the cursor. Conflating them would silently lose changes.
                let harness = try await makeHarness(collection: "paused")
                do {
                    harness.model.onAppear()
                    harness.model.start()
                    try await waitForCursor(harness)

                    try await harness.insert([["_id": "p1"]])
                    try await waitForEvents(harness.model, count: 1)

                    harness.model.togglePause()
                    try expectEqual(harness.model.phase, .paused, "phase after pausing")
                    let frozen = harness.model.events.map(\.id)

                    try await harness.insert([["_id": "p2"], ["_id": "p3"]])
                    try await waitFor("nothing arrived while paused") {
                        harness.model.eventsWhilePaused >= 2
                    }

                    try expectEqual(harness.model.events.map(\.id), frozen, "the list moved while paused")
                    try expect(
                        !(await harness.session.openChangeStreamCursorIDs.isEmpty),
                        "pausing closed the cursor — that is Stop's job, not Pause's"
                    )
                    try expect(
                        harness.model.statusDetail.contains("still open"),
                        "the paused status must say the cursor is still open: \(harness.model.statusDetail)"
                    )

                    harness.model.togglePause()
                    try expectEqual(harness.model.phase, .streaming, "phase after resuming")
                    try expectEqual(harness.model.events.count, 3, "events after resuming")
                    try expectEqual(
                        harness.model.events.first?.documentKey?["_id"] as? String,
                        "p3",
                        "the newest event after resuming"
                    )
                    try expectEqual(harness.model.eventsWhilePaused, 0, "paused counter is reset")
                    await harness.tearDown()
                } catch {
                    await harness.tearDown()
                    throw error
                }
            },
        ]
    }

    // MARK: Lifecycle

    private static var lifecycleCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "stop-releases-the-server-cursor") {
                let harness = try await makeHarness(collection: "teardown")
                do {
                    harness.model.onAppear()
                    let baseline = try await openCursorTotal(harness.session)

                    harness.model.start()
                    try await waitForCursor(harness)
                    let during = try await openCursorTotal(harness.session)
                    try expect(
                        during > baseline,
                        "the server never reported the tail's cursor (\(during) vs \(baseline))"
                    )

                    try await harness.insert([["_id": "t1"]])
                    try await waitForEvents(harness.model, count: 1)

                    harness.model.stop()
                    try expectEqual(harness.model.phase, .stopped, "phase after Stop")
                    try expectEqual(harness.model.statusLabel, "Stopped", "status after Stop")
                    // Stop keeps what was captured: it closes the cursor, it does not clear.
                    try expectEqual(harness.model.events.count, 1, "buffered events survive Stop")

                    try await waitFor("Kalki still lists a live tail after Stop") {
                        await harness.session.liveChangeStreamCount == 0
                    }
                    try await waitFor("the cursor was leaked on the server", seconds: 20) {
                        try await openCursorTotal(harness.session) <= baseline
                    }
                    await harness.tearDown()
                } catch {
                    await harness.tearDown()
                    throw error
                }
            },

            SelfTestCase.mainActor(area: area, name: "disconnecting-the-session-ends-the-tail") {
                // Closing a connection while a tab is open must not leave a pump running against
                // a pool that is going away, nor a cursor on the server.
                let harness = try await makeHarness(collection: "disconnect")
                do {
                    harness.model.onAppear()
                    let baseline = try await openCursorTotal(harness.session)
                    harness.model.start()
                    try await waitForCursor(harness)

                    await harness.session.disconnect()
                    try expectEqual(await harness.session.liveChangeStreamCount, 0, "live tails after disconnect")

                    // The model must notice and say so rather than sitting on a hopeful spinner.
                    try await waitFor("the tail never noticed the session had gone", seconds: 20) {
                        !harness.model.phase.isRunning
                    }
                    let fault = try expectUnwrap(harness.model.phase.fault, "fault after disconnect")
                    if case .connectionLost = fault {} else {
                        throw SelfTestFailure("expected a connection-lost fault, got \(fault)")
                    }
                    try expect(
                        harness.model.retryAffordance != nil,
                        "a dropped connection must offer a way back"
                    )

                    // Reconnect to inspect the server's side; the old pool is gone.
                    try await harness.session.connect()
                    try await waitFor("the tail's cursor outlived the session", seconds: 20) {
                        try await openCursorTotal(harness.session) <= baseline
                    }
                    await harness.tearDown()
                } catch {
                    await harness.tearDown()
                    throw error
                }
            },

            SelfTestCase.mainActor(area: area, name: "dropping-the-collection-ends-the-tail-cleanly") {
                let harness = try await makeHarness(collection: "invalidated")
                do {
                    harness.model.onAppear()
                    harness.model.start()
                    try await waitForCursor(harness)
                    try await harness.insert([["_id": "i1"]])
                    try await waitForEvents(harness.model, count: 1)

                    try await harness.session.dropCollection(
                        db: harness.database,
                        coll: harness.collection
                    )

                    try await waitFor("the tail did not end when its collection was dropped", seconds: 25) {
                        if case .ended = harness.model.phase { return true }
                        return false
                    }
                    let reason = try expectUnwrap(harness.model.endedReason, "the end reason")
                    try expect(
                        reason.contains("dropped or renamed"),
                        "the reason must say why: \(reason)"
                    )
                    try expect(
                        harness.model.events.contains { $0.operation == .drop },
                        "the drop event must be delivered, not swallowed: "
                            + "\(harness.model.events.map { $0.operation.serverValue })"
                    )
                    try await waitFor("a cursor survived the invalidate") {
                        await harness.session.liveChangeStreamCount == 0
                    }
                    await harness.tearDown()
                } catch {
                    await harness.tearDown()
                    throw error
                }
            },

            SelfTestCase.mainActor(area: area, name: "read-only-connections-may-tail") {
                // CONN-8: watching is a read. A read-only profile must be able to do it, and the
                // UI must say so rather than leaving the user guessing.
                let harness = try await makeHarness(collection: "readonly_reader")
                let writer = MongoSession(profile: self.profile(name: "live-tail-writer"), secret: nil)
                do {
                    try await writer.connect()
                    let readOnlyProfile = self.profile(name: "live-tail-ro", readOnly: true)
                    let session = MongoSession(profile: readOnlyProfile, secret: nil)
                    try await session.connect()
                    let model = LiveTailModel(
                        session: session,
                        profile: readOnlyProfile,
                        target: TabTarget(
                            connectionID: readOnlyProfile.id,
                            database: harness.database,
                            collection: harness.collection
                        ),
                        toasts: harness.toasts
                    )
                    model.onAppear()
                    model.start()
                    try await waitFor("a read-only profile could not open a change stream") {
                        await !session.openChangeStreamCursorIDs.isEmpty
                    }
                    try expect(model.phase.fault == nil, "fault: \(String(describing: model.phase.fault))")
                    let note = try expectUnwrap(model.readOnlyNote, "the read-only note")
                    try expect(
                        note.contains("only reads"),
                        "the note must explain why this is allowed: \(note)"
                    )

                    _ = try await writer.insert(
                        db: harness.database,
                        coll: harness.collection,
                        documents: [["_id": "ro1"]]
                    )
                    try await waitForEvents(model, count: 1)
                    model.stop()
                    await session.disconnect()
                    await writer.disconnect()
                    await harness.tearDown()
                } catch {
                    await writer.disconnect()
                    await harness.tearDown()
                    throw error
                }
            },
        ]
    }

    // MARK: Failures

    private static var failureCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "standalone-reports-replica-set-required") {
                // The raw server error is "40573 … only supported on replica sets", which is true
                // and tells nobody what to do about it.
                let profile = self.profile(name: "live-tail-standalone", uri: DevServers.standalone)
                let session = MongoSession(profile: profile, secret: nil)
                let model = LiveTailModel(
                    session: session,
                    profile: profile,
                    target: TabTarget(
                        connectionID: profile.id,
                        database: DevServers.Seeded.playground,
                        collection: "empty_collection"
                    ),
                    toasts: ToastCenter()
                )
                do {
                    model.onAppear()
                    model.start()
                    try await waitFor("a standalone never reported the replica-set requirement") {
                        model.phase.fault != nil
                    }
                    try expectEqual(model.phase.fault, .requiresReplicaSet, "fault")
                    try expectEqual(
                        model.retryAffordance,
                        nil,
                        "retrying a standalone can only fail the same way, so no retry is offered"
                    )
                    let message = try expectUnwrap(model.phase.fault?.message, "message")
                    try expect(
                        message.localizedCaseInsensitiveContains("replica set"),
                        "the message must name the requirement: \(message)"
                    )
                    try expectEqual(await session.liveChangeStreamCount, 0, "no cursor was opened")
                    model.stop()
                    await session.disconnect()
                } catch {
                    model.stop()
                    await session.disconnect()
                    throw error
                }
            },

            SelfTestCase.mainActor(area: area, name: "an-unparseable-filter-blocks-start") {
                // Run must be unavailable while the filter cannot be parsed — the query bar's
                // QRY-3 rule, applied to the change-stream pipeline.
                let harness = try await makeHarness(collection: "badfilter")
                do {
                    harness.model.onAppear()
                    harness.model.filter.matchText = "{ \"fullDocument.status\": "
                    let error = try expectUnwrap(harness.model.filterError, "the parse error")
                    try expect(!error.isEmpty, "the parse error must say something")
                    try expect(!harness.model.canStart, "Start must be disabled on an unparseable filter")
                    try expect(
                        harness.model.startHelp.contains("Fix the filter"),
                        "the tooltip must explain why: \(harness.model.startHelp)"
                    )

                    harness.model.start()
                    try await Task.sleep(nanoseconds: 300_000_000)
                    try expectEqual(harness.model.phase, .stopped, "an unparseable filter must not open a cursor")
                    try expectEqual(await harness.session.liveChangeStreamCount, 0, "open tails")

                    harness.model.filter.matchText = "{ \"fullDocument.status\": \"paid\" }"
                    try expectEqual(harness.model.filterError, nil, "the error must clear when the text parses")
                    try expect(harness.model.canStart, "Start must come back")
                    await harness.tearDown()
                } catch {
                    await harness.tearDown()
                    throw error
                }
            },
        ]
    }
}
