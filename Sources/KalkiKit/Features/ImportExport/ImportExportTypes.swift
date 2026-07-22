import Foundation
import MongoKitten

// MARK: - Export shapes (IMPEX-1)

/// The four export shapes IMPEX-1 asks for: JSON array, NDJSON, and CSV — with the JSON pair
/// crossed by ``JSONFlavor`` (relaxed / canonical) to give the four JSON variants.
enum ExportFormat: String, CaseIterable, Identifiable, Sendable {
    case jsonArray
    case ndjson
    case csv

    var id: String { rawValue }

    var title: String {
        switch self {
        case .jsonArray: return "JSON array"
        case .ndjson: return "NDJSON"
        case .csv: return "CSV"
        }
    }

    /// Extension NSSavePanel offers, and the one the file is written with.
    var fileExtension: String {
        switch self {
        case .jsonArray: return "json"
        case .ndjson: return "ndjson"
        case .csv: return "csv"
        }
    }

    var isJSON: Bool { self != .csv }
}

/// Which documents an export covers (IMPEX-1 "collection or current results").
enum ExportScope: String, CaseIterable, Identifiable, Sendable {
    /// Every document in the collection, `_id` ascending.
    case wholeCollection
    /// The active query's filter / projection / sort, unpaged.
    case queryResults

    var id: String { rawValue }

    var title: String {
        switch self {
        case .wholeCollection: return "Whole collection"
        case .queryResults: return "Current query results"
        }
    }
}

/// Column separator for CSV export and import.
enum CSVDelimiter: String, CaseIterable, Identifiable, Sendable {
    case comma
    case semicolon
    case tab
    case pipe

    var id: String { rawValue }

    var title: String {
        switch self {
        case .comma: return "Comma  ,"
        case .semicolon: return "Semicolon  ;"
        case .tab: return "Tab  ⇥"
        case .pipe: return "Pipe  |"
        }
    }

    var character: Character {
        switch self {
        case .comma: return ","
        case .semicolon: return ";"
        case .tab: return "\t"
        case .pipe: return "|"
        }
    }

    /// The delimiter a sample line most likely uses — the import wizard's auto-detection.
    static func detect(in line: String) -> CSVDelimiter {
        var best = CSVDelimiter.comma
        var bestCount = -1
        for candidate in allCases {
            let count = CSVLine.split(line, delimiter: candidate.character).count
            if count > bestCount {
                bestCount = count
                best = candidate
            }
        }
        return best
    }
}

/// One CSV column in the export sheet: a dot path plus whether it is written and in what order.
struct CSVExportField: Identifiable, Hashable, Sendable {
    var path: String
    var isIncluded: Bool = true

    var id: String { path }
}

/// CSV-specific export settings (IMPEX-1 "field selection + flattening of dot paths").
struct CSVExportOptions: Sendable, Equatable {
    var fields: [CSVExportField] = []
    var delimiter: CSVDelimiter = .comma
    var writesHeaderRow = true
    /// Arrays and nested documents that have no scalar leaf are written as extended JSON rather
    /// than being dropped, so a CSV export never silently loses data.
    var flavorForNestedValues: JSONFlavor = .relaxed

    var includedPaths: [String] { fields.filter(\.isIncluded).map(\.path) }
}

/// Everything one export run needs.
struct ExportOptions: Sendable, Equatable {
    var format: ExportFormat = .jsonArray
    var flavor: JSONFlavor = .relaxed
    var isPretty = true
    var scope: ExportScope = .wholeCollection
    var csv = CSVExportOptions()
    /// Documents pulled per server round trip. Never the whole collection (IMPEX-3).
    var batchSize = 500
}

/// Outcome of an export run.
struct ExportOutcome: Sendable, Equatable {
    var documentsWritten: Int
    var bytesWritten: Int64
    var url: URL
    var elapsed: TimeInterval
}

// MARK: - Import shapes (IMPEX-2)

/// File shapes the import wizard accepts.
enum ImportFormat: String, CaseIterable, Identifiable, Sendable {
    case jsonArray
    case ndjson
    case csv

    var id: String { rawValue }

    var title: String {
        switch self {
        case .jsonArray: return "JSON array"
        case .ndjson: return "NDJSON"
        case .csv: return "CSV"
        }
    }

    /// Best guess from the first non-empty bytes of the file plus its extension.
    static func detect(fileExtension: String, firstBytes: String) -> ImportFormat {
        let head = firstBytes.drop { $0 == "\u{FEFF}" || $0.isWhitespace }
        if head.first == "[" { return .jsonArray }
        if head.first == "{" { return .ndjson }
        switch fileExtension.lowercased() {
        case "json": return .jsonArray
        case "ndjson", "jsonl": return .ndjson
        case "csv", "tsv": return .csv
        default: return head.first == "{" ? .ndjson : .csv
        }
    }
}

/// How an imported row's `_id` is applied to the target collection.
enum ImportTargetMode: String, CaseIterable, Identifiable, Sendable {
    /// Plain insert. A duplicate `_id` is an error for that row.
    case insert
    /// Replace the document with the same `_id`, insert it when there is none.
    case upsertOnID

    var id: String { rawValue }

    var title: String {
        switch self {
        case .insert: return "Insert"
        case .upsertOnID: return "Upsert on _id"
        }
    }

    var help: String {
        switch self {
        case .insert: return "Every row is inserted. A row whose _id already exists fails."
        case .upsertOnID: return "A row whose _id already exists replaces that document; the rest are inserted."
        }
    }
}

