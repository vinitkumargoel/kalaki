import MongoKitten
import XCTest

@testable import KalkiKit

/// T18 — database overview (design 2f, DBOV-1…6, CTX-9).
///
/// The pure half (formatting, sorting, totals, create-collection option building) is unit-tested;
/// the live half hits the seeded dev server and cross-checks against `dbStats` — the same
/// comparison `mongosh db.stats()` would make. Mutations run in `kalki_test_overview` only.
final class OverviewTests: XCTestCase {

    // MARK: - Fixtures

    private func stats(
        _ documents: Int64,
        indexes: Int = 3,
        data: Int64 = 1_048_576,
        storage: Int64 = 524_288,
        indexSize: Int64 = 131_072,
        average: Int64 = 512
    ) -> CollectionStats {
        CollectionStats(
            documentCount: documents,
            averageObjectSize: average,
            dataSize: data,
            storageSize: storage,
            indexCount: indexes,
            totalIndexSize: indexSize
        )
    }

    private func collection(
        _ name: String,
        _ stats: CollectionStats? = nil,
        kind: CollectionInfo.Kind = .collection
    ) -> CollectionInfo {
        CollectionInfo(name: name, database: "shop", kind: kind, stats: stats)
    }

    private var sampleRows: [CollectionInfo] {
        [
            collection("orders", stats(1_248_003, indexes: 6, data: 851_443_712, indexSize: 141_907_285)),
            collection("carts", stats(12_400, indexes: 3, data: 24_117_248, indexSize: 4_019_541)),
            collection("customers", stats(88_200, indexes: 4, data: 132_120_576, indexSize: 22_020_096)),
            collection("daily_revenue", nil, kind: .view),
        ]
    }

    // MARK: - Formatting (DBOV-1/3)

    func testCompactCountMatchesTheDesignHeader() {
        XCTAssertEqual(CompactCount.text(1_570_000), "1.57M")
        XCTAssertEqual(CompactCount.text(1_248_003), "1.25M")
        XCTAssertEqual(CompactCount.text(210_000), "210k")
        XCTAssertEqual(CompactCount.text(12_400), "12.4k")
        XCTAssertEqual(CompactCount.text(2_000_000), "2M")
        XCTAssertEqual(CompactCount.text(842), "842")
        XCTAssertEqual(CompactCount.text(0), "0")
    }

    /// The stats column must read the same on every machine. `NumberFormatter` would render
    /// `1,248,003` as `12,48,003` under an `en_IN` locale, which is exactly what this project's
    /// dev machine reports.
    func testGroupedCountsDoNotFollowTheHostLocale() {
        XCTAssertEqual(GroupedCount.text(1_248_003), "1,248,003")
        XCTAssertEqual(GroupedCount.text(210_000), "210,000")
        XCTAssertEqual(GroupedCount.text(1_000), "1,000")
        XCTAssertEqual(GroupedCount.text(999), "999")
        XCTAssertEqual(GroupedCount.text(0), "0")
        XCTAssertEqual(GroupedCount.text(-4_200), "-4,200")

        let count = CountResult(value: 1_248_003, isEstimate: false, strategy: .exact, elapsedMS: 3)
        XCTAssertEqual(DatabaseOverviewModel.countText(count), "1,248,003")
        let estimate = CountResult(value: 1_248_003, isEstimate: true, strategy: .metadata, elapsedMS: 1)
        XCTAssertEqual(DatabaseOverviewModel.countText(estimate), "~1,248,003")
    }

    func testCellTextUsesExactCountsAndHumanSizes() {
        let info = collection("orders", stats(1_248_003, indexes: 6, data: 851_443_712, average: 1_638))
        XCTAssertEqual(OverviewColumn.documents.text(for: info), "1,248,003")
        XCTAssertEqual(OverviewColumn.averageSize.text(for: info), "1.6 KB")
        XCTAssertEqual(OverviewColumn.dataSize.text(for: info), "812 MB")
        XCTAssertEqual(OverviewColumn.indexes.text(for: info), "6")
        XCTAssertEqual(OverviewColumn.name.text(for: info), "orders")
    }

