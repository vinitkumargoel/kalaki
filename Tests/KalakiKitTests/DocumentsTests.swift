import Foundation
import MongoKitten
import XCTest

@testable import KalakiKit

// MARK: - Syntax highlighting (QRY-1)

final class QuerySyntaxHighlighterTests: XCTestCase {

    private func kind(of word: String, in text: String) -> QuerySyntaxHighlighter.TokenKind? {
        let characters = Array(text)
        return QuerySyntaxHighlighter.tokens(in: text)
            .first { String(characters[$0.range]) == word }?
            .kind
    }

    func testEveryLiteralKindIsRecognised() {
        let text = "{ status: \"shipped\", n: 12.5, ok: true, gone: null, at: ISODate(\"2024-01-01\") }"
        XCTAssertEqual(kind(of: "status", in: text), .fieldName)
        XCTAssertEqual(kind(of: "\"shipped\"", in: text), .string)
        XCTAssertEqual(kind(of: "12.5", in: text), .number)
        XCTAssertEqual(kind(of: "true", in: text), .boolean)
        XCTAssertEqual(kind(of: "null", in: text), .null)
        XCTAssertEqual(kind(of: "ISODate", in: text), .helper)
        XCTAssertEqual(kind(of: "{", in: text), .punctuation)
    }

    func testOperatorsAreDistinctFromFieldNames() {
        let text = "{ total: { $gt: 100 }, $or: [ { a: 1 } ] }"
        XCTAssertEqual(kind(of: "$gt", in: text), .operatorName)
        XCTAssertEqual(kind(of: "$or", in: text), .operatorName)
        XCTAssertEqual(kind(of: "total", in: text), .fieldName)
        XCTAssertEqual(kind(of: "a", in: text), .fieldName)
    }

    func testEveryHelperConstructorIsKnown() {
        for helper in QuerySyntaxHighlighter.helperKinds.keys {
            let text = "{ v: \(helper)(\"x\") }"
            XCTAssertEqual(kind(of: helper, in: text), .helper, "\(helper) should highlight as a helper")
        }
    }

    func testRegexLiteralIsOneToken() {
        let text = "{ name: /ann.*smith/i }"
        XCTAssertEqual(kind(of: "/ann.*smith/i", in: text), .regex)
    }

    func testNegativeAndExponentNumbersStayOneToken() {
        XCTAssertEqual(kind(of: "-1", in: "{ placedAt: -1 }"), .number)
        XCTAssertEqual(kind(of: "1e6", in: "{ total: { $gt: 1e6 } }"), .number)
    }

    func testUnterminatedStringStillProducesTokens() {
        let tokens = QuerySyntaxHighlighter.tokens(in: "{ status: \"pai")
        XCTAssertFalse(tokens.isEmpty)
        XCTAssertTrue(tokens.contains { $0.kind == .fieldName })
    }

    func testEmptyTextProducesNoTokens() {
        XCTAssertTrue(QuerySyntaxHighlighter.tokens(in: "").isEmpty)
        XCTAssertTrue(QuerySyntaxHighlighter.tokens(in: "    ").isEmpty)
    }

    func testTokenRangesNeverOverlapAndStayInBounds() {
        let text = "{ a: \"x\", b: /y/i, c: ObjectId(\"64b7e2f4a1b2c3d4e5f60718\"), d: -3 }"
        let tokens = QuerySyntaxHighlighter.tokens(in: text)
        let count = text.count
        var previousEnd = 0
        for token in tokens {
            XCTAssertGreaterThanOrEqual(token.range.lowerBound, previousEnd, "tokens must not overlap")
            XCTAssertLessThanOrEqual(token.range.upperBound, count, "token ran past the end of the text")
            previousEnd = token.range.upperBound
        }
    }

    // MARK: Character ↔ UTF-16 mapping

    func testNSRangeAccountsForNonBMPCharacters() {
        // "🍋" is two UTF-16 units but one Character; a naive mapping would colour the wrong span.
        let text = "{ fruit: \"🍋\", n: 1 }"
        let characters = Array(text)
        let numberToken = QuerySyntaxHighlighter.tokens(in: text)
            .first { String(characters[$0.range]) == "1" }
        let token = try? XCTUnwrap(numberToken)
        guard let token else { return }

        let range = QuerySyntaxHighlighter.nsRange(for: token.range, in: text)
        XCTAssertEqual((text as NSString).substring(with: try! XCTUnwrap(range)), "1")
    }

