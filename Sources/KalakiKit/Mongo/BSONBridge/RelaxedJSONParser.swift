import Foundation
import MongoKitten

/// The one parser behind every editable BSON surface in Kalaki: the filter bar, the sort /
/// projection / collation fields, the document editor, the validation editor and every
/// aggregation stage (QRY-3).
///
/// Grammar, beyond strict JSON:
/// * unquoted keys — `{ status: "paid" }`
/// * single-quoted strings — `{ status: 'paid' }`
/// * trailing commas — `{ a: 1, }`
/// * `//` and `/* */` comments
/// * constructors — `ObjectId("…")`, `ISODate("…")`, `Date(…)`, `NumberDecimal("…")`,
///   `NumberLong(…)`, `NumberInt(…)`, `NumberDouble(…)`, `UUID("…")`, `BinData(n, "…")`,
///   `Timestamp(t, i)`, `Code("…"[, {scope}])`, `RegExp("…", "flags")`, `MinKey`, `MaxKey`
/// * regular-expression literals — `/^ab/i`
/// * extended-JSON wrappers — `{"$oid": "…"}`, `{"$date": …}`, `{"$numberDecimal": "…"}` …
///
/// Every failure is a ``KalakiError/parse(_:position:)`` carrying a 0-based character offset, so
/// the query bar can put a caret exactly where the problem is.
struct RelaxedJSONParser {

    private let source: [Character]
    private var index: Int = 0

    init(_ text: String) {
        source = Array(text)
    }

    // MARK: - Entry points

    /// Parses a complete document. Trailing content is an error.
    static func parseDocument(_ text: String) throws -> Document {
        var parser = RelaxedJSONParser(text)
        parser.skipTrivia()
        guard !parser.isAtEnd else {
            throw KalakiError.parse("Expected a document, for example { }", position: 0)
        }
        let value = try parser.parseValue()
        try parser.expectEndOfInput()
        guard let document = value as? Document, !document.isArray else {
            throw KalakiError.parse("Expected a document { … }, found \(BSONBridge.typeName(value))", position: 0)
        }
        return document
    }

    /// Parses a complete array, used for whole-pipeline editing (AGG-3).
    static func parseArray(_ text: String) throws -> [Document] {
        var parser = RelaxedJSONParser(text)
        parser.skipTrivia()
        guard !parser.isAtEnd else {
            throw KalakiError.parse("Expected an array, for example [ ]", position: 0)
        }
        let value = try parser.parseValue()
        try parser.expectEndOfInput()
        guard let document = value as? Document, document.isArray else {
            throw KalakiError.parse("Expected an array [ … ], found \(BSONBridge.typeName(value))", position: 0)
        }
        var stages: [Document] = []
        for element in document.values {
            guard let stage = element as? Document, !stage.isArray else {
                throw KalakiError.parse("Every pipeline stage must be a document { … }", position: nil)
            }
            stages.append(stage)
        }
        return stages
    }

    /// Parses any single value — used by the inline cell editor (CRUD-3).
    static func parseValue(_ text: String) throws -> Primitive {
        var parser = RelaxedJSONParser(text)
        parser.skipTrivia()
        guard !parser.isAtEnd else {
            throw KalakiError.parse("Expected a value", position: 0)
        }
        let value = try parser.parseValue()
        try parser.expectEndOfInput()
        return value
    }

    // MARK: - Cursor

    private var isAtEnd: Bool { index >= source.count }

    private var current: Character? { isAtEnd ? nil : source[index] }

    private func peek(_ offset: Int) -> Character? {
        let target = index + offset
        return target < source.count ? source[target] : nil
    }

    private mutating func advance() -> Character? {
        guard !isAtEnd else { return nil }
        defer { index += 1 }
        return source[index]
    }

    private mutating func expectEndOfInput() throws {
        skipTrivia()
        if !isAtEnd {
            throw KalakiError.parse("Unexpected text after the value", position: index)
        }
    }

    private mutating func skipTrivia() {
        while !isAtEnd {
            let character = source[index]
            if character.isWhitespace {
                index += 1
            } else if character == "/" && peek(1) == "/" {
                while !isAtEnd && source[index] != "\n" { index += 1 }
            } else if character == "/" && peek(1) == "*" {
                index += 2
                while !isAtEnd && !(source[index] == "*" && peek(1) == "/") { index += 1 }
                if !isAtEnd { index += 2 }
            } else {
                return
            }
        }
    }

