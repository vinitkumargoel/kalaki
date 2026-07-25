import Foundation
import MongoKitten
import XCTest

@testable import KalkiKit

/// Safe Mode (GAPS §4b): the write-impact preview, the typed-confirmation gate, and the local
/// write audit's serialisation, rotation and privacy guarantee.
///
/// These are the *rules*, tested without a server. The live half — that the preview count equals
/// what the server really changed, and that the audit lines land — is proved end to end by
/// `swift run Kalki --selftest document-crud`.
final class SafeModeTests: XCTestCase {

    // MARK: - Helpers

    private func impact(
        operation: WriteImpact.Operation = .delete,
        affected: Int64?,
        total: Int64?,
        isProduction: Bool = false,
        matchesWholeCollection: Bool = false,
        countFailure: KalkiError? = nil,
        /// `true` builds `affected` the way a real capped count comes back once the true count
        /// hits `MongoSession.cappedCountLimit`: `isEstimate` set and `strategy == .capped`, so a
        /// test can drive the gate and the copy with a count that is a floor, not the truth.
        affectedIsCappedEstimate: Bool = false
    ) -> WriteImpact {
        WriteImpact(
            operation: operation,
            namespaceText: "shop.orders",
            collection: "orders",
            isProduction: isProduction,
            matchesWholeCollection: matchesWholeCollection,
            affected: affected.map {
                CountResult(
                    value: $0,
                    isEstimate: affectedIsCappedEstimate,
                    strategy: affectedIsCappedEstimate ? .capped : .exact,
                    elapsedMS: 9
                )
            },
            total: total.map { CountResult(value: $0, isEstimate: false, strategy: .exact, elapsedMS: 3) },
            countFailure: countFailure,
            filterText: matchesWholeCollection ? "{ }" : "{ status: \"pending\" }"
        )
    }

    private func policy(
        threshold: Int64 = 1_000,
        prod: Bool = true
    ) -> SafeModePolicy {
        SafeModePolicy(typedConfirmationThreshold: threshold, requiresTypedConfirmationOnProduction: prod)
    }

    /// A directory that exists for the length of one test.
    private func scratchDirectory(_ label: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("kalki-safemode-\(label)-\(UUID().uuidString)", isDirectory: true)
    }

    @MainActor
    private func scratchAudit(_ label: String, maxBytes: Int = WriteAuditLog.defaultMaxBytes)
        -> (audit: WriteAuditLog, directory: URL) {
        let directory = scratchDirectory(label)
        return (WriteAuditLog(directory: directory, maxBytes: maxBytes, isEnabled: { true }), directory)
    }

    private func entry(
        operation: WriteAuditOperation = .deleteMany,
        filter: BSONDocument = ["status": "pending"],
        update: BSONDocument? = nil,
        affected: Int64? = 3,
        outcome: WriteAuditOutcome = .succeeded,
        failure: KalkiError? = nil
    ) -> WriteAuditEntry {
        WriteAuditEntry(
            connectionName: "prod-eu",
            environment: .prod,
            database: "shop",
            collection: "orders",
            operation: operation,
            filter: FilterShape(redacting: filter),
            update: update.map { FilterShape(redacting: $0) },
            previewedCount: affected,
            collectionTotal: 60_000,
            affectedCount: affected,
            outcome: outcome,
            failureKind: failure.map { WriteAuditEntry.failureKind($0) },
            requiredTypedConfirmation: true
        )
    }

    // MARK: - Impact arithmetic

    func testImpactLineStatesAffectedAgainstTheCollectionTotal() {
        XCTAssertEqual(
            impact(affected: 48_213, total: 60_000).impactLine,
            "Will delete 48,213 of 60,000 documents (80%)."
        )
        XCTAssertEqual(
            impact(operation: .update, affected: 1, total: 60_000).impactLine,
            "Will update 1 of 60,000 document (<1%)."
        )
    }

