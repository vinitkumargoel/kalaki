import Foundation
import MongoKitten
import XCTest

@testable import KalakiKit

// MARK: - CSV reading (IMPEX-2)

final class CSVRecordParserTests: XCTestCase {

    private func records(_ text: String, delimiter: Character = ",", chunks: Int = 1) -> [[String]] {
        let parser = CSVRecordParser(delimiter: delimiter)
        var out: [[String]] = []
        let characters = Array(text)
        let size = max(1, characters.count / max(1, chunks))
        var index = 0
        while index < characters.count {
            let end = min(index + size, characters.count)
            parser.consume(String(characters[index ..< end])) { out.append($0) }
            index = end
        }
        parser.finish { out.append($0) }
        return out
    }

    func testPlainRows() {
        XCTAssertEqual(records("a,b\n1,2\n"), [["a", "b"], ["1", "2"]])
    }

    func testQuotedFieldKeepsDelimiterAndNewline() {
        let parsed = records("name,note\n\"Ridley, Ann\",\"line one\nline two\"\n")
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[1], ["Ridley, Ann", "line one\nline two"])
    }

    func testDoubledQuoteIsALiteralQuote() {
        XCTAssertEqual(records("a\n\"say \"\"hi\"\"\"\n"), [["a"], ["say \"hi\""]])
    }

    func testCarriageReturnsAreNotACell() {
        XCTAssertEqual(records("a,b\r\n1,2\r\n"), [["a", "b"], ["1", "2"]])
    }

    func testARowSurvivesBeingSplitAcrossChunks() {
        let text = "name,note\n\"Ridley, Ann\",\"line one\nline two\"\n1,2\n"
        for chunkCount in [1, 2, 3, 5, 11, 40] {
            XCTAssertEqual(
                records(text, chunks: chunkCount),
                [["name", "note"], ["Ridley, Ann", "line one\nline two"], ["1", "2"]],
                "splitting into \(chunkCount) chunks changed the result"
            )
        }
    }

    func testFinalRowWithoutTrailingNewlineIsEmitted() {
        XCTAssertEqual(records("a,b\n1,2"), [["a", "b"], ["1", "2"]])
    }

    func testAlternateDelimiters() {
        XCTAssertEqual(records("a;b\n1;2\n", delimiter: ";"), [["a", "b"], ["1", "2"]])
        XCTAssertEqual(records("a\tb\n1\t2\n", delimiter: "\t"), [["a", "b"], ["1", "2"]])
    }

    func testDelimiterDetectionPicksTheDenserSeparator() {
        XCTAssertEqual(CSVDelimiter.detect(in: "a;b;c;d"), .semicolon)
        XCTAssertEqual(CSVDelimiter.detect(in: "a,b,c,d"), .comma)
        XCTAssertEqual(CSVDelimiter.detect(in: "a\tb\tc"), .tab)
        XCTAssertEqual(CSVDelimiter.detect(in: "a|b|c"), .pipe)
        // Nothing separates anything: fall back to the most common convention.
        XCTAssertEqual(CSVDelimiter.detect(in: "single"), .comma)
    }
}

final class CSVWritingTests: XCTestCase {

    func testEscapingOnlyQuotesWhenItHasTo() {
        XCTAssertEqual(CSVLine.escape("plain", delimiter: ","), "plain")
        XCTAssertEqual(CSVLine.escape("has,comma", delimiter: ","), "\"has,comma\"")
        XCTAssertEqual(CSVLine.escape("has\"quote", delimiter: ","), "\"has\"\"quote\"")
        XCTAssertEqual(CSVLine.escape("has\nnewline", delimiter: ","), "\"has\nnewline\"")
        XCTAssertEqual(CSVLine.escape("plain,x", delimiter: ";"), "plain,x")
    }

    func testJoinAndSplitAreInverses() {
        let values = ["plain", "has,comma", "has\"quote", "has\nnewline", ""]
        let line = CSVLine.join(values, delimiter: ",")
        XCTAssertEqual(CSVLine.split(line, delimiter: ","), values)
    }
}

final class CSVValueCodingTests: XCTestCase {

    func testEmptyCellsBecomeAbsentFields() throws {
        XCTAssertNil(try CSVValueCoding.value(for: "", type: .auto, dateFormat: ""))
        XCTAssertNil(try CSVValueCoding.value(for: "   ", type: .string, dateFormat: ""))
    }

    func testAutomaticInference() throws {
        XCTAssertEqual(try CSVValueCoding.value(for: "true", type: .auto, dateFormat: "") as? Bool, true)
        XCTAssertEqual(try CSVValueCoding.value(for: "42", type: .auto, dateFormat: "") as? Int32, 42)
        XCTAssertEqual(try CSVValueCoding.value(for: "4.5", type: .auto, dateFormat: "") as? Double, 4.5)
        XCTAssertEqual(try CSVValueCoding.value(for: "hello", type: .auto, dateFormat: "") as? String, "hello")
        XCTAssertTrue(try CSVValueCoding.value(for: "null", type: .auto, dateFormat: "") is Null)
    }

    func testIntegersNarrowToInt32WhenTheyFit() throws {
        XCTAssertEqual(try CSVValueCoding.value(for: "7", type: .int, dateFormat: "") as? Int32, 7)
        XCTAssertEqual(
            try CSVValueCoding.value(for: "9000000000", type: .int, dateFormat: "") as? Int,
            9_000_000_000
        )
    }

