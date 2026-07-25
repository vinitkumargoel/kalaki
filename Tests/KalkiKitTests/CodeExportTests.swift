import Foundation
import MongoKitten
import XCTest

@testable import KalkiKit

// MARK: - Helpers

/// Renders one value in every language and checks all six against `expected`.
///
/// A dictionary rather than six separate assertions on purpose: a language missing from the table
/// compares against `nil` and fails, so adding a seventh target cannot slip past the tests.
private func assertLiterals(
    _ value: Primitive,
    _ expected: [CodeLanguage: String],
    file: StaticString = #filePath,
    line: UInt = #line
) {
    for language in CodeLanguage.allCases {
        let writer = CodeLiteralWriter(language: language)
        XCTAssertEqual(
            writer.value(value, indent: 0),
            expected[language],
            "\(language.rawValue)",
            file: file,
            line: line
        )
    }
}

private func literal(_ value: Primitive, _ language: CodeLanguage) -> String {
    CodeLiteralWriter(language: language).value(value, indent: 0)
}

/// Every place a target language's generated preamble joins a `Set`-derived list of import
/// symbols into source, parsed straight out of the generated text rather than by calling the
/// (private) generator helpers directly, so the check exercises exactly what a real export
/// produces.
///
/// mongosh has no import statement; Go's import block is built from a plain `Array` in a fixed
/// append order (not a `Set`), so — unlike node/python/java — it carries no hash-seed risk to
/// guard here; Swift's preamble names two fixed products, never a computed set.
private func importedSymbolLists(in code: String, language: CodeLanguage) -> [[String]] {
    let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
    switch language {
    case .node:
        guard let line = lines.first(where: { $0.hasPrefix("import { ") }),
              let inner = line.split(separator: "{").last?.split(separator: "}").first
        else { return [] }
        return [inner.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }]
    case .python:
        guard let line = lines.first(where: { $0.hasPrefix("from bson import ") }) else { return [] }
        let names = line.replacingOccurrences(of: "from bson import ", with: "")
        return [names.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }]
    case .java:
        let names = lines
            .filter { $0.hasPrefix("import ") }
            .map {
                $0.replacingOccurrences(of: "import ", with: "")
                    .replacingOccurrences(of: ";", with: "")
            }
        return names.isEmpty ? [] : [names]
    case .mongosh, .go, .swift:
        return []
    }
}

private let sampleURI = "mongodb://127.0.0.1:27017"

private func request(
    _ source: CodeExportSource,
    _ language: CodeLanguage,
    boilerplate: Bool = true,
    uri: String = sampleURI
) -> CodeExportRequest {
    CodeExportRequest(
        source: source,
        language: language,
        includeBoilerplate: boilerplate,
        connectionURI: uri
    )
}

// MARK: - Scalars

/// Every BSON type, in every one of the six targets.
///
/// This is the table the whole feature rests on. A snippet that does not parse is worse than no
/// button, and a snippet that parses while changing the query — a `Decimal128` written as a
/// double, an int64 written as an int32 — is worse still, because it looks right.
final class CodeExportLiteralTests: XCTestCase {

    func testObjectID() throws {
        let identifier = try XCTUnwrap(ObjectId("507f1f77bcf86cd799439011"))
        assertLiterals(identifier, [
            .mongosh: "ObjectId(\"507f1f77bcf86cd799439011\")",
            .node: "new ObjectId(\"507f1f77bcf86cd799439011\")",
            .python: "ObjectId(\"507f1f77bcf86cd799439011\")",
            .java: "new ObjectId(\"507f1f77bcf86cd799439011\")",
            .go: "mustObjectID(\"507f1f77bcf86cd799439011\")",
            .swift: "objectID(\"507f1f77bcf86cd799439011\")",
        ])
    }

    func testString() {
        assertLiterals("paid", [
            .mongosh: "\"paid\"",
            .node: "\"paid\"",
            .python: "\"paid\"",
            .java: "\"paid\"",
            .go: "\"paid\"",
            .swift: "\"paid\"",
        ])
    }

    func testInt32() {
        assertLiterals(Int32(-42), [
            .mongosh: "-42",
            .node: "-42",
            .python: "-42",
            .java: "-42",
            .go: "int32(-42)",
            .swift: "Int32(-42)",
        ])
    }

    /// The one that silently corrupts a query if it goes wrong: every JavaScript number is a
    /// double, so a bare literal above 2^53 loses precision.
    func testInt64KeepsItsWidth() {
        assertLiterals(9_007_199_254_740_993 as Int, [
            .mongosh: "NumberLong(\"9007199254740993\")",
            .node: "Long.fromString(\"9007199254740993\")",
            .python: "Int64(9007199254740993)",
            .java: "9007199254740993L",
            .go: "int64(9007199254740993)",
            .swift: "9007199254740993",
        ])

        for language in CodeLanguage.allCases {
            let text = literal(9_007_199_254_740_993 as Int, language)
            XCTAssertTrue(
                text.contains("9007199254740993"),
                "\(language.rawValue) lost int64 precision: \(text)"
            )
        }
    }

    func testDouble() {
        assertLiterals(Double(1.5), [
            .mongosh: "1.5",
            .node: "new Double(1.5)",
            .python: "1.5",
            .java: "1.5d",
            .go: "float64(1.5)",
            .swift: "Double(1.5)",
        ])
    }

    /// An integral double must not come back as an integer, or the field changes type.
    func testIntegralDoubleStaysADouble() {
        for language in CodeLanguage.allCases {
            let text = literal(Double(3), language)
            XCTAssertTrue(text.contains("3.0"), "\(language.rawValue) flattened 3.0 to \(text)")
        }
    }

    func testNonFiniteDoubles() {
        assertLiterals(Double.nan, [
            .mongosh: "NaN",
            .node: "new Double(NaN)",
            .python: "float(\"nan\")",
            .java: "Double.NaN",
            .go: "math.NaN()",
            .swift: "Double.nan",
        ])
        assertLiterals(Double.infinity, [
            .mongosh: "Infinity",
            .node: "new Double(Infinity)",
            .python: "float(\"inf\")",
            .java: "Double.POSITIVE_INFINITY",
            .go: "math.Inf(1)",
            .swift: "Double.infinity",
        ])
        assertLiterals(-Double.infinity, [
            .mongosh: "-Infinity",
            .node: "new Double(-Infinity)",
            .python: "float(\"-inf\")",
            .java: "Double.NEGATIVE_INFINITY",
            .go: "math.Inf(-1)",
            .swift: "-Double.infinity",
        ])
    }

    func testBool() {
        assertLiterals(true, [
            .mongosh: "true",
            .node: "true",
            .python: "True",
            .java: "true",
            .go: "true",
            .swift: "true",
        ])
        XCTAssertEqual(literal(false, .python), "False")
    }