    func testUTF16OffsetClampsPastTheEnd() {
        let text = "{ a: 1 }"
        XCTAssertEqual(QuerySyntaxHighlighter.utf16Offset(ofCharacter: 0, in: text), 0)
        XCTAssertEqual(QuerySyntaxHighlighter.utf16Offset(ofCharacter: 3, in: text), 3)
        XCTAssertEqual(
            QuerySyntaxHighlighter.utf16Offset(ofCharacter: 999, in: text),
            (text as NSString).length,
            "an out-of-range caret request must clamp, not crash"
        )
    }

    func testNSRangeRejectsAnOutOfBoundsRange() {
        XCTAssertNil(QuerySyntaxHighlighter.nsRange(for: 10 ..< 20, in: "{ a: 1 }"))
    }
}

// MARK: - Draft validation (QRY-2, QRY-3)

final class QueryDraftTests: XCTestCase {

    private func draft() -> QueryDraft {
        QueryDraft(defaultLimit: 50, defaultMaxTimeMS: 30_000, defaultSort: .none)
    }

    func testTheBarIsSeededWithAnEmptyDocument() {
        let draft = draft()
        XCTAssertEqual(draft.filterText, "{ }")
        XCTAssertEqual(draft.skipText, "0")
        XCTAssertEqual(draft.limitText, "50")
        XCTAssertEqual(draft.maxTimeMSText, "30000")
        XCTAssertTrue(draft.isRunnable)
        XCTAssertNil(draft.optionsSummary, "an untouched bar shows no options summary")
    }

    func testRelaxedSyntaxIsAccepted() throws {
        var draft = draft()
        for filter in [
            "{ status: 'shipped' }",
            "{ status: \"shipped\", }",
            "{ _id: ObjectId(\"64b7e2f4a1b2c3d4e5f60718\") }",
            "{ at: ISODate(\"2024-01-01T00:00:00Z\") }",
            "{ n: NumberLong(\"90071992547409\") }",
            "{ name: /ann/i }",
        ] {
            draft.filterText = filter
            XCTAssertTrue(draft.isRunnable, "\(filter) should parse")
            XCTAssertNoThrow(try draft.makeSpec(database: "shop", collection: "orders"))
        }
    }

    func testAnUnparseableFilterReportsAPositionAndBlocksRun() throws {
        var draft = draft()
        draft.filterText = "{ status: }"
        let issue = try XCTUnwrap(draft.issue(for: .filter))
        let position = try XCTUnwrap(issue.position)
        XCTAssertGreaterThan(position, 0)
        XCTAssertTrue(issue.displayText.contains("at character \(position + 1)"))
        XCTAssertFalse(draft.isRunnable)
        XCTAssertThrowsError(try draft.makeSpec(database: "shop", collection: "orders")) { error in
            XCTAssertEqual((error as? QueryDraftError)?.field, .filter)
        }
    }

    func testAnEmptyFilterIsRejectedWithAnActionableMessage() throws {
        var draft = draft()
        draft.filterText = "   "
        let issue = try XCTUnwrap(draft.issue(for: .filter))
        XCTAssertTrue(issue.message.contains("{ }"), "the message should tell the user what to type")
        XCTAssertFalse(draft.isRunnable)
    }

    func testNumericFieldsValidateTypeAndRange() throws {
        var draft = draft()
        draft.limitText = "many"
        XCTAssertNotNil(draft.issue(for: .limit))
        draft.limitText = "0"
        XCTAssertNotNil(draft.issue(for: .limit), "a limit of 0 would return nothing")
        draft.limitText = "10001"
        XCTAssertNotNil(draft.issue(for: .limit))
        draft.limitText = "25"
        XCTAssertNil(draft.issue(for: .limit))

        draft.skipText = "-1"
        XCTAssertNotNil(draft.issue(for: .skip))
        draft.skipText = "0"
        XCTAssertNil(draft.issue(for: .skip))

        draft.maxTimeMSText = "3600001"
        XCTAssertNotNil(draft.issue(for: .maxTimeMS))
        draft.maxTimeMSText = ""
        XCTAssertNil(draft.issue(for: .maxTimeMS), "blank means 'use the default', not an error")
    }

