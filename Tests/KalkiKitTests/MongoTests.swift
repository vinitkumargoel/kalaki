import Foundation
import MongoCore
import MongoKitten
import XCTest

@testable import KalkiKit

// MARK: - Decimal128

/// IEEE 754-2008 BID decimal128 decoding, encoding and rendering.
///
/// The bit patterns below were derived independently of the implementation
/// (`high = sign | (exponent + 6176) << 49 | coefficient >> 64`), and the "Huge" vector is the
/// one from MongoDB's own BSON corpus: `5FFFED09BEAD87C0378D8E63FFFFFFFF`.
final class MongoDecimal128Tests: XCTestCase {

    /// (high, low, expected rendering)
    private static let vectors: [(UInt64, UInt64, String)] = [
        (0x3040_0000_0000_0000, 0x1, "1"),
        (0xB040_0000_0000_0000, 0x1, "-1"),
        (0x3040_0000_0000_0000, 0x0, "0"),
        (0x303E_0000_0000_0000, 0x1, "0.1"),
        (0x3046_0000_0000_0000, 0x1, "1E+3"),
        (0xB022_0000_0000_0000, 0x1, "-1E-15"),
        (0x303A_0000_0000_0000, 0x3E8, "1.000"),
        (0x303C_0000_0000_0000, 0x50A5, "206.45"),
        (0x302E_0000_0000_0000, 0x4D2, "0.000001234"),
        (0xB02A_0000_0000_0000, 0x3039, "-1.2345E-7"),
        (0x3018_0000_0000_1A24, 0x9B1F_10A0_6C96_AFF2, "1234.56789012345678901234"),
        (0x5FFF_ED09_BEAD_87C0, 0x378D_8E63_FFFF_FFFF, "9.999999999999999999999999999999999E+6144"),
    ]

    func testKnownBitPatternsRenderExactly() {
        for (high, low, expected) in Self.vectors {
            let decimal = KalkiDecimal128(high: high, low: low)
            XCTAssertEqual(decimal.description, expected, "0x\(String(high, radix: 16))/0x\(String(low, radix: 16))")
        }
    }

    func testSpecialValues() {
        XCTAssertEqual(KalkiDecimal128(high: 0x7C00_0000_0000_0000, low: 0).description, "NaN")
        XCTAssertEqual(KalkiDecimal128(high: 0xFC00_0000_0000_0000, low: 0).description, "NaN")
        XCTAssertEqual(KalkiDecimal128(high: 0x7800_0000_0000_0000, low: 0).description, "Infinity")
        XCTAssertEqual(KalkiDecimal128(high: 0xF800_0000_0000_0000, low: 0).description, "-Infinity")
        XCTAssertTrue(KalkiDecimal128(high: 0x7C00_0000_0000_0000, low: 0).isNaN)
        XCTAssertTrue(KalkiDecimal128(high: 0xF800_0000_0000_0000, low: 0).isInfinite)
        XCTAssertTrue(KalkiDecimal128(high: 0xF800_0000_0000_0000, low: 0).isNegative)
    }

    /// Every vector must survive text → bits → text unchanged, which is what the query bar and
    /// the document editor rely on.
    func testParseRoundTripsEveryVector() throws {
        for (_, _, text) in Self.vectors {
            let parsed = try KalkiDecimal128.parse(text)
            XCTAssertEqual(parsed.description, text, "round trip of \(text)")
        }
        for text in ["NaN", "Infinity", "-Infinity"] {
            XCTAssertEqual(try KalkiDecimal128.parse(text).description, text)
        }
    }

    func testParseProducesTheDocumentedBits() throws {
        for (high, low, text) in Self.vectors where !text.hasPrefix("9.99999") {
            let parsed = try KalkiDecimal128.parse(text)
            XCTAssertEqual(parsed.high, high, "high bits of \(text)")
            XCTAssertEqual(parsed.low, low, "low bits of \(text)")
        }
    }

    func testWireBytesRoundTrip() throws {
        for (high, low, text) in Self.vectors {
            let original = KalkiDecimal128(high: high, low: low)
            let bytes = original.rawLittleEndianBytes
            XCTAssertEqual(bytes.count, 16)
            let decoded = try XCTUnwrap(KalkiDecimal128(rawLittleEndian: bytes))
            XCTAssertEqual(decoded, original)
            XCTAssertEqual(decoded.description, text)
        }
    }

    func testMoreThan34DigitsRoundsHalfEven() throws {
        // 35 significant digits: the trailing 5 rounds the last kept digit to even.
        XCTAssertEqual(try KalkiDecimal128.parse("12345678901234567890123456789012345").description,
                       "1.234567890123456789012345678901234E+34")
        XCTAssertEqual(try KalkiDecimal128.parse("12345678901234567890123456789012336").description,
                       "1.234567890123456789012345678901234E+34")
    }

    func testInvalidLiteralsThrowParseErrors() {
        for text in ["", "abc", "1.2.3", "1e", "12x3"] {
            XCTAssertThrowsError(try KalkiDecimal128.parse(text), "'\(text)' should not parse") { error in
                guard case KalkiError.parse = error else {
                    return XCTFail("'\(text)' produced \(error) instead of a parse error")
                }
            }
        }
    }

    func testNonCanonicalCoefficientReadsAsZero() {
        // Coefficient above 10^34 − 1: the BSON spec says to read the value as zero.
        let decimal = KalkiDecimal128(high: 0x3040_0000_0000_0000 | 0x1_FFFF_FFFF_FFFF, low: .max)
        XCTAssertEqual(decimal.coefficient, .zero)
        XCTAssertEqual(decimal.description, "0")
    }

    func testUInt128Arithmetic() {
        var value = UInt128Bits.zero
        for digit in [UInt8(1), 2, 3, 4, 5] { XCTAssertTrue(value.multiplyBy10Adding(digit)) }
        XCTAssertEqual(value.decimalDigits, [1, 2, 3, 4, 5])
        XCTAssertEqual(UInt128Bits.zero.decimalDigits, [0])
        let (quotient, remainder) = value.dividedBy10()
        XCTAssertEqual(quotient.decimalDigits, [1, 2, 3, 4])
        XCTAssertEqual(remainder, 5)
    }

    /// The `Mirror` route the task brief asks for, exercised against a genuine `0x13` element
    /// decoded by the driver: the halves come back byte-reversed and must be swapped back.
    func testDriverStubBitsAreRecoverableByMirror() throws {
        for text in ["206.45", "-1E-15", "1234.56789012345678901234"] {
            var document = Document()
            document["d"] = try BSONBridge.makeDecimal128(text)
            let reparsed = Document(data: RawBSON.encodingDecimal128(document).makeData())
            let stub = try XCTUnwrap(reparsed["d"] as? Decimal128, "the driver should decode 0x13 as Decimal128")

            let raw = try XCTUnwrap(KalkiDecimal128.libraryBits(stub), "Mirror could not read low/high")
            let expected = try KalkiDecimal128.parse(text)
            XCTAssertEqual(raw.high.byteSwapped, expected.high, "high bits of \(text)")
            XCTAssertEqual(raw.low.byteSwapped, expected.low, "low bits of \(text)")

            let recovered = try XCTUnwrap(KalkiDecimal128.fromLibraryValue(stub))
            XCTAssertEqual(recovered.description, text)
            // …and the bridge renders the stub without ever reaching the placeholder.
            XCTAssertEqual(BSONBridge.display(stub), text)
            XCTAssertEqual(BSONBridge.typeName(stub), "dec")
            XCTAssertEqual(BSONBridge.decimal128(stub)?.description, text)
            XCTAssertEqual(
                BSONBridge.extendedJSON(value: stub, flavor: .shell),
                "NumberDecimal(\"\(text)\")"
            )
        }
    }