    func testTypedFailuresNameTheColumn() {
        XCTAssertThrowsError(try CSVValueCoding.value(for: "n/a", type: .int, dateFormat: "", column: "qty")) { error in
            let description = String(describing: error)
            XCTAssertTrue(description.contains("qty"), description)
            XCTAssertTrue(description.contains("n/a"), description)
        }
        XCTAssertThrowsError(try CSVValueCoding.value(for: "maybe", type: .bool, dateFormat: "", column: "paid"))
        XCTAssertThrowsError(try CSVValueCoding.value(for: "zzz", type: .objectId, dateFormat: "", column: "id"))
        XCTAssertThrowsError(try CSVValueCoding.value(for: "later", type: .date, dateFormat: "", column: "when"))
    }

    func testBooleanSpellings() throws {
        for text in ["true", "T", "yes", "Y", "1"] {
            XCTAssertEqual(try CSVValueCoding.value(for: text, type: .bool, dateFormat: "") as? Bool, true, text)
        }
        for text in ["false", "f", "NO", "n", "0"] {
            XCTAssertEqual(try CSVValueCoding.value(for: text, type: .bool, dateFormat: "") as? Bool, false, text)
        }
    }

    func testISO8601DatesParseWithoutAFormat() throws {
        let value = try CSVValueCoding.value(for: "2024-05-18T04:00:00Z", type: .date, dateFormat: "")
        let date = try XCTUnwrap(value as? Date)
        XCTAssertEqual(date.timeIntervalSince1970, 1_716_004_800, accuracy: 1)
    }

    func testExplicitDateFormatIsHonoured() throws {
        let value = try CSVValueCoding.value(for: "18/05/2024", type: .date, dateFormat: "dd/MM/yyyy")
        let date = try XCTUnwrap(value as? Date)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        XCTAssertEqual(calendar.component(.year, from: date), 2024)
        XCTAssertEqual(calendar.component(.month, from: date), 5)
        XCTAssertEqual(calendar.component(.day, from: date), 18)
    }

    func testDecimalsKeepTheirTrailingZeros() throws {
        let value = try XCTUnwrap(try CSVValueCoding.value(for: "249.50", type: .decimal, dateFormat: ""))
        let text = BSONBridge.extendedJSON(value: value, flavor: .canonical, pretty: false)
        XCTAssertTrue(text.contains("$numberDecimal"), text)
        XCTAssertTrue(text.contains("249.50"), text)
    }

    func testTypeGuessingFromSamples() {
        XCTAssertEqual(CSVValueCoding.guessType(samples: ["1", "2", "3"]), .int)
        XCTAssertEqual(CSVValueCoding.guessType(samples: ["true", "false"]), .bool)
        XCTAssertEqual(CSVValueCoding.guessType(samples: ["2024-05-18T04:00:00Z"]), .date)
        XCTAssertEqual(CSVValueCoding.guessType(samples: ["68a1f0c2b41d9e2f3b9e4d1a"]), .objectId)
        XCTAssertEqual(CSVValueCoding.guessType(samples: ["a", "b"]), .string)
        XCTAssertEqual(CSVValueCoding.guessType(samples: []), .auto)
    }

    func testFieldNamesFallBackWhenTheHeaderIsBlank() {
        XCTAssertEqual(CSVValueCoding.fieldName(forHeader: "  total ", index: 2), "total")
        XCTAssertEqual(CSVValueCoding.fieldName(forHeader: "", index: 2), "field3")
    }
}

final class CSVRowBuilderTests: XCTestCase {

    private let mappings = [
        CSVColumnMapping(column: "id", field: "_id", type: .objectId),
        CSVColumnMapping(column: "city", field: "customer.address.city", type: .string),
        CSVColumnMapping(column: "qty", field: "qty", type: .int),
    ]

    func testDotPathsBecomeSubdocuments() throws {
        let document = try CSVRowBuilder.document(
            from: ["68a1f0c2b41d9e2f3b9e4d1a", "Nairobi", "3"],
            mappings: mappings,
            headerCount: 3
        )
        XCTAssertEqual((document["_id"] as? ObjectId)?.hexString, "68a1f0c2b41d9e2f3b9e4d1a")
        let customer = try XCTUnwrap(document["customer"] as? BSONDocument)
        let address = try XCTUnwrap(customer["address"] as? BSONDocument)
        XCTAssertEqual(address["city"] as? String, "Nairobi")
        XCTAssertEqual(document["qty"] as? Int32, 3)
    }

    func testSkippedColumnsAreNotWritten() throws {
        var skipping = mappings
        skipping[2].isSkipped = true
        let document = try CSVRowBuilder.document(
            from: ["68a1f0c2b41d9e2f3b9e4d1a", "Nairobi", "3"],
            mappings: skipping,
            headerCount: 3
        )
        XCTAssertNil(document["qty"])
    }

    func testShortRowsSimplyOmitTheMissingFields() throws {
        let document = try CSVRowBuilder.document(from: ["68a1f0c2b41d9e2f3b9e4d1a"], mappings: mappings, headerCount: 3)
        XCTAssertNotNil(document["_id"])
        XCTAssertNil(document["customer"])
    }

    func testRaggedRowsAreReported() {
        XCTAssertThrowsError(
            try CSVRowBuilder.document(from: ["a", "b", "c", "d"], mappings: mappings, headerCount: 3)
        ) { error in
            XCTAssertTrue(String(describing: error).contains("ragged"), String(describing: error))
        }
    }

    func testSettingTheSamePathTwiceKeepsSiblings() {
        var document = BSONDocument()
        CSVRowBuilder.set(&document, path: "a.b", value: Int32(1))
        CSVRowBuilder.set(&document, path: "a.c", value: Int32(2))
        let nested = document["a"] as? BSONDocument
        XCTAssertEqual(nested?["b"] as? Int32, 1)
        XCTAssertEqual(nested?["c"] as? Int32, 2)
    }
}

