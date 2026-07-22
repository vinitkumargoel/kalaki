import Foundation
import MongoKitten
import XCTest

@testable import KalakiKit

// MARK: - Draft parsing and role rules (CRUD-1, CRUD-2, CRUD-5)

final class DocumentDraftTests: XCTestCase {

    func testInsertDraftReportsFieldCount() {
        let draft = DocumentDraft(role: .insert, text: "{ a: 1, b: \"two\", c: null }")
        XCTAssertTrue(draft.status.isValid)
        XCTAssertEqual(draft.status.message, "Valid document · 3 fields")
        XCTAssertNil(draft.status.position)
    }

    func testSingularFieldCount() {
        let draft = DocumentDraft(role: .insert, text: "{ a: 1 }")
        XCTAssertEqual(draft.status.message, "Valid document · 1 field")
    }

    func testEmptyTextIsRejectedWithGuidance() {
        let draft = DocumentDraft(role: .insert, text: "   \n  ")
        XCTAssertFalse(draft.status.isValid)
        XCTAssertEqual(draft.status.message, "Enter a document. `{ }` inserts an empty one.")
    }

    func testBrokenTextCarriesTheParserPosition() {
        let draft = DocumentDraft(role: .insert, text: "{ a: 1, b: }")
        XCTAssertFalse(draft.status.isValid)
        XCTAssertNotNil(draft.status.position)
    }

    func testReplacementBodyRefusesAnIdentifier() {
        let draft = DocumentDraft(role: .replacementBody, text: "{\n  _id: 5,\n  a: 1\n}")
        XCTAssertFalse(draft.status.isValid)
        XCTAssertTrue(draft.status.message.hasPrefix("_id cannot be changed here"))
        XCTAssertEqual(draft.status.position, 4)
    }

    func testReplacementBodyAcceptsEverythingElse() {
        let draft = DocumentDraft(role: .replacementBody, text: "{ status: \"paid\" }")
        XCTAssertTrue(draft.status.isValid)
    }

    func testUpdateDraftRequiresOperators() {
        let plain = DocumentDraft(role: .updateOperators, text: "{ status: \"paid\" }")
        XCTAssertFalse(plain.status.isValid)
        XCTAssertTrue(plain.status.message.contains("not an update operator"))
        XCTAssertEqual(plain.status.position, 2)

        let empty = DocumentDraft(role: .updateOperators, text: "{ }")
        XCTAssertFalse(empty.status.isValid)
        XCTAssertTrue(empty.status.message.contains("at least one operator"))

        let operators = DocumentDraft(role: .updateOperators, text: "{ $unset: { a: \"\" }, $set: { b: 1 } }")
        XCTAssertTrue(operators.status.isValid)
        XCTAssertEqual(operators.status.message, "Valid update · $set, $unset")
    }

    func testDirtyTrackingFollowsTheBaseline() {
        var draft = DocumentDraft(role: .insert, text: "{ a: 1 }")
        XCTAssertFalse(draft.isDirty)
        draft.text = "{ a: 2 }"
        XCTAssertTrue(draft.isDirty)
        draft.markClean()
        XCTAssertFalse(draft.isDirty)
        draft.text = "{ a: 1 }"
        XCTAssertTrue(draft.isDirty, "reverting to the original text is still a change from the saved baseline")
    }

    func testKeyOffsetFindsQuotedAndBareNames() {
        XCTAssertEqual(DocumentDraft.offset(ofKey: "_id", in: "{ \"_id\": 1 }"), 2)
        XCTAssertEqual(DocumentDraft.offset(ofKey: "_id", in: "{ _id: 1 }"), 2)
        XCTAssertNil(DocumentDraft.offset(ofKey: "zzz", in: "{ _id: 1 }"))
    }
}

// MARK: - Editor text helpers (CRUD-2, CRUD-4)

final class DocumentEditorTextTests: XCTestCase {

    private func sample() -> BSONDocument {
        var document: BSONDocument = [:]
        document["_id"] = ObjectId("68a1f0c2b41d9e2f3b9e4d1a")
        document["status"] = "pending"
        document["qty"] = Int32(3)
        return document
    }

    func testBodyDropsTheIdentifierAndKeepsOrder() {
        let body = DocumentEditorText.body(of: sample())
        XCTAssertEqual(body.keys, ["status", "qty"])
    }

