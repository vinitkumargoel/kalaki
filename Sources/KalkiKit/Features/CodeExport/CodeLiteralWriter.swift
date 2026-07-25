import Foundation
import MongoKitten

// MARK: - Civil date

/// A BSON date broken into UTC calendar fields, computed arithmetically rather than through a
/// `Calendar`.
///
/// Generated code must read identically on every machine, and `DateFormatter`/`Calendar` answer
/// to the process locale, the current time zone and — for pre-1970 instants — a Gregorian/Julian
/// cut-over Kalki does not want. This is Howard Hinnant's `civil_from_days`, which is exact for
/// every instant BSON can hold and has no configuration at all.
struct CodeDateParts: Equatable {

    var year: Int
    var month: Int
    var day: Int
    var hour: Int
    var minute: Int
    var second: Int
    var millisecond: Int

    /// Milliseconds since the Unix epoch — the number BSON actually stores.
    let epochMilliseconds: Int64

    init(epochMilliseconds milliseconds: Int64) {
        epochMilliseconds = milliseconds

        let millisecondsPerDay: Int64 = 86_400_000
        // Floor division: −1 ms is the last millisecond of 1969-12-31, not the first of 1970.
        var days = milliseconds / millisecondsPerDay
        var remainder = milliseconds % millisecondsPerDay
        if remainder < 0 {
            remainder += millisecondsPerDay
            days -= 1
        }

        millisecond = Int(remainder % 1_000)
        let totalSeconds = remainder / 1_000
        second = Int(totalSeconds % 60)
        minute = Int((totalSeconds / 60) % 60)
        hour = Int(totalSeconds / 3_600)

        let shifted = days + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra =
            (dayOfEra - dayOfEra / 1_460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthPrime = (5 * dayOfYear + 2) / 153
        day = Int(dayOfYear - (153 * monthPrime + 2) / 5 + 1)
        let monthValue = monthPrime + (monthPrime < 10 ? 3 : -9)
        month = Int(monthValue)
        year = Int(yearOfEra + era * 400 + (monthValue <= 2 ? 1 : 0))
    }

    init(_ date: Date) {
        self.init(epochMilliseconds: Int64((date.timeIntervalSince1970 * 1_000).rounded()))
    }

    /// `2024-01-01T00:00:00.000Z`, the form every driver's date constructor accepts.
    /// Years outside 0…9999 keep their sign and extra digits, which is what ISO 8601 expects.
    var iso8601: String {
        let yearText = year < 0
            ? "-" + pad(-year, 4)
            : (year > 9_999 ? "+" + String(year) : pad(year, 4))
        return yearText
            + "-" + pad(month, 2)
            + "-" + pad(day, 2)
            + "T" + pad(hour, 2)
            + ":" + pad(minute, 2)
            + ":" + pad(second, 2)
            + "." + pad(millisecond, 3)
            + "Z"
    }

    private func pad(_ value: Int, _ width: Int) -> String {
        let text = String(value)
        return text.count >= width ? text : String(repeating: "0", count: width - text.count) + text
    }
}

// MARK: - Writer

/// Renders a BSON value as a literal in one target language.
///
/// This is where the feature is won or lost: a snippet that does not compile is worse than no
/// button, and a snippet that compiles while *changing the query* — a `Decimal128` emitted as a
/// double, an int64 emitted as an int32 — is worse still, because it looks right. Every branch
/// below therefore picks the spelling that survives a round trip through that language's driver,
/// not the one that reads most prettily.
final class CodeLiteralWriter {

    /// Driver symbols and standard-library packages the rendered literals actually reached for.
    ///
    /// Go refuses to compile with an unused import, so the import block cannot be a fixed string;
    /// it is computed from what the payload turned out to contain. Membership is the only query
    /// made of this set, never iteration, so the unordered storage costs no determinism.
    enum Usage: Hashable {
        case objectID
        case decimal128
        case binary
        case date
        case regex
        case timestamp
        case minMaxKey
        case javaScript
        case int64
        case double
        case nonFiniteDouble
    }

    let language: CodeLanguage

    private(set) var usage: Set<Usage> = []

    /// Anything the target could not express, phrased for the user. Surfaced as a warning banner.
    private(set) var notes: [String] = []