// MARK: - JSON scanning (IMPEX-3)

final class JSONDocumentScannerTests: XCTestCase {

    private func scan(_ text: String, chunks: Int = 1) -> [JSONStreamElement] {
        let scanner = JSONDocumentScanner()
        var out: [JSONStreamElement] = []
        let characters = Array(text)
        let size = max(1, characters.count / max(1, chunks))
        var index = 0
        while index < characters.count {
            let end = min(index + size, characters.count)
            scanner.consume(String(characters[index ..< end])) { out.append($0) }
            index = end
        }
        scanner.finish { out.append($0) }
        return out
    }

    private func documents(_ elements: [JSONStreamElement]) -> [String] {
        elements.compactMap { element in
            if case .document(let text, _) = element { return text }
            return nil
        }
    }

    func testNDJSONYieldsOneDocumentPerLine() {
        let elements = scan("{\"a\":1}\n{\"b\":2}\n{\"c\":3}\n")
        XCTAssertEqual(documents(elements), ["{\"a\":1}", "{\"b\":2}", "{\"c\":3}"])
    }

    func testJSONArrayYieldsItsElements() {
        let elements = scan("[{\"a\":1},\n {\"b\":2}\n]")
        XCTAssertEqual(documents(elements).count, 2)
    }

    func testNestingAndStringsDoNotSplitADocument() {
        let text = "{\"a\":{\"b\":[1,2,{\"c\":\"}\"}]},\"d\":\"a,b\"}\n"
        XCTAssertEqual(documents(scan(text)).count, 1)
    }

    func testEscapedQuotesInsideStrings() {
        XCTAssertEqual(documents(scan("{\"a\":\"say \\\"hi\\\"\"}\n")).count, 1)
    }

    func testDocumentsSurviveChunkBoundaries() {
        let text = "[{\"a\":1,\"s\":\"x,y\"},{\"b\":{\"c\":2}},{\"d\":[1,2,3]}]"
        for chunkCount in [1, 2, 3, 7, 19, 60] {
            XCTAssertEqual(
                documents(scan(text, chunks: chunkCount)).count,
                3,
                "splitting into \(chunkCount) chunks lost a document"
            )
        }
    }

    func testStrayTextIsReportedRatherThanDropped() {
        let elements = scan("{\"a\":1}\nnot json\n{\"b\":2}\n")
        XCTAssertEqual(documents(elements).count, 2)
        let failures = elements.compactMap { element -> String? in
            if case .failure(let message, _, _) = element { return message }
            return nil
        }
        XCTAssertEqual(failures.count, 1)
    }

    func testLineNumbersPointAtTheRightRow() {
        let elements = scan("{\"a\":1}\n{\"b\":2}\n{\"c\":3}\n")
        let lines = elements.compactMap { element -> Int? in
            if case .document(_, let line) = element { return line }
            return nil
        }
        XCTAssertEqual(lines, [1, 2, 3])
    }

    func testExcerptsAreBounded() {
        let long = String(repeating: "x", count: 5_000)
        XCTAssertLessThanOrEqual(JSONDocumentScanner.excerpt(long).count, 170)
    }
}

// MARK: - Streaming IO (IMPEX-3)

final class ImportExportIOTests: XCTestCase {

    private func temporaryFile(_ text: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-t24-test-\(UUID().uuidString).txt")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testSinkWritesAndReportsBytes() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-t24-sink-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        let sink = try ExportFileSink(url: url)
        try sink.write("hello ")
        try sink.write("world")
        try sink.close()
        XCTAssertEqual(sink.bytesWritten, 11)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "hello world")
    }

    func testDiscardRemovesThePartialFile() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-t24-discard-\(UUID().uuidString).json")
        let sink = try ExportFileSink(url: url)
        try sink.write("partial")
        try sink.flush()
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        sink.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testReaderRecoversEveryLineAcrossChunks() throws {
        var text = ""
        for index in 0 ..< 20_000 {
            text += "line \(index) \(String(repeating: "z", count: 40))\n"
        }
        let url = try temporaryFile(text)
        defer { try? FileManager.default.removeItem(at: url) }

        let reader = try ChunkedTextReader(url: url)
        defer { reader.close() }
        var assembled = ""
        var chunks = 0
        while let chunk = try reader.next() {
            chunks += 1
            XCTAssertLessThanOrEqual(chunk.utf8.count, ChunkedTextReader.chunkSize + 4)
            assembled += chunk
        }
        XCTAssertGreaterThan(chunks, 1, "a 1 MB file must arrive in more than one chunk")
        XCTAssertEqual(assembled, text)
        XCTAssertEqual(reader.bytesRead, reader.totalBytes)
    }

    func testMultiByteCharactersAreNotSplitAcrossChunks() throws {
        // A chunk boundary that lands mid-character must be held back, not mangled.
        let unit = "sørensen — 日本語 🇸🇪\n"
        let text = String(repeating: unit, count: 40_000)
        let url = try temporaryFile(text)
        defer { try? FileManager.default.removeItem(at: url) }

        let reader = try ChunkedTextReader(url: url)
        defer { reader.close() }
        var assembled = ""
        while let chunk = try reader.next() {
            XCTAssertFalse(chunk.contains("\u{FFFD}"), "a chunk contained a replacement character")
            assembled += chunk
        }
        XCTAssertEqual(assembled, text)
    }

    func testIncompleteSuffixLengthCountsTrailingContinuationBytes() {
        // "é" is 0xC3 0xA9 — one byte alone is incomplete.
        XCTAssertEqual(ChunkedTextReader.incompleteSuffixLength([0x61, 0xC3]), 1)
        XCTAssertEqual(ChunkedTextReader.incompleteSuffixLength([0x61, 0xC3, 0xA9]), 0)
        // "日" is 0xE6 0x97 0xA5.
        XCTAssertEqual(ChunkedTextReader.incompleteSuffixLength([0xE6, 0x97]), 2)
        XCTAssertEqual(ChunkedTextReader.incompleteSuffixLength([0xE6, 0x97, 0xA5]), 0)
        XCTAssertEqual(ChunkedTextReader.incompleteSuffixLength([]), 0)
        XCTAssertEqual(ChunkedTextReader.incompleteSuffixLength([0x61, 0x62]), 0)
    }

    func testHeadReadsOnlyThePrefix() throws {
        let url = try temporaryFile(String(repeating: "a", count: 200_000))
        defer { try? FileManager.default.removeItem(at: url) }
        let head = try ChunkedTextReader.head(of: url, limit: 1_000)
        XCTAssertEqual(head.count, 1_000)
    }
}

