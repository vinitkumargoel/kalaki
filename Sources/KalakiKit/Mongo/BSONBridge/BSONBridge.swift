import Foundation
import MongoKitten

/// The single translation layer between BSON and everything Kalaki shows or accepts.
///
/// Every view renders through `display`/`typeName`/`color`; every editable BSON surface parses
/// through `parseRelaxed`; every copy/export path serialises through `extendedJSON` or
/// `mongoshCommand`. Keeping all of it here is what makes "the ObjectId looks the same in the
/// table, the tree, the JSON view and the clipboard" true by construction.
public enum BSONBridge {

    // MARK: - Parsing (QRY-3)

    /// Parses relaxed JSON into a document. See ``RelaxedJSONParser`` for the accepted grammar.
    public static func parseRelaxed(_ text: String) throws -> BSONDocument {
        try RelaxedJSONParser.parseDocument(text)
    }

    /// Parses a relaxed-JSON array of pipeline stages (AGG-3).
    public static func parseRelaxedPipeline(_ text: String) throws -> [BSONDocument] {
        try RelaxedJSONParser.parseArray(text)
    }

    /// Parses a single relaxed-JSON value, for the inline cell editor (CRUD-3).
    public static func parseRelaxedValue(_ text: String) throws -> Primitive {
        try RelaxedJSONParser.parseValue(text)
    }

    // MARK: - Decimal128

    /// The decimal128 carried by `value`, whatever form it arrived in.
    ///
    /// Server documents carry decimal128 as a Kalaki sentinel binary (see ``RawBSON``). A driver
    /// `Decimal128` — anything built inside the BSON package rather than read through
    /// ``MongoSession`` — is recovered by reflection where the library left the bits intact, and
    /// reported as `nil` where it did not, so no caller ever renders a plausible wrong number.
    public static func decimal128(_ value: Primitive) -> KalakiDecimal128? {
        if let binary = value as? Binary, let payload = RawBSON.sentinelPayload(binary) {
            return KalakiDecimal128(rawLittleEndian: payload)
        }
        if let stub = value as? Decimal128 {
            return KalakiDecimal128.fromLibraryValue(stub)
        }
        return nil
    }

    /// A decimal128 wrapped as the sentinel binary that survives the driver's broken codec.
    public static func makeDecimal128(_ text: String) throws -> Primitive {
        RawBSON.sentinelBinary(from: try KalakiDecimal128.parse(text).rawLittleEndianBytes)
    }

    // MARK: - Type identity (VIEW-2 header hints)

    /// Short mono type hint shown in table headers and tree rows.
    public static func typeName(_ value: Primitive) -> String {
        switch value {
        case let binary as Binary:
            return RawBSON.sentinelPayload(binary) != nil ? "dec" : "bin"
        case is ObjectId: return "oid"
        case is String: return "str"
        case let document as Document: return document.isArray ? "[ ]" : "{ }"
        case is Date: return "date"
        case is Bool: return "bool"
        case is Int32: return "int"
        case is Int: return "long"
        case is Double: return "dbl"
        case is Decimal128: return "dec"
        case is Null: return "null"
        case is RegularExpression: return "regex"
        case is Timestamp: return "ts"
        case is JavaScriptCode, is JavaScriptCodeWithScope: return "code"
        case is MinKey: return "minKey"
        case is MaxKey: return "maxKey"
        default: return "?"
        }
    }

    /// Colour bucket from PRD §3.1. `Theme` resolves the actual colour.
    public static func color(_ value: Primitive) -> BSONColorToken {
        switch value {
        case let binary as Binary:
            return RawBSON.sentinelPayload(binary) != nil ? .number : .neutral
        case is ObjectId: return .objectId
        case is String: return .string
        case is Date: return .date
        case is Bool: return .boolean
        case is Int32, is Int, is Double, is Decimal128, is Timestamp: return .number
        case is Null: return .null
        default: return .neutral
        }
    }