    /// A view has no statistics in existence, so its row says so in words across the numeric span
    /// instead of drawing six em-dashes that are indistinguishable from six failed reads
    /// (visual.html §5). The em-dash survives for the case it was always right for: a collection
    /// whose `$collStats` the server refused.
    func testAViewSaysWhyItHasNoNumbersAndARefusedCollectionKeepsTheEmDash() {
        let view = collection("daily_revenue", nil, kind: .view)
        XCTAssertTrue(view.isView)
        XCTAssertEqual(OverviewFormat.viewStatsNote, "views have no storage of their own")
        for column in OverviewColumn.allCases where column.isNumeric {
            XCTAssertNil(column.value(for: view), "column \(column.rawValue)")
        }

        var refused = collection("products", nil)
        refused.statsError = "not authorized on shop to execute command { aggregate: \"products\" }"
        XCTAssertFalse(refused.isView)
        for column in OverviewColumn.allCases where column.isNumeric {
            XCTAssertEqual(column.text(for: refused), "—", "column \(column.rawValue)")
        }
    }

    /// Even tracks are the point: the old 120/110/100/100/80/100 was wider than anything it ever
    /// held, which is what produced the 233/217/218/170/225 px gaps between the rendered figures.
    func testColumnWidthsAreTheEvenTracksFromTheSpec() {
        XCTAssertNil(OverviewColumn.name.width)
        XCTAssertEqual(
            OverviewColumn.allCases.compactMap(\.width),
            [104, 96, 96, 96, 80, 104]
        )
        XCTAssertEqual(OverviewLayout.actionsWidth, 22)
    }

    /// The overview starts its content at the same x as the toolbar, the table and the status
    /// bar, and uses one gap between every pair of cells (visual.html §2.2).
    func testTableGeometryComesFromTheSpacingVocabulary() {
        XCTAssertEqual(OverviewLayout.rowPadding, Theme.gutter)
        XCTAssertEqual(OverviewLayout.columnGap, Theme.gapInline)
        XCTAssertEqual(OverviewLayout.footerHeight, Theme.headerRowHeight)

        // The view row's note is sized to exactly the six numeric tracks plus the five gaps
        // between them, so a view's name stays in the same column as every other name.
        let widths = OverviewColumn.allCases.compactMap(\.width)
        XCTAssertEqual(widths.count, 6)
        XCTAssertEqual(
            OverviewLayout.numericSpanWidth,
            widths.reduce(0, +) + Theme.gapInline * 5
        )
    }

    /// DBOV-2's staleness stamp folded into the toolbar, next to the ⟳ it describes. It lost the
    /// subject ("Stats") and the trailing dash, which only existed to introduce a `refresh` link
    /// that duplicated that same ⟳ (visual.html §5).
    func testStalenessStampIsToolbarCopy() {
        let now = Date()
        XCTAssertEqual(
            OverviewFormat.stalenessText(refreshedAt: now.addingTimeInterval(-240), now: now),
            "refreshed 4 min ago"
        )
        XCTAssertEqual(
            OverviewFormat.stalenessText(refreshedAt: now, now: now),
            "refreshed just now"
        )
        XCTAssertEqual(
            OverviewFormat.stalenessText(refreshedAt: nil, now: now),
            "not refreshed yet"
        )
        for stamp in [
            OverviewFormat.stalenessText(refreshedAt: now, now: now),
            OverviewFormat.stalenessText(refreshedAt: nil, now: now),
        ] {
            XCTAssertFalse(stamp.hasSuffix("—"), "the dash introduced a link that no longer exists")
        }
    }

    // MARK: - Totals (DBOV-1)