    /// BSON null is a value, not the absence of one — `nil` in a Swift `Document` literal would
    /// mean "remove this field".
    func testNull() {
        assertLiterals(Null(), [
            .mongosh: "null",
            .node: "null",
            .python: "None",
            .java: "null",
            .go: "nil",
            .swift: "Null()",
        ])
    }

    func testDate() {
        assertLiterals(Date(timeIntervalSince1970: 1_704_067_200.123), [
            .mongosh: "ISODate(\"2024-01-01T00:00:00.123Z\")",
            .node: "new Date(\"2024-01-01T00:00:00.123Z\")",
            .python: "datetime(2024, 1, 1, 0, 0, 0, 123000, tzinfo=timezone.utc)",
            .java: "new Date(1704067200123L /* 2024-01-01T00:00:00.123Z */)",
            .go: "time.UnixMilli(1704067200123).UTC() /* 2024-01-01T00:00:00.123Z */",
            .swift: "Date(timeIntervalSince1970: 1704067200.123) /* 2024-01-01T00:00:00.123Z */",
        ])
    }

    /// A trailing `//` comment inside a call argument swallows the closing parenthesis, which is
    /// why the dated targets use block comments.
    func testDateCommentsDoNotSwallowTheirCall() {
        var document = Document()
        document["when"] = Date(timeIntervalSince1970: 1_704_067_200)
        document["after"] = "sentinel"
        for language in CodeLanguage.allCases {
            let text = literal(document, language)
            XCTAssertNil(
                CodeSyntaxCheck.imbalance(in: text, language: language),
                "\(language.rawValue): \(text)"
            )
            XCTAssertTrue(text.contains("sentinel"), "\(language.rawValue) lost the field after a date")
        }
    }

    func testRegex() {
        assertLiterals(RegularExpression(pattern: "^a", options: "im"), [
            .mongosh: "/^a/im",
            .node: "new BSONRegExp(\"^a\", \"im\")",
            .python: "Regex(\"^a\", \"im\")",
            .java: "new BsonRegularExpression(\"^a\", \"im\")",
            .go: "bson.Regex{Pattern: \"^a\", Options: \"im\"}",
            .swift: "RegularExpression(pattern: \"^a\", options: \"im\")",
        ])
    }

    /// `//` opens a comment and a newline cannot live inside `/…/`, so those two patterns take
    /// the constructor form instead.
    func testMongoshRegexFallsBackWhenTheLiteralFormIsIllegal() {
        XCTAssertEqual(
            literal(RegularExpression(pattern: "", options: "i"), .mongosh),
            "RegExp(\"\", \"i\")"
        )
        XCTAssertEqual(
            literal(RegularExpression(pattern: "a\nb", options: ""), .mongosh),
            "RegExp(\"a\\nb\", \"\")"
        )
        XCTAssertEqual(
            literal(RegularExpression(pattern: "a/b", options: ""), .mongosh),
            "/a\\/b/"
        )
    }

    /// The regression this whole method exists for: a pattern that already escapes a slash (the
    /// ordinary way to write "match a literal /" in a regex) must not be re-escaped. A blind
    /// substring replace turns `a\/b` into `a\\/b`, which JavaScript reads as the regex `a\\`
    /// (an escaped backslash) followed by garbage, because the second `/` now closes the literal.
    func testMongoshRegexPreservesAnAlreadyEscapedSlash() {
        let pattern = "a\\/b" // four characters: a, \, /, b
        let rendered = literal(RegularExpression(pattern: pattern, options: ""), .mongosh)
        XCTAssertEqual(rendered, "/a\\/b/")
        XCTAssertNil(CodeSyntaxCheck.imbalance(in: "const r = \(rendered);", language: .mongosh), rendered)
    }

    /// A pattern ending in a lone, unescaped backslash (a dangling escape — already invalid PCRE,
    /// but BSON puts no constraint on what a regex pattern string contains) has no legal `/…/`
    /// spelling: appending the closing slash after it would itself be escaped, leaving the
    /// literal unterminated. This must fall back to the constructor form instead of emitting
    /// broken source.
    func testMongoshRegexFallsBackWhenThePatternEndsInADanglingBackslash() {
        XCTAssertEqual(
            literal(RegularExpression(pattern: "a\\", options: ""), .mongosh),
            "RegExp(\"a\\\\\", \"\")"
        )
        // Two trailing backslashes is a complete escaped-backslash pair — perfectly representable.
        XCTAssertEqual(
            literal(RegularExpression(pattern: "a\\\\", options: ""), .mongosh),
            "/a\\\\/"
        )
    }

    /// `options` is appended straight after the closing `/` with no quoting, so it must be
    /// restricted to actual flag letters. A regex whose `options` string was built to break out of
    /// the literal (as an adversarial document from `$regularExpression` extended JSON could) must
    /// take the safely-escaped constructor form instead of being spliced into generated source.
    func testMongoshRegexOptionsInjectionFallsBackToTheConstructor() {
        let malicious = "i); dropDatabase(\""
        let rendered = literal(RegularExpression(pattern: "a", options: malicious), .mongosh)
        XCTAssertEqual(rendered, "RegExp(\"a\", \"i); dropDatabase(\\\"\")")
        XCTAssertFalse(rendered.contains("dropDatabase(\""), rendered)
        XCTAssertNil(CodeSyntaxCheck.imbalance(in: "const r = \(rendered);", language: .mongosh), rendered)
    }

    func testBinaryKeepsItsSubtype() {
        let binary = Binary(subType: .uuid, buffer: ByteBuffer(bytes: [0x01, 0x02, 0xFF]))
        assertLiterals(binary, [
            .mongosh: "BinData(4, \"AQL/\")",
            .node: "Binary.createFromBase64(\"AQL/\", 4)",
            .python: "Binary(b64decode(\"AQL/\"), 4)",
            .java: "new Binary((byte) 0x04, Base64.getDecoder().decode(\"AQL/\"))",
            .go: "bson.Binary{Subtype: 0x04, Data: []byte{0x01, 0x02, 0xff}}",
            .swift: "binary([0x01, 0x02, 0xff], subType: 0x04)",
        ])
    }

    func testUserDefinedBinarySubtype() {
        let binary = Binary(subType: .userDefined(0x81), buffer: ByteBuffer(bytes: [0x00]))
        XCTAssertEqual(literal(binary, .mongosh), "BinData(129, \"AA==\")")
        XCTAssertEqual(literal(binary, .swift), "binary([0x00], subType: 0x81)")
        XCTAssertEqual(
            literal(binary, .go),
            "bson.Binary{Subtype: 0x81, Data: []byte{0x00}}"
        )
    }