    /// Longest single-line container the writer will produce before it breaks the literal across
    /// lines. Chosen so a typical `{ status: "paid" }` stays on one line and a real filter does
    /// not run off the edge of the sheet.
    private let inlineBudget = 72

    /// Deepest indentation the writer will actually emit. The seeded `playground` database holds
    /// 40-level documents; at four spaces a level that is 160 columns of whitespace before the
    /// first character of the value. Past this depth the nesting still shows — every level keeps
    /// its own line and its own braces — it simply stops marching right.
    private let maximumIndentLevels = 12

    init(language: CodeLanguage) {
        self.language = language
    }

    // MARK: Entry points

    /// Renders a whole document at `indent` levels of leading indentation.
    func document(_ document: BSONDocument, indent: Int) -> String {
        value(document, indent: indent)
    }

    /// Renders any value at `indent` levels of leading indentation. The first line is *not*
    /// indented — the caller has already placed the cursor.
    func value(_ value: Primitive, indent: Int) -> String {
        if let document = value as? Document {
            var budget = inlineBudget
            if let inline = inlineValue(document, budget: &budget) { return inline }
            return blockContainer(document, indent: indent)
        }
        return scalar(value)
    }

    func note(_ text: String) {
        guard !notes.contains(text) else { return }
        notes.append(text)
    }

    func uses(_ value: Usage) -> Bool { usage.contains(value) }

    // MARK: Indentation

    func indentation(_ level: Int) -> String {
        String(repeating: language.indentUnit, count: max(0, min(level, maximumIndentLevels)))
    }

    // MARK: - Containers

    /// One-line form, or `nil` when it would not fit inside `budget`.
    private func inlineValue(_ value: Primitive, budget: inout Int) -> String? {
        guard budget >= 0 else { return nil }

        guard let document = value as? Document else {
            let text = scalar(value)
            budget -= text.count
            return budget >= 0 && !text.contains("\n") ? text : nil
        }

        if document.isEmpty {
            let text = emptyContainer(isArray: document.isArray)
            budget -= text.count
            return budget >= 0 ? text : nil
        }

        if document.isArray {
            var parts: [String] = []
            for element in document.values {
                budget -= 2
                guard let rendered = inlineValue(element, budget: &budget) else { return nil }
                parts.append(rendered)
            }
            return wrapInlineArray(parts)
        }

        var parts: [String] = []
        for pair in document.pairs {
            budget -= pair.key.count + 4
            guard let rendered = inlineValue(pair.value, budget: &budget) else { return nil }
            parts.append(inlineField(key: pair.key, value: rendered))
        }
        return wrapInlineDocument(parts)
    }

    private func inlineField(key: String, value: String) -> String {
        switch language {
        case .mongosh, .node, .python:
            return "\(stringLiteral(key)): \(value)"
        case .java:
            return ".append(\(stringLiteral(key)), \(value))"
        case .go:
            return "{Key: \(stringLiteral(key)), Value: \(value)}"
        case .swift:
            return "\(stringLiteral(key)): \(value)"
        }
    }

    private func wrapInlineDocument(_ parts: [String]) -> String {
        switch language {
        case .mongosh, .node:
            return "{ " + parts.joined(separator: ", ") + " }"
        case .python:
            return "{" + parts.joined(separator: ", ") + "}"
        case .java:
            // The first pair is a constructor argument; the rest are `.append` calls.
            guard let first = parts.first else { return "new Document()" }
            let head = String(first.dropFirst(".append(".count).dropLast())
            return "new Document(" + head + ")" + parts.dropFirst().joined()
        case .go:
            return "bson.D{" + parts.joined(separator: ", ") + "}"
        case .swift:
            return "[" + parts.joined(separator: ", ") + "] as Document"
        }
    }

    private func wrapInlineArray(_ parts: [String]) -> String {
        switch language {
        case .mongosh, .node:
            return "[" + parts.joined(separator: ", ") + "]"
        case .python:
            return "[" + parts.joined(separator: ", ") + "]"
        case .java:
            return "Arrays.asList(" + parts.joined(separator: ", ") + ")"
        case .go:
            return "bson.A{" + parts.joined(separator: ", ") + "}"
        case .swift:
            return "[" + parts.joined(separator: ", ") + "] as Document"
        }
    }

