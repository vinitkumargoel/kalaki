import AppKit
import Foundation
import MongoKitten
import XCTest

@testable import KalkiKit

/// The pure logic behind the Live Tail tab: the bounded ring buffer, the one-line event summary,
/// the server-side `$match` it builds, and the classification of the failures a change stream can
/// hand a user. None of it needs a server, and the ring buffer in particular must not — it is the
/// piece that decides whether watching a collection that takes five thousand writes a second costs
/// a few megabytes or the whole process.
///
/// The event fixtures are captured replies from the live `rs0` replica set, stored as the extended
/// JSON the server produced, so a summary that only reads well against an idealised event fails
/// here. The live behaviour of the tail itself is covered by `--selftest live-tail`.
final class LiveTailTests: XCTestCase {

    // MARK: - Captured events (live rs0, MongoDB 8, 2026-07-24)

    private static let insertEvent = """
    {
      "_id": { "_data": "826A63D1BB000000012B042C0100296E5A10046A3CF3124C1B4017BB3B12F72A3422C0463C6F7065726174696F6E54797065003C696E736572740046646F63756D656E744B65790046645F6964006468A1F0C2B4E19D0A3B9E4D1A000004" },
      "operationType": "insert",
      "clusterTime": { "$timestamp": { "t": 1784926651, "i": 1 } },
      "wallTime": { "$date": "2026-07-24T20:57:31.213Z" },
      "fullDocument": {
        "_id": { "$oid": "68a1f0c2b4e19d0a3b9e4d1a" },
        "status": "pending",
        "total": 128.5,
        "customer": { "tier": "gold", "email": "ada@example.com" },
        "couponCode": "SPRING10",
        "placedAt": { "$date": "2026-07-25T09:14:02.113Z" }
      },
      "ns": { "db": "kalki_capture_livetail", "coll": "orders" },
      "documentKey": { "_id": { "$oid": "68a1f0c2b4e19d0a3b9e4d1a" } }
    }
    """

    private static let updateEvent = """
    {
      "_id": { "_data": "826A63D1BB000000022B042C0100296E5A10046A3CF3124C1B4017BB3B12F72A3422C0463C6F7065726174696F6E54797065003C7570646174650046646F63756D656E744B65790046645F6964006468A1F0C2B4E19D0A3B9E4D1A000004" },
      "operationType": "update",
      "clusterTime": { "$timestamp": { "t": 1784926651, "i": 2 } },
      "wallTime": { "$date": "2026-07-24T20:57:31.230Z" },
      "fullDocument": null,
      "ns": { "db": "kalki_capture_livetail", "coll": "orders" },
      "documentKey": { "_id": { "$oid": "68a1f0c2b4e19d0a3b9e4d1a" } },
      "updateDescription": {
        "updatedFields": { "status": "paid", "paidAt": { "$date": "2026-07-25T09:14:07.902Z" } },
        "removedFields": [],
        "truncatedArrays": []
      }
    }
    """

    /// The `$unset` branch — the one that has to name what went away.
    private static let updateWithRemovalEvent = """
    {
      "_id": { "_data": "826A63D1C7000000022B042C0100296E5A100473E849C111204E0FB9ADF1D6C2091DB9463C6F7065726174696F6E54797065003C7570646174650046646F63756D656E744B65790046645F6964006468A1F0C2B4E19D0A3B9E4D1A000004" },
      "operationType": "update",
      "clusterTime": { "$timestamp": { "t": 1784926663, "i": 2 } },
      "wallTime": { "$date": "2026-07-24T20:57:43.926Z" },
      "ns": { "db": "kalki_capture_livetail", "coll": "orders" },
      "documentKey": { "_id": { "$oid": "68a1f0c2b4e19d0a3b9e4d1a" } },
      "updateDescription": {
        "updatedFields": { "status": "refunded" },
        "removedFields": [ "couponCode" ],
        "truncatedArrays": []
      }
    }
    """

    private static let replaceEvent = """
    {
      "_id": { "_data": "826A63D1BB000000032B042C0100296E5A10046A3CF3124C1B4017BB3B12F72A3422C0463C6F7065726174696F6E54797065003C7265706C6163650046646F63756D656E744B65790046645F6964006468A1F0C2B4E19D0A3B9E4D1A000004" },
      "operationType": "replace",
      "clusterTime": { "$timestamp": { "t": 1784926651, "i": 3 } },
      "wallTime": { "$date": "2026-07-24T20:57:31.245Z" },
      "fullDocument": {
        "_id": { "$oid": "68a1f0c2b4e19d0a3b9e4d1a" },
        "status": "shipped",
        "total": 128.5,
        "carrier": "DHL"
      },
      "ns": { "db": "kalki_capture_livetail", "coll": "orders" },
      "documentKey": { "_id": { "$oid": "68a1f0c2b4e19d0a3b9e4d1a" } }
    }
    """