    func testTimestamp() {
        assertLiterals(Timestamp(increment: 7, timestamp: 1_700_000_000), [
            .mongosh: "Timestamp({ t: 1700000000, i: 7 })",
            .node: "new Timestamp({ t: 1700000000, i: 7 })",
            .python: "Timestamp(1700000000, 7)",
            .java: "new BsonTimestamp(1700000000, 7)",
            .go: "bson.Timestamp{T: 1700000000, I: 7}",
            .swift: "Timestamp(increment: 7, timestamp: 1700000000)",
        ])
    }

    func testMinAndMaxKey() {
        assertLiterals(MinKey(), [
            .mongosh: "MinKey()",
            .node: "new MinKey()",
            .python: "MinKey()",
            .java: "new MinKey()",
            .go: "bson.MinKey{}",
            .swift: "MinKey()",
        ])
        assertLiterals(MaxKey(), [
            .mongosh: "MaxKey()",
            .node: "new MaxKey()",
            .python: "MaxKey()",
            .java: "new MaxKey()",
            .go: "bson.MaxKey{}",
            .swift: "MaxKey()",
        ])
    }

    func testJavaScript() {
        assertLiterals(JavaScriptCode("return 1"), [
            .mongosh: "Code(\"return 1\")",
            .node: "new Code(\"return 1\")",
            .python: "Code(\"return 1\")",
            .java: "new BsonJavaScript(\"return 1\")",
            .go: "bson.JavaScript(\"return 1\")",
            .swift: "JavaScriptCode(\"return 1\")",
        ])
    }

    /// A scoped function carries its own bindings; dropping them changes what it evaluates to.
    func testJavaScriptWithScopeKeepsItsScope() {
        let code = JavaScriptCodeWithScope("return x", scope: ["x": Int32(1)])
        for language in CodeLanguage.allCases {
            XCTAssertTrue(
                literal(code, language).contains("x"),
                "\(language.rawValue) dropped the code scope"
            )
        }
        XCTAssertEqual(literal(code, .mongosh), "Code(\"return x\", { \"x\": 1 })")
        XCTAssertEqual(
            literal(code, .go),
            "bson.CodeWithScope{Code: \"return x\", Scope: bson.D{{Key: \"x\", Value: int32(1)}}}"
        )
    }

    func testEmptyContainers() {
        assertLiterals(Document(), [
            .mongosh: "{}",
            .node: "{}",
            .python: "{}",
            .java: "new Document()",
            .go: "bson.D{}",
            .swift: "Document()",
        ])
        assertLiterals(Document(isArray: true), [
            .mongosh: "[]",
            .node: "[]",
            .python: "[]",
            .java: "Arrays.asList()",
            .go: "bson.A{}",
            .swift: "Document(isArray: true)",
        ])
    }

    func testArrays() {
        let array = Document.array([Int32(1), "two", true])
        assertLiterals(array, [
            .mongosh: "[1, \"two\", true]",
            .node: "[1, \"two\", true]",
            .python: "[1, \"two\", True]",
            .java: "Arrays.asList(1, \"two\", true)",
            .go: "bson.A{int32(1), \"two\", true}",
            .swift: "[Int32(1), \"two\", true] as Document",
        ])
    }
}

// MARK: - Decimal128

/// Decimal128 gets its own suite because it is the type most likely to be quietly wrong: it
/// arrives through Kalki's sentinel-binary shim rather than as a driver `Decimal128`, and writing
/// it as a `Double` would change what the query matches while still compiling.
final class CodeExportDecimal128Tests: XCTestCase {

    private func decimal(_ text: String) throws -> Primitive {
        try BSONBridge.makeDecimal128(text)
    }

    func testDecimalSpellingPerLanguage() throws {
        let value = try decimal("1234.5678")
        XCTAssertEqual(literal(value, .mongosh), "NumberDecimal(\"1234.5678\")")
        XCTAssertEqual(literal(value, .node), "Decimal128.fromString(\"1234.5678\")")
        XCTAssertEqual(literal(value, .python), "Decimal128(\"1234.5678\")")
        XCTAssertEqual(literal(value, .java), "Decimal128.parse(\"1234.5678\")")
        XCTAssertEqual(literal(value, .go), "mustDecimal128(\"1234.5678\")")
    }

    /// The sentinel binary must never surface as a `BinData` blob: that is what the ordinary
    /// `Binary` branch would do if the decimal check did not run first.
    func testDecimalIsNeverWrittenAsBinaryOrDouble() throws {
        let value = try decimal("0.1")
        for language in CodeLanguage.allCases {
            let text = literal(value, language)
            XCTAssertFalse(text.contains("BinData"), "\(language.rawValue): \(text)")
            XCTAssertFalse(text.contains("MDEC"), "\(language.rawValue): \(text)")
            XCTAssertFalse(text.contains("b64decode"), "\(language.rawValue): \(text)")
            XCTAssertFalse(text.contains("float64("), "\(language.rawValue): \(text)")
            XCTAssertFalse(text.contains("new Double("), "\(language.rawValue): \(text)")
        }
    }

    /// The Swift target cannot call a `Decimal128` initialiser — the BSON package keeps it
    /// internal — so it emits the canonical wire bytes. Those bytes have to be the value's.
    func testSwiftEmitsTheCanonicalBytes() throws {
        let text = literal(try decimal("1234.5678"), .swift)
        XCTAssertTrue(text.hasPrefix("decimal128(["), text)
        XCTAssertTrue(text.hasSuffix("/* 1234.5678 */"), text)

        let inside = try XCTUnwrap(text.range(of: "[").map { open in
            String(text[text.index(after: open.lowerBound) ..< XCTUnwrapRange(text, "]")])
        })
        let bytes = inside
            .split(separator: ",")
            .compactMap { UInt8($0.trimmingCharacters(in: .whitespaces).dropFirst(2), radix: 16) }
        XCTAssertEqual(bytes.count, 16, "expected 16 canonical bytes, got \(bytes.count)")

        let rebuilt = try XCTUnwrap(KalkiDecimal128(rawLittleEndian: bytes))
        XCTAssertEqual(rebuilt.description, "1234.5678")
    }

    private func XCTUnwrapRange(_ text: String, _ needle: String) -> String.Index {
        text.range(of: needle)?.lowerBound ?? text.endIndex
    }

    /// Kalki's shim rewrites the server's `0x13` element into a sentinel binary before the driver
    /// decodes it; this is the regression that guards the bytes the Swift snippet emits.
    func testDecimal128RoundTripsThroughDocumentBytes() throws {
        let raw = try KalkiDecimal128.parse("1234.5678").rawLittleEndianBytes

        var bytes: [UInt8] = [0, 0, 0, 0]
        bytes.append(0x13)
        bytes.append(contentsOf: Array("d".utf8))
        bytes.append(0x00)
        bytes.append(contentsOf: raw)
        bytes.append(0x00)
        let length = Int32(bytes.count)
        for index in 0 ..< 4 { bytes[index] = UInt8(truncatingIfNeeded: length >> (8 * index)) }

        let document = Document(bytes: bytes)
        let value = try XCTUnwrap(document["d"])

        var rebuilt = Document()
        rebuilt["d"] = value
        let out = Array(rebuilt.makeData())
        XCTAssertEqual(Array(out.suffix(17).prefix(16)), raw)
    }
}