final class BSONFlattenTests: XCTestCase {

    private func sample() -> BSONDocument {
        var document = BSONDocument()
        document["_id"] = ObjectId("68a1f0c2b41d9e2f3b9e4d1a")
        document["status"] = "pending"
        document["customer"] = [
            "name": "Ann Ridley",
            "address": ["city": "Nairobi", "country": "KE"] as BSONDocument,
        ] as BSONDocument
        document["items"] = BSONDocument.array([
            ["sku": "MG-114", "qty": Int32(2)] as BSONDocument
        ])
        document["placedAt"] = Date(timeIntervalSince1970: 1_716_000_000)
        return document
    }

    func testLeafPathsFlattenDocumentsButNotArrays() {
        let paths = BSONFlatten.leafPaths(of: sample())
        XCTAssertEqual(
            paths,
            ["_id", "status", "customer.name", "customer.address.city", "customer.address.country", "items", "placedAt"]
        )
    }

    func testUnionKeepsFirstSeenOrderAndAddsNewPaths() {
        var second = BSONDocument()
        second["_id"] = ObjectId()
        second["coupon"] = "LOYAL20"
        let paths = BSONFlatten.unionOfLeafPaths([sample(), second])
        XCTAssertEqual(paths.first, "_id")
        XCTAssertTrue(paths.contains("coupon"))
        XCTAssertEqual(Set(paths).count, paths.count, "no duplicates")
    }

    func testValueLookupWalksDotPaths() {
        XCTAssertEqual(BSONFlatten.value(at: "customer.address.city", in: sample()) as? String, "Nairobi")
        XCTAssertNil(BSONFlatten.value(at: "customer.address.zip", in: sample()))
        XCTAssertNil(BSONFlatten.value(at: "nope", in: sample()))
    }

    func testCSVTextRendersScalarsPlainlyAndStructuresAsJSON() {
        XCTAssertEqual(BSONFlatten.csvText(for: "pending", flavor: .relaxed), "pending")
        XCTAssertEqual(BSONFlatten.csvText(for: nil, flavor: .relaxed), "")
        XCTAssertEqual(
            BSONFlatten.csvText(for: ObjectId("68a1f0c2b41d9e2f3b9e4d1a"), flavor: .relaxed),
            "68a1f0c2b41d9e2f3b9e4d1a"
        )
        let array = BSONFlatten.csvText(
            for: BSONDocument.array([Int32(1), Int32(2)]),
            flavor: .relaxed
        )
        XCTAssertTrue(array.hasPrefix("["), array)
    }
}

// MARK: - Paging (IMPEX-3)

final class ExportPagingTests: XCTestCase {

    func testKeysetFilterWithNoCursorIsJustTheBaseFilter() {
        let filter = ExportDocumentStream.keysetFilter(base: ["status": "pending"], after: nil)
        XCTAssertEqual(filter["status"] as? String, "pending")
        XCTAssertNil(filter["$and"])
    }

    func testKeysetFilterAdvancesPastTheLastID() throws {
        let last = ObjectId("68a1f0c2b41d9e2f3b9e4d1a")
        let filter = ExportDocumentStream.keysetFilter(base: nil, after: last)
        // ObjectId is not the last BSON type, so the filter must also allow later types.
        let alternatives = try XCTUnwrap(filter["$or"] as? BSONDocument)
        XCTAssertEqual(alternatives.count, 2)
    }

    func testKeysetFilterCombinesWithTheUsersFilter() throws {
        let filter = ExportDocumentStream.keysetFilter(base: ["status": "pending"], after: Int32(4))
        let clauses = try XCTUnwrap(filter["$and"] as? BSONDocument)
        XCTAssertEqual(clauses.count, 2)
    }

    func testMaxKeyHasNoLaterTypes() {
        XCTAssertTrue(BSONSortOrder.typeAliasesAfter(MaxKey()).isEmpty)
    }

    func testTypeRankFollowsTheBSONComparisonOrder() {
        XCTAssertLessThan(BSONSortOrder.rank(of: MinKey()), BSONSortOrder.rank(of: Int32(1)))
        XCTAssertLessThan(BSONSortOrder.rank(of: Int32(1)), BSONSortOrder.rank(of: "text"))
        XCTAssertLessThan(BSONSortOrder.rank(of: "text"), BSONSortOrder.rank(of: ObjectId()))
        XCTAssertLessThan(BSONSortOrder.rank(of: ObjectId()), BSONSortOrder.rank(of: Date()))
        XCTAssertLessThan(BSONSortOrder.rank(of: Date()), BSONSortOrder.rank(of: MaxKey()))
        // Numeric types share one bracket, so none of them "sorts after" the others.
        XCTAssertEqual(BSONSortOrder.rank(of: Int32(1)), BSONSortOrder.rank(of: 1.5))
    }