    func testTotalsSumOnlyCollectionsAndCountViewsSeparately() {
        let totals = OverviewTotals(sampleRows)
        XCTAssertEqual(totals.collectionCount, 3)
        XCTAssertEqual(totals.viewCount, 1)
        XCTAssertEqual(totals.documentCount, 1_248_003 + 12_400 + 88_200)
        XCTAssertEqual(totals.dataSize, 851_443_712 + 24_117_248 + 132_120_576)
        XCTAssertEqual(totals.indexCount, 13)
        XCTAssertTrue(totals.unavailableStats.isEmpty)
    }

    func testSummaryTextReadsLikeTheDesign() {
        let totals = OverviewTotals(sampleRows)
        let summary = totals.summaryText
        XCTAssertTrue(summary.hasPrefix("3 collections · 1 view · "), summary)
        XCTAssertTrue(summary.contains(" docs · "), summary)
        XCTAssertTrue(summary.hasSuffix(" indexes"), summary)
    }

    /// The footer that closes the table (visual.html §5). Its counts are exact where the toolbar
    /// summary is compact: a total sits directly beneath the column it sums, so it has to be
    /// checkable against the rows, and `1.57M` is not checkable against anything.
    func testFooterQuotesExactTotalsWhereTheHeaderCompactsThem() {
        let totals = OverviewTotals(sampleRows)
        XCTAssertEqual(totals.footerCountText, "3 collections · 1 view")
        XCTAssertTrue(
            totals.footerTotalsText.hasPrefix("1,348,603 docs · "),
            totals.footerTotalsText
        )
        XCTAssertTrue(totals.footerTotalsText.hasSuffix(" indexes"), totals.footerTotalsText)
        XCTAssertTrue(totals.summaryText.contains("1.35M docs"), totals.summaryText)
        XCTAssertFalse(totals.footerTotalsText.contains("1.35M"), "the footer must not round")
    }

    func testFooterSingularisesTheCollectionCountAndSurvivesAnEmptyDatabase() {
        let one = OverviewTotals([collection("orders", stats(1))])
        XCTAssertEqual(one.footerCountText, "1 collection")
        XCTAssertTrue(one.footerTotalsText.hasPrefix("1 docs · "), one.footerTotalsText)

        let viewOnly = OverviewTotals([collection("daily_revenue", nil, kind: .view)])
        XCTAssertEqual(viewOnly.footerCountText, "0 collections · 1 view")
        XCTAssertEqual(viewOnly.footerTotalsText, "", "a view has nothing to total")

        let empty = OverviewTotals([])
        XCTAssertEqual(empty.footerCountText, "0 collections")
        XCTAssertEqual(empty.footerTotalsText, "", "nothing loaded means nothing to total")
    }

    func testSummaryDropsZeroSegments() {
        let totals = OverviewTotals([collection("empty", stats(0, indexes: 0, data: 0, indexSize: 0))])
        XCTAssertEqual(totals.summaryText, "1 collection · 0 docs")
    }

    func testTotalsRecordCollectionsWhoseStatsWereRefused() {
        var refused = collection("products", nil)
        refused.statsError = "not authorized"
        let totals = OverviewTotals([refused, collection("carts", stats(10))])
        XCTAssertEqual(totals.unavailableStats, ["products"])
        XCTAssertEqual(totals.collectionCount, 2)
        XCTAssertEqual(totals.documentCount, 10)
    }

    // MARK: - Sorting (DBOV-3)

    func testDefaultSortIsNameAscending() {
        XCTAssertEqual(OverviewSort.default.column, .name)
        XCTAssertTrue(OverviewSort.default.ascending)
        XCTAssertEqual(OverviewSort.default.indicator, "▲")
    }

