import Foundation
import MongoKitten

// MARK: - Change Type ▸ (CRUD-3)

/// Converts a cell value from one BSON type to another.
///
/// Pure and free of any session or view, so every rule below is unit-tested directly. The
/// contract the menu promises is: **convert the current value where that is meaningful, otherwise
/// seed an empty value of the target type** — and never silently produce a plausible wrong number
/// (an unparseable string becomes the type's empty value, not `0` dressed up as the old text).
enum DocumentTypeConversion {

    /// The converted value, plus whether the old value survived the trip.
    struct Result: Equatable {
        let value: Primitive
        /// `false` when the old value could not be expressed in the target type and an empty
        /// value of that type was seeded instead — the toast says so.
        let preservedValue: Bool

        static func == (lhs: Result, rhs: Result) -> Bool {
            lhs.preservedValue == rhs.preservedValue
                && DocumentEditorText.fingerprint(["v": lhs.value]) == DocumentEditorText.fingerprint(["v": rhs.value])
        }
    }

    static func convert(_ value: Primitive?, to type: BSONTypeChoice) -> Result {
        switch type {
        case .string: return toString(value)
        case .int32: return toInt32(value)
        case .int64: return toInt64(value)
        case .double: return toDouble(value)
        case .decimal128: return toDecimal(value)
        case .bool: return toBool(value)
        case .date: return toDate(value)
        case .objectId: return toObjectId(value)
        case .null: return Result(value: Null(), preservedValue: value is Null)
        }
    }

    // MARK: Individual targets

    private static func toString(_ value: Primitive?) -> Result {
        guard let value, !(value is Null) else { return Result(value: "", preservedValue: false) }
        if let text = value as? String { return Result(value: text, preservedValue: true) }
        if value is Document {
            // A container cannot become a scalar without losing it; the menu never offers this
            // for containers, and if it is ever reached the old value is not destroyed silently.
            return Result(value: "", preservedValue: false)
        }
        return Result(value: BSONBridge.rawDisplay(value, settings: .default), preservedValue: true)
    }

    private static func toInt32(_ value: Primitive?) -> Result {
        guard let number = numericValue(value), let narrowed = Int32(exactly: number.rounded(.towardZero)) else {
            return Result(value: Int32(0), preservedValue: false)
        }
        return Result(value: narrowed, preservedValue: true)
    }

    private static func toInt64(_ value: Primitive?) -> Result {
        guard let number = numericValue(value), let widened = Int(exactly: number.rounded(.towardZero)) else {
            return Result(value: Int(0), preservedValue: false)
        }
        return Result(value: widened, preservedValue: true)
    }

    private static func toDouble(_ value: Primitive?) -> Result {
        guard let number = numericValue(value) else { return Result(value: Double(0), preservedValue: false) }
        return Result(value: number, preservedValue: true)
    }

    private static func toDecimal(_ value: Primitive?) -> Result {
        let text = decimalText(value)
        if let text, let decimal = try? BSONBridge.makeDecimal128(text) {
            return Result(value: decimal, preservedValue: true)
        }
        // `0` always parses, so the fallback cannot itself fail; if it somehow did, a null is a
        // more honest cell than a wrong number.
        guard let zero = try? BSONBridge.makeDecimal128("0") else {
            return Result(value: Null(), preservedValue: false)
        }
        return Result(value: zero, preservedValue: false)
    }

    private static func toBool(_ value: Primitive?) -> Result {
        switch value {
        case let flag as Bool: return Result(value: flag, preservedValue: true)
        case let text as String:
            switch text.trimmingCharacters(in: .whitespaces).lowercased() {
            case "true", "yes", "y", "1": return Result(value: true, preservedValue: true)
            case "false", "no", "n", "0": return Result(value: false, preservedValue: true)
            default: return Result(value: false, preservedValue: false)
            }
        default:
            guard let number = numericValue(value) else { return Result(value: false, preservedValue: false) }
            return Result(value: number != 0, preservedValue: true)
        }
    }

    private static func toDate(_ value: Primitive?) -> Result {
        switch value {
        case let date as Date:
            return Result(value: date, preservedValue: true)
        case let text as String:
            if let date = KalakiFormatters.parseISO8601(text) { return Result(value: date, preservedValue: true) }
            return Result(value: Date(), preservedValue: false)
        case is Int, is Int32, is Double:
            guard let milliseconds = numericValue(value) else { return Result(value: Date(), preservedValue: false) }
            return Result(
                value: Date(timeIntervalSince1970: milliseconds / 1_000),
                preservedValue: true
            )
        default:
            return Result(value: Date(), preservedValue: false)
        }
    }

    private static func toObjectId(_ value: Primitive?) -> Result {
        if let objectId = value as? ObjectId { return Result(value: objectId, preservedValue: true) }
        if let text = value as? String, let objectId = ObjectId(text) {
            return Result(value: objectId, preservedValue: true)
        }
        return Result(value: ObjectId(), preservedValue: false)
    }