    private static let deleteEvent = """
    {
      "_id": { "_data": "826A63D1BB000000042B042C0100296E5A10046A3CF3124C1B4017BB3B12F72A3422C0463C6F7065726174696F6E54797065003C64656C6574650046646F63756D656E744B65790046645F6964006468A1F0C2B4E19D0A3B9E4D1A000004" },
      "operationType": "delete",
      "clusterTime": { "$timestamp": { "t": 1784926651, "i": 4 } },
      "wallTime": { "$date": "2026-07-24T20:57:31.262Z" },
      "ns": { "db": "kalki_capture_livetail", "coll": "orders" },
      "documentKey": { "_id": { "$oid": "68a1f0c2b4e19d0a3b9e4d1a" } }
    }
    """

    private static let dropEvent = """
    {
      "_id": { "_data": "826A63D1D3000000012B042C0100296E5A100473E849C111204E0FB9ADF1D6C2091DB904" },
      "operationType": "drop",
      "clusterTime": { "$timestamp": { "t": 1784926675, "i": 1 } },
      "wallTime": { "$date": "2026-07-24T20:57:55.104Z" },
      "ns": { "db": "kalki_capture_livetail", "coll": "orders" }
    }
    """

    private func event(_ json: String) throws -> ChangeEvent {
        let document = try BSONBridge.parseRelaxed(json)
        return try XCTUnwrap(ChangeEvent(document: document), "the captured reply did not decode")
    }

    /// A distinct event per index, built from the captured insert so the shape stays real while the
    /// identity varies — the ring buffer has to be exercised with events it can tell apart.
    private func numberedEvents(_ count: Int) throws -> [ChangeEvent] {
        let template = try BSONBridge.parseRelaxed(Self.insertEvent)
        return try (0..<count).map { index in
            var document = template
            document["_id"] = ["_data": String(format: "826A63D1BB%08X", index)] as Document
            document["documentKey"] = ["_id": index] as Document
            document["fullDocument"] = ["_id": index, "status": "pending", "n": index] as Document
            return try XCTUnwrap(ChangeEvent(document: document))
        }
    }

    // MARK: - Ring buffer

    func testRingStartsEmpty() {
        let ring = LiveTailRing()
        XCTAssertEqual(ring.capacity, LiveTailRing.defaultCapacity)
        XCTAssertEqual(ring.count, 0)
        XCTAssertEqual(ring.droppedCount, 0)
        XCTAssertEqual(ring.receivedCount, 0)
        XCTAssertTrue(ring.isEmpty)
        XCTAssertFalse(ring.isFull)
        XCTAssertFalse(ring.hasDroppedEvents)
        XCTAssertEqual(ring.fillFraction, 0)
        XCTAssertTrue(ring.newestFirst.isEmpty)
        XCTAssertNil(ring.newest)
        XCTAssertNil(ring.oldest)
    }

    func testRingKeepsInsertionOrderNewestFirst() throws {
        var ring = LiveTailRing(capacity: LiveTailRing.minimumCapacity)
        let events = try numberedEvents(5)
        for event in events { ring.append(event) }

        XCTAssertEqual(ring.count, 5)
        XCTAssertEqual(ring.receivedCount, 5)
        XCTAssertEqual(ring.droppedCount, 0)
        XCTAssertEqual(ring.newestFirst.map(\.id), events.reversed().map(\.id))
        XCTAssertEqual(ring.newest?.id, events[4].id)
        XCTAssertEqual(ring.oldest?.id, events[0].id)
    }

    /// The correctness crux: at the cap, the oldest event is the one that goes.
    func testRingDropsOldestAtCapacity() throws {
        let capacity = LiveTailRing.minimumCapacity
        var ring = LiveTailRing(capacity: capacity)
        let events = try numberedEvents(capacity + 25)
        for event in events { ring.append(event) }

        XCTAssertEqual(ring.count, capacity)
        XCTAssertTrue(ring.isFull)
        XCTAssertEqual(ring.droppedCount, 25)
        XCTAssertEqual(ring.receivedCount, capacity + 25)
        XCTAssertTrue(ring.hasDroppedEvents)
        XCTAssertEqual(ring.fillFraction, 1)

        // Newest kept, oldest gone, and nothing in between reordered.
        XCTAssertEqual(ring.newest?.id, events[capacity + 24].id)
        XCTAssertEqual(ring.oldest?.id, events[25].id)
        XCTAssertEqual(ring.newestFirst.map(\.id), events[25...].reversed().map(\.id))
        XCTAssertEqual(ring.newestFirst.count, capacity)
    }

    /// Wrapping many times over must not corrupt the order — the index arithmetic is the only
    /// thing standing between this and a list that shuffles itself under load.
    func testRingSurvivesManyWraps() throws {
        let capacity = LiveTailRing.minimumCapacity
        var ring = LiveTailRing(capacity: capacity)
        let events = try numberedEvents(capacity * 7 + 3)
        for event in events { ring.append(event) }

        XCTAssertEqual(ring.count, capacity)
        XCTAssertEqual(ring.droppedCount, events.count - capacity)
        XCTAssertEqual(ring.newestFirst.map(\.id), events.suffix(capacity).reversed().map(\.id))
    }