    private func emptyContainer(isArray: Bool) -> String {
        switch language {
        case .mongosh, .node, .python:
            return isArray ? "[]" : "{}"
        case .java:
            return isArray ? "Arrays.asList()" : "new Document()"
        case .go:
            return isArray ? "bson.A{}" : "bson.D{}"
        case .swift:
            return isArray ? "Document(isArray: true)" : "Document()"
        }
    }

    private func blockContainer(_ document: Document, indent: Int) -> String {
        if document.isEmpty { return emptyContainer(isArray: document.isArray) }
        let inner = indentation(indent + 1)
        let outer = indentation(indent)

        if document.isArray {
            let elements = document.values.map { inner + value($0, indent: indent + 1) }
            switch language {
            case .mongosh, .node, .python:
                return "[\n" + elements.joined(separator: ",\n") + ",\n" + outer + "]"
            case .swift:
                return "[\n" + elements.joined(separator: ",\n") + ",\n" + outer + "] as Document"
            case .java:
                return "Arrays.asList(\n" + elements.joined(separator: ",\n") + "\n" + outer + ")"
            case .go:
                return "bson.A{\n" + elements.joined(separator: ",\n") + ",\n" + outer + "}"
            }
        }

        switch language {
        case .java:
            // `new Document("a", 1)` then one `.append(…)` per remaining pair, each on its own
            // line so a long filter reads as a list rather than a paragraph.
            let pairs = Array(document.pairs)
            guard let first = pairs.first else { return "new Document()" }
            var text = "new Document(\(stringLiteral(first.key)), \(value(first.value, indent: indent + 1)))"
            for pair in pairs.dropFirst() {
                text += "\n" + inner
                    + ".append(\(stringLiteral(pair.key)), \(value(pair.value, indent: indent + 1)))"
            }
            return text

        case .go:
            let lines = document.pairs.map { pair in
                inner + "{Key: \(stringLiteral(pair.key)), Value: \(value(pair.value, indent: indent + 1))}"
            }
            return "bson.D{\n" + lines.joined(separator: ",\n") + ",\n" + outer + "}"

        case .mongosh, .node, .python, .swift:
            let lines = document.pairs.map { pair in
                inner + "\(stringLiteral(pair.key)): \(value(pair.value, indent: indent + 1))"
            }
            let opening = language == .swift ? "[" : "{"
            let closing = language == .swift ? "] as Document" : "}"
            return opening + "\n" + lines.joined(separator: ",\n") + ",\n" + outer + closing
        }
    }

    // MARK: - Scalars

    private func scalar(_ value: Primitive) -> String {
        // Decimal128 first: on the wire it arrives as a Kalki sentinel binary (see `RawBSON`),
        // so the ordinary `Binary` branch below would happily render the shim's bytes and turn a
        // decimal into an opaque blob.
        if let decimal = BSONBridge.decimal128(value) {
            usage.insert(.decimal128)
            return decimal128(decimal)
        }

        switch value {
        case let text as String:
            return stringLiteral(text)

        case let objectID as ObjectId:
            usage.insert(.objectID)
            return objectIDLiteral(objectID.hexString)

        case let flag as Bool:
            switch language {
            case .python: return flag ? "True" : "False"
            default: return flag ? "true" : "false"
            }

        case let number as Int32:
            return int32Literal(number)

        case let number as Int:
            return int64Literal(Int64(number))

        case let number as Double:
            return doubleLiteral(number)

        case let date as Date:
            usage.insert(.date)
            return dateLiteral(CodeDateParts(date))

        case is Null:
            switch language {
            case .python: return "None"
            case .go: return "nil"
            // BSON null is a value in Swift, not the absence of one: `nil` in a `Document`
            // literal would not type-check and would mean "no field" if it did.
            case .swift: return "Null()"
            case .mongosh, .node, .java: return "null"
            }

        case let regex as RegularExpression:
            usage.insert(.regex)
            return regexLiteral(pattern: regex.pattern, options: regex.options)

        case let binary as Binary:
            usage.insert(.binary)
            return binaryLiteral(binary)

        case let stamp as Timestamp:
            usage.insert(.timestamp)
            return timestampLiteral(seconds: stamp.timestamp, increment: stamp.increment)

        case is MinKey:
            usage.insert(.minMaxKey)
            return minMaxKeyLiteral(isMin: true)

        case is MaxKey:
            usage.insert(.minMaxKey)
            return minMaxKeyLiteral(isMin: false)

        case let code as JavaScriptCodeWithScope:
            usage.insert(.javaScript)
            return javaScriptLiteral(code.code, scope: code.scope)

        case let code as JavaScriptCode:
            usage.insert(.javaScript)
            return javaScriptLiteral(code.code, scope: nil)

        default:
            // Unreachable for anything BSON 8 can decode; reported rather than guessed at, so a
            // future wire type shows up as a banner instead of a wrong literal.
            note("Kalki does not know how to write \(type(of: value)) as \(language.title); "
                 + "it was exported as null.")
            switch language {
            case .python: return "None"
            case .go: return "nil"
            case .swift: return "Null()"
            case .mongosh, .node, .java: return "null"
            }
        }
    }