    func testTypeAliasesAfterAStringDoNotIncludeNumbers() {
        let aliases = BSONSortOrder.typeAliasesAfter("text")
        XCTAssertFalse(aliases.contains("int"))
        XCTAssertTrue(aliases.contains("objectId"))
    }
}

// MARK: - Value types

final class ImportExportTypeTests: XCTestCase {

    func testFormatDetectionPrefersTheContent() {
        XCTAssertEqual(ImportFormat.detect(fileExtension: "csv", firstBytes: "a,b,c"), .csv)
        XCTAssertEqual(ImportFormat.detect(fileExtension: "json", firstBytes: "[{\"a\":1}]"), .jsonArray)
        XCTAssertEqual(ImportFormat.detect(fileExtension: "json", firstBytes: "{\"a\":1}\n{\"b\":2}"), .ndjson)
        XCTAssertEqual(ImportFormat.detect(fileExtension: "ndjson", firstBytes: "{\"a\":1}"), .ndjson)
        XCTAssertEqual(ImportFormat.detect(fileExtension: "txt", firstBytes: "\u{FEFF}  [ {\"a\":1} ]"), .jsonArray)
    }

    func testProgressFractionIsOnlyKnownWithATotal() {
        XCTAssertNil(TransferProgress(processed: 10, total: nil).fraction)
        XCTAssertEqual(TransferProgress(processed: 25, total: 100).fraction ?? 0, 0.25, accuracy: 0.0001)
        // A total the run overshoots must not draw past the end of the bar.
        XCTAssertEqual(TransferProgress(processed: 150, total: 100).fraction ?? 0, 1.0, accuracy: 0.0001)
        XCTAssertNil(TransferProgress(processed: 5, total: 0).fraction)
    }

    func testProgressTextSaysWhatIsKnown() {
        XCTAssertTrue(TransferProgress(processed: 1_500, total: 3_000).countText.contains("3,000"))
        XCTAssertFalse(TransferProgress(processed: 1_500, total: nil).countText.contains("of"))
        XCTAssertNil(TransferProgress(processed: 10, total: nil, bytes: 0, elapsed: 0).rateText)
        XCTAssertNotNil(TransferProgress(processed: 10, total: nil, bytes: 0, elapsed: 2).rateText)
    }

    func testSummaryHeadlineCountsEveryOutcome() {
        let summary = ImportSummary(inserted: 10, upserted: 3, failed: 2, rowsRead: 15)
        XCTAssertTrue(summary.headline.contains("10"))
        XCTAssertTrue(summary.headline.contains("3"))
        XCTAssertTrue(summary.headline.contains("2"))
        XCTAssertEqual(summary.succeeded, 13)
    }

    func testErrorReportIsValidJSONAndNamesEveryRow() throws {
        let summary = ImportSummary(
            inserted: 1,
            failed: 2,
            rowsRead: 3,
            errors: [
                ImportRowError(row: 2, message: "bad \"quote\"", excerpt: "a,b"),
                ImportRowError(row: 3, message: "ragged row", excerpt: "c,d,e"),
            ]
        )
        let text = summary.errorReportJSON(
            source: URL(fileURLWithPath: "/tmp/orders.csv"),
            namespace: "shop.orders"
        )
        let parsed = try BSONBridge.parseRelaxed(text)
        XCTAssertEqual(parsed["namespace"] as? String, "shop.orders")
        let rows = try XCTUnwrap(parsed["errors"] as? BSONDocument)
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(text.contains("bad \\\"quote\\\""), "quotes inside a message must be escaped: \(text)")
    }

    func testJSONQuotingEscapesControlCharacters() {
        XCTAssertEqual(JSONText.quote("a\"b"), "\"a\\\"b\"")
        XCTAssertEqual(JSONText.quote("a\nb"), "\"a\\nb\"")
        XCTAssertEqual(JSONText.quote("a\\b"), "\"a\\\\b\"")
        XCTAssertEqual(JSONText.quote("a\tb"), "\"a\\tb\"")
    }

    func testIncludedPathsFollowTheUsersOrder() {
        var options = CSVExportOptions()
        options.fields = [
            CSVExportField(path: "b"),
            CSVExportField(path: "a", isIncluded: false),
            CSVExportField(path: "c"),
        ]
        XCTAssertEqual(options.includedPaths, ["b", "c"])
    }

    func testBSONIdentityIsTypeAware() {
        XCTAssertEqual(BSONIdentity(Int32(1)), BSONIdentity(Int32(1)))
        XCTAssertNotEqual(BSONIdentity(Int32(1)), BSONIdentity("1"))
        let objectId = ObjectId()
        XCTAssertEqual(BSONIdentity(objectId), BSONIdentity(objectId))
    }
}

// MARK: - Writers

final class ExportWriterTests: XCTestCase {