    func testCloneTextHasNoIdentifier() {
        let text = DocumentEditorText.cloneText(of: sample())
        XCTAssertFalse(text.contains("_id"))
        XCTAssertTrue(text.contains("pending"))
    }

    func testCloneOfAnIdentifierOnlyDocumentSeedsTheEmptyDocument() {
        var document: BSONDocument = [:]
        document["_id"] = ObjectId()
        XCTAssertEqual(DocumentEditorText.cloneText(of: document), DocumentEditorText.emptySeed)
    }

    func testReplacementPutsTheIdentifierFirstAndCannotBeOverridden() {
        let identifier = ObjectId()
        let replacement = DocumentEditorText.replacement(
            id: identifier,
            body: ["_id": "spoofed", "status": "paid"] as BSONDocument
        )
        XCTAssertEqual(replacement.keys.first, "_id")
        XCTAssertEqual(replacement["_id"] as? ObjectId, identifier)
        XCTAssertEqual(replacement["status"] as? String, "paid")
    }

    func testFingerprintIsTypeAndOrderExact() {
        let a: BSONDocument = ["n": Int32(1)]
        let b: BSONDocument = ["n": Int(1)]
        let c: BSONDocument = ["n": Double(1)]
        XCTAssertNotEqual(DocumentEditorText.fingerprint(a), DocumentEditorText.fingerprint(b))
        XCTAssertNotEqual(DocumentEditorText.fingerprint(a), DocumentEditorText.fingerprint(c))

        let forward: BSONDocument = ["a": Int32(1), "b": Int32(2)]
        let reversed: BSONDocument = ["b": Int32(2), "a": Int32(1)]
        XCTAssertNotEqual(DocumentEditorText.fingerprint(forward), DocumentEditorText.fingerprint(reversed))

        XCTAssertEqual(DocumentEditorText.fingerprint(sample()), DocumentEditorText.fingerprint(sample()))
    }

    func testEqualityGuardRejectsUnqueryableFieldNames() {
        XCTAssertTrue(DocumentEditorText.canGuardWithEquality(["a": Int32(1), "b_c": Int32(2)]))
        XCTAssertFalse(DocumentEditorText.canGuardWithEquality(["a.b": Int32(1)]))
        XCTAssertFalse(DocumentEditorText.canGuardWithEquality(["$where": Int32(1)]))
    }

    func testIdentifierTextIsBareHexForObjectIdsAndShellJSONOtherwise() {
        let identifier = ObjectId("68a1f0c2b41d9e2f3b9e4d1a")!
        XCTAssertEqual(DocumentEditorText.identifierText(identifier), "68a1f0c2b41d9e2f3b9e4d1a")
        XCTAssertEqual(DocumentEditorText.identifierText("abc"), "\"abc\"")
        XCTAssertEqual(DocumentEditorText.identifierText(Int32(7)), "7")
    }
}

// MARK: - Conflict detection (CRUD-2)

@MainActor
final class DocumentConflictTests: XCTestCase {

    func testChangedFieldsCoverEditsAdditionsAndRemovals() {
        var loaded: BSONDocument = [:]
        loaded["_id"] = Int32(1)
        loaded["status"] = "pending"
        loaded["qty"] = Int32(2)
        loaded["note"] = "keep"

        var server = loaded
        server["status"] = "paid"
        server["reviewedBy"] = "mongosh"
        server["note"] = nil

        let conflict = DocumentEditModel.makeConflict(server: server, loaded: loaded)
        XCTAssertEqual(Set(conflict.changedFields), ["status", "reviewedBy", "note"])
        XCTAssertFalse(conflict.changedFields.contains("qty"))
        XCTAssertTrue(conflict.summary.contains("changed on the server while you had it open"))
        XCTAssertTrue(conflict.serverText.contains("paid"))
    }

    func testATypeChangeAloneIsAConflict() {
        let loaded: BSONDocument = ["_id": Int32(1), "n": Int32(5)]
        let server: BSONDocument = ["_id": Int32(1), "n": Double(5)]
        XCTAssertEqual(DocumentEditModel.makeConflict(server: server, loaded: loaded).changedFields, ["n"])
    }

