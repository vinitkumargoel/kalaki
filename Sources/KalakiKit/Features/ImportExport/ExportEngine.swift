import Foundation
import MongoKitten

// MARK: - BSON sort order

/// The canonical BSON comparison order MongoDB sorts `_id` by.
///
/// Needed because MongoDB's range operators are *type-bracketed*: `{_id: {$gt: x}}` only matches
/// values of `x`'s own type. Keyset paging across a collection whose `_id`s are not all the same
/// type therefore has to say "greater than x, **or** of any type that sorts after x's".
enum BSONSortOrder {

    /// Rank groups, in ascending order, with the `$type` aliases each accepts.
    static let groups: [[String]] = [
        ["minKey"],
        ["null", "undefined"],
        ["double", "int", "long", "decimal"],
        ["string", "symbol"],
        ["object"],
        ["array"],
        ["binData"],
        ["objectId"],
        ["bool"],
        ["date"],
        ["timestamp"],
        ["regex"],
        ["maxKey"],
    ]

    /// 0-based rank of a value's type group.
    static func rank(of value: Primitive) -> Int {
        if BSONBridge.decimal128(value) != nil { return 2 }
        switch value {
        case is MinKey: return 0
        case is Null: return 1
        case is Int32, is Int, is Double, is Decimal128: return 2
        case is String: return 3
        case let document as BSONDocument: return document.isArray ? 5 : 4
        case is Binary: return 6
        case is ObjectId: return 7
        case is Bool: return 8
        case is Date: return 9
        case is Timestamp: return 10
        case is RegularExpression: return 11
        case is MaxKey: return 12
        default: return 12
        }
    }

    /// `$type` aliases for every group that sorts strictly after `value`'s.
    static func typeAliasesAfter(_ value: Primitive) -> [String] {
        let index = rank(of: value)
        guard index + 1 < groups.count else { return [] }
        return groups[(index + 1)...].flatMap { $0 }
    }
}

// MARK: - Streaming document source

/// Pages a collection or a query one batch at a time (IMPEX-3).
///
/// Two strategies, chosen automatically:
///
/// * **Keyset** — used when the caller has no sort of its own. Sorts by `_id` and asks for
///   "after the last `_id` I saw", which stays O(batch) however deep into a 1.2 M-document
///   collection the export gets.
/// * **Skip/limit** — used when the user's own sort must be honoured (export of query results
///   with a sort). `_id` is appended to the sort so the order is total and paging cannot repeat
///   or drop a document.
final class ExportDocumentStream {

    private let session: MongoSession
    private let base: QuerySpec
    private let batchSize: Int
    private let usesKeyset: Bool

    private var lastID: Primitive?
    private var skip: Int
    private var isExhausted = false

    /// Which strategy is in play — surfaced so the export sheet can explain the ordering.
    var isKeysetPaged: Bool { usesKeyset }

    init(session: MongoSession, query: QuerySpec, batchSize: Int) {
        self.session = session
        self.batchSize = max(1, batchSize)
        self.usesKeyset = (query.sort?.isEmpty ?? true)
        self.skip = query.skip
        var normalised = query
        normalised.skip = 0
        normalised.limit = self.batchSize
        if usesKeyset {
            normalised.sort = ["_id": Int32(1)]
        } else {
            var sort = query.sort ?? [:]
            if sort["_id"] == nil { sort["_id"] = Int32(1) }
            normalised.sort = sort
        }
        self.base = normalised
    }

    /// The next batch, or an empty array once the source is drained.
    func nextBatch() async throws -> [BSONDocument] {
        guard !isExhausted else { return [] }
        var query = base
        if usesKeyset {
            query.filter = Self.keysetFilter(base: base.filter, after: lastID)
        } else {
            query.skip = skip
        }

        let page = try await session.runQuery(query)
        let documents = page.docs
        if documents.count < batchSize { isExhausted = true }
        if usesKeyset {
            lastID = documents.last?["_id"]
            // A document with no `_id` cannot be keyset-paged past; stop rather than loop.
            if !documents.isEmpty && lastID == nil { isExhausted = true }
        } else {
            skip += documents.count
        }
        return documents
    }

    /// `filter AND (_id > last OR _id is of a later BSON type)`.
    static func keysetFilter(base: BSONDocument?, after lastID: Primitive?) -> BSONDocument {
        guard let lastID else { return base ?? [:] }
        let laterTypes = BSONSortOrder.typeAliasesAfter(lastID)
        let greater: BSONDocument = ["_id": ["$gt": lastID] as BSONDocument]
        let advance: BSONDocument
        if laterTypes.isEmpty {
            advance = greater
        } else {
            advance = [
                "$or": BSONDocument.array([
                    greater,
                    ["_id": ["$type": BSONDocument.array(laterTypes)] as BSONDocument] as BSONDocument,
                ])
            ]
        }
        guard let base, !base.isEmpty else { return advance }
        return ["$and": BSONDocument.array([base, advance])]
    }
}

// MARK: - Writers

/// One export shape. Writers are fed batch by batch and never see the whole result set.
protocol ExportWriting {
    func begin(sink: ExportFileSink) throws
    func write(_ documents: [BSONDocument], sink: ExportFileSink) throws
    func end(sink: ExportFileSink) throws
}

