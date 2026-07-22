import Foundation
import MongoKitten

/// End-to-end self-tests for import / export, run against the live server at
/// `mongodb://127.0.0.1:27017`.
///
///     swift run Kalaki --selftest import-export
///
/// Registration: the integrator adds `+ ImportExportSelfTests.cases` to `Registry.selfTests`.
///
/// **Reads come from the seeded `shop.orders`; every write goes to `kalaki_test_t24`.** The seeded
/// databases are never mutated — several other feature areas assert on their exact counts. The
/// last case drops `kalaki_test_t24`, so a completed run leaves the server exactly as it found it.
enum ImportExportSelfTests {

    static let area = "import-export"

    /// The one database this task writes to.
    static let scratchDatabase = DevServers.scratchDatabase(forTask: "t24")

    /// Documents in the round-trip proof (the task's acceptance number).
    static let roundTripSize = 50_000

    // MARK: - Harness

    /// A connected session against the standalone dev server.
    static func session(
        database: String,
        readOnly: Bool = false,
        name: String = "t24"
    ) -> MongoSession {
        var profile = ConnectionProfile(
            name: name,
            environment: .dev,
            uriString: DevServers.standalone(database: database)
        )
        profile.isReadOnly = readOnly
        profile.advanced.connectTimeoutMS = 8_000
        profile.advanced.socketTimeoutMS = 120_000
        return MongoSession(profile: profile, secret: nil)
    }

    /// A scratch directory that is removed when `body` returns, however it returns.
    static func withTemporaryDirectory<T>(_ body: (URL) async throws -> T) async throws -> T {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-t24-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let value = try await body(directory)
            try? FileManager.default.removeItem(at: directory)
            return value
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    /// Highest value seen, from whatever thread reports it.
    final class Peak: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: Int64

        init(value: Int64) { storage = value }

        func observe(_ candidate: Int64) {
            lock.lock()
            if candidate > storage { storage = candidate }
            lock.unlock()
        }

        var value: Int64 {
            lock.lock(); defer { lock.unlock() }
            return storage
        }
    }

    /// Progress sink that keeps the last update and the number of updates seen.
    final class ProgressLog: @unchecked Sendable {
        private let lock = NSLock()
        private var updates: [TransferProgress] = []

        var callback: @Sendable (TransferProgress) -> Void {
            { [self] update in
                lock.lock()
                updates.append(update)
                lock.unlock()
            }
        }

        var all: [TransferProgress] {
            lock.lock(); defer { lock.unlock() }
            return updates
        }

        var last: TransferProgress? { all.last }
        var count: Int { all.count }
    }

    /// The `_id` of the `n`-th document of `shop.orders` in `_id` order, so a filter can select
    /// exactly `n` real documents out of the 1.2 M seeded ones.
    static func boundaryID(session: MongoSession, nth: Int) async throws -> Primitive {
        var query = QuerySpec(db: DevServers.Seeded.shop, coll: DevServers.Seeded.ordersCollection)
        query.sort = ["_id": Int32(1)]
        query.skip = nth - 1
        query.limit = 1
        let page = try await session.runQuery(query)
        let document = try expectUnwrap(page.docs.first, "shop.orders document #\(nth)")
        return try expectUnwrap(document["_id"], "_id of shop.orders document #\(nth)")
    }

    /// `{_id: {$lte: boundary}}` — exactly the first `nth` documents of `shop.orders`.
    static func slice(upTo boundary: Primitive) -> BSONDocument {
        ["_id": ["$lte": boundary] as BSONDocument]
    }

    /// Canonical wire bytes of a document, with Kalaki's decimal128 sentinels turned back into
    /// real `0x13` elements — the definition of "byte-equivalent in BSON terms" used below.
    static func wireBytes(_ document: BSONDocument) -> Data {
        RawBSON.encodingDecimal128(document).makeData()
    }