    func testRingClearResetsCountersButNotCapacity() throws {
        var ring = LiveTailRing(capacity: LiveTailRing.minimumCapacity)
        for event in try numberedEvents(LiveTailRing.minimumCapacity + 10) { ring.append(event) }
        XCTAssertTrue(ring.hasDroppedEvents)

        ring.clear()
        XCTAssertTrue(ring.isEmpty)
        XCTAssertEqual(ring.count, 0)
        // The drop count goes with the events it describes: "10 dropped" about an empty buffer is
        // noise, not honesty.
        XCTAssertEqual(ring.droppedCount, 0)
        XCTAssertEqual(ring.receivedCount, 0)
        XCTAssertEqual(ring.capacity, LiveTailRing.minimumCapacity)
        XCTAssertTrue(ring.newestFirst.isEmpty)

        // Still usable afterwards, and still bounded.
        for event in try numberedEvents(3) { ring.append(event) }
        XCTAssertEqual(ring.count, 3)
    }

    func testRingClampsCapacity() {
        XCTAssertEqual(LiveTailRing.clamp(0), LiveTailRing.minimumCapacity)
        XCTAssertEqual(LiveTailRing.clamp(-500), LiveTailRing.minimumCapacity)
        XCTAssertEqual(LiveTailRing.clamp(1), LiveTailRing.minimumCapacity)
        XCTAssertEqual(LiveTailRing.clamp(2_000), 2_000)
        XCTAssertEqual(LiveTailRing.clamp(LiveTailRing.maximumCapacity + 1), LiveTailRing.maximumCapacity)
        XCTAssertEqual(LiveTailRing(capacity: 5).capacity, LiveTailRing.minimumCapacity)
        XCTAssertEqual(LiveTailRing(capacity: 10_000_000).capacity, LiveTailRing.maximumCapacity)
        // Every offered cap must survive the clamp unchanged, or the picker would silently lie.
        for capacity in LiveTailRing.offeredCapacities {
            XCTAssertEqual(LiveTailRing.clamp(capacity), capacity, "offered cap \(capacity)")
        }
    }

    func testRingGrowingCapacityKeepsEverything() throws {
        var ring = LiveTailRing(capacity: LiveTailRing.minimumCapacity)
        let events = try numberedEvents(LiveTailRing.minimumCapacity)
        for event in events { ring.append(event) }

        ring.setCapacity(500)
        XCTAssertEqual(ring.capacity, 500)
        XCTAssertEqual(ring.count, events.count)
        XCTAssertEqual(ring.droppedCount, 0)
        XCTAssertEqual(ring.newestFirst.map(\.id), events.reversed().map(\.id))
        XCTAssertFalse(ring.isFull)

        // The grown ring accepts more without dropping.
        for event in try numberedEvents(50) { ring.append(event) }
        XCTAssertEqual(ring.count, events.count + 50)
        XCTAssertEqual(ring.droppedCount, 0)
    }

    func testRingShrinkingCapacityKeepsNewestAndCountsTheLoss() throws {
        var ring = LiveTailRing(capacity: 500)
        let events = try numberedEvents(400)
        for event in events { ring.append(event) }

        ring.setCapacity(LiveTailRing.minimumCapacity)
        XCTAssertEqual(ring.capacity, LiveTailRing.minimumCapacity)
        XCTAssertEqual(ring.count, LiveTailRing.minimumCapacity)
        XCTAssertEqual(ring.droppedCount, 400 - LiveTailRing.minimumCapacity)
        XCTAssertEqual(ring.receivedCount, 400)
        XCTAssertEqual(
            ring.newestFirst.map(\.id),
            events.suffix(LiveTailRing.minimumCapacity).reversed().map(\.id)
        )
        // Still circular after the resize.
        for event in try numberedEvents(1) { ring.append(event) }
        XCTAssertEqual(ring.count, LiveTailRing.minimumCapacity)
        XCTAssertEqual(ring.droppedCount, 400 - LiveTailRing.minimumCapacity + 1)
    }

    func testRingSettingTheSameCapacityIsANoOp() throws {
        var ring = LiveTailRing(capacity: 500)
        let events = try numberedEvents(10)
        for event in events { ring.append(event) }
        ring.setCapacity(500)
        XCTAssertEqual(ring.count, 10)
        XCTAssertEqual(ring.droppedCount, 0)
        XCTAssertEqual(ring.newestFirst.map(\.id), events.reversed().map(\.id))
    }