    func testClickingTheSameColumnFlipsAndANewColumnStartsNaturally() {
        var sort = OverviewSort.default
        sort = sort.toggled(.name)
        XCTAssertEqual(sort, OverviewSort(column: .name, ascending: false))
        sort = sort.toggled(.documents)
        XCTAssertEqual(sort, OverviewSort(column: .documents, ascending: false), "numbers start largest-first")
        sort = sort.toggled(.documents)
        XCTAssertTrue(sort.ascending)
    }

    func testSortingIsCorrectOnEveryColumnWithMixedSizes() {
        for column in OverviewColumn.allCases {
            for ascending in [true, false] {
                let sorted = OverviewSort(column: column, ascending: ascending).apply(to: sampleRows)
                XCTAssertEqual(sorted.count, sampleRows.count, "\(column.rawValue) dropped rows")
                if column == .name {
                    let names = sorted.map(\.name)
                    let expected = ascending
                        ? ["carts", "customers", "daily_revenue", "orders"]
                        : ["orders", "daily_revenue", "customers", "carts"]
                    XCTAssertEqual(names, expected, "name \(ascending ? "asc" : "desc")")
                    continue
                }
                let values = sorted.map { column.value(for: $0) }
                XCTAssertNil(
                    values.last ?? nil,
                    "\(column.rawValue): the view has no stats and must sink"
                )
                let numbers = values.compactMap { $0 }
                let expected = ascending ? numbers.sorted() : numbers.sorted(by: >)
                XCTAssertEqual(numbers, expected, "\(column.rawValue) \(ascending ? "asc" : "desc")")
            }
        }
    }

    func testEqualNumbersFallBackToTheName() {
        let rows = [
            collection("beta", stats(100)),
            collection("alpha", stats(100)),
        ]
        let sorted = OverviewSort(column: .documents, ascending: false).apply(to: rows)
        XCTAssertEqual(sorted.map(\.name), ["alpha", "beta"])
    }

    // MARK: - Create collection draft (DBOV-4)

    func testNameValidationRejectsDollarAndDuplicates() {
        var draft = CreateCollectionDraft()
        draft.name = ""
        XCTAssertNotNil(draft.nameError(existing: [], database: "shop"))
        draft.name = "or$ders"
        XCTAssertEqual(draft.nameError(existing: [], database: "shop"), "A collection name cannot contain $.")
        draft.name = "orders"
        XCTAssertEqual(
            draft.nameError(existing: ["orders"], database: "shop"),
            "A collection with that name already exists in shop."
        )
        XCTAssertNil(draft.nameError(existing: ["carts"], database: "shop"))
    }

    func testCappedOptionsBecomeCommandFields() {
        var draft = CreateCollectionDraft()
        draft.name = "events"
        draft.capped = true
        draft.cappedSizeMB = "8"
        draft.cappedMaxDocuments = "500"
        XCTAssertNil(draft.optionError)

        let options = draft.options()
        XCTAssertTrue(options.capped)
        XCTAssertEqual(options.cappedSizeBytes, 8 * 1_048_576)
        XCTAssertEqual(options.cappedMaxDocuments, 500)

        let command = options.commandFields()
        XCTAssertEqual(command.bool(atPath: "capped"), true)
        XCTAssertEqual(command.int64(atPath: "size"), 8_388_608)
        XCTAssertEqual(command.int64(atPath: "max"), 500)
    }

    func testCappedSizeMustBePositive() {
        var draft = CreateCollectionDraft()
        draft.name = "events"
        draft.capped = true
        draft.cappedSizeMB = "0"
        XCTAssertNotNil(draft.optionError)
        draft.cappedSizeMB = "abc"
        XCTAssertNotNil(draft.optionError)
        XCTAssertFalse(draft.isValid)
    }

