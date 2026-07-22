import Foundation
import MongoKitten
import XCTest

@testable import KalkiKit

// MARK: - Renderer (VIEW-3, VIEW-6)

final class JSONSyntaxRendererTests: XCTestCase {

    private let settings = DisplaySettings()

    private func text(_ rendered: RenderedJSON) -> String {
        rendered.lines.map { String(repeating: "  ", count: $0.indent) + $0.text }.joined(separator: "\n")
    }

    func testPrettyPrintsOneFieldPerLine() {
        let document: BSONDocument = ["a": 1, "b": "two"]
        let rendered = JSONSyntaxRenderer.render(document: document, settings: settings)
        XCTAssertEqual(rendered.lines.count, 4, "{, a, b, }")
        XCTAssertEqual(text(rendered), "{\n  \"a\": 1,\n  \"b\": \"two\"\n}")
        XCTAssertFalse(rendered.isTruncated)
    }

    func testShellFlavourSpellsTypesTheWayViewThreeRequires() {
        var document: BSONDocument = [:]
        document["oid"] = ObjectId("6a5f33dc11c69b05084e6d07")
        document["at"] = Date(timeIntervalSince1970: 0)
        document["dec"] = try? BSONBridge.makeDecimal128("12.5")
        document["bin"] = Binary(subType: .generic, buffer: .init(data: Data([1, 2, 3])))
        let body = text(JSONSyntaxRenderer.render(document: document, settings: settings))

        XCTAssertTrue(body.contains("ObjectId(\"6a5f33dc11c69b05084e6d07\")"), body)
        XCTAssertTrue(body.contains("ISODate(\"1970-01-01T00:00:00.000Z\")"), body)
        XCTAssertTrue(body.contains("NumberDecimal(\"12.5\")"), body)
        XCTAssertTrue(body.contains("BinData(0, \"AQID\")"), body)
    }

    func testCanonicalFlavourIsEmittedVerbatim() {
        var settings = DisplaySettings()
        settings.jsonFlavor = .canonical
        XCTAssertEqual(JSONSyntaxRenderer.displayFlavor(for: settings), .canonical)

        var document: BSONDocument = [:]
        document["n"] = Int32(7)
        // The canonical wrappers come straight out of `BSONBridge`, so the assertion is about the
        // wrapper surviving the pretty-printer, not about that serialiser's inner spacing.
        let body = text(JSONSyntaxRenderer.render(document: document, settings: settings))
            .replacingOccurrences(of: " ", with: "")
        XCTAssertTrue(body.contains("\"n\":{\"$numberInt\":\"7\"}"), body)
    }

    func testTokensCarryTheColourBucketOfTheirValue() {
        var document: BSONDocument = [:]
        document["oid"] = ObjectId()
        document["s"] = "text"
        document["n"] = 12
        document["b"] = true
        document["z"] = Null()
        document["d"] = Date()
        let tokens = JSONSyntaxRenderer.render(document: document, settings: settings)
            .lines.flatMap { $0.segments.flatMap(\.tokens) }

        func style(prefix: String) -> JSONTokenStyle? {
            tokens.first { $0.text.hasPrefix(prefix) }?.style
        }
        XCTAssertEqual(style(prefix: "ObjectId("), .value(.objectId))
        XCTAssertEqual(style(prefix: "\"text\""), .value(.string))
        XCTAssertEqual(style(prefix: "12"), .value(.number))
        XCTAssertEqual(style(prefix: "true"), .value(.boolean))
        XCTAssertEqual(style(prefix: "null"), .value(.null))
        XCTAssertEqual(style(prefix: "ISODate("), .value(.date))
        XCTAssertEqual(style(prefix: "\"oid\""), .key)
        XCTAssertEqual(style(prefix: "{"), .punctuation)
    }

    func testEmptyContainersRenderInline() {
        let document: BSONDocument = ["o": [:] as BSONDocument, "a": BSONDocument.array([])]
        let body = text(JSONSyntaxRenderer.render(document: document, settings: settings))
        XCTAssertTrue(body.contains("\"o\": {}"), body)
        XCTAssertTrue(body.contains("\"a\": []"), body)
    }

    func testArraysUseBracketsAndOneElementPerLine() {
        let document: BSONDocument = ["a": BSONDocument.array([1, 2])]
        XCTAssertEqual(
            text(JSONSyntaxRenderer.render(document: document, settings: settings)),
            "{\n  \"a\": [\n    1,\n    2\n  ]\n}"
        )
    }

    // MARK: Budgets (VIEW-6)

    func testTheBudgetStopsARenderEarlyAndFlagsIt() {
        var document: BSONDocument = [:]
        for index in 0 ..< 500 {
            document["field_\(index)"] = "value \(index)"
        }
        let rendered = JSONSyntaxRenderer.render(document: document, settings: settings, characterBudget: 400)
        XCTAssertTrue(rendered.isTruncated)
        XCTAssertLessThan(rendered.characterCount, 600, "the budget bounded the pass")
        XCTAssertTrue(text(rendered).contains("…"), "the truncation marker is visible")

        let full = JSONSyntaxRenderer.render(document: document, settings: settings)
        XCTAssertFalse(full.isTruncated)
        XCTAssertEqual(full.lines.count, 502)
    }