    private mutating func expect(_ character: Character, _ what: String) throws {
        skipTrivia()
        guard current == character else {
            throw KalakiError.parse(
                "Expected \(what) '\(character)'\(describeFound())",
                position: min(index, max(0, source.count - 1))
            )
        }
        index += 1
    }

    private func describeFound() -> String {
        guard let current else { return ", but the text ended" }
        return ", found '\(current)'"
    }

    // MARK: - Values

    private mutating func parseValue() throws -> Primitive {
        skipTrivia()
        guard let character = current else {
            throw KalakiError.parse("Expected a value, but the text ended", position: index)
        }

        switch character {
        case "{": return try parseObject()
        case "[": return try parseArrayValue()
        case "\"", "'": return try parseString()
        case "/": return try parseRegexLiteral()
        default: break
        }

        if character == "-" || character == "+" || character.isNumber {
            return try parseNumber()
        }
        if character.isLetter || character == "_" || character == "$" {
            return try parseIdentifierValue()
        }
        throw KalakiError.parse("Unexpected character '\(character)'", position: index)
    }

    private mutating func parseObject() throws -> Primitive {
        let start = index
        try expect("{", "the start of a document")
        var document = Document()
        skipTrivia()
        if current == "}" { index += 1; return document }

        while true {
            skipTrivia()
            if current == "}" { index += 1; break }  // trailing comma
            if isAtEnd {
                throw KalakiError.parse("Document opened here was never closed with '}'", position: start)
            }
            let key = try parseKey()
            try expect(":", "a colon after key '\(key)'")
            let value = try parseValue()
            document[key] = value
            skipTrivia()
            if current == "," {
                index += 1
                continue
            }
            if current == "}" { index += 1; break }
            if isAtEnd {
                throw KalakiError.parse("Document opened here was never closed with '}'", position: start)
            }
            throw KalakiError.parse("Expected ',' or '}'\(describeFound())", position: index)
        }
        return try expandExtendedJSON(document, at: start)
    }

    private mutating func parseArrayValue() throws -> Document {
        let start = index
        try expect("[", "the start of an array")
        var values: [Primitive] = []
        skipTrivia()
        if current == "]" { index += 1; return Self.makeArray(values) }

        while true {
            skipTrivia()
            if current == "]" { index += 1; break }  // trailing comma
            if isAtEnd {
                throw KalakiError.parse("Array opened here was never closed with ']'", position: start)
            }
            values.append(try parseValue())
            skipTrivia()
            if current == "," {
                index += 1
                continue
            }
            if current == "]" { index += 1; break }
            if isAtEnd {
                throw KalakiError.parse("Array opened here was never closed with ']'", position: start)
            }
            throw KalakiError.parse("Expected ',' or ']'\(describeFound())", position: index)
        }
        return Self.makeArray(values)
    }

    /// Builds a BSON array document (`isArray`, integer string keys).
    static func makeArray(_ values: [Primitive]) -> Document {
        Document.array(values)
    }

    private mutating func parseKey() throws -> String {
        skipTrivia()
        guard let character = current else {
            throw KalakiError.parse("Expected a field name, but the text ended", position: index)
        }
        if character == "\"" || character == "'" {
            guard let text = try parseString() as? String else {
                throw KalakiError.parse("Field names must be strings", position: index)
            }
            return text
        }
        guard character.isLetter || character == "_" || character == "$" else {
            throw KalakiError.parse("Field names start with a letter, '_' or '$', found '\(character)'", position: index)
        }
        var name = ""
        while let character = current,
              character.isLetter || character.isNumber || character == "_" || character == "$"
                || character == "." || character == "-" {
            name.append(character)
            index += 1
        }
        return name
    }

    private mutating func parseString() throws -> Primitive {
        let quote = source[index]
        let start = index
        index += 1
        var text = ""
        while true {
            guard let character = advance() else {
                throw KalakiError.parse("String opened here was never closed", position: start)
            }
            if character == quote { return text }
            if character != "\\" { text.append(character); continue }
            guard let escape = advance() else {
                throw KalakiError.parse("String ended in the middle of an escape sequence", position: index - 1)
            }
            switch escape {
            case "n": text.append("\n")
            case "t": text.append("\t")
            case "r": text.append("\r")
            case "b": text.append("\u{08}")
            case "f": text.append("\u{0C}")
            case "0": text.append("\u{00}")
            case "/", "\\", "\"", "'": text.append(escape)
            case "u":
                var hex = ""
                for _ in 0 ..< 4 {
                    guard let digit = advance() else {
                        throw KalakiError.parse("\\u escape needs four hexadecimal digits", position: index - 1)
                    }
                    hex.append(digit)
                }
                guard let scalarValue = UInt32(hex, radix: 16), let scalar = UnicodeScalar(scalarValue) else {
                    throw KalakiError.parse("'\\u\(hex)' is not a valid Unicode escape", position: index - 4)
                }
                text.append(Character(scalar))
            default:
                throw KalakiError.parse("Unknown escape '\\\(escape)'", position: index - 1)
            }
        }
    }