    func testOneBadOptionDoesNotBlameTheOtherFields() {
        var draft = draft()
        draft.sortText = "{ placedAt: "
        let issues = draft.issues
        XCTAssertEqual(Array(issues.keys), [.sort])
        XCTAssertFalse(draft.isRunnable)
    }

    func testMakeSpecCarriesEveryOption() throws {
        var draft = draft()
        draft.filterText = "{ status: \"shipped\" }"
        draft.projectionText = "{ _id: 1, status: 1 }"
        draft.sortText = "{ placedAt: -1 }"
        draft.skipText = "100"
        draft.limitText = "25"
        draft.collationText = "{ locale: \"en\", strength: 2 }"
        draft.maxTimeMSText = "15000"

        let spec = try draft.makeSpec(database: "shop", collection: "orders")
        XCTAssertEqual(spec.db, "shop")
        XCTAssertEqual(spec.coll, "orders")
        XCTAssertEqual(spec.filter?["status"] as? String, "shipped")
        // The relaxed parser is free to store `1` as any BSON integer width.
        XCTAssertEqual(spec.projection?.int64(atPath: "status"), 1)
        XCTAssertEqual(spec.sort?.int64(atPath: "placedAt"), -1)
        XCTAssertEqual(spec.skip, 100)
        XCTAssertEqual(spec.limit, 25)
        XCTAssertEqual(spec.collation?["locale"] as? String, "en")
        XCTAssertEqual(spec.maxTimeMS, 15_000)
    }

    func testBlankOptionalDocumentsBecomeNilNotEmptyDocuments() throws {
        var draft = draft()
        draft.filterText = "{ }"
        let spec = try draft.makeSpec(database: "shop", collection: "orders")
        XCTAssertNil(spec.projection)
        XCTAssertNil(spec.sort)
        XCTAssertNil(spec.collation)
    }

    func testZeroMaxTimeMeansNoCeilingNotAZeroMillisecondCeiling() throws {
        var draft = draft()
        draft.maxTimeMSText = "0"
        let spec = try draft.makeSpec(database: "shop", collection: "orders")
        XCTAssertNil(spec.maxTimeMS, "maxTimeMS: 0 means 'no limit' to MongoDB and must not be sent")
    }

    func testOptionsSummaryOnlyMentionsNonDefaults() {
        var draft = draft()
        XCTAssertNil(draft.optionsSummary)
        draft.limitText = "50"
        XCTAssertNil(draft.optionsSummary, "the default limit is not worth screen space")
        draft.sortText = "{ placedAt: -1 }"
        draft.limitText = "25"
        XCTAssertEqual(draft.optionsSummary, "sort placedAt ↓ · limit 25")
        draft.skipText = "100"
        XCTAssertEqual(draft.optionsSummary, "sort placedAt ↓ · skip 100 · limit 25")
    }

    func testSortDescriptionUsesArrows() {
        XCTAssertEqual(QueryDraft.describeSort(["placedAt": -1]), "placedAt ↓")
        XCTAssertEqual(QueryDraft.describeSort(["a": 1, "b": -1]), "a ↑ · b ↓")
        XCTAssertEqual(QueryDraft.describeSort(["score": "textScore"]), "score (textScore)")
    }

    func testHeaderSortCycleRewritesTheSortText() {
        var draft = draft()
        XCTAssertNil(draft.sortDirection(for: "placedAt"))
        draft.setSort(field: "placedAt", direction: 1)
        XCTAssertEqual(draft.sortText, "{ placedAt: 1 }")
        XCTAssertEqual(draft.sortDirection(for: "placedAt"), 1)
        draft.setSort(field: "placedAt", direction: -1)
        XCTAssertEqual(draft.sortDirection(for: "placedAt"), -1)
        draft.setSort(field: "placedAt", direction: nil)
        XCTAssertEqual(draft.sortText, "")
        XCTAssertNil(draft.sortDirection(for: "placedAt"))
    }