    /// A single oversized string value must not be built at all when the budget is small — this is
    /// the property that keeps the 5 MB `playground.monster` preview instant.
    func testAnOversizedStringValueIsCutBeforeItIsSerialised() {
        var document: BSONDocument = [:]
        document["blob"] = String(repeating: "x", count: 2_000_000)
        let started = Date()
        let rendered = JSONSyntaxRenderer.render(
            document: document,
            settings: settings,
            characterBudget: JSONSyntaxRenderer.previewCharacterBudget
        )
        let seconds = Date().timeIntervalSince(started)

        XCTAssertTrue(rendered.isTruncated)
        XCTAssertLessThan(rendered.characterCount, 20_000, "the 2 MB value never reached the output")
        XCTAssertLessThan(seconds, 0.5, "previewing cost \(seconds) s")
    }

    func testLongLinesAreSplitIntoBoundedDisplaySegmentsWithoutLosingText() {
        var document: BSONDocument = [:]
        document["blob"] = String(repeating: "y", count: 9_000)
        let rendered = JSONSyntaxRenderer.render(document: document, settings: settings)
        let line = try? XCTUnwrap(rendered.lines.first { $0.text.contains("yyy") })
        let blobLine = try? XCTUnwrap(line)
        guard let blobLine else { return XCTFail("no blob line") }

        XCTAssertGreaterThan(blobLine.segments.count, 1, "the line was split for display")
        for segment in blobLine.segments {
            XCTAssertLessThanOrEqual(segment.length, JSONSyntaxRenderer.maximumSegmentCharacters)
        }
        XCTAssertEqual(
            blobLine.segments.flatMap { $0.tokens.map(\.text) }.joined(),
            blobLine.text,
            "splitting is lossless"
        )
        XCTAssertEqual(blobLine.segments.first?.offset, 0)
        XCTAssertEqual(
            blobLine.segments.last?.offset,
            blobLine.text.count - (blobLine.segments.last?.length ?? 0),
            "segment offsets are contiguous"
        )
    }

    func testSegmentationOfAShortLineIsASingleSegment() {
        let segments = JSONSyntaxRenderer.segments(
            of: [JSONToken(text: "abc", style: .key), JSONToken(text: ": 1", style: .punctuation)],
            limit: 100
        )
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments[0].length, 6)
    }
}

// MARK: - Folding (VIEW-3)

final class JSONFoldTests: XCTestCase {

    private let settings = DisplaySettings()

    /// Fold ranges are derived from real renderer output, not hand-built lines, so the two cannot
    /// drift apart without this failing.
    private func render(_ document: BSONDocument) -> [JSONLine] {
        JSONSyntaxRenderer.render(document: document, settings: settings).lines
    }

    func testEveryOpenerMapsToItsMatchingCloser() {
        let document: BSONDocument = [
            "a": 1,
            "customer": ["name": "Hiro", "tier": "bronze"] as BSONDocument,
        ]
        let lines = render(document)
        // { / "a" / "customer": { / "name" / "tier" / } / }
        XCTAssertEqual(lines.count, 7)

        let ranges = JSONFold.ranges(in: lines)
        XCTAssertEqual(ranges[0], 6, "the document's own braces")
        XCTAssertEqual(ranges[2], 5, "the customer sub-document")
        XCTAssertEqual(ranges.count, 2)
    }

    func testArraysFoldAndNestingDoesNotCrossWires() {
        let document: BSONDocument = ["items": BSONDocument.array([["sku": "A"] as BSONDocument])]
        let lines = render(document)
        let ranges = JSONFold.ranges(in: lines)

        // Each opener closes at its own closer; an inner range never leaks past an outer one.
        for (opener, closer) in ranges {
            XCTAssertGreaterThan(closer, opener + 1, "a fold must hide at least one line")
            XCTAssertEqual(lines[opener].indent, lines[closer].indent, "mismatched depth")
        }
        XCTAssertFalse(ranges.isEmpty)
    }

    func testEmptyContainersOfferNoFold() {
        // `{}` and `[]` render inline, so there is nothing between an opener and a closer.
        let document: BSONDocument = ["empty": [:] as BSONDocument, "none": BSONDocument.array([])]
        let ranges = JSONFold.ranges(in: render(document))
        XCTAssertEqual(ranges.count, 1, "only the document's own braces fold")
    }