    func testTimeSeriesRequiresATimeFieldAndCarriesGranularity() {
        var draft = CreateCollectionDraft()
        draft.name = "metrics"
        draft.timeSeries = true
        XCTAssertEqual(draft.optionError, "A time-series collection needs a time field.")

        draft.timeField = "ts"
        draft.metaField = "sensor"
        draft.granularity = .hours
        XCTAssertNil(draft.optionError)

        let command = draft.options().commandFields()
        XCTAssertEqual(command.string(atPath: "timeseries.timeField"), "ts")
        XCTAssertEqual(command.string(atPath: "timeseries.metaField"), "sensor")
        XCTAssertEqual(command.string(atPath: "timeseries.granularity"), "hours")
    }

    func testTimeSeriesMetaFieldMustDifferFromTimeField() {
        var draft = CreateCollectionDraft()
        draft.name = "metrics"
        draft.timeSeries = true
        draft.timeField = "ts"
        draft.metaField = "ts"
        XCTAssertEqual(draft.optionError, "The meta field must differ from the time field.")
    }

    func testMutuallyExclusiveOptionsDisableEachOther() {
        var draft = CreateCollectionDraft()
        draft.capped = true
        XCTAssertFalse(draft.timeSeriesAvailable)
        XCTAssertFalse(draft.clusteredAvailable)
        XCTAssertTrue(draft.validatorAvailable)

        draft = CreateCollectionDraft()
        draft.timeSeries = true
        XCTAssertFalse(draft.cappedAvailable)
        XCTAssertFalse(draft.clusteredAvailable)
        XCTAssertFalse(draft.validatorAvailable, "the server refuses validators on time-series collections")

        draft = CreateCollectionDraft()
        draft.clustered = true
        XCTAssertFalse(draft.cappedAvailable)
        XCTAssertFalse(draft.timeSeriesAvailable)
    }

    func testClusteredIndexIsOnlySentWhenItIsLegal() {
        var draft = CreateCollectionDraft()
        draft.name = "c"
        draft.clustered = true
        XCTAssertTrue(draft.options().clusteredIndex)
        XCTAssertNotNil(draft.options().commandFields()["clusteredIndex"])

        draft.capped = true
        XCTAssertFalse(draft.options().clusteredIndex)
    }

    func testCollationIsOmittedUntilItSaysSomething() {
        var draft = CreateCollectionDraft()
        XCTAssertNil(draft.collationDocument())

        draft.caseInsensitive = true
        let promoted = draft.collationDocument()
        XCTAssertEqual(promoted?.string(atPath: "locale"), "en", "the shortcut needs a real ICU locale")
        XCTAssertEqual(promoted?.int64(atPath: "strength"), 2)

        draft.caseInsensitive = false
        draft.collationLocale = "de"
        XCTAssertEqual(draft.collationDocument()?.string(atPath: "locale"), "de")
        XCTAssertNil(draft.collationDocument()?["strength"])
    }

    func testValidatorSeedParsesAndReachesTheCommand() {
        var draft = CreateCollectionDraft()
        draft.name = "people"
        draft.addsValidator = true
        XCTAssertNil(draft.validatorError, "the shipped seed must parse")
        XCTAssertNotNil(draft.validatorDocument)

        let command = draft.options().commandFields()
        XCTAssertNotNil(command["validator"])
        XCTAssertEqual(command.string(atPath: "validationLevel"), "strict")
        XCTAssertEqual(command.string(atPath: "validationAction"), "error")
    }

    func testBrokenValidatorBlocksCreation() {
        var draft = CreateCollectionDraft()
        draft.name = "people"
        draft.addsValidator = true
        draft.validatorText = "{ $jsonSchema: "
        XCTAssertNotNil(draft.validatorError)
        XCTAssertNotNil(draft.optionError)
        XCTAssertFalse(draft.isValid)
        XCTAssertNil(draft.options().validator)
    }

    // MARK: - Operation strip (DBOV-5)