    /// This process's resident set size, so a streaming claim can be measured rather than asserted.
    static func residentBytes() -> Int64 {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<mach_task_basic_info>.size / MemoryLayout<natural_t>.size
        )
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { raw in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), raw, &count)
            }
        }
        return status == KERN_SUCCESS ? Int64(info.resident_size) : 0
    }

    /// Writes an NDJSON file of roughly `megabytes` MB without ever holding it in memory.
    static func writeLargeNDJSON(to url: URL, megabytes: Int) throws -> Int {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }

        let padding = String(repeating: "abcdefghij", count: 380)   // ~3.8 KB of payload
        var rows = 0
        var written = 0
        let target = megabytes * 1_024 * 1_024
        while written < target {
            var chunk = ""
            chunk.reserveCapacity(1_024 * 1_024)
            for _ in 0 ..< 256 {
                chunk += "{\"seq\": \(rows), \"pad\": \"\(padding)\"}\n"
                rows += 1
            }
            let data = Data(chunk.utf8)
            try handle.write(contentsOf: data)
            written += data.count
        }
        return rows
    }

    static func write(_ text: String, to url: URL) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    static func read(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - Cases

    static var cases: [SelfTestCase] {
        exportCases + importCases + wiringCases + roundTripCases + teardownCases
    }

    // MARK: Export (IMPEX-1, IMPEX-3)

    private static var exportCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "export-json-array-canonical") {
                let source = session(database: DevServers.Seeded.shop)
                try await source.connect()
                defer { Task { await source.disconnect() } }

                let boundary = try await boundaryID(session: source, nth: 500)
                var query = QuerySpec(
                    db: DevServers.Seeded.shop,
                    coll: DevServers.Seeded.ordersCollection,
                    filter: slice(upTo: boundary)
                )
                query.limit = 200

                try await withTemporaryDirectory { directory in
                    let url = directory.appendingPathComponent("orders.json")
                    var options = ExportOptions()
                    options.format = .jsonArray
                    options.flavor = .canonical
                    options.isPretty = false
                    options.batchSize = 200

                    let log = ProgressLog()
                    let outcome = try await ExportEngine.run(
                        session: source,
                        request: ExportRequest(
                            query: query,
                            options: options,
                            destination: url,
                            expectedTotal: 500
                        ),
                        progress: log.callback
                    )

                    try expectEqual(outcome.documentsWritten, 500, "documents written")
                    try expect(outcome.bytesWritten > 100_000, "file should be substantial, got \(outcome.bytesWritten) bytes")
                    try expect(log.count >= 4, "progress should be reported per batch, got \(log.count) updates")
                    try expectEqual(Int(log.last?.total ?? -1), 500, "progress total")

                    let text = try read(url)
                    try expect(text.hasPrefix("["), "a JSON array export starts with '['")
                    try expect(text.hasSuffix("]\n") || text.hasSuffix("]"), "a JSON array export ends with ']'")

                    let parsed = try BSONBridge.parseRelaxedPipeline(text)
                    try expectEqual(parsed.count, 500, "documents parsed back out of the file")

                    // Byte-equivalence of the first document against what the server holds.
                    let page = try await source.runQuery({
                        var probe = query
                        probe.sort = ["_id": Int32(1)]
                        probe.limit = 1
                        return probe
                    }())
                    let original = try expectUnwrap(page.docs.first, "first source document")
                    try expect(
                        wireBytes(parsed[0]) == wireBytes(original),
                        "canonical JSON round-trip of the first document is not byte-equivalent"
                    )
                }
            },

            SelfTestCase(area: area, name: "export-ndjson-line-per-document") {
                let source = session(database: DevServers.Seeded.shop)
                try await source.connect()
                defer { Task { await source.disconnect() } }

                let boundary = try await boundaryID(session: source, nth: 300)
                let query = QuerySpec(
                    db: DevServers.Seeded.shop,
                    coll: DevServers.Seeded.ordersCollection,
                    filter: slice(upTo: boundary)
                )

                try await withTemporaryDirectory { directory in
                    let url = directory.appendingPathComponent("orders.ndjson")
                    var options = ExportOptions()
                    options.format = .ndjson
                    options.flavor = .canonical
                    options.batchSize = 100

                    let outcome = try await ExportEngine.run(
                        session: source,
                        request: ExportRequest(query: query, options: options, destination: url, expectedTotal: 300),
                        progress: { _ in }
                    )
                    try expectEqual(outcome.documentsWritten, 300, "documents written")

                    let lines = try read(url).split(separator: "\n", omittingEmptySubsequences: true)
                    try expectEqual(lines.count, 300, "NDJSON lines")
                    for line in lines.prefix(20) {
                        try expect(line.hasPrefix("{") && line.hasSuffix("}"), "every NDJSON line is one document")
                    }
                }
            },

            SelfTestCase(area: area, name: "export-csv-flattens-dot-paths") {
                let source = session(database: DevServers.Seeded.shop)
                try await source.connect()
                defer { Task { await source.disconnect() } }

                let boundary = try await boundaryID(session: source, nth: 120)
                var probe = QuerySpec(
                    db: DevServers.Seeded.shop,
                    coll: DevServers.Seeded.ordersCollection,
                    filter: slice(upTo: boundary)
                )
                probe.limit = 50
                let sample = try await source.runQuery(probe)
                let paths = BSONFlatten.unionOfLeafPaths(sample.docs)
                try expect(paths.contains("customer.address.city"), "leaf paths should flatten nested documents, got \(paths)")
                try expect(paths.contains("total"), "leaf paths should include total, got \(paths)")

                try await withTemporaryDirectory { directory in
                    let url = directory.appendingPathComponent("orders.csv")
                    var options = ExportOptions()
                    options.format = .csv
                    options.batchSize = 60
                    options.csv.fields = ["_id", "status", "total", "customer.name", "customer.address.city", "items"]
                        .map { CSVExportField(path: $0) }

                    var query = probe
                    query.limit = 60
                    let outcome = try await ExportEngine.run(
                        session: source,
                        request: ExportRequest(query: query, options: options, destination: url, expectedTotal: 120),
                        progress: { _ in }
                    )
                    try expectEqual(outcome.documentsWritten, 120, "documents written")

                    let lines = try read(url).split(separator: "\n", omittingEmptySubsequences: true)
                    try expectEqual(lines.count, 121, "header row plus one row per document")
                    try expectEqual(
                        String(lines[0]),
                        "_id,status,total,customer.name,customer.address.city,items",
                        "header row"
                    )
                    let firstRow = CSVLine.split(String(lines[1]), delimiter: ",")
                    try expectEqual(firstRow.count, 6, "cells in the first row")
                    try expect(firstRow[0].count == 24, "the _id cell should be a 24-char hex ObjectId, got '\(firstRow[0])'")
                    try expect(firstRow[5].hasPrefix("["), "an array cell is written as JSON, got '\(firstRow[5])'")
                }
            },

            SelfTestCase(area: area, name: "export-query-results-scope") {
                let source = session(database: DevServers.Seeded.shop)
                try await source.connect()
                defer { Task { await source.disconnect() } }

                let boundary = try await boundaryID(session: source, nth: 2_000)
                let filter: BSONDocument = [
                    "$and": BSONDocument.array([
                        slice(upTo: boundary),
                        ["status": "pending"] as BSONDocument,
                    ])
                ]
                let expected = try await source.countDocuments(
                    db: DevServers.Seeded.shop,
                    coll: DevServers.Seeded.ordersCollection,
                    filter: filter,
                    timeoutMS: 20_000
                )
                try expect(expected.value > 0, "the pending slice should not be empty")

                try await withTemporaryDirectory { directory in
                    let url = directory.appendingPathComponent("pending.ndjson")
                    var options = ExportOptions()
                    options.format = .ndjson
                    options.flavor = .relaxed
                    options.batchSize = 250

                    var query = QuerySpec(
                        db: DevServers.Seeded.shop,
                        coll: DevServers.Seeded.ordersCollection,
                        filter: filter
                    )
                    // The Documents tab's page limit must not cap the export.
                    query.limit = 50

                    let outcome = try await ExportEngine.run(
                        session: source,
                        request: ExportRequest(
                            query: query,
                            options: options,
                            destination: url,
                            expectedTotal: Int(expected.value)
                        ),
                        progress: { _ in }
                    )
                    try expectEqual(outcome.documentsWritten, Int(expected.value), "documents written for the filtered scope")
                }
            },

            SelfTestCase(area: area, name: "export-sorted-scope-uses-skip-paging") {
                let source = session(database: DevServers.Seeded.shop)
                try await source.connect()
                defer { Task { await source.disconnect() } }

                let boundary = try await boundaryID(session: source, nth: 400)
                var query = QuerySpec(
                    db: DevServers.Seeded.shop,
                    coll: DevServers.Seeded.ordersCollection,
                    filter: slice(upTo: boundary)
                )
                query.sort = ["placedAt": Int32(-1)]
                query.limit = 100

                let stream = ExportDocumentStream(session: source, query: query, batchSize: 100)
                try expect(!stream.isKeysetPaged, "a user sort must be honoured, so keyset paging is off")

                var identifiers: [String] = []
                var placedAt: [Date] = []
                while true {
                    let batch = try await stream.nextBatch()
                    if batch.isEmpty { break }
                    for document in batch {
                        identifiers.append(BSONBridge.extendedJSON(value: document["_id"] ?? Null(), flavor: .canonical, pretty: false))
                        if let date = document["placedAt"] as? Date { placedAt.append(date) }
                    }
                }
                try expectEqual(identifiers.count, 400, "documents paged")
                try expectEqual(Set(identifiers).count, 400, "skip/limit paging must not repeat or drop a document")
                try expect(placedAt.count == 400, "every seeded order has placedAt")
                try expect(zip(placedAt, placedAt.dropFirst()).allSatisfy { $0 >= $1 }, "the user's descending sort is preserved")
            },

            SelfTestCase(area: area, name: "export-cancel-deletes-partial-file") {
                let source = session(database: DevServers.Seeded.shop)
                try await source.connect()
                defer { Task { await source.disconnect() } }

                let boundary = try await boundaryID(session: source, nth: 40_000)
                var query = QuerySpec(
                    db: DevServers.Seeded.shop,
                    coll: DevServers.Seeded.ordersCollection,
                    filter: slice(upTo: boundary)
                )
                query.limit = 200

                try await withTemporaryDirectory { directory in
                    let url = directory.appendingPathComponent("cancelled.ndjson")
                    var options = ExportOptions()
                    options.format = .ndjson
                    options.batchSize = 200

                    let log = ProgressLog()
                    let task = Task {
                        try await ExportEngine.run(
                            session: source,
                            request: ExportRequest(query: query, options: options, destination: url, expectedTotal: 40_000),
                            progress: log.callback
                        )
                    }

                    // Let it get going, then pull the plug.
                    var waited = 0
                    while (log.last?.processed ?? 0) < 400, waited < 200 {
                        try await Task.sleep(nanoseconds: 20_000_000)
                        waited += 1
                    }
                    try expect((log.last?.processed ?? 0) > 0, "the export should have written something before cancelling")
                    task.cancel()

                    do {
                        let outcome = try await task.value
                        throw SelfTestFailure("cancelling should throw, but the export finished with \(outcome.documentsWritten) documents")
                    } catch let error as KalakiError {
                        try expectEqual(error, .cancelled, "cancelled export error")
                    }

                    try expect(
                        !FileManager.default.fileExists(atPath: url.path),
                        "the partial file must be deleted when an export is cancelled"
                    )
                }
            },

            SelfTestCase(area: area, name: "export-file-contains-no-credentials") {
                // IMPEX-5: the file holds documents, never anything from the connection string.
                var profile = ConnectionProfile(
                    name: "t24-auth",
                    environment: .dev,
                    uriString: DevServers.authRoot
                )
                profile.advanced.connectTimeoutMS = 8_000
                let authed = MongoSession(profile: profile, secret: nil)
                try await authed.connect()
                defer { Task { await authed.disconnect() } }

                // The auth server holds no seeded application data, so the export runs against
                // the one namespace root can always read there. What matters is the file.
                var query = QuerySpec(db: "admin", coll: "system.version")
                query.limit = 50

                try await withTemporaryDirectory { directory in
                    let url = directory.appendingPathComponent("authed.json")
                    var options = ExportOptions()
                    options.format = .jsonArray
                    options.flavor = .relaxed
                    options.batchSize = 50

                    let outcome = try await ExportEngine.run(
                        session: authed,
                        request: ExportRequest(query: query, options: options, destination: url, expectedTotal: nil),
                        progress: { _ in }
                    )
                    try expect(outcome.documentsWritten > 0, "the authenticated export wrote nothing")

                    let text = try read(url)
                    for secret in ["kalaki-pw", "reader-pw", "authSource", "mongodb://", "@127.0.0.1"] {
                        try expect(
                            !text.contains(secret),
                            "an exported file must never contain '\(secret)'"
                        )
                    }
                }
            },
        ]
    }

    // MARK: Import (IMPEX-2, IMPEX-3)

    private static var importCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "import-ndjson-reports-bad-rows") {
                let target = session(database: scratchDatabase)
                try await target.connect()
                defer { Task { await target.disconnect() } }
                let collection = "bad-rows"
                try? await target.dropCollection(db: scratchDatabase, coll: collection)

                try await withTemporaryDirectory { directory in
                    let url = directory.appendingPathComponent("mixed.ndjson")
                    try write(
                        """
                        {"sku": "A-1", "qty": 1}
                        {"sku": "A-2", "qty": 2}
                        {"sku": "A-3", "qty": }
                        not json at all
                        {"sku": "A-4", "qty": 4}
                        {"sku": "A-5", "qty": 5}
                        """,
                        to: url
                    )

                    var options = ImportOptions()
                    options.format = .ndjson
                    options.batchSize = 2

                    let summary = try await ImportEngine.run(
                        session: target,
                        request: ImportRequest(
                            url: url,
                            database: scratchDatabase,
                            collection: collection,
                            options: options
                        ),
                        progress: { _ in }
                    )

                    try expectEqual(summary.inserted, 4, "good rows inserted")
                    try expectEqual(summary.failed, 2, "bad rows reported")
                    try expectEqual(summary.rowsRead, 6, "rows read")
                    try expectEqual(summary.errors.count, 2, "collected errors")
                    try expect(
                        summary.errors.allSatisfy { !$0.message.isEmpty && !$0.excerpt.isEmpty },
                        "every row error names what went wrong and quotes the row"
                    )
                    try expect(
                        summary.errors.map(\.row) == summary.errors.map(\.row).sorted(),
                        "row errors are reported in file order"
                    )

                    let count = try await target.countDocuments(
                        db: scratchDatabase, coll: collection, filter: nil
                    )
                    try expectEqual(Int(count.value), 4, "documents actually in the collection")
                    try await target.dropCollection(db: scratchDatabase, coll: collection)
                }
            },

            SelfTestCase(area: area, name: "import-csv-typed-mapping") {
                let target = session(database: scratchDatabase)
                try await target.connect()
                defer { Task { await target.disconnect() } }
                let collection = "csv-typed"
                try? await target.dropCollection(db: scratchDatabase, coll: collection)

                try await withTemporaryDirectory { directory in
                    let url = directory.appendingPathComponent("typed.csv")
                    try write(
                        """
                        id,status,total,paid,placed,city,qty
                        68a1f0c2b41d9e2f3b9e4d1a,pending,249.50,true,2024-05-18T04:00:00Z,Nairobi,3
                        68a1f0c2b41d9e2f3b9e4d1b,paid,88.00,false,2024-05-19T06:12:44Z,Lisbon,1
                        """,
                        to: url
                    )

                    var options = ImportOptions()
                    options.format = .csv
                    options.hasHeaderRow = true
                    options.delimiter = .comma
                    options.mappings = [
                        CSVColumnMapping(column: "id", field: "_id", type: .objectId),
                        CSVColumnMapping(column: "status", field: "status", type: .string),
                        CSVColumnMapping(column: "total", field: "total", type: .decimal),
                        CSVColumnMapping(column: "paid", field: "paid", type: .bool),
                        CSVColumnMapping(column: "placed", field: "placedAt", type: .date),
                        CSVColumnMapping(column: "city", field: "customer.address.city", type: .string),
                        CSVColumnMapping(column: "qty", field: "qty", type: .int),
                    ]

                    let summary = try await ImportEngine.run(
                        session: target,
                        request: ImportRequest(
                            url: url,
                            database: scratchDatabase,
                            collection: collection,
                            options: options
                        ),
                        progress: { _ in }
                    )
                    try expectEqual(summary.inserted, 2, "rows inserted")
                    try expectEqual(summary.failed, 0, "rows failed")

                    var query = QuerySpec(db: scratchDatabase, coll: collection)
                    query.sort = ["_id": Int32(1)]
                    query.limit = 10
                    let page = try await target.runQuery(query)
                    try expectEqual(page.docs.count, 2, "documents read back")

                    let first = page.docs[0]
                    let identifier = try expectUnwrap(first["_id"] as? ObjectId, "_id should be an ObjectId")
                    try expectEqual(identifier.hexString, "68a1f0c2b41d9e2f3b9e4d1a", "mapped ObjectId")
                    try expect(first["paid"] as? Bool == true, "bool column")
                    try expect(first["qty"] as? Int32 == 3, "int column narrows to Int32, got \(String(describing: first["qty"]))")
                    try expect(first["placedAt"] is Date, "date column, got \(String(describing: first["placedAt"]))")

                    let nested = try expectUnwrap(first["customer"] as? BSONDocument, "dot path should build a subdocument")
                    let address = try expectUnwrap(nested["address"] as? BSONDocument, "second level of the dot path")
                    try expect(address["city"] as? String == "Nairobi", "leaf of the dot path")

                    let decimalText = BSONBridge.extendedJSON(
                        value: try expectUnwrap(first["total"], "total"),
                        flavor: .canonical,
                        pretty: false
                    )
                    try expect(
                        decimalText.contains("$numberDecimal") && decimalText.contains("249.50"),
                        "decimal column should land as decimal128, got \(decimalText)"
                    )

                    try await target.dropCollection(db: scratchDatabase, coll: collection)
                }
            },

            SelfTestCase(area: area, name: "import-csv-bad-cell-names-its-row") {
                let target = session(database: scratchDatabase)
                try await target.connect()
                defer { Task { await target.disconnect() } }
                let collection = "csv-bad-cell"
                try? await target.dropCollection(db: scratchDatabase, coll: collection)

                try await withTemporaryDirectory { directory in
                    let url = directory.appendingPathComponent("bad.csv")
                    try write(
                        """
                        sku,total
                        A-1,10.00
                        A-2,n/a
                        A-3,30.00
                        A-4,25.00,extra
                        """,
                        to: url
                    )

                    var options = ImportOptions()
                    options.format = .csv
                    options.mappings = [
                        CSVColumnMapping(column: "sku", field: "sku", type: .string),
                        CSVColumnMapping(column: "total", field: "total", type: .decimal),
                    ]

                    let summary = try await ImportEngine.run(
                        session: target,
                        request: ImportRequest(
                            url: url,
                            database: scratchDatabase,
                            collection: collection,
                            options: options
                        ),
                        progress: { _ in }
                    )
                    try expectEqual(summary.inserted, 2, "good rows inserted")
                    try expectEqual(summary.failed, 2, "bad rows reported")
                    // Line 1 is the header, so the bad cell is line 3 and the ragged row line 5 —
                    // the numbers a user sees in an editor.
                    try expectEqual(summary.errors.map(\.row), [3, 5], "the reported rows are file line numbers")
                    try expect(
                        summary.errors[0].message.contains("total"),
                        "a coercion error names the column, got '\(summary.errors[0].message)'"
                    )
                    try expect(
                        summary.errors[1].message.contains("ragged"),
                        "a row with too many cells is reported as ragged, got '\(summary.errors[1].message)'"
                    )
                    try await target.dropCollection(db: scratchDatabase, coll: collection)
                }
            },

            SelfTestCase(area: area, name: "import-upsert-on-id-replaces") {
                let target = session(database: scratchDatabase)
                try await target.connect()
                defer { Task { await target.disconnect() } }
                let collection = "upsert"
                try? await target.dropCollection(db: scratchDatabase, coll: collection)

                try await withTemporaryDirectory { directory in
                    let first = directory.appendingPathComponent("first.ndjson")
                    try write(
                        """
                        {"_id": {"$oid": "68a1f0c2b41d9e2f3b9e4d01"}, "status": "pending", "seq": 1}
                        {"_id": {"$oid": "68a1f0c2b41d9e2f3b9e4d02"}, "status": "pending", "seq": 2}
                        """,
                        to: first
                    )
                    var options = ImportOptions()
                    options.format = .ndjson
                    options.mode = .insert

                    let inserted = try await ImportEngine.run(
                        session: target,
                        request: ImportRequest(url: first, database: scratchDatabase, collection: collection, options: options),
                        progress: { _ in }
                    )
                    try expectEqual(inserted.inserted, 2, "first pass inserts")

                    // Same _ids, new values, plus one new document.
                    let second = directory.appendingPathComponent("second.ndjson")
                    try write(
                        """
                        {"_id": {"$oid": "68a1f0c2b41d9e2f3b9e4d01"}, "status": "paid", "seq": 1}
                        {"_id": {"$oid": "68a1f0c2b41d9e2f3b9e4d02"}, "status": "paid", "seq": 2}
                        {"_id": {"$oid": "68a1f0c2b41d9e2f3b9e4d03"}, "status": "paid", "seq": 3}
                        """,
                        to: second
                    )
                    options.mode = .upsertOnID
                    let upserted = try await ImportEngine.run(
                        session: target,
                        request: ImportRequest(url: second, database: scratchDatabase, collection: collection, options: options),
                        progress: { _ in }
                    )
                    try expectEqual(upserted.failed, 0, "upsert should not fail on existing _ids")
                    try expectEqual(upserted.upserted, 2, "existing documents replaced")
                    try expectEqual(upserted.inserted, 1, "new document inserted")

                    let count = try await target.countDocuments(db: scratchDatabase, coll: collection, filter: nil)
                    try expectEqual(Int(count.value), 3, "documents after the upsert pass")

                    let paid = try await target.countDocuments(
                        db: scratchDatabase, coll: collection, filter: ["status": "paid"]
                    )
                    try expectEqual(Int(paid.value), 3, "every document should now be paid")

                    // Inserting the same _ids again is a duplicate-key error per row, not a crash.
                    options.mode = .insert
                    let duplicates = try await ImportEngine.run(
                        session: target,
                        request: ImportRequest(url: second, database: scratchDatabase, collection: collection, options: options),
                        progress: { _ in }
                    )
                    try expectEqual(duplicates.inserted, 0, "no duplicates should land")
                    try expectEqual(duplicates.failed, 3, "every duplicate row is reported")
                    try expect(
                        duplicates.errors.allSatisfy { $0.message.lowercased().contains("duplicate") || $0.message.contains("E11000") },
                        "duplicate rows say so: \(duplicates.errors.map(\.message))"
                    )

                    try await target.dropCollection(db: scratchDatabase, coll: collection)
                }
            },

            SelfTestCase(area: area, name: "import-read-only-is-refused") {
                // CONN-8: the session refuses the write, and every row says why.
                let reader = session(database: scratchDatabase, readOnly: true, name: "t24-reader")
                try await reader.connect()
                defer { Task { await reader.disconnect() } }
                let collection = "read-only"

                try await withTemporaryDirectory { directory in
                    let url = directory.appendingPathComponent("rows.ndjson")
                    try write(
                        """
                        {"sku": "A-1"}
                        {"sku": "A-2"}
                        """,
                        to: url
                    )
                    var options = ImportOptions()
                    options.format = .ndjson

                    // One refusal for the run, not one per row: nothing about this file can ever
                    // be written, so repeating the same sentence 50 000 times would be noise.
                    do {
                        let summary = try await ImportEngine.run(
                            session: reader,
                            request: ImportRequest(url: url, database: scratchDatabase, collection: collection, options: options),
                            progress: { _ in }
                        )
                        throw SelfTestFailure("a read-only session wrote \(summary.inserted) documents")
                    } catch let error as KalakiError {
                        try expectEqual(error, .readOnlyProfile, "the run must fail with the read-only rule")
                    }
                    let after = try await reader.countDocuments(db: scratchDatabase, coll: collection, filter: nil)
                    try expectEqual(Int(after.value), 0, "a read-only session writes nothing")

                    // And the model refuses before it ever gets that far.
                    let model = await MainActor.run { () -> ImportModel in
                        var profile = ConnectionProfile(
                            name: "t24-reader",
                            environment: .dev,
                            uriString: DevServers.standalone(database: scratchDatabase)
                        )
                        profile.isReadOnly = true
                        return ImportModel(
                            session: reader,
                            database: scratchDatabase,
                            collection: collection,
                            profile: profile,
                            toasts: ToastCenter()
                        )
                    }
                    let blocked = await MainActor.run { model.runBlockingReason }
                    try expect(blocked != nil, "the wizard must block Import on a read-only connection")
                    let canRun = await MainActor.run { model.canRun }
                    try expect(!canRun, "canRun must be false on a read-only connection")
                }
            },

            SelfTestCase(area: area, name: "import-cancel-keeps-written-rows") {
                let target = session(database: scratchDatabase)
                try await target.connect()
                defer { Task { await target.disconnect() } }
                let collection = "cancelled"
                try? await target.dropCollection(db: scratchDatabase, coll: collection)

                try await withTemporaryDirectory { directory in
                    let url = directory.appendingPathComponent("many.ndjson")
                    var text = ""
                    text.reserveCapacity(2_000_000)
                    for index in 0 ..< 30_000 {
                        text += "{\"seq\": \(index), \"pad\": \"\(String(repeating: "x", count: 60))\"}\n"
                    }
                    try write(text, to: url)

                    var options = ImportOptions()
                    options.format = .ndjson
                    options.batchSize = 250

                    let log = ProgressLog()
                    let task = Task {
                        try await ImportEngine.run(
                            session: target,
                            request: ImportRequest(url: url, database: scratchDatabase, collection: collection, options: options),
                            progress: log.callback
                        )
                    }

                    var waited = 0
                    while (log.last?.processed ?? 0) < 1_000, waited < 400 {
                        try await Task.sleep(nanoseconds: 10_000_000)
                        waited += 1
                    }
                    try expect((log.last?.processed ?? 0) > 0, "the import should have read rows before cancelling")
                    task.cancel()

                    let summary = try await task.value
                    try expect(summary.wasCancelled, "the summary must say the run was cancelled")
                    try expect(summary.inserted > 0, "rows already written stay written")
                    try expect(summary.inserted < 30_000, "a cancelled run must not have written the whole file")
                    try expectEqual(
                        summary.inserted + summary.failed,
                        summary.rowsRead,
                        "inserted + failed must add up to rowsRead"
                    )

                    let count = try await target.countDocuments(db: scratchDatabase, coll: collection, filter: nil)
                    try expectEqual(
                        Int(count.value),
                        summary.inserted,
                        "the collection holds exactly what the summary claims"
                    )
                    try await target.dropCollection(db: scratchDatabase, coll: collection)
                }
            },

            SelfTestCase(area: area, name: "import-memory-stays-flat-on-a-large-file") {
                // IMPEX-3, measured rather than asserted: a non-streaming importer would hold the
                // file (and every parsed document) at once, so resident memory would track the
                // file size. This imports a file hundreds of times larger than the reader's
                // 512 KB window and watches RSS while it does.
                let target = session(database: scratchDatabase)
                try await target.connect()
                defer { Task { await target.disconnect() } }
                let collection = "large"
                try? await target.dropCollection(db: scratchDatabase, coll: collection)

                try await withTemporaryDirectory { directory in
                    let url = directory.appendingPathComponent("large.ndjson")
                    let rows = try writeLargeNDJSON(to: url, megabytes: 128)
                    let fileBytes = try expectUnwrap(
                        (try FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value,
                        "file size"
                    )
                    try expect(fileBytes > 120 * 1_024 * 1_024, "the fixture should be ~128 MB, got \(fileBytes) bytes")

                    let baseline = residentBytes()
                    let peak = Peak(value: baseline)

                    var options = ImportOptions()
                    options.format = .ndjson
                    options.batchSize = 500

                    let summary = try await ImportEngine.run(
                        session: target,
                        request: ImportRequest(
                            url: url,
                            database: scratchDatabase,
                            collection: collection,
                            options: options
                        ),
                        progress: { _ in peak.observe(residentBytes()) }
                    )

                    try expectEqual(summary.failed, 0, "no row may fail: \(summary.errors.prefix(3).map(\.summaryLine))")
                    try expectEqual(summary.inserted, rows, "every row imported")

                    let growth = peak.value - baseline
                    try expect(
                        growth < 64 * 1_024 * 1_024,
                        "resident memory grew by \(growth / 1_048_576) MB importing a \(fileBytes / 1_048_576) MB file"
                    )
                    try await target.dropCollection(db: scratchDatabase, coll: collection)
                }
            },

            SelfTestCase(area: area, name: "import-reads-the-file-in-chunks") {
                // IMPEX-3: the reader never holds the whole file.
                try await withTemporaryDirectory { directory in
                    let url = directory.appendingPathComponent("big.ndjson")
                    var text = ""
                    for index in 0 ..< 20_000 {
                        text += "{\"seq\": \(index), \"pad\": \"\(String(repeating: "y", count: 120))\"}\n"
                    }
                    try write(text, to: url)

                    let reader = try ChunkedTextReader(url: url)
                    defer { reader.close() }
                    try expect(reader.totalBytes > 2_000_000, "the fixture should be over 2 MB, got \(reader.totalBytes)")

                    var chunks = 0
                    var largest = 0
                    var documents = 0
                    let scanner = JSONDocumentScanner()
                    while let chunk = try reader.next() {
                        chunks += 1
                        largest = max(largest, chunk.utf8.count)
                        scanner.consume(chunk) { element in
                            if case .document = element { documents += 1 }
                        }
                    }
                    scanner.finish { element in
                        if case .document = element { documents += 1 }
                    }

                    try expect(chunks > 3, "a multi-megabyte file must arrive in several chunks, got \(chunks)")
                    try expect(
                        largest <= ChunkedTextReader.chunkSize + 4,
                        "no chunk may exceed the reader's window, got \(largest) bytes"
                    )
                    try expectEqual(documents, 20_000, "every document is recovered across chunk boundaries")
                    try expectEqual(Int(reader.bytesRead), Int(reader.totalBytes), "the whole file is read exactly once")
                }
            },
        ]
    }

    // MARK: Wiring (CTX-3, PAL-1, NAV-5)

    private static var wiringCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "launch-resolves-a-target") {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("kalaki-t24-launch-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: directory) }

                let profiles = ProfilesStore(
                    directory: directory,
                    fileName: "connections.json",
                    purgesKeychainOnRemove: false
                )
                let hub = SessionHub()
                let toasts = ToastCenter()
                toasts.autoDismissSeconds = 3_600

                var profile = ConnectionProfile(
                    name: "t24-launch",
                    environment: .dev,
                    uriString: DevServers.standalone(database: DevServers.Seeded.shop)
                )
                profile.advanced.defaultDatabase = DevServers.Seeded.shop
                profiles.upsert(profile)

                let target = TabTarget(
                    connectionID: profile.id,
                    database: DevServers.Seeded.shop,
                    collection: DevServers.Seeded.ordersCollection
                )

                // Not connected yet: the launch must explain, not fail silently.
                let unopened = ImportExportLaunch.resolve(target, hub: hub, profiles: profiles, toasts: toasts)
                try expect(unopened == nil, "a target with no open session must not resolve")
                try expect(
                    toasts.toasts.last?.message.contains("Connect to t24-launch") == true,
                    "the toast should name the connection, got \(toasts.toasts.map(\.message))"
                )

                hub.open(profile.mongoTarget)
                let resolved = try expectUnwrap(
                    ImportExportLaunch.resolve(target, hub: hub, profiles: profiles, toasts: toasts),
                    "an open session should resolve"
                )
                try expectEqual(resolved.database, DevServers.Seeded.shop, "resolved database")
                try expectEqual(resolved.collection, DevServers.Seeded.ordersCollection, "resolved collection")

                // A target with no collection is refused with a readable reason.
                let noCollection = TabTarget(connectionID: profile.id, database: DevServers.Seeded.shop, collection: nil)
                try expect(
                    ImportExportLaunch.resolve(noCollection, hub: hub, profiles: profiles, toasts: toasts) == nil,
                    "a database-only target must not resolve"
                )
                try expect(
                    toasts.toasts.last?.message.contains("Pick a collection") == true,
                    "the toast should say a collection is needed, got \(toasts.toasts.map(\.message))"
                )
            },

            SelfTestCase.mainActor(area: area, name: "launch-raises-both-sheets") {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("kalaki-t24-sheets-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: directory) }

                let profiles = ProfilesStore(
                    directory: directory,
                    fileName: "connections.json",
                    purgesKeychainOnRemove: false
                )
                let hub = SessionHub()
                let toasts = ToastCenter()
                toasts.autoDismissSeconds = 3_600

                var profile = ConnectionProfile(
                    name: "t24-sheets",
                    environment: .dev,
                    uriString: DevServers.standalone(database: DevServers.Seeded.shop)
                )
                profile.advanced.defaultDatabase = DevServers.Seeded.shop
                profiles.upsert(profile)
                hub.open(profile.mongoTarget)

                let target = TabTarget(
                    connectionID: profile.id,
                    database: DevServers.Seeded.shop,
                    collection: DevServers.Seeded.ordersCollection
                )

                // Recorders in place of the real presenters — a headless run puts up no sheets.
                final class Box: @unchecked Sendable {
                    var exports: [ExportModel] = []
                    var imports: [ImportModel] = []
                }
                let box = Box()
                ImportExportLaunch.presentExport = { model in box.exports.append(model) }
                ImportExportLaunch.presentImport = { model in box.imports.append(model) }
                defer { ImportExportLaunch.resetPresenters() }

                ImportExportLaunch.export(target: target, hub: hub, profiles: profiles, toasts: toasts)
                try expectEqual(box.exports.count, 1, "export sheet raised")
                try expectEqual(box.exports[0].namespaceText, "shop.orders", "export namespace")
                try expect(box.exports[0].canStart, "a freshly raised export should be startable")

                ImportExportLaunch.importData(target: target, hub: hub, profiles: profiles, toasts: toasts)
                try expectEqual(box.imports.count, 1, "import wizard raised")
                try expectEqual(box.imports[0].namespaceText, "shop.orders", "import namespace")
                try expect(
                    box.imports[0].nextBlockingReason?.contains("Choose a file") == true,
                    "step one blocks until a file is chosen, got \(String(describing: box.imports[0].nextBlockingReason))"
                )

                // Read-only connections never get the wizard at all (CONN-8).
                var reader = profile
                reader.id = UUID()
                reader.name = "t24-sheets-reader"
                reader.isReadOnly = true
                profiles.upsert(reader)
                hub.open(reader.mongoTarget)
                ImportExportLaunch.importData(
                    target: TabTarget(
                        connectionID: reader.id,
                        database: DevServers.Seeded.shop,
                        collection: DevServers.Seeded.ordersCollection
                    ),
                    hub: hub,
                    profiles: profiles,
                    toasts: toasts
                )
                try expectEqual(box.imports.count, 1, "no wizard for a read-only connection")
                try expect(
                    toasts.toasts.last?.tone == .error,
                    "the refusal is reported, got \(toasts.toasts.map { "\($0.tone): \($0.message)" })"
                )
            },

            SelfTestCase.mainActor(area: area, name: "palette-commands-are-registered") {
                ImportExportModule.install()

                let ids = PaletteCommandRegistry.all.map(\.id)
                try expect(ids.contains("importexport.export"), "export palette command, got \(ids)")
                try expect(ids.contains("importexport.import"), "import palette command, got \(ids)")

                try expect(
                    WorkspaceIntegration.exportCollection != nil,
                    "the sidebar's Export… must be wired (CTX-3)"
                )
                try expect(
                    WorkspaceIntegration.importCollection != nil,
                    "the sidebar's Import… must be wired (CTX-3)"
                )

                // NAV-5: with no Documents tab on screen there is no coordinator, and the seam
                // says so rather than pretending it refreshed something.
                WorkspaceRefresh.reset()
                try expect(!WorkspaceRefresh.hasCoordinator, "no coordinator before a tab appears")
                try expect(
                    !WorkspaceRefresh.collections(connectionID: UUID(), database: "shop"),
                    "a refresh with no coordinator reports that it did nothing"
                )
            },
        ]
    }

    // MARK: The round-trip proof

    private static var roundTripCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "roundtrip-50k-canonical-ndjson") {
                let source = session(database: DevServers.Seeded.shop, name: "t24-source")
                try await source.connect()
                defer { Task { await source.disconnect() } }

                let target = session(database: scratchDatabase, name: "t24-target")
                try await target.connect()
                defer { Task { await target.disconnect() } }

                let collection = "roundtrip"
                try? await target.dropCollection(db: scratchDatabase, coll: collection)

                let boundary = try await boundaryID(session: source, nth: roundTripSize)
                let filter = slice(upTo: boundary)
                let sourceCount = try await source.countDocuments(
                    db: DevServers.Seeded.shop,
                    coll: DevServers.Seeded.ordersCollection,
                    filter: filter,
                    timeoutMS: 30_000
                )
                try expectEqual(
                    Int(sourceCount.value),
                    roundTripSize,
                    "the _id slice should select exactly \(roundTripSize) real documents"
                )

                try await withTemporaryDirectory { directory in
                    // 1. Export, streaming, canonical so no type is approximated.
                    let url = directory.appendingPathComponent("roundtrip.ndjson")
                    var exportOptions = ExportOptions()
                    exportOptions.format = .ndjson
                    exportOptions.flavor = .canonical
                    exportOptions.batchSize = 1_000

                    var query = QuerySpec(
                        db: DevServers.Seeded.shop,
                        coll: DevServers.Seeded.ordersCollection,
                        filter: filter
                    )
                    query.limit = 50

                    let exportLog = ProgressLog()
                    let outcome = try await ExportEngine.run(
                        session: source,
                        request: ExportRequest(
                            query: query,
                            options: exportOptions,
                            destination: url,
                            expectedTotal: roundTripSize
                        ),
                        progress: exportLog.callback
                    )
                    try expectEqual(outcome.documentsWritten, roundTripSize, "documents exported")
                    try expect(exportLog.count >= 50, "progress reported per batch, got \(exportLog.count) updates")

                    // 2. Import into the scratch database.
                    var importOptions = ImportOptions()
                    importOptions.format = .ndjson
                    importOptions.mode = .insert
                    importOptions.batchSize = 1_000

                    let importLog = ProgressLog()
                    let summary = try await ImportEngine.run(
                        session: target,
                        request: ImportRequest(
                            url: url,
                            database: scratchDatabase,
                            collection: collection,
                            options: importOptions
                        ),
                        progress: importLog.callback
                    )
                    try expectEqual(summary.failed, 0, "no row may fail: \(summary.errors.prefix(5).map(\.summaryLine))")
                    try expectEqual(summary.inserted, roundTripSize, "documents imported")
                    try expect(!summary.wasCancelled, "the run completed")

                    let targetCount = try await target.countDocuments(
                        db: scratchDatabase, coll: collection, filter: nil, timeoutMS: 30_000
                    )
                    try expectEqual(Int(targetCount.value), roundTripSize, "documents in the scratch collection")

                    // 3. Compare wire bytes, one keyset-paged batch at a time, so the proof
                    //    itself never holds 50 000 documents in memory either.
                    var compared = 0
                    var decimalFieldsSeen = 0
                    var dateFieldsSeen = 0

                    var sourceQuery = QuerySpec(
                        db: DevServers.Seeded.shop,
                        coll: DevServers.Seeded.ordersCollection,
                        filter: filter
                    )
                    sourceQuery.limit = 1_000
                    let sourceStream = ExportDocumentStream(session: source, query: sourceQuery, batchSize: 1_000)

                    var targetQuery = QuerySpec(db: scratchDatabase, coll: collection)
                    targetQuery.limit = 1_000
                    let targetStream = ExportDocumentStream(session: target, query: targetQuery, batchSize: 1_000)

                    while true {
                        let original = try await sourceStream.nextBatch()
                        let copy = try await targetStream.nextBatch()
                        if original.isEmpty && copy.isEmpty { break }
                        try expectEqual(copy.count, original.count, "batch sizes must line up at document \(compared)")

                        for (left, right) in zip(original, copy) {
                            let leftBytes = wireBytes(left)
                            let rightBytes = wireBytes(right)
                            if leftBytes != rightBytes {
                                throw SelfTestFailure(
                                    """
                                    document \(compared) is not byte-equivalent after the round trip
                                      source: \(BSONBridge.extendedJSON(value: left, flavor: .canonical, pretty: false).prefix(400))
                                      copy:   \(BSONBridge.extendedJSON(value: right, flavor: .canonical, pretty: false).prefix(400))
                                    """
                                )
                            }
                            if left["total"] != nil { decimalFieldsSeen += 1 }
                            if left["placedAt"] is Date { dateFieldsSeen += 1 }
                            compared += 1
                        }
                    }

                    try expectEqual(compared, roundTripSize, "documents compared")
                    try expectEqual(decimalFieldsSeen, roundTripSize, "every seeded order carries a decimal128 total")
                    try expectEqual(dateFieldsSeen, roundTripSize, "every seeded order carries a date")

                    // 4. And spot-check that the three named types really survived as types,
                    //    not just as equal bytes of some other shape.
                    var probe = QuerySpec(db: scratchDatabase, coll: collection)
                    probe.sort = ["_id": Int32(1)]
                    probe.limit = 1
                    let first = try expectUnwrap((try await target.runQuery(probe)).docs.first, "first imported document")
                    try expect(first["_id"] is ObjectId, "ObjectId survived, got \(String(describing: first["_id"]))")
                    try expect(first["placedAt"] is Date, "Date survived, got \(String(describing: first["placedAt"]))")
                    let totalJSON = BSONBridge.extendedJSON(
                        value: try expectUnwrap(first["total"], "total"),
                        flavor: .canonical,
                        pretty: false
                    )
                    try expect(
                        totalJSON.contains("$numberDecimal"),
                        "Decimal128 survived, got \(totalJSON)"
                    )
                    let items = try expectUnwrap(first["items"] as? BSONDocument, "items array")
                    try expect(items.isArray, "items stays an array")
                }

                try await target.dropCollection(db: scratchDatabase, coll: collection)
            },

            SelfTestCase(area: area, name: "roundtrip-json-array-and-csv") {
                let source = session(database: DevServers.Seeded.shop, name: "t24-source")
                try await source.connect()
                defer { Task { await source.disconnect() } }

                let target = session(database: scratchDatabase, name: "t24-target")
                try await target.connect()
                defer { Task { await target.disconnect() } }

                let collection = "roundtrip-array"
                try? await target.dropCollection(db: scratchDatabase, coll: collection)

                let boundary = try await boundaryID(session: source, nth: 2_000)
                let filter = slice(upTo: boundary)

                try await withTemporaryDirectory { directory in
                    // JSON array, canonical, pretty — the shape a user is most likely to open in
                    // an editor, and it must still round-trip byte-for-byte.
                    let url = directory.appendingPathComponent("orders.json")
                    var exportOptions = ExportOptions()
                    exportOptions.format = .jsonArray
                    exportOptions.flavor = .canonical
                    exportOptions.isPretty = true
                    exportOptions.batchSize = 500

                    var query = QuerySpec(
                        db: DevServers.Seeded.shop,
                        coll: DevServers.Seeded.ordersCollection,
                        filter: filter
                    )
                    query.limit = 50

                    let outcome = try await ExportEngine.run(
                        session: source,
                        request: ExportRequest(query: query, options: exportOptions, destination: url, expectedTotal: 2_000),
                        progress: { _ in }
                    )
                    try expectEqual(outcome.documentsWritten, 2_000, "documents exported")

                    var importOptions = ImportOptions()
                    importOptions.format = .jsonArray
                    importOptions.batchSize = 500
                    let summary = try await ImportEngine.run(
                        session: target,
                        request: ImportRequest(url: url, database: scratchDatabase, collection: collection, options: importOptions),
                        progress: { _ in }
                    )
                    try expectEqual(summary.failed, 0, "no row may fail: \(summary.errors.prefix(3).map(\.summaryLine))")
                    try expectEqual(summary.inserted, 2_000, "documents imported")

                    var sourceQuery = QuerySpec(
                        db: DevServers.Seeded.shop,
                        coll: DevServers.Seeded.ordersCollection,
                        filter: filter
                    )
                    sourceQuery.limit = 500
                    var targetQuery = QuerySpec(db: scratchDatabase, coll: collection)
                    targetQuery.limit = 500
                    let left = ExportDocumentStream(session: source, query: sourceQuery, batchSize: 500)
                    let right = ExportDocumentStream(session: target, query: targetQuery, batchSize: 500)
                    var compared = 0
                    while true {
                        let a = try await left.nextBatch()
                        let b = try await right.nextBatch()
                        if a.isEmpty && b.isEmpty { break }
                        try expectEqual(b.count, a.count, "batch sizes line up at document \(compared)")
                        for (original, copy) in zip(a, b) {
                            try expect(
                                wireBytes(original) == wireBytes(copy),
                                "document \(compared) is not byte-equivalent after a pretty JSON-array round trip"
                            )
                            compared += 1
                        }
                    }
                    try expectEqual(compared, 2_000, "documents compared")
                    try await target.dropCollection(db: scratchDatabase, coll: collection)

                    // CSV is lossy by construction — it flattens and stringifies — so what it
                    // must preserve is the *values a user picked*, not the whole document.
                    let csvCollection = "roundtrip-csv"
                    try? await target.dropCollection(db: scratchDatabase, coll: csvCollection)
                    let csvURL = directory.appendingPathComponent("orders.csv")
                    var csvOptions = ExportOptions()
                    csvOptions.format = .csv
                    csvOptions.batchSize = 500
                    csvOptions.csv.fields = ["_id", "orderNumber", "status", "total", "placedAt", "customer.address.city"]
                        .map { CSVExportField(path: $0) }

                    let csvOutcome = try await ExportEngine.run(
                        session: source,
                        request: ExportRequest(query: query, options: csvOptions, destination: csvURL, expectedTotal: 2_000),
                        progress: { _ in }
                    )
                    try expectEqual(csvOutcome.documentsWritten, 2_000, "documents exported to CSV")

                    var csvImport = ImportOptions()
                    csvImport.format = .csv
                    csvImport.hasHeaderRow = true
                    csvImport.batchSize = 500
                    csvImport.mappings = [
                        CSVColumnMapping(column: "_id", field: "_id", type: .objectId),
                        CSVColumnMapping(column: "orderNumber", field: "orderNumber", type: .int),
                        CSVColumnMapping(column: "status", field: "status", type: .string),
                        CSVColumnMapping(column: "total", field: "total", type: .decimal),
                        CSVColumnMapping(column: "placedAt", field: "placedAt", type: .date),
                        CSVColumnMapping(column: "customer.address.city", field: "customer.address.city", type: .string),
                    ]

                    let csvSummary = try await ImportEngine.run(
                        session: target,
                        request: ImportRequest(url: csvURL, database: scratchDatabase, collection: csvCollection, options: csvImport),
                        progress: { _ in }
                    )
                    try expectEqual(csvSummary.failed, 0, "no CSV row may fail: \(csvSummary.errors.prefix(3).map(\.summaryLine))")
                    try expectEqual(csvSummary.inserted, 2_000, "CSV rows imported")

                    // Compare the six columns that were exported.
                    var csvSourceQuery = sourceQuery
                    csvSourceQuery.limit = 500
                    var csvTargetQuery = QuerySpec(db: scratchDatabase, coll: csvCollection)
                    csvTargetQuery.limit = 500
                    let csvLeft = ExportDocumentStream(session: source, query: csvSourceQuery, batchSize: 500)
                    let csvRight = ExportDocumentStream(session: target, query: csvTargetQuery, batchSize: 500)
                    var csvCompared = 0
                    while true {
                        let a = try await csvLeft.nextBatch()
                        let b = try await csvRight.nextBatch()
                        if a.isEmpty && b.isEmpty { break }
                        try expectEqual(b.count, a.count, "CSV batch sizes line up at row \(csvCompared)")
                        for (original, copy) in zip(a, b) {
                            for path in ["_id", "orderNumber", "status", "total", "customer.address.city"] {
                                let before = BSONFlatten.value(at: path, in: original)
                                let after = BSONFlatten.value(at: path, in: copy)
                                let beforeText = BSONBridge.extendedJSON(value: before ?? Null(), flavor: .canonical, pretty: false)
                                let afterText = BSONBridge.extendedJSON(value: after ?? Null(), flavor: .canonical, pretty: false)
                                try expectEqual(afterText, beforeText, "CSV round-trip of '\(path)' at row \(csvCompared)")
                            }
                            // Dates go through ISO-8601 text, so equality is to the millisecond.
                            let beforeDate = try expectUnwrap(original["placedAt"] as? Date, "source placedAt")
                            let afterDate = try expectUnwrap(copy["placedAt"] as? Date, "imported placedAt")
                            try expect(
                                abs(beforeDate.timeIntervalSince(afterDate)) < 0.001,
                                "CSV round-trip of placedAt at row \(csvCompared): \(beforeDate) vs \(afterDate)"
                            )
                            csvCompared += 1
                        }
                    }
                    try expectEqual(csvCompared, 2_000, "CSV rows compared")
                    try await target.dropCollection(db: scratchDatabase, coll: csvCollection)
                }
            },
        ]
    }

    // MARK: Teardown

    private static var teardownCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "scratch-database-is-dropped") {
                let target = session(database: scratchDatabase)
                try await target.connect()
                defer { Task { await target.disconnect() } }

                try await target.dropDatabase(name: scratchDatabase)

                let databases = try await target.listDatabases()
                try expect(
                    !databases.contains { $0.name == scratchDatabase },
                    "\(scratchDatabase) must be gone when the run ends, saw \(databases.map(\.name))"
                )

                // And the seeded databases are untouched.
                let orders = try await target.countDocuments(
                    db: DevServers.Seeded.shop,
                    coll: DevServers.Seeded.ordersCollection,
                    filter: nil,
                    timeoutMS: 20_000
                )
                try expect(
                    Int(orders.value) >= DevServers.Seeded.ordersMinimumCount,
                    "shop.orders must still hold its seeded documents, saw \(orders.value)"
                )
            },
        ]
    }
}
