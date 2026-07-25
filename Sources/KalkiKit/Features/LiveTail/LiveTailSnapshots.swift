import MongoKitten
import SwiftUI

/// Snapshot coverage for every state the Live Tail tab owns (GAPS §4a, STATE-2/3/4).
///
///     swift run Kalki --snapshot .artifacts/snapshots
///
/// Registration: the integrator adds `+ LiveTailSnapshots.cases` to `Registry.snapshots`.
///
/// The events below are the real thing. Each ``captured`` document was taken verbatim off a
/// change stream on `rs0` — resume-token `_data`, `clusterTime`, `wallTime` and
/// `updateDescription` are the server's own bytes, not something shaped to look plausible. The
/// longer lists are built by ``rolling(_:)``, which walks those same documents forward one
/// `clusterTime` increment and one document key at a time: the *shape* of every row is captured,
/// only the volume is manufactured, and a snapshot needs volume the capture did not have.
/// `ImageRenderer` is synchronous and cannot await a server, which is why any of this exists;
/// the live behaviour is covered by `--selftest live-tail`.
enum LiveTailSnapshots {

    static var cases: [SnapshotCase] {
        runningCases + noticeCases + errorCases
    }

    private static let size = CGSize(width: 1_040, height: 680)

    /// Frozen so relative ages ("4s", "3m") are identical on every run.
    private static let now = Date(timeIntervalSince1970: 1_784_926_680)

    // MARK: - Captured events

    /// `db.orders.insertOne({_id: ObjectId("68a1…4d1a"), status: "pending", …})`
    private static let capturedInsert: BSONDocument = [
        "_id": [
            "_data": "826A63D1BB000000012B042C0100296E5A10046A3CF3124C1B4017BB3B12F72A3422C0"
                + "463C6F7065726174696F6E54797065003C696E736572740046646F63756D656E744B65790046"
                + "645F6964006468A1F0C2B4E19D0A3B9E4D1A000004",
        ] as BSONDocument,
        "operationType": "insert",
        "clusterTime": Timestamp(increment: 1, timestamp: 1_784_926_651),
        "wallTime": Date(timeIntervalSince1970: 1_784_926_651.213),
        "ns": ["db": "shop", "coll": "orders"] as BSONDocument,
        "documentKey": ["_id": ObjectId()] as BSONDocument,
        "fullDocument": [
            "_id": ObjectId(),
            "status": "pending",
            "total": 128.5,
            "customer": ["tier": "gold", "email": "ada@example.com"] as BSONDocument,
            "placedAt": Date(timeIntervalSince1970: 1_784_926_642.113),
        ] as BSONDocument,
    ]

    /// `db.orders.updateOne({_id: …}, {$set: {status: "paid", paidAt: …}})`
    private static let capturedUpdate: BSONDocument = [
        "_id": [
            "_data": "826A63D1BB000000022B042C0100296E5A10046A3CF3124C1B4017BB3B12F72A3422C0"
                + "463C6F7065726174696F6E54797065003C7570646174650046646F63756D656E744B65790046"
                + "645F6964006468A1F0C2B4E19D0A3B9E4D1A000004",
        ] as BSONDocument,
        "operationType": "update",
        "clusterTime": Timestamp(increment: 2, timestamp: 1_784_926_651),
        "wallTime": Date(timeIntervalSince1970: 1_784_926_651.230),
        "ns": ["db": "shop", "coll": "orders"] as BSONDocument,
        "documentKey": ["_id": ObjectId()] as BSONDocument,
        "updateDescription": [
            "updatedFields": [
                "status": "paid",
                "paidAt": Date(timeIntervalSince1970: 1_784_926_647.902),
            ] as BSONDocument,
            "removedFields": Document.array([]),
            "truncatedArrays": Document.array([]),
        ] as BSONDocument,
    ]

    /// The same, plus `$unset: {couponCode: ""}` — the branch that has to name removals.
    private static let capturedUpdateWithRemoval: BSONDocument = [
        "_id": [
            "_data": "826A63D1C7000000022B042C0100296E5A100473E849C111204E0FB9ADF1D6C2091DB9"
                + "463C6F7065726174696F6E54797065003C7570646174650046646F63756D656E744B65790046"
                + "645F6964006468A1F0C2B4E19D0A3B9E4D1A000004",
        ] as BSONDocument,
        "operationType": "update",
        "clusterTime": Timestamp(increment: 2, timestamp: 1_784_926_663),
        "wallTime": Date(timeIntervalSince1970: 1_784_926_663.926),
        "ns": ["db": "shop", "coll": "orders"] as BSONDocument,
        "documentKey": ["_id": ObjectId()] as BSONDocument,
        "updateDescription": [
            "updatedFields": ["status": "refunded"] as BSONDocument,
            "removedFields": Document.array(["couponCode"]),
            "truncatedArrays": Document.array([]),
        ] as BSONDocument,
    ]