    /// The other decode path in the same package reads both halves from one offset. Values that
    /// come through it are unrecoverable, and Kalki must say so rather than invent a number.
    func testUnrecoverableStubIsReportedRatherThanGuessed() throws {
        var document = Document()
        document["d"] = try BSONBridge.makeDecimal128("206.45")
        let iterated = Document(data: RawBSON.encodingDecimal128(document).makeData())
        // Iteration goes through Document+Cache, which is the broken reader.
        guard let stub = iterated.values.first as? Decimal128,
              let bits = KalkiDecimal128.libraryBits(stub), bits.high == bits.low else {
            // The package has been fixed, or iteration now shares the good path — either is fine.
            return
        }
        XCTAssertNil(KalkiDecimal128.fromLibraryValue(stub))
        XCTAssertEqual(BSONBridge.display(stub), "Decimal128(value not recoverable)")
    }
}

// MARK: - Raw BSON sentinel

final class MongoRawBSONTests: XCTestCase {

    func testSentinelSurvivesEncodeDecodeRoundTrip() throws {
        var nested = Document()
        nested["inner"] = try BSONBridge.makeDecimal128("-1E-15")

        var document = Document()
        document["top"] = try BSONBridge.makeDecimal128("1234.56789012345678901234")
        document["nested"] = nested
        document["list"] = Document.array([try BSONBridge.makeDecimal128("0.1"), "text", 42])
        document["untouched"] = "keep me"

        let wire = RawBSON.encodingDecimal128(document)
        let back = RawBSON.decodingDecimal128(wire)

        XCTAssertEqual(BSONBridge.display(try XCTUnwrap(back["top"])), "1234.56789012345678901234")
        let backNested = try XCTUnwrap(back["nested"] as? Document)
        XCTAssertEqual(BSONBridge.display(try XCTUnwrap(backNested["inner"])), "-1E-15")
        let backList = try XCTUnwrap(back["list"] as? Document)
        XCTAssertTrue(backList.isArray)
        XCTAssertEqual(BSONBridge.display(try XCTUnwrap(backList.values.first)), "0.1")
        XCTAssertEqual(back["untouched"] as? String, "keep me")
    }

    func testEncodingProducesARealDecimal128Element() throws {
        var document = Document()
        document["d"] = try BSONBridge.makeDecimal128("1")
        let bytes = Array(RawBSON.encodingDecimal128(document).makeData())
        XCTAssertEqual(bytes[4], 0x13, "the wire element type must be decimal128")
    }

    func testDocumentsWithoutDecimalsAreReturnedUnchanged() {
        let document: Document = ["a": 1, "b": "two", "c": ["d": true] as Document]
        XCTAssertEqual(RawBSON.decodingDecimal128(document), document)
        XCTAssertEqual(RawBSON.encodingDecimal128(document), document)
    }

    func testSentinelPayloadRejectsOrdinaryBinaries() {
        var buffer = ByteBufferAllocator().buffer(capacity: 4)
        buffer.writeBytes([1, 2, 3, 4])
        XCTAssertNil(RawBSON.sentinelPayload(Binary(subType: .generic, buffer: buffer)))
    }

    func testValueLengthKnowsEveryBSONType() throws {
        XCTAssertEqual(try RawBSON.valueLength(of: 0x01, in: [], at: 0), 8)
        XCTAssertEqual(try RawBSON.valueLength(of: 0x07, in: [], at: 0), 12)
        XCTAssertEqual(try RawBSON.valueLength(of: 0x08, in: [], at: 0), 1)
        XCTAssertEqual(try RawBSON.valueLength(of: 0x10, in: [], at: 0), 4)
        XCTAssertEqual(try RawBSON.valueLength(of: 0x13, in: [], at: 0), 16)
        XCTAssertEqual(try RawBSON.valueLength(of: 0x0A, in: [], at: 0), 0)
        XCTAssertThrowsError(try RawBSON.valueLength(of: 0x42, in: [], at: 1))
    }
}

// MARK: - Relaxed parser (QRY-3)

final class MongoRelaxedParserTests: XCTestCase {

    func testFullQRY3Syntax() throws {
        let document = try BSONBridge.parseRelaxed("""
        {
          // a comment
          _id: ObjectId("68a1f0c2ab12cd34ef563b9e"),
          status: 'paid',
          'quoted key': 1,
          "double quoted": 2,
          placedAt: { $gte: ISODate("2024-01-01T00:00:00Z") },
          total: NumberDecimal("199.99"),
          big: NumberLong(9007199254740992),
          small: NumberInt(7),
          ratio: 1.5e-3,
          flag: true,
          missing: null,
          sku: /^SKU-[0-9]+$/i,
          stamp: Timestamp(1700000000, 4),
          lo: MinKey,
          hi: MaxKey,
          tags: ["a", 'b', 3,],   /* trailing comma */
        }
        """)

        XCTAssertEqual((document["_id"] as? ObjectId)?.hexString, "68a1f0c2ab12cd34ef563b9e")
        XCTAssertEqual(document["status"] as? String, "paid")
        XCTAssertEqual(document["quoted key"] as? Int32, 1)
        XCTAssertEqual(document["double quoted"] as? Int32, 2)
        XCTAssertTrue((document["placedAt"] as? Document)?["$gte"] is Date)
        XCTAssertEqual(BSONBridge.display(try XCTUnwrap(document["total"])), "199.99")
        XCTAssertEqual(document["big"] as? Int, 9_007_199_254_740_992)
        XCTAssertEqual(document["small"] as? Int32, 7)
        XCTAssertEqual(document["ratio"] as? Double, 0.0015)
        XCTAssertEqual(document["flag"] as? Bool, true)
        XCTAssertTrue(document["missing"] is Null)
        XCTAssertEqual((document["sku"] as? RegularExpression)?.pattern, "^SKU-[0-9]+$")
        XCTAssertEqual((document["sku"] as? RegularExpression)?.options, "i")
        XCTAssertEqual((document["stamp"] as? Timestamp)?.timestamp, 1_700_000_000)
        XCTAssertTrue(document["lo"] is MinKey)
        XCTAssertTrue(document["hi"] is MaxKey)
        XCTAssertEqual((document["tags"] as? Document)?.count, 3)
    }

    func testDollarOperatorsAndDottedKeys() throws {
        let document = try BSONBridge.parseRelaxed("{ 'items.sku': { $in: ['a','b'] }, $or: [{a:1},{b:2}] }")
        XCTAssertNotNil(document["items.sku"])
        XCTAssertEqual((document["$or"] as? Document)?.count, 2)
    }

    func testExtendedJSONWrappersAreUnwrapped() throws {
        let document = try BSONBridge.parseRelaxed("""
        { "a": {"$oid": "68a1f0c2ab12cd34ef563b9e"},
          "b": {"$numberDecimal": "1.25"},
          "c": {"$date": "2024-01-01T00:00:00.000Z"},
          "d": {"$numberLong": "42"},
          "e": {"$minKey": 1} }
        """)
        XCTAssertTrue(document["a"] is ObjectId)
        XCTAssertEqual(BSONBridge.display(try XCTUnwrap(document["b"])), "1.25")
        XCTAssertTrue(document["c"] is Date)
        XCTAssertEqual(document["d"] as? Int, 42)
        XCTAssertTrue(document["e"] is MinKey)
    }

    /// The caret under the query bar is only useful if the position is right.
    func testErrorPositionsAreAccurate() {
        let expectations: [(text: String, position: Int?)] = [
            ("{ a: }", 5),
            ("{ a 1 }", 4),
            ("{ a: 'unterminated }", 5),
            ("{ a: 1, ", 0),
            ("[1, 2]", 0),
            ("{ a: 1 } trailing", 9),
            ("{ a: bogus }", 5),
            ("{ 1: 2 }", 2),
            ("{ a: ObjectId(\"nothex\") }", 5),
            ("{ a: /ab/q }", 9),
            ("[1, 2", 0),
            ("{ a: [1, 2 }", 11),
        ]
        for (text, position) in expectations {
            do {
                _ = try BSONBridge.parseRelaxed(text)
                XCTFail("'\(text)' parsed but should not have")
            } catch let error as KalkiError {
                guard case .parse(let message, let reported) = error else {
                    return XCTFail("'\(text)' produced \(error)")
                }
                XCTAssertEqual(reported, position, "caret for '\(text)' — \(message)")
                XCTAssertFalse(message.isEmpty)
            } catch {
                XCTFail("'\(text)' produced \(error)")
            }
        }
    }