    func testTruncatedDocumentDoesNotProduceADeadChevron() {
        // A budgeted render stops mid-structure by design, leaving openers with no closer. Those
        // must not get a chevron that would do nothing when clicked.
        var document: BSONDocument = [:]
        for index in 0 ..< 200 { document["field_\(index)"] = String(repeating: "x", count: 80) }
        let rendered = JSONSyntaxRenderer.render(
            document: document,
            settings: settings,
            characterBudget: 200
        )
        XCTAssertTrue(rendered.isTruncated, "fixture did not actually truncate")

        for (opener, closer) in JSONFold.ranges(in: rendered.lines) {
            XCTAssertLessThan(opener, rendered.lines.count)
            XCTAssertLessThan(closer, rendered.lines.count)
        }
    }

    func testCollapsingHidesTheBodyButKeepsOpenerAndCloser() {
        let document: BSONDocument = [
            "a": 1,
            "customer": ["name": "Hiro", "tier": "bronze"] as BSONDocument,
        ]
        let lines = render(document)
        let ranges = JSONFold.ranges(in: lines)

        let visible = JSONFold.visibleLines(lines, collapsed: [2], ranges: ranges)
        XCTAssertEqual(visible.map(\.id), [0, 1, 2, 5, 6])
    }

    func testAnOuterFoldWinsOverAnInnerOne() {
        let document: BSONDocument = [
            "customer": ["address": ["city": "Nairobi"] as BSONDocument] as BSONDocument
        ]
        let lines = render(document)
        let ranges = JSONFold.ranges(in: lines)

        // Fold the document itself and the nested address. Collapsing the outer block must hide
        // the inner one wholesale rather than consulting its state.
        let visible = JSONFold.visibleLines(lines, collapsed: [0, 2], ranges: ranges)
        XCTAssertEqual(visible.map(\.id), [0, lines.count - 1])
    }

    func testNoCollapsedLinesReturnsEverythingUntouched() {
        let lines = render(["a": 1, "b": 2])
        let visible = JSONFold.visibleLines(lines, collapsed: [], ranges: JSONFold.ranges(in: lines))
        XCTAssertEqual(visible.map(\.id), lines.map(\.id))
    }
}

// MARK: - Field paths (VIEW-5)

final class BSONFieldPathTests: XCTestCase {

    func testDotAndBracketNotation() {
        let path = BSONFieldPath()
            .appending(key: "customer")
            .appending(key: "address")
            .appending(key: "geo")
            .appending(index: 1)
        XCTAssertEqual(path.text, "customer.address.geo[1]")
        XCTAssertEqual(path.dotNotation, "customer.address.geo.1")
    }

    func testNonIdentifierKeysAreBracketQuoted() {
        let path = BSONFieldPath().appending(key: "items").appending(index: 0).appending(key: "unit price")
        XCTAssertEqual(path.text, "items[0][\"unit price\"]")
        XCTAssertEqual(path.dotNotation, "items.0.unit price")
    }

    func testALeadingNonIdentifierKeyIsStillQuoted() {
        XCTAssertEqual(BSONFieldPath().appending(key: "2fast").text, "[\"2fast\"]")
        XCTAssertEqual(BSONFieldPath().appending(key: "$set").text, "$set")
        XCTAssertEqual(BSONFieldPath().appending(key: "a.b").text, "[\"a.b\"]")
    }

    func testPathResolvesAValueInsideADocument() {
        let document: BSONDocument = [
            "items": BSONDocument.array([
                ["sku": "A"] as BSONDocument,
                ["sku": "B"] as BSONDocument,
            ]),
        ]
        let path = BSONFieldPath().appending(key: "items").appending(index: 1).appending(key: "sku")
        XCTAssertEqual(path.value(in: document) as? String, "B")
        XCTAssertNil(BSONFieldPath().appending(key: "items").appending(index: 9).value(in: document))
        XCTAssertNil(BSONFieldPath().appending(key: "missing").value(in: document))
    }

    func testRootPathIsEmpty() {
        XCTAssertTrue(BSONFieldPath.root.isEmpty)
        XCTAssertEqual(BSONFieldPath.root.text, "")
    }
}

// MARK: - Find (⌘F)

final class DocumentFindSessionTests: XCTestCase {

    func testMatchingIsLiteralNotRegular() {
        XCTAssertEqual(DocumentFindSession.ranges(of: ".*", in: "a.*b .* c").count, 2)
        XCTAssertEqual(DocumentFindSession.ranges(of: "[0]", in: "items[0].sku").count, 1)
        XCTAssertEqual(DocumentFindSession.ranges(of: "^sample.*$", in: "/^sample.*$/i").count, 1)
        XCTAssertTrue(DocumentFindSession.ranges(of: "z+", in: "zzz").isEmpty)
    }

    func testMatchingIsCaseInsensitiveAndReportsCharacterOffsets() {
        let hits = DocumentFindSession.ranges(of: "ab", in: "xxABxxab")
        XCTAssertEqual(hits.map(\.location), [2, 6])
        XCTAssertEqual(hits.map(\.length), [2, 2])
    }

