import Foundation
import MongoKitten

/// Fixture models for `#Preview` blocks and the snapshot harness **only**.
///
/// `ImageRenderer` is synchronous and cannot await a server, so a picture of the export sheet
/// mid-run has to be a model with a state pushed into it. Nothing here is ever connected — the
/// sessions are constructed but never `connect()`ed, so no fixture can reach a server even by
/// accident. The live behaviour these images stand in for is proven by
/// `swift run Kalaki --selftest import-export`.
@MainActor
enum ImportExportFixtures {

    static let connectionID = UUID(uuidString: "24000000-0000-0000-0000-0000000000AA") ?? UUID()

    static func profile(
        readOnly: Bool = false,
        environment: ConnectionEnvironment = .staging
    ) -> ConnectionProfile {
        var profile = ConnectionProfile(
            id: connectionID,
            name: "acme-staging",
            environment: environment,
            uriString: "mongodb://acme-staging.internal:27017"
        )
        profile.isReadOnly = readOnly
        profile.advanced.defaultDatabase = "shop"
        return profile
    }

    /// A session that is never connected — constructing one sends nothing.
    static func session(_ profile: ConnectionProfile) -> MongoSession {
        MongoSession(target: profile.mongoTarget)
    }

    /// The Documents tab query the "current query results" scope echoes.
    static func activeQuery() -> QuerySpec {
        var query = QuerySpec(db: "shop", coll: "orders")
        query.filter = ["status": "pending", "total": ["$gt": Int32(100)] as BSONDocument]
        query.sort = ["placedAt": Int32(-1)]
        query.limit = 50
        return query
    }

    /// The CSV columns an export offers, in the order a real `$sample` analysis returns them.
    static let csvFields: [CSVExportField] = [
        CSVExportField(path: "_id"),
        CSVExportField(path: "status"),
        CSVExportField(path: "total"),
        CSVExportField(path: "currency"),
        CSVExportField(path: "customer.id"),
        CSVExportField(path: "customer.name"),
        CSVExportField(path: "placedAt"),
        CSVExportField(path: "items", isIncluded: false),
    ]

    // MARK: - Export

    static func exportModel(
        readOnly: Bool = false,
        environment: ConnectionEnvironment = .staging,
        withActiveQuery: Bool = true
    ) -> ExportModel {
        let profile = profile(readOnly: readOnly, environment: environment)
        return ExportModel(
            session: session(profile),
            database: "shop",
            collection: "orders",
            profile: profile,
            activeQuery: withActiveQuery ? activeQuery() : nil,
            toasts: ToastCenter(),
            schemaCache: SchemaCache()
        )
    }

    /// Export sheet in its configure face, JSON array + relaxed.
    static func exportConfiguringJSON() -> ExportModel {
        let model = exportModel()
        model.options.scope = .wholeCollection
        model.options.format = .jsonArray
        model.installPreviewState(
            phase: .configuring,
            totalCount: CountResult(value: 1_284_930, isEstimate: false, strategy: .exact, elapsedMS: 41)
        )
        return model
    }

    /// Export sheet configured for CSV with a loaded field list.
    static func exportConfiguringCSV() -> ExportModel {
        let model = exportModel()
        model.options.format = .csv
        model.options.scope = .queryResults
        model.installPreviewState(
            phase: .configuring,
            totalCount: CountResult(value: 18_402, isEstimate: false, strategy: .exact, elapsedMS: 63),
            fields: csvFields
        )
        return model
    }

    /// CSV field list still being read.
    static func exportLoadingFields() -> ExportModel {
        let model = exportModel()
        model.options.format = .csv
        model.installPreviewState(phase: .configuring, isLoadingFields: true)
        return model
    }

    /// The field probe failed (STATE-3).
    static func exportFieldsFailed() -> ExportModel {
        let model = exportModel()
        model.options.format = .csv
        model.installPreviewState(
            phase: .configuring,
            totalCount: CountResult(value: 18_402, isEstimate: false, strategy: .exact, elapsedMS: 63),
            fieldsError: "Could not read a sample of shop.orders — operation exceeded time limit."
        )
        return model
    }

    /// Mid-export with a known total, so the bar is determinate (STATE-2).
    static func exportRunning() -> ExportModel {
        let model = exportModel()
        model.destination = URL(fileURLWithPath: "/Users/ann/Desktop/shop.orders-2026-07-21.json")
        model.installPreviewState(
            phase: .running,
            progress: TransferProgress(processed: 31_500, total: 50_000, bytes: 24_117_248, elapsed: 6.4),
            totalCount: CountResult(value: 50_000, isEstimate: false, strategy: .exact, elapsedMS: 22)
        )
        return model
    }

    static let finishedOutcome = ExportOutcome(
        documentsWritten: 50_000,
        bytesWritten: 38_204_416,
        url: URL(fileURLWithPath: "/Users/ann/Desktop/shop.orders-2026-07-21.json"),
        elapsed: 9.8
    )