    func testEmptyAndWhitespaceInputs() {
        XCTAssertThrowsError(try BSONBridge.parseRelaxed("   "))
        XCTAssertEqual(try BSONBridge.parseRelaxed("{}"), Document())
        XCTAssertEqual(try BSONBridge.parseRelaxed(" { } ").count, 0)
    }

    func testPipelineParsing() throws {
        let stages = try BSONBridge.parseRelaxedPipeline("[ { $match: { a: 1 } }, { $limit: 5 }, ]")
        XCTAssertEqual(stages.count, 2)
        XCTAssertNotNil(stages[0]["$match"])
        XCTAssertThrowsError(try BSONBridge.parseRelaxedPipeline("[ 1, 2 ]"))
        XCTAssertThrowsError(try BSONBridge.parseRelaxedPipeline("{ $match: {} }"))
    }

    func testSingleValueParsing() throws {
        XCTAssertEqual(try BSONBridge.parseRelaxedValue("42") as? Int32, 42)
        XCTAssertEqual(try BSONBridge.parseRelaxedValue("'text'") as? String, "text")
        XCTAssertTrue(try BSONBridge.parseRelaxedValue("ObjectId()") is ObjectId)
        XCTAssertEqual(BSONBridge.display(try BSONBridge.parseRelaxedValue("NumberDecimal('7.25')")), "7.25")
    }

    func testEscapeSequences() throws {
        let document = try BSONBridge.parseRelaxed(#"{ a: "line\nbreak\ttabA\"quote\"" }"#)
        XCTAssertEqual(document["a"] as? String, "line\nbreak\ttabA\"quote\"")
    }
}

// MARK: - Display, colours and extended JSON

final class MongoBSONBridgeTests: XCTestCase {

    func testTypeNamesCoverEveryPrimitive() throws {
        XCTAssertEqual(BSONBridge.typeName(ObjectId()), "oid")
        XCTAssertEqual(BSONBridge.typeName("text"), "str")
        XCTAssertEqual(BSONBridge.typeName(Int32(1)), "int")
        XCTAssertEqual(BSONBridge.typeName(Int(1)), "long")
        XCTAssertEqual(BSONBridge.typeName(1.5), "dbl")
        XCTAssertEqual(BSONBridge.typeName(true), "bool")
        XCTAssertEqual(BSONBridge.typeName(Date()), "date")
        XCTAssertEqual(BSONBridge.typeName(Null()), "null")
        XCTAssertEqual(BSONBridge.typeName(Document()), "{ }")
        XCTAssertEqual(BSONBridge.typeName(Document(isArray: true)), "[ ]")
        XCTAssertEqual(BSONBridge.typeName(RegularExpression(pattern: "a", options: "i")), "regex")
        XCTAssertEqual(BSONBridge.typeName(Timestamp(increment: 1, timestamp: 2)), "ts")
        XCTAssertEqual(BSONBridge.typeName(MinKey()), "minKey")
        XCTAssertEqual(BSONBridge.typeName(MaxKey()), "maxKey")
        XCTAssertEqual(BSONBridge.typeName(JavaScriptCode("1+1")), "code")
        XCTAssertEqual(BSONBridge.typeName(try BSONBridge.makeDecimal128("1")), "dec")

        var buffer = ByteBufferAllocator().buffer(capacity: 3)
        buffer.writeBytes([1, 2, 3])
        XCTAssertEqual(BSONBridge.typeName(Binary(subType: .generic, buffer: buffer)), "bin")
    }

    func testColorTokens() throws {
        XCTAssertEqual(BSONBridge.color(ObjectId()), .objectId)
        XCTAssertEqual(BSONBridge.color("s"), .string)
        XCTAssertEqual(BSONBridge.color(Int32(1)), .number)
        XCTAssertEqual(BSONBridge.color(Date()), .date)
        XCTAssertEqual(BSONBridge.color(true), .boolean)
        XCTAssertEqual(BSONBridge.color(Null()), .null)
        XCTAssertEqual(BSONBridge.color(Document()), .neutral)
        XCTAssertEqual(BSONBridge.color(try BSONBridge.makeDecimal128("1")), .number)
    }

    func testDisplayRespectsSettings() {
        let objectId = ObjectId()
        var settings = DisplaySettings(objectIdStyle: .full)
        XCTAssertEqual(BSONBridge.display(objectId, settings: settings), objectId.hexString)
        settings.objectIdStyle = .middleTruncated
        XCTAssertTrue(BSONBridge.display(objectId, settings: settings).contains("…"))

        let date = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(
            BSONBridge.display(date, settings: DisplaySettings(dateStyle: .isoUTC)),
            "2023-11-14T22:13:20.000Z"
        )

        var buffer = ByteBufferAllocator().buffer(capacity: 4)
        buffer.writeBytes([0xDE, 0xAD, 0xBE, 0xEF])
        let binary = Binary(subType: .generic, buffer: buffer)
        XCTAssertEqual(
            BSONBridge.display(binary, settings: DisplaySettings(binaryStyle: .hexadecimal)),
            "BinData(0, 0xdeadbeef)"
        )
        XCTAssertEqual(
            BSONBridge.display(binary, settings: DisplaySettings(binaryStyle: .sizeOnly)),
            "BinData(0, 4 B)"
        )
    }

    func testDisplayOfStructuralAndExoticValues() {
        XCTAssertEqual(BSONBridge.display(Document.array([1, 2, 3])), "[3]")
        XCTAssertEqual(BSONBridge.display(["a": 1, "b": 2] as Document), "{2} a, b")
        XCTAssertEqual(BSONBridge.display(RegularExpression(pattern: "^a", options: "i")), "/^a/i")
        XCTAssertEqual(BSONBridge.display(Timestamp(increment: 4, timestamp: 7)), "Timestamp(7, 4)")
        XCTAssertEqual(BSONBridge.display(MinKey()), "MinKey")
        XCTAssertEqual(BSONBridge.display(MaxKey()), "MaxKey")
        XCTAssertEqual(BSONBridge.display(Double.nan), "NaN")
        XCTAssertEqual(BSONBridge.display(Double.infinity), "Infinity")
        XCTAssertEqual(BSONBridge.display(2.0), "2.0")
    }

    func testMiddleTruncationKeepsBothEnds() {
        let text = String(repeating: "a", count: 10) + String(repeating: "b", count: 10)
        let truncated = BSONBridge.middleTruncate(text, limit: 11)
        XCTAssertEqual(truncated.count, 11)
        XCTAssertTrue(truncated.hasPrefix("aaaaa"))
        XCTAssertTrue(truncated.hasSuffix("bbbbb"))
        XCTAssertEqual(BSONBridge.middleTruncate("short", limit: 40), "short")
    }

    func testExtendedJSONFlavors() throws {
        var document = Document()
        document["_id"] = ObjectId("68a1f0c2ab12cd34ef563b9e")
        document["n"] = Int32(7)
        document["big"] = Int(9_007_199_254_740_992)
        document["d"] = 1.5
        document["dec"] = try BSONBridge.makeDecimal128("199.99")
        document["at"] = Date(timeIntervalSince1970: 1_700_000_000)
        document["re"] = RegularExpression(pattern: "^a", options: "i")

        let relaxed = BSONBridge.extendedJSON(document, flavor: .relaxed, pretty: false)
        XCTAssertTrue(relaxed.contains("{\"$oid\":\"68a1f0c2ab12cd34ef563b9e\"}"))
        XCTAssertTrue(relaxed.contains("\"n\":7"))
        XCTAssertTrue(relaxed.contains("{\"$numberDecimal\":\"199.99\"}"))
        XCTAssertTrue(relaxed.contains("{\"$date\":\"2023-11-14T22:13:20.000Z\"}"))

        let canonical = BSONBridge.extendedJSON(document, flavor: .canonical, pretty: false)
        XCTAssertTrue(canonical.contains("{\"$numberInt\":\"7\"}"))
        XCTAssertTrue(canonical.contains("{\"$numberLong\":\"9007199254740992\"}"))
        XCTAssertTrue(canonical.contains("{\"$numberDouble\":\"1.5\"}"))
        XCTAssertTrue(canonical.contains("{\"$date\":{\"$numberLong\":\"1700000000000\"}}"))

        let shell = BSONBridge.extendedJSON(document, flavor: .shell, pretty: false)
        XCTAssertTrue(shell.contains("ObjectId(\"68a1f0c2ab12cd34ef563b9e\")"))
        XCTAssertTrue(shell.contains("NumberDecimal(\"199.99\")"))
        XCTAssertTrue(shell.contains("ISODate(\"2023-11-14T22:13:20.000Z\")"))
        XCTAssertTrue(shell.contains("/^a/i"))
    }