    /// The mono line the confirm dialog shows is single-line and middle-truncating (PRD §3.1), so
    /// it has to *fit*. A blast-radius sentence that overflows loses its middle — which is the
    /// number — so this pins the worst realistic case to a width the dialog can render.
    func testImpactLineStaysShortEnoughToSurviveTheMonoDialog() {
        let widest = impact(affected: 1_200_000, total: 1_200_000).impactLine
        XCTAssertEqual(widest, "Will delete 1,200,000 of 1,200,000 documents (100%).")
        XCTAssertLessThanOrEqual(widest.count, 52, "the mono confirm line must fit on one line")

        for measured in [
            impact(affected: 48_213, total: 60_000),
            impact(operation: .update, affected: 1, total: 60_000),
            impact(affected: nil, total: nil, countFailure: .timeout),
        ] {
            XCTAssertLessThanOrEqual(measured.countText.count, 52)
            XCTAssertFalse(measured.countText.contains("\n"), "the dialog renders only one line")
        }
    }

    func testImpactWithNoCollectionTotalStillStatesTheAffectedCount() {
        let measured = impact(affected: 42, total: nil)
        XCTAssertEqual(measured.impactLine, "Will delete 42 documents.")
        XCTAssertNil(measured.fractionOfCollection)
        XCTAssertNil(measured.percentText)
    }

    func testUnmeasuredImpactSaysSoRatherThanShowingZero() {
        let unknown = impact(affected: nil, total: nil, countFailure: .timeout)
        XCTAssertFalse(unknown.isMeasured)
        // The mono line stays short because the dialog renders it single-line and
        // middle-truncating; it must not silently read as a count of zero.
        XCTAssertEqual(unknown.impactLine, "Blast radius unknown.")
        XCTAssertFalse(unknown.impactLine.contains("0"))
        // The explanation and the reason ride on `message`, the surface that wraps, so neither is
        // dropped — they are simply not squeezed into a line that would lose its middle.
        XCTAssertTrue(unknown.message.contains("blast radius of this delete is unknown"))
        XCTAssertTrue(unknown.message.contains("The operation timed out."))
        XCTAssertEqual(unknown.confirmLabel, "Delete Matching Documents")
        XCTAssertEqual(unknown.tone, .error)
    }

    func testPercentIsClampedAndRounded() {
        XCTAssertEqual(impact(affected: 60_000, total: 60_000).percentText, "100%")
        XCTAssertEqual(impact(affected: 1, total: 100_000).percentText, "<1%")
        XCTAssertNil(impact(affected: 0, total: 0).percentText, "an empty collection has no percentage")
        // A count taken a moment apart from the total can exceed it; the fraction never does.
        XCTAssertEqual(impact(affected: 70_000, total: 60_000).fractionOfCollection, 1)
    }

    func testConfirmLabelCarriesTheExactLiveCount() {
        XCTAssertEqual(impact(affected: 1, total: 5).confirmLabel, "Delete 1 Document")
        XCTAssertEqual(impact(affected: 42_118, total: 60_000).confirmLabel, "Delete 42,118 Documents")
        XCTAssertEqual(
            impact(operation: .update, affected: 42_118, total: 60_000).confirmLabel,
            "Update 42,118 Documents"
        )
    }

    // MARK: - The typed-confirmation gate

    func testCountAboveTheThresholdDemandsTheCollectionName() {
        let gate = policy(threshold: 1_000, prod: false)
        XCTAssertNil(impact(affected: 1_000, total: 60_000).typeToConfirm(policy: gate), "at the threshold")
        XCTAssertEqual(
            impact(affected: 1_001, total: 60_000).typeToConfirm(policy: gate),
            "orders",
            "one document over the threshold"
        )
    }

    func testThresholdOfZeroGatesEveryBulkWrite() {
        let gate = policy(threshold: 0, prod: false)
        XCTAssertEqual(impact(affected: 1, total: 60_000).typeToConfirm(policy: gate), "orders")
        XCTAssertNil(
            impact(affected: 0, total: 60_000).typeToConfirm(policy: gate),
            "a write that touches nothing has nothing to gate"
        )
    }

