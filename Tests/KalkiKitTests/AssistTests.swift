import Foundation
import MongoKitten
import XCTest

@testable import KalkiKit

/// Query assistance (QRY-5) — the pure core.
///
/// Context resolution, snippet expansion and the vocabulary are all total functions over a string
/// and a caret offset, so they can be pinned down exactly. That is deliberate: the AppKit panel on
/// top is thin, and everything that can be wrong about a suggestion is decided here.
final class AssistTests: XCTestCase {

    // MARK: - Helpers

    /// Resolves at the caret marked by `⌶` in `marked`, which is removed before resolution.
    private func resolve(
        _ marked: String,
        dialect: QueryDialect = .findFilter,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> QueryContext.Resolved {
        guard let caret = marked.firstIndex(of: "⌶") else {
            XCTFail("the fixture needs a ⌶ to mark the caret", file: file, line: line)
            return .empty
        }
        let offset = marked.distance(from: marked.startIndex, to: caret)
        let text = marked.replacingOccurrences(of: "⌶", with: "")
        return QueryContext.resolve(text: text, caret: offset, dialect: dialect)
    }

    // MARK: - Key positions

    func testAnEmptyObjectIsAKeyPosition() {
        let context = resolve("{ ⌶ }")
        XCTAssertEqual(context.slot, .key(container: .object))
        XCTAssertEqual(context.prefix, "")
        XCTAssertTrue(context.path.isEmpty)
    }

    func testAHalfTypedKeyReportsItsPrefixAndTheRangeItReplaces() {
        let context = resolve("{ stat⌶ }")
        XCTAssertEqual(context.slot, .key(container: .object))
        XCTAssertEqual(context.prefix, "stat")
        // Accepting must replace the whole word, not append to it.
        XCTAssertEqual(context.replacementRange, 2 ..< 6)
    }

    func testACaretInTheMiddleOfAKeyStillReplacesTheWholeWord() {
        let context = resolve("{ st⌶atus: 1 }")
        XCTAssertEqual(context.prefix, "st")
        XCTAssertEqual(context.replacementRange, 2 ..< 8)
    }

    func testAfterACommaWeAreBackToExpectingAKey() {
        let context = resolve("{ status: \"paid\", ⌶ }")
        XCTAssertEqual(context.slot, .key(container: .object))
    }

    // MARK: - Value positions

    func testAfterAColonWeExpectAValueAndKnowTheField() {
        let context = resolve("{ status: ⌶ }")
        XCTAssertEqual(context.slot, .value(field: "status", op: nil))
    }

    func testNestedOperatorCarriesBothTheFieldAndTheOperator() {
        let context = resolve("{ total: { $gt: ⌶ } }")
        XCTAssertEqual(context.slot, .value(field: "total", op: "$gt"))
    }

    func testAFullyTypedValueOffersNothingUntilAComma() {
        // The only legal next characters are `,` and `}`; suggesting a value here would be noise.
        XCTAssertEqual(resolve("{ status: \"paid\"⌶ }").slot, .none)
        XCTAssertEqual(resolve("{ total: 100⌶ }").slot, .none)
    }

    // MARK: - Nesting and paths

    func testNestedObjectsBuildADottedPath() {
        let context = resolve("{ customer: { address: { ⌶ } } }")
        XCTAssertEqual(context.path, ["customer", "address"])
        XCTAssertEqual(context.slot, .key(container: .object))
    }

    func testAnOperatorKeyIsNotPartOfTheFieldPath() {
        // `$elemMatch` is an operator, not a field — it must not appear in `items.$elemMatch.sku`.
        let context = resolve("{ items: { $elemMatch: { ⌶ } } }")
        XCTAssertEqual(context.path, ["items"])
        XCTAssertEqual(context.slot, .key(container: .object))
    }

    func testTheNearestFieldSkipsOperatorsButTheNearestOperatorDoesNot() {
        let context = resolve("{ items: { $elemMatch: { sku: ⌶ } } }")
        XCTAssertEqual(context.slot, .value(field: "sku", op: nil))
    }

    func testArraysAreValuePositions() {
        let context = resolve("{ status: { $in: [⌶] } }")
        XCTAssertEqual(context.slot, .value(field: "status", op: "$in"))
        XCTAssertEqual(context.containers.last, .array)
    }

    // MARK: - Strings

    func testInsideAQuotedKeyWeStillCompleteFieldNames() {
        let context = resolve("{ \"stat⌶\" }")
        XCTAssertEqual(context.slot, .string(field: nil, op: nil, isKeyPosition: true))
        XCTAssertEqual(context.prefix, "stat")
        // The quotes stay; only the body is replaced.
        XCTAssertEqual(context.replacementRange, 3 ..< 7)
    }

    func testInsideAValueStringTheFieldIsKnown() {
        let context = resolve("{ status: \"pa⌶\" }")
        guard case .string(let field, _, let isKey) = context.slot else {
            return XCTFail("expected a string slot, got \(context.slot)")
        }
        XCTAssertEqual(field, "status")
        XCTAssertFalse(isKey)
    }

    func testAnUnterminatedStringIsStillRecognisedAsAString() {
        // The common case: the user has typed the opening quote and nothing has closed it.
        let context = resolve("{ status: \"pa⌶")
        guard case .string = context.slot else {
            return XCTFail("expected a string slot, got \(context.slot)")
        }
        XCTAssertEqual(context.prefix, "pa")
    }

    func testTheCaretPastAClosingQuoteIsNoLongerInsideTheString() {
        let context = resolve("{ status: \"paid\"⌶ }")
        XCTAssertEqual(context.slot, .none)
    }

    // MARK: - Helper calls

    func testInsideAHelperCallNothingGenericIsOffered() {
        let context = resolve("{ _id: ObjectId(\"⌶\") }")
        XCTAssertEqual(context.slot, .helperArgument(name: "ObjectId"))
        XCTAssertFalse(context.acceptsCompletions)
    }

    // MARK: - Malformed input
    //
    // The user is mid-keystroke almost all the time, so none of this is an error case.

    func testUnbalancedBracesDoNotDerailResolution() {
        XCTAssertEqual(resolve("{ a: { b: ⌶").slot, .value(field: "b", op: nil))
        XCTAssertEqual(resolve("{ a: 1 } } { ⌶").slot, .key(container: .object))
    }

    func testEmptyTextResolvesToNothingRatherThanCrashing() {
        let context = QueryContext.resolve(text: "", caret: 0, dialect: .findFilter)
        XCTAssertEqual(context.slot, .none)
        XCTAssertEqual(context.replacementRange, 0 ..< 0)
    }

    func testACaretPastTheEndIsClampedNotTrapped() {
        let context = QueryContext.resolve(text: "{ }", caret: 9_999, dialect: .findFilter)
        XCTAssertEqual(context.replacementRange.lowerBound, 3)
    }

    func testResolvingAtEveryOffsetOfARealisticFilterNeverTraps() {
        let text = "{ status: \"paid\", total: { $gt: 100 }, items: { $elemMatch: { sku: /^AB-/i } } }"
        for caret in 0 ... text.count {
            _ = QueryContext.resolve(text: text, caret: caret, dialect: .findFilter)
        }
    }

    // MARK: - Unicode

    func testCharacterOffsetsSurviveEmoji() {
        // Character offsets, not UTF-16 — an emoji in a filter must not shift the replacement.
        let context = resolve("{ name: \"🎉\", stat⌶ }")
        XCTAssertEqual(context.prefix, "stat")
        let text = "{ name: \"🎉\", stat }"
        let characters = Array(text)
        XCTAssertEqual(String(characters[context.replacementRange]), "stat")
    }

    // MARK: - Snippets

    func testAPlainSnippetInsertsTheFallbackAndHasNoStops() {
        let expansion = Snippet.plain.expanded(fallback: "$exists")
        XCTAssertEqual(expansion.text, "$exists")
        XCTAssertTrue(expansion.stops.isEmpty)
    }

    func testElemMatchArrivesAsAWholeShapeWithItsPlaceholdersSelected() {
        let expansion = Snippet("$elemMatch: { ${1:field}: ${2:value} }").expanded()
        XCTAssertEqual(expansion.text, "$elemMatch: { field: value }")
        XCTAssertEqual(expansion.stops.count, 2)
        let characters = Array(expansion.text)
        XCTAssertEqual(String(characters[expansion.stops[0]]), "field")
        XCTAssertEqual(String(characters[expansion.stops[1]]), "value")
    }

    func testMongoOperatorsPassThroughUntouchedBecauseOnlyDollarBraceStartsAPlaceholder() {
        // `$gt` and `$$ROOT` must survive verbatim — this is why the syntax needs the brace.
        let expansion = Snippet("$expr: { $gt: [\"$$ROOT.a\", ${1:0}] }").expanded()
        XCTAssertEqual(expansion.text, "$expr: { $gt: [\"$$ROOT.a\", 0] }")
        XCTAssertEqual(expansion.stops.count, 1)
    }

    func testStopsAreVisitedInNumberOrderNotTemplateOrder() {
        let expansion = Snippet("${2:second} ${1:first}").expanded()
        let characters = Array(expansion.text)
        XCTAssertEqual(String(characters[expansion.stops[0]]), "first")
        XCTAssertEqual(String(characters[expansion.stops[1]]), "second")
    }

    func testTheFinalCaretStopSortsLastWhereverItAppears() {
        let expansion = Snippet("${0}a${1:x}").expanded()
        XCTAssertEqual(expansion.text, "ax")
        XCTAssertEqual(expansion.stops.count, 2)
        let characters = Array(expansion.text)
        XCTAssertEqual(String(characters[expansion.stops[0]]), "x")
        XCTAssertEqual(expansion.stops[1], 0 ..< 0)
    }

    func testAnEmptyPlaceholderIsAZeroWidthStop() {
        let expansion = Snippet("$size: ${1:}").expanded()
        XCTAssertEqual(expansion.text, "$size: ")
        XCTAssertEqual(expansion.stops, [7 ..< 7])
    }

    func testAMalformedPlaceholderIsLeftVisiblyLiteralRatherThanSwallowed() {
        let expansion = Snippet("${notanumber}").expanded()
        XCTAssertEqual(expansion.text, "${notanumber}")
        XCTAssertTrue(expansion.stops.isEmpty)
    }

    // MARK: - Vocabulary

    func testEveryTermsSnippetExpandsToTextStartingWithItsOwnName() {
        // A snippet that inserts something other than the term you clicked is a lie.
        for kind in QueryTerm.Kind.allCases {
            for term in QueryVocabulary.terms(ofKind: kind) where !term.snippet.isPlain {
                let text = term.insertion().text
                XCTAssertTrue(
                    text.hasPrefix(term.name) || text.contains(term.name),
                    "\(term.name) inserts \"\(text)\", which does not contain its own name"
                )
            }
        }
    }

    func testNoTermIsListedTwiceWithinOneDialect() {
        for dialect in QueryDialect.allCases {
            let names = QueryVocabulary.terms(for: dialect).map(\.name)
            XCTAssertEqual(
                names.count, Set(names).count,
                "\(dialect.rawValue) offers a duplicate term: "
                    + "\(names.filter { name in names.filter { $0 == name }.count > 1 })"
            )
        }
    }

    func testEveryTermHasASummaryThatReadsAsASentence() {
        for kind in QueryTerm.Kind.allCases {
            for term in QueryVocabulary.terms(ofKind: kind) {
                XCTAssertFalse(term.summary.isEmpty, "\(term.name) has no summary")
                XCTAssertTrue(
                    term.summary.hasSuffix(".") || term.summary.hasSuffix("…"),
                    "\(term.name)'s summary is not a sentence: \(term.summary)"
                )
            }
        }
    }

    func testAggregationStagesAreSourcedFromThePickerSoTheyCannotDrift() {
        let stageNames = Set(QueryVocabulary.aggregationStages.map(\.name))
        let pickerNames = Set(AggregationOperator.all.map(\.name))
        XCTAssertEqual(stageNames, pickerNames)

        // And the text inserted is byte-identical to what the "＋ Add Stage" picker inserts.
        for operation in AggregationOperator.all {
            let term = QueryVocabulary.aggregationStages.first { $0.name == operation.name }
            XCTAssertEqual(term?.insertion().text, operation.template, operation.name)
        }
    }

    func testEveryTypeHelperIsOneTheRelaxedParserActuallyAccepts() {
        // Suggesting a constructor the parser would reject would be worse than suggesting nothing.
        for term in QueryVocabulary.typeHelpers {
            XCTAssertNotNil(
                QuerySyntaxHighlighter.helperKinds[term.name],
                "\(term.name) is offered but the highlighter does not know it"
            )
        }
    }

    func testTheWriteStagesAreFlaggedAsWriting() {
        let writers = QueryVocabulary.aggregationStages.filter(\.writes).map(\.name)
        XCTAssertEqual(Set(writers), AggregationOperator.writeOperators)
    }

    func testFilterDialectDoesNotOfferUpdateOperators() {
        // `$set` in a find filter matches a field literally named "$set" — never what was meant.
        let names = Set(QueryVocabulary.terms(for: .findFilter).map(\.name))
        XCTAssertFalse(names.contains("$set"))
        XCTAssertFalse(names.contains("$inc"))
        XCTAssertTrue(names.contains("$elemMatch"))
    }

    func testUpdateDialectOffersTheWriteOperatorsAndNotQueryOnes() {
        let names = Set(QueryVocabulary.terms(for: .updateDocument).map(\.name))
        XCTAssertTrue(names.contains("$set"))
        XCTAssertTrue(names.contains("$push"))
        XCTAssertFalse(names.contains("$elemMatch"))
    }

    func testADocumentLiteralOffersNoOperatorsAtAll() {
        // Insert and Edit hold a document, not a query — every `$` key would be a mistake.
        let operators = QueryVocabulary.terms(for: .documentLiteral).filter { $0.name.hasPrefix("$") }
        XCTAssertTrue(operators.isEmpty, "documentLiteral offers \(operators.map(\.name))")
    }

    // MARK: - Field harvest

    func testHarvestReadsNestedPathsOffThePageWithNoServerCall() {
        let documents: [BSONDocument] = [
            ["_id": 1, "status": "paid", "customer": ["email": "a@b.c", "tier": "gold"] as BSONDocument],
            ["_id": 2, "status": "pending", "shippedAt": "2024-01-01"],
        ]
        let paths = FieldHarvest.paths(in: documents)
        XCTAssertEqual(
            paths,
            ["_id", "status", "customer", "customer.email", "customer.tier", "shippedAt"]
        )
    }

    func testHarvestReachesThroughArraysWithoutEmittingIndices() {
        // `items.0.sku` is not how a Mongo filter addresses an array — `items.sku` is.
        let documents: [BSONDocument] = [
            ["items": BSONDocument.array([
                ["sku": "A", "qty": 1] as BSONDocument,
                ["sku": "B", "qty": 2] as BSONDocument,
            ])],
        ]
        let paths = FieldHarvest.paths(in: documents)
        XCTAssertEqual(paths, ["items", "items.sku", "items.qty"])
        XCTAssertFalse(paths.contains { $0.contains(".0") })
    }

    func testHarvestCountsHowOftenEachFieldAppears() {
        let documents: [BSONDocument] = [
            ["a": 1, "b": 2],
            ["a": 1],
            ["a": 1],
        ]
        let frequencies = FieldHarvest.frequencies(in: documents)
        XCTAssertEqual(frequencies["a"], 3)
        XCTAssertEqual(frequencies["b"], 1)
    }

    func testHarvestRespectsItsCeilingOnPathologicalDocuments() {
        // Comfortably past the 400-path default ceiling. Building this document is quadratic in
        // BSON, so it stays only as large as the assertion needs.
        var wide = BSONDocument()
        for index in 0 ..< 600 { wide["field\(index)"] = index }
        XCTAssertEqual(FieldHarvest.paths(in: [wide]).count, FieldHarvest.defaultLimit)
        XCTAssertEqual(FieldHarvest.paths(in: [wide], limit: 50).count, 50)
    }

    // MARK: - Merging sources

    private func sources(
        dialect: QueryDialect = .findFilter,
        schema: [SchemaCache.Field] = [],
        indexes: [IndexKeyPath] = [],
        page: [String] = [],
        hasSchemaSample: Bool = false
    ) -> CompletionSources {
        let frequencies = Dictionary(uniqueKeysWithValues: page.map { ($0, 1) })
        return CompletionSources(
            dialect: dialect,
            fields: CompletionSources.merge(
                schema: schema,
                indexes: indexes,
                pageFrequencies: frequencies,
                pageOrder: page,
                pageDocumentCount: page.isEmpty ? 0 : 1
            ),
            hasSchemaSample: hasSchemaSample,
            namespace: "shop.orders"
        )
    }

    private func field(_ path: String, presence: Double = 1, types: String = "str") -> SchemaCache.Field {
        SchemaCache.Field(path: path, typeSummary: types, presenceFraction: presence, isMixedType: false)
    }

    private func indexKey(_ path: String, _ name: String, _ position: Int) -> IndexKeyPath {
        IndexKeyPath(path: path, indexName: name, position: position, isUnique: false, isHidden: false)
    }

    func testAFieldKnownToEverySourceAppearsOnceCarryingTheUnionOfWhatIsKnown() {
        let merged = CompletionSources.merge(
            schema: [field("status", presence: 0.9, types: "str")],
            indexes: [indexKey("status", "status_1", 0)],
            pageFrequencies: ["status": 2],
            pageOrder: ["status"],
            pageDocumentCount: 2
        )
        XCTAssertEqual(merged.count, 1)
        let candidate = try? XCTUnwrap(merged.first)
        XCTAssertEqual(candidate?.typeSummary, "str")
        XCTAssertEqual(candidate?.presenceFraction, 0.9)
        XCTAssertEqual(candidate?.indexPosition, 0)
        XCTAssertEqual(candidate?.provenance, [.schemaSample, .resultPage, .index])
    }

    func testAHiddenIndexDoesNotMakeAFieldLookIndexed() {
        // A hidden index is invisible to the planner, so claiming coverage would be a lie.
        let merged = CompletionSources.merge(
            indexes: [IndexKeyPath(path: "email", indexName: "email_1", position: 0,
                                   isUnique: false, isHidden: true)]
        )
        XCTAssertTrue(merged.isEmpty)
    }

    func testTheLeadingKeyOfSomeIndexBeatsATrailingOne() {
        let merged = CompletionSources.merge(
            indexes: [indexKey("placedAt", "compound", 1), indexKey("placedAt", "placedAt_1", 0)]
        )
        XCTAssertEqual(merged.first?.indexPosition, 0)
        XCTAssertEqual(merged.first?.indexName, "placedAt_1")
    }

    func testPageOnlyFieldsNeverClaimAPresencePercentage() {
        // 50 documents on screen is not a sample of a 1.2M-document collection.
        let merged = CompletionSources.merge(pageFrequencies: ["status": 2], pageDocumentCount: 2)
        XCTAssertNil(merged.first?.presenceFraction)
        XCTAssertNil(merged.first?.presenceText)
        XCTAssertEqual(merged.first?.pageWeight, 1)
    }

    func testTheFooterNeverClaimsMoreThanItHas() {
        XCTAssertEqual(sources().provenanceText, "operators only")
        XCTAssertEqual(sources(page: ["a"]).provenanceText, "fields from this page")
        XCTAssertEqual(
            sources(schema: [field("a")], page: ["a"], hasSchemaSample: true).provenanceText,
            "fields from sampled schema + this page"
        )
    }

    // MARK: - Engine

    private func complete(
        _ marked: String,
        dialect: QueryDialect = .findFilter,
        sources: CompletionSources? = nil
    ) -> CompletionList {
        let context = resolve(marked, dialect: dialect)
        return CompletionEngine.completions(
            for: context,
            sources: sources ?? CompletionSources.empty(dialect: dialect)
        )
    }

    func testTypingAKeyPrefixPutsTheMatchingFieldFirst() {
        let list = complete("{ stat⌶ }", sources: sources(page: ["_id", "status", "total"]))
        XCTAssertEqual(list.items.first?.label, "status")
    }

    func testAnIndexedFieldOutranksACommonerUnindexedOne() {
        let list = complete(
            "{ ⌶ }",
            sources: sources(
                schema: [field("customer.email", presence: 1.0), field("status", presence: 0.5)],
                indexes: [indexKey("status", "status_1", 0)],
                hasSchemaSample: true
            )
        )
        XCTAssertEqual(list.items.first?.label, "status")
        XCTAssertEqual(list.items.first?.indexBadge, "idx 1")
        XCTAssertEqual(list.items.first?.section, "Indexed fields")
    }

    func testATypedDollarMeansOperatorsOnlyAndSuppressesFieldNames() {
        let list = complete("{ $⌶ }", sources: sources(page: ["status"]))
        XCTAssertFalse(list.items.contains { $0.label == "status" })
        XCTAssertTrue(list.items.contains { $0.label == "$and" })
    }

    func testAnOperatorIsFoundWithoutTypingTheDollarFirst() {
        let list = complete("{ elem⌶ }")
        XCTAssertEqual(list.items.first?.label, "$elemMatch")
    }

    func testAcceptingAFieldInAKeySlotBringsItsColon() {
        let list = complete("{ stat⌶ }", sources: sources(page: ["status"]))
        XCTAssertEqual(list.items.first?.insertion.text, "status: value")
        XCTAssertEqual(list.items.first?.insertion.stops.count, 1)
    }

    func testADottedPathIsQuotedBecauseRelaxedJSONRequiresIt() {
        let list = complete("{ cust⌶ }", sources: sources(page: ["customer.email"]))
        XCTAssertEqual(list.items.first?.insertion.text, "\"customer.email\": value")
    }

    func testInsideANestedObjectFieldsReadRelativeToWhereYouAre() {
        let list = complete(
            "{ customer: { ⌶ } }",
            sources: sources(page: ["customer.email", "customer.tier", "status"])
        )
        XCTAssertEqual(list.items.map(\.label).prefix(2).sorted(), ["email", "tier"])
        // `status` is not reachable from inside `customer`.
        XCTAssertFalse(list.items.contains { $0.label == "status" })
    }

    func testAnOperatorInAValueSlotBringsItsOwnBraces() {
        // `{ total: $gt: 100 }` is not legal — accepting must produce `{ total: { $gt: value } }`.
        let list = complete("{ total: gt⌶ }")
        let gt = list.items.first { $0.label == "$gt" }
        XCTAssertEqual(gt?.insertion.text, "{ $gt: value }")
    }

    func testTheSameOperatorInAKeySlotDoesNotBringBraces() {
        let list = complete("{ total: { gt⌶ } }")
        let gt = list.items.first { $0.label == "$gt" }
        XCTAssertEqual(gt?.insertion.text, "$gt: value")
    }

    func testInsideQuotesNothingStructuralIsOffered() {
        // Inserting `{ $gt: … }` into the middle of a string would be nonsense.
        let list = complete("{ status: \"pa⌶\" }")
        XCTAssertTrue(list.items.allSatisfy { !$0.insertion.text.contains("{") })
    }

    func testInsideAHelperArgumentTheListIsEmpty() {
        XCTAssertTrue(complete("{ _id: ObjectId(\"⌶\") }").isEmpty)
    }

    func testAfterACompleteValueNothingIsSuggested() {
        XCTAssertTrue(complete("{ status: \"paid\"⌶ }").isEmpty)
    }

    func testTheSampleOfferAppearsOnlyWhileNoSchemaSampleExists() {
        XCTAssertTrue(complete("{ ⌶ }", sources: sources(page: ["a"])).offersSample)
        XCTAssertFalse(
            complete("{ ⌶ }", sources: sources(schema: [field("a")], hasSchemaSample: true))
                .offersSample
        )
    }

    func testTheUpdateDialectSuggestsWriteOperatorsAtTheTopLevel() {
        let list = complete("{ ⌶ }", dialect: .updateDocument, sources: sources(dialect: .updateDocument))
        XCTAssertTrue(list.items.contains { $0.label == "$set" })
    }

    func testRankingIsStableAcrossIdenticalInput() {
        // An unstable order would make the list jump under the cursor between keystrokes.
        let source = sources(page: ["alpha", "beta", "gamma", "delta"])
        let first = complete("{ ⌶ }", sources: source).items.map(\.id)
        let second = complete("{ ⌶ }", sources: source).items.map(\.id)
        XCTAssertEqual(first, second)
    }

    // MARK: - Index hints

    func testACompoundIndexKeepsItsKeyOrder() {
        // `{ status: 1, placedAt: -1 }` makes `status` filterable alone and `placedAt` only
        // alongside it. Flattening that to "both indexed" would be a hint that misleads.
        let index = IndexInfo(
            name: "status_1_placedAt_-1",
            key: ["status": 1, "placedAt": -1],
            isUnique: false,
            isSparse: false,
            isHidden: false
        )
        let paths = IndexHintCache.keyPaths(from: [index])
        XCTAssertEqual(paths.map(\.path), ["status", "placedAt"])
        XCTAssertEqual(paths.map(\.position), [0, 1])
        XCTAssertEqual(paths.map(\.badgeText), ["idx 1", "idx 2"])
    }

    func testAHiddenIndexIsCarriedThroughSoRankingCanIgnoreIt() {
        let index = IndexInfo(
            name: "email_1", key: ["email": 1],
            isUnique: false, isSparse: false, isHidden: true
        )
        XCTAssertEqual(IndexHintCache.keyPaths(from: [index]).first?.isHidden, true)
    }

    // MARK: - Settings

    @MainActor
    func testTurningAutocompleteOffActuallyReachesTheEditor() {
        // Before this feature the setting was persisted and read by nothing at all — the pane
        // described behaviour the app did not have.
        let settings = SettingsStore.shared
        let original = settings.autocompleteEnabled
        defer { settings.autocompleteEnabled = original }

        settings.autocompleteEnabled = false
        XCTAssertFalse(AssistContext(dialect: .findFilter, isEnabled: settings.autocompleteEnabled).isEnabled)
        settings.autocompleteEnabled = true
        XCTAssertTrue(AssistContext(dialect: .findFilter, isEnabled: settings.autocompleteEnabled).isEnabled)
    }

    // MARK: - Offsets

    @MainActor
    func testUTF16AndCharacterOffsetsRoundTripThroughEmoji() {
        let text = "{ a: \"🎉🎉\", b: 1 }"
        for character in 0 ... text.count {
            let utf16 = QuerySyntaxHighlighter.utf16Offset(ofCharacter: character, in: text)
            XCTAssertEqual(
                CompletionController.characterOffset(ofUTF16: utf16, in: text),
                character,
                "character offset \(character) did not survive the round trip"
            )
        }
    }

    @MainActor
    func testACaretInsideASurrogatePairRoundsDownRatherThanTrapping() {
        let text = "🎉"
        XCTAssertEqual(CompletionController.characterOffset(ofUTF16: 1, in: text), 0)
    }

    // MARK: - Scan warning (QRY-5 slice 2)

    /// `{ status: 1, placedAt: -1 }` plus a unique index on `email`.
    private let planIndexes: [IndexKeyPath] = [
        IndexKeyPath(path: "_id", indexName: "_id_", position: 0, isUnique: true, isHidden: false),
        IndexKeyPath(path: "status", indexName: "status_1_placedAt_-1", position: 0,
                     isUnique: false, isHidden: false),
        IndexKeyPath(path: "placedAt", indexName: "status_1_placedAt_-1", position: 1,
                     isUnique: false, isHidden: false),
    ]

    private func scan(_ filter: BSONDocument, count: Int64 = 1_200_000) -> QueryPlanHint.ScanWarning? {
        QueryPlanHint.warning(filter: filter, indexes: planIndexes, documentCount: count)
    }

    func testAnUnindexedFieldIsReportedWithTheCollectionSize() {
        let warning = scan(["customer.email": "a@b.c"])
        XCTAssertEqual(warning?.fields, ["customer.email"])
        XCTAssertEqual(
            warning?.message,
            "customer.email is not indexed — this filter reads all 1.2M documents."
        )
    }

    func testALeadingIndexKeyIsNotWarnedAbout() {
        XCTAssertNil(scan(["status": "paid"]))
    }

    func testTrailingKeyOfACompoundIndexCannotStartAScan() {
        // `{ status: 1, placedAt: -1 }` makes `placedAt` alone useless to the planner. Reporting
        // it as indexed is the exact hint that sends someone away thinking their query is fine.
        XCTAssertEqual(scan(["placedAt": 1])?.fields, ["placedAt"])
    }

    func testOneUsableIndexIsEnoughForAnImplicitAnd() {
        XCTAssertNil(scan(["customer.email": "a@b.c", "status": "paid"]))
    }

    func testExplicitAndBehavesLikeTheImplicitOne() {
        let covered: BSONDocument = ["$and": [["customer.email": "a"] as BSONDocument,
                                              ["status": "paid"] as BSONDocument]]
        XCTAssertNil(scan(covered))

        let uncovered: BSONDocument = ["$and": [["customer.email": "a"] as BSONDocument,
                                                ["note": "x"] as BSONDocument]]
        XCTAssertEqual(scan(uncovered)?.fields, ["customer.email", "note"])
    }

    func testAnOrIsOnlyAsFastAsItsWorstBranch() {
        // Unlike `$and`, every `$or` branch needs its own index — one that lacks one drags the
        // whole query into a collection scan, however good the others are.
        let filter: BSONDocument = ["$or": [["status": "paid"] as BSONDocument,
                                            ["note": "x"] as BSONDocument]]
        XCTAssertEqual(scan(filter)?.fields, ["note"])
    }

    func testAFullyIndexedOrIsQuiet() {
        let filter: BSONDocument = ["$or": [["status": "paid"] as BSONDocument,
                                            ["_id": 1] as BSONDocument]]
        XCTAssertNil(scan(filter))
    }

    func testTheSameFieldIsNamedOnceHoweverOftenItAppears() {
        let filter: BSONDocument = ["$or": [["note": "x"] as BSONDocument,
                                            ["note": "y"] as BSONDocument]]
        XCTAssertEqual(scan(filter)?.fields, ["note"])
    }

    func testNothingIsSaidWithoutConfidence() {
        // Each of these would be a warning fired on a guess, which is worse than silence.
        XCTAssertNil(scan([:]), "an empty filter asks for everything on purpose")
        XCTAssertNil(scan(["note": "x"], count: 500), "a small collection is not worth interrupting")
        XCTAssertNil(
            QueryPlanHint.warning(filter: ["note": "x"], indexes: planIndexes, documentCount: nil),
            "the collection size is unknown"
        )
        XCTAssertNil(
            QueryPlanHint.warning(filter: ["note": "x"], indexes: [], documentCount: 1_000_000),
            "the indexes have never been fetched"
        )
        XCTAssertNil(scan(["$where": "this.a > 1"]), "$where is planned in ways this does not model")
        XCTAssertNil(scan(["$text": ["$search": "hat"] as BSONDocument]), "$text has its own index kind")
        XCTAssertNil(scan(["$expr": ["$gt": ["$total", 10] as BSONDocument] as BSONDocument]))
        XCTAssertNil(scan(["$sampleRate": 0.1]), "an operator this does not know")
    }

    func testAHiddenIndexCannotSuppressTheWarning() {
        // A hidden index is invisible to the planner, so it must be invisible here too.
        let hidden = [IndexKeyPath(path: "note", indexName: "note_1", position: 0,
                                   isUnique: false, isHidden: true)]
        XCTAssertEqual(
            QueryPlanHint.warning(filter: ["note": "x"], indexes: hidden, documentCount: 1_000_000)?
                .fields,
            nil,
            "with no visible index at all there is nothing to compare against"
        )

        let mixed = hidden + planIndexes
        XCTAssertEqual(
            QueryPlanHint.warning(filter: ["note": "x"], indexes: mixed, documentCount: 1_000_000)?
                .fields,
            ["note"]
        )
    }

    func testTheAdviceNamesEveryFieldThatWouldFixIt() {
        let warning = scan(["customer.email": "a", "note": "x"])
        let advice = try? XCTUnwrap(warning?.advice)
        XCTAssertEqual(
            advice,
            "Add an index whose first key is customer.email or note, "
                + "or narrow the filter to a field that already has one."
        )
    }

    func testListPhrasingReadsAsASentence() {
        XCTAssertEqual(ListPhrase.and([]), "")
        XCTAssertEqual(ListPhrase.and(["a"]), "a")
        XCTAssertEqual(ListPhrase.and(["a", "b"]), "a and b")
        XCTAssertEqual(ListPhrase.or(["a", "b", "c"]), "a, b or c")
    }

    func testEveryRowSaysWhatKindOfThingItIs() {
        // "Is this a key, is this a keyword" must be answerable without inference.
        let list = complete("{ ⌶ }", sources: sources(page: ["status"]))
        XCTAssertFalse(list.items.isEmpty)
        for item in list.items {
            XCTAssertFalse(item.role.tag.isEmpty)
            XCTAssertTrue(item.accessibilityText.contains(item.label))
        }
    }
}