    // MARK: Numbers

    private func int32Literal(_ number: Int32) -> String {
        switch language {
        case .mongosh, .node, .python:
            // An integral JavaScript number and a Python `int` in int32 range both serialise as
            // int32, which is exactly what was read.
            return String(number)
        case .java:
            return String(number)
        case .go:
            return "int32(\(number))"
        case .swift:
            return "Int32(\(number))"
        }
    }

    /// int64 must never degrade into a double. In JavaScript every number is a double, so a plain
    /// literal would silently lose precision above 2^53 and change type below it; `Long` is the
    /// only honest spelling.
    private func int64Literal(_ number: Int64) -> String {
        usage.insert(.int64)
        switch language {
        case .mongosh:
            return "NumberLong(\"\(number)\")"
        case .node:
            return "Long.fromString(\"\(number)\")"
        case .python:
            return "Int64(\(number))"
        case .java:
            return "\(number)L"
        case .go:
            return "int64(\(number))"
        case .swift:
            // Swift's `Int` is 64-bit on every platform Kalki ships to, and BSON encodes it as
            // int64, so no wrapper is needed — or correct.
            return String(number)
        }
    }

    /// A double that happens to be integral is the trap here: JavaScript would serialise `3` as
    /// an int32 and Python would serialise `3` as an int64, quietly changing the field's type, so
    /// both get an explicit double.
    private func doubleLiteral(_ number: Double) -> String {
        usage.insert(.double)
        if number.isNaN || number.isInfinite {
            usage.insert(.nonFiniteDouble)
            switch language {
            case .mongosh:
                return number.isNaN ? "NaN" : (number < 0 ? "-Infinity" : "Infinity")
            case .node:
                return "new Double(" + (number.isNaN ? "NaN" : (number < 0 ? "-Infinity" : "Infinity")) + ")"
            case .python:
                return number.isNaN ? "float(\"nan\")" : (number < 0 ? "float(\"-inf\")" : "float(\"inf\")")
            case .java:
                return number.isNaN
                    ? "Double.NaN"
                    : (number < 0 ? "Double.NEGATIVE_INFINITY" : "Double.POSITIVE_INFINITY")
            case .go:
                return number.isNaN ? "math.NaN()" : (number < 0 ? "math.Inf(-1)" : "math.Inf(1)")
            case .swift:
                return number.isNaN
                    ? "Double.nan"
                    : (number < 0 ? "-Double.infinity" : "Double.infinity")
            }
        }

        // Swift's shortest round-tripping description: reparsing it yields the identical bits,
        // and it always carries a `.` or an exponent, which the branches below rely on.
        let text = String(number)

        switch language {
        case .mongosh:
            return text
        case .node:
            return "new Double(\(text))"
        case .python:
            return text
        case .java:
            return text + "d"
        case .go:
            return "float64(\(text))"
        case .swift:
            return "Double(\(text))"
        }
    }

    private func decimal128(_ decimal: KalkiDecimal128) -> String {
        let text = decimal.description
        switch language {
        case .mongosh:
            return "NumberDecimal(\"\(text)\")"
        case .node:
            return "Decimal128.fromString(\"\(text)\")"
        case .python:
            return "Decimal128(\"\(text)\")"
        case .java:
            return "Decimal128.parse(\"\(text)\")"
        case .go:
            return "mustDecimal128(\"\(text)\")"
        case .swift:
            // BSON 8 ships `Decimal128` as a stub with no public initialiser (see `RawBSON`), so
            // the only way to build one is to hand the decoder its own wire bytes. `decimal128`
            // in the generated preamble does exactly that; the bytes are the value's canonical
            // little-endian form, so nothing is reinterpreted on the way.
            let bytes = decimal.rawLittleEndianBytes
                .map { "0x" + String(format: "%02x", $0) }
                .joined(separator: ", ")
            return "decimal128([\(bytes)]) /* \(text) */"
        }
    }