    func testDottedFieldNamesAreQuotedInSortLiterals() {
        XCTAssertEqual(QueryDraft.sortKeyLiteral("placedAt"), "placedAt")
        XCTAssertEqual(QueryDraft.sortKeyLiteral("customer.name"), "\"customer.name\"")
        XCTAssertEqual(QueryDraft.sortKeyLiteral("2fast"), "\"2fast\"")

        var draft = draft()
        draft.setSort(field: "customer.name", direction: 1)
        XCTAssertEqual(draft.sortDirection(for: "customer.name"), 1, "the quoted literal must parse back")
    }

    func testOptionsSnapshotRoundTripsThroughApply() {
        var draft = draft()
        draft.filterText = "{ status: \"shipped\" }"
        draft.projectionText = "{ status: 1 }"
        draft.sortText = "{ placedAt: -1 }"
        draft.skipText = "50"
        draft.limitText = "25"
        draft.collationText = "{ locale: \"en\" }"
        draft.maxTimeMSText = "15000"

        var restored = self.draft()
        restored.apply(filterText: draft.filterText, options: draft.optionsSnapshot)
        XCTAssertEqual(restored, draft)
    }

    func testAnIssueWithoutAPositionRendersJustTheMessage() {
        let issue = QueryFieldIssue(message: "Limit must be a whole number.")
        XCTAssertEqual(issue.displayText, "Limit must be a whole number.")
    }

    func testEveryFieldHasALabelAndPlaceholder() {
        for field in QueryField.allCases {
            XCTAssertFalse(field.label.isEmpty)
            XCTAssertFalse(field.placeholder.isEmpty)
        }
        XCTAssertTrue(QueryField.filter.isDocumentField)
        XCTAssertFalse(QueryField.limit.isDocumentField)
    }
}

// MARK: - Result-state model (VIEW-1, VIEW-2)

@MainActor
final class DocumentsModelPureTests: XCTestCase {

    private func document(_ pairs: [(String, Primitive)]) -> BSONDocument {
        var document: BSONDocument = [:]
        for pair in pairs { document[pair.0] = pair.1 }
        return document
    }

    func testColumnsPutIdFirstAndKeepFirstAppearanceOrder() {
        let documents = [
            document([("_id", ObjectId()), ("status", "shipped"), ("total", 12.5)]),
            document([("_id", ObjectId()), ("total", 4.0), ("coupon", "SPRING")]),
        ]
        let columns = DocumentsModel.columns(for: documents)
        XCTAssertEqual(columns.map(\.field), ["_id", "status", "total", "coupon"])
        XCTAssertEqual(columns.first?.typeHint, "oid")
    }

    func testDisagreeingTypesCollapseToMixed() {
        let documents = [
            document([("_id", 1), ("value", "text")]),
            document([("_id", 2), ("value", 7)]),
        ]
        let columns = DocumentsModel.columns(for: documents)
        XCTAssertEqual(columns.first { $0.field == "value" }?.typeHint, "mixed")
    }

    func testColumnsOfAnEmptyPageAreEmpty() {
        XCTAssertTrue(DocumentsModel.columns(for: []).isEmpty)
    }

    func testDocumentKeyUsesTheIdentifierWhenThereIsOne() {
        let identifier = ObjectId()
        let first = DocumentKey(document: document([("_id", identifier)]), index: 0)
        let second = DocumentKey(document: document([("_id", identifier), ("x", 1)]), index: 7)
        XCTAssertEqual(first, second, "the same _id is the same row wherever it sits on the page")
    }

    func testDocumentKeyFallsBackToThePositionWhenThereIsNoIdentifier() {
        let key = DocumentKey(document: document([("x", 1)]), index: 3)
        XCTAssertEqual(key.rawValue, "#3")
        XCTAssertNotEqual(key, DocumentKey(document: document([("x", 1)]), index: 4))
    }

    func testDocumentKeysOfDifferentTypesDoNotCollide() {
        let numeric = DocumentKey(document: document([("_id", 1)]), index: 0)
        let text = DocumentKey(document: document([("_id", "1")]), index: 0)
        XCTAssertNotEqual(numeric, text, "canonical extended JSON keeps 1 and \"1\" apart")
    }