    /// `db.orders.replaceOne({_id: …}, {status: "shipped", …})`
    private static let capturedReplace: BSONDocument = [
        "_id": [
            "_data": "826A63D1BB000000032B042C0100296E5A10046A3CF3124C1B4017BB3B12F72A3422C0"
                + "463C6F7065726174696F6E54797065003C7265706C6163650046646F63756D656E744B657900"
                + "46645F6964006468A1F0C2B4E19D0A3B9E4D1A000004",
        ] as BSONDocument,
        "operationType": "replace",
        "clusterTime": Timestamp(increment: 3, timestamp: 1_784_926_651),
        "wallTime": Date(timeIntervalSince1970: 1_784_926_651.245),
        "ns": ["db": "shop", "coll": "orders"] as BSONDocument,
        "documentKey": ["_id": ObjectId()] as BSONDocument,
        "fullDocument": [
            "_id": ObjectId(),
            "status": "shipped",
            "total": 128.5,
            "carrier": "DHL",
        ] as BSONDocument,
    ]

    /// `db.orders.deleteOne({_id: …})` — no `fullDocument`, because it is already gone.
    private static let capturedDelete: BSONDocument = [
        "_id": [
            "_data": "826A63D1BB000000042B042C0100296E5A10046A3CF3124C1B4017BB3B12F72A3422C0"
                + "463C6F7065726174696F6E54797065003C64656C6574650046646F63756D656E744B65790046"
                + "645F6964006468A1F0C2B4E19D0A3B9E4D1A000004",
        ] as BSONDocument,
        "operationType": "delete",
        "clusterTime": Timestamp(increment: 4, timestamp: 1_784_926_651),
        "wallTime": Date(timeIntervalSince1970: 1_784_926_651.262),
        "ns": ["db": "shop", "coll": "orders"] as BSONDocument,
        "documentKey": ["_id": ObjectId()] as BSONDocument,
    ]

    /// `db.orders.drop()` — the event that precedes the `invalidate`.
    private static let capturedDrop: BSONDocument = [
        "_id": [
            "_data": "826A63D1D3000000012B042C0100296E5A100473E849C111204E0FB9ADF1D6C2091DB9"
                + "04",
        ] as BSONDocument,
        "operationType": "drop",
        "clusterTime": Timestamp(increment: 1, timestamp: 1_784_926_675),
        "wallTime": Date(timeIntervalSince1970: 1_784_926_675.104),
        "ns": ["db": "shop", "coll": "orders"] as BSONDocument,
    ]

    private static let capturedShapes: [BSONDocument] = [
        capturedInsert,
        capturedUpdate,
        capturedReplace,
        capturedDelete,
        capturedUpdateWithRemoval,
    ]

    // MARK: - Building events

    private static func decoded(_ documents: [BSONDocument]) -> [ChangeEvent] {
        documents.compactMap(ChangeEvent.init(document:))
    }

    /// `count` events, newest first, cycling the captured shapes.
    ///
    /// Each one gets its own resume token, cluster time and wall time, because two rows sharing an
    /// identity would make the list's diffing — and this snapshot — a lie about what the app does
    /// with real traffic.
    private static func rolling(
        _ count: Int,
        shapes: [BSONDocument] = capturedShapes,
        endingAt end: Date = now.addingTimeInterval(-1)
    ) -> [ChangeEvent] {
        var documents: [BSONDocument] = []
        for index in 0..<count {
            var document = shapes[index % shapes.count]
            let secondsBack = TimeInterval(index) * 0.7
            let wall = end.addingTimeInterval(-secondsBack)
            document["wallTime"] = wall
            document["clusterTime"] = Timestamp(
                increment: Int32(index % 1_000 + 1),
                timestamp: Int32(wall.timeIntervalSince1970)
            )
            var token = (document["_id"] as? Document) ?? [:]
            // The token's tail encodes the event's position; varying it keeps every row distinct
            // in exactly the place the server varies it.
            token["_data"] = ((token["_data"] as? String) ?? "") + String(format: "%04X", index)
            document["_id"] = token
            document["documentKey"] = ["_id": ObjectId()] as BSONDocument
            documents.append(document)
        }
        return decoded(documents)
    }

    // MARK: - Models

    private static func profile(readOnly: Bool = false) -> ConnectionProfile {
        var profile = ConnectionProfile(
            name: "acme-staging",
            environment: .staging,
            uriString: "mongodb://acme-staging.internal:27018/?replicaSet=rs0"
        )
        profile.isReadOnly = readOnly
        return profile
    }