    // MARK: - Display (VIEW-2/3/4, SET-4)

    /// One-line rendering of a value for a table cell, tree row or status line.
    public static func display(_ value: Primitive, settings: DisplaySettings = .default) -> String {
        let text = rawDisplay(value, settings: settings)
        return middleTruncate(text, limit: settings.maximumPreviewCharacters)
    }

    /// `display` without the length cap — for tooltips and single-value inspectors.
    public static func rawDisplay(_ value: Primitive, settings: DisplaySettings = .default) -> String {
        switch value {
        case let objectId as ObjectId:
            switch settings.objectIdStyle {
            case .full: return objectId.hexString
            case .middleTruncated: return middleTruncate(objectId.hexString, limit: 18)
            }

        case let text as String:
            return text

        case let binary as Binary:
            if let payload = RawBSON.sentinelPayload(binary), let decimal = KalakiDecimal128(rawLittleEndian: payload) {
                return decimal.description
            }
            return describeBinary(binary, settings: settings)

        case let date as Date:
            switch settings.dateStyle {
            case .isoUTC: return KalakiFormatters.iso8601.string(from: date)
            case .local: return KalakiFormatters.localDateTime.string(from: date)
            case .relative: return KalakiFormatters.relative.localizedString(for: date, relativeTo: Date())
            }

        case let flag as Bool:
            return flag ? "true" : "false"

        case let number as Int32:
            return String(number)

        case let number as Int:
            return String(number)

        case let number as Double:
            return describeDouble(number, precision: settings.doublePrecision)

        case let decimal as Decimal128:
            // Not reachable for server data (see RawBSON), but recoverable when the library kept
            // the bits; the placeholder only appears when they are genuinely lost.
            guard let recovered = KalakiDecimal128.fromLibraryValue(decimal) else {
                return "Decimal128(value not recoverable)"
            }
            return recovered.description

        case is Null:
            return "null"

        case let document as Document:
            if document.isArray { return "[\(document.count)]" }
            return "{\(document.count)}" + documentPreview(document, settings: settings)

        case let regex as RegularExpression:
            return "/\(regex.pattern)/\(regex.options)"

        case let stamp as Timestamp:
            return "Timestamp(\(stamp.timestamp), \(stamp.increment))"

        case let code as JavaScriptCode:
            return code.code

        case let code as JavaScriptCodeWithScope:
            return code.code

        case is MinKey:
            return "MinKey"

        case is MaxKey:
            return "MaxKey"

        default:
            return String(describing: value)
        }
    }

    /// ` id, name, total` — the chip preview beside a nested document in the table (VIEW-2).
    private static func documentPreview(_ document: Document, settings: DisplaySettings) -> String {
        let keys = document.keys.prefix(3)
        guard !keys.isEmpty else { return "" }
        let suffix = document.count > keys.count ? ", …" : ""
        return " " + keys.joined(separator: ", ") + suffix
    }

    private static func describeBinary(_ binary: Binary, settings: DisplaySettings) -> String {
        let data = binary.data
        let subtype = binary.subType.identifierByte
        switch settings.binaryStyle {
        case .sizeOnly:
            return "BinData(\(subtype), \(byteCountText(data.count)))"
        case .hexadecimal:
            let hex = data.map { String(format: "%02x", $0) }.joined()
            return "BinData(\(subtype), 0x\(hex))"
        case .base64:
            if case .uuid = binary.subType, data.count == 16 {
                return "UUID(\"\(uuidText(from: data))\")"
            }
            return "BinData(\(subtype), \"\(data.base64EncodedString())\")"
        }
    }

    private static func uuidText(from data: Data) -> String {
        let bytes = Array(data)
        let uuid = UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
        return uuid.uuidString.lowercased()
    }