    func testViewModesMapOntoRealCommands() {
        XCTAssertEqual(DocumentViewMode.table.command, .viewTable)
        XCTAssertEqual(DocumentViewMode.json.command, .viewJSON)
        XCTAssertEqual(DocumentViewMode.tree.command, .viewTree)
        for mode in DocumentViewMode.allCases {
            XCTAssertNotNil(Shortcuts.shortcut(for: mode.command), "\(mode.title) needs a real shortcut")
            XCTAssertFalse(mode.owningModule.isEmpty)
        }
    }

    func testQueryPhaseAccessors() {
        XCTAssertTrue(QueryPhase.running(elapsedMS: 12).isRunning)
        XCTAssertEqual(QueryPhase.running(elapsedMS: 12).elapsedMS, 12)
        XCTAssertNil(QueryPhase.loaded.elapsedMS)
        XCTAssertEqual(QueryPhase.error(.timeout).error, .timeout)
        XCTAssertNil(QueryPhase.loaded.error)
    }

    func testResultRangeTextDescribesTheWindow() {
        let model = DocumentsPreviewFixtures.model()
        model.installPreviewState(
            page: QueryPage(
                docs: DocumentsPreviewFixtures.documents(),
                executionMS: 24,
                page: PageSpec(skip: 150, limit: 50)
            ),
            count: CountResult(value: 1_248_003, isEstimate: true, strategy: .capped, elapsedMS: 61)
        )
        // The total is rendered by `CountResult.displayText`, which groups digits with the
        // process locale — so the expectation is built the same way rather than hard-coded.
        let total = CountResult(value: 1_248_003, isEstimate: true, strategy: .capped, elapsedMS: 61).displayText
        XCTAssertEqual(model.resultRangeText, "151–158 of \(total) · 24 ms")
    }

    func testResultRangeTextOfAnEmptyPage() {
        let model = DocumentsPreviewFixtures.model()
        model.installPreviewState(
            page: QueryPage(docs: [], executionMS: 4, page: PageSpec(skip: 0, limit: 50)),
            count: CountResult(value: 0, isEstimate: false, strategy: .exact, elapsedMS: 2)
        )
        XCTAssertEqual(model.resultRangeText, "0 of 0 · 4 ms")
        XCTAssertTrue(model.isEmptyResult)
        XCTAssertFalse(model.canGoNextPage)
        XCTAssertFalse(model.canGoPreviousPage)
    }

    func testPagingButtonsFollowTheWindow() {
        let model = DocumentsPreviewFixtures.model()
        model.installPreviewState(
            page: QueryPage(
                docs: Array(repeating: BSONDocument(), count: 50),
                executionMS: 5,
                page: PageSpec(skip: 0, limit: 50)
            )
        )
        XCTAssertFalse(model.canGoPreviousPage, "‹ is off on the first page")
        XCTAssertTrue(model.canGoNextPage, "a full page means there is probably another")

        model.installPreviewState(
            page: QueryPage(
                docs: Array(repeating: BSONDocument(), count: 12),
                executionMS: 5,
                page: PageSpec(skip: 50, limit: 50)
            )
        )
        XCTAssertTrue(model.canGoPreviousPage)
        XCTAssertFalse(model.canGoNextPage, "a short page is the last one")
    }

    func testTabStatusTextCombinesCollectionStatsAndTheResultRange() throws {
        let model = DocumentsPreviewFixtures.loadedModel()
        let range = try XCTUnwrap(model.resultRangeText)
        XCTAssertEqual(
            model.tabStatusText,
            "orders · 1.2M docs · 6 indexes · 812 MB · \(range)"
        )
    }

    func testMongoshCommandSerialisesTheWholeQuery() {
        let model = DocumentsPreviewFixtures.model(filter: "{ status: \"shipped\" }")
        model.draft.sortText = "{ placedAt: -1 }"
        model.draft.skipText = "50"
        model.draft.limitText = "25"
        let command = model.mongoshCommand
        XCTAssertTrue(command.hasPrefix("db.orders.find("), command)
        XCTAssertTrue(command.contains(".sort("), command)
        XCTAssertTrue(command.contains(".skip(50)"), command)
        XCTAssertTrue(command.contains(".limit(25)"), command)
    }