    func testIdenticalDocumentsProduceNoChangedFields() {
        let document: BSONDocument = ["_id": Int32(1), "n": Int32(5)]
        let conflict = DocumentEditModel.makeConflict(server: document, loaded: document)
        XCTAssertTrue(conflict.changedFields.isEmpty)
        XCTAssertEqual(conflict.summary, "Someone changed this document on the server while you had it open.")
    }

    func testSummaryCapsTheFieldList() {
        let loaded: BSONDocument = ["_id": Int32(1)]
        var server = loaded
        for name in ["a", "b", "c", "d", "e", "f"] { server[name] = Int32(1) }
        let summary = DocumentEditModel.makeConflict(server: server, loaded: loaded).summary
        XCTAssertTrue(summary.contains("and 2 more"), summary)
    }
}

// MARK: - Change Type ▸ (CRUD-3)

final class DocumentTypeConversionTests: XCTestCase {

    func testNumberToStringKeepsTheDigits() {
        let result = DocumentTypeConversion.convert(Int32(42), to: .string)
        XCTAssertEqual(result.value as? String, "42")
        XCTAssertTrue(result.preservedValue)
    }

    func testStringToNumberParsesOrSeedsAnEmptyValue() {
        let good = DocumentTypeConversion.convert("42", to: .int32)
        XCTAssertEqual(good.value as? Int32, 42)
        XCTAssertTrue(good.preservedValue)

        let bad = DocumentTypeConversion.convert("pending", to: .int32)
        XCTAssertEqual(bad.value as? Int32, 0)
        XCTAssertFalse(bad.preservedValue, "an unparseable string must not become a plausible wrong number")
    }

    func testDoubleToIntTruncatesTowardZero() {
        XCTAssertEqual(DocumentTypeConversion.convert(Double(9.7), to: .int32).value as? Int32, 9)
        XCTAssertEqual(DocumentTypeConversion.convert(Double(-9.7), to: .int64).value as? Int, -9)
    }

    func testOutOfRangeNarrowingSeedsZeroRatherThanWrapping() {
        let result = DocumentTypeConversion.convert(Double(5_000_000_000), to: .int32)
        XCTAssertEqual(result.value as? Int32, 0)
        XCTAssertFalse(result.preservedValue)
    }

    func testDecimalConversionKeepsFullPrecision() {
        let source = try! BSONBridge.makeDecimal128("1234567890123456789.25")
        let asDecimal = DocumentTypeConversion.convert(source, to: .decimal128)
        XCTAssertEqual(BSONBridge.decimal128(asDecimal.value)?.description, "1234567890123456789.25")
        XCTAssertTrue(asDecimal.preservedValue)

        let fromInt = DocumentTypeConversion.convert(Int32(7), to: .decimal128)
        XCTAssertEqual(BSONBridge.decimal128(fromInt.value)?.description, "7")
        XCTAssertTrue(fromInt.preservedValue)

        let fromWords = DocumentTypeConversion.convert("not a number", to: .decimal128)
        XCTAssertEqual(BSONBridge.decimal128(fromWords.value)?.description, "0")
        XCTAssertFalse(fromWords.preservedValue)
    }

    func testBooleanConversionUnderstandsTheUsualWords() {
        XCTAssertEqual(DocumentTypeConversion.convert("yes", to: .bool).value as? Bool, true)
        XCTAssertEqual(DocumentTypeConversion.convert("FALSE", to: .bool).value as? Bool, false)
        XCTAssertEqual(DocumentTypeConversion.convert(Int32(3), to: .bool).value as? Bool, true)
        XCTAssertEqual(DocumentTypeConversion.convert(Int32(0), to: .bool).value as? Bool, false)

        let unclear = DocumentTypeConversion.convert("maybe", to: .bool)
        XCTAssertEqual(unclear.value as? Bool, false)
        XCTAssertFalse(unclear.preservedValue)
    }

    func testDateConversionAcceptsISOTextAndEpochMilliseconds() {
        let fromText = DocumentTypeConversion.convert("2024-05-18T04:00:00Z", to: .date)
        XCTAssertEqual((fromText.value as? Date)?.timeIntervalSince1970, 1_716_004_800)
        XCTAssertTrue(fromText.preservedValue)

        let fromMilliseconds = DocumentTypeConversion.convert(Int(1_716_004_800_000), to: .date)
        XCTAssertEqual((fromMilliseconds.value as? Date)?.timeIntervalSince1970, 1_716_004_800)
        XCTAssertTrue(fromMilliseconds.preservedValue)

        let fromWords = DocumentTypeConversion.convert("never", to: .date)
        XCTAssertTrue(fromWords.value is Date)
        XCTAssertFalse(fromWords.preservedValue)
    }