    func testProductionDemandsTheNameForASingleDocument() {
        let onProd = impact(affected: 1, total: 60_000, isProduction: true)
        XCTAssertTrue(onProd.requiresTypedConfirmation(policy: policy(threshold: 1_000_000, prod: true)))
        XCTAssertFalse(
            onProd.requiresTypedConfirmation(policy: policy(threshold: 1_000_000, prod: false)),
            "the PROD rule is the setting that governs this"
        )
    }

    /// The two floors: neither can be turned off by any setting, because they are the promise the
    /// feature is named after.
    func testUnknownBlastRadiusAlwaysDemandsTheName() {
        let loosest = policy(threshold: .max, prod: false)
        XCTAssertEqual(impact(affected: nil, total: nil).typeToConfirm(policy: loosest), "orders")
    }

    func testEmptyFilterAlwaysDemandsTheNameHoweverSmallTheCollection() {
        let loosest = policy(threshold: .max, prod: false)
        let whole = impact(affected: 1, total: 1, matchesWholeCollection: true)
        XCTAssertEqual(whole.typeToConfirm(policy: loosest), "orders")
        XCTAssertEqual(whole.tone, .warning)
        XCTAssertTrue(whole.message.contains("every document in shop.orders"))
    }

    /// An explicitly empty filter — `{}`, `{ }`, `{   }` — parses to the empty document, which is
    /// exactly the bypass the empty-filter floor closes. This asserts the parse, so the gate and
    /// the thing it guards cannot drift apart.
    func testExplicitlyEmptyFilterTextParsesToTheWholeCollection() throws {
        for text in ["{}", "{ }", "{   }", "{\n}"] {
            // The same parse the query bar performs on its way to `QuerySpec.filter`.
            let document = try BSONBridge.parseRelaxed(text)
            XCTAssertTrue(document.keys.isEmpty, "“\(text)” did not parse to the empty filter")

            let measured = impact(
                affected: 3,
                total: 5,
                matchesWholeCollection: document.keys.isEmpty
            )
            XCTAssertEqual(
                measured.typeToConfirm(policy: policy(threshold: .max, prod: false)),
                "orders",
                "“\(text)” slipped past the empty-filter gate"
            )
            XCTAssertEqual(FilterShape(redacting: document), .everything)
        }
    }

    /// A blank or whitespace-only filter box never reaches the gate at all, because it never
    /// reaches the server: `parseRelaxed` refuses it and ``QueryDraft`` reports it inline and
    /// disables Run (QRY-3).
    ///
    /// This is a *stronger* guarantee than treating blank as `{ }` would be — there is no parse
    /// that quietly turns an empty box into "every document" — so it is asserted here rather than
    /// assumed. If the query bar ever starts coercing blank to `{ }`, this test fails and the
    /// empty-filter floor above becomes the thing that catches it.
    func testBlankAndWhitespaceFilterTextIsRefusedBeforeItCanRun() {
        for text in ["", "   ", "\n\t "] {
            XCTAssertThrowsError(
                try BSONBridge.parseRelaxed(text),
                "“\(text)” must not parse to a filter at all"
            )

            var draft = QueryDraft(defaultLimit: 50)
            draft.filterText = text
            XCTAssertFalse(draft.isRunnable, "“\(text)” must leave Run disabled")
            XCTAssertEqual(
                draft.issue(for: .filter)?.message,
                "A filter is required — use { } to match every document.",
                "“\(text)” must say why inline"
            )
        }
    }

    /// The filter a bulk write acts on when no query has run yet is `[:]` — the whole collection —
    /// so the gate is raised rather than lowered by a missing spec.
    func testAnUnrunQueryIsTreatedAsTheWholeCollection() {
        let measured = impact(affected: 3, total: 5, matchesWholeCollection: BSONDocument().keys.isEmpty)
        XCTAssertEqual(measured.typeToConfirm(policy: policy(threshold: .max, prod: false)), "orders")
    }

    func testSmallNonEmptyWriteOnANonProdConnectionIsASingleClick() {
        XCTAssertNil(impact(affected: 3, total: 5).typeToConfirm(policy: policy()))
    }

