import Foundation
import MongoKitten

/// What one import run is asked to do.
struct ImportRequest: Sendable {
    var url: URL
    var database: String
    var collection: String
    var options: ImportOptions

    var namespace: String { database + "." + collection }
}

/// Canonical-extended-JSON identity of a BSON value — used to answer "did this `_id` land?"
/// without holding on to a `Primitive`.
struct BSONIdentity: Hashable, Sendable {
    let rawValue: String
    init(_ value: Primitive) {
        rawValue = BSONBridge.extendedJSON(value: value, flavor: .canonical, pretty: false)
    }
}

/// Streams a JSON / NDJSON / CSV file into a collection (IMPEX-2 / IMPEX-3).
///
/// # Why every row gets an `_id` before it is sent
///
/// `insert` is ordered and the server reports only the first write error, so a failed batch on
/// its own does not say *which* rows landed. The engine therefore assigns an `ObjectId` to any
/// row that has none (exactly what the server would have done) and, when a batch fails, asks the
/// server which of the batch's `_id`s now exist. Everything else is retried one row at a time,
/// so every failure the summary reports names a real file row — and no row is inserted twice.
enum ImportEngine {

    /// Errors kept in memory. The summary screen shows the first 20; the report file gets all of
    /// these. Beyond the cap the count keeps rising but the list stops growing.
    static let maximumCollectedErrors = 1_000

    /// One row on its way to the server.
    private struct PendingRow {
        var line: Int
        var document: BSONDocument
        var identifier: Primitive
        var excerpt: String
        /// `true` when Kalaki generated the `_id`, so upsert mode knows not to look it up.
        var hasGeneratedID: Bool
    }

    /// Mutable run state, so the read loops and the batch writer share one honest tally.
    private final class RunState {
        var summary = ImportSummary()
        var pending: [PendingRow] = []
        var stopRequested = false
    }

    // MARK: - Entry point

    /// Runs the import. Cancelling the surrounding `Task` stops after the batch in flight and
    /// returns a summary with `wasCancelled` set — rows already written stay written, rows read
    /// but not yet sent are not counted.
    static func run(
        session: MongoSession,
        request: ImportRequest,
        progress: @escaping @Sendable (TransferProgress) -> Void
    ) async throws -> ImportSummary {

        let started = Date()
        let state = RunState()
        let reader = try ChunkedTextReader(url: request.url)
        defer { reader.close() }

        func report() {
            progress(
                TransferProgress(
                    processed: state.summary.rowsRead,
                    total: nil,
                    bytes: reader.bytesRead,
                    elapsed: Date().timeIntervalSince(started)
                )
            )
        }

        func flush() async throws {
            guard !state.pending.isEmpty else { return }
            let batch = state.pending
            state.pending.removeAll(keepingCapacity: true)
            let outcome: BatchOutcome
            do {
                outcome = try await write(batch, session: session, request: request)
            } catch {
                // A batch cancelled on its way to the server was never sent, so its rows go back
                // on `pending` and the tally below un-reads them. Anything else is a real error
                // and keeps propagating.
                if isCancellation(error) { state.pending.insert(contentsOf: batch, at: 0) }
                throw error
            }
            state.summary.inserted += outcome.inserted
            state.summary.upserted += outcome.upserted
            for error in outcome.errors { record(error, in: state, request: request) }
            report()
        }

        do {
            switch request.options.format {
            case .jsonArray, .ndjson:
                try await readJSON(reader: reader, request: request, state: state, flush: flush, report: report)
            case .csv:
                try await readCSV(reader: reader, request: request, state: state, flush: flush, report: report)
            }
            // A stop-on-error run still commits the good rows it read before the bad one; a
            // cancelled run does not send anything it has not sent already.
            if !Task.isCancelled { try await flush() }
        } catch let error as KalakiError where error == .cancelled {
            state.summary.wasCancelled = true
        } catch is CancellationError {
            state.summary.wasCancelled = true
        }

        if Task.isCancelled { state.summary.wasCancelled = true }
        if state.summary.wasCancelled, !state.pending.isEmpty {
            // Rows parsed but never sent are not "read" as far as the tally goes, so
            // inserted + failed always adds up to rowsRead.
            state.summary.rowsRead -= state.pending.count
            state.pending.removeAll()
        }

        state.summary.elapsed = Date().timeIntervalSince(started)
        report()
        return state.summary
    }