    func testObjectIdConversionOnlyKeepsRealHex() {
        let hex = "68a1f0c2b41d9e2f3b9e4d1a"
        let good = DocumentTypeConversion.convert(hex, to: .objectId)
        XCTAssertEqual((good.value as? ObjectId)?.hexString, hex)
        XCTAssertTrue(good.preservedValue)

        let bad = DocumentTypeConversion.convert("nope", to: .objectId)
        XCTAssertTrue(bad.value is ObjectId)
        XCTAssertFalse(bad.preservedValue)
    }

    func testNullConversionIsOnlyLosslessFromNull() {
        XCTAssertTrue(DocumentTypeConversion.convert(Null(), to: .null).preservedValue)
        XCTAssertFalse(DocumentTypeConversion.convert(Int32(1), to: .null).preservedValue)
        XCTAssertTrue(DocumentTypeConversion.convert(Int32(1), to: .null).value is Null)
    }

    func testConvertingAContainerNeverFabricatesAScalar() {
        let container: BSONDocument = ["a": Int32(1)]
        let result = DocumentTypeConversion.convert(container, to: .string)
        XCTAssertEqual(result.value as? String, "")
        XCTAssertFalse(result.preservedValue)
    }

    func testEveryTypeChoiceProducesTheTypeItPromises() {
        for choice in BSONTypeChoice.allCases {
            let value = DocumentTypeConversion.convert("7", to: choice).value
            switch choice {
            case .string: XCTAssertTrue(value is String, choice.title)
            case .int32: XCTAssertTrue(value is Int32, choice.title)
            case .int64: XCTAssertTrue(value is Int, choice.title)
            case .double: XCTAssertTrue(value is Double, choice.title)
            case .decimal128: XCTAssertNotNil(BSONBridge.decimal128(value), choice.title)
            case .bool: XCTAssertTrue(value is Bool, choice.title)
            case .date: XCTAssertTrue(value is Date, choice.title)
            case .objectId: XCTAssertTrue(value is ObjectId, choice.title)
            case .null: XCTAssertTrue(value is Null, choice.title)
            }
        }
    }
}

// MARK: - Inline value coding (CRUD-3)

final class InlineValueCodingTests: XCTestCase {

    func testTextForValueIsWhatTheCellShows() {
        XCTAssertEqual(InlineValueCoding.text(for: "pending"), "pending")
        XCTAssertEqual(InlineValueCoding.text(for: Int32(42)), "42")
        XCTAssertEqual(InlineValueCoding.text(for: true), "true")
        XCTAssertEqual(InlineValueCoding.text(for: Null()), "null")
        XCTAssertEqual(InlineValueCoding.text(for: nil), "")
        XCTAssertEqual(
            InlineValueCoding.text(for: ObjectId("68a1f0c2b41d9e2f3b9e4d1a")),
            "68a1f0c2b41d9e2f3b9e4d1a"
        )
        XCTAssertEqual(
            InlineValueCoding.text(for: try! BSONBridge.makeDecimal128("249.50")),
            "249.50"
        )
    }

    func testParsePreservesTheCellsType() throws {
        XCTAssertTrue(try InlineValueCoding.parse("9", like: Int32(1)) is Int32)
        XCTAssertTrue(try InlineValueCoding.parse("9", like: Int(1)) is Int)
        XCTAssertTrue(try InlineValueCoding.parse("9", like: Double(1)) is Double)
        XCTAssertTrue(try InlineValueCoding.parse("9", like: "text") is String)
        XCTAssertEqual(try InlineValueCoding.parse("9", like: "text") as? String, "9")
        XCTAssertNotNil(BSONBridge.decimal128(try InlineValueCoding.parse("9.5", like: try BSONBridge.makeDecimal128("1"))))
    }