    // MARK: Other scalars

    private func objectIDLiteral(_ hex: String) -> String {
        switch language {
        case .mongosh:
            return "ObjectId(\"\(hex)\")"
        case .node:
            return "new ObjectId(\"\(hex)\")"
        case .python:
            return "ObjectId(\"\(hex)\")"
        case .java:
            return "new ObjectId(\"\(hex)\")"
        case .go:
            return "mustObjectID(\"\(hex)\")"
        case .swift:
            return "objectID(\"\(hex)\")"
        }
    }

    private func dateLiteral(_ parts: CodeDateParts) -> String {
        switch language {
        case .mongosh:
            return "ISODate(\"\(parts.iso8601)\")"
        case .node:
            return "new Date(\"\(parts.iso8601)\")"
        case .python:
            return "datetime(\(parts.year), \(parts.month), \(parts.day), \(parts.hour), "
                + "\(parts.minute), \(parts.second), \(parts.millisecond * 1_000), tzinfo=timezone.utc)"
        case .java:
            // A block comment, not a line comment: this literal is usually an argument, and a
            // trailing `//` would swallow the closing parenthesis that follows it.
            return "new Date(\(parts.epochMilliseconds)L /* \(parts.iso8601) */)"
        case .go:
            return "time.UnixMilli(\(parts.epochMilliseconds)).UTC() /* \(parts.iso8601) */"
        case .swift:
            return "Date(timeIntervalSince1970: \(millisecondsAsSeconds(parts.epochMilliseconds)))"
                + " /* \(parts.iso8601) */"
        }
    }

    /// `1_704_067_200.000` → the exact seconds a BSON millisecond timestamp represents, written
    /// so it reparses to the same `Double`.
    private func millisecondsAsSeconds(_ milliseconds: Int64) -> String {
        let seconds = milliseconds / 1_000
        let remainder = abs(milliseconds % 1_000)
        return "\(seconds).\(String(format: "%03d", remainder))"
    }

    private func regexLiteral(pattern: String, options: String) -> String {
        switch language {
        case .mongosh:
            // `/…/` is idiomatic but illegal for an empty pattern (`//` opens a comment), for one
            // containing a newline, for a pattern whose trailing backslash has nothing left to
            // escape (no `/…/` spelling can represent that), and for an `options` string that is
            // not literally regex flags — appended after the closing `/` with no quoting at all,
            // anything else in that string would become source rather than data. All four fall
            // back to the constructor form, which routes both halves through `stringLiteral` and
            // is always safe.
            if pattern.isEmpty || pattern.contains("\n") || pattern.contains("\r")
                || hasUnterminatedTrailingEscape(pattern) || !isSafeRegexOptions(options) {
                return "RegExp(\(stringLiteral(pattern)), \(stringLiteral(options)))"
            }
            return "/" + escapedForRegexLiteral(pattern) + "/" + options
        case .node:
            return "new BSONRegExp(\(stringLiteral(pattern)), \(stringLiteral(options)))"
        case .python:
            return "Regex(\(stringLiteral(pattern)), \(stringLiteral(options)))"
        case .java:
            return "new BsonRegularExpression(\(stringLiteral(pattern)), \(stringLiteral(options)))"
        case .go:
            return "bson.Regex{Pattern: \(stringLiteral(pattern)), Options: \(stringLiteral(options))}"
        case .swift:
            return "RegularExpression(pattern: \(stringLiteral(pattern)), options: \(stringLiteral(options)))"
        }
    }

    /// `true` when `pattern` ends in a backslash that has nothing left to escape — the one shape
    /// a `/…/` JavaScript literal cannot represent no matter how carefully the interior slashes
    /// are escaped, because the trailing backslash would instead escape the literal's own closing
    /// `/`.
    private func hasUnterminatedTrailingEscape(_ pattern: String) -> Bool {
        var trailingBackslashes = 0
        for character in pattern.reversed() {
            guard character == "\\" else { break }
            trailingBackslashes += 1
        }
        return trailingBackslashes % 2 == 1
    }