/// `[ {...}, {...} ]` — one JSON array, streamed.
final class JSONArrayExportWriter: ExportWriting {

    private let flavor: JSONFlavor
    private let isPretty: Bool
    private var hasWrittenAny = false

    init(flavor: JSONFlavor, isPretty: Bool) {
        self.flavor = flavor
        self.isPretty = isPretty
    }

    func begin(sink: ExportFileSink) throws {
        try sink.write(isPretty ? "[\n" : "[")
    }

    func write(_ documents: [BSONDocument], sink: ExportFileSink) throws {
        var chunk = ""
        chunk.reserveCapacity(documents.count * 256)
        for document in documents {
            if hasWrittenAny { chunk += isPretty ? ",\n" : "," }
            hasWrittenAny = true
            let text = BSONBridge.extendedJSON(document, flavor: flavor, pretty: isPretty)
            chunk += isPretty ? Self.indent(text) : text
        }
        try sink.write(chunk)
    }

    func end(sink: ExportFileSink) throws {
        try sink.write(isPretty ? "\n]\n" : "]\n")
    }

    /// Shifts a pretty document two spaces so the array body reads as one block.
    private static func indent(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { "  " + $0 }
            .joined(separator: "\n")
    }
}

/// One compact document per line.
final class NDJSONExportWriter: ExportWriting {

    private let flavor: JSONFlavor

    init(flavor: JSONFlavor) { self.flavor = flavor }

    func begin(sink: ExportFileSink) throws {}

    func write(_ documents: [BSONDocument], sink: ExportFileSink) throws {
        var chunk = ""
        chunk.reserveCapacity(documents.count * 256)
        for document in documents {
            chunk += BSONBridge.extendedJSON(document, flavor: flavor, pretty: false)
            chunk += "\n"
        }
        try sink.write(chunk)
    }

    func end(sink: ExportFileSink) throws {}
}

/// Header row plus one row per document, dot paths flattened.
final class CSVExportWriter: ExportWriting {

    private let options: CSVExportOptions
    private let paths: [String]

    init(options: CSVExportOptions) {
        self.options = options
        self.paths = options.includedPaths
    }

    func begin(sink: ExportFileSink) throws {
        guard options.writesHeaderRow, !paths.isEmpty else { return }
        try sink.write(CSVLine.join(paths, delimiter: options.delimiter.character) + "\n")
    }

    func write(_ documents: [BSONDocument], sink: ExportFileSink) throws {
        guard !paths.isEmpty else { return }
        var chunk = ""
        chunk.reserveCapacity(documents.count * 128)
        for document in documents {
            let cells = paths.map { path in
                BSONFlatten.csvText(
                    for: BSONFlatten.value(at: path, in: document),
                    flavor: options.flavorForNestedValues
                )
            }
            chunk += CSVLine.join(cells, delimiter: options.delimiter.character) + "\n"
        }
        try sink.write(chunk)
    }

    func end(sink: ExportFileSink) throws {}
}

// MARK: - Engine

/// What one export run is asked to do.
struct ExportRequest: Sendable {
    var query: QuerySpec
    var options: ExportOptions
    var destination: URL
    /// Documents expected, for the determinate progress bar. `nil` renders indeterminate.
    var expectedTotal: Int?

    var namespace: String { query.namespace }
}

/// Streams a collection or query to disk (IMPEX-1 / IMPEX-3).
enum ExportEngine {

    /// Builds the writer for a set of options.
    static func makeWriter(_ options: ExportOptions) -> ExportWriting {
        switch options.format {
        case .jsonArray: return JSONArrayExportWriter(flavor: options.flavor, isPretty: options.isPretty)
        case .ndjson: return NDJSONExportWriter(flavor: options.flavor)
        case .csv: return CSVExportWriter(options: options.csv)
        }
    }

    /// Runs the export. Cancelling the surrounding `Task` deletes the partial file and throws
    /// ``KalakiError/cancelled``.
    static func run(
        session: MongoSession,
        request: ExportRequest,
        progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> ExportOutcome {

        let sink = try ExportFileSink(url: request.destination)
        let writer = makeWriter(request.options)
        let stream = ExportDocumentStream(
            session: session,
            query: request.query,
            batchSize: request.options.batchSize
        )
        let started = Date()
        var written = 0

        func report() {
            progress(
                TransferProgress(
                    processed: written,
                    total: request.expectedTotal,
                    bytes: sink.bytesWritten,
                    elapsed: Date().timeIntervalSince(started)
                )
            )
        }

        do {
            try Task.checkCancellation()
            try writer.begin(sink: sink)
            report()

            while true {
                try Task.checkCancellation()
                let batch = try await stream.nextBatch()
                if batch.isEmpty { break }
                try writer.write(batch, sink: sink)
                written += batch.count
                report()
            }

            try writer.end(sink: sink)
            try sink.close()
        } catch is CancellationError {
            sink.discard()
            throw KalakiError.cancelled
        } catch let error as KalakiError where error == .cancelled {
            sink.discard()
            throw KalakiError.cancelled
        } catch {
            sink.discard()
            throw MongoErrorClassifier.classify(error)
        }

        let outcome = ExportOutcome(
            documentsWritten: written,
            bytesWritten: sink.bytesWritten,
            url: request.destination,
            elapsed: Date().timeIntervalSince(started)
        )
        report()
        return outcome
    }
}