    func testRingShrinkPreservesEarlierDropCount() throws {
        var ring = LiveTailRing(capacity: LiveTailRing.minimumCapacity)
        for event in try numberedEvents(LiveTailRing.minimumCapacity + 7) { ring.append(event) }
        XCTAssertEqual(ring.droppedCount, 7)

        ring.setCapacity(LiveTailRing.minimumCapacity + 400)
        XCTAssertEqual(ring.droppedCount, 7, "growing must not forget what was already lost")
        XCTAssertEqual(ring.count, LiveTailRing.minimumCapacity)
    }

    func testRingFillFraction() throws {
        var ring = LiveTailRing(capacity: 200)
        XCTAssertEqual(ring.fillFraction, 0)
        for event in try numberedEvents(50) { ring.append(event) }
        XCTAssertEqual(ring.fillFraction, 0.25, accuracy: 0.0001)
        for event in try numberedEvents(150) { ring.append(event) }
        XCTAssertEqual(ring.fillFraction, 1, accuracy: 0.0001)
    }

    // MARK: - Event summary

    func testInsertSummaryNamesFields() throws {
        let event = try event(Self.insertEvent)
        XCTAssertEqual(event.operation, .insert)
        XCTAssertEqual(
            LiveTailSummary.text(for: event),
            "status, total, customer, couponCode, +1 more"
        )
        // The key column renders the `_id` through the app's own display settings, so an ObjectId
        // is middle-truncated here exactly as it is in the Documents table.
        XCTAssertEqual(LiveTailSummary.keyText(for: event), "68a1f0c2b…3b9e4d1a")
        var full = DisplaySettings.default
        full.objectIdStyle = .full
        XCTAssertEqual(
            LiveTailSummary.keyText(for: event, settings: full),
            "68a1f0c2b4e19d0a3b9e4d1a"
        )
        XCTAssertEqual(LiveTailSummary.keyColorToken(for: event), BSONBridge.color(ObjectId()))
    }

    func testReplaceSummaryNamesTheNewShape() throws {
        let event = try event(Self.replaceEvent)
        XCTAssertEqual(event.operation, .replace)
        XCTAssertEqual(LiveTailSummary.text(for: event), "status, total, carrier")
    }

    /// The update summary is the server's own `updateDescription` — the only content a change
    /// stream carries without `fullDocument: updateLookup`.
    func testUpdateSummaryUsesTheServersDescription() throws {
        let event = try event(Self.updateEvent)
        XCTAssertEqual(event.operation, .update)
        XCTAssertEqual(LiveTailSummary.text(for: event), event.updateDescription?.summary)
        XCTAssertEqual(LiveTailSummary.text(for: event), "status, paidAt")
    }

    func testUpdateSummaryNamesRemovedFields() throws {
        let event = try event(Self.updateWithRemovalEvent)
        let summary = LiveTailSummary.text(for: event)
        XCTAssertTrue(summary.contains("status"), summary)
        XCTAssertTrue(summary.contains("couponCode"), "a removal must be named: \(summary)")
    }

    func testDeleteSummaryDoesNotInventADocument() throws {
        let event = try event(Self.deleteEvent)
        XCTAssertEqual(event.operation, .delete)
        XCTAssertNil(event.fullDocument)
        XCTAssertEqual(LiveTailSummary.text(for: event), "document deleted")
        // The key is still there even though the document is not — it is the only thing left to
        // identify what went.
        XCTAssertEqual(LiveTailSummary.keyText(for: event), "68a1f0c2b…3b9e4d1a")
    }

    /// Namespace-level events have no `documentKey`, so the namespace itself is the subject rather
    /// than an em dash where a key should be.
    func testDropSummaryFallsBackToTheNamespace() throws {
        let event = try event(Self.dropEvent)
        XCTAssertEqual(event.operation, .drop)
        XCTAssertEqual(LiveTailSummary.text(for: event), "collection orders dropped")
        XCTAssertEqual(LiveTailSummary.keyText(for: event), "kalki_capture_livetail.orders")
        XCTAssertEqual(LiveTailSummary.keyColorToken(for: event), .neutral)
    }

    func testEmptyUpdateDescriptionIsStated() throws {
        var document = try BSONBridge.parseRelaxed(Self.updateEvent)
        document["updateDescription"] = [
            "updatedFields": [:] as Document,
            "removedFields": Document.array([]),
            "truncatedArrays": Document.array([]),
        ] as Document
        let event = try XCTUnwrap(ChangeEvent(document: document))
        XCTAssertEqual(LiveTailSummary.text(for: event), "updated, no field changes reported")
    }

    func testInsertWithOnlyAnIDIsStated() throws {
        var document = try BSONBridge.parseRelaxed(Self.insertEvent)
        document["fullDocument"] = ["_id": "only"] as Document
        let event = try XCTUnwrap(ChangeEvent(document: document))
        XCTAssertEqual(LiveTailSummary.text(for: event), "only _id")
    }