    /// Every flavor the parser accepts must come back as the same document.
    func testExtendedJSONRoundTrips() throws {
        var document = Document()
        document["_id"] = ObjectId("68a1f0c2ab12cd34ef563b9e")
        document["s"] = "text with \"quotes\" and \n newline"
        document["dec"] = try BSONBridge.makeDecimal128("-1E-15")
        document["at"] = Date(timeIntervalSince1970: 1_700_000_000)
        document["list"] = Document.array([Int32(1), "two", true])
        document["code"] = JavaScriptCode("function () { return 1; }")
        document["scoped"] = JavaScriptCodeWithScope("return x", scope: ["x": 1])

        for flavor in [JSONFlavor.relaxed, .canonical, .shell] {
            for pretty in [true, false] {
                let text = BSONBridge.extendedJSON(document, flavor: flavor, pretty: pretty)
                let back = try BSONBridge.parseRelaxed(text)
                XCTAssertEqual((back["_id"] as? ObjectId)?.hexString, "68a1f0c2ab12cd34ef563b9e", "\(flavor)")
                XCTAssertEqual(back["s"] as? String, document["s"] as? String, "\(flavor)")
                XCTAssertEqual(BSONBridge.display(try XCTUnwrap(back["dec"])), "-1E-15", "\(flavor)")
                XCTAssertEqual(back["at"] as? Date, document["at"] as? Date, "\(flavor)")
                XCTAssertEqual((back["list"] as? Document)?.count, 3, "\(flavor)")
                XCTAssertEqual((back["code"] as? JavaScriptCode)?.code, "function () { return 1; }", "\(flavor)")
                XCTAssertEqual(
                    BSONBridge.display(try XCTUnwrap((back["scoped"] as? JavaScriptCodeWithScope)?.scope["x"])),
                    "1",
                    "\(flavor)"
                )
            }
        }
    }

    func testPrettyPrintingIsIndented() {
        let text = BSONBridge.extendedJSON(["a": ["b": 1] as Document], flavor: .relaxed, pretty: true)
        XCTAssertTrue(text.contains("\n  \"a\""))
        XCTAssertTrue(text.contains("\n    \"b\""))
    }

    func testMongoshCommandSerialisation() throws {
        let query = QuerySpec(
            db: "shop",
            coll: "orders",
            filter: try BSONBridge.parseRelaxed("{ status: 'paid', total: { $gt: NumberDecimal('100') } }"),
            projection: ["total": 1],
            sort: ["placedAt": -1],
            skip: 50,
            limit: 25,
            collation: ["locale": "en"],
            maxTimeMS: 5_000
        )
        let command = BSONBridge.mongoshCommand(for: query)
        XCTAssertEqual(
            command,
            "db.orders.find({\"status\":\"paid\",\"total\":{\"$gt\":NumberDecimal(\"100\")}}, {\"total\":1})"
                + ".sort({\"placedAt\":-1}).skip(50).limit(25).collation({\"locale\":\"en\"}).maxTimeMS(5000)"
        )
    }

    func testMongoshCommandQuotesAwkwardCollectionNames() {
        let query = QuerySpec(db: "shop", coll: "my-collection", limit: 10)
        XCTAssertTrue(BSONBridge.mongoshCommand(for: query).hasPrefix("db.getCollection(\"my-collection\").find("))
    }

    func testMongoshAggregateCommand() throws {
        let command = BSONBridge.mongoshCommand(
            database: "shop",
            collection: "orders",
            pipeline: [try BSONBridge.parseRelaxed("{ $match: { status: 'paid' } }"), ["$limit": 5]]
        )
        XCTAssertEqual(command, "db.orders.aggregate([{\"$match\":{\"status\":\"paid\"}}, {\"$limit\":5}])")
    }
}

// MARK: - Error classification (CONN-5) — unit half

final class MongoErrorClassificationTests: XCTestCase {

    func testServerReplyCodesMapToDistinctCases() {
        XCTAssertEqual(
            MongoErrorClassifier.fromServerReply(code: 18, codeName: "AuthenticationFailed", message: "bad password"),
            .auth("bad password")
        )
        XCTAssertEqual(
            MongoErrorClassifier.fromServerReply(code: 8000, codeName: "AtlasError", message: "bad auth"),
            .auth("bad auth")
        )
        XCTAssertEqual(
            MongoErrorClassifier.fromServerReply(code: 13, codeName: "Unauthorized", message: "not authorized"),
            .permissionDenied("not authorized")
        )
        XCTAssertEqual(MongoErrorClassifier.fromServerReply(code: 50, codeName: nil, message: "expired"), .timeout)
        XCTAssertEqual(
            MongoErrorClassifier.fromServerReply(code: 6, codeName: nil, message: "host unreachable"),
            .network("host unreachable")
        )
        XCTAssertEqual(
            MongoErrorClassifier.fromServerReply(code: 26, codeName: "NamespaceNotFound", message: "ns not found"),
            .server(code: 26, message: "ns not found")
        )
        // codeName alone is enough when the numeric code is missing.
        XCTAssertEqual(
            MongoErrorClassifier.fromServerReply(code: nil, codeName: "Unauthorized", message: "nope"),
            .permissionDenied("nope")
        )
    }

    func testPOSIXCodesMapToTheCONN5Buckets() {
        XCTAssertEqual(MongoErrorClassifier.fromPOSIX(.ETIMEDOUT), .timeout)
        guard case .network(let refused) = MongoErrorClassifier.fromPOSIX(.ECONNREFUSED) else {
            return XCTFail("ECONNREFUSED must classify as .network")
        }
        XCTAssertTrue(refused.localizedCaseInsensitiveContains("refused"))
        guard case .network = MongoErrorClassifier.fromPOSIX(.EHOSTUNREACH) else {
            return XCTFail("EHOSTUNREACH must classify as .network")
        }
    }

    func testCancellationAndPassthrough() {
        XCTAssertEqual(MongoErrorClassifier.classify(CancellationError()), .cancelled)
        XCTAssertEqual(MongoErrorClassifier.classify(KalkiError.readOnlyProfile), .readOnlyProfile)
        XCTAssertEqual(MongoErrorClassifier.classify(POSIXError(.ECONNRESET)).headline, "Network unreachable")
    }

    func testPresentationIsUserReadable() {
        XCTAssertEqual(KalkiError.parse("Unexpected token", position: 4).errorDescription,
                       "Unexpected token (at character 5)")
        XCTAssertEqual(KalkiError.timeout.headline, "Timed out")
        XCTAssertTrue(KalkiError.readOnlyProfile.errorDescription?.contains("read-only") == true)
        XCTAssertTrue(KalkiError.network("x").isRetryable)
        XCTAssertFalse(KalkiError.auth("x").isRetryable)
        XCTAssertTrue(KalkiError.timeout.indicatesLostConnection)
        XCTAssertFalse(KalkiError.permissionDenied("x").indicatesLostConnection)
        for error in [KalkiError.parse("p", position: nil), .auth("a"), .network("n"), .timeout,
                      .tls("t"), .permissionDenied("p"), .readOnlyProfile,
                      .server(code: 1, message: "s"), .cancelled] {
            XCTAssertFalse(error.headline.isEmpty)
            XCTAssertFalse(error.errorDescription?.isEmpty ?? true)
        }
    }
}

// MARK: - Command construction and URI handling

final class MongoCommandBuilderTests: XCTestCase {