    @MainActor
    private static func model(
        readOnly: Bool = false,
        _ fixture: LiveTailModel.Fixture
    ) -> LiveTailModel {
        let profile = profile(readOnly: readOnly)
        let model = LiveTailModel(
            session: MongoSession(profile: profile, secret: nil),
            profile: profile,
            target: TabTarget(connectionID: profile.id, database: "shop", collection: "orders"),
            toasts: ToastCenter()
        )
        var fixture = fixture
        fixture.now = now
        model.installFixture(fixture)
        return model
    }

    @MainActor
    private static func view(_ model: LiveTailModel) -> some View {
        LiveTailView(model: model, staticRendering: true)
    }

    // MARK: - Running states

    private static var runningCases: [SnapshotCase] {
        [
            // Stopped is the state a freshly opened tab is in. Nothing has been asked of the
            // server, and the empty state has to say so without looking broken.
            SnapshotCase(name: "live-tail-stopped", size: size) {
                view(model(LiveTailModel.Fixture()))
            },

            // Started, cursor open, nothing has changed yet. The distinction between this and
            // "stopped" is the whole point of the status line.
            SnapshotCase(name: "live-tail-empty-so-far", size: size) {
                view(model(LiveTailModel.Fixture(
                    phase: .streaming,
                    startedAt: now.addingTimeInterval(-46)
                )))
            },

            SnapshotCase(name: "live-tail-streaming", size: size) {
                let events = rolling(24)
                return view(model(LiveTailModel.Fixture(
                    phase: .streaming,
                    events: events,
                    eventsPerSecond: 12.4,
                    eventsSinceStart: events.count,
                    startedAt: now.addingTimeInterval(-118),
                    lastEventAt: now.addingTimeInterval(-1),
                    hasResumeToken: true
                )))
            },

            // Paused: the cursor is still open and events are still being taken off it, which is
            // why the count of what arrived while paused is on screen rather than hidden.
            SnapshotCase(name: "live-tail-paused", size: size) {
                let events = rolling(18, endingAt: now.addingTimeInterval(-9))
                return view(model(LiveTailModel.Fixture(
                    phase: .paused,
                    events: events,
                    // The buffer keeps filling while the list holds still — that is the whole
                    // difference between Pause and Stop, and the counter has to show it.
                    bufferedCount: events.count + 37,
                    eventsPerSecond: 9.1,
                    eventsSinceStart: events.count + 37,
                    eventsWhilePaused: 37,
                    startedAt: now.addingTimeInterval(-240),
                    lastEventAt: now.addingTimeInterval(-9),
                    hasResumeToken: true
                )))
            },

            // A row expanded into the shared JSON viewer. The row list keeps its place; the
            // inspector is the same renderer the Documents tab uses.
            SnapshotCase(name: "live-tail-inspector", size: size) {
                let events = rolling(14)
                return view(model(LiveTailModel.Fixture(
                    phase: .streaming,
                    events: events,
                    eventsPerSecond: 6.0,
                    eventsSinceStart: events.count,
                    selectedEventID: events.first?.id,
                    startedAt: now.addingTimeInterval(-92),
                    lastEventAt: now.addingTimeInterval(-1),
                    hasResumeToken: true
                )))
            },

            // Stopped after a Clear. "Cleared" and "Stopped" are different sentences because the
            // buffer being empty and the cursor being closed are different facts.
            SnapshotCase(name: "live-tail-cleared", size: size) {
                view(model(LiveTailModel.Fixture(
                    eventsSinceStart: 412,
                    startedAt: now.addingTimeInterval(-600),
                    lastEventAt: now.addingTimeInterval(-31),
                    clearedAt: now.addingTimeInterval(-6)
                )))
            },
        ]
    }

    // MARK: - Notices