    func testInsertWithoutAFullDocumentDoesNotClaimToKnowMore() throws {
        var document = try BSONBridge.parseRelaxed(Self.insertEvent)
        document["fullDocument"] = nil
        let event = try XCTUnwrap(ChangeEvent(document: document))
        XCTAssertEqual(LiveTailSummary.text(for: event), "document inserted")
    }

    func testRenameSummaryNamesTheDestination() throws {
        var document = try BSONBridge.parseRelaxed(Self.dropEvent)
        document["operationType"] = "rename"
        document["to"] = ["db": "kalki_capture_livetail", "coll": "orders_2026"] as Document
        let event = try XCTUnwrap(ChangeEvent(document: document))
        XCTAssertEqual(event.operation, .rename)
        XCTAssertEqual(
            LiveTailSummary.text(for: event),
            "renamed to kalki_capture_livetail.orders_2026"
        )
    }

    func testRenameWithoutADestinationDegradesGracefully() throws {
        var document = try BSONBridge.parseRelaxed(Self.dropEvent)
        document["operationType"] = "rename"
        let event = try XCTUnwrap(ChangeEvent(document: document))
        XCTAssertEqual(LiveTailSummary.text(for: event), "collection renamed")
    }

    func testInvalidateSummaryExplainsTheEnding() throws {
        var document = try BSONBridge.parseRelaxed(Self.dropEvent)
        document["operationType"] = "invalidate"
        let event = try XCTUnwrap(ChangeEvent(document: document))
        XCTAssertEqual(
            LiveTailSummary.text(for: event),
            "the tail ended — the collection was dropped or renamed"
        )
    }

    /// An event type newer than this build reaches the user by name rather than being swallowed.
    func testUnknownOperationIsShownByName() throws {
        var document = try BSONBridge.parseRelaxed(Self.dropEvent)
        document["operationType"] = "refineCollectionShardKey"
        let event = try XCTUnwrap(ChangeEvent(document: document))
        XCTAssertEqual(event.operation, .other("refineCollectionShardKey"))
        XCTAssertEqual(LiveTailSummary.text(for: event), "refineCollectionShardKey")
        XCTAssertEqual(LiveTailOperationLabel.badge(event.operation), "REFINECOLLECTIONSHARDKEY")
        XCTAssertEqual(LiveTailOperationLabel.spoken(event.operation), "refineCollectionShardKey")
    }

    func testShardKeyIsShownAlongsideTheID() throws {
        var document = try BSONBridge.parseRelaxed(Self.insertEvent)
        document["documentKey"] = ["_id": "o-1", "region": "eu"] as Document
        let event = try XCTUnwrap(ChangeEvent(document: document))
        XCTAssertEqual(LiveTailSummary.keyText(for: event), "o-1 · region=eu")
    }

    func testDocumentKeyWithoutAnIDStillReads() throws {
        var document = try BSONBridge.parseRelaxed(Self.insertEvent)
        document["documentKey"] = ["region": "eu"] as Document
        let event = try XCTUnwrap(ChangeEvent(document: document))
        XCTAssertEqual(LiveTailSummary.keyText(for: event), "region=eu")
    }

    func testOperationBadgeVocabulary() {
        XCTAssertEqual(LiveTailOperationLabel.badge(.insert), "INSERT")
        XCTAssertEqual(LiveTailOperationLabel.badge(.update), "UPDATE")
        XCTAssertEqual(LiveTailOperationLabel.badge(.replace), "REPLACE")
        XCTAssertEqual(LiveTailOperationLabel.badge(.delete), "DELETE")
        XCTAssertEqual(LiveTailOperationLabel.badge(.drop), "DROP")
        XCTAssertEqual(LiveTailOperationLabel.badge(.dropDatabase), "DROP DB")
        XCTAssertEqual(LiveTailOperationLabel.badge(.rename), "RENAME")
        XCTAssertEqual(LiveTailOperationLabel.badge(.invalidate), "INVALIDATE")
        XCTAssertEqual(LiveTailOperationLabel.spoken(.dropDatabase), "drop database")
        XCTAssertEqual(LiveTailOperationLabel.spoken(.insert), "insert")
    }

    // MARK: - Formatting

    func testAgeText() {
        XCTAssertEqual(LiveTailFormat.age(0), "now")
        XCTAssertEqual(LiveTailFormat.age(0.9), "now")
        XCTAssertEqual(LiveTailFormat.age(-5), "now", "a clock skew must not print a negative age")
        XCTAssertEqual(LiveTailFormat.age(1), "1s")
        XCTAssertEqual(LiveTailFormat.age(59), "59s")
        XCTAssertEqual(LiveTailFormat.age(60), "1m")
        XCTAssertEqual(LiveTailFormat.age(3_599), "59m")
        XCTAssertEqual(LiveTailFormat.age(3_600), "1h")
        XCTAssertEqual(LiveTailFormat.age(86_399), "23h")
        XCTAssertEqual(LiveTailFormat.age(86_400), "1d")
        XCTAssertEqual(LiveTailFormat.age(5 * 86_400), "5d")
    }