    func testStringCellsTakeTheCharactersVerbatim() throws {
        let value = try InlineValueCoding.parse("  spaced  ", like: "x")
        XCTAssertEqual(value as? String, "  spaced  ", "a string cell must not be trimmed or JSON-parsed")

        let quoted = try InlineValueCoding.parse("{ not: json }", like: "x")
        XCTAssertEqual(quoted as? String, "{ not: json }")
    }

    func testWrongValuesThrowWithReadableCopy() {
        XCTAssertThrowsError(try InlineValueCoding.parse("seventeen", like: Int32(1))) { error in
            XCTAssertTrue("\(error)".contains("32-bit integer"), "\(error)")
        }
        XCTAssertThrowsError(try InlineValueCoding.parse("maybe", like: true)) { error in
            XCTAssertTrue("\(error)".contains("`true` or `false`"), "\(error)")
        }
        XCTAssertThrowsError(try InlineValueCoding.parse("nope", like: ObjectId())) { error in
            XCTAssertTrue("\(error)".contains("hexadecimal ObjectId"), "\(error)")
        }
        XCTAssertThrowsError(try InlineValueCoding.parse("yesterday", like: Date())) { error in
            XCTAssertTrue("\(error)".contains("ISO-8601"), "\(error)")
        }
    }

    func testNullCellsAcceptTheFullShellGrammar() throws {
        XCTAssertTrue(try InlineValueCoding.parse("ObjectId(\"68a1f0c2b41d9e2f3b9e4d1a\")", like: Null()) is ObjectId)
        XCTAssertTrue(try InlineValueCoding.parse("42", like: Null()) is Int32)
        XCTAssertTrue(try InlineValueCoding.parse("\"text\"", like: Null()) is String)
        XCTAssertTrue(try InlineValueCoding.parse("", like: Null()) is Null)
    }

    func testContainersAreNotInlineEditable() {
        XCTAssertFalse(InlineValueCoding.isInlineEditable(["a": Int32(1)] as BSONDocument))
        XCTAssertFalse(InlineValueCoding.isInlineEditable(BSONDocument.array([Int32(1)])))
        XCTAssertFalse(InlineValueCoding.isInlineEditable(nil))
        XCTAssertTrue(InlineValueCoding.isInlineEditable("text"))
        XCTAssertTrue(InlineValueCoding.isInlineEditable(Null()))
    }

    func testDottedPathResolution() {
        var customer: BSONDocument = [:]
        customer["city"] = "Berlin"
        var document: BSONDocument = [:]
        document["customer"] = customer
        document["total"] = Int32(4)
        document["a.b"] = "literal dotted key"

        XCTAssertEqual(InlineCellEditModel.value(at: "total", in: document) as? Int32, 4)
        XCTAssertEqual(InlineCellEditModel.value(at: "customer.city", in: document) as? String, "Berlin")
        XCTAssertEqual(
            InlineCellEditModel.value(at: "a.b", in: document) as? String,
            "literal dotted key",
            "a real field named a.b wins over a path walk"
        )
        XCTAssertNil(InlineCellEditModel.value(at: "customer.zip", in: document))
        XCTAssertNil(InlineCellEditModel.value(at: "missing", in: document))
    }
}

// MARK: - Destructive-confirmation copy (STATE-4, CRUD-4, CRUD-5)

final class DocumentDeleteCopyTests: XCTestCase {

    func testIdentifierPreviewListsAndCaps() {
        let ids: [Primitive] = (0..<5).map { Int32($0) }
        XCTAssertEqual(DocumentMutations.identifierPreview(Array(ids.prefix(2))), "0\n1")
        XCTAssertEqual(DocumentMutations.identifierPreview(ids), "0\n1\n2\n+ 2 more")
        XCTAssertEqual(DocumentMutations.identifierPreview([]), "")
    }

    func testTypeToConfirmOnlyAboveTenThousand() {
        // An uncountable match set is treated as the dangerous case: type the name.
        XCTAssertEqual(BulkDeleteModel.typeToConfirm(collection: "orders", count: nil), "orders")
        XCTAssertNil(BulkDeleteModel.typeToConfirm(collection: "orders", count: 0))
        XCTAssertNil(BulkDeleteModel.typeToConfirm(collection: "orders", count: 10_000))
        XCTAssertEqual(BulkDeleteModel.typeToConfirm(collection: "orders", count: 10_001), "orders")
    }