    func testShippedPolicyMatchesTheShippedDefaults() {
        XCTAssertEqual(SafeModePolicy.shipped.typedConfirmationThreshold, 1_000)
        XCTAssertTrue(SafeModePolicy.shipped.requiresTypedConfirmationOnProduction)
        XCTAssertEqual(SettingsStore.Defaults.writeImpactThreshold.threshold, 1_000)
    }

    @MainActor
    func testSafeModeDefaultsAreTheProtectiveOnes() {
        let store = SettingsStore(defaults: InMemoryDefaults())
        XCTAssertTrue(store.isAtDefaults)
        XCTAssertEqual(store.writeImpactThreshold, .thousand)
        XCTAssertTrue(store.requiresTypedConfirmationOnProduction)
        XCTAssertTrue(store.writeAuditLogEnabled)
        XCTAssertEqual(SafeModePolicy(store), .shipped)
    }

    @MainActor
    func testResetRestoresTheProtectiveSafeModeDefaults() {
        let store = SettingsStore(defaults: InMemoryDefaults())
        store.writeImpactThreshold = .hundredThousand
        store.requiresTypedConfirmationOnProduction = false
        store.writeAuditLogEnabled = false
        store.resetAll()
        XCTAssertEqual(store.writeImpactThreshold, .thousand)
        XCTAssertTrue(store.requiresTypedConfirmationOnProduction)
        XCTAssertTrue(store.writeAuditLogEnabled)
    }

    // MARK: - Capped / estimated counts (SAFE-1)
    //
    // The finding, reproduced as a test: `MongoSession.countDocuments` degrades to a capped
    // pipeline (`$match`, `$limit: cappedCountLimit`, `$count`) when the exact count times out,
    // and `WriteImpactThresholdSetting.hundredThousand` is exactly that same cap. A gate that
    // compares the capped value against the threshold with plain `>` therefore reads a
    // 5,000,000-document match as "100,000, not above 100,000" and lets it through with no typed
    // confirmation. These tests fail on the old `affected > threshold` comparison and pass once a
    // non-exact count escalates unconditionally.

    func testCappedCountAtTheCapDemandsTheNameEvenAtTheMatchingThreshold() {
        let threshold = Int64(MongoSession.cappedCountLimit)
        let gate = policy(threshold: threshold, prod: false)
        let capped = impact(affected: threshold, total: 5_000_000, affectedIsCappedEstimate: true)

        // Sanity: the raw arithmetic this bug relied on really does read as "not above it".
        XCTAssertFalse(capped.affectedCount! > gate.typedConfirmationThreshold)

        XCTAssertTrue(
            capped.requiresTypedConfirmation(policy: gate),
            "a capped count sitting exactly at the cap must escalate — the real match count here "
                + "is 5,000,000, not 100,000"
        )
        XCTAssertEqual(capped.typeToConfirm(policy: gate), "orders")
    }

    func testCappedCountEscalatesHoweverGenerousTheThreshold() {
        // The "at least the cap" rule is a floor, not a threshold-relative one: it must escalate
        // even when the configured threshold would never be crossed by the shown number.
        let generous = policy(threshold: .max, prod: false)
        let capped = impact(
            affected: Int64(MongoSession.cappedCountLimit),
            total: 5_000_000,
            affectedIsCappedEstimate: true
        )
        XCTAssertTrue(capped.requiresTypedConfirmation(policy: generous))
    }

    func testExactCountAtTheSameValueAndThresholdDoesNotEscalate() {
        // The control: the same number, at the same threshold, without the estimate flag is a
        // single click — proving the escalation above is about non-exactness, not the value.
        let threshold = Int64(MongoSession.cappedCountLimit)
        let gate = policy(threshold: threshold, prod: false)
        XCTAssertNil(impact(affected: threshold, total: 5_000_000).typeToConfirm(policy: gate))
    }