    func testOffsetsAreCharacterBasedForNonASCIIText() {
        let hits = DocumentFindSession.ranges(of: "world", in: "héllo wörld world")
        XCTAssertEqual(hits.count, 1)
        XCTAssertEqual(hits[0].location, 12)
    }

    func testEmptyNeedleMatchesNothing() {
        XCTAssertTrue(DocumentFindSession.ranges(of: "", in: "anything").isEmpty)
    }

    func testSteppingWrapsInBothDirections() {
        var session = DocumentFindSession()
        session.query = "x"
        session.apply(matches: (0 ..< 3).map { makeMatch(line: $0) })
        XCTAssertEqual(session.countText, "1 of 3")
        session.step(by: 1)
        XCTAssertEqual(session.countText, "2 of 3")
        session.step(by: 1)
        session.step(by: 1)
        XCTAssertEqual(session.countText, "1 of 3", "next wraps to the start")
        session.step(by: -1)
        XCTAssertEqual(session.countText, "3 of 3", "previous wraps to the end")
    }

    func testReapplyingMatchesKeepsTheCaretOnTheSameHit() {
        var session = DocumentFindSession()
        session.query = "x"
        session.apply(matches: (0 ..< 4).map { makeMatch(line: $0) })
        session.step(by: 2)
        let current = session.currentMatch
        session.apply(matches: (0 ..< 6).map { makeMatch(line: $0) })
        XCTAssertEqual(session.currentMatch, current, "the caret stayed on its hit")
        XCTAssertEqual(session.countText, "3 of 6")
    }

    func testNoResultsReportsItself() {
        var session = DocumentFindSession()
        session.query = "nothing"
        session.apply(matches: [])
        XCTAssertEqual(session.countText, "No results")
        XCTAssertFalse(session.hasMatches)
        session.step(by: 1)
        XCTAssertEqual(session.countText, "No results", "stepping with no matches is a no-op")
    }

    func testAnEmptyQueryHasNoCountText() {
        XCTAssertNil(DocumentFindSession().countText)
    }

    private func makeMatch(line: Int) -> DocumentFindMatch {
        DocumentFindMatch(
            key: DocumentKey(rawValue: "doc"),
            blockOrdinal: 1,
            lineID: line,
            start: 0,
            length: 1
        )
    }
}

// MARK: - Highlight painting

@MainActor
final class JSONTextPainterTests: XCTestCase {

    func testHighlightsSplitATokenIntoThreeRuns() {
        let segment = JSONSegment(
            id: 0,
            offset: 0,
            tokens: [JSONToken(text: "\"pending\"", style: .value(.string))]
        )
        let attributed = JSONTextPainter.attributed(
            segment: segment,
            highlights: [DocumentFindHighlight(start: 1, length: 7, isCurrent: true)],
            font: Theme.mono(12)
        )
        XCTAssertEqual(String(attributed.characters), "\"pending\"")
        let highlighted = attributed.runs.filter { $0.backgroundColor != nil }
        XCTAssertEqual(highlighted.count, 1)
        XCTAssertEqual(
            highlighted.map { String(attributed[$0.range].characters) },
            ["pending"]
        )
    }

    func testAHighlightSpanningTwoTokensPaintsBoth() {
        let segment = JSONSegment(
            id: 0,
            offset: 0,
            tokens: [
                JSONToken(text: "\"status\"", style: .key),
                JSONToken(text: ": ", style: .punctuation),
                JSONToken(text: "\"paid\"", style: .value(.string)),
            ]
        )
        let attributed = JSONTextPainter.attributed(
            segment: segment,
            highlights: [DocumentFindHighlight(start: 6, length: 6, isCurrent: false)],
            font: Theme.mono(12)
        )
        let highlighted = attributed.runs
            .filter { $0.backgroundColor != nil }
            .map { String(attributed[$0.range].characters) }
            .joined()
        XCTAssertEqual(highlighted, "s\": \"p")
    }

    func testSegmentOffsetsAreSubtractedFromHighlightRanges() {
        let segment = JSONSegment(id: 1, offset: 100, tokens: [JSONToken(text: "abcdef", style: .key)])
        let attributed = JSONTextPainter.attributed(
            segment: segment,
            highlights: [DocumentFindHighlight(start: 102, length: 2, isCurrent: false)],
            font: Theme.mono(12)
        )
        let highlighted = attributed.runs
            .filter { $0.backgroundColor != nil }
            .map { String(attributed[$0.range].characters) }
        XCTAssertEqual(highlighted, ["cd"])
    }

    func testNoHighlightsProducesNoBackgrounds() {
        let segment = JSONSegment(id: 0, offset: 0, tokens: [JSONToken(text: "null", style: .value(.null))])
        let attributed = JSONTextPainter.attributed(segment: segment, highlights: [], font: Theme.mono(12))
        XCTAssertTrue(attributed.runs.allSatisfy { $0.backgroundColor == nil })
    }
}

// MARK: - JSON model

@MainActor
final class DocumentJSONModelTests: XCTestCase {