    func testConfirmGatesMatchTheDialogRules() {
        let request = ConfirmRequest(
            style: .destructive,
            title: "Delete many documents?",
            message: "…",
            confirmLabel: "Delete 42,118 Documents",
            typeToConfirm: "orders",
            prodWeight: true
        ) { _ in }

        XCTAssertFalse(request.confirmEnabled(typed: "", prodUnlocked: true))
        XCTAssertFalse(request.confirmEnabled(typed: "order", prodUnlocked: true))
        XCTAssertFalse(request.confirmEnabled(typed: "orders", prodUnlocked: false))
        XCTAssertTrue(request.confirmEnabled(typed: "orders", prodUnlocked: true))
    }
}

// MARK: - Flash (STATE-10)

@MainActor
final class DocumentFlashCenterTests: XCTestCase {

    func testTintFadesLinearlyOverTheWindow() {
        let center = DocumentFlashCenter()
        center.reduceMotion = { false }
        center.duration = 2
        let key = DocumentKey(rawValue: "k")

        XCTAssertEqual(center.tintOpacity(for: key), 0)
        center.flash([key])
        let start = center.flashes[key]!
        XCTAssertEqual(center.tintOpacity(for: key, now: start), 1, accuracy: 0.001)
        XCTAssertEqual(center.tintOpacity(for: key, now: start.addingTimeInterval(1)), 0.5, accuracy: 0.01)
        XCTAssertEqual(center.tintOpacity(for: key, now: start.addingTimeInterval(3)), 0)
    }

    func testReduceMotionShowsAFlatTint() {
        let center = DocumentFlashCenter()
        center.reduceMotion = { true }
        center.duration = 2
        let key = DocumentKey(rawValue: "k")
        center.flash([key])
        let start = center.flashes[key]!
        XCTAssertEqual(center.tintOpacity(for: key, now: start.addingTimeInterval(1.9)), 1)
    }

    func testClearingStopsTheFlash() {
        let center = DocumentFlashCenter()
        let key = DocumentKey(rawValue: "k")
        center.flash([key])
        XCTAssertTrue(center.isFlashing(key))
        center.clear(key)
        XCTAssertFalse(center.isFlashing(key))

        center.flash([key, DocumentKey(rawValue: "j")])
        center.clearAll()
        XCTAssertTrue(center.flashes.isEmpty)
    }
}

// MARK: - Sheet models against a never-started tab (CRUD-1…6)

@MainActor
final class DocumentEditModelTests: XCTestCase {

    func testInsertSheetSeedsAndValidates() {
        let model = DocumentEditFixtures.insertModel()
        XCTAssertEqual(model.title, "Insert document")
        XCTAssertEqual(model.draft.text, DocumentEditorText.emptySeed)
        XCTAssertFalse(model.isDirty)

        model.draft.text = "{ a: 1 }"
        XCTAssertTrue(model.isDirty)
        XCTAssertTrue(model.canInsert)
        XCTAssertEqual(model.insertHelp, "Insert this document into shop.orders")

        model.draft.text = "{ a: }"
        XCTAssertFalse(model.canInsert)
        XCTAssertTrue(model.insertHelp.hasPrefix("Fix the document before inserting:"))
    }

    func testCloneSheetNamesItsSource() {
        let model = DocumentEditFixtures.cloneModel()
        XCTAssertEqual(model.title, "Clone document")
        XCTAssertTrue(model.subtitle.contains(DocumentEditFixtures.identifier.hexString))
        XCTAssertTrue(model.subtitle.contains("_id removed"))
        XCTAssertFalse(model.draft.text.contains("_id"))
    }

    func testEditSheetLocksTheIdentifier() {
        let model = DocumentEditFixtures.editModel()
        XCTAssertEqual(model.identifierText, DocumentEditFixtures.identifier.hexString)
        XCTAssertEqual(model.identifierTypeName, "oid")
        XCTAssertTrue(model.hasIdentifier)
        XCTAssertTrue(model.canSave)
        XCTAssertEqual(model.replacement?["_id"] as? ObjectId, DocumentEditFixtures.identifier)
        XCTAssertEqual(model.replacement?.keys.first, "_id")
    }