    // MARK: - Read loops

    private static func readJSON(
        reader: ChunkedTextReader,
        request: ImportRequest,
        state: RunState,
        flush: () async throws -> Void,
        report: () -> Void
    ) async throws {

        let scanner = JSONDocumentScanner()
        var elements: [JSONStreamElement] = []

        func drain() async throws {
            for element in elements {
                if state.stopRequested || Task.isCancelled { break }
                switch element {
                case .document(let text, let line):
                    state.summary.rowsRead += 1
                    do {
                        let document = try BSONBridge.parseRelaxed(text)
                        stage(document: document, line: line, excerpt: JSONDocumentScanner.excerpt(text), in: state)
                    } catch {
                        record(
                            ImportRowError(
                                row: line,
                                message: message(for: error),
                                excerpt: JSONDocumentScanner.excerpt(text)
                            ),
                            in: state,
                            request: request
                        )
                    }
                case .failure(let message, let excerpt, let line):
                    state.summary.rowsRead += 1
                    record(ImportRowError(row: line, message: message, excerpt: excerpt), in: state, request: request)
                }
                if state.pending.count >= request.options.batchSize { try await flush() }
            }
            elements.removeAll(keepingCapacity: true)
        }

        while let chunk = try reader.next() {
            if state.stopRequested || Task.isCancelled { break }
            scanner.consume(chunk) { elements.append($0) }
            try await drain()
            report()
        }
        if !state.stopRequested, !Task.isCancelled {
            scanner.finish { elements.append($0) }
            try await drain()
        }
    }

    private static func readCSV(
        reader: ChunkedTextReader,
        request: ImportRequest,
        state: RunState,
        flush: () async throws -> Void,
        report: () -> Void
    ) async throws {

        let parser = CSVRecordParser(delimiter: request.options.delimiter.character)
        var records: [[String]] = []
        var line = 0
        var headerCount = request.options.mappings.count
        var sawHeader = !request.options.hasHeaderRow

        func drain() async throws {
            for record in records {
                if state.stopRequested || Task.isCancelled { break }
                line += 1
                if !sawHeader {
                    sawHeader = true
                    headerCount = record.count
                    continue
                }
                state.summary.rowsRead += 1
                let excerpt = JSONDocumentScanner.excerpt(
                    CSVLine.join(record, delimiter: request.options.delimiter.character)
                )
                do {
                    let document = try CSVRowBuilder.document(
                        from: record,
                        mappings: request.options.mappings,
                        headerCount: max(headerCount, request.options.mappings.count)
                    )
                    if document.isEmpty {
                        Self.record(
                            ImportRowError(row: line, message: "row has no values", excerpt: excerpt),
                            in: state,
                            request: request
                        )
                    } else {
                        stage(document: document, line: line, excerpt: excerpt, in: state)
                    }
                } catch {
                    Self.record(
                        ImportRowError(row: line, message: message(for: error), excerpt: excerpt),
                        in: state,
                        request: request
                    )
                }
                if state.pending.count >= request.options.batchSize { try await flush() }
            }
            records.removeAll(keepingCapacity: true)
        }

        while let chunk = try reader.next() {
            if state.stopRequested || Task.isCancelled { break }
            parser.consume(chunk) { records.append($0) }
            try await drain()
            report()
        }
        if !state.stopRequested, !Task.isCancelled {
            parser.finish { records.append($0) }
            try await drain()
        }
    }

    // MARK: - Staging & tallying

    private static func stage(document: BSONDocument, line: Int, excerpt: String, in state: RunState) {
        var document = document
        var generated = false
        if document["_id"] == nil {
            document["_id"] = ObjectId()
            generated = true
        }
        guard let identifier = document["_id"] else { return }
        state.pending.append(
            PendingRow(
                line: line,
                document: document,
                identifier: identifier,
                excerpt: excerpt,
                hasGeneratedID: generated
            )
        )
    }