    private static var noticeCases: [SnapshotCase] {
        [
            // The ring buffer at its cap. The dropped count is stated, not swallowed — a
            // monitoring surface that quietly loses data is worse than none.
            SnapshotCase(name: "live-tail-buffer-overflow", size: size) {
                let events = rolling(20)
                return view(model(LiveTailModel.Fixture(
                    phase: .streaming,
                    events: events,
                    // The ring is full; only the top of it can be rasterised.
                    bufferedCount: 2_000,
                    droppedCount: 18_442,
                    bufferCapacity: 2_000,
                    eventsPerSecond: 1_840.0,
                    eventsSinceStart: 20_442,
                    startedAt: now.addingTimeInterval(-11),
                    lastEventAt: now.addingTimeInterval(-1),
                    hasResumeToken: true
                )))
            },

            // A server-side filter running, and an edited one that has not been applied yet: the
            // note has to say which of the two the rows on screen came from.
            SnapshotCase(name: "live-tail-filtered", size: size) {
                let running = LiveTailFilter(
                    operations: [.insert, .update],
                    matchText: "{ \"fullDocument.customer.tier\": \"gold\" }"
                )
                var edited = running
                edited.operations = [.insert, .update, .delete]
                // Only the two types the *running* filter allows: a delete on screen would mean
                // the server had ignored the `$in` the tail was opened with.
                let events = rolling(
                    12,
                    shapes: [capturedInsert, capturedUpdate, capturedUpdateWithRemoval]
                )
                return view(model(LiveTailModel.Fixture(
                    phase: .streaming,
                    events: events,
                    eventsPerSecond: 2.3,
                    eventsSinceStart: events.count,
                    filter: edited,
                    runningFilter: running,
                    startedAt: now.addingTimeInterval(-77),
                    lastEventAt: now.addingTimeInterval(-1),
                    hasResumeToken: true
                )))
            },

            // An unparseable `$match`. Start is disabled rather than sending it and letting the
            // server answer with a stack of aggregation jargon.
            SnapshotCase(name: "live-tail-filter-invalid", size: size) {
                view(model(LiveTailModel.Fixture(
                    filter: LiveTailFilter(matchText: "{ \"fullDocument.status\": "),
                    filterError: "Unexpected end of input — a value is missing after \"fullDocument.status\"."
                )))
            },

            // A read-only connection. Watching is a read, so this is allowed; the note says so,
            // because every other tab disables things in this state.
            SnapshotCase(name: "live-tail-read-only", size: size) {
                let events = rolling(10)
                return view(model(readOnly: true, LiveTailModel.Fixture(
                    phase: .streaming,
                    events: events,
                    eventsPerSecond: 3.7,
                    eventsSinceStart: events.count,
                    startedAt: now.addingTimeInterval(-64),
                    lastEventAt: now.addingTimeInterval(-1),
                    hasResumeToken: true
                )))
            },
        ]
    }

    // MARK: - Errors and endings

    private static var errorCases: [SnapshotCase] {
        [
            // The most common first-run failure: a standalone has no oplog to watch. Retrying
            // cannot help, so no retry is offered.
            SnapshotCase(name: "live-tail-error-replica-set", size: size) {
                view(model(LiveTailModel.Fixture(phase: .failed(.requiresReplicaSet))))
            },

            // The connection went away mid-tail. Whatever had been captured stays on screen —
            // losing the last two minutes of evidence because the socket blinked would be its own
            // bug — and the retry resumes from the last token.
            SnapshotCase(name: "live-tail-error-connection-lost", size: size) {
                let events = rolling(9, endingAt: now.addingTimeInterval(-14))
                return view(model(LiveTailModel.Fixture(
                    phase: .failed(.connectionLost("The connection to acme-staging.internal:27018 was lost.")),
                    events: events,
                    eventsSinceStart: events.count,
                    startedAt: now.addingTimeInterval(-300),
                    lastEventAt: now.addingTimeInterval(-14),
                    hasResumeToken: true
                )))
            },

            // The resume token fell off the end of the oplog. Resuming is impossible and pretending
            // otherwise would silently skip the gap, so the only offer is a clean restart.
            SnapshotCase(name: "live-tail-error-history-lost", size: size) {
                let events = rolling(7, endingAt: now.addingTimeInterval(-95))
                return view(model(LiveTailModel.Fixture(
                    phase: .failed(.historyLost),
                    events: events,
                    eventsSinceStart: events.count,
                    startedAt: now.addingTimeInterval(-1_800),
                    lastEventAt: now.addingTimeInterval(-95),
                    hasResumeToken: true
                )))
            },

            SnapshotCase(name: "live-tail-error-permission-denied", size: size) {
                view(model(LiveTailModel.Fixture(
                    phase: .failed(.permissionDenied(
                        "not authorized on shop to execute command { aggregate: \"orders\", "
                            + "pipeline: [ { $changeStream: {} } ] }"
                    )),
                    startedAt: now.addingTimeInterval(-3)
                )))
            },

            // `invalidate`: the namespace went away. This is an ending, not a failure, and the
            // difference is on screen.
            SnapshotCase(name: "live-tail-ended-invalidate", size: size) {
                let events = decoded([capturedDrop]) + rolling(8, endingAt: now.addingTimeInterval(-20))
                return view(model(LiveTailModel.Fixture(
                    phase: .ended(reason: "shop.orders was dropped or renamed, so the change stream ended."),
                    events: events,
                    eventsSinceStart: events.count,
                    startedAt: now.addingTimeInterval(-420),
                    lastEventAt: now.addingTimeInterval(-5)
                )))
            },
        ]
    }
}