    func testEditSheetWithoutAnIdentifierCannotSave() {
        let model = DocumentEditModel(
            document: ["status": "pending"],
            mutations: DocumentEditFixtures.mutations()
        )
        XCTAssertFalse(model.hasIdentifier)
        XCTAssertFalse(model.canSave)
        XCTAssertTrue(model.saveHelp.contains("no _id"))
    }

    func testReadOnlyBlocksEverySheet() {
        let help = DocumentActionsRegistry.readOnlyHelp

        let insert = DocumentEditFixtures.insertModel(readOnly: true, text: "{ a: 1 }")
        XCTAssertFalse(insert.canInsert)
        XCTAssertEqual(insert.insertHelp, help)

        let edit = DocumentEditFixtures.editModel(readOnly: true)
        XCTAssertFalse(edit.canSave)
        XCTAssertEqual(edit.saveHelp, help)

        let inline = DocumentEditFixtures.inlineModel(readOnly: true)
        XCTAssertFalse(inline.canCommit)
        XCTAssertEqual(inline.help, help)

        let mutations = DocumentEditFixtures.mutations(readOnly: true)
        XCTAssertEqual(mutations.blockedReason, help)
        let update = BulkUpdateModel(mutations: mutations)
        update.draft.text = "{ $set: { a: 1 } }"
        XCTAssertFalse(update.canRun)
        XCTAssertEqual(update.runHelp, help)
        let delete = BulkDeleteModel(mutations: mutations)
        XCTAssertFalse(delete.canRun)
        XCTAssertEqual(delete.runHelp, help)
    }

    func testInlineModelOpensOnTheCurrentValue() {
        let model = DocumentEditFixtures.inlineModel(path: "status")
        XCTAssertEqual(model.text, "pending")
        XCTAssertEqual(model.typeName, "str")
        XCTAssertEqual(model.fieldLabel, "status")
        XCTAssertTrue(model.canCommit)
        XCTAssertEqual(model.help, "Press Return to save status, Escape to cancel")
    }

    func testInlineModelReportsAParseErrorWhileTyping() {
        let model = DocumentEditFixtures.inlineModel(invalid: true)
        XCTAssertNotNil(model.errorMessage)
        XCTAssertFalse(model.canCommit)
    }

    func testInlineEditorWidthFollowsTheColumnWithinBounds() {
        let narrow = InlineCellEditModel(
            document: DocumentEditFixtures.document(),
            path: "status",
            mutations: DocumentEditFixtures.mutations(),
            cellWidth: 40
        )
        XCTAssertEqual(narrow.cellWidth, DocumentEditMetrics.inlineEditorMinimumWidth)

        let wide = InlineCellEditModel(
            document: DocumentEditFixtures.document(),
            path: "status",
            mutations: DocumentEditFixtures.mutations(),
            cellWidth: 5_000
        )
        XCTAssertEqual(wide.cellWidth, DocumentEditMetrics.inlineEditorMaximumWidth)
    }

    func testBulkSheetsEchoTheBarsFilterAndCount() {
        let update = DocumentEditFixtures.bulkUpdateModel()
        XCTAssertFalse(update.matchesWholeCollection)
        XCTAssertTrue(update.filterText.contains("status"))
        XCTAssertEqual(update.matchText, "Will match 1,204 documents")
        XCTAssertEqual(update.matchTone, .neutral)
        XCTAssertEqual(update.confirmLabel, "Update 1,204 Documents")

        let none = DocumentEditFixtures.bulkUpdateModel(
            match: .counted(CountResult(value: 0, isEstimate: false, strategy: .exact, elapsedMS: 1))
        )
        XCTAssertEqual(none.matchTone, .warning, "matching nothing is worth a warning before a bulk write")

        let counting = DocumentEditFixtures.bulkUpdateModel(match: .counting)
        XCTAssertEqual(counting.matchText, "Counting matching documents…")
        XCTAssertEqual(counting.confirmLabel, "Update Matching Documents")

        let failed = DocumentEditFixtures.bulkUpdateModel(match: .failed("The operation timed out."))
        XCTAssertEqual(failed.matchTone, .error)
        XCTAssertTrue(failed.matchText.contains("The operation timed out."))
    }