    /// The done face with Reveal in Finder (STATE-5).
    static func exportFinished() -> ExportModel {
        let model = exportModel()
        model.destination = finishedOutcome.url
        model.installPreviewState(
            phase: .finished(finishedOutcome),
            progress: TransferProgress(
                processed: finishedOutcome.documentsWritten,
                total: finishedOutcome.documentsWritten,
                bytes: finishedOutcome.bytesWritten,
                elapsed: finishedOutcome.elapsed
            )
        )
        return model
    }

    /// The failed face (STATE-3).
    static func exportFailed() -> ExportModel {
        let model = exportModel()
        model.destination = finishedOutcome.url
        model.installPreviewState(
            phase: .failed(.server(code: 50, message: "operation exceeded time limit"))
        )
        return model
    }

    /// The cancelled face.
    static func exportCancelled() -> ExportModel {
        let model = exportModel()
        model.installPreviewState(
            phase: .cancelled,
            progress: TransferProgress(processed: 12_250, total: 50_000, bytes: 9_431_040, elapsed: 2.6)
        )
        return model
    }

    // MARK: - Import

    static let sampleCSVURL = URL(fileURLWithPath: "/Users/ann/Downloads/orders-export.csv")
    static let sampleJSONURL = URL(fileURLWithPath: "/Users/ann/Downloads/orders-export.ndjson")

    static let csvHeader = ["_id", "status", "total", "currency", "customer.name", "placedAt"]

    static let csvRecords: [[String]] = [
        ["68a1f0c2b41d9e2f3b9e4d1a", "pending", "249.50", "EUR", "Ann Ridley", "2024-05-18T04:00:00Z"],
        ["68a1f0c2b41d9e2f3b9e4d1b", "paid", "88.00", "EUR", "Bo Nilsen", "2024-05-18T06:12:44Z"],
        ["68a1f0c2b41d9e2f3b9e4d1c", "pending", "1204.99", "USD", "Chen Wu", "2024-05-19T09:31:02Z"],
        ["68a1f0c2b41d9e2f3b9e4d1d", "refunded", "12.25", "GBP", "Dara O'Neill", "2024-05-19T11:04:57Z"],
        ["68a1f0c2b41d9e2f3b9e4d1e", "paid", "560.00", "EUR", "Eli Sørensen", "2024-05-20T15:45:10Z"],
    ]

    static let jsonPreviewRows: [String] = [
        #"{"_id":{"$oid":"68a1f0c2b41d9e2f3b9e4d1a"},"status":"pending","total":{"$numberDecimal":"249.50"}}"#,
        #"{"_id":{"$oid":"68a1f0c2b41d9e2f3b9e4d1b"},"status":"paid","total":{"$numberDecimal":"88.00"}}"#,
        #"{"_id":{"$oid":"68a1f0c2b41d9e2f3b9e4d1c"},"status":"pending","total":{"$numberDecimal":"1204.99"}}"#,
        #"{"_id":{"$oid":"68a1f0c2b41d9e2f3b9e4d1d"},"status":"refunded","total":{"$numberDecimal":"12.25"}}"#,
        #"{"_id":{"$oid":"68a1f0c2b41d9e2f3b9e4d1e"},"status":"paid","total":{"$numberDecimal":"560.00"}}"#,
    ]

    static func importModel(
        readOnly: Bool = false,
        environment: ConnectionEnvironment = .staging
    ) -> ImportModel {
        let profile = profile(readOnly: readOnly, environment: environment)
        return ImportModel(
            session: session(profile),
            database: "shop",
            collection: "orders",
            profile: profile,
            toasts: ToastCenter()
        )
    }

    /// Step ① before anything is chosen (STATE-1).
    static func importEmpty() -> ImportModel {
        let model = importModel()
        model.installPreviewState(step: .file)
        return model
    }

    /// Step ① with a CSV loaded and its first rows shown.
    static func importFileLoaded() -> ImportModel {
        let model = importModel()
        model.options.format = .csv
        model.options.mappings = ImportModel.mappings(header: csvHeader, sampleRows: csvRecords)
        model.installPreviewState(
            step: .file,
            fileURL: sampleCSVURL,
            fileSizeBytes: 4_812_303,
            previewRows: csvRecords.map { CSVLine.join($0, delimiter: ",") },
            previewRecords: csvRecords,
            headerRow: csvHeader
        )
        return model
    }

    /// Step ① when the file could not be read (STATE-3).
    static func importFileFailed() -> ImportModel {
        let model = importModel()
        model.installPreviewState(
            step: .file,
            fileURL: nil,
            fileError: "No JSON documents were found in the first 256 KB of this file."
        )
        return model
    }

    /// Step ② for CSV — the mapping table.
    static func importMappingCSV() -> ImportModel {
        let model = importFileLoaded()
        model.installPreviewState(
            step: .mapping,
            fileURL: sampleCSVURL,
            fileSizeBytes: 4_812_303,
            previewRows: csvRecords.map { CSVLine.join($0, delimiter: ",") },
            previewRecords: csvRecords,
            headerRow: csvHeader
        )
        return model
    }