    private mutating func parseNumber() throws -> Primitive {
        let start = index
        var text = ""
        if current == "-" || current == "+" { text.append(source[index]); index += 1 }
        var isFloatingPoint = false
        while let character = current {
            if character.isNumber {
                text.append(character); index += 1
            } else if character == "." || character == "e" || character == "E" {
                isFloatingPoint = true
                text.append(character); index += 1
            } else if (character == "-" || character == "+"),
                      let previous = peek(-1), previous == "e" || previous == "E" {
                text.append(character); index += 1
            } else {
                break
            }
        }
        if !isFloatingPoint {
            if let small = Int32(text) { return small }
            if let large = Int(text) { return large }
        }
        guard let double = Double(text) else {
            throw KalakiError.parse("'\(text)' is not a number", position: start)
        }
        return double
    }

    private mutating func parseRegexLiteral() throws -> Primitive {
        let start = index
        index += 1  // opening slash
        var pattern = ""
        while true {
            guard let character = advance() else {
                throw KalakiError.parse("Regular expression opened here was never closed with '/'", position: start)
            }
            if character == "\\" {
                pattern.append(character)
                if let escaped = advance() { pattern.append(escaped) }
                continue
            }
            if character == "/" { break }
            pattern.append(character)
        }
        var options = ""
        while let character = current, character.isLetter {
            options.append(character)
            index += 1
        }
        let allowed = Set("imxlsu")
        for flag in options where !allowed.contains(flag) {
            throw KalakiError.parse("'\(flag)' is not a valid regular-expression flag", position: index - 1)
        }
        return RegularExpression(pattern: pattern, options: String(options.sorted()))
    }

    private mutating func parseIdentifierValue() throws -> Primitive {
        let start = index
        var name = ""
        while let character = current, character.isLetter || character.isNumber || character == "_" || character == "$" {
            name.append(character)
            index += 1
        }
        skipTrivia()

        if current != "(" {
            switch name {
            case "true": return true
            case "false": return false
            case "null", "undefined": return Null()
            case "NaN": return Double.nan
            case "Infinity": return Double.infinity
            case "MinKey": return MinKey()
            case "MaxKey": return MaxKey()
            default:
                throw KalakiError.parse(
                    "'\(name)' is not a value. Quote it to use it as a string.",
                    position: start
                )
            }
        }

        let arguments = try parseCallArguments(functionName: name, at: start)
        return try makeConstructedValue(name: name, arguments: arguments, at: start)
    }

    private mutating func parseCallArguments(functionName: String, at start: Int) throws -> [Primitive] {
        try expect("(", "the argument list of \(functionName)")
        var arguments: [Primitive] = []
        skipTrivia()
        if current == ")" { index += 1; return arguments }
        while true {
            skipTrivia()
            if current == ")" { index += 1; break }
            arguments.append(try parseValue())
            skipTrivia()
            if current == "," { index += 1; continue }
            if current == ")" { index += 1; break }
            if isAtEnd {
                throw KalakiError.parse("\(functionName)( opened here was never closed", position: start)
            }
            throw KalakiError.parse("Expected ',' or ')' in \(functionName)(…)\(describeFound())", position: index)
        }
        return arguments
    }