    private func loadedModel() -> (DocumentsModel, DocumentJSONModel) {
        let model = JSONTreePreviewFixtures.loadedModel()
        let json = DocumentJSONModel()
        json.sync(with: model)
        return (model, json)
    }

    func testBlocksMirrorThePageAndCarryASummary() {
        let (model, json) = loadedModel()
        XCTAssertEqual(json.blocks.count, model.documents.count)
        XCTAssertEqual(json.blocks.first?.ordinal, 1)
        let summary = json.blocks.first?.summary ?? ""
        XCTAssertTrue(summary.hasPrefix("_id: "), summary)
        XCTAssertTrue(summary.hasSuffix(" fields"), summary)
        XCTAssertGreaterThan(json.blocks.first?.byteCount ?? 0, 0)
    }

    func testSyncIsIdempotentForTheSamePage() {
        let (model, json) = loadedModel()
        let first = json.blocks.map(\.key)
        json.sync(with: model)
        XCTAssertEqual(json.blocks.map(\.key), first)
    }

    func testAnOversizedDocumentIsGatedUntilTheFullRenderLands() {
        let document = JSONTreePreviewFixtures.oversizedDocument(blobs: 40, blobLength: 5_000)
        let model = JSONTreePreviewFixtures.singleDocumentModel(document, collection: "monster")
        let json = DocumentJSONModel()
        json.sync(with: model)

        let block = json.blocks[0]
        XCTAssertTrue(json.isGated(block.key))
        XCTAssertTrue(json.lines(for: block.key).isTruncated)
        XCTAssertTrue(block.byteText.contains("KB") || block.byteText.contains("MB"), block.byteText)

        json.installPreviewRender(
            JSONSyntaxRenderer.render(document: document, settings: model.displaySettings),
            for: block.key
        )
        XCTAssertFalse(json.isGated(block.key))
        XCTAssertFalse(json.lines(for: block.key).isTruncated)
    }

    func testCollapseAllAndCollapseOne() {
        let (_, json) = loadedModel()
        let key = json.blocks[0].key
        json.toggleCollapse(key)
        XCTAssertTrue(json.isCollapsed(key))
        XCTAssertFalse(json.allCollapsed)

        // ⌘-click applies the *clicked block's new state* to the page, the way an option-click on a
        // macOS disclosure triangle does: the block is collapsed, so this expands everything.
        json.toggleCollapse(key, all: true)
        XCTAssertEqual(json.collapsed.count, 0)
        XCTAssertFalse(json.allCollapsed)

        // Clicking it again now collapses the whole page.
        json.toggleCollapse(key, all: true)
        XCTAssertTrue(json.allCollapsed)

        json.setAllCollapsed(false)
        XCTAssertEqual(json.collapsed.count, 0)
    }

    func testFindMatchesKeysAndValuesAcrossThePage() {
        let (_, json) = loadedModel()
        json.openFind()
        json.setFindQuery("orderNumber")
        XCTAssertEqual(json.find.matches.count, 3, "one per document")

        json.setFindQuery("Kaiser")
        XCTAssertEqual(json.find.matches.count, 3)
        XCTAssertEqual(json.find.countText, "1 of 3")

        let match = json.find.currentMatch
        XCTAssertNotNil(match)
        let highlights = json.highlights(key: match?.key ?? DocumentKey(rawValue: ""), lineID: match?.lineID ?? -1)
        XCTAssertEqual(highlights.count, 1)
        XCTAssertTrue(highlights[0].isCurrent)

        json.closeFind()
        XCTAssertFalse(json.find.isPresented)
    }

    func testFindIsInertUntilItIsOpened() {
        let (_, json) = loadedModel()
        json.setFindQuery("Kaiser")
        XCTAssertTrue(json.find.matches.isEmpty, "a closed find bar does not search")
    }
}

// MARK: - Tree model (VIEW-4)

@MainActor
final class DocumentTreeModelTests: XCTestCase {

    private func tree(
        for document: BSONDocument,
        depth: Int = 2
    ) -> (DocumentsModel, DocumentTreeModel) {
        let model = JSONTreePreviewFixtures.singleDocumentModel(document, collection: "fixture")
        let settings = SettingsStore(defaults: UserDefaults(suiteName: "kalki.t16.\(UUID().uuidString)") ?? .standard)
        settings.maxAutoExpandedTreeDepth = depth
        let tree = DocumentTreeModel(settings: settings)
        tree.sync(with: model)
        return (model, tree)
    }

    func testRootRowSummarisesTheDocument() {
        let (_, tree) = tree(for: JSONTreePreviewFixtures.mixedTypes(), depth: 0)
        XCTAssertEqual(tree.rows.count, 1)
        let root = tree.rows[0].node
        XCTAssertEqual(root?.depth, 0)
        XCTAssertEqual(root?.kind.badge, "{18}")
        XCTAssertTrue(root?.isRoot == true)
    }