    private static func record(_ error: ImportRowError, in state: RunState, request: ImportRequest) {
        state.summary.failed += 1
        if state.summary.errors.count < maximumCollectedErrors { state.summary.errors.append(error) }
        if request.options.stopsOnError { state.stopRequested = true }
    }

    // MARK: - Writing

    private struct BatchOutcome {
        var inserted = 0
        var upserted = 0
        var errors: [ImportRowError] = []
    }

    private static func write(
        _ batch: [PendingRow],
        session: MongoSession,
        request: ImportRequest
    ) async throws -> BatchOutcome {
        switch request.options.mode {
        case .insert:
            return try await insert(batch, session: session, request: request)
        case .upsertOnID:
            return try await upsert(batch, session: session, request: request)
        }
    }

    /// Inserts a batch, reporting duplicate `_id`s as row errors rather than as a failed batch.
    ///
    /// # Why the `_id`s are looked up first
    ///
    /// `insert` is ordered, and the server reports only that *a* write failed. Once a batch has
    /// failed there is no way to tell a row Kalaki just inserted from a row that was already in
    /// the collection — both simply "exist" — so a summary built from an after-the-fact lookup
    /// would count re-imported documents as inserted. One indexed `_id` lookup before the batch
    /// removes the ambiguity entirely: the rows that already exist are reported as duplicates and
    /// never sent, and if the (now much rarer) insert still fails, `attribute` can subtract the
    /// documents that were there beforehand and be exact.
    ///
    /// The lookup costs nothing for rows whose `_id` Kalaki generated — a fresh `ObjectId` cannot
    /// collide, so those are not even asked about.
    private static func insert(
        _ batch: [PendingRow],
        session: MongoSession,
        request: ImportRequest,
        knownPreExisting: Set<BSONIdentity>? = nil
    ) async throws -> BatchOutcome {

        var outcome = BatchOutcome()
        let preExisting: Set<BSONIdentity>
        if let knownPreExisting {
            preExisting = knownPreExisting
        } else {
            preExisting = try await existingIdentifiers(
                batch.filter { !$0.hasGeneratedID }.map(\.identifier),
                session: session,
                request: request
            )
        }

        var seen = Set<BSONIdentity>()
        var sendable: [PendingRow] = []
        sendable.reserveCapacity(batch.count)
        for row in batch {
            let identity = BSONIdentity(row.identifier)
            if preExisting.contains(identity) {
                outcome.errors.append(
                    ImportRowError(
                        row: row.line,
                        message: "duplicate _id \(identity.rawValue) — \(request.namespace) already has that document",
                        excerpt: row.excerpt
                    )
                )
                continue
            }
            if !seen.insert(identity).inserted {
                outcome.errors.append(
                    ImportRowError(
                        row: row.line,
                        message: "duplicate _id \(identity.rawValue) — an earlier row in this file has the same _id",
                        excerpt: row.excerpt
                    )
                )
                continue
            }
            sendable.append(row)
        }
        guard !sendable.isEmpty else { return outcome }

        do {
            let result = try await session.insert(
                db: request.database,
                coll: request.collection,
                documents: sendable.map(\.document)
            )
            outcome.inserted += result.inserted
            return outcome
        } catch let error as KalakiError where error == .readOnlyProfile || error == .cancelled {
            throw error
        } catch is CancellationError {
            throw KalakiError.cancelled
        } catch {
            // Ordered insert stopped somewhere in the batch — find out exactly where.
            let attributed = try await attribute(
                sendable,
                session: session,
                request: request,
                batchError: error,
                preExisting: preExisting
            )
            outcome.inserted += attributed.inserted
            outcome.errors.append(contentsOf: attributed.errors)
            return outcome
        }
    }