    func testCloneProgressIsDeterminateWhenTheSourceCountIsKnown() {
        var operation = OverviewOperation(title: "Cloning", completed: 0, total: 100_000)
        XCTAssertEqual(operation.fraction, 0)
        operation.completed = 25_000
        XCTAssertEqual(operation.fraction ?? 0, 0.25, accuracy: 0.0001)
        XCTAssertEqual(operation.detailText, "25,000 of 100,000 documents copied")

        let unknown = OverviewOperation(title: "Cloning", completed: 7, total: nil)
        XCTAssertNil(unknown.fraction)
        XCTAssertEqual(unknown.detailText, "7 documents copied")
    }

    // MARK: - Model behaviour, live server

    @MainActor
    private func makeModel(
        database: String,
        readOnly: Bool = false
    ) async throws -> (DatabaseOverviewModel, MongoSession, ToastCenter, ConfirmCenter) {
        let session = MongoSession(
            target: MongoTarget(
                name: "overview-tests",
                uri: DevServers.standalone,
                isReadOnly: readOnly,
                defaultDatabase: "admin",
                connectTimeoutMS: 8_000,
                socketTimeoutMS: 60_000
            )
        )
        try await session.connect()
        var profile = ConnectionProfile(name: "overview-tests", environment: .dev, uriString: DevServers.standalone)
        profile.isReadOnly = readOnly
        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600
        let confirms = ConfirmCenter()
        confirms.prodDelaySeconds = 0
        let model = DatabaseOverviewModel(
            database: database,
            session: session,
            profile: profile,
            toasts: toasts,
            confirms: confirms
        )
        return (model, session, toasts, confirms)
    }

    @MainActor
    private func waitUntil(
        _ label: String,
        seconds: Double = 60,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        XCTFail("timed out waiting for \(label)")
    }

    @MainActor
    func testOverviewTotalsMatchServerDbStats() async throws {
        let (model, session, _, _) = try await makeModel(database: DevServers.Seeded.shop)
        defer { Task { await session.disconnect() } }

        model.load(firstLoad: true)
        try await waitUntil("shop stats") { model.phase == .loaded || model.errorMessage != nil }
        XCTAssertNil(model.errorMessage)

        let raw = try await TestEnv.withLiveDatabase(DevServers.Seeded.shop) { db -> BSONDocument in
            let connection = try await db.pool.next(for: .basic)
            let reply = try await connection.execute(
                ["dbStats": 1],
                namespace: db.commandNamespace,
                sessionId: connection.implicitSessionId
            )
            return try reply.getDocument()
        }

        XCTAssertEqual(model.totals.documentCount, raw.int64(atPath: "objects"), "objects")
        XCTAssertEqual(model.totals.dataSize, raw.int64(atPath: "dataSize"), "dataSize")
        XCTAssertEqual(model.totals.indexSize, raw.int64(atPath: "indexSize"), "indexSize")
        XCTAssertEqual(model.totals.storageSize, raw.int64(atPath: "storageSize"), "storageSize")
        XCTAssertEqual(Int64(model.totals.collectionCount), raw.int64(atPath: "collections"), "collections")
        XCTAssertEqual(Int64(model.totals.viewCount), raw.int64(atPath: "views"), "views")
        model.stop()
    }

    @MainActor
    func testEmptyDatabaseProducesTheEmptyState() async throws {
        let (model, session, _, _) = try await makeModel(database: "kalki_test_overview_absent")
        defer { Task { await session.disconnect() } }

        model.load(firstLoad: true)
        try await waitUntil("empty listing") { model.phase == .loaded || model.errorMessage != nil }
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(model.isEmptyDatabase)
        XCTAssertEqual(model.summaryText, "0 collections")
        model.stop()
    }