// MARK: - Escaping

/// Adversarial names and values. A generated snippet that does not parse is worse than no
/// feature, and field names are user data: quotes, braces, dollar signs, newlines and astral
/// emoji all reach the writer.
final class CodeExportEscapingTests: XCTestCase {

    private let hostile = "a\"b\\c\nd\te{$x}"

    func testQuotesBackslashesAndControls() {
        for language in CodeLanguage.allCases {
            let text = CodeLiteralWriter(language: language).stringLiteral(hostile)
            XCTAssertTrue(text.hasPrefix("\""), "\(language.rawValue): \(text)")
            XCTAssertTrue(text.hasSuffix("\""), "\(language.rawValue): \(text)")
            XCTAssertTrue(text.contains("\\\""), "\(language.rawValue) did not escape the quote")
            XCTAssertTrue(text.contains("\\\\"), "\(language.rawValue) did not escape the backslash")
            XCTAssertTrue(text.contains("\\n"), "\(language.rawValue) did not escape the newline")
            XCTAssertTrue(text.contains("\\t"), "\(language.rawValue) did not escape the tab")
            XCTAssertFalse(
                text.dropFirst().dropLast().contains("\n"),
                "\(language.rawValue) left a raw newline inside a literal"
            )
        }
    }

    func testControlCharactersUseEachLanguagesSpelling() {
        let text = "\u{01}"
        XCTAssertEqual(CodeLiteralWriter(language: .mongosh).stringLiteral(text), "\"\\u0001\"")
        XCTAssertEqual(CodeLiteralWriter(language: .node).stringLiteral(text), "\"\\u0001\"")
        XCTAssertEqual(CodeLiteralWriter(language: .java).stringLiteral(text), "\"\\u0001\"")
        XCTAssertEqual(CodeLiteralWriter(language: .python).stringLiteral(text), "\"\\x01\"")
        XCTAssertEqual(CodeLiteralWriter(language: .go).stringLiteral(text), "\"\\x01\"")
        XCTAssertEqual(CodeLiteralWriter(language: .swift).stringLiteral(text), "\"\\u{01}\"")
    }

    /// `javac`'s source encoding is a build flag, not a guarantee, so Java gets escapes where the
    /// UTF-8-mandating languages keep the character.
    func testNonASCII() {
        let text = "值😀"
        XCTAssertEqual(CodeLiteralWriter(language: .python).stringLiteral(text), "\"值😀\"")
        XCTAssertEqual(CodeLiteralWriter(language: .go).stringLiteral(text), "\"值😀\"")
        XCTAssertEqual(CodeLiteralWriter(language: .swift).stringLiteral(text), "\"值😀\"")
        XCTAssertEqual(CodeLiteralWriter(language: .mongosh).stringLiteral(text), "\"值😀\"")
        XCTAssertEqual(
            CodeLiteralWriter(language: .java).stringLiteral(text),
            "\"\\u503c\\ud83d\\ude00\"",
            "Java needs a surrogate pair for an astral-plane scalar"
        )
    }

    /// U+2028 and U+2029 terminate a line inside a JavaScript string literal.
    func testJavaScriptLineSeparators() {
        for language in [CodeLanguage.mongosh, .node] {
            let text = CodeLiteralWriter(language: language).stringLiteral("a\u{2028}b\u{2029}c")
            XCTAssertEqual(text, "\"a\\u2028b\\u2029c\"", language.rawValue)
        }
        XCTAssertEqual(
            CodeLiteralWriter(language: .python).stringLiteral("a\u{2028}b"),
            "\"a\u{2028}b\""
        )
    }

    /// A field name that is not an identifier still has to produce valid source in every target.
    func testHostileFieldNamesStillBalance() {
        var document = Document()
        document[hostile] = "value"
        document["$where"] = Int32(1)
        document["dotted.path"] = "x"
        document["😀"] = Document.array([Int32(1), Int32(2)])
        document[""] = Null()

        for language in CodeLanguage.allCases {
            let text = literal(document, language)
            XCTAssertNil(
                CodeSyntaxCheck.imbalance(in: text, language: language),
                "\(language.rawValue):\n\(text)"
            )
        }
    }

    /// The same hostile payload run through the full export, boilerplate and all.
    func testHostilePayloadBalancesEndToEnd() {
        var filter = Document()
        filter[hostile] = "value"
        filter["nested"] = ["a\"b": ["c\\d": Document.array(["e\nf"])] as Document] as Document

        let spec = QuerySpec(db: "d\"b", coll: "co\\ll", filter: filter, limit: 10)
        for language in CodeLanguage.allCases {
            for boilerplate in [true, false] {
                let code = CodeExporter.code(request(.find(spec), language, boilerplate: boilerplate))
                XCTAssertNil(
                    CodeSyntaxCheck.imbalance(in: code, language: language),
                    "\(language.rawValue) boilerplate=\(boilerplate):\n\(code)"
                )
            }
        }
    }
}

// MARK: - Structure

final class CodeExportStructureTests: XCTestCase {

    /// `Document` preserves insertion order and so must the output: sorting keys would also be
    /// semantically wrong, because `$and`/`$or` operands are positional.
    func testKeyOrderIsPreserved() {
        var document = Document()
        document["zebra"] = Int32(1)
        document["alpha"] = Int32(2)
        document["mike"] = Int32(3)

        for language in CodeLanguage.allCases {
            let text = literal(document, language)
            let zebra = text.range(of: "zebra")?.lowerBound
            let alpha = text.range(of: "alpha")?.lowerBound
            let mike = text.range(of: "mike")?.lowerBound
            XCTAssertNotNil(zebra)
            XCTAssertNotNil(alpha)
            XCTAssertNotNil(mike)
            if let zebra, let alpha, let mike {
                XCTAssertTrue(zebra < alpha && alpha < mike, "\(language.rawValue) reordered keys")
            }
        }
    }