/// The BSON type an imported CSV column is coerced to (IMPEX-2 "type per column").
enum CSVValueType: String, CaseIterable, Identifiable, Sendable {
    case auto
    case string
    case int
    case double
    case decimal
    case bool
    case date
    case objectId

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "Auto"
        case .string: return "String"
        case .int: return "Int"
        case .double: return "Double"
        case .decimal: return "Decimal128"
        case .bool: return "Boolean"
        case .date: return "Date"
        case .objectId: return "ObjectId"
        }
    }

    var usesDateFormat: Bool { self == .date }
}

/// One CSV column → field mapping (import wizard step ②).
struct CSVColumnMapping: Identifiable, Hashable, Sendable {
    /// Header text as it appears in the file. Also the identity, so reordering is stable.
    var column: String
    /// Target field path. Dot paths create nested documents.
    var field: String
    var type: CSVValueType = .auto
    /// `strftime`-free format string handed to `DateFormatter` when ``type`` is `.date`.
    /// Empty means "ISO 8601 / epoch milliseconds".
    var dateFormat: String = ""
    var isSkipped = false

    var id: String { column }
}

/// Everything one import run needs.
struct ImportOptions: Sendable, Equatable {
    var format: ImportFormat = .ndjson
    var mode: ImportTargetMode = .insert
    var batchSize = 500
    /// `true` stops at the first bad row; `false` collects them and keeps going (IMPEX-2).
    var stopsOnError = false
    var delimiter: CSVDelimiter = .comma
    var hasHeaderRow = true
    var mappings: [CSVColumnMapping] = []

    var activeMappings: [CSVColumnMapping] { mappings.filter { !$0.isSkipped } }
}

/// One rejected row, with the file row number the user can go and look at.
struct ImportRowError: Identifiable, Hashable, Sendable {
    /// 1-based row number in the source file (header row counts as row 1 for CSV).
    var row: Int
    var message: String
    /// First ~160 characters of the offending row, so the summary is actionable.
    var excerpt: String

    var id: Int { row }

    /// `row 42 — Unexpected end of input` — the copyable summary line.
    var summaryLine: String { "row \(row) — \(message)" }
}

/// Outcome of an import run (IMPEX-2 summary screen).
struct ImportSummary: Sendable, Equatable {
    var inserted = 0
    var upserted = 0
    var failed = 0
    var rowsRead = 0
    var wasCancelled = false
    var elapsed: TimeInterval = 0
    /// Every error collected, oldest first. The summary screen shows the first 20.
    var errors: [ImportRowError] = []

    var succeeded: Int { inserted + upserted }

    /// `12,480 inserted · 3 upserted · 2 failed` — the summary headline.
    var headline: String {
        var parts = ["\(ShortCount.exact(Int64(inserted))) inserted"]
        if upserted > 0 { parts.append("\(ShortCount.exact(Int64(upserted))) upserted") }
        parts.append("\(ShortCount.exact(Int64(failed))) failed")
        return parts.joined(separator: " · ")
    }

    /// The error report written by "Export error report…".
    func errorReportJSON(source: URL, namespace: String) -> String {
        var rows = ""
        for (offset, error) in errors.enumerated() {
            if offset > 0 { rows += ",\n" }
            rows += "    {\n"
            rows += "      \"row\": \(error.row),\n"
            rows += "      \"message\": \(JSONText.quote(error.message)),\n"
            rows += "      \"excerpt\": \(JSONText.quote(error.excerpt))\n"
            rows += "    }"
        }
        return """
        {
          "source": \(JSONText.quote(source.path)),
          "namespace": \(JSONText.quote(namespace)),
          "rowsRead": \(rowsRead),
          "inserted": \(inserted),
          "upserted": \(upserted),
          "failed": \(failed),
          "cancelled": \(wasCancelled),
          "errors": [
        \(rows)
          ]
        }

        """
    }
}

// MARK: - Progress (STATE-2)

/// Live progress of an import or export run.
struct TransferProgress: Sendable, Equatable {
    var processed = 0
    /// Known up front for an export (the count), unknown for an import (the file is streamed).
    var total: Int?
    var bytes: Int64 = 0
    var elapsed: TimeInterval = 0

    /// `nil` when the total is unknown — the sheet then shows an indeterminate bar.
    var fraction: Double? {
        guard let total, total > 0 else { return nil }
        return min(1, Double(processed) / Double(total))
    }

    /// `12,480 of 50,000` or `12,480 documents`.
    var countText: String {
        if let total {
            return "\(ShortCount.exact(Int64(processed))) of \(ShortCount.exact(Int64(total)))"
        }
        return "\(ShortCount.exact(Int64(processed))) documents"
    }

    /// `4.2 MB written`.
    var bytesText: String { BSONBridge.byteCountText(Int(bytes)) }

    /// `1,300 docs/s` — honest only once a beat has passed.
    var rateText: String? {
        guard elapsed > 0.4, processed > 0 else { return nil }
        let rate = Double(processed) / elapsed
        return "\(ShortCount.exact(Int64(rate.rounded()))) docs/s"
    }
}

// MARK: - Small text helpers

/// JSON string quoting for the hand-written error report (the BSON writer quotes BSON values,
/// this quotes plain Swift strings).
enum JSONText {
    static func quote(_ text: String) -> String {
        var output = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            case let value where value.value < 0x20:
                output += String(format: "\\u%04x", value.value)
            default:
                output.unicodeScalars.append(scalar)
            }
        }
        return output + "\""
    }
}