    func testFindCommandCarriesEveryClause() throws {
        let query = QuerySpec(
            db: "shop",
            coll: "orders",
            filter: ["status": "delivered"],
            projection: ["total": 1],
            sort: ["placedAt": -1],
            skip: 100,
            limit: 25,
            collation: ["locale": "en", "strength": 2],
            maxTimeMS: 3_000
        )
        let command = MongoSession.findCommand(for: query)
        XCTAssertEqual(command["find"] as? String, "orders")
        XCTAssertEqual((command["filter"] as? Document)?["status"] as? String, "delivered")
        XCTAssertNotNil(command["projection"])
        XCTAssertNotNil(command["sort"])
        XCTAssertEqual(command["skip"] as? Int, 100)
        XCTAssertEqual(command["limit"] as? Int, 25)
        XCTAssertEqual((command["collation"] as? Document)?["locale"] as? String, "en")
        XCTAssertEqual(command["maxTimeMS"] as? Int, 3_000)
    }

    /// `singleBatch` must never be sent: the server rejects it on a view whenever `limit > 1`
    /// ("Option singleBatch not supported in aggregation"), which would break DOC-1 on every view.
    func testFindCommandNeverSendsSingleBatch() {
        for limit in [1, 2, 50] {
            let command = MongoSession.findCommand(for: QuerySpec(db: "shop", coll: "daily_revenue", limit: limit))
            XCTAssertNil(command["singleBatch"], "limit \(limit)")
            XCTAssertEqual(command["batchSize"] as? Int, limit)
        }
    }

    func testFindCommandOmitsEmptyClauses() {
        let command = MongoSession.findCommand(for: QuerySpec(db: "d", coll: "c", limit: 50))
        XCTAssertNil(command["sort"])
        XCTAssertNil(command["projection"])
        XCTAssertNil(command["skip"])
        XCTAssertNil(command["collation"])
        XCTAssertNil(command["maxTimeMS"])
    }

    func testDefaultIndexNameMatchesMongoDB() {
        XCTAssertEqual(MongoSession.defaultIndexName(for: ["placedAt": -1]), "placedAt_-1")
        XCTAssertEqual(MongoSession.defaultIndexName(for: ["a": 1, "b": -1]), "a_1_b_-1")
        XCTAssertEqual(MongoSession.defaultIndexName(for: ["description": "text"]), "description_text")
    }

    func testCreateCollectionOptionsRender() {
        var options = CreateCollectionOptions()
        options.capped = true
        options.cappedSizeBytes = 1_048_576
        options.cappedMaxDocuments = 500
        options.timeSeriesField = "ts"
        options.timeSeriesMetaField = "meta"
        options.timeSeriesGranularity = "seconds"
        options.validator = ["a": ["$exists": true] as Document]
        options.validationLevel = "moderate"
        let fields = options.commandFields()
        XCTAssertEqual(fields["capped"] as? Bool, true)
        XCTAssertEqual(fields["size"] as? Int, 1_048_576)
        XCTAssertEqual(fields["max"] as? Int, 500)
        XCTAssertEqual((fields["timeseries"] as? Document)?["timeField"] as? String, "ts")
        XCTAssertEqual((fields["timeseries"] as? Document)?["granularity"] as? String, "seconds")
        XCTAssertNotNil(fields["validator"])
        XCTAssertEqual(fields["validationLevel"] as? String, "moderate")
    }

    func testSecretInjectionAndRedaction() {
        XCTAssertEqual(
            MongoURIRewriter.injectingSecret("p@ss word", into: "mongodb://kalki@127.0.0.1:27021/?authSource=admin"),
            "mongodb://kalki:p%40ss%20word@127.0.0.1:27021/?authSource=admin"
        )
        XCTAssertEqual(
            MongoURIRewriter.injectingSecret("new", into: "mongodb://kalki:old@host:27017"),
            "mongodb://kalki:new@host:27017"
        )
        // No user info: nothing to inject into.
        XCTAssertEqual(
            MongoURIRewriter.injectingSecret("x", into: "mongodb://127.0.0.1:27017"),
            "mongodb://127.0.0.1:27017"
        )
        XCTAssertEqual(
            MongoURIRewriter.redacted("mongodb://kalki:kalki-pw@127.0.0.1:27021/?authSource=admin"),
            "mongodb://kalki:***@127.0.0.1:27021/?authSource=admin"
        )
        XCTAssertFalse(MongoURIRewriter.redacted(DevServers.authRoot).contains("kalki-pw"))
    }

    func testSettingsAlwaysGetATargetDatabase() throws {
        let target = MongoTarget(name: "t", uri: DevServers.standalone, defaultDatabase: nil)
        let settings = try MongoURIRewriter.settings(for: target, secret: nil)
        XCTAssertEqual(settings.targetDatabase, "admin")
        XCTAssertEqual(settings.applicationName, "Kalki")
        XCTAssertGreaterThanOrEqual(settings.maximumNumberOfConnections, 4)
    }

    func testInvalidURIsBecomeParseErrors() {
        let target = MongoTarget(name: "t", uri: "not-a-uri")
        XCTAssertThrowsError(try MongoURIRewriter.settings(for: target, secret: nil)) { error in
            guard case KalkiError.parse = error else { return XCTFail("got \(error)") }
        }
    }

    func testCountResultFormatting() {
        XCTAssertEqual(
            CountResult(value: 1_200_000, isEstimate: false, strategy: .exact, elapsedMS: 1).displayText
                .filter { $0.isNumber },
            "1200000"
        )
        XCTAssertTrue(
            CountResult(value: 100, isEstimate: true, strategy: .metadata, elapsedMS: 1).displayText.hasPrefix("~")
        )
    }

    func testPageSpecArithmetic() {
        let page = PageSpec(skip: 100, limit: 50)
        XCTAssertEqual(page.pageIndex, 2)
        XCTAssertEqual(page.next().skip, 150)
        XCTAssertEqual(page.previous().skip, 50)
        XCTAssertEqual(PageSpec(skip: 0, limit: 50).previous().skip, 0)
    }
}

// MARK: - Read-only enforcement (CONN-8, service side)

final class MongoReadOnlyEnforcementTests: XCTestCase {

    private func readOnlySession() -> MongoSession {
        MongoSession(target: MongoTarget(name: "ro", uri: DevServers.standalone, isReadOnly: true))
    }

    /// Every mutating entry point must refuse before a single byte reaches the server. The session
    /// is deliberately never connected: if a guard were missing, the call would fail with a
    /// connection error instead of `.readOnlyProfile`, and the assertion would catch it.
    func testEveryMutatingMethodThrowsReadOnlyProfile() async throws {
        let session = readOnlySession()
        let db = "kalki_test_t03_never_created"

        func assertBlocked(_ label: String, _ body: () async throws -> Void) async {
            do {
                try await body()
                XCTFail("\(label) was allowed on a read-only profile")
            } catch let error as KalkiError {
                XCTAssertEqual(error, .readOnlyProfile, "\(label) threw \(error)")
            } catch {
                XCTFail("\(label) threw \(error)")
            }
        }

        await assertBlocked("insert") { _ = try await session.insert(db: db, coll: "c", documents: [["a": 1]]) }
        await assertBlocked("replaceByID") {
            _ = try await session.replaceByID(db: db, coll: "c", id: 1, replacement: ["a": 1])
        }
        await assertBlocked("setFields") {
            _ = try await session.setFields(db: db, coll: "c", id: 1, fields: ["a": 1])
        }
        await assertBlocked("deleteByIDs") { _ = try await session.deleteByIDs(db: db, coll: "c", ids: [1]) }
        await assertBlocked("updateMany") {
            _ = try await session.updateMany(db: db, coll: "c", filter: [:], update: ["$set": ["a": 1] as Document])
        }
        await assertBlocked("deleteMany") { _ = try await session.deleteMany(db: db, coll: "c", filter: [:]) }
        await assertBlocked("createCollection") { try await session.createCollection(db: db, name: "c") }
        await assertBlocked("dropCollection") { try await session.dropCollection(db: db, coll: "c") }
        await assertBlocked("renameCollection") {
            try await session.renameCollection(db: db, coll: "c", toName: "d")
        }
        await assertBlocked("cloneCollection") { try await session.cloneCollection(db: db, coll: "c", toName: "d") }
        await assertBlocked("createDatabase") { try await session.createDatabase(name: db, firstCollection: "c") }
        await assertBlocked("dropDatabase") { try await session.dropDatabase(name: db) }
        await assertBlocked("createIndex") { try await session.createIndex(db: db, coll: "c", keys: ["a": 1]) }
        await assertBlocked("dropIndex") { try await session.dropIndex(db: db, coll: "c", name: "a_1") }
        await assertBlocked("setIndexHidden") {
            try await session.setIndexHidden(db: db, coll: "c", name: "a_1", hidden: true)
        }
        await assertBlocked("collMod") {
            try await session.collMod(db: db, coll: "c", validation: ValidationSpec())
        }
        await assertBlocked("killOp") { try await session.killOp(1) }
    }