    func testAutoExpansionStopsAtTheSettingsDepth() {
        let document: BSONDocument = [
            "_id": "1",
            "a": ["b": ["c": ["d": 1] as BSONDocument] as BSONDocument] as BSONDocument,
        ]
        let (_, tree) = tree(for: document, depth: 2)
        let labels = tree.rows.compactMap(\.node).map(\.label)
        XCTAssertTrue(labels.contains("a"))
        XCTAssertTrue(labels.contains("b"))
        XCTAssertFalse(labels.contains("c"), "depth 2 stops after the second level")
    }

    func testDeepExpandOpensFurtherButStaysCapped() {
        let document: BSONDocument = [
            "_id": "1",
            "a": ["b": ["c": ["d": ["e": 1] as BSONDocument] as BSONDocument] as BSONDocument] as BSONDocument,
        ]
        let (_, tree) = tree(for: document, depth: 2)
        let b = try? XCTUnwrap(tree.rows.compactMap(\.node).first { $0.label == "b" })
        guard let b else { return XCTFail("no b node") }
        tree.deepExpand(b)
        let labels = tree.rows.compactMap(\.node).map(\.label)
        XCTAssertTrue(labels.contains("c"))
        XCTAssertTrue(labels.contains("d"))
        XCTAssertFalse(labels.contains("e"), "⌥→ is capped at the SET-4 depth")
    }

    func testArrayChildrenAreIndexedAndPathsUseBrackets() {
        let document: BSONDocument = [
            "_id": "1",
            "items": BSONDocument.array([["sku": "A"] as BSONDocument]),
        ]
        let (_, tree) = tree(for: document, depth: 3)
        let paths = tree.rows.compactMap(\.node).map(\.path.text)
        XCTAssertTrue(paths.contains("items[0]"), "\(paths)")
        XCTAssertTrue(paths.contains("items[0].sku"), "\(paths)")
        let element = tree.rows.compactMap(\.node).first { $0.path.text == "items[0]" }
        XCTAssertEqual(element?.label, "0")
        XCTAssertEqual(element?.kind.badge, "{1}")
    }

    func testWideContainersRevealChildrenInBatches() {
        let (_, tree) = tree(for: JSONTreePreviewFixtures.wideDocument(fields: 450), depth: 1)
        let batch = DocumentTreeModel.childBatchSize
        XCTAssertEqual(tree.rows.count, 1 + batch + 1)
        guard case .more(let parent, _, let remaining) = tree.rows[tree.rows.count - 1] else {
            return XCTFail("expected a continuation row")
        }
        XCTAssertEqual(remaining, 451 - batch)

        tree.revealMore(parent)
        XCTAssertEqual(tree.rows.count, 1 + 2 * batch + 1)
        tree.revealMore(parent)
        tree.revealMore(parent)
        XCTAssertEqual(tree.rows.count, 1 + 451)
    }

    func testKeyboardWalksIntoAndOutOfADeepDocument() {
        let (_, tree) = tree(for: JSONTreePreviewFixtures.deepNesting(levels: 40), depth: 1)
        tree.focus(index: 0)
        var steps = 0
        while steps < 500 {
            steps += 1
            tree.expandOrDescend()
            if tree.focusedRow?.node?.label == "leaf" { break }
        }
        let leaf = tree.focusedRow?.node
        XCTAssertEqual(leaf?.label, "leaf")
        XCTAssertEqual(leaf?.depth, 41)
        XCTAssertEqual(leaf?.value as? String, "bottom")
        XCTAssertTrue(leaf?.path.text.hasPrefix("level_39.level_38.") == true, leaf?.path.text ?? "")

        tree.collapseOrAscend()
        XCTAssertEqual(tree.focusedRow?.node?.depth, 40, "← steps out to the parent")
        tree.collapseOrAscend()
        XCTAssertEqual(tree.focusedRow?.node?.depth, 40, "collapsing an expanded node keeps the focus")
    }

    func testFocusClampsToTheRowRange() {
        let (_, tree) = tree(for: JSONTreePreviewFixtures.mixedTypes(), depth: 1)
        tree.moveFocus(by: -50)
        XCTAssertEqual(tree.focusedIndex, 0)
        tree.moveFocus(by: 5_000)
        XCTAssertEqual(tree.focusedIndex, tree.rows.count - 1)
    }

    func testCollapsingRemovesDescendantRowsButKeepsTheirState() {
        let (_, tree) = tree(for: JSONTreePreviewFixtures.mixedTypes(), depth: 2)
        let expanded = tree.rows.count
        guard let root = tree.rows.first?.node else { return XCTFail("no root") }
        tree.collapse(root)
        XCTAssertEqual(tree.rows.count, 1)
        tree.expand(root)
        XCTAssertEqual(tree.rows.count, expanded, "re-expanding restores the same outline")
    }