    func testAgeOfDate() {
        let now = Date(timeIntervalSince1970: 1_784_926_680)
        XCTAssertNil(LiveTailFormat.age(of: nil, now: now))
        XCTAssertEqual(LiveTailFormat.age(of: now.addingTimeInterval(-4), now: now), "4s")
        XCTAssertEqual(LiveTailFormat.age(of: now, now: now), "now")
    }

    func testRateText() {
        XCTAssertEqual(LiveTailFormat.rate(0), "0/s")
        XCTAssertEqual(LiveTailFormat.rate(-1), "0/s")
        XCTAssertEqual(LiveTailFormat.rate(0.4), "0.4/s")
        XCTAssertEqual(LiveTailFormat.rate(1), "1/s")
        XCTAssertEqual(LiveTailFormat.rate(9.94), "9.9/s")
        XCTAssertEqual(LiveTailFormat.rate(12.4), "12/s")
        XCTAssertEqual(LiveTailFormat.rate(999), "999/s")
        XCTAssertEqual(LiveTailFormat.rate(1_240), "1.2k/s")
        XCTAssertEqual(LiveTailFormat.rate(1_000_000), "1M/s")
    }

    func testCountText() {
        XCTAssertEqual(LiveTailFormat.count(0), "0")
        XCTAssertEqual(LiveTailFormat.count(999), "999")
        XCTAssertEqual(LiveTailFormat.count(2_000), "2,000")
        XCTAssertEqual(LiveTailFormat.count(1_248_003), "1,248,003")
    }

    // MARK: - Server-side filter

    func testDefaultFilterAsksTheServerForNothingExtra() throws {
        let filter = LiveTailFilter()
        XCTAssertFalse(filter.isActive)
        XCTAssertFalse(filter.isFilteringOperations)
        XCTAssertTrue(filter.isMatchBlank)
        XCTAssertNil(filter.summary)
        XCTAssertTrue(try filter.pipeline().isEmpty, "an unfiltered tail must not add a $match")
        XCTAssertNil(try filter.parsedMatch())
    }

    func testBlankMatchVariants() {
        XCTAssertTrue(LiveTailFilter(matchText: "").isMatchBlank)
        XCTAssertTrue(LiveTailFilter(matchText: "   \n ").isMatchBlank)
        XCTAssertTrue(LiveTailFilter(matchText: "{}").isMatchBlank)
        XCTAssertTrue(LiveTailFilter(matchText: "{ }").isMatchBlank)
        XCTAssertFalse(LiveTailFilter(matchText: "{ \"ns.coll\": \"orders\" }").isMatchBlank)
    }

    func testOperationFilterBuildsAnInStage() throws {
        let filter = LiveTailFilter(operations: [.insert, .delete])
        XCTAssertTrue(filter.isActive)
        let stages = try filter.pipeline()
        XCTAssertEqual(stages.count, 1)
        let inList = stages.first?["$match"] as? Document
        let types = (inList?["operationType"] as? Document)?["$in"] as? Document
        XCTAssertEqual(types?.values.compactMap { $0 as? String }, ["insert", "delete"])
        // Declaration order, not set order: the wire document must be stable across runs.
        XCTAssertEqual(filter.summary, "insert, delete")
    }

    func testUserMatchAloneIsSentVerbatim() throws {
        let filter = LiveTailFilter(matchText: "{ \"fullDocument.status\": \"paid\" }")
        let stages = try filter.pipeline()
        XCTAssertEqual(stages.count, 1)
        let match = stages.first?["$match"] as? Document
        XCTAssertEqual(match?["fullDocument.status"] as? String, "paid")
        XCTAssertNil(match?["$and"])
    }

    /// Merging the two conditions into one document would silently drop a user's own
    /// `operationType` clause, so they are combined with `$and`.
    func testBothConditionsAreCombinedWithAnd() throws {
        let filter = LiveTailFilter(
            operations: [.update],
            matchText: "{ \"operationType\": \"insert\" }"
        )
        let stages = try filter.pipeline()
        XCTAssertEqual(stages.count, 1)
        let conditions = (stages.first?["$match"] as? Document)?["$and"] as? Document
        let parts = conditions?.values.compactMap { $0 as? Document } ?? []
        XCTAssertEqual(parts.count, 2)
        XCTAssertNotNil(parts.first?["operationType"] as? Document, "the $in clause survives")
        XCTAssertEqual(parts.last?["operationType"] as? String, "insert", "the user's clause survives")
    }

    func testAnEmptyMatchDocumentIsNotSent() throws {
        let filter = LiveTailFilter(matchText: "{ }")
        XCTAssertTrue(try filter.pipeline().isEmpty)
    }

    func testUnparseableMatchThrows() {
        let filter = LiveTailFilter(matchText: "{ \"fullDocument.status\": ")
        XCTAssertThrowsError(try filter.pipeline()) { error in
            XCTAssertTrue(error is KalkiError, "the parse failure must already be classified")
        }
    }