    // MARK: Shared coercions

    /// A `Double` view of any numeric-ish value, or `nil` when there is none.
    static func numericValue(_ value: Primitive?) -> Double? {
        switch value {
        case let number as Int32: return Double(number)
        case let number as Int: return Double(number)
        case let number as Double: return number
        case let flag as Bool: return flag ? 1 : 0
        case let date as Date: return date.timeIntervalSince1970 * 1_000
        case let text as String: return Double(text.trimmingCharacters(in: .whitespaces))
        default:
            if let value, let decimal = BSONBridge.decimal128(value) { return Double(decimal.description) }
            return nil
        }
    }

    /// Decimal text that keeps full precision where the source already is a decimal.
    private static func decimalText(_ value: Primitive?) -> String? {
        guard let value else { return nil }
        if let decimal = BSONBridge.decimal128(value) { return decimal.description }
        switch value {
        case let number as Int32: return String(number)
        case let number as Int: return String(number)
        case let number as Double: return BSONBridge.describeDouble(number, precision: nil)
        case let text as String:
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            return Double(trimmed) == nil ? nil : trimmed
        case let flag as Bool: return flag ? "1" : "0"
        default: return nil
        }
    }
}

// MARK: - Inline value coding (CRUD-3)

/// Text ⇄ value for the inline cell editor, with the cell's **current type** as the target.
///
/// CRUD-3 says "type preserved": typing `9` into an `int` cell must produce an `int`, into a
/// `double` cell a `double`, and into a `string` cell the three characters `"9"` rather than a
/// number. That means the parse cannot be the generic relaxed-JSON one — it has to be told what
/// the cell already holds.
enum InlineValueCoding {

    /// Editable text for a value: a string edits as its bare characters, everything else as its
    /// shell literal.
    static func text(for value: Primitive?) -> String {
        guard let value else { return "" }
        if let text = value as? String { return text }
        if value is Null { return "null" }
        if let decimal = BSONBridge.decimal128(value) { return decimal.description }
        switch value {
        case let objectId as ObjectId: return objectId.hexString
        case let date as Date: return KalakiFormatters.iso8601.string(from: date)
        case let number as Int32: return String(number)
        case let number as Int: return String(number)
        case let number as Double: return BSONBridge.describeDouble(number, precision: nil)
        case let flag as Bool: return flag ? "true" : "false"
        default: return BSONBridge.extendedJSON(value: value, flavor: .shell, pretty: false)
        }
    }

    /// `true` when the value is editable in a one-line field. Containers open the full editor.
    static func isInlineEditable(_ value: Primitive?) -> Bool {
        guard let value else { return false }
        if value is Document { return false }
        return true
    }

    /// Parses `text` back into the type `current` already has.
    ///
    /// - Throws: ``KalakiError/parse(_:position:)`` with copy naming the expected type.
    static func parse(_ text: String, like current: Primitive?) throws -> Primitive {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)

        // A string cell takes the characters verbatim — no JSON quoting, no coercion.
        if current is String { return text }

        if BSONBridge.decimal128(current ?? Null()) != nil {
            guard let decimal = try? BSONBridge.makeDecimal128(trimmed) else {
                throw KalakiError.parse("`\(trimmed)` is not a decimal128 value.", position: nil)
            }
            return decimal
        }

        switch current {
        case is ObjectId:
            guard let objectId = ObjectId(trimmed) else {
                throw KalakiError.parse("`\(trimmed)` is not a 24-character hexadecimal ObjectId.", position: nil)
            }
            return objectId

        case is Date:
            guard let date = KalakiFormatters.parseISO8601(trimmed) else {
                throw KalakiError.parse(
                    "`\(trimmed)` is not an ISO-8601 date, for example 2024-03-01T12:00:00Z.",
                    position: nil
                )
            }
            return date

        case is Bool:
            switch trimmed.lowercased() {
            case "true": return true
            case "false": return false
            default: throw KalakiError.parse("A boolean must be `true` or `false`.", position: nil)
            }

        case is Int32:
            guard let number = Int32(trimmed) else {
                throw KalakiError.parse("`\(trimmed)` is not a 32-bit integer.", position: nil)
            }
            return number

        case is Int:
            guard let number = Int(trimmed) else {
                throw KalakiError.parse("`\(trimmed)` is not a 64-bit integer.", position: nil)
            }
            return number

        case is Double:
            guard let number = Double(trimmed) else {
                throw KalakiError.parse("`\(trimmed)` is not a floating-point number.", position: nil)
            }
            return number

        case is Null, .none:
            // A null cell has no type to preserve, so the full relaxed grammar applies and the
            // user can type `ObjectId("…")`, `ISODate("…")`, `42`, `"text"`, …
            return try BSONBridge.parseRelaxedValue(trimmed.isEmpty ? "null" : trimmed)

        default:
            return try BSONBridge.parseRelaxedValue(trimmed.isEmpty ? "null" : trimmed)
        }
    }
}