    func testSupportedTabActionsIsRefresh() {
        let model = DocumentsPreviewFixtures.model()
        XCTAssertEqual(model.supportedTabActions(), [.refresh])
    }

    func testExplainIsDisabledUntilTheExplainModuleRegisters() {
        let model = DocumentsPreviewFixtures.model()
        XCTAssertEqual(model.canExplain, TabContentRegistry.isRegistered(.explain))
    }

    func testExplainHandoffDeliversASpecExactlyOnce() {
        let target = TabTarget(connectionID: UUID(), database: "shop", collection: "orders")
        let spec = QuerySpec(db: "shop", coll: "orders", filter: ["status": "shipped"])
        QueryExplainHandoff.shared.stage(spec, for: target)
        XCTAssertEqual(QueryExplainHandoff.shared.peek(for: target), spec)
        XCTAssertEqual(QueryExplainHandoff.shared.take(for: target), spec)
        XCTAssertNil(QueryExplainHandoff.shared.take(for: target), "a staged spec is consumed once")
    }
}

// MARK: - Presentation helpers

final class DocumentsPresentationTests: XCTestCase {

    func testElapsedTextSwitchesUnitAtOneSecond() {
        XCTAssertEqual(QueryBarView.elapsedText(240), "240 ms")
        XCTAssertEqual(QueryBarView.elapsedText(999), "999 ms")
        XCTAssertEqual(QueryBarView.elapsedText(1_420), "1.4 s")
    }

    func testHistoryDurationText() {
        XCTAssertEqual(QueryHistoryFormat.durationText(24), "24 ms")
        XCTAssertEqual(QueryHistoryFormat.durationText(1_500), "1.50 s")
    }

    func testHistoryFilterTextIsSingleLineAndTruncated() {
        let entry = QueryHistoryEntry(
            namespace: CollectionNamespace(database: "shop", collection: "orders"),
            filterText: "{\n  status: \"shipped\"\n}",
            durationMS: 4,
            resultCount: 1
        )
        XCTAssertEqual(QueryHistoryFormat.filterText(entry), "{ status: \"shipped\" }")

        let long = QueryHistoryEntry(
            namespace: CollectionNamespace(database: "shop", collection: "orders"),
            filterText: "{ $or: [ " + String(repeating: "{ a: 1 }, ", count: 40) + "] }",
            durationMS: 4,
            resultCount: 1
        )
        XCTAssertLessThanOrEqual(QueryHistoryFormat.filterText(long).count, 74)
    }

    func testHistoryMenuTitleCarriesTimingAndRowCount() {
        let entry = QueryHistoryEntry(
            namespace: CollectionNamespace(database: "shop", collection: "orders"),
            filterText: "{ status: \"shipped\" }",
            durationMS: 24,
            resultCount: 50
        )
        XCTAssertEqual(QueryHistoryFormat.menuTitle(entry), "{ status: \"shipped\" } · 24 ms · 50 rows")
    }

    func testCollectionStatusTextIsHumanReadable() {
        let text = QueryCountService.statusText(
            collection: "orders",
            stats: CollectionStats(
                documentCount: 1_248_003,
                averageObjectSize: 682,
                dataSize: 851_443_712,
                storageSize: 903_872_512,
                indexCount: 6,
                totalIndexSize: 141_557_760
            )
        )
        XCTAssertEqual(text, "orders · 1.2M docs · 6 indexes · 812 MB")
    }

    func testCollectionStatusTextSingularisesOneIndex() {
        let text = QueryCountService.statusText(
            collection: "tiny",
            stats: CollectionStats(
                documentCount: 3,
                averageObjectSize: 40,
                dataSize: 120,
                storageSize: 4_096,
                indexCount: 1,
                totalIndexSize: 4_096
            )
        )
        XCTAssertTrue(text.hasSuffix("1 index · 120 B"), text)
    }
}

// MARK: - Live execution (QRY-1, QRY-4, QRY-6)

@MainActor
final class DocumentsLiveTests: XCTestCase {