    private func render(_ options: ExportOptions, _ batches: [[BSONDocument]]) throws -> String {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-t24-writer-\(UUID().uuidString).out")
        defer { try? FileManager.default.removeItem(at: url) }
        let sink = try ExportFileSink(url: url)
        let writer = ExportEngine.makeWriter(options)
        try writer.begin(sink: sink)
        for batch in batches { try writer.write(batch, sink: sink) }
        try writer.end(sink: sink)
        try sink.close()
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func documents() -> [BSONDocument] {
        var first = BSONDocument()
        first["_id"] = Int32(1)
        first["name"] = "Ann, Ridley"
        var second = BSONDocument()
        second["_id"] = Int32(2)
        second["name"] = "Bo"
        second["nested"] = ["city": "Lisbon"] as BSONDocument
        return [first, second]
    }

    func testJSONArrayPutsCommasBetweenBatchesNotAfterTheLast() throws {
        var options = ExportOptions()
        options.format = .jsonArray
        options.isPretty = false
        let text = try render(options, [[documents()[0]], [documents()[1]]])
        XCTAssertTrue(text.hasPrefix("["), text)
        XCTAssertFalse(text.contains(",]"), "trailing comma before the closing bracket: \(text)")
        let parsed = try BSONBridge.parseRelaxedPipeline(text)
        XCTAssertEqual(parsed.count, 2)
    }

    func testEmptyExportStillWritesAValidArray() throws {
        var options = ExportOptions()
        options.format = .jsonArray
        options.isPretty = false
        let text = try render(options, [])
        XCTAssertEqual(text.trimmingCharacters(in: .whitespacesAndNewlines), "[]")
    }

    func testNDJSONWritesOneLinePerDocumentAndNoBlankLines() throws {
        var options = ExportOptions()
        options.format = .ndjson
        let text = try render(options, [documents()])
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertEqual(lines.filter { !$0.isEmpty }.count, 2)
        XCTAssertTrue(text.hasSuffix("\n"))
    }

    func testCSVWritesTheHeaderOnceAndEscapesCells() throws {
        var options = ExportOptions()
        options.format = .csv
        options.csv.fields = [CSVExportField(path: "_id"), CSVExportField(path: "name"), CSVExportField(path: "nested.city")]
        let text = try render(options, [[documents()[0]], [documents()[1]]])
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0], "_id,name,nested.city")
        XCTAssertEqual(CSVLine.split(lines[1], delimiter: ","), ["1", "Ann, Ridley", ""])
        XCTAssertEqual(CSVLine.split(lines[2], delimiter: ","), ["2", "Bo", "Lisbon"])
    }

    func testCSVCanSkipTheHeaderRow() throws {
        var options = ExportOptions()
        options.format = .csv
        options.csv.writesHeaderRow = false
        options.csv.fields = [CSVExportField(path: "_id")]
        let text = try render(options, [documents()])
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        XCTAssertEqual(lines.count, 2)
        XCTAssertEqual(String(lines[0]), "1")
    }

    func testExcludedColumnsAreNotWritten() throws {
        var options = ExportOptions()
        options.format = .csv
        options.csv.fields = [
            CSVExportField(path: "_id"),
            CSVExportField(path: "name", isIncluded: false),
        ]
        let text = try render(options, [documents()])
        XCTAssertFalse(text.contains("name"), text)
        XCTAssertFalse(text.contains("Ridley"), text)
    }
}

// MARK: - View models

@MainActor
final class ExportModelTests: XCTestCase {

    func testTheTabsPageLimitNeverCapsTheExport() {
        let model = ImportExportFixtures.exportModel()
        model.options.scope = .queryResults
        model.options.batchSize = 750
        XCTAssertEqual(model.effectiveQuery.skip, 0)
        XCTAssertEqual(model.effectiveQuery.limit, 750)
        XCTAssertEqual(model.effectiveQuery.filter?["status"] as? String, "pending")
    }

    func testWholeCollectionScopeDropsTheTabsFilter() {
        let model = ImportExportFixtures.exportModel()
        model.options.scope = .wholeCollection
        XCTAssertNil(model.effectiveQuery.filter)
    }

    func testQueryResultsScopeIsOnlyOfferedWithATab() {
        XCTAssertTrue(ImportExportFixtures.exportModel(withActiveQuery: true).canExportQueryResults)
        let orphan = ImportExportFixtures.exportModel(withActiveQuery: false)
        XCTAssertFalse(orphan.canExportQueryResults)
        orphan.options.scope = .queryResults
        XCTAssertNotNil(orphan.blockingReason)
        XCTAssertFalse(orphan.canStart)
    }

    func testCSVNeedsAtLeastOneColumn() {
        let model = ImportExportFixtures.exportConfiguringCSV()
        XCTAssertTrue(model.canStart)
        model.setAllFields(included: false)
        XCTAssertEqual(model.blockingReason, "Pick at least one CSV column.")
        model.setAllFields(included: true)
        XCTAssertTrue(model.canStart)
    }

    func testFieldReordering() {
        let model = ImportExportFixtures.exportConfiguringCSV()
        let first = model.options.csv.fields[0].path
        let second = model.options.csv.fields[1].path
        model.moveField(second, by: -1)
        XCTAssertEqual(model.options.csv.fields[0].path, second)
        XCTAssertEqual(model.options.csv.fields[1].path, first)
        // Moving past the ends does nothing rather than crashing.
        model.moveField(second, by: -1)
        XCTAssertEqual(model.options.csv.fields[0].path, second)
        model.moveField("not-a-field", by: 1)
    }

    func testSuggestedFileNameFollowsTheFormat() {
        let model = ImportExportFixtures.exportModel()
        model.options.format = .jsonArray
        XCTAssertTrue(model.suggestedFileName.hasPrefix("shop.orders-"))
        XCTAssertTrue(model.suggestedFileName.hasSuffix(".json"))
        model.options.format = .ndjson
        XCTAssertTrue(model.suggestedFileName.hasSuffix(".ndjson"))
        model.options.format = .csv
        XCTAssertTrue(model.suggestedFileName.hasSuffix(".csv"))
    }

