import Foundation
import MongoKitten

// MARK: - Record parsing (RFC 4180)

/// Incremental CSV record parser.
///
/// Fed arbitrary chunks of text by the streaming reader, it emits one `[String]` per logical
/// record — so a quoted field containing newlines or delimiters survives a chunk boundary intact
/// and the importer never has to hold the file in memory (IMPEX-3).
final class CSVRecordParser {

    private let delimiter: Character
    private var fields: [String] = []
    private var current = ""
    private var isInsideQuotes = false
    /// A `"` seen inside a quoted field: either the closing quote or the first half of `""`.
    private var hasPendingQuote = false
    /// Distinguishes "no data yet" from "one empty field", so a trailing newline does not emit
    /// a spurious empty record.
    private var hasContent = false
    /// Set when a record ended on a bare `\r`, so an `\n` arriving in the *next* chunk is part of
    /// the same line break rather than a second one. (Within one chunk Swift already hands
    /// `\r\n` over as a single `Character`.)
    private var pendingCarriageReturn = false

    init(delimiter: Character) {
        self.delimiter = delimiter
    }

    /// Consumes a chunk, calling `emit` once per completed record.
    func consume(_ text: String, emit: ([String]) -> Void) {
        for character in text {
            consume(character, emit: emit)
        }
    }

    /// Emits whatever is still buffered — the last record of a file with no trailing newline.
    func finish(emit: ([String]) -> Void) {
        if hasPendingQuote {
            isInsideQuotes = false
            hasPendingQuote = false
        }
        guard hasContent || !fields.isEmpty || !current.isEmpty else { return }
        fields.append(current)
        emit(fields)
        reset()
    }

    private func consume(_ character: Character, emit: ([String]) -> Void) {
        let followsCarriageReturn = pendingCarriageReturn
        pendingCarriageReturn = false

        if isInsideQuotes {
            if hasPendingQuote {
                hasPendingQuote = false
                if character == "\"" {
                    current.append("\"")
                    return
                }
                isInsideQuotes = false
                // Fall through: the character after the closing quote is ordinary.
            } else if character == "\"" {
                hasPendingQuote = true
                return
            } else {
                current.append(character)
                hasContent = true
                return
            }
        }

        switch character {
        case "\"":
            if current.isEmpty {
                isInsideQuotes = true
                hasContent = true
            } else {
                // A stray quote mid-field: keep it rather than losing a character.
                current.append(character)
            }
        case delimiter:
            fields.append(current)
            current = ""
            hasContent = true
        case "\n":
            // The `\r` half already ended the record; this is the same line break.
            if followsCarriageReturn { return }
            endRecord(emit)
        case "\r\n":
            endRecord(emit)
        case "\r":
            // Classic-Mac line ending, or the first half of a `\r\n` split across chunks.
            pendingCarriageReturn = true
            endRecord(emit)
        default:
            current.append(character)
            hasContent = true
        }
    }

    private func endRecord(_ emit: ([String]) -> Void) {
        fields.append(current)
        current = ""
        emit(fields)
        reset()
    }

    private func reset() {
        fields = []
        current = ""
        hasContent = false
        isInsideQuotes = false
        hasPendingQuote = false
    }
}

/// One-shot helpers over ``CSVRecordParser`` for single lines.
enum CSVLine {

    /// Splits one already-complete record.
    static func split(_ line: String, delimiter: Character) -> [String] {
        let parser = CSVRecordParser(delimiter: delimiter)
        var records: [[String]] = []
        parser.consume(line, emit: { records.append($0) })
        parser.finish(emit: { records.append($0) })
        return records.first ?? []
    }

    /// Quotes a value when it contains the delimiter, a quote or a newline (RFC 4180).
    static func escape(_ value: String, delimiter: Character) -> String {
        let needsQuotes = value.contains(delimiter)
            || value.contains("\"")
            || value.contains("\n")
            || value.contains("\r")
        guard needsQuotes else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Joins one record.
    static func join(_ values: [String], delimiter: Character) -> String {
        values.map { escape($0, delimiter: delimiter) }.joined(separator: String(delimiter))
    }
}

// MARK: - Value coercion (IMPEX-2 "type per column")

/// Turns CSV text into BSON, and guesses which type a column holds.
enum CSVValueCoding {

    /// Thrown by ``value(for:type:dateFormat:)`` so a bad cell becomes a per-row error rather
    /// than a silent `null`.
    struct CoercionError: Error, CustomStringConvertible {
        let column: String
        let text: String
        let type: CSVValueType

        var description: String {
            "column '\(column)': '\(BSONBridge.middleTruncate(text, limit: 40))' is not a valid \(type.title)"
        }
    }

    /// The BSON value for one cell, or `nil` when the cell is empty (the field is then omitted,
    /// which is what keeps a sparse CSV from writing a wall of nulls).
    static func value(
        for text: String,
        type: CSVValueType,
        dateFormat: String,
        column: String = ""
    ) throws -> Primitive? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }

        func fail() -> CoercionError { CoercionError(column: column, text: text, type: type) }