    private var harness: DocumentsSelfTests.Harness?

    override func tearDown() async throws {
        if let harness { await harness.tearDown() }
        harness = nil
    }

    private func makeHarness(
        configure: (SettingsStore) -> Void = { _ in }
    ) throws -> DocumentsSelfTests.Harness {
        let harness = try DocumentsSelfTests.makeHarness(configure: configure)
        self.harness = harness
        return harness
    }

    func testRunningTheSeededFilterReturnsAPageAndACount() async throws {
        let harness = try makeHarness()
        let model = harness.model
        model.start()
        try await DocumentsSelfTests.waitForLoad(model)

        XCTAssertEqual(model.documents.count, 50)
        XCTAssertEqual(model.phase, .loaded)
        XCTAssertGreaterThan(try XCTUnwrap(model.page).executionMS, 0)

        try await DocumentsSelfTests.wait("the count") { model.count != nil }
        XCTAssertGreaterThanOrEqual(
            try XCTUnwrap(model.count).value,
            Int64(DevServers.Seeded.ordersMinimumCount)
        )
        XCTAssertEqual(try XCTUnwrap(model.columns.first).field, "_id")
    }

    func testRelaxedObjectIdFilterMatchesOneDocument() async throws {
        let harness = try makeHarness()
        let model = harness.model
        model.start()
        try await DocumentsSelfTests.waitForLoad(model)

        let identifier = try XCTUnwrap(model.documents.first?["_id"] as? ObjectId)
        model.draft.filterText = "{ _id: ObjectId(\"\(identifier.hexString)\") }"
        model.run()
        try await DocumentsSelfTests.waitForLoad(model)
        XCTAssertEqual(model.documents.count, 1)
        XCTAssertEqual(model.documents.first?["_id"] as? ObjectId, identifier)
    }

    func testPagingMovesTheWindowAndDoesNotRecordHistory() async throws {
        let harness = try makeHarness()
        let model = harness.model
        model.draft.limitText = "10"
        model.draft.sortText = "{ _id: 1 }"
        model.start()
        try await DocumentsSelfTests.waitForLoad(model)
        let first = model.documents.compactMap { ($0["_id"] as? ObjectId)?.hexString }
        let recorded = harness.history.entries(for: model.namespace).count

        model.nextPage()
        try await DocumentsSelfTests.waitForLoad(model)
        let second = model.documents.compactMap { ($0["_id"] as? ObjectId)?.hexString }

        XCTAssertEqual(model.pageSkip, 10)
        XCTAssertEqual(second.count, 10)
        XCTAssertTrue(Set(first).isDisjoint(with: Set(second)))
        XCTAssertEqual(
            harness.history.entries(for: model.namespace).count,
            recorded,
            "paging is not a new query"
        )

        model.previousPage()
        try await DocumentsSelfTests.waitForLoad(model)
        XCTAssertEqual(model.pageSkip, 0)
    }

    func testAnInvalidFilterIsNeverSentToTheServer() async throws {
        let harness = try makeHarness()
        let model = harness.model
        model.start()
        try await DocumentsSelfTests.waitForLoad(model)
        let executionMS = try XCTUnwrap(model.page).executionMS

        model.draft.filterText = "{ status: }"
        model.run()
        XCTAssertFalse(model.phase.isRunning)
        XCTAssertEqual(model.page?.executionMS, executionMS)
        XCTAssertNotNil(model.caretRequest)
    }

    func testExactAndEstimatedCountsAgreeOnAFilteredSlice() async throws {
        let harness = try makeHarness()
        let spec = QuerySpec(
            db: DevServers.Seeded.shop,
            coll: DevServers.Seeded.ordersCollection,
            filter: ["status": "refunded"]
        )
        let exact = try await QueryCountService.count(
            session: harness.session,
            spec: spec,
            strategy: .exactThenEstimate,
            budgetMS: 30_000
        )
        let estimate = try await QueryCountService.count(
            session: harness.session,
            spec: spec,
            strategy: .alwaysEstimate,
            budgetMS: 30_000
        )
        XCTAssertGreaterThan(exact.value, 0)
        XCTAssertEqual(estimate.strategy, .capped)
        if !estimate.isEstimate {
            XCTAssertEqual(estimate.value, exact.value, "below the cap the estimate is exact")
        }
    }