    func testScopeSummaryDescribesTheRealQuery() {
        let model = ImportExportFixtures.exportModel()
        model.options.scope = .queryResults
        let summary = model.scopeSummary
        XCTAssertTrue(summary.contains("status"), summary)
        XCTAssertTrue(summary.contains("page limit is ignored"), summary)
    }

    func testARunningExportCannotBeStartedAgain() {
        let model = ImportExportFixtures.exportRunning()
        XCTAssertFalse(model.canStart)
        XCTAssertEqual(model.blockingReason, "An export is already running.")
    }
}

@MainActor
final class ImportModelTests: XCTestCase {

    private func temporaryFile(_ text: String, extension ext: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-t24-model-\(UUID().uuidString).\(ext)")
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func testLoadingACSVBuildsAHeaderAPreviewAndMappings() throws {
        let url = try temporaryFile(
            """
            id,total,paid
            68a1f0c2b41d9e2f3b9e4d1a,249.50,true
            68a1f0c2b41d9e2f3b9e4d1b,88.00,false
            """,
            extension: "csv"
        )
        defer { try? FileManager.default.removeItem(at: url) }

        let model = ImportExportFixtures.importModel()
        model.load(url: url)

        XCTAssertNil(model.fileError)
        XCTAssertEqual(model.options.format, .csv)
        XCTAssertEqual(model.headerRow, ["id", "total", "paid"])
        XCTAssertEqual(model.previewRecords.count, 2)
        XCTAssertEqual(model.options.mappings.map(\.field), ["id", "total", "paid"])
        XCTAssertEqual(model.options.mappings.map(\.type), [.objectId, .double, .bool])
        XCTAssertGreaterThan(model.fileSizeBytes, 0)
    }

    func testLoadingNDJSONShowsRawRowsAndNoMappings() throws {
        let url = try temporaryFile("{\"a\":1}\n{\"a\":2}\n", extension: "ndjson")
        defer { try? FileManager.default.removeItem(at: url) }

        let model = ImportExportFixtures.importModel()
        model.load(url: url)
        XCTAssertEqual(model.options.format, .ndjson)
        XCTAssertEqual(model.previewRows.count, 2)
        XCTAssertTrue(model.options.mappings.isEmpty)
        XCTAssertNil(model.mappingIssue)
    }

    func testAnEmptyFileIsRefusedWithAReadableReason() throws {
        let url = try temporaryFile("   \n\n", extension: "json")
        defer { try? FileManager.default.removeItem(at: url) }

        let model = ImportExportFixtures.importModel()
        model.load(url: url)
        XCTAssertNotNil(model.fileError)
        XCTAssertNil(model.fileURL)
        XCTAssertNotNil(model.nextBlockingReason)
    }

    func testPreviewIsCappedAtTwentyRows() throws {
        var text = "a\n"
        for index in 0 ..< 500 { text += "\(index)\n" }
        let url = try temporaryFile(text, extension: "csv")
        defer { try? FileManager.default.removeItem(at: url) }

        let model = ImportExportFixtures.importModel()
        model.load(url: url)
        XCTAssertEqual(model.previewRecords.count, ImportModel.previewRowLimit)
    }

    func testDuplicateFieldNamesBlockTheMappingStep() {
        let model = ImportExportFixtures.importMappingCSV()
        XCTAssertNil(model.mappingIssue)
        model.setField("status", forColumn: "total")
        XCTAssertTrue(model.mappingIssue?.contains("status") == true, model.mappingIssue ?? "nil")
        XCTAssertFalse(model.canGoNext)
    }

    func testBlankFieldNamesBlockTheMappingStep() {
        let model = ImportExportFixtures.importMappingCSV()
        model.setField("   ", forColumn: "status")
        XCTAssertEqual(model.mappingIssue, "Every included column needs a field name.")
    }

    func testSkippingEveryColumnBlocksTheMappingStep() {
        let model = ImportExportFixtures.importMappingCSV()
        for mapping in model.options.mappings { model.toggleSkip(column: mapping.column) }
        XCTAssertEqual(model.mappingIssue, "Every column is skipped — nothing would be imported.")
    }

    func testWizardNavigationStopsAtTheEnds() {
        let model = ImportExportFixtures.importFileLoaded()
        XCTAssertFalse(model.canGoBack)
        model.next()
        XCTAssertEqual(model.step, .mapping)
        model.next()
        XCTAssertEqual(model.step, .options)
        model.next()
        XCTAssertEqual(model.step, .options, "Next must not walk past the last wizard step")
        model.back()
        model.back()
        XCTAssertEqual(model.step, .file)
        model.back()
        XCTAssertEqual(model.step, .file)
    }

    func testReadOnlyBlocksTheLastStepAndTheRun() {
        let model = ImportExportFixtures.importReadOnly()
        XCTAssertNotNil(model.nextBlockingReason)
        XCTAssertNotNil(model.runBlockingReason)
        XCTAssertFalse(model.canRun)
    }

    func testStartOverReturnsToStepOne() {
        let model = ImportExportFixtures.importSummaryWithErrors()
        XCTAssertEqual(model.step, .summary)
        model.startOver()
        XCTAssertEqual(model.step, .file)
        XCTAssertNil(model.summary)
    }

    func testErrorReportIsWrittenToDisk() throws {
        let model = ImportExportFixtures.importSummaryWithErrors()
        let summary = try XCTUnwrap(model.summary)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-t24-report-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertTrue(
            model.writeErrorReport(to: url, summary: summary, source: ImportExportFixtures.sampleCSVURL)
        )
        let text = try String(contentsOf: url, encoding: .utf8)
        let parsed = try BSONBridge.parseRelaxed(text)
        XCTAssertEqual(parsed["namespace"] as? String, "shop.orders")
        XCTAssertEqual(parsed["failed"] as? Int32, 4)
    }

    func testGuessedMappingsAreDerivedFromTheSamples() {
        let mappings = ImportModel.mappings(
            header: ["id", "qty", "when", "note"],
            sampleRows: [
                ["68a1f0c2b41d9e2f3b9e4d1a", "3", "2024-05-18T04:00:00Z", "hello"],
                ["68a1f0c2b41d9e2f3b9e4d1b", "7", "2024-05-19T04:00:00Z", "world"],
            ]
        )
        XCTAssertEqual(mappings.map(\.type), [.objectId, .int, .date, .string])
        XCTAssertEqual(mappings.map(\.field), ["id", "qty", "when", "note"])
    }
}

// MARK: - Module wiring

@MainActor
final class ImportExportModuleTests: XCTestCase {