    func testSelectingEveryOperationIsTheSameAsNoFilter() throws {
        var filter = LiveTailFilter(operations: [.insert])
        filter.selectAllOperations()
        XCTAssertFalse(filter.isFilteringOperations)
        XCTAssertTrue(try filter.pipeline().isEmpty)
    }

    func testToggleRefusesToEmptyTheOperationSet() {
        var filter = LiveTailFilter(operations: [.insert])
        filter.toggle(.insert)
        XCTAssertEqual(filter.operations, [.insert], "a tail filtered to nothing is a broken control")

        filter.toggle(.delete)
        XCTAssertEqual(filter.operations, [.insert, .delete])
        filter.toggle(.insert)
        XCTAssertEqual(filter.operations, [.delete])
    }

    func testFilterSummaryShowsBothParts() {
        let filter = LiveTailFilter(
            operations: [.insert, .delete],
            matchText: " { \"ns.coll\": \"orders\" } "
        )
        XCTAssertEqual(filter.summary, "insert, delete · { \"ns.coll\": \"orders\" }")
    }

    // MARK: - Faults

    func testReplicaSetRequiredIsRecognisedFromTheServerCode() {
        let fault = LiveTailFault.classify(.server(code: 40_573, message: "The $changeStream stage is only supported on replica sets"))
        XCTAssertEqual(fault, .requiresReplicaSet)
        XCTAssertEqual(fault.title, "Live Tail needs a replica set")
        XCTAssertTrue(fault.message.contains("replica set"), fault.message)
        // Retrying can only fail the same way, so nothing is offered.
        XCTAssertNil(fault.retry(hasResumeToken: false))
        XCTAssertNil(fault.retry(hasResumeToken: true))
    }

    func testHistoryLostOffersOnlyAFreshTail() {
        let fault = LiveTailFault.classify(.server(code: 286, message: "Resume of change stream was not possible"))
        XCTAssertEqual(fault, .historyLost)
        // Resuming is impossible; pretending otherwise would silently skip the gap.
        XCTAssertEqual(fault.retry(hasResumeToken: true), .restart)
        XCTAssertEqual(fault.retry(hasResumeToken: false), .restart)
        XCTAssertEqual(LiveTailRetry.restart.title, "Start a new tail")
    }

    func testFatalChangeStreamErrorOffersAFreshTail() {
        let fault = LiveTailFault.classify(.server(code: 280, message: "ChangeStreamFatalError"))
        XCTAssertEqual(fault, .fatal)
        XCTAssertEqual(fault.retry(hasResumeToken: true), .restart)
    }

    func testPermissionDeniedIsNotRetryable() {
        let denied = LiveTailFault.classify(.permissionDenied("not authorized on shop"))
        XCTAssertEqual(denied, .permissionDenied("not authorized on shop"))
        XCTAssertNil(denied.retry(hasResumeToken: true))
        XCTAssertEqual(denied.detail, "not authorized on shop")

        // An auth failure lands in the same bucket: both mean "this user may not do this".
        XCTAssertEqual(
            LiveTailFault.classify(.auth("Authentication failed")),
            .permissionDenied("Authentication failed")
        )
    }

    func testConnectionLostResumesWhenAResumeTokenExists() {
        let fault = LiveTailFault.classify(.network("Connection reset by peer"))
        XCTAssertEqual(fault, .connectionLost("Connection reset by peer"))
        XCTAssertEqual(fault.retry(hasResumeToken: true), .resume)
        // Without a token there is nothing to resume from, and the button must not claim otherwise.
        XCTAssertEqual(fault.retry(hasResumeToken: false), .restart)
        XCTAssertEqual(LiveTailRetry.resume.title, "Reconnect")
    }

    func testTimeoutIsAConnectionLoss() {
        let fault = LiveTailFault.classify(.timeout)
        guard case .connectionLost = fault else {
            return XCTFail("a timeout must read as a lost connection, got \(fault)")
        }
        XCTAssertEqual(fault.retry(hasResumeToken: true), .resume)
    }

    func testUnclassifiedServerErrorsKeepTheirOwnWords() {
        let error = KalkiError.server(code: 9, message: "FailedToParse: $match is not a document")
        let fault = LiveTailFault.classify(error)
        XCTAssertEqual(fault, .server(error))
        XCTAssertEqual(fault.title, error.headline)
        XCTAssertEqual(fault.detail, "code 9: FailedToParse: $match is not a document")
        // `KalkiError` calls every server refusal retryable, so the offer follows that one
        // classification (NFR-3) rather than second-guessing it per feature: the user edits the
        // filter and presses the button, which is better than a dead end with no way forward.
        XCTAssertEqual(fault.retry(hasResumeToken: true), .resume)
        XCTAssertEqual(fault.retry(hasResumeToken: false), .restart)
        // A parse failure is the app's own, and no button can help with it.
        XCTAssertNil(LiveTailFault.server(.parse("bad json", position: nil)).retry(hasResumeToken: true))
    }