    func testCappedCountIsPresentedAsAFloorNotAnExactNumber() {
        let capped = impact(
            affected: Int64(MongoSession.cappedCountLimit),
            total: 5_000_000,
            affectedIsCappedEstimate: true
        )
        XCTAssertEqual(capped.impactLine, "Will delete at least 100,000 of 5,000,000 documents (\u{2265}2%).")
        XCTAssertEqual(capped.confirmLabel, "Delete At Least 100,000 Documents")
        XCTAssertTrue(capped.affectedIsLowerBound)
        XCTAssertEqual(capped.tone, .warning, "an unresolved floor is never a quiet, neutral write")
        XCTAssertTrue(
            capped.message.contains("floor, not the true count"),
            "the prose has to say the number is a lower bound, not just the mono line"
        )
    }

    func testCappedCountPercentIsNeverRoundedUpPastWhatIsGuaranteed() {
        // A floor of 900 out of a 100,000-document collection is <1% by the ordinary rounding
        // rule; since the true fraction could still be far higher, this must not print a number
        // (misleadingly precise) or round the guaranteed floor upward past what is actually known.
        let capped = impact(affected: 900, total: 100_000, affectedIsCappedEstimate: true)
        XCTAssertNil(capped.percentText, "a floor under 1% says nothing worth printing as a percent")
    }

    // MARK: - Redaction

    func testFilterShapeKeepsFieldNamesAndOperatorsButNoValues() {
        let filter: BSONDocument = [
            "status": "shipped",
            "total": ["$gt": Int32(100)] as BSONDocument,
        ]
        XCTAssertEqual(FilterShape(redacting: filter).text, "{ status: <str>, total: { $gt: <int> } }")
        XCTAssertEqual(FilterShape(redacting: filter).fieldCount, 2)
        XCTAssertEqual(FilterShape(redacting: [:]).text, "{ }")
        XCTAssertTrue(FilterShape(redacting: [:]).isEverything)
    }

    func testFilterShapeRedactsArraysAndNestingAndRegularExpressions() {
        var filter: BSONDocument = [:]
        filter["tags"] = BSONDocument.array(["vip", "eu", "beta", "extra"])
        filter["nested"] = ["deep": ["deeper": "secret"] as BSONDocument] as BSONDocument
        filter["name"] = RegularExpression(pattern: "^Ann Ridley$", options: "i")
        filter["when"] = Date(timeIntervalSince1970: 1_716_000_000)
        filter["oid"] = ObjectId()

        let shape = FilterShape(redacting: filter).text
        XCTAssertTrue(shape.contains("tags: [ <str>, <str>, <str>, … 1 more ]"), shape)
        XCTAssertTrue(shape.contains("nested: { deep: { deeper: <str> } }"), shape)
        XCTAssertTrue(shape.contains("name: <regex>"), shape)
        XCTAssertTrue(shape.contains("when: <date>"), shape)
        XCTAssertTrue(shape.contains("oid: <oid>"), shape)
        XCTAssertFalse(shape.contains("Ann Ridley"), "a regex pattern reached the shape")
        XCTAssertFalse(shape.contains("secret"), "a nested value reached the shape")
        XCTAssertFalse(shape.contains("vip"), "an array element reached the shape")
    }

    func testFilterShapeIsBoundedSoOneFilterCannotBloatTheLog() {
        var wide: BSONDocument = [:]
        for index in 0..<400 { wide["field_number_\(index)"] = "value-\(index)" }
        let shape = FilterShape(redacting: wide)
        XCTAssertLessThanOrEqual(shape.text.count, FilterShape.maxTextLength)
        XCTAssertEqual(shape.fieldCount, 400, "the true width is still reported")

        // Deep nesting terminates rather than recursing forever.
        var deep: BSONDocument = ["leaf": "x"]
        for _ in 0..<40 { deep = ["level": deep] }
        XCTAssertTrue(FilterShape(redacting: deep).text.contains("…"))
        XCTAssertFalse(FilterShape(redacting: deep).text.contains("\"x\""))
    }