        switch type {
        case .auto:
            return automatic(trimmed)

        case .string:
            return text

        case .int:
            guard let value = Int(trimmed) else { throw fail() }
            return narrowedInteger(value)

        case .double:
            guard let value = Double(trimmed) else { throw fail() }
            return value

        case .decimal:
            guard let decimal = try? BSONBridge.makeDecimal128(trimmed) else { throw fail() }
            return decimal

        case .bool:
            switch trimmed.lowercased() {
            case "true", "t", "yes", "y", "1": return true
            case "false", "f", "no", "n", "0": return false
            default: throw fail()
            }

        case .date:
            guard let date = parseDate(trimmed, format: dateFormat) else { throw fail() }
            return date

        case .objectId:
            guard let objectId = ObjectId(trimmed) else { throw fail() }
            return objectId
        }
    }

    /// `.auto` inference for one value. Never throws — anything unrecognised stays a string.
    static func automatic(_ trimmed: String) -> Primitive {
        switch trimmed.lowercased() {
        case "true": return true
        case "false": return false
        case "null": return Null()
        default: break
        }
        if let value = Int(trimmed) { return narrowedInteger(value) }
        if looksNumeric(trimmed), let value = Double(trimmed) { return value }
        if isObjectIdHex(trimmed), let objectId = ObjectId(trimmed) { return objectId }
        if trimmed.count >= 10, let date = KalakiFormatters.parseISO8601(trimmed) { return date }
        return trimmed
    }

    /// `1` stays a 32-bit int, `9_000_000_000` becomes a 64-bit long — matching what the server
    /// would store for the same literal.
    static func narrowedInteger(_ value: Int) -> Primitive {
        if value >= Int(Int32.min), value <= Int(Int32.max) { return Int32(value) }
        return value
    }

    static func parseDate(_ text: String, format: String) -> Date? {
        let trimmedFormat = format.trimmingCharacters(in: .whitespaces)
        if trimmedFormat.isEmpty {
            if let date = KalakiFormatters.parseISO8601(text) { return date }
            if let milliseconds = Int(text) { return Date(timeIntervalSince1970: Double(milliseconds) / 1000) }
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = trimmedFormat
        return formatter.date(from: text)
    }

    private static func looksNumeric(_ text: String) -> Bool {
        var hasDigit = false
        for character in text {
            if character.isNumber { hasDigit = true; continue }
            if "+-.eE".contains(character) { continue }
            return false
        }
        return hasDigit
    }

    static func isObjectIdHex(_ text: String) -> Bool {
        text.count == 24 && text.allSatisfy { $0.isHexDigit }
    }

    // MARK: Column guessing (wizard step ②)

    /// The type the wizard pre-selects for a column, from its sampled values.
    ///
    /// Deliberately conservative: one value that does not fit demotes the whole column, so a
    /// column of ids that happens to start with three numbers is not typed as `int`.
    static func guessType(samples: [String]) -> CSVValueType {
        let values = samples
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !values.isEmpty else { return .auto }

        if values.allSatisfy({ isObjectIdHex($0) }) { return .objectId }
        if values.allSatisfy({ ["true", "false", "yes", "no"].contains($0.lowercased()) }) { return .bool }
        if values.allSatisfy({ Int($0) != nil }) { return .int }
        if values.allSatisfy({ looksNumeric($0) && Double($0) != nil }) {
            // A decimal-looking column with more than 6 significant digits is safer as decimal128.
            let needsDecimal = values.contains { text in
                guard let separator = text.firstIndex(of: ".") else { return false }
                return text.distance(from: text.index(after: separator), to: text.endIndex) > 6
            }
            return needsDecimal ? .decimal : .double
        }
        if values.allSatisfy({ KalakiFormatters.parseISO8601($0) != nil }) { return .date }
        return .string
    }

    /// Turns a header cell into a field name. Empty headers become `field1`, `field2`, …
    static func fieldName(forHeader header: String, index: Int) -> String {
        let trimmed = header.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "field\(index + 1)" : trimmed
    }
}

// MARK: - Row assembly

/// Builds a BSON document out of one CSV record and the wizard's column mappings.
enum CSVRowBuilder {

    /// Applies `mappings` to `record`, creating nested documents for dot paths.
    ///
    /// A record with fewer cells than there are mappings is not an error by itself — the missing
    /// fields are simply absent — but a record with *more* cells than headers is ragged and is
    /// reported, because that usually means a quoting bug the user wants to know about.
    static func document(
        from record: [String],
        mappings: [CSVColumnMapping],
        headerCount: Int
    ) throws -> BSONDocument {
        if record.count > headerCount {
            throw ImportRowFailure(
                "ragged row: \(record.count) values for \(headerCount) column\(headerCount == 1 ? "" : "s")"
            )
        }
        var document = BSONDocument()
        // `mappings` is in file-column order, so the array index *is* the column index.
        for (columnIndex, mapping) in mappings.enumerated() where !mapping.isSkipped {
            guard columnIndex < record.count else { continue }
            let value: Primitive?
            do {
                value = try CSVValueCoding.value(
                    for: record[columnIndex],
                    type: mapping.type,
                    dateFormat: mapping.dateFormat,
                    column: mapping.column
                )
            } catch let error as CSVValueCoding.CoercionError {
                throw ImportRowFailure(error.description)
            }
            guard let value else { continue }
            set(&document, path: mapping.field, value: value)
        }
        return document
    }

    /// Writes `value` at a dot path, creating intermediate documents.
    static func set(_ document: inout BSONDocument, path: String, value: Primitive) {
        let components = path.split(separator: ".").map(String.init)
        guard let first = components.first else { return }
        if components.count == 1 {
            document[first] = value
            return
        }
        var child = (document[first] as? BSONDocument) ?? BSONDocument()
        set(&child, path: components.dropFirst().joined(separator: "."), value: value)
        document[first] = child
    }
}

/// A single row that could not be turned into a document. Carries only the message; the row
/// number and excerpt are attached by the engine, which knows where it is in the file.
struct ImportRowFailure: Error, CustomStringConvertible {
    let message: String
    init(_ message: String) { self.message = message }
    var description: String { message }
}