    func testReadOnlyProfilesCanStillRead() async throws {
        let session = readOnlySession()
        try await session.connect()
        let databases = try await session.listDatabases()
        await session.disconnect()
        XCTAssertTrue(databases.contains { $0.name == "shop" })
    }
}

// MARK: - Live service behaviour

final class MongoSessionLiveTests: XCTestCase {

    private func withSession<T>(
        uri: String = DevServers.standalone,
        _ body: (MongoSession) async throws -> T
    ) async throws -> T {
        let session = MongoSession(
            target: MongoTarget(name: "tests", uri: uri, connectTimeoutMS: 8_000, applicationName: "Kalki tests")
        )
        do {
            try await session.connect()
            let value = try await body(session)
            await session.disconnect()
            return value
        } catch {
            await session.disconnect()
            throw error
        }
    }

    func testStateMachineTransitions() async throws {
        let session = MongoSession(target: MongoTarget(name: "tests", uri: DevServers.standalone))
        let initial = await session.state
        XCTAssertEqual(initial, .disconnected)
        try await session.connect()
        let connected = await session.state
        XCTAssertEqual(connected, .connected)
        await session.disconnect()
        let final = await session.state
        XCTAssertEqual(final, .disconnected)
    }

    func testCatalogueReadsCarryStats() async throws {
        let (databases, collections) = try await withSession { session in
            (try await session.listDatabases(), try await session.listCollections(db: "shop"))
        }
        XCTAssertTrue(databases.contains { $0.name == "shop" && $0.sizeOnDisk > 0 })
        let orders = try XCTUnwrap(collections.first { $0.name == "orders" })
        let stats = try XCTUnwrap(orders.stats)
        XCTAssertGreaterThanOrEqual(stats.documentCount, 1_200_000)
        XCTAssertGreaterThan(stats.storageSize, 0)
        XCTAssertGreaterThan(stats.totalIndexSize, 0)
        // A view is listed but carries no $collStats.
        if let view = collections.first(where: { $0.isView }) {
            XCTAssertNil(view.stats)
        }
    }

    /// DOC-1 on a view. Paging a view is an aggregation server-side, so it rejects several find
    /// options a collection accepts; this is the live proof that a normal page works.
    func testFindPagesAViewWithLimitGreaterThanOne() async throws {
        let page = try await withSession { session in
            try await session.runQuery(QuerySpec(db: "shop", coll: "daily_revenue", limit: 5))
        }
        XCTAssertFalse(page.docs.isEmpty, "the seeded daily_revenue view returns rows")
        XCTAssertLessThanOrEqual(page.docs.count, 5)
    }

    func testPagedFindOverTheLargeCollection() async throws {
        try await withSession { session in
            let first = try await session.runQuery(
                QuerySpec(db: "shop", coll: "orders", sort: ["_id": 1], skip: 0, limit: 40, maxTimeMS: 20_000)
            )
            XCTAssertEqual(first.docs.count, 40)
            XCTAssertGreaterThan(first.executionMS, 0)
            let second = try await session.runQuery(
                QuerySpec(db: "shop", coll: "orders", sort: ["_id": 1], skip: 40, limit: 40, maxTimeMS: 20_000)
            )
            let firstIDs = Set(first.docs.map { BSONBridge.display($0["_id"] ?? Null()) })
            let secondIDs = Set(second.docs.map { BSONBridge.display($0["_id"] ?? Null()) })
            XCTAssertTrue(firstIDs.isDisjoint(with: secondIDs))
        }
    }

    func testCountStrategies() async throws {
        try await withSession { session in
            let fast = try await session.countDocuments(db: "shop", coll: "orders", filter: nil, timeoutMS: 1)
            XCTAssertEqual(fast.strategy, .metadata)
            XCTAssertTrue(fast.isEstimate)
            XCTAssertGreaterThanOrEqual(fast.value, 1_200_000)

            let exact = try await session.countDocuments(
                db: "shop", coll: "orders", filter: ["status": "delivered"], timeoutMS: 30_000
            )
            XCTAssertEqual(exact.strategy, .exact)
            XCTAssertFalse(exact.isEstimate)
            XCTAssertGreaterThan(exact.value, 0)
            XCTAssertLessThan(exact.value, 1_200_000)
        }
    }

    func testAggregateExplainAndSample() async throws {
        try await withSession { session in
            let page = try await session.aggregate(
                db: "shop",
                coll: "orders",
                pipeline: [["$group": ["_id": "$status", "n": ["$sum": 1] as Document] as Document]],
                page: PageSpec(skip: 0, limit: 20),
                maxTimeMS: 60_000
            )
            XCTAssertFalse(page.docs.isEmpty)

            let plan = try await session.explain(
                QuerySpec(db: "shop", coll: "orders", filter: ["status": "delivered"], limit: 10)
            )
            XCTAssertNotNil(plan["queryPlanner"])
            XCTAssertNotNil(plan["executionStats"])

            let aggregatePlan = try await session.explainAggregate(
                db: "shop", coll: "orders", pipeline: [["$match": ["status": "delivered"] as Document]]
            )
            XCTAssertFalse(aggregatePlan.isEmpty)

            let sample = try await session.sampleDocuments(db: "shop", coll: "orders", n: 20)
            XCTAssertEqual(sample.count, 20)
        }
    }

    func testIndexesAndServerInfo() async throws {
        try await withSession { session in
            let indexes = try await session.listIndexes(db: "shop", coll: "orders")
            XCTAssertFalse(indexes.isEmpty)
            let idIndex = try XCTUnwrap(indexes.first { $0.isDefaultIDIndex })
            XCTAssertGreaterThan(idIndex.sizeBytes ?? 0, 0)
            XCTAssertNotNil(idIndex.usageCount)
            XCTAssertFalse(idIndex.keyDescription.isEmpty)

            let info = try await session.serverInfo()
            XCTAssertEqual(info.topology, .standalone)
            XCTAssertFalse(info.version.isEmpty)

            let status = try await session.serverStatus()
            XCTAssertGreaterThan(status.uptimeSeconds, 0)
            XCTAssertGreaterThan(status.connectionsCurrent, 0)
            XCTAssertGreaterThan(status.opcountersTotal, 0)

            let ops = try await session.currentOps()
            XCTAssertFalse(ops.isEmpty)
        }
    }

    /// The 1.2 M-document `shop.orders` stores `total` as decimal128; every one must render as a
    /// plain decimal string with no scientific drift and no `Decimal128(…)` fallback.
    func testDecimal128RendersExactlyOnLiveData() async throws {
        try await withSession { session in
            let page = try await session.runQuery(
                QuerySpec(db: "shop", coll: "orders", projection: ["total": 1], limit: 250)
            )
            XCTAssertEqual(page.docs.count, 250)
            for document in page.docs {
                let value = try XCTUnwrap(document["total"])
                XCTAssertEqual(BSONBridge.typeName(value), "dec")
                let text = BSONBridge.display(value)
                XCTAssertFalse(text.contains("Decimal128"), text)
                XCTAssertFalse(text.contains("E"), text)
                XCTAssertNotNil(
                    text.range(of: "^-?[0-9]+(\\.[0-9]+)?$", options: .regularExpression),
                    "'\(text)' is not a plain decimal"
                )
            }

            let mixed = try await session.runQuery(QuerySpec(db: "playground", coll: "mixed_types", limit: 1))
            let document = try XCTUnwrap(mixed.docs.first)
            XCTAssertEqual(BSONBridge.display(try XCTUnwrap(document["dec"])), "1234.56789012345678901234")
            XCTAssertEqual(BSONBridge.display(try XCTUnwrap(document["decNeg"])), "-1E-15")
            XCTAssertEqual(
                BSONBridge.display(try XCTUnwrap(document["decBig"])),
                "9.999999999999999999999999999999999E+6144"
            )
        }
    }