    private static func upsert(
        _ batch: [PendingRow],
        session: MongoSession,
        request: ImportRequest
    ) async throws -> BatchOutcome {
        var outcome = BatchOutcome()
        let existing = try await existingIdentifiers(
            batch.filter { !$0.hasGeneratedID }.map(\.identifier),
            session: session,
            request: request
        )

        let replacements = batch.filter { existing.contains(BSONIdentity($0.identifier)) }
        let insertions = batch.filter { !existing.contains(BSONIdentity($0.identifier)) }

        if !insertions.isEmpty {
            // The lookup above already answered "which of these exist?" — none of them.
            let result = try await insert(insertions, session: session, request: request, knownPreExisting: [])
            outcome.inserted += result.inserted
            outcome.errors.append(contentsOf: result.errors)
        }

        for row in replacements {
            do {
                let result = try await session.replaceByID(
                    db: request.database,
                    coll: request.collection,
                    id: row.identifier,
                    replacement: row.document
                )
                if result.matched > 0 {
                    outcome.upserted += 1
                } else {
                    // Vanished between the lookup and the replace — insert it instead.
                    let inserted = try await session.insert(
                        db: request.database,
                        coll: request.collection,
                        documents: [row.document]
                    )
                    outcome.inserted += inserted.inserted
                }
            } catch let error as KalakiError where error == .readOnlyProfile || error == .cancelled {
                throw error
            } catch {
                outcome.errors.append(
                    ImportRowError(row: row.line, message: message(for: error), excerpt: row.excerpt)
                )
            }
        }
        return outcome
    }

    /// Re-reads which of a failed batch actually landed, then retries the rest one by one so
    /// every remaining failure names its own file row.
    private static func attribute(
        _ batch: [PendingRow],
        session: MongoSession,
        request: ImportRequest,
        batchError: Error,
        preExisting: Set<BSONIdentity>
    ) async throws -> BatchOutcome {
        var outcome = BatchOutcome()
        let landed = try await existingIdentifiers(batch.map(\.identifier), session: session, request: request)
        // Only documents that were *not* there before this batch were inserted by it.
        let arrived = landed.subtracting(preExisting)
        outcome.inserted = batch.filter { arrived.contains(BSONIdentity($0.identifier)) }.count

        for row in batch where !landed.contains(BSONIdentity(row.identifier)) {
            do {
                let result = try await session.insert(
                    db: request.database,
                    coll: request.collection,
                    documents: [row.document]
                )
                outcome.inserted += result.inserted
            } catch let error as KalakiError where error == .readOnlyProfile || error == .cancelled {
                throw error
            } catch {
                outcome.errors.append(
                    ImportRowError(row: row.line, message: message(for: error), excerpt: row.excerpt)
                )
            }
        }

        if outcome.errors.isEmpty {
            // The batch failed but every row is now present: report the server's own words
            // rather than swallowing the failure.
            outcome.errors.append(
                ImportRowError(
                    row: batch.first?.line ?? 0,
                    message: message(for: batchError),
                    excerpt: batch.first?.excerpt ?? ""
                )
            )
        }
        return outcome
    }

    /// The subset of `identifiers` that already exists in the target collection.
    private static func existingIdentifiers(
        _ identifiers: [Primitive],
        session: MongoSession,
        request: ImportRequest
    ) async throws -> Set<BSONIdentity> {
        guard !identifiers.isEmpty else { return [] }
        let page = try await session.runQuery(
            QuerySpec(
                db: request.database,
                coll: request.collection,
                filter: ["_id": ["$in": BSONDocument.array(identifiers)] as BSONDocument],
                projection: ["_id": Int32(1)],
                limit: identifiers.count
            )
        )
        return Set(page.docs.compactMap { $0["_id"].map(BSONIdentity.init) })
    }

    // MARK: - Helpers

    /// One readable sentence for any error a row can produce.
    /// True when the error means "the user stopped this run", not "this row is bad".
    static func isCancellation(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let kalaki = error as? KalakiError, kalaki == .cancelled { return true }
        return false
    }

    static func message(for error: Error) -> String {
        if let failure = error as? ImportRowFailure { return failure.message }
        if let kalaki = error as? KalakiError { return kalaki.errorDescription ?? kalaki.headline }
        let classified = MongoErrorClassifier.classify(error)
        return classified.errorDescription ?? String(describing: error)
    }
}