    /// Byte-identical output for identical input is what makes the snapshots meaningful and what
    /// stops a re-export from producing a spurious diff in a ticket — but calling the pure
    /// `render` twice in the same process and comparing, as this test used to, can never actually
    /// fail: Swift's hash seed is fixed for the lifetime of a process, so two `Set`s built from
    /// the same elements in the same insertion order iterate identically *within that run*
    /// whether or not the generator bothers to sort them before joining them into source. What
    /// really buys the cross-launch guarantee is the `.sorted()` call every Set-derived import
    /// list is routed through (`nodeSymbols`, `pythonImports`, `javaImports` — see
    /// `CodeExporter.swift` / `CodeExporterCompiled.swift`), so this asserts the property that
    /// call is responsible for: every emitted import list is in strict alphabetical order. Delete
    /// any of those `.sorted()` calls and a hash-seeded `Set` is not going to happen to iterate
    /// alphabetically (odds on the order of 1-in-n! for n symbols) — this fails in the very run
    /// that broke it, rather than staying green forever.
    func testRenderIsByteIdenticalAcrossRuns() throws {
        var filter = Document()
        filter["_id"] = try XCTUnwrap(ObjectId("507f1f77bcf86cd799439011"))
        filter["amount"] = try BSONBridge.makeDecimal128("9.99")
        filter["when"] = Date(timeIntervalSince1970: 1_704_067_200)
        filter["tags"] = Document.array(["a", "b"])
        // Every symbol-bearing BSON type the node/python/java import lists draw from, added in
        // reverse-alphabetical field-name order on purpose: an unsorted `Set` that merely fell
        // back to insertion order would not pass the sortedness check below by accident either.
        filter["zzBinary"] = Binary(subType: .generic, buffer: ByteBuffer(bytes: [0x01]))
        filter["zzCode"] = JavaScriptCode("true")
        filter["zzInt64"] = Int(Int64(Int32.max) + 1)
        filter["zzMaxKey"] = MaxKey()
        filter["zzMinKey"] = MinKey()
        filter["zzRegex"] = RegularExpression(pattern: "probe", options: "i")
        filter["zzTimestamp"] = Timestamp(increment: 1, timestamp: 1)

        let spec = QuerySpec(db: "shop", coll: "orders", filter: filter, limit: 5)
        for language in CodeLanguage.allCases {
            let first = CodeExporter.render(request(.find(spec), language))
            let second = CodeExporter.render(request(.find(spec), language))
            XCTAssertEqual(first.code, second.code, language.rawValue)
            XCTAssertEqual(first.notes, second.notes, language.rawValue)

            for symbols in importedSymbolLists(in: first.code, language: language) {
                XCTAssertEqual(
                    symbols,
                    symbols.sorted(),
                    "\(language.rawValue): generated import list \(symbols) is not alphabetically "
                        + "sorted — sorting is the only thing that keeps this order the same "
                        + "across separate app launches, which use different hash seeds"
                )
            }
        }
    }

    /// The seeded `playground` database holds forty-level documents. Indentation has to stop
    /// marching right long before the text runs off the sheet, while every level keeps its own
    /// line and its own braces.
    func testDeepNestingStaysReadable() {
        var innermost: Document = ["leaf": "value"]
        for index in 0 ..< 40 {
            innermost = ["level\(index)": innermost]
        }

        for language in CodeLanguage.allCases {
            let text = literal(innermost, language)
            XCTAssertNil(CodeSyntaxCheck.imbalance(in: text, language: language), language.rawValue)
            XCTAssertTrue(text.contains("leaf"), "\(language.rawValue) lost the innermost field")

            let rows: [Substring] = text.split(whereSeparator: { $0 == "\n" })
            let widest = rows
                .map { row in row.prefix { $0 == " " || $0 == "\t" }.count }
                .max() ?? 0
            XCTAssertLessThanOrEqual(
                widest,
                48,
                "\(language.rawValue) indented \(widest) columns deep"
            )
        }
    }

    func testEmptyPipelineIsRefusedRatherThanExportedAsAFullScan() {
        for language in CodeLanguage.allCases {
            let result = CodeExporter.render(
                request(.aggregate(db: "shop", coll: "orders", pipeline: []), language)
            )
            XCTAssertFalse(result.notes.isEmpty, "\(language.rawValue) said nothing about an empty pipeline")
            XCTAssertFalse(
                result.code.contains("aggregate("),
                "\(language.rawValue) generated an aggregate call for an empty pipeline"
            )
        }
    }

    /// An empty filter is a real query — "everything" — and must still export.
    func testEmptyFilterStillExports() {
        let spec = QuerySpec(db: "shop", coll: "orders", limit: 20)
        for language in CodeLanguage.allCases {
            let code = CodeExporter.code(request(.find(spec), language))
            XCTAssertNil(CodeSyntaxCheck.imbalance(in: code, language: language), language.rawValue)
            XCTAssertTrue(code.contains("orders"), language.rawValue)
        }
    }

    /// Unset modifiers must not appear as `.sort({})`, which is noise the user has to delete.
    func testUnsetModifiersAreOmitted() {
        var spec = QuerySpec(db: "shop", coll: "orders", limit: 0)
        spec.projection = Document()
        spec.sort = Document()
        spec.collation = Document()
        spec.maxTimeMS = 0

        let code = CodeExporter.code(request(.find(spec), .mongosh))
        XCTAssertFalse(code.contains(".sort("), code)
        XCTAssertFalse(code.contains(".limit("), code)
        XCTAssertFalse(code.contains(".collation("), code)
        XCTAssertFalse(code.contains(".maxTimeMS("), code)
    }

    func testModifiersReachEveryTarget() {
        let spec = QuerySpec(
            db: "shop",
            coll: "orders",
            filter: ["status": "paid"],
            projection: ["_id": Int32(1)],
            sort: ["placedAt": Int32(-1)],
            skip: 40,
            limit: 20
        )
        for language in CodeLanguage.allCases {
            let code = CodeExporter.code(request(.find(spec), language))
            XCTAssertTrue(code.contains("40"), "\(language.rawValue) dropped skip")
            XCTAssertTrue(code.contains("20"), "\(language.rawValue) dropped limit")
            XCTAssertTrue(code.contains("placedAt"), "\(language.rawValue) dropped sort")
            XCTAssertTrue(code.contains("_id"), "\(language.rawValue) dropped projection")
        }
    }

    /// A pipeline's stages have to come out in the order they went in.
    func testPipelineStageOrder() {
        let pipeline: [BSONDocument] = [
            ["$match": ["a": Int32(1)] as BSONDocument],
            ["$sort": ["b": Int32(-1)] as BSONDocument],
            ["$limit": Int32(5)],
        ]
        for language in CodeLanguage.allCases {
            let code = CodeExporter.code(
                request(.aggregate(db: "shop", coll: "orders", pipeline: pipeline), language)
            )
            var cursor = code.startIndex
            for stage in ["$match", "$sort", "$limit"] {
                guard let range = code.range(of: stage, range: cursor ..< code.endIndex) else {
                    return XCTFail("\(language.rawValue) lost or reordered \(stage)")
                }
                cursor = range.upperBound
            }
            XCTAssertNil(CodeSyntaxCheck.imbalance(in: code, language: language), language.rawValue)
        }
    }