    func testEmptyFilterEstimateComesFromCollectionMetadata() async throws {
        let harness = try makeHarness()
        let result = try await QueryCountService.estimate(
            session: harness.session,
            spec: QuerySpec(db: DevServers.Seeded.shop, coll: DevServers.Seeded.ordersCollection),
            budgetMS: 30_000
        )
        XCTAssertEqual(result.strategy, .metadata)
        XCTAssertTrue(result.isEstimate)
        XCTAssertGreaterThanOrEqual(result.value, Int64(DevServers.Seeded.ordersMinimumCount))
    }

    func testCollectionStatsReadRealStorageNumbers() async throws {
        let harness = try makeHarness()
        let stats = try await QueryCountService.collectionStats(
            session: harness.session,
            db: DevServers.Seeded.shop,
            coll: DevServers.Seeded.ordersCollection
        )
        XCTAssertGreaterThanOrEqual(stats.documentCount, Int64(DevServers.Seeded.ordersMinimumCount))
        XCTAssertGreaterThan(stats.dataSize, 0)
        XCTAssertGreaterThan(stats.storageSize, 0)
        XCTAssertGreaterThanOrEqual(stats.indexCount, 1)
    }

    func testHistoryRecordsEveryDistinctRunAndReplaysIt() async throws {
        let harness = try makeHarness()
        let model = harness.model
        model.draft.filterText = "{ status: \"shipped\" }"
        model.start()
        try await DocumentsSelfTests.waitForLoad(model)

        let entry = try XCTUnwrap(harness.history.entries(for: model.namespace).first)
        XCTAssertEqual(entry.filterText, "{ status: \"shipped\" }")
        XCTAssertGreaterThan(entry.durationMS, 0)
        XCTAssertEqual(entry.resultCount, model.documents.count)

        model.draft.filterText = "{ }"
        model.run()
        try await DocumentsSelfTests.waitForLoad(model)
        XCTAssertEqual(harness.history.entries(for: model.namespace).count, 2)

        model.apply(entry)
        try await DocumentsSelfTests.waitForLoad(model)
        XCTAssertEqual(model.draft.filterText, "{ status: \"shipped\" }")
        XCTAssertFalse(model.documents.isEmpty)
    }

    func testCancelStopsTheServerOperation() async throws {
        let harness = try makeHarness()
        let model = harness.model
        model.draft.filterText =
            "{ $where: \"var x = 0; for (var i = 0; i < 20000; i++) { x += i; } return false;\" }"
        model.draft.maxTimeMSText = "20000"
        model.run()

        try await DocumentsSelfTests.wait("a visibly running query", seconds: 10) {
            model.phase.isRunning && (model.phase.elapsedMS ?? 0) > 400
        }

        let probe = MongoSession(profile: harness.profile, secret: nil)
        let namespace = model.namespaceText
        let running = try await probe.currentOps().filter { $0.namespace == namespace }
        XCTAssertFalse(running.isEmpty, "currentOp should show the scan we just started")

        model.cancel()
        XCTAssertEqual(model.phase, .idle)

        var remaining = running
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            remaining = try await probe.currentOps().filter { $0.namespace == namespace }
            if remaining.isEmpty { break }
            try? await Task.sleep(nanoseconds: 250_000_000)
        }
        await probe.disconnect()
        XCTAssertTrue(remaining.isEmpty, "the server operation should have been killed")
    }

    func testAServerTimeoutBecomesARetryableErrorState() async throws {
        let harness = try makeHarness()
        let model = harness.model
        model.draft.filterText =
            "{ $where: \"var x = 0; for (var i = 0; i < 20000; i++) { x += i; } return false;\" }"
        model.draft.maxTimeMSText = "700"
        model.run()

        try await DocumentsSelfTests.wait("the timeout", seconds: 30) {
            if case .error = model.phase { return true }
            return false
        }
        let error = try XCTUnwrap(model.phase.error)
        XCTAssertEqual(error, .timeout)
        XCTAssertTrue(error.isRetryable)
        XCTAssertNil(model.count)
    }
}