    /// mongosh appends regex options straight after the closing `/` with no quoting at all, so
    /// only the alphabet real flags are drawn from (`i`, `m`, `s`, `x`, `l`, `u`, …) is trusted;
    /// anything else — including a string an attacker built to close the call and add more
    /// JavaScript — takes the constructor fallback instead, where `stringLiteral` can escape it.
    private func isSafeRegexOptions(_ options: String) -> Bool {
        options.allSatisfy { $0.isASCII && $0.isLetter }
    }

    /// Escapes a BSON regex pattern for embedding inside a `/…/` JavaScript literal.
    ///
    /// An unescaped `/` gets a backslash so it cannot close the literal early. A `/` that is
    /// already escaped in the source pattern — reached by walking over an unescaped backslash
    /// immediately ahead of it — is copied through exactly as it stands: a blind substring
    /// replace of every `/` (the previous approach) would re-escape it, turning `a\/b` into
    /// `a\\/b`, a *different* pattern the JS lexer reads differently from the one the user wrote.
    private func escapedForRegexLiteral(_ pattern: String) -> String {
        var output = ""
        var index = pattern.startIndex
        while index < pattern.endIndex {
            let character = pattern[index]
            if character == "\\" {
                output.append(character)
                let next = pattern.index(after: index)
                if next < pattern.endIndex {
                    output.append(pattern[next])
                    index = pattern.index(after: next)
                } else {
                    // Guarded against by `hasUnterminatedTrailingEscape` above; kept defensive
                    // rather than unreachable so this function alone is still correct.
                    index = next
                }
                continue
            }
            if character == "/" {
                output.append("\\/")
            } else {
                output.append(character)
            }
            index = pattern.index(after: index)
        }
        return output
    }

    private func binaryLiteral(_ binary: Binary) -> String {
        let subtype = binary.subType.identifierByte
        let base64 = binary.data.base64EncodedString()
        switch language {
        case .mongosh:
            return "BinData(\(subtype), \"\(base64)\")"
        case .node:
            return "Binary.createFromBase64(\"\(base64)\", \(subtype))"
        case .python:
            return "Binary(b64decode(\"\(base64)\"), \(subtype))"
        case .java:
            return "new Binary((byte) 0x\(String(format: "%02x", subtype)), "
                + "Base64.getDecoder().decode(\"\(base64)\"))"
        case .go:
            let bytes = Array(binary.data)
                .map { "0x" + String(format: "%02x", $0) }
                .joined(separator: ", ")
            return "bson.Binary{Subtype: 0x\(String(format: "%02x", subtype)), Data: []byte{\(bytes)}}"
        case .swift:
            // `Binary(subType:buffer:)` wants a NIO `ByteBuffer`, which would drag `NIOCore` — a
            // module MongoKitten only re-exports by accident — into the snippet's imports. The
            // generated `binary` helper builds the value from its wire bytes instead, so the
            // snippet needs nothing beyond the two products the header already names.
            let bytes = Array(binary.data)
                .map { "0x" + String(format: "%02x", $0) }
                .joined(separator: ", ")
            return "binary([\(bytes)], subType: 0x\(String(format: "%02x", subtype)))"
        }
    }

    private func timestampLiteral(seconds: Int32, increment: Int32) -> String {
        switch language {
        case .mongosh:
            return "Timestamp({ t: \(seconds), i: \(increment) })"
        case .node:
            return "new Timestamp({ t: \(seconds), i: \(increment) })"
        case .python:
            return "Timestamp(\(seconds), \(increment))"
        case .java:
            return "new BsonTimestamp(\(seconds), \(increment))"
        case .go:
            return "bson.Timestamp{T: \(seconds), I: \(increment)}"
        case .swift:
            return "Timestamp(increment: \(increment), timestamp: \(seconds))"
        }
    }