    /// A decimal parsed from text must go back to the server as a genuine decimal128 and match.
    func testDecimal128FilterRoundTripsThroughTheServer() async throws {
        try await withSession { session in
            let page = try await session.runQuery(
                QuerySpec(db: "shop", coll: "orders", projection: ["total": 1], limit: 1)
            )
            let text = BSONBridge.display(try XCTUnwrap(page.docs.first?["total"]))
            let filter = try BSONBridge.parseRelaxed("{ total: NumberDecimal(\"\(text)\") }")
            let matched = try await session.runQuery(
                QuerySpec(db: "shop", coll: "orders", filter: filter, projection: ["total": 1], limit: 1)
            )
            XCTAssertFalse(matched.docs.isEmpty, "NumberDecimal(\"\(text)\") matched nothing")
            XCTAssertEqual(BSONBridge.display(try XCTUnwrap(matched.docs.first?["total"])), text)
        }
    }

    func testMixedTypesRenderWithoutFallbacks() async throws {
        try await withSession { session in
            let page = try await session.runQuery(QuerySpec(db: "playground", coll: "mixed_types", limit: 1))
            let document = try XCTUnwrap(page.docs.first)
            XCTAssertGreaterThan(document.count, 5)
            for pair in document.pairs {
                XCTAssertNotEqual(BSONBridge.typeName(pair.value), "?", "unknown type for '\(pair.key)'")
                XCTAssertFalse(BSONBridge.display(pair.value).isEmpty, "empty rendering for '\(pair.key)'")
            }
        }
    }

    func testCancellationIsHonoured() async throws {
        let session = MongoSession(target: MongoTarget(name: "tests", uri: DevServers.standalone))
        try await session.connect()
        let task = Task {
            try await session.runQuery(
                QuerySpec(db: "shop", coll: "orders", sort: ["total": -1], limit: 5_000, maxTimeMS: 30_000)
            )
        }
        task.cancel()
        do {
            _ = try await task.value
            // Finishing before the cancellation is observed is legitimate; the contract is only
            // that a cancelled task never surfaces anything other than a clean result or error.
        } catch let error as KalkiError {
            XCTAssertTrue([KalkiError.cancelled, .timeout].contains(error), "got \(error)")
        }
        await session.disconnect()
    }

    func testMaxTimeMSSurfacesAsTimeout() async throws {
        try await withSession { session in
            do {
                _ = try await session.aggregate(
                    db: "shop",
                    coll: "orders",
                    pipeline: [
                        ["$group": ["_id": "$customerId", "n": ["$sum": 1] as Document] as Document],
                        ["$sort": ["n": -1] as Document],
                    ],
                    page: PageSpec(skip: 0, limit: 10),
                    maxTimeMS: 1
                )
                // A server fast enough to beat a 1 ms budget is a pass, not a failure.
            } catch let error as KalkiError {
                XCTAssertEqual(error, .timeout, "a maxTimeMS breach must classify as .timeout, got \(error)")
            }
        }
    }
}

// MARK: - Live CONN-5 classification

final class MongoConnectionClassificationTests: XCTestCase {

    private func test(uri: String, timeoutMS: Int = 4_000) async -> TestResult {
        await MongoSession(
            target: MongoTarget(name: "probe", uri: uri, connectTimeoutMS: timeoutMS)
        ).test()
    }

    func testRefusedPortIsNetworkNotTimeout() async {
        let result = await test(uri: DevServers.refused)
        XCTAssertFalse(result.succeeded)
        guard case .network(let message)? = result.error else {
            return XCTFail("expected .network, got \(String(describing: result.error))")
        }
        XCTAssertTrue(message.localizedCaseInsensitiveContains("refused"), message)
    }

    func testUnroutableAddressTimesOutWithinTheBudget() async {
        let result = await test(uri: DevServers.timingOut, timeoutMS: 1_500)
        XCTAssertFalse(result.succeeded)
        XCTAssertEqual(result.error, .timeout)
        XCTAssertLessThan(result.elapsedMS, 6_000, "the connect deadline was not honoured")
    }

    func testUnresolvableHostMentionsResolution() async {
        let result = await test(uri: DevServers.badDNS)
        XCTAssertFalse(result.succeeded)
        guard case .network(let message)? = result.error else {
            return XCTFail("expected .network, got \(String(describing: result.error))")
        }
        XCTAssertTrue(message.localizedCaseInsensitiveContains("resolve"), message)
    }

    func testAuthRequiredWithoutCredentials() async {
        let result = await test(uri: DevServers.authMissingCredentials)
        XCTAssertFalse(result.succeeded)
        switch result.error {
        case .auth, .permissionDenied: break
        default: XCTFail("expected an auth failure, got \(String(describing: result.error))")
        }
    }

    func testWrongPasswordIsAuth() async {
        let result = await test(uri: "mongodb://kalki:wrong-password@127.0.0.1:27021/?authSource=admin")
        XCTAssertFalse(result.succeeded)
        guard case .auth = result.error else {
            return XCTFail("expected .auth, got \(String(describing: result.error))")
        }
    }

    func testCorrectCredentialsSucceed() async {
        let result = await test(uri: DevServers.authRoot)
        XCTAssertTrue(result.succeeded, String(describing: result.error))
        XCTAssertEqual(result.phaseReached, .finished)
        XCTAssertTrue(result.successPillText?.hasPrefix("✓ MongoDB ") ?? false)
    }

    /// The server-side read-only user writing must classify as `.permissionDenied`, distinct from
    /// both `.auth` (credentials) and Kalki's own `.readOnlyProfile` guard.
    func testReaderUserWritingIsPermissionDenied() async throws {
        let session = MongoSession(
            target: MongoTarget(name: "reader", uri: DevServers.authReader, connectTimeoutMS: 5_000)
        )
        try await session.connect()
        do {
            _ = try await session.insert(db: "shop", coll: "orders", documents: [["_id": "kalki-t03-probe"]])
            await session.disconnect()
            XCTFail("the read-only server user was allowed to write")
        } catch let error as KalkiError {
            await session.disconnect()
            guard case .permissionDenied(let message) = error else {
                return XCTFail("expected .permissionDenied, got \(error)")
            }
            XCTAssertFalse(message.isEmpty)
        }
    }

    /// The `reader` user has `read` on `shop` and nothing else. Reads inside that scope must
    /// succeed (the auth instance carries no seed data, so the row count is legitimately zero);
    /// reads outside it must come back as `.permissionDenied`, not as a network or auth failure.
    func testReaderUserReadsInsideItsScopeAndIsDeniedOutside() async throws {
        let session = MongoSession(
            target: MongoTarget(name: "reader", uri: DevServers.authReader, connectTimeoutMS: 5_000)
        )
        try await session.connect()

        let page = try await session.runQuery(QuerySpec(db: "shop", coll: "orders", limit: 3))
        XCTAssertTrue(page.docs.isEmpty, "the auth instance is not seeded")
        XCTAssertGreaterThan(page.executionMS, 0)

        do {
            _ = try await session.runQuery(QuerySpec(db: "config", coll: "settings", limit: 1))
            XCTFail("reader was allowed to read outside its scope")
        } catch let error as KalkiError {
            guard case .permissionDenied(let message) = error else {
                await session.disconnect()
                return XCTFail("expected .permissionDenied, got \(error)")
            }
            XCTAssertFalse(message.isEmpty)
        }
        await session.disconnect()
    }