    static func byteCountText(_ count: Int) -> String {
        let units = ["B", "KB", "MB", "GB", "TB"]
        var value = Double(count)
        var unit = 0
        while value >= 1024 && unit < units.count - 1 {
            value /= 1024
            unit += 1
        }
        return unit == 0 ? "\(count) B" : String(format: "%.1f %@", value, units[unit])
    }

    static func describeDouble(_ value: Double, precision: Int?) -> String {
        if value.isNaN { return "NaN" }
        if value.isInfinite { return value < 0 ? "-Infinity" : "Infinity" }
        if let precision {
            return String(format: "%.\(precision)g", value)
        }
        if value == value.rounded(), abs(value) < 1e15 {
            return String(format: "%.1f", value)
        }
        return String(value)
    }

    /// `68a1f0c2…3b9e4d1a` — never wraps, keeps both ends (PRD §3.1 truncation rule).
    public static func middleTruncate(_ text: String, limit: Int) -> String {
        guard limit > 4, text.count > limit else { return text }
        let keep = limit - 1
        let head = keep - keep / 2
        let tail = keep / 2
        return String(text.prefix(head)) + "…" + String(text.suffix(tail))
    }

    // MARK: - Extended JSON (VIEW-3, VIEW-5, IMPEX-1)

    /// Serialises a document as extended JSON in the requested flavor.
    public static func extendedJSON(
        _ document: BSONDocument,
        flavor: JSONFlavor = .relaxed,
        pretty: Bool = true
    ) -> String {
        var output = ""
        ExtendedJSONWriter(flavor: flavor, pretty: pretty).write(document: document, into: &output, depth: 0)
        return output
    }

    /// Serialises any single value as extended JSON.
    public static func extendedJSON(
        value: Primitive,
        flavor: JSONFlavor = .relaxed,
        pretty: Bool = false
    ) -> String {
        var output = ""
        ExtendedJSONWriter(flavor: flavor, pretty: pretty).write(value: value, into: &output, depth: 0)
        return output
    }

    // MARK: - mongosh (QRY-7)

    /// `db.orders.find({ status: "paid" }).sort({ placedAt: -1 }).limit(50)` — pasteable into
    /// `mongosh` verbatim.
    public static func mongoshCommand(for query: QuerySpec) -> String {
        var text = "db.\(shellCollectionAccessor(query.coll)).find("
        text += extendedJSON(value: query.filter ?? [:], flavor: .shell, pretty: false)
        if let projection = query.projection, !projection.isEmpty {
            text += ", " + extendedJSON(value: projection, flavor: .shell, pretty: false)
        }
        text += ")"
        if let sort = query.sort, !sort.isEmpty {
            text += ".sort(" + extendedJSON(value: sort, flavor: .shell, pretty: false) + ")"
        }
        if query.skip > 0 { text += ".skip(\(query.skip))" }
        if query.limit > 0 { text += ".limit(\(query.limit))" }
        if let collation = query.collation, !collation.isEmpty {
            text += ".collation(" + extendedJSON(value: collation, flavor: .shell, pretty: false) + ")"
        }
        if let maxTimeMS = query.maxTimeMS { text += ".maxTimeMS(\(maxTimeMS))" }
        return text
    }

    /// `db.orders.aggregate([...])` for the aggregation builder (AGG-5).
    public static func mongoshCommand(
        database: String,
        collection: String,
        pipeline: [BSONDocument]
    ) -> String {
        let stages = pipeline
            .map { extendedJSON(value: $0, flavor: .shell, pretty: false) }
            .joined(separator: ", ")
        return "db.\(shellCollectionAccessor(collection)).aggregate([\(stages)])"
    }

    /// `orders` stays a property access; `my-coll` needs bracket syntax.
    static func shellCollectionAccessor(_ name: String) -> String {
        let isIdentifier = !name.isEmpty
            && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }
            && !(name.first?.isNumber ?? true)
        return isIdentifier ? name : "getCollection(\"\(name)\")"
    }
}