    /// Boilerplate on means paste-and-run: imports and a connection. Off means an expression.
    func testBoilerplateToggle() {
        let spec = QuerySpec(db: "shop", coll: "orders", filter: ["status": "paid"], limit: 5)

        let expectedImport: [CodeLanguage: String] = [
            .mongosh: "use(\"shop\")",
            .node: "import { ",
            .python: "from pymongo import MongoClient",
            .java: "import com.mongodb.ConnectionString;",
            .go: "package main",
            .swift: "import MongoKitten",
        ]
        for language in CodeLanguage.allCases {
            let full = CodeExporter.code(request(.find(spec), language))
            let fragment = CodeExporter.code(request(.find(spec), language, boilerplate: false))
            let needle = expectedImport[language] ?? ""
            XCTAssertTrue(full.contains(needle), "\(language.rawValue) has no boilerplate")
            XCTAssertFalse(fragment.contains(needle), "\(language.rawValue) kept boilerplate when off")
            XCTAssertTrue(fragment.contains("paid"), "\(language.rawValue) dropped the filter")
        }
    }

    /// Go refuses to compile with an unused import, so its preamble is computed rather than fixed.
    func testGoImportsOnlyWhatItUses() throws {
        let plain = CodeExporter.code(
            request(.find(QuerySpec(db: "shop", coll: "orders", filter: ["a": "b"], limit: 1)), .go)
        )
        XCTAssertFalse(plain.contains("\"time\""), plain)
        XCTAssertFalse(plain.contains("\"math\""), plain)
        XCTAssertFalse(plain.contains("mustObjectID"), plain)

        var filter = Document()
        filter["when"] = Date(timeIntervalSince1970: 0)
        filter["id"] = try XCTUnwrap(ObjectId("507f1f77bcf86cd799439011"))
        filter["ratio"] = Double.nan
        let rich = CodeExporter.code(
            request(.find(QuerySpec(db: "shop", coll: "orders", filter: filter, limit: 1)), .go)
        )
        XCTAssertTrue(rich.contains("\"time\""), rich)
        XCTAssertTrue(rich.contains("\"math\""), rich)
        XCTAssertTrue(rich.contains("func mustObjectID("), rich)
    }

    func testSwiftPreambleAppearsOnlyWhenNeeded() throws {
        let plain = CodeExporter.code(
            request(.find(QuerySpec(db: "shop", coll: "orders", filter: ["a": "b"], limit: 1)), .swift)
        )
        XCTAssertFalse(plain.contains("func decimal128("), plain)
        XCTAssertFalse(plain.contains("func objectID("), plain)
        XCTAssertFalse(plain.contains("struct RawStage"), plain)

        var filter = Document()
        filter["id"] = try XCTUnwrap(ObjectId("507f1f77bcf86cd799439011"))
        filter["amount"] = try BSONBridge.makeDecimal128("1.25")
        let rich = CodeExporter.code(
            request(.find(QuerySpec(db: "shop", coll: "orders", filter: filter, limit: 1)), .swift)
        )
        XCTAssertTrue(rich.contains("private func objectID("), rich)
        XCTAssertTrue(rich.contains("private func decimal128("), rich)
        XCTAssertTrue(rich.contains("private func bsonValue("), rich)

        let aggregate = CodeExporter.code(
            request(.aggregate(db: "shop", coll: "orders", pipeline: [["$limit": Int32(1)]]), .swift)
        )
        XCTAssertTrue(aggregate.contains("struct RawStage: AggregateBuilderStage"), aggregate)
        XCTAssertTrue(aggregate.contains("buildAggregate"), aggregate)
    }

    /// MongoKitten takes the database from the URI's path, so the Swift snippet has to rewrite it.
    func testSwiftURICarriesTheDatabase() {
        let code = CodeExporter.code(
            request(
                .find(QuerySpec(db: "shop", coll: "orders", limit: 1)),
                .swift,
                uri: "mongodb://127.0.0.1:27017/?replicaSet=rs0"
            )
        )
        XCTAssertTrue(code.contains("mongodb://127.0.0.1:27017/shop?replicaSet=rs0"), code)
    }
}

// MARK: - Driver gaps

final class CodeExportNoteTests: XCTestCase {

    /// A time budget MongoKitten cannot express must be reported, not silently dropped.
    func testSwiftReportsTheMissingTimeBudget() {
        var spec = QuerySpec(db: "shop", coll: "orders", limit: 5)
        spec.maxTimeMS = 3_000
        let result = CodeExporter.render(request(.find(spec), .swift))
        XCTAssertTrue(
            result.notes.contains { $0.contains("maxTimeMS") },
            "notes: \(result.notes)"
        )
    }

    /// The Go driver v2 dropped `SetMaxTime`; the deadline moves to the context, and the user is
    /// told so.
    func testGoExplainsTheContextDeadline() {
        var spec = QuerySpec(db: "shop", coll: "orders", limit: 5)
        spec.maxTimeMS = 3_000
        let result = CodeExporter.render(request(.find(spec), .go))
        XCTAssertTrue(result.code.contains("context.WithTimeout"), result.code)
        XCTAssertTrue(result.notes.contains { $0.contains("SetMaxTime") }, "notes: \(result.notes)")
    }

    /// mongosh and the Node driver take a collation document verbatim; the three typed drivers map
    /// it field by field and report anything they cannot place.
    func testUnknownCollationOptionsAreReported() {
        var spec = QuerySpec(db: "shop", coll: "orders", limit: 5)
        spec.collation = ["locale": "en", "strength": Int32(2), "unicornMode": true]

        for language in [CodeLanguage.java, .go, .swift] {
            let result = CodeExporter.render(request(.find(spec), language))
            XCTAssertTrue(
                result.notes.contains { $0.contains("unicornMode") },
                "\(language.rawValue) notes: \(result.notes)"
            )
            XCTAssertFalse(result.code.contains("unicornMode"), result.code)
            XCTAssertTrue(result.code.contains("en"), result.code)
        }

        for language in [CodeLanguage.mongosh, .node, .python] {
            let result = CodeExporter.render(request(.find(spec), language))
            XCTAssertTrue(result.code.contains("unicornMode"), result.code)
        }
    }

    func testKnownCollationOptionsSurviveEveryTarget() {
        var spec = QuerySpec(db: "shop", coll: "orders", limit: 5)
        spec.collation = [
            "locale": "en_US",
            "caseLevel": true,
            "caseFirst": "upper",
            "strength": Int32(3),
            "numericOrdering": true,
            "alternate": "shifted",
            "maxVariable": "punct",
            "normalization": true,
            "backwards": false,
        ]
        for language in CodeLanguage.allCases {
            let result = CodeExporter.render(request(.find(spec), language))
            XCTAssertTrue(result.notes.isEmpty, "\(language.rawValue) notes: \(result.notes)")
            XCTAssertTrue(result.code.contains("en_US"), "\(language.rawValue): \(result.code)")
            XCTAssertNil(
                CodeSyntaxCheck.imbalance(in: result.code, language: language),
                language.rawValue
            )
        }
    }