    func testReplicaSetTopologyIsDetected() async throws {
        let session = MongoSession(target: MongoTarget(name: "rs0", uri: DevServers.replicaSet))
        try await session.connect()
        let info = try await session.serverInfo()
        await session.disconnect()
        XCTAssertEqual(info.topology, .replicaSet)
        XCTAssertEqual(info.setName, "rs0")
        XCTAssertGreaterThanOrEqual(info.members.count, 3)
        XCTAssertNotNil(info.primary)
        XCTAssertTrue(info.summary.contains("rs0"))
    }

    // MARK: - Driver-unsupported authentication mechanisms

    /// The vendored driver's `Authenticate.swift` only performs SCRAM-SHA-1/-256 and MONGODB-CR;
    /// `connect()` used to reach that only through the Test Connection button's own gate, so a
    /// real Connect on a saved X.509/LDAP/Kerberos/AWS-IAM profile either hit MongoKitten's opaque
    /// `unsupportedAuthenticationMechanism` or, worse, connected unauthenticated. `connect()` must
    /// now refuse before any network I/O — proved here by pointing at a black-holed address that
    /// would otherwise take the full connect budget to time out (``testUnroutableAddressTimesOutWithinTheBudget``):
    /// if the mechanism gate did not fire first, this would fail slowly with `.timeout`, not
    /// immediately with `.auth`.
    func testUnsupportedAuthMechanismFailsBeforeAnyNetworkIO() async {
        let session = MongoSession(
            target: MongoTarget(
                name: "x509-over-black-hole",
                uri: DevServers.timingOut + "/?authMechanism=MONGODB-X509",
                connectTimeoutMS: 1_500
            )
        )
        let started = Date()
        do {
            try await session.connect()
            XCTFail("connected with an authentication mechanism the driver cannot perform")
        } catch let error as KalkiError {
            guard case .auth(let message) = error else {
                return XCTFail("expected .auth, got \(error)")
            }
            XCTAssertTrue(message.contains("X.509"), message)
            XCTAssertTrue(message.contains("Nothing was sent to the server"), message)
        } catch {
            XCTFail("unexpected error \(error)")
        }
        // Well under the 1.5 s connect budget: proof the gate fired before any dial was attempted,
        // not that the black hole happened to answer quickly.
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.5)
        await session.disconnect()
    }

    /// Every mechanism the driver cannot perform, named honestly and distinctly — not folded into
    /// one generic "authentication failed".
    func testEveryDriverUnsupportedMechanismIsNamedInTheFailure() async {
        let cases: [(mechanism: String, title: String)] = [
            ("MONGODB-X509", "X.509"),
            ("PLAIN", "LDAP"),
            ("GSSAPI", "Kerberos"),
            ("MONGODB-AWS", "AWS IAM"),
        ]
        for (mechanism, title) in cases {
            let session = MongoSession(
                target: MongoTarget(
                    name: "unsupported-\(mechanism)",
                    uri: "mongodb://127.0.0.1:27099/?authMechanism=\(mechanism)",
                    connectTimeoutMS: 1_500
                )
            )
            do {
                try await session.connect()
                XCTFail("\(mechanism) connected")
            } catch let error as KalkiError {
                guard case .auth(let message) = error else {
                    XCTFail("\(mechanism): expected .auth, got \(error)")
                    continue
                }
                XCTAssertTrue(message.contains(title), "\(mechanism): \(message)")
            } catch {
                XCTFail("\(mechanism): unexpected error \(error)")
            }
            await session.disconnect()
        }
    }

    /// SCRAM (the default) and a bare URI with no `authMechanism` at all must never trip the
    /// gate — this is a regression guard against the check becoming over-eager.
    func testSCRAMAndUnspecifiedMechanismsAreNotFlaggedAsUnsupported() {
        let scram = MongoTarget(name: "scram", uri: "mongodb://u:p@127.0.0.1:27017/?authMechanism=SCRAM-SHA-256")
        let bare = MongoTarget(name: "bare", uri: "mongodb://127.0.0.1:27017/")
        XCTAssertNil(scram.unsupportedAuthMechanism)
        XCTAssertNil(bare.unsupportedAuthMechanism)
    }
}

// MARK: - Session hub (CONN-7)

@MainActor
final class MongoSessionHubTests: XCTestCase {

    func testHubMultiplexesTwoLiveConnections() async throws {
        let hub = SessionHub()
        let dev = MongoTarget(name: "dev", uri: DevServers.standalone)
        let replicaSet = MongoTarget(name: "rs0", uri: DevServers.replicaSet)

        _ = try await hub.connect(dev)
        _ = try await hub.connect(replicaSet)

        XCTAssertEqual(hub.connections.count, 2)
        XCTAssertEqual(hub.connectedCount, 2)
        XCTAssertEqual(hub.activeConnectionID, replicaSet.id)
        XCTAssertEqual(hub.connection(id: dev.id)?.serverInfo?.topology, .standalone)
        XCTAssertEqual(hub.connection(id: replicaSet.id)?.serverInfo?.topology, .replicaSet)

        await hub.close(id: replicaSet.id)
        XCTAssertEqual(hub.connections.count, 1)
        XCTAssertEqual(hub.activeConnectionID, dev.id)

        await hub.closeAll()
        XCTAssertTrue(hub.isEmpty)
        XCTAssertNil(hub.activeConnectionID)
    }

    func testHubReusesOneSessionPerProfile() async {
        let hub = SessionHub()
        let dev = MongoTarget(name: "dev", uri: DevServers.standalone)
        XCTAssertTrue(hub.open(dev) === hub.open(dev))
        XCTAssertEqual(hub.connections.count, 1)
        await hub.closeAll()
    }

    func testHubPublishesClassifiedFailures() async {
        let hub = SessionHub()
        let broken = MongoTarget(name: "broken", uri: DevServers.refused, connectTimeoutMS: 3_000)
        do {
            _ = try await hub.connect(broken)
            XCTFail("connecting to a closed port succeeded")
        } catch let error as KalkiError {
            guard case .network = error else { return XCTFail("got \(error)") }
        } catch {
            XCTFail("got \(error)")
        }
        guard case .error(let published) = hub.state(id: broken.id) else {
            return XCTFail("hub state was \(hub.state(id: broken.id))")
        }
        guard case .network = published else { return XCTFail("hub published \(published)") }
        XCTAssertEqual(hub.connection(id: broken.id)?.redactedURI, DevServers.refused)
        await hub.closeAll()
    }

    /// The T02 → T03 bridge: a real `ConnectionProfile` is a valid connection target.
    func testConnectionProfileBridgesToATarget() throws {
        let profile = ConnectionProfile(
            name: "Local dev",
            uri: try MongoURI(parsing: "mongodb://kalki:secret@127.0.0.1:27021/shop?authSource=admin")
        )
        let target = profile.mongoTarget
        XCTAssertEqual(target.id, profile.id)
        XCTAssertEqual(target.name, "Local dev")
        XCTAssertFalse(target.uri.contains("secret"), "the profile URI must not carry the password")
        XCTAssertFalse(target.isReadOnly)

        var readOnly = profile
        readOnly.isReadOnly = true
        readOnly.environment = .prod
        XCTAssertTrue(readOnly.mongoTarget.isReadOnly)
        XCTAssertTrue(readOnly.mongoTarget.isProduction)
    }
}

// MARK: - The self-test suite

/// Runs the exact `SelfTestCase` list that `swift run Kalki --selftest mongo` runs, so the
/// end-to-end evidence exists even before the integrator wires `MongoSelfTests.cases` into
/// `Registry.selfTests`.
final class MongoSelfTestSuiteTests: XCTestCase {

    func testMongoSelfTestAreaPasses() async {
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            MongoSelfTests.cases,
            area: MongoSelfTests.area,
            emit: { line in lines.append(line); print(line); fflush(stdout) }
        )
        XCTAssertGreaterThan(report.total, 0, "the mongo area registered no cases")
        XCTAssertTrue(report.allPassed, lines.joined(separator: "\n"))
    }
}