    /// Step ② for JSON — nothing to map, so it explains why.
    static func importMappingJSON() -> ImportModel {
        let model = importModel()
        model.options.format = .ndjson
        model.installPreviewState(
            step: .mapping,
            fileURL: sampleJSONURL,
            fileSizeBytes: 9_204_112,
            previewRows: jsonPreviewRows
        )
        return model
    }

    /// Step ③ — target options.
    static func importOptions() -> ImportModel {
        let model = importMappingCSV()
        model.options.mode = .upsertOnID
        model.installPreviewState(
            step: .options,
            fileURL: sampleCSVURL,
            fileSizeBytes: 4_812_303,
            previewRows: csvRecords.map { CSVLine.join($0, delimiter: ",") },
            previewRecords: csvRecords,
            headerRow: csvHeader
        )
        return model
    }

    /// Step ③ on a read-only connection — Import is blocked and says so (CONN-8).
    static func importReadOnly() -> ImportModel {
        let model = importModel(readOnly: true)
        model.options.format = .ndjson
        model.installPreviewState(
            step: .options,
            fileURL: sampleJSONURL,
            fileSizeBytes: 9_204_112,
            previewRows: jsonPreviewRows
        )
        return model
    }

    /// Mid-import: the total is unknown because the file is streamed (STATE-2).
    static func importRunning() -> ImportModel {
        let model = importModel()
        model.options.format = .ndjson
        model.installPreviewState(
            step: .running,
            fileURL: sampleJSONURL,
            fileSizeBytes: 9_204_112,
            previewRows: jsonPreviewRows,
            progress: TransferProgress(processed: 26_500, total: nil, bytes: 5_242_880, elapsed: 4.1)
        )
        return model
    }

    static let cleanSummary = ImportSummary(
        inserted: 50_000,
        upserted: 0,
        failed: 0,
        rowsRead: 50_000,
        wasCancelled: false,
        elapsed: 11.7,
        errors: []
    )

    static let errorSummary = ImportSummary(
        inserted: 4_996,
        upserted: 0,
        failed: 4,
        rowsRead: 5_000,
        wasCancelled: false,
        elapsed: 2.3,
        errors: [
            ImportRowError(
                row: 118,
                message: "column 'total': 'n/a' is not a valid Decimal128",
                excerpt: "68a1f0c2b41d9e2f3b9e4d90,pending,n/a,EUR,Ann Ridley"
            ),
            ImportRowError(
                row: 401,
                message: "ragged row: 8 values for 6 columns",
                excerpt: "68a1f0c2b41d9e2f3b9e4e11,paid,55.00,EUR,\"Bo, Nilsen\",2024-05-18,extra,extra"
            ),
            ImportRowError(
                row: 2_710,
                message: "E11000 duplicate key error collection: shop.orders index: _id_",
                excerpt: "68a1f0c2b41d9e2f3b9e4d1a,pending,249.50,EUR,Ann Ridley"
            ),
            ImportRowError(
                row: 4_884,
                message: "column 'placedAt': 'yesterday' is not a valid Date",
                excerpt: "68a1f0c2b41d9e2f3b9e4f02,paid,19.99,GBP,Dara O'Neill,yesterday"
            ),
        ]
    )

    static let cancelledSummary = ImportSummary(
        inserted: 12_500,
        upserted: 0,
        failed: 0,
        rowsRead: 12_500,
        wasCancelled: true,
        elapsed: 3.2,
        errors: []
    )

    /// The clean summary face (STATE-5).
    static func importSummaryClean() -> ImportModel {
        summaryModel(cleanSummary)
    }

    /// The summary with per-row errors (IMPEX-2).
    static func importSummaryWithErrors() -> ImportModel {
        summaryModel(errorSummary)
    }

    /// The summary after a cancel — rows already written stay written.
    static func importSummaryCancelled() -> ImportModel {
        summaryModel(cancelledSummary)
    }

    private static func summaryModel(_ summary: ImportSummary) -> ImportModel {
        let model = importModel()
        model.options.format = .ndjson
        model.installPreviewState(
            step: .summary,
            fileURL: sampleJSONURL,
            fileSizeBytes: 9_204_112,
            previewRows: jsonPreviewRows,
            progress: TransferProgress(
                processed: summary.rowsRead,
                total: nil,
                bytes: 9_204_112,
                elapsed: summary.elapsed
            ),
            summary: summary
        )
        return model
    }

    /// The run itself failed before any summary existed (STATE-3).
    static func importRunFailed() -> ImportModel {
        let model = importModel()
        model.options.format = .ndjson
        model.installPreviewState(
            step: .summary,
            fileURL: sampleJSONURL,
            fileSizeBytes: 9_204_112,
            previewRows: jsonPreviewRows,
            runError: .network("connection to 127.0.0.1:27017 was reset")
        )
        return model
    }
}