    func testInstallClaimsEveryEntryPoint() {
        ImportExportModule.install()
        XCTAssertNotNil(WorkspaceIntegration.exportCollection)
        XCTAssertNotNil(WorkspaceIntegration.importCollection)
        XCTAssertTrue(TabContentRegistry.isRegistered(.documents))
        XCTAssertTrue(PaletteCommandRegistry.contains(id: "importexport.export"))
        XCTAssertTrue(PaletteCommandRegistry.contains(id: "importexport.import"))
    }

    func testInstallIsIdempotent() {
        ImportExportModule.install()
        let before = PaletteCommandRegistry.all.count
        ImportExportModule.install()
        XCTAssertEqual(PaletteCommandRegistry.all.count, before)
    }

    func testRefreshSeamReportsWhetherItCouldRefresh() {
        WorkspaceRefresh.reset()
        XCTAssertFalse(WorkspaceRefresh.hasCoordinator)
        XCTAssertFalse(WorkspaceRefresh.collections(connectionID: UUID(), database: "shop"))
    }
}

// MARK: - Self-tests against the live server

final class ImportExportSelfTestSuite: XCTestCase {

    private final class Log: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        func append(_ line: String) {
            lock.lock()
            lines.append(line)
            lock.unlock()
        }
        var text: String {
            lock.lock()
            defer { lock.unlock() }
            return lines.joined(separator: "\n")
        }
    }

    func testEverySelfTestPassesAgainstTheLiveServer() async throws {
        // Duplicates `swift run Kalaki --selftest importexport`, which the release gate runs.
        // Streaming 50k documents through import and export twice costs ~120 s — by far the most
        // expensive test in the package — so it is opt-in rather than part of the edit loop.
        try TestEnv.skipUnlessHeavySuitesEnabled("ImportExport self-test suite")
        let log = Log()
        // `KALAKI_SELFTEST_CASE=roundtrip swift test --filter ImportExportSelfTestSuite` runs the
        // matching cases only, so a 90-second case can be iterated on without the other twenty.
        let needle = ProcessInfo.processInfo.environment["KALAKI_SELFTEST_CASE"]
        let selected = needle.map { name in
            ImportExportSelfTests.cases.filter { $0.name.contains(name) }
        } ?? ImportExportSelfTests.cases
        let report = await SelfTestRunner.run(
            selected,
            area: ImportExportSelfTests.area,
            emit: { line in
                log.append(line)
                print(line)
                fflush(stdout)
            }
        )
        XCTAssertGreaterThan(report.total, 0, "the area ran no cases")
        XCTAssertTrue(report.allPassed, "\n" + log.text)
    }
}

// MARK: - Smoke steps

/// Runs ``ImportExportSmokeSteps`` here, so the steps are proven to pass before the integrator
/// wires them into `Registry.smokeSteps` — an unattended smoke run is a bad place to find out a
/// step was never executed.
@MainActor
final class ImportExportSmokeStepTests: XCTestCase {

    func testEverySmokeStepPasses() async throws {
        let steps = ImportExportSmokeSteps.cases
        XCTAssertFalse(steps.isEmpty, "the smoke area registered no steps")
        for step in steps {
            do {
                try await step.run()
                print("SMOKE PASS \(step.name)")
            } catch {
                XCTFail("SMOKE FAIL \(step.name) — \(error)")
            }
        }
        fflush(stdout)
    }
}

// MARK: - Snapshot rendering

/// Renders every ``ImportExportSnapshots`` case the way `swift run Kalaki --snapshot` would, and
/// checks real pixels rather than file existence.
@MainActor
final class ImportExportSnapshotTests: XCTestCase {

    func testEverySnapshotRendersSomething() throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".artifacts/snapshots", isDirectory: true)

        let names = ImportExportSnapshots.cases.map(\.name)
        XCTAssertEqual(Set(names).count, names.count, "snapshot names must be unique")
        for name in names {
            XCTAssertTrue(name.hasPrefix("import-export-"), "\(name) should be namespaced to this area")
        }

        for snapshot in ImportExportSnapshots.cases {
            let url = try SnapshotRunner.write(snapshot, to: directory)
            let pixels = try SnapshotRunner.inspect(imageData: try Data(contentsOf: url))
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name) rendered blank")
            XCTAssertGreaterThan(pixels.distinctColors, 8, "\(snapshot.name) looks like a flat rectangle")
        }
    }
}