    func testEveryFaultSaysSomethingAndNeverLeavesTheUserWaiting() {
        let faults: [LiveTailFault] = [
            .requiresReplicaSet,
            .historyLost,
            .fatal,
            .permissionDenied("denied"),
            .connectionLost("gone"),
            .server(.parse("bad json", position: nil)),
        ]
        for fault in faults {
            XCTAssertFalse(fault.title.isEmpty, "\(fault) has no headline")
            XCTAssertFalse(fault.message.isEmpty, "\(fault) has no explanation")
            XCTAssertFalse(fault.title.hasSuffix("."), "\(fault) headline should not end in a full stop")
        }
    }

    // MARK: - Zebra striping (must key off the event, not its position)

    /// The list is newest-first and grows at the head, so a stripe derived from an enumerated
    /// index flips every already-visible row's banding on every arrival. Banding must instead be a
    /// pure function of the event's own identity, unaffected by anything prepended ahead of it.
    func testBandingDoesNotChangeWhenEventsArePrependedAheadOfIt() throws {
        let events = try numberedEvents(6)
        var ring = LiveTailRing(capacity: 10)
        ring.append(events[0])
        let bandBeforeShift = LiveTailBanding.isStriped(for: events[0])

        // Prepending five more events pushes events[0] from newestFirst[0] to newestFirst[5] --
        // exactly the reshuffle that broke a positional `index.isMultiple(of: 2)`.
        for event in events[1...] { ring.append(event) }
        XCTAssertEqual(ring.newestFirst.last?.id, events[0].id, "events[0] should now be the oldest")

        XCTAssertEqual(
            bandBeforeShift, LiveTailBanding.isStriped(for: events[0]),
            "banding must stay put for a given event regardless of where new arrivals push it"
        )
    }

    /// A degenerate "always striped" (or never-striped) implementation would trivially satisfy
    /// the stability test above while no longer looking like a zebra table at all.
    func testBandingStillVariesAcrossDistinctEvents() throws {
        let events = try numberedEvents(12)
        let bands = Set(events.map { LiveTailBanding.isStriped(for: $0) })
        XCTAssertEqual(bands, [true, false], "striping should still alternate across distinct events")
    }

    // MARK: - Copy watch must not swallow a filter parse error (Finding 3)

    @MainActor
    private func makeModel(toasts: ToastCenter) -> LiveTailModel {
        let profile = ConnectionProfile(
            name: "acme-staging",
            environment: .staging,
            uriString: "mongodb://acme-staging.internal:27018/?replicaSet=rs0"
        )
        return LiveTailModel(
            session: MongoSession(profile: profile, secret: nil),
            profile: profile,
            target: TabTarget(connectionID: profile.id, database: "shop", collection: "orders"),
            toasts: toasts
        )
    }

    @MainActor
    func testCopyWatchRefusesToCopyWhileTheFilterCannotParse() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("unrelated clipboard contents", forType: .string)

        let toasts = ToastCenter()
        let model = makeModel(toasts: toasts)
        var fixture = LiveTailModel.Fixture()
        fixture.filter = LiveTailFilter(
            operations: [.insert],
            matchText: "{ \"fullDocument.status\": "
        )
        fixture.filterError = "unterminated document"
        model.installFixture(fixture)

        model.copyCommand()

        XCTAssertEqual(
            NSPasteboard.general.string(forType: .string), "unrelated clipboard contents",
            "an invalid filter must leave the clipboard untouched rather than copy watch([])"
        )
        XCTAssertEqual(toasts.toasts.count, 1)
        let toast = try? XCTUnwrap(toasts.toasts.first)
        XCTAssertEqual(toast?.tone, .error)
        XCTAssertTrue(
            toast?.message.contains("filter") ?? false,
            "the toast must say the copy did not happen because of the filter, not report success"
        )
    }

    @MainActor
    func testCopyWatchSucceedsAndReportsSuccessWithAValidFilter() {
        let toasts = ToastCenter()
        let model = makeModel(toasts: toasts)
        var fixture = LiveTailModel.Fixture()
        fixture.filter = LiveTailFilter(operations: [.insert], matchText: "{ \"fullDocument.status\": \"paid\" }")
        fixture.filterError = nil
        model.installFixture(fixture)

        model.copyCommand()

        let copied = NSPasteboard.general.string(forType: .string) ?? ""
        XCTAssertTrue(copied.contains(".watch("), "should have copied a real watch() command")
        XCTAssertTrue(copied.contains("fullDocument.status"), "the $match must reach the clipboard")
        XCTAssertFalse(copied.contains("watch([])"), "a valid filter must not collapse to an empty pipeline")
        XCTAssertEqual(toasts.toasts.last?.tone, .success)
    }
}