    private func makeConstructedValue(name: String, arguments: [Primitive], at start: Int) throws -> Primitive {
        func stringArgument(_ position: Int = 0) throws -> String {
            guard arguments.count > position, let text = arguments[position] as? String else {
                throw KalakiError.parse("\(name)(…) expects a quoted string", position: start)
            }
            return text
        }
        func integerArgument(_ position: Int) throws -> Int {
            guard arguments.count > position else {
                throw KalakiError.parse("\(name)(…) is missing argument \(position + 1)", position: start)
            }
            switch arguments[position] {
            case let value as Int: return value
            case let value as Int32: return Int(value)
            case let value as Double: return Int(value)
            case let value as String:
                guard let parsed = Int(value) else {
                    throw KalakiError.parse("'\(value)' is not a whole number", position: start)
                }
                return parsed
            default:
                throw KalakiError.parse("\(name)(…) expects a whole number", position: start)
            }
        }

        switch name {
        case "ObjectId", "objectId":
            if arguments.isEmpty { return ObjectId() }
            let hex = try stringArgument()
            guard let objectId = ObjectId(hex) else {
                throw KalakiError.parse("'\(hex)' is not a 24-character hexadecimal ObjectId", position: start)
            }
            return objectId

        case "ISODate", "Date", "NewDate", "new Date":
            if arguments.isEmpty { return Date() }
            if let milliseconds = arguments[0] as? Int {
                return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
            }
            if let milliseconds = arguments[0] as? Int32 {
                return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
            }
            let text = try stringArgument()
            guard let date = KalakiFormatters.parseISO8601(text) else {
                throw KalakiError.parse("'\(text)' is not an ISO 8601 date", position: start)
            }
            return date

        case "NumberDecimal", "Decimal128":
            let text: String
            switch arguments.first {
            case let value as String: text = value
            case let value as Int: text = String(value)
            case let value as Int32: text = String(value)
            case let value as Double: text = String(value)
            case .none:
                throw KalakiError.parse("NumberDecimal(…) needs a value", position: start)
            default:
                throw KalakiError.parse("NumberDecimal(…) expects a quoted decimal", position: start)
            }
            do {
                return RawBSON.sentinelBinary(from: try KalakiDecimal128.parse(text).rawLittleEndianBytes)
            } catch let error as KalakiError {
                if case .parse(let message, _) = error {
                    throw KalakiError.parse(message, position: start)
                }
                throw error
            }

        case "NumberLong":
            switch arguments.first {
            case let value as String:
                guard let parsed = Int(value) else {
                    throw KalakiError.parse("'\(value)' is not a 64-bit integer", position: start)
                }
                return parsed
            default:
                return try integerArgument(0)
            }

        case "NumberInt":
            let value = try integerArgument(0)
            guard let small = Int32(exactly: value) else {
                throw KalakiError.parse("\(value) does not fit in a 32-bit integer", position: start)
            }
            return small

        case "NumberDouble", "Double":
            switch arguments.first {
            case let value as Double: return value
            case let value as Int: return Double(value)
            case let value as Int32: return Double(value)
            case let value as String:
                guard let parsed = Double(value) else {
                    throw KalakiError.parse("'\(value)' is not a number", position: start)
                }
                return parsed
            default:
                throw KalakiError.parse("NumberDouble(…) expects a number", position: start)
            }

        case "UUID":
            let text = try stringArgument()
            guard let uuid = UUID(uuidString: text) else {
                throw KalakiError.parse("'\(text)' is not a UUID", position: start)
            }
            var bytes: [UInt8] = []
            withUnsafeBytes(of: uuid.uuid) { bytes.append(contentsOf: $0) }
            var buffer = ByteBufferAllocator().buffer(capacity: 16)
            buffer.writeBytes(bytes)
            return Binary(subType: .uuid, buffer: buffer)

        case "BinData":
            let subtype = try integerArgument(0)
            let base64 = try stringArgument(1)
            guard let data = Data(base64Encoded: base64) else {
                throw KalakiError.parse("BinData payload is not valid base64", position: start)
            }
            var buffer = ByteBufferAllocator().buffer(capacity: data.count)
            buffer.writeBytes(data)
            return Binary(subType: Binary.SubType(fromIdentifier: UInt8(truncatingIfNeeded: subtype)), buffer: buffer)

        case "Timestamp":
            let seconds = try integerArgument(0)
            let increment = arguments.count > 1 ? try integerArgument(1) : 0
            return Timestamp(
                increment: Int32(truncatingIfNeeded: increment),
                timestamp: Int32(truncatingIfNeeded: seconds)
            )

        case "MinKey": return MinKey()
        case "MaxKey": return MaxKey()

        case "Code", "Function":
            let code = try stringArgument()
            if arguments.count > 1, let scope = arguments[1] as? Document, !scope.isArray {
                return JavaScriptCodeWithScope(code, scope: scope)
            }
            return JavaScriptCode(code)

        case "RegExp":
            let pattern = try stringArgument()
            let options = arguments.count > 1 ? ((arguments[1] as? String) ?? "") : ""
            return RegularExpression(pattern: pattern, options: String(options.sorted()))

        default:
            throw KalakiError.parse("'\(name)(…)' is not a supported BSON constructor", position: start)
        }
    }