    func testSelectionRoundTripsWithTheTab() {
        let (model, tree) = tree(for: JSONTreePreviewFixtures.mixedTypes(), depth: 1)
        guard let root = tree.rows.first?.node else { return XCTFail("no root") }
        tree.select(root, in: model)
        XCTAssertEqual(model.selection, [root.id.document])

        tree.focusedIndex = nil
        tree.focusSelection(model)
        XCTAssertEqual(tree.focusedIndex, 0)
    }
}

// MARK: - Menus (CTX-5)

@MainActor
final class JSONTreeMenuTests: XCTestCase {

    override func setUp() {
        super.setUp()
        DocumentActionsRegistry.reset()
    }

    func testEveryItemIsEitherEnabledOrExplained() {
        let model = JSONTreePreviewFixtures.loadedModel()
        guard let document = model.documents.first else { return XCTFail("no document") }
        let items = JSONTreeMenu.documentItems(model: model, document: document)
        XCTAssertFalse(items.isEmpty)
        for item in items where item.kind != .separator {
            XCTAssertFalse(item.title.isEmpty)
            if !item.isEnabled {
                XCTAssertNotNil(item.disabledReason)
                XCTAssertGreaterThan((item.disabledReason ?? "").count, 10, item.title)
            }
        }
        XCTAssertEqual(Set(items.map(\.id)).count, items.count, "menu item ids are unique")
    }

    func testMutatingItemsBlameTheMissingModule() {
        let model = JSONTreePreviewFixtures.loadedModel()
        guard let document = model.documents.first else { return XCTFail("no document") }
        let items = JSONTreeMenu.documentItems(model: model, document: document)
        for id in ["view", "edit", "clone", "delete"] {
            XCTAssertEqual(
                items.first { $0.id == id }?.disabledReason,
                DocumentActionsRegistry.notInstalledHelp,
                id
            )
        }
        for id in ["copy", "copy-canonical", "copy-id"] {
            XCTAssertTrue(items.first { $0.id == id }?.isEnabled == true, id)
        }
    }

    func testReadOnlyProfilesBlameReadOnlyModeFirst() {
        let model = JSONTreePreviewFixtures.loadedModel(readOnly: true)
        guard let document = model.documents.first else { return XCTFail("no document") }
        let items = JSONTreeMenu.documentItems(model: model, document: document)
        XCTAssertEqual(
            items.first { $0.id == "delete" }?.disabledReason,
            DocumentActionsRegistry.readOnlyHelp
        )
    }

    func testMultiSelectionSwitchesToTheCountedTitles() {
        let model = JSONTreePreviewFixtures.loadedModel()
        model.selection = Set(
            model.documents.enumerated().map { DocumentKey(document: $0.element, index: $0.offset) }
        )
        guard let document = model.documents.first else { return XCTFail("no document") }
        let items = JSONTreeMenu.documentItems(model: model, document: document)
        XCTAssertEqual(items.first { $0.id == "copy-many" }?.title, "Copy 3 Documents")
        XCTAssertEqual(items.first { $0.id == "delete" }?.title, "Delete 3 Documents…")
    }

    func testNodeMenuAddsTheValueScopedCopies() {
        let model = JSONTreePreviewFixtures.loadedModel()
        guard let document = model.documents.first else { return XCTFail("no document") }
        let path = BSONFieldPath().appending(key: "customer").appending(key: "tier")
        let items = JSONTreeMenu.nodeItems(
            model: model,
            document: document,
            value: path.value(in: document) ?? "bronze",
            path: path
        )
        XCTAssertTrue(items.contains { $0.id == "copy-value" && $0.isEnabled })
        XCTAssertTrue(items.contains { $0.id == "copy-path" && $0.isEnabled })
        XCTAssertTrue(items.contains { $0.id == "copy-subtree" && $0.isEnabled })
    }

    func testCopyFieldPathIsDisabledOnTheRoot() {
        let model = JSONTreePreviewFixtures.loadedModel()
        guard let document = model.documents.first else { return XCTFail("no document") }
        let items = JSONTreeMenu.nodeItems(
            model: model,
            document: document,
            value: document,
            path: .root
        )
        XCTAssertFalse(items.first { $0.id == "copy-path" }?.isEnabled == true)
    }
}

// MARK: - Live integration

final class JSONTreeLiveTests: XCTestCase {

    /// The 5 MB seeded document must preview inside a frame budget and render whole off the main
    /// actor. This is the VIEW-6 requirement measured against the real thing.
    func testMonsterDocumentPreviewsFastAndRendersFully() async throws {
        let document = try await TestEnv.withLiveDatabase(DevServers.Seeded.playground) { db in
            try await db["monster"].find().limit(1).drain().first
        }
        let monster = try XCTUnwrap(document)
        XCTAssertGreaterThan(monster.makeByteBuffer().readableBytes, 4_000_000)

        let started = Date()
        let preview = JSONSyntaxRenderer.render(
            document: monster,
            settings: DisplaySettings(),
            characterBudget: JSONSyntaxRenderer.previewCharacterBudget
        )
        let previewSeconds = Date().timeIntervalSince(started)
        XCTAssertTrue(preview.isTruncated)
        XCTAssertLessThan(previewSeconds, 0.25, "preview took \(previewSeconds) s")

        let full = JSONSyntaxRenderer.render(document: monster, settings: DisplaySettings())
        XCTAssertFalse(full.isTruncated)
        XCTAssertGreaterThan(full.characterCount, 4_000_000)
        XCTAssertTrue(full.lines.contains { $0.segments.count > 1 }, "the 100 KB blobs were segmented")
    }