    /// The headline guarantee, asserted against a document made entirely of things that must
    /// never be written down.
    @MainActor
    func testNoDocumentValueOrCredentialEverReachesTheAuditFile() async throws {
        let (audit, directory) = scratchAudit("secrets")
        defer { try? FileManager.default.removeItem(at: directory) }

        let secrets = [
            "hunter2-the-password",
            "4111111111111111",
            "ann.ridley@example.com",
            "AKIAIOSFODNN7EXAMPLE",
            "mongodb://kalki:kalki-pw@127.0.0.1:27021",
            "-----BEGIN OPENSSH PRIVATE KEY-----",
        ]
        var filter: BSONDocument = [:]
        filter["password"] = secrets[0]
        filter["card"] = ["$eq": secrets[1]] as BSONDocument
        filter["email"] = secrets[2]
        filter["awsKey"] = secrets[3]
        filter["uri"] = secrets[4]
        filter["key"] = BSONDocument.array([secrets[5]])

        let update: BSONDocument = ["$set": ["password": secrets[0], "card": secrets[1]] as BSONDocument]

        audit.record(
            WriteAuditEntry(
                connectionName: "prod-eu",
                environment: .prod,
                database: "shop",
                collection: "customers",
                operation: .updateMany,
                filter: FilterShape(redacting: filter),
                update: FilterShape(redacting: update),
                previewedCount: 12,
                collectionTotal: 60_000,
                affectedCount: 12,
                outcome: .succeeded,
                requiredTypedConfirmation: true
            )
        )
        // A server failure that quotes the offending value must not survive into the file either.
        audit.record(
            entry(
                filter: filter,
                affected: nil,
                outcome: .failed,
                failure: .server(code: 11_000, message: "E11000 duplicate key: { card: \"\(secrets[1])\" }")
            )
        )
        await audit.flush()

        let raw = try String(contentsOf: audit.fileURL, encoding: .utf8)
        XCTAssertFalse(raw.isEmpty)
        for secret in secrets {
            XCTAssertFalse(raw.contains(secret), "the audit file leaked “\(secret)”")
        }
        XCTAssertFalse(raw.contains("E11000 duplicate key"), "a server message reached the audit file")

        // The shape and the category are what survives.
        XCTAssertTrue(raw.contains("password: <str>"))
        XCTAssertTrue(raw.contains("server.11000"))

        await audit.removeFiles()
    }

    func testFailureKindIsACategoryAndNeverTheServersText() {
        XCTAssertEqual(
            WriteAuditEntry.failureKind(.server(code: 11_000, message: "duplicate key { card: \"4111\" }")),
            "server.11000"
        )
        XCTAssertEqual(WriteAuditEntry.failureKind(.server(code: nil, message: "boom")), "server")
        XCTAssertEqual(WriteAuditEntry.failureKind(.readOnlyProfile), "readOnlyProfile")
        XCTAssertEqual(WriteAuditEntry.failureKind(.timeout), "timeout")
        XCTAssertEqual(WriteAuditEntry.failureKind(.auth("bad password for kalki")), "auth")
    }

    // MARK: - Audit file