    // MARK: - Extended JSON

    /// Collapses `{"$oid": "…"}`-style wrappers into real BSON values, so pasted extended JSON
    /// works in every editor without a second parser.
    private func expandExtendedJSON(_ document: Document, at position: Int) throws -> Primitive {
        let keys = document.keys
        // `{"$code": …, "$scope": …}` is the only two-key wrapper in extended JSON v2.
        if keys.count == 2, keys[0] == "$code", keys[1] == "$scope",
           let code = document["$code"] as? String, let scope = document["$scope"] as? Document {
            return JavaScriptCodeWithScope(code, scope: scope)
        }
        guard document.count == 1 else { return document }

        func fail(_ message: String) -> KalakiError { KalakiError.parse(message, position: position) }

        switch keys[0] {
        case "$oid":
            guard let hex = document["$oid"] as? String else { return document }
            guard let objectId = ObjectId(hex) else { throw fail("'\(hex)' is not an ObjectId") }
            return objectId

        case "$numberDecimal":
            guard let text = document["$numberDecimal"] as? String else { return document }
            return RawBSON.sentinelBinary(from: try KalakiDecimal128.parse(text).rawLittleEndianBytes)

        case "$numberLong":
            guard let text = document["$numberLong"] as? String else { return document }
            guard let value = Int(text) else { throw fail("'\(text)' is not a 64-bit integer") }
            return value

        case "$numberInt":
            guard let text = document["$numberInt"] as? String else { return document }
            guard let value = Int32(text) else { throw fail("'\(text)' is not a 32-bit integer") }
            return value

        case "$numberDouble":
            guard let text = document["$numberDouble"] as? String else { return document }
            guard let value = Double(text) else { throw fail("'\(text)' is not a number") }
            return value

        case "$date":
            if let text = document["$date"] as? String {
                guard let date = KalakiFormatters.parseISO8601(text) else {
                    throw fail("'\(text)' is not an ISO 8601 date")
                }
                return date
            }
            if let nested = document["$date"] as? Document,
               let text = nested["$numberLong"] as? String,
               let milliseconds = Int(text) {
                return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
            }
            if let milliseconds = document["$date"] as? Int {
                return Date(timeIntervalSince1970: Double(milliseconds) / 1000)
            }
            return document

        case "$minKey": return MinKey()
        case "$maxKey": return MaxKey()
        case "$undefined": return Null()

        case "$timestamp":
            guard let nested = document["$timestamp"] as? Document else { return document }
            let seconds = (nested["t"] as? Int) ?? Int((nested["t"] as? Int32) ?? 0)
            let increment = (nested["i"] as? Int) ?? Int((nested["i"] as? Int32) ?? 0)
            return Timestamp(
                increment: Int32(truncatingIfNeeded: increment),
                timestamp: Int32(truncatingIfNeeded: seconds)
            )

        case "$binary":
            guard let nested = document["$binary"] as? Document,
                  let base64 = nested["base64"] as? String else { return document }
            guard let data = Data(base64Encoded: base64) else { throw fail("$binary payload is not valid base64") }
            let subtypeText = (nested["subType"] as? String) ?? "00"
            var buffer = ByteBufferAllocator().buffer(capacity: data.count)
            buffer.writeBytes(data)
            let identifier = UInt8(subtypeText, radix: 16) ?? 0
            return Binary(subType: Binary.SubType(fromIdentifier: identifier), buffer: buffer)

        case "$regularExpression":
            guard let nested = document["$regularExpression"] as? Document,
                  let pattern = nested["pattern"] as? String else { return document }
            let options = (nested["options"] as? String) ?? ""
            return RegularExpression(pattern: pattern, options: options)

        case "$code":
            guard let code = document["$code"] as? String else { return document }
            return JavaScriptCode(code)

        default:
            return document
        }
    }
}

extension Binary.SubType {
    /// Public mirror of the package-internal `init(_ byte:)`.
    init(fromIdentifier byte: UInt8) {
        switch byte {
        case 0x00: self = .generic
        case 0x01: self = .function
        case 0x04: self = .uuid
        case 0x05: self = .md5
        default: self = .userDefined(byte)
        }
    }

    /// Public mirror of the package-internal `identifier`.
    var identifierByte: UInt8 {
        switch self {
        case .generic: return 0x00
        case .function: return 0x01
        case .uuid: return 0x04
        case .md5: return 0x05
        case .userDefined(let byte): return byte
        }
    }
}