    /// `CaseFirstOptions` is a closed enum in MongoKitten, so a spelling it does not have has to
    /// be reported rather than guessed at.
    func testSwiftReportsAnUnknownCaseFirst() {
        var spec = QuerySpec(db: "shop", coll: "orders", limit: 5)
        spec.collation = ["locale": "en", "caseFirst": "sideways"]
        let result = CodeExporter.render(request(.find(spec), .swift))
        XCTAssertTrue(result.notes.contains { $0.contains("caseFirst") }, "notes: \(result.notes)")
        XCTAssertFalse(result.code.contains("sideways"), result.code)
    }
}

// MARK: - Password redaction (NFR-4)

/// The security requirement. Generated code is pasted into tickets and chats — that is the point
/// of the feature — so a real secret must never reach the output, no matter what the caller hands
/// over.
final class CodeExportRedactionTests: XCTestCase {

    func testPasswordIsReplaced() {
        XCTAssertEqual(
            CodeExporter.redactedURI("mongodb://user:hunter2@host:27017/admin"),
            "mongodb://user:<password>@host:27017/admin"
        )
        XCTAssertEqual(
            CodeExporter.redactedURI("mongodb+srv://u:p@cluster0.abc.mongodb.net/?retryWrites=true"),
            "mongodb+srv://u:<password>@cluster0.abc.mongodb.net/?retryWrites=true"
        )
    }

    /// A password may legally contain `@` and `:`; a host may not, so the last `@` wins.
    func testAwkwardPasswords() {
        XCTAssertEqual(
            CodeExporter.redactedURI("mongodb://user:p@ss:word@host/db"),
            "mongodb://user:<password>@host/db"
        )
        XCTAssertEqual(
            CodeExporter.redactedURI("mongodb://user:%40%3A%2F@host/db"),
            "mongodb://user:<password>@host/db"
        )
    }

    /// A stored profile has its secret stripped, which leaves a username and no password. Adding
    /// the placeholder turns that into a fill-in template rather than a URI that authenticates as
    /// nobody.
    func testUsernameWithoutAPasswordGetsAPlaceholder() {
        XCTAssertEqual(
            CodeExporter.redactedURI("mongodb://user@host:27017/?authSource=admin"),
            "mongodb://user:<password>@host:27017/?authSource=admin"
        )
    }

    func testURIsWithoutCredentialsAreUntouched() {
        XCTAssertEqual(
            CodeExporter.redactedURI("mongodb://127.0.0.1:27017"),
            "mongodb://127.0.0.1:27017"
        )
        XCTAssertEqual(
            CodeExporter.redactedURI("mongodb://a.example:27018,b.example:27019/?replicaSet=rs0"),
            "mongodb://a.example:27018,b.example:27019/?replicaSet=rs0"
        )
    }

    func testEmptyURIBecomesAnObviousPlaceholder() {
        XCTAssertEqual(CodeExporter.redactedURI("   "), "mongodb://localhost:27017")
    }

    /// The guarantee cannot depend on the call site: even a live password handed straight to the
    /// exporter must not reach the snippet.
    func testNoLanguageEmitsALivePassword() {
        let secret = "sup3r-s3cret"
        let uri = "mongodb://kalki:\(secret)@127.0.0.1:27021/?authSource=admin"
        let spec = QuerySpec(db: "shop", coll: "orders", filter: ["a": "b"], limit: 5)

        for language in CodeLanguage.allCases {
            for boilerplate in [true, false] {
                let code = CodeExporter.code(
                    request(.find(spec), language, boilerplate: boilerplate, uri: uri)
                )
                XCTAssertFalse(
                    code.contains(secret),
                    "\(language.rawValue) boilerplate=\(boilerplate) leaked the password"
                )
            }
            let code = CodeExporter.code(request(.find(spec), language, uri: uri))
            XCTAssertTrue(code.contains("<password>"), "\(language.rawValue) dropped the placeholder")
        }
    }

    /// The Swift target rewrites the URI's path to name the database — after redaction, so the
    /// placeholder never gets percent-encoded into `%3Cpassword%3E`.
    func testDatabaseRewriteKeepsThePlaceholderReadable() {
        let code = CodeExporter.code(
            request(
                .find(QuerySpec(db: "shop", coll: "orders", limit: 1)),
                .swift,
                uri: "mongodb://kalki:kalki-pw@127.0.0.1:27021/admin?authSource=admin"
            )
        )
        XCTAssertTrue(code.contains("kalki:<password>@127.0.0.1:27021/shop?authSource=admin"), code)
        XCTAssertFalse(code.contains("%3Cpassword%3E"), code)
        XCTAssertFalse(code.contains("kalki-pw"), code)
    }

    func testURINamingHandlesEveryShape() {
        XCTAssertEqual(
            CodeExporter.uriNaming("mongodb://host:27017", database: "shop"),
            "mongodb://host:27017/shop"
        )
        XCTAssertEqual(
            CodeExporter.uriNaming("mongodb://host:27017/", database: "shop"),
            "mongodb://host:27017/shop"
        )
        XCTAssertEqual(
            CodeExporter.uriNaming("mongodb://host:27017/old", database: "shop"),
            "mongodb://host:27017/shop"
        )
        XCTAssertEqual(
            CodeExporter.uriNaming("mongodb://host:27017?tls=true", database: "shop"),
            "mongodb://host:27017/shop?tls=true"
        )
        XCTAssertEqual(
            CodeExporter.uriNaming("mongodb://host:27017/old?tls=true", database: "shop"),
            "mongodb://host:27017/shop?tls=true"
        )
        XCTAssertEqual(
            CodeExporter.uriNaming("mongodb://host/db", database: "a b/c"),
            "mongodb://host/a%20b%2Fc"
        )
    }
}

// MARK: - Syntax check

/// The balance checker is load-bearing for the tests above, so it gets its own coverage: a
/// checker that did not understand escapes would agree with a generator that did not either.
final class CodeSyntaxCheckTests: XCTestCase {

    func testBalancedInputPasses() {
        XCTAssertNil(CodeSyntaxCheck.imbalance(in: "f({ a: [1, 2] })", language: .node))
        XCTAssertNil(CodeSyntaxCheck.imbalance(in: "f({\"a\": \")\" })", language: .node))
        XCTAssertNil(CodeSyntaxCheck.imbalance(in: "f(\"\\\"}\")", language: .node))
        XCTAssertNil(CodeSyntaxCheck.imbalance(in: "d = {\"a\": 1}  # )", language: .python))
        XCTAssertNil(CodeSyntaxCheck.imbalance(in: "f(1 /* ) */)", language: .java))
        XCTAssertNil(CodeSyntaxCheck.imbalance(in: "x = /a\\/b)/i;", language: .mongosh))
    }