    func testSingularBulkLabels() {
        let one = CountResult(value: 1, isEstimate: false, strategy: .exact, elapsedMS: 1)
        XCTAssertEqual(DocumentEditFixtures.bulkUpdateModel(match: .counted(one)).confirmLabel, "Update 1 Document")
        XCTAssertEqual(DocumentEditFixtures.bulkDeleteModel(match: .counted(one)).confirmLabel, "Delete 1 Document")
        XCTAssertEqual(DocumentEditFixtures.bulkDeleteModel().confirmLabel, "Delete 42,118 Documents")
    }

    func testInspectorRendersShellLiterals() {
        let model = DocumentEditFixtures.inspectModel()
        XCTAssertTrue(model.text.contains("ObjectId("))
        XCTAssertTrue(model.text.contains("ISODate("))
        XCTAssertEqual(model.identifierText, DocumentEditFixtures.identifier.hexString)
    }

    func testPresenterKeepsOneEditorPerTab() {
        let presenter = DocumentEditorPresenter()
        let first = UUID()
        let second = UUID()

        presenter.present(.insert(DocumentEditFixtures.insertModel()), tab: first)
        presenter.present(.edit(DocumentEditFixtures.editModel()), tab: second)
        XCTAssertNotNil(presenter.editors[first])
        XCTAssertNotNil(presenter.editors[second])

        presenter.beginInlineEdit(DocumentEditFixtures.inlineModel(), tab: first)
        XCTAssertNil(presenter.editors[first], "an inline edit closes the tab's sheet")
        XCTAssertNotNil(presenter.inlineEdits[first])
        XCTAssertNotNil(presenter.editors[second], "…and leaves the other tab alone")

        presenter.present(.insert(DocumentEditFixtures.insertModel()), tab: first)
        XCTAssertNil(presenter.inlineEdits[first], "opening a sheet closes the inline editor")

        presenter.reset()
        XCTAssertTrue(presenter.editors.isEmpty)
        XCTAssertTrue(presenter.inlineEdits.isEmpty)
    }

    func testConflictFixtureDrivesTheDialog() {
        let model = DocumentEditFixtures.conflictedModel()
        let conflict = model.conflict
        XCTAssertNotNil(conflict)
        XCTAssertEqual(Set(conflict?.changedFields ?? []), ["status", "total", "paid"])
        model.dismissConflict()
        XCTAssertNil(model.conflict)
    }
}

// MARK: - The live self-tests, run through the real runner

/// Executes ``DocumentEditSelfTests`` — the same list `swift run Kalaki --selftest document-crud`
/// runs once the integrator wires it into `Registry.selfTests` — against the live dev server.
///
/// Every case writes only to `kalaki_test_t17`, and the last one drops it.
final class DocumentEditLiveSelfTestTests: XCTestCase {

    /// Collects the runner's own report lines so a failure quotes the exact FAIL output.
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
        // Duplicates `swift run Kalaki --selftest documentedit`; each case round-trips real
        // writes through a scratch database, so it is opt-in rather than part of the edit loop.
        try TestEnv.skipUnlessHeavySuitesEnabled("DocumentEdit self-test suite")
        let log = Log()
        let report = await SelfTestRunner.run(
            DocumentEditSelfTests.cases,
            area: DocumentEditSelfTests.area,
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

// MARK: - Snapshot rendering

/// Renders every ``DocumentEditSnapshots`` case the way `swift run Kalaki --snapshot` would, and
/// checks real pixels rather than file existence.
@MainActor
final class DocumentEditSnapshotTests: XCTestCase {

    func testEverySnapshotRendersSomething() throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".artifacts/snapshots", isDirectory: true)

        let names = DocumentEditSnapshots.cases.map(\.name)
        XCTAssertEqual(Set(names).count, names.count, "duplicate snapshot names")

        for snapshot in DocumentEditSnapshots.cases {
            XCTAssertTrue(
                snapshot.name.hasPrefix("document-crud-"),
                "snapshot \(snapshot.name) is outside this task's namespace"
            )
            let url = try SnapshotRunner.write(snapshot, to: directory)
            let pixels = try SnapshotRunner.inspect(imageData: try Data(contentsOf: url))
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name) rendered blank")
            XCTAssertGreaterThan(
                pixels.distinctColors, 8,
                "\(snapshot.name) rendered only \(pixels.distinctColors) colours"
            )
            print("snapshot \(snapshot.name): \(pixels.width)×\(pixels.height), \(pixels.distinctColors) colours")
        }
    }
}