    @MainActor
    func testAuditIsOneJSONLinePerWriteAndReadsBackNewestFirst() async throws {
        let (audit, directory) = scratchAudit("jsonl")
        defer { try? FileManager.default.removeItem(at: directory) }

        audit.record(entry(affected: 1))
        audit.record(entry(operation: .updateMany, update: ["$set": ["n": Int32(1)] as BSONDocument], affected: 2))
        audit.record(entry(affected: 3, outcome: .cancelled))
        await audit.flush()

        let raw = try String(contentsOf: audit.fileURL, encoding: .utf8)
        let lines: [Substring] = raw.split(separator: "\n", omittingEmptySubsequences: false)
        XCTAssertEqual(lines.count, 4, "three records and a trailing newline")
        for line in lines.dropLast() {
            XCTAssertTrue(line.hasPrefix("{") && line.hasSuffix("}"), "not a single-line JSON object: \(line)")
        }

        let entries = await audit.entries()
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries.map(\.affectedCount), [3, 2, 1], "newest first")
        XCTAssertEqual(entries[1].update?.text, "{ $set: { n: <int> } }")
        XCTAssertEqual(entries[0].outcome, .cancelled)
        XCTAssertEqual(entries[0].environment, .prod)
        XCTAssertTrue(entries[0].requiredTypedConfirmation)
        await audit.removeFiles()
    }

    @MainActor
    func testAuditAppendsRatherThanRewriting() async throws {
        let (audit, directory) = scratchAudit("append")
        defer { try? FileManager.default.removeItem(at: directory) }

        audit.record(entry(affected: 1))
        await audit.flush()
        let firstLine = try String(contentsOf: audit.fileURL, encoding: .utf8)

        audit.record(entry(affected: 2))
        await audit.flush()
        let both = try String(contentsOf: audit.fileURL, encoding: .utf8)

        XCTAssertTrue(both.hasPrefix(firstLine), "the second append rewrote what was already there")
        XCTAssertGreaterThan(both.count, firstLine.count)
        await audit.removeFiles()
    }

    @MainActor
    func testAuditRotatesAndStaysUnderItsCeiling() async throws {
        let cap = 4_096
        let (audit, directory) = scratchAudit("rotation", maxBytes: cap)
        defer { try? FileManager.default.removeItem(at: directory) }

        for index in 0..<400 {
            audit.record(entry(affected: Int64(index)))
        }
        let status = await audit.status()

        XCTAssertGreaterThan(status.rotatedByteCount, 0, "400 entries at a 4 KB cap never rotated")
        XCTAssertLessThanOrEqual(status.totalByteCount, status.ceilingBytes)
        XCTAssertEqual(status.maxBytes, cap)
        XCTAssertEqual(status.unreadableLines, 0)
        XCTAssertLessThan(status.entryCount, 400, "a bounded log must drop its oldest generation")
        XCTAssertGreaterThan(status.entryCount, 0)

        // Exactly one rotated generation is kept — the log cannot grow without limit.
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("write-audit") }
        XCTAssertEqual(Set(files), ["write-audit.jsonl", "write-audit.1.jsonl"])

        let newest = await audit.entries(limit: 1)
        XCTAssertEqual(newest.first?.affectedCount, 399, "the newest line is the last recorded write")
        await audit.removeFiles()
    }

    @MainActor
    func testDisabledAuditWritesNothingAtAll() async throws {
        let directory = scratchDirectory("disabled")
        defer { try? FileManager.default.removeItem(at: directory) }
        var enabled = false
        let audit = WriteAuditLog(directory: directory, isEnabled: { enabled })

        XCTAssertFalse(audit.isRecording)
        audit.record(entry())
        await audit.flush()
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: audit.fileURL.path),
            "a disabled audit created a file"
        )
        let emptyStatus = await audit.status()
        XCTAssertEqual(emptyStatus.entryCount, 0)

        enabled = true
        audit.record(entry(affected: 7))
        await audit.flush()
        let entries = await audit.entries()
        XCTAssertEqual(entries.count, 1, "only writes made with the switch on are recorded")
        XCTAssertEqual(entries.first?.affectedCount, 7)
        await audit.removeFiles()
    }

    @MainActor
    func testCorruptLinesAreCountedRatherThanSilentlySwallowed() async throws {
        let (audit, directory) = scratchAudit("corrupt")
        defer { try? FileManager.default.removeItem(at: directory) }

        audit.record(entry(affected: 1))
        await audit.flush()

        // A half-written line, of the kind a crash mid-append would leave.
        var raw = try String(contentsOf: audit.fileURL, encoding: .utf8)
        raw += "{\"connectionName\":\"truncat\n"
        try raw.write(to: audit.fileURL, atomically: true, encoding: .utf8)

        let status = await audit.status()
        XCTAssertEqual(status.entryCount, 1, "the good line still reads")
        XCTAssertEqual(status.unreadableLines, 1, "the bad line is reported, not hidden")

        _ = await audit.entries()
        XCTAssertNotNil(audit.lastError, "an unreadable line has to reach a user-visible surface")
        await audit.removeFiles()
    }

    /// Locks a file to owner-read-only and hands back the flag to restore. Root bypasses POSIX
    /// permission bits entirely, so the caller has to skip when the permission trick would not
    /// actually deny anything.
    private func chmod(_ path: String, _ mode: Int16) throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: mode)],
            ofItemAtPath: path
        )
    }

    @MainActor
    func testAppendThatCannotOpenTheFileForWritingThrowsRatherThanOverwritingIt() async throws {
        try XCTSkipIf(getuid() == 0, "root bypasses POSIX permission bits, so this cannot be forced")
        let (audit, directory) = scratchAudit("locked-append")
        defer {
            try? chmod(audit.fileURL.path, 0o644)
            try? FileManager.default.removeItem(at: directory)
        }

        audit.record(entry(affected: 1))
        await audit.flush()
        let before = try String(contentsOf: audit.fileURL, encoding: .utf8)
        XCTAssertFalse(before.isEmpty)

        // The directory stays writable — only the file itself becomes unopenable for writing,
        // exactly the case `FileHandle(forWritingAtPath:)` cannot tell apart from "does not exist
        // yet" without an explicit existence check.
        try chmod(audit.fileURL.path, 0o400)

        audit.record(entry(affected: 2))
        await audit.flush()

        try chmod(audit.fileURL.path, 0o644)
        let after = try String(contentsOf: audit.fileURL, encoding: .utf8)
        XCTAssertEqual(
            after, before,
            "an append that could not open the file for writing must not silently replace it"
        )
        XCTAssertNotNil(
            audit.lastError,
            "a failed append has to reach a user-visible surface, never succeed quietly"
        )
        await audit.removeFiles()
    }

    @MainActor
    func testStatusReportsAWholeFileReadFailureRatherThanZeroWrites() async throws {
        try XCTSkipIf(getuid() == 0, "root bypasses POSIX permission bits, so this cannot be forced")
        let (audit, directory) = scratchAudit("locked-read")
        defer {
            try? chmod(audit.fileURL.path, 0o644)
            try? FileManager.default.removeItem(at: directory)
        }

        audit.record(entry(affected: 1))
        audit.record(entry(affected: 2))
        await audit.flush()
        let before = await audit.status()
        XCTAssertEqual(before.entryCount, 2)
        XCTAssertEqual(before.unreadableGenerations, 0)

        try chmod(audit.fileURL.path, 0o000)

        let status = await audit.status()
        XCTAssertTrue(status.exists, "the file itself is still there — only its content is unreadable")
        XCTAssertGreaterThan(status.byteCount, 0, "on-disk size comes from file attributes, not a read")
        XCTAssertEqual(status.entryCount, 0, "nothing could be decoded from a file that could not be opened")
        XCTAssertEqual(
            status.unreadableGenerations, 1,
            "a whole-file read failure must be counted, not indistinguishable from an empty file"
        )
        XCTAssertNotNil(
            audit.lastError,
            "the Safety pane must not read '0 writes recorded' next to a nonzero size with no explanation"
        )
        XCTAssertTrue(audit.lastError?.contains("could not be read at all") == true)

        try chmod(audit.fileURL.path, 0o644)
        await audit.removeFiles()
    }

    @MainActor
    func testEntryEncodingHasNoFieldThatCouldHoldAValue() throws {
        // A structural guard: if someone adds a free-text field to the entry, this fails and the
        // Safety pane's promise gets revisited along with it.
        let data = try KalkiStorage.makeLineEncoder().encode(entry())
        let object = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        XCTAssertEqual(
            Set(object.keys),
            [
                "id", "timestamp", "connectionName", "environment", "database", "collection",
                "operation", "filter", "previewedCount", "collectionTotal", "affectedCount",
                "outcome", "requiredTypedConfirmation",
            ],
            "the audit entry grew or lost a field — check it cannot carry a document value"
        )
    }
}