    private func minMaxKeyLiteral(isMin: Bool) -> String {
        switch language {
        case .mongosh:
            return isMin ? "MinKey()" : "MaxKey()"
        case .node:
            return isMin ? "new MinKey()" : "new MaxKey()"
        case .python:
            return isMin ? "MinKey()" : "MaxKey()"
        case .java:
            return isMin ? "new MinKey()" : "new MaxKey()"
        case .go:
            return isMin ? "bson.MinKey{}" : "bson.MaxKey{}"
        case .swift:
            return isMin ? "MinKey()" : "MaxKey()"
        }
    }

    private func javaScriptLiteral(_ code: String, scope: Document?) -> String {
        let literal = stringLiteral(code)
        guard let scope else {
            switch language {
            case .mongosh: return "Code(\(literal))"
            case .node: return "new Code(\(literal))"
            case .python: return "Code(\(literal))"
            case .java: return "new BsonJavaScript(\(literal))"
            case .go: return "bson.JavaScript(\(literal))"
            case .swift: return "JavaScriptCode(\(literal))"
            }
        }
        // A scoped function carries its own variable bindings; dropping them would change what
        // the code evaluates to, so every target gets the scope too.
        switch language {
        case .mongosh:
            return "Code(\(literal), \(value(scope, indent: 0)))"
        case .node:
            return "new Code(\(literal), \(value(scope, indent: 0)))"
        case .python:
            return "Code(\(literal), \(value(scope, indent: 0)))"
        case .java:
            // `BsonJavaScriptWithScope` wants a `BsonDocument`, which `BsonDocument.parse` builds
            // from extended JSON — shorter and more faithful than transliterating the scope.
            let json = BSONBridge.extendedJSON(scope, flavor: .canonical, pretty: false)
            return "new BsonJavaScriptWithScope(\(literal), BsonDocument.parse(\(stringLiteral(json))))"
        case .go:
            return "bson.CodeWithScope{Code: \(literal), Scope: \(value(scope, indent: 0))}"
        case .swift:
            return "JavaScriptCodeWithScope(\(literal), scope: \(value(scope, indent: 0)))"
        }
    }

    // MARK: - String escaping

    /// A double-quoted string literal in the target language.
    ///
    /// Adversarial field names and values are the point of this function: quotes, backslashes,
    /// braces, dollar signs, embedded newlines and astral-plane emoji all reach it, and every one
    /// of them has to come out the other side as source that parses *and* means the same thing.
    func stringLiteral(_ text: String) -> String {
        var output = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"":
                output += "\\\""
            case "\\":
                output += "\\\\"
            case "\n":
                output += "\\n"
            case "\r":
                output += "\\r"
            case "\t":
                output += "\\t"
            default:
                output += escapedOther(scalar)
            }
        }
        return output + "\""
    }

    private func escapedOther(_ scalar: Unicode.Scalar) -> String {
        let value = scalar.value

        // C0 controls and DEL are unprintable everywhere and illegal inside a literal in several
        // of these languages.
        if value < 0x20 || value == 0x7F {
            switch language {
            case .python:
                return String(format: "\\x%02x", value)
            case .go:
                return String(format: "\\x%02x", value)
            case .swift:
                return String(format: "\\u{%02X}", value)
            case .mongosh, .node, .java:
                return String(format: "\\u%04x", value)
            }
        }

        if value < 0x80 {
            return String(Character(scalar))
        }

        switch language {
        case .java:
            // Java source encoding is a compiler flag, not a guarantee, and `javac` has defaulted
            // to the platform charset for most of its life. `\u` escapes are the only spelling
            // that survives being pasted into an unknown build.
            return javaUnicodeEscape(value)
        case .mongosh, .node:
            // U+2028 and U+2029 terminate a line inside a JavaScript string literal.
            if value == 0x2028 || value == 0x2029 {
                return String(format: "\\u%04x", value)
            }
            return String(Character(scalar))
        case .python, .go, .swift:
            // All three mandate UTF-8 source, so the character can stay as itself and the
            // generated code keeps reading like the data it came from.
            return String(Character(scalar))
        }
    }

    private func javaUnicodeEscape(_ value: UInt32) -> String {
        if value <= 0xFFFF { return String(format: "\\u%04x", value) }
        let adjusted = value - 0x1_0000
        let high = 0xD800 + (adjusted >> 10)
        let low = 0xDC00 + (adjusted & 0x3FF)
        return String(format: "\\u%04x\\u%04x", high, low)
    }
}