    func testImbalanceIsCaught() {
        XCTAssertNotNil(CodeSyntaxCheck.imbalance(in: "f({ a: 1 )", language: .node))
        XCTAssertNotNil(CodeSyntaxCheck.imbalance(in: "f(}", language: .node))
        XCTAssertNotNil(CodeSyntaxCheck.imbalance(in: "f({ a: 1 }", language: .node))
        XCTAssertNotNil(CodeSyntaxCheck.imbalance(in: "f(\"unterminated)", language: .node))
        XCTAssertNotNil(CodeSyntaxCheck.imbalance(in: "f(\"a\nb\")", language: .node))
    }

    /// The `//` comment that ate a closing parenthesis is the exact bug this catches.
    func testLineCommentSwallowingACloserIsCaught() {
        XCTAssertNotNil(
            CodeSyntaxCheck.imbalance(in: "f(1  // note\n", language: .java)
        )
    }
}

// MARK: - Model

@MainActor
final class CodeExportModelTests: XCTestCase {

    private func makeModel(
        language: CodeLanguage = .mongosh,
        uri: String = "mongodb://kalki:kalki-pw@127.0.0.1:27021/?authSource=admin"
    ) -> CodeExportModel {
        CodeExportModel(
            source: .find(QuerySpec(db: "shop", coll: "orders", filter: ["status": "paid"], limit: 20)),
            connectionURI: uri,
            language: language,
            toasts: ToastCenter()
        )
    }

    func testChangingLanguageRerenders() {
        let model = makeModel()
        XCTAssertTrue(model.code.contains("db.getCollection"))
        model.language = .python
        XCTAssertTrue(model.code.contains("from pymongo import MongoClient"), model.code)
        XCTAssertFalse(model.code.contains("db.getCollection"), model.code)
    }

    func testTogglingBoilerplateRerenders() {
        let model = makeModel(language: .go)
        XCTAssertTrue(model.code.contains("package main"))
        model.includeBoilerplate = false
        XCTAssertFalse(model.code.contains("package main"), model.code)
        XCTAssertTrue(model.code.contains("paid"), model.code)
    }

    func testModelNeverShowsAPassword() {
        for language in CodeLanguage.allCases {
            let model = makeModel(language: language)
            XCTAssertFalse(model.code.contains("kalki-pw"), language.rawValue)
        }
    }

    func testSuggestedFileNames() {
        let model = makeModel()
        XCTAssertEqual(model.suggestedFileName, "orders-find.js")
        model.language = .java
        XCTAssertEqual(model.suggestedFileName, "KalkiQuery.java")
        model.language = .swift
        XCTAssertEqual(model.suggestedFileName, "KalkiQuery.swift")
        model.language = .go
        XCTAssertEqual(model.suggestedFileName, "main.go")
        model.language = .python
        XCTAssertEqual(model.suggestedFileName, "orders-find.py")
    }

    /// A collection name is user data and can be anything the server accepted.
    func testSuggestedFileNameSurvivesAHostileCollectionName() {
        let model = CodeExportModel(
            source: .find(QuerySpec(db: "d/b", coll: "or/ders 😀", limit: 1)),
            connectionURI: sampleURI,
            language: .node,
            toasts: ToastCenter()
        )
        XCTAssertEqual(model.suggestedFileName, "or-ders-find.mjs")
    }

    func testSizeTextCountsWhatIsOnScreen() {
        let model = makeModel()
        let lines = Array(model.code).filter { $0 == "\n" }.count + 1
        XCTAssertTrue(model.sizeText.hasPrefix("\(lines) line"), model.sizeText)
    }

    func testSaveWritesThePreviewVerbatim() throws {
        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600
        let model = CodeExportModel(
            source: .find(QuerySpec(db: "shop", coll: "orders", limit: 1)),
            connectionURI: sampleURI,
            language: .python,
            toasts: toasts
        )

        let directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("kalki-code-export-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let destination = directory.appendingPathComponent(model.suggestedFileName)
        model.save(to: destination)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), model.code)
        XCTAssertTrue(toasts.toasts.contains { $0.tone == .success })
    }

    /// A write that cannot succeed has to reach a banner or a toast, never a swallowed `try?`.
    func testAFailedSaveIsReported() {
        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600
        let model = CodeExportModel(
            source: .find(QuerySpec(db: "shop", coll: "orders", limit: 1)),
            connectionURI: sampleURI,
            toasts: toasts
        )
        model.save(to: URL(fileURLWithPath: "/nonexistent-directory-\(UUID().uuidString)/x.js"))
        XCTAssertTrue(
            toasts.toasts.contains { $0.tone == .error },
            "a failed write produced no error toast"
        )
    }

    func testEmptyPipelineSurfacesANote() {
        let model = CodeExportModel(
            source: .aggregate(db: "shop", coll: "orders", pipeline: []),
            connectionURI: sampleURI,
            toasts: ToastCenter()
        )
        XCTAssertFalse(model.notes.isEmpty)
        XCTAssertTrue(model.source.isEmpty)
    }
}

// MARK: - Dates

/// `CodeDateParts` is arithmetic rather than `Calendar` so that a generated date reads the same on
/// every machine; these are the instants a locale-dependent implementation gets wrong.
final class CodeDatePartsTests: XCTestCase {

    func testEpoch() {
        let parts = CodeDateParts(epochMilliseconds: 0)
        XCTAssertEqual(parts.iso8601, "1970-01-01T00:00:00.000Z")
    }

    func testBeforeTheEpochFloorsRatherThanTruncates() {
        XCTAssertEqual(
            CodeDateParts(epochMilliseconds: -1).iso8601,
            "1969-12-31T23:59:59.999Z"
        )
        XCTAssertEqual(
            CodeDateParts(epochMilliseconds: -86_400_000).iso8601,
            "1969-12-31T00:00:00.000Z"
        )
    }

    func testLeapDay() {
        // 2000-02-29T12:34:56.789Z
        XCTAssertEqual(
            CodeDateParts(epochMilliseconds: 951_827_696_789).iso8601,
            "2000-02-29T12:34:56.789Z"
        )
    }

    func testYearsOutsideFourDigits() {
        XCTAssertTrue(CodeDateParts(epochMilliseconds: -62_167_219_200_000).iso8601.hasPrefix("0000-"))
        XCTAssertTrue(CodeDateParts(epochMilliseconds: 253_402_300_800_000).iso8601.hasPrefix("+10000-"))
    }

    func testMillisecondsSurviveTheDateInitialiser() {
        XCTAssertEqual(
            CodeDateParts(Date(timeIntervalSince1970: 1_704_067_200.123)).epochMilliseconds,
            1_704_067_200_123
        )
    }
}