    func testDeepNestingRendersFortyLevels() async throws {
        let document = try await TestEnv.withLiveDatabase(DevServers.Seeded.playground) { db in
            try await db["deep_nesting"].find().limit(1).drain().first
        }
        let deep = try XCTUnwrap(document)
        let rendered = JSONSyntaxRenderer.render(document: deep, settings: DisplaySettings())
        XCTAssertEqual(rendered.lines.map(\.indent).max(), 41)
        XCTAssertTrue(rendered.lines.contains { $0.text.contains("\"leaf\": \"bottom\"") })
    }

    func testMixedTypesRenderEveryLiveBSONType() async throws {
        let document = try await TestEnv.withLiveDatabase(DevServers.Seeded.playground) { db in
            try await db["mixed_types"].find(["_id": "all-types"]).limit(1).drain().first
        }
        let mixed = try XCTUnwrap(document)
        let body = JSONSyntaxRenderer.render(document: mixed, settings: DisplaySettings())
            .lines.map(\.text).joined(separator: "\n")

        for expected in [
            "ObjectId(\"", "ISODate(\"", "NumberDecimal(\"1234.56789012345678901234\")",
            "BinData(", "Timestamp(1700000000, 1)", "Code(", "MinKey", "MaxKey", "/^sample.*$/i",
        ] {
            XCTAssertTrue(body.contains(expected), "missing \(expected) in:\n\(body)")
        }
    }
}

// MARK: - Harness runners
//
// `Support/Registry.swift` is integrator-owned (ORCHESTRATION §4), so until
// `+ JSONTreeSelfTests.cases` / `+ JSONTreeSnapshots.cases` land there,
// `swift run Kalki --selftest json-tree` has nothing to run. These tests execute exactly the same
// case lists through exactly the same runners, so the verification is real now and stays real
// after the integrator wires them up.

final class JSONTreeHarnessTests: XCTestCase {

    @MainActor
    func testJSONTreeSelfTestsPassAgainstTheLiveServer() async throws {
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            JSONTreeSelfTests.cases,
            area: JSONTreeSelfTests.area,
            emit: { line in lines.append(line) }
        )
        for line in lines { print(line) }
        XCTAssertEqual(report.total, JSONTreeSelfTests.cases.count)
        XCTAssertTrue(report.allPassed, "self-test failures:\n" + lines.joined(separator: "\n"))
    }

    @MainActor
    func testEveryJSONTreeSnapshotRenders() throws {
        SnapshotRunner.prepareHeadlessAppKit()
        let directory = URL(fileURLWithPath: ".artifacts/snapshots", isDirectory: true)

        XCTAssertFalse(JSONTreeSnapshots.cases.isEmpty)
        for snapshot in JSONTreeSnapshots.cases {
            let url = try SnapshotRunner.write(snapshot, to: directory)
            let pixels = try SnapshotRunner.inspect(imageData: try Data(contentsOf: url))
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name).png rendered blank")
            print("rendered \(url.path) (\(pixels.width)×\(pixels.height), \(pixels.distinctColors) colours)")
        }
    }

    /// The smoke steps only run inside the booted app once the integrator adds
    /// `+ JSONTreeSmokeSteps.cases` to `Registry.smokeSteps`. Both steps are read-only and clean up
    /// after themselves, so running them here as well is safe — and it is the only way to prove
    /// they pass before that wiring lands.
    @MainActor
    func testJSONTreeSmokeStepsPass() async throws {
        XCTAssertFalse(JSONTreeSmokeSteps.cases.isEmpty)
        for step in JSONTreeSmokeSteps.cases {
            do {
                try await step.run()
                print("SMOKE PASS \(step.name)")
            } catch {
                XCTFail("SMOKE STEP FAILED \(step.name): \(error)")
            }
        }
    }

    func testCaseNamesAreUniqueAndAreaScoped() {
        let names = JSONTreeSnapshots.cases.map(\.name)
        XCTAssertEqual(Set(names).count, names.count, "duplicate snapshot names")
        for name in names {
            XCTAssertTrue(name.hasPrefix("json-") || name.hasPrefix("tree-"), name)
        }
        let ids = JSONTreeSelfTests.cases.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count, "duplicate self-test ids")
        for testCase in JSONTreeSelfTests.cases {
            XCTAssertEqual(testCase.area, "json-tree")
        }
    }
}