    @MainActor
    func testReadOnlyProfileRefusesCreationAtTheServiceLayer() async throws {
        let scratch = TestEnv.scratchName("overview")
        let (model, session, toasts, _) = try await makeModel(database: scratch, readOnly: true)
        defer { Task { await session.disconnect() } }

        XCTAssertTrue(model.isReadOnly)
        XCTAssertEqual(model.mutationHelp("x"), DatabaseOverviewModel.readOnlyHelp)

        model.createCollection(name: "nope", options: CreateCollectionOptions())
        try await waitUntil("read-only refusal") { toasts.toasts.contains { $0.tone == .error } }
        let message = toasts.toasts.first { $0.tone == .error }?.message ?? ""
        XCTAssertTrue(message.lowercased().contains("read-only"), message)
        model.stop()
    }

    // MARK: - Harness drivers
    //
    // `Support/Registry.swift` is integrator-owned, so until the wave integrator adds
    // `+ OverviewSelfTests.cases` / `+ OverviewSnapshots.cases` / `+ OverviewSmokeSteps.cases`
    // to the three aggregates, these drivers run the exact same case lists through the exact same
    // runners. They are the evidence that the area's harness contribution is green.

    func testOverviewSelfTestSuitePassesAgainstTheLiveServer() async throws {
        // Duplicates `swift run Kalki --selftest overview`; fans out dbStats/collStats across
        // every seeded database, so it is opt-in. See TestEnv.skipUnlessHeavySuitesEnabled.
        try TestEnv.skipUnlessHeavySuitesEnabled("Overview self-test suite")
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            OverviewSelfTests.cases,
            area: OverviewSelfTests.area,
            emit: { line in
                lines.append(line)
                print(line)
                fflush(stdout)
            }
        )
        XCTAssertTrue(report.allPassed, lines.joined(separator: "\n"))
        XCTAssertEqual(report.total, OverviewSelfTests.cases.count)
    }

    @MainActor
    func testOverviewSnapshotsRenderNonBlank() throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".artifacts", isDirectory: true)
            .appendingPathComponent("snapshots", isDirectory: true)
        let result = SnapshotRunner.writeAll(OverviewSnapshots.cases, to: directory, emit: { _ in })
        XCTAssertTrue(result.failures.isEmpty, "\(result.failures)")
        XCTAssertEqual(result.written.count, OverviewSnapshots.cases.count)
        for url in result.written {
            let pixels = try SnapshotRunner.inspect(imageData: try Data(contentsOf: url))
            XCTAssertFalse(pixels.isBlank, "\(url.lastPathComponent) rendered blank")
        }
    }

    @MainActor
    func testOverviewSmokeStepsPass() async throws {
        for step in OverviewSmokeSteps.cases {
            do {
                try await step.run()
            } catch {
                XCTFail("smoke step \(step.name) failed: \(error)")
            }
        }
    }

    @MainActor
    func testCreateDropRoundTripInScratchDatabase() async throws {
        let scratch = TestEnv.scratchName("overview")
        let (model, session, _, confirms) = try await makeModel(database: scratch)
        defer {
            Task {
                try? await session.dropDatabase(name: scratch)
                await session.disconnect()
            }
        }

        model.load(firstLoad: true)
        try await waitUntil("initial listing") { model.phase == .loaded }

        var draft = CreateCollectionDraft()
        draft.name = "unit_capped"
        draft.capped = true
        draft.cappedSizeMB = "4"
        model.createCollection(name: draft.trimmedName, options: draft.options())
        try await waitUntil("collection to appear") {
            model.collections.contains { $0.name == "unit_capped" }
        }

        let created = try XCTUnwrap(model.collection(named: "unit_capped"))
        XCTAssertEqual(created.options.bool(atPath: "capped"), true)
        XCTAssertEqual(created.options.int64(atPath: "size"), 4 * 1_048_576)

        model.drop(created)
        try await waitUntil("drop confirmation") { confirms.current != nil }
        let request = try XCTUnwrap(confirms.current)
        XCTAssertNil(request.typeToConfirm, "an empty collection needs no typed name")
        confirms.resolve(.confirm)
        try await waitUntil("collection to disappear") {
            !model.collections.contains { $0.name == "unit_capped" }
        }
        model.stop()
    }
}

