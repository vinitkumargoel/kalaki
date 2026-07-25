import AppKit
import Foundation
import MongoKitten

/// End-to-end self-tests for the query bar, execution, paging and history, run through the real
/// ``DocumentsModel`` against the live dev server.
///
///     swift run Kalki --selftest documents
///
/// Registration: the integrator adds `+ DocumentsSelfTests.cases` to `Registry.selfTests`.
///
/// Every case drives the model exactly as the UI does — there are no stubbed sessions and no
/// fixture pages. Nothing here mutates `shop`; the cancellation case starts a deliberately
/// expensive `$where` scan and then kills it, with a `maxTimeMS` ceiling as a safety net so a
/// failed kill still cannot leave work running on the shared server.
enum DocumentsSelfTests {

    static let area = "documents"

    // MARK: - Harness

    /// A per-document JavaScript predicate that never matches: ~1.2 M invocations of a busy loop,
    /// which is slow enough to observe in `currentOp` and to cancel.
    private static let expensiveFilter =
        "{ $where: \"var x = 0; for (var i = 0; i < 20000; i++) { x += i; } return false;\" }"

    @MainActor
    struct Harness {
        let model: DocumentsModel
        let profile: ConnectionProfile
        let session: MongoSession
        let history: HistoryStore
        let toasts: ToastCenter
        let settings: SettingsStore
        let directory: URL
        let suiteName: String

        func tearDown() async {
            model.stop()
            await session.disconnect()
            UserDefaults.standard.removeSuite(named: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @MainActor
    static func makeHarness(
        database: String = DevServers.Seeded.shop,
        collection: String = DevServers.Seeded.ordersCollection,
        configure: (SettingsStore) -> Void = { _ in }
    ) throws -> Harness {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalki-t14-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let suiteName = "kalki.t14.\(UUID().uuidString)"
        let defaults = try expectUnwrap(UserDefaults(suiteName: suiteName), "isolated defaults")
        let settings = SettingsStore(defaults: defaults)
        configure(settings)

        let history = HistoryStore(
            directory: directory,
            fileName: "history.json",
            retentionLimit: { [weak settings] in settings?.historyRetention.limit }
        )
        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600

        var profile = ConnectionProfile(
            name: "t14-dev",
            environment: .dev,
            uriString: DevServers.standalone(database: database)
        )
        profile.advanced.connectTimeoutMS = 8_000
        profile.advanced.socketTimeoutMS = 60_000

        let session = MongoSession(profile: profile, secret: nil)
        let target = TabTarget(connectionID: profile.id, database: database, collection: collection)
        let model = DocumentsModel(
            tabID: UUID(),
            target: target,
            database: database,
            collection: collection,
            session: session,
            profile: profile,
            settings: settings,
            history: history,
            toasts: toasts
        )
        return Harness(
            model: model,
            profile: profile,
            session: session,
            history: history,
            toasts: toasts,
            settings: settings,
            directory: directory,
            suiteName: suiteName
        )
    }

    /// Polls `condition` on the main actor until it holds or the budget runs out.
    @MainActor
    static func wait(
        _ label: String,
        seconds: Double = 60,
        until condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        throw SelfTestFailure("timed out after \(Int(seconds)) s waiting for \(label)")
    }

    /// Waits for a terminal phase and fails loudly if the query errored.
    @MainActor
    static func waitForLoad(_ model: DocumentsModel, seconds: Double = 60) async throws {
        try await wait("the query to finish", seconds: seconds) {
            switch model.phase {
            case .loaded, .error: return true
            case .idle, .running: return false
            }
        }
        if let error = model.phase.error {
            throw SelfTestFailure("query failed: \(error.localizedDescription)")
        }
    }

    private static func isoText(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    // MARK: - Cases

    static var cases: [SelfTestCase] {
        executionCases + performanceCases + syntaxCases + pagingCases + historyCases
            + cancellationCases + exportCases
    }

    // MARK: Export to language (GAPS §3, CTX-7)

    /// The query bar's half of "Export to language". The exported ``QuerySpec`` is replayed
    /// against the live server and has to return the page the tab is showing — a snippet that
    /// silently drops the projection or the skip would still "look right" without this.
    private static var exportCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "export-carries-every-option-as-executed") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.draft.filterText = "{ status: \"shipped\" }"
                model.draft.projectionText = "{ orderNumber: 1, status: 1, total: 1 }"
                model.draft.sortText = "{ orderNumber: 1 }"
                model.draft.skipText = "5"
                model.draft.limitText = "12"
                model.draft.collationText = "{ locale: \"en\", strength: 2 }"
                // `resetSkip: false` is the paging/refresh path — a plain Run deliberately sends
                // the user back to page one (QRY-4), which would wipe the skip under test.
                model.run(resetSkip: false)
                try await waitForLoad(model)

                let shown = try expectUnwrap(model.page, "result page").docs
                try expect(!shown.isEmpty, "the tab is showing rows to export")

                try expect(model.canExportCode, "export is offered: \(model.codeExportBlockedReason ?? "")")
                let spec = try expectUnwrap(model.codeExportSpec, "exported spec")

                try expectEqual(spec.db, DevServers.Seeded.shop, "database")
                try expectEqual(spec.coll, DevServers.Seeded.ordersCollection, "collection")
                try expectEqual(spec.skip, 5, "skip travels")
                try expectEqual(spec.limit, 12, "limit travels")
                try expectEqual(spec.filter?.keys.first, "status", "filter travels")
                try expectEqual(spec.projection?.keys.count, 3, "projection travels")
                try expectEqual(spec.sort?.keys.first, "orderNumber", "sort travels")
                try expectEqual(spec.collation?.string(atPath: "locale"), "en", "collation travels")

                // Replaying the exported spec has to reproduce the screen exactly.
                let replay = try await harness.session.runQuery(spec)
                try expectEqual(
                    replay.docs.count,
                    shown.count,
                    "the exported find returns the same number of rows"
                )
                try expectEqual(
                    replay.docs.first.flatMap { $0.string(atPath: "orderNumber") },
                    shown.first.flatMap { $0.string(atPath: "orderNumber") },
                    "…starting at the same document"
                )
                try expectEqual(
                    replay.docs.first?.keys.sorted(),
                    shown.first?.keys.sorted(),
                    "…projected to the same fields"
                )

                // Every target has to carry all six options, not just the filter.
                let offer = model.codeExportOffer
                try expectEqual(offer.kind, .find, "the offer is a find export")
                try expectEqual(offer.namespace, "shop.orders", "the offer names the namespace")
                let source = try expectUnwrap(offer.source, "offered source")
                for language in CodeLanguage.allCases {
                    let code = CodeExporter.code(
                        CodeExportRequest(
                            source: source,
                            language: language,
                            connectionURI: harness.profile.uriString
                        )
                    )
                    try expect(code.contains("shipped"), "\(language.title) carries the filter")
                    try expect(code.contains("orderNumber"), "\(language.title) carries sort/projection")
                    try expect(code.contains("12"), "\(language.title) carries the limit")
                    try expect(code.contains("5"), "\(language.title) carries the skip")
                    try expect(code.lowercased().contains("collation"), "\(language.title) carries collation")
                }
            },

            SelfTestCase.mainActor(area: area, name: "export-follows-paging-and-header-sort") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.start()
                try await waitForLoad(model)
                let firstSkip = try expectUnwrap(model.codeExportSpec, "page one spec").skip
                try expectEqual(firstSkip, 0, "page one exports skip 0")

                model.nextPage()
                try await waitForLoad(model)
                let second = try expectUnwrap(model.codeExportSpec, "page two spec")
                try expectEqual(
                    second.skip,
                    model.pageSkip,
                    "the export follows the user onto page two"
                )

                model.applyHeaderSort(field: "orderNumber")
                try await waitForLoad(model)
                let sorted = try expectUnwrap(model.codeExportSpec, "sorted spec")
                try expectEqual(
                    sorted.sort?.keys.first,
                    "orderNumber",
                    "a header click reaches the export, not just the run"
                )
            },

            SelfTestCase.mainActor(area: area, name: "export-is-refused-while-the-query-is-invalid") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.draft.filterText = "{ status: }"
                try expect(!model.canExportCode, "a filter that does not parse blocks the export")
                let reason = try expectUnwrap(model.codeExportBlockedReason, "blocked reason")
                try expect(reason.contains("filter"), "the tooltip names the filter, got: \(reason)")
                try expect(model.codeExportOffer.source == nil, "no source is offered")

                // Inert, not throwing: a stale ⌘⇧E must not raise a sheet on a broken query.
                CodeExportPresenter.shared.dismiss()
                model.exportToLanguage()
                try expect(!CodeExportPresenter.shared.isPresenting, "a blocked export raises no sheet")

                // A bad *option* blocks it too, and says which one.
                model.draft.filterText = QueryDraft.seededFilter
                model.draft.limitText = "0"
                try expect(!model.canExportCode, "an out-of-range limit blocks the export")
                let optionReason = try expectUnwrap(model.codeExportBlockedReason, "option reason")
                try expect(
                    optionReason.hasPrefix("Limit"),
                    "the tooltip names the field, got: \(optionReason)"
                )

                model.draft.limitText = "50"
                try expect(model.canExportCode, "fixing the option re-enables the export")
                try expect(model.codeExportBlockedReason == nil, "and clears the tooltip")
            },
        ]
    }

    // MARK: Performance (PRD §4 — "document page render at 60 fps", measured end to end)

    private static var performanceCases: [SelfTestCase] {
        [
            /// The headline path: open a Documents tab on the 1.2 M-document `shop.orders` and
            /// have the first page on screen. Connect is included, because that is what a user
            /// clicking a collection actually waits for.
            SelfTestCase.mainActor(area: area, name: "first-page-of-1-2m-orders-lands-within-500ms") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                let clock = ContinuousClock()
                let start = clock.now
                model.start()
                try await waitForLoad(model)
                let elapsed = clock.now - start
                let elapsedMS = Double(elapsed.components.seconds) * 1_000
                    + Double(elapsed.components.attoseconds) / 1e15

                let page = try expectUnwrap(model.page, "first page")
                try expectEqual(page.docs.count, harness.settings.defaultQueryLimit, "a full page")
                try expect(
                    elapsedMS < 500,
                    "connect + first page of \(DevServers.Seeded.shop)."
                    + "\(DevServers.Seeded.ordersCollection) must land within 500 ms; took "
                    + String(format: "%.0f", elapsedMS) + " ms"
                )
                print("     measured: connect + first page of 1.2 M orders in "
                      + String(format: "%.0f", elapsedMS) + " ms "
                      + "(server \(String(format: "%.0f", page.executionMS)) ms, budget 500 ms)")
            },

            /// Table / JSON / Tree are three renderings of one page. Switching between them must
            /// not touch the server: same documents, same identity, same measured execution time.
            SelfTestCase.mainActor(area: area, name: "view-modes-share-one-page-without-refetching") {
                DocumentsTableModule.install()
                DocumentJSONModule.install()
                DocumentTreeModule.install()

                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                model.start()
                try await waitForLoad(model)

                let page = try expectUnwrap(model.page, "first page")
                let ids = model.documents.map { String(describing: $0["_id"]) }
                try expect(!ids.isEmpty, "the first page returned rows")

                for mode in DocumentViewMode.allCases {
                    try expect(
                        DocumentResultViewRegistry.isRegistered(mode),
                        "\(mode.title) has no renderer registered"
                    )
                    model.viewMode = mode
                    // Give any refetch a chance to start before asserting that none did.
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    try expect(!model.phase.isRunning, "switching to \(mode.title) started a query")
                    try expectEqual(
                        model.documents.map { String(describing: $0["_id"]) },
                        ids,
                        "\(mode.title) shows a different result set"
                    )
                    try expectEqual(
                        model.page?.executionMS ?? -1,
                        page.executionMS,
                        "\(mode.title) replaced the page instead of re-rendering it"
                    )
                }
            },
        ]
    }

    // MARK: Execution (QRY-1, QRY-4, SHELL-3)

    private static var executionCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "auto-runs-seeded-filter-on-open") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                try expectEqual(model.draft.filterText, QueryDraft.seededFilter, "bar seeded with { }")
                model.start()
                try expect(model.phase.isRunning, "run starts immediately (STATE-2)")
                try await waitForLoad(model)

                let page = try expectUnwrap(model.page, "first page")
                try expectEqual(page.docs.count, harness.settings.defaultQueryLimit, "page size = limit")
                try expect(page.executionMS > 0, "execution time measured, got \(page.executionMS)")

                try await wait("the count to land") { model.count != nil }
                let count = try expectUnwrap(model.count, "count")
                try expect(
                    count.value >= Int64(DevServers.Seeded.ordersMinimumCount),
                    "counted \(count.value) orders, expected at least \(DevServers.Seeded.ordersMinimumCount)"
                )

                let range = try expectUnwrap(model.resultRangeText, "results header range")
                try expect(range.hasPrefix("1–50 of "), "range reads '1–50 of …', got \(range)")
                try expect(range.hasSuffix(" ms"), "range ends with the execution time, got \(range)")
            },

            SelfTestCase.mainActor(area: area, name: "columns-and-selection-follow-the-page") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                model.start()
                try await waitForLoad(model)

                let columns = model.columns
                try expect(!columns.isEmpty, "columns derived from the page")
                try expectEqual(columns.first?.field ?? "", "_id", "_id is the first column (VIEW-2)")
                try expect(
                    columns.map(\.field).contains("status"),
                    "status column present, got \(columns.map(\.field))"
                )

                let first = try expectUnwrap(model.documents.first, "first document")
                let key = model.key(for: first, index: 0)
                model.selection = [key]
                try expectEqual(model.selectedDocuments.count, 1, "selection resolves to a document")

                model.hiddenColumns = ["status"]
                try expect(
                    !model.visibleColumns.map(\.field).contains("status"),
                    "hidden columns drop out of visibleColumns"
                )
            },

            SelfTestCase.mainActor(area: area, name: "collection-stats-feed-the-status-bar") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                model.start()
                try await waitForLoad(model)
                try await wait("collection stats") { model.collectionStats != nil }

                let stats = try expectUnwrap(model.collectionStats, "collStats")
                try expect(stats.indexCount >= 1, "orders has indexes, got \(stats.indexCount)")
                try expect(stats.dataSize > 0, "orders has data, got \(stats.dataSize)")
                try expect(
                    stats.documentCount >= Int64(DevServers.Seeded.ordersMinimumCount),
                    "collStats agrees the collection is large, got \(stats.documentCount)"
                )

                let status = try expectUnwrap(model.tabStatusText, "status-bar text")
                try expect(status.hasPrefix("orders · "), "status starts with the collection, got \(status)")
                try expect(status.contains("indexes"), "status names the index count, got \(status)")
                try expect(status.contains(" ms"), "status carries the result range, got \(status)")
            },

            SelfTestCase.mainActor(area: area, name: "count-strategies-both-produce-a-total") {
                let harness = try makeHarness { $0.countStrategy = .alwaysEstimate }
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                model.start()
                try await waitForLoad(model)
                try await wait("the estimated count") { model.count != nil }

                let estimate = try expectUnwrap(model.count, "estimated count")
                try expectEqual(estimate.strategy, .metadata, "an empty filter uses collection metadata")
                try expect(estimate.isEstimate, "always-estimate marks the number with ~")
                try expect(
                    estimate.value >= Int64(DevServers.Seeded.ordersMinimumCount),
                    "metadata count \(estimate.value) is plausible"
                )
                try expect(estimate.displayText.hasPrefix("~"), "display text carries the ~ prefix")

                let shippedSpec = QuerySpec(
                    db: DevServers.Seeded.shop,
                    coll: DevServers.Seeded.ordersCollection,
                    filter: ["status": "shipped"]
                )
                let capped = try await QueryCountService.count(
                    session: harness.session,
                    spec: shippedSpec,
                    strategy: .alwaysEstimate,
                    budgetMS: 30_000
                )
                try expectEqual(capped.strategy, .capped, "a filtered estimate is capped, not metadata")
                try expect(capped.value > 0, "there are shipped orders, got \(capped.value)")

                let exact = try await QueryCountService.count(
                    session: harness.session,
                    spec: shippedSpec,
                    strategy: .exactThenEstimate,
                    budgetMS: 30_000
                )
                try expect(exact.value > 0, "the exact path also counts shipped orders, got \(exact.value)")
            },
        ]
    }

    // MARK: Syntax (QRY-3, QRY-7)

    private static var syntaxCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "relaxed-helpers-match-live-documents") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                model.start()
                try await waitForLoad(model)

                let sample = try expectUnwrap(model.documents.first, "a seeded order")
                let identifier = try expectUnwrap(sample["_id"] as? ObjectId, "its ObjectId")

                model.draft.filterText = "{ _id: ObjectId(\"\(identifier.hexString)\") }"
                try expect(model.draft.isRunnable, "ObjectId() parses")
                model.run()
                try await waitForLoad(model)
                try expectEqual(model.documents.count, 1, "the ObjectId() filter matched exactly one document")

                if let placedAt = sample["placedAt"] as? Date {
                    let iso = isoText(placedAt.addingTimeInterval(-1))
                    model.draft.filterText =
                        "{ _id: ObjectId(\"\(identifier.hexString)\"), placedAt: { $gte: ISODate(\"\(iso)\") } }"
                    try expect(model.draft.isRunnable, "ISODate() parses")
                    model.run()
                    try await waitForLoad(model)
                    try expectEqual(model.documents.count, 1, "the ISODate() filter matched the same document")
                }

                model.draft.filterText = "{ status: 'shipped' }"
                try expect(model.draft.isRunnable, "single quotes and unquoted keys parse")
                model.run()
                try await waitForLoad(model)
                try expect(!model.documents.isEmpty, "the relaxed single-quoted filter returned rows")
                try expect(
                    model.documents.allSatisfy { ($0["status"] as? String) == "shipped" },
                    "every returned document really is shipped"
                )
            },

            SelfTestCase.mainActor(area: area, name: "parse-errors-position-and-block-run") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                model.start()
                try await waitForLoad(model)
                let loadedMS = try expectUnwrap(model.page, "first page").executionMS

                model.draft.filterText = "{ status: }"
                let issue = try expectUnwrap(model.issues[.filter], "inline parse error")
                let position = try expectUnwrap(issue.position, "caret position")
                try expect(position > 0, "the error carries a character position, got \(position)")
                try expect(
                    issue.displayText.contains("at character \(position + 1)"),
                    "the error text names the 1-based column, got \(issue.displayText)"
                )
                try expect(!model.draft.isRunnable, "Run is disabled while the filter is broken")

                model.run()
                try expect(!model.phase.isRunning, "a broken filter is never sent to the server")
                try expectEqual(model.page?.executionMS ?? -1, loadedMS, "the previous page is untouched")
                try expectEqual(model.caretRequest ?? -1, position, "Run moves the caret to the error")

                model.draft.filterText = "{ status: \"shipped\" }"
                try expect(model.issues.isEmpty, "fixing the text clears the error")
                try expect(model.draft.isRunnable, "Run is enabled again")
                model.run()
                try await waitForLoad(model)
                try expect(!model.documents.isEmpty, "the corrected filter runs")
            },

            SelfTestCase.mainActor(area: area, name: "option-fields-validate-independently") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.draft.limitText = "zero"
                try expect(model.issues[.limit] != nil, "a non-numeric limit is reported")
                try expect(model.hasOptionIssues, "the Options disclosure carries the error tone")
                try expect(!model.draft.isRunnable, "Run is blocked by an invalid option")
                try expect(model.issues[.filter] == nil, "a bad limit does not blame the filter")

                model.draft.limitText = "25"
                model.draft.sortText = "{ placedAt: "
                try expect(model.issues[.sort] != nil, "an unterminated sort is reported")

                model.draft.sortText = "{ placedAt: -1 }"
                try expect(model.issues.isEmpty, "valid options clear every issue")
                try expectEqual(model.draft.optionsSummary ?? "", "sort placedAt ↓ · limit 25", "QRY-2 summary")

                model.start()
                try await waitForLoad(model)
                try expectEqual(model.documents.count, 25, "the limit reached the server")
                let dates = model.documents.compactMap { $0["placedAt"] as? Date }
                try expectEqual(dates.count, 25, "every row carries placedAt")
                try expect(
                    zip(dates, dates.dropFirst()).allSatisfy { $0 >= $1 },
                    "the server applied the descending sort"
                )
            },

            SelfTestCase.mainActor(area: area, name: "syntax-highlighter-colours-live-filter-text") {
                let text = "{ status: \"shipped\", total: { $gt: 100 }, at: ISODate(\"2024-01-01\"), ok: true, note: null }"
                let characters = Array(text)
                let tokens = QuerySyntaxHighlighter.tokens(in: text)
                func kind(of word: String) throws -> QuerySyntaxHighlighter.TokenKind {
                    let found = tokens.first { String(characters[$0.range]) == word }
                    return try expectUnwrap(found, "token for \(word)").kind
                }
                try expectEqual(try kind(of: "$gt"), .operatorName, "operators get the operator colour")
                try expectEqual(try kind(of: "\"shipped\""), .string, "strings get the string colour")
                try expectEqual(try kind(of: "100"), .number, "numbers get the number colour")
                try expectEqual(try kind(of: "status"), .fieldName, "field names get the text colour")
                try expectEqual(try kind(of: "ISODate"), .helper, "helper constructors get the date colour")
                try expectEqual(try kind(of: "true"), .boolean, "booleans get the boolean colour")
                try expectEqual(try kind(of: "null"), .null, "null gets the null colour")

                for token in tokens {
                    try expect(
                        QuerySyntaxHighlighter.nsRange(for: token.range, in: text) != nil,
                        "every token maps onto a UTF-16 range"
                    )
                }

                // Half-typed text must still colour, and must not trip the lexer.
                let partial = QuerySyntaxHighlighter.tokens(in: "{ status: \"pa")
                try expect(partial.contains { $0.kind == .fieldName }, "an unfinished filter still colours its key")
                try expect(QuerySyntaxHighlighter.tokens(in: "").isEmpty, "empty text produces no tokens")
            },

            SelfTestCase.mainActor(area: area, name: "copy-as-mongosh-and-clear-filter") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                model.draft.filterText = "{ status: \"shipped\" }"
                model.draft.sortText = "{ placedAt: -1 }"
                model.draft.limitText = "25"

                let command = model.mongoshCommand
                try expect(command.hasPrefix("db.orders.find("), "the command targets the collection: \(command)")
                try expect(command.contains("\"status\""), "the filter is serialised: \(command)")
                try expect(command.contains(".sort("), "the sort is serialised: \(command)")
                try expect(command.contains(".limit(25)"), "the limit is serialised: \(command)")

                model.copyMongoshCommand()
                try expectEqual(
                    NSPasteboard.general.string(forType: .string) ?? "",
                    command,
                    "CTX-7 copied the command"
                )

                model.clearFilter()
                try expectEqual(model.draft.filterText, QueryDraft.seededFilter, "Clear Filter resets the bar")
                try await waitForLoad(model)
                try expect(!model.documents.isEmpty, "clearing the filter re-ran the query")
            },
        ]
    }

    // MARK: Paging (QRY-4)

    private static var pagingCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "pagination-walks-a-large-collection") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                model.draft.limitText = "25"
                model.draft.sortText = "{ _id: 1 }"
                model.start()
                try await waitForLoad(model)

                try expect(!model.canGoPreviousPage, "‹ is disabled on the first page")
                try expect(model.canGoNextPage, "› is enabled while more pages exist")
                let firstIDs = model.documents.compactMap { ($0["_id"] as? ObjectId)?.hexString }
                try expectEqual(firstIDs.count, 25, "a full first page")

                model.nextPage()
                try await waitForLoad(model)
                try expectEqual(model.pageSkip, 25, "skip advanced by the page size")
                let secondIDs = model.documents.compactMap { ($0["_id"] as? ObjectId)?.hexString }
                try expect(Set(firstIDs).isDisjoint(with: Set(secondIDs)), "page 2 holds different documents")
                let range = try expectUnwrap(model.resultRangeText, "range")
                try expect(range.hasPrefix("26–50 of "), "the range follows the window, got \(range)")
                try expect(model.canGoPreviousPage, "‹ is enabled off the first page")

                // Deep paging over a million-document collection.
                model.draft.skipText = "900000"
                model.run(resetSkip: false, recordHistory: false)
                try await waitForLoad(model)
                try expectEqual(model.documents.count, 25, "a deep page still returns a full window")
                try expectEqual(model.pageSkip, 900_000, "the deep window is what the server was asked for")

                model.previousPage()
                try await waitForLoad(model)
                try expectEqual(model.pageSkip, 899_975, "‹ steps back by exactly one page")
            },

            SelfTestCase.mainActor(area: area, name: "zero-result-filter-reaches-the-empty-state") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                model.draft.filterText = "{ status: \"no-such-status-\(UUID().uuidString)\" }"
                model.start()
                try await waitForLoad(model)

                try expect(model.isEmptyResult, "STATE-1 empty result")
                try expectEqual(
                    model.emptyResultKind,
                    .noMatches,
                    "a filtered zero-row page is the 'no matches' state, not 'collection is empty'"
                )
                try expect(!model.canGoNextPage, "› is disabled with nothing to page to")
                try await wait("the zero count") { model.count != nil }
                try expectEqual(model.count?.value ?? -1, 0, "the count agrees nothing matched")
                let range = try expectUnwrap(model.resultRangeText, "range")
                try expect(range.hasPrefix("0 of "), "the range says nothing matched, got \(range)")

                model.clearFilter()
                try await waitForLoad(model)
                try expect(!model.isEmptyResult, "Clear filter brings the documents back")
            },

            /// STATE-1 keeps three zero-row states apart; before this case only "no matches" was
            /// ever driven live. `playground.empty_collection` really holds nothing, so this is
            /// the empty-collection branch, and walking `skip` past the end is the third.
            SelfTestCase.mainActor(area: area, name: "empty-collection-and-past-last-page-states") {
                let harness = try makeHarness(database: "playground", collection: "empty_collection")
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                model.start()
                try await waitForLoad(model)

                try expect(model.isEmptyResult, "an empty collection lands on a zero-row page")
                try expectEqual(model.emptyResultKind, .emptyCollection, "STATE-1 empty collection")
                try expect(model.isUnfiltered, "no filter was applied")
                try await wait("the zero count") { model.count != nil }
                try expectEqual(model.count?.value ?? -1, 0, "the server agrees it is empty")

                // Third branch: a real collection, paged past its end.
                let paged = try makeHarness()
                defer { Task { await paged.tearDown() } }
                paged.model.draft.limitText = "25"
                paged.model.start()
                try await waitForLoad(paged.model)
                paged.model.draft.skipText = "99000000"
                paged.model.run(resetSkip: false, recordHistory: false)
                try await waitForLoad(paged.model)
                try expect(paged.model.isEmptyResult, "skipping past the end returns no rows")
                try expectEqual(paged.model.emptyResultKind, .pastLastPage, "STATE-1 past last page")

                paged.model.goToFirstPage()
                try await waitForLoad(paged.model)
                try expectEqual(paged.model.pageSkip, 0, "the First page CTA returns to skip 0")
                try expect(!paged.model.isEmptyResult, "documents come back on the first page")
            },

            SelfTestCase.mainActor(area: area, name: "header-sort-applies-server-side") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                model.draft.limitText = "20"
                model.start()
                try await waitForLoad(model)

                model.applyHeaderSort(field: "placedAt")
                try expectEqual(model.sortDirection(for: "placedAt") ?? 0, 1, "the first click sorts ascending")
                try await waitForLoad(model)
                let ascending = model.documents.compactMap { $0["placedAt"] as? Date }
                try expect(ascending.count > 1, "rows carry placedAt")
                try expect(
                    zip(ascending, ascending.dropFirst()).allSatisfy { $0 <= $1 },
                    "ascending order came back from the server"
                )

                model.applyHeaderSort(field: "placedAt")
                try expectEqual(model.sortDirection(for: "placedAt") ?? 0, -1, "the second click sorts descending")
                try await waitForLoad(model)
                let descending = model.documents.compactMap { $0["placedAt"] as? Date }
                try expect(
                    zip(descending, descending.dropFirst()).allSatisfy { $0 >= $1 },
                    "descending order came back from the server"
                )

                model.applyHeaderSort(field: "placedAt")
                try expect(model.sortDirection(for: "placedAt") == nil, "the third click clears the sort")
            },
        ]
    }

    // MARK: History (QRY-6)

    private static var historyCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "history-records-and-replays-runs") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                model.draft.filterText = "{ status: \"shipped\" }"
                model.start()
                try await waitForLoad(model)

                let recorded = try expectUnwrap(harness.history.entries(for: model.namespace).first, "history entry")
                try expectEqual(recorded.filterText, "{ status: \"shipped\" }", "the filter text is recorded verbatim")
                try expect(recorded.durationMS > 0, "the duration is recorded, got \(recorded.durationMS)")
                try expect(recorded.resultCount > 0, "the row count is recorded")
                try expect(recorded.profileID == harness.profile.id, "provenance is recorded")

                model.draft.filterText = "{ status: \"delivered\" }"
                model.run()
                try await waitForLoad(model)
                try expectEqual(harness.history.entries(for: model.namespace).count, 2, "two distinct runs")

                // Paging is the same query, so it must not fill the history.
                model.nextPage()
                try await waitForLoad(model)
                try expectEqual(harness.history.entries(for: model.namespace).count, 2, "paging records nothing")

                let replay = try expectUnwrap(harness.history.entries(for: model.namespace).last, "the oldest entry")
                model.apply(replay)
                try await waitForLoad(model)
                try expectEqual(model.draft.filterText, replay.filterText, "re-run restored the filter")
                try expectEqual(model.pageSkip, 0, "re-run restored the recorded window")
                try expect(!model.documents.isEmpty, "the replayed query returned rows")
                try expectEqual(
                    harness.history.entries(for: model.namespace).count,
                    2,
                    "an identical re-run collapses onto the existing entry"
                )
            },

            SelfTestCase.mainActor(area: area, name: "saved-queries-persist-across-relaunch") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                model.draft.filterText = "{ total: { $gt: 500 } }"
                model.draft.sortText = "{ total: -1 }"
                model.saveCurrentQuery(name: "Big orders")

                try expect(model.savedQueries.contains { $0.name == "Big orders" }, "saved into the store")

                // A fresh store over the same file is exactly what a relaunch does.
                let reopened = HistoryStore(directory: harness.directory, fileName: "history.json")
                let saved = try expectUnwrap(
                    reopened.savedQueries(for: model.namespace).first { $0.name == "Big orders" },
                    "the saved query survived a reload"
                )
                try expectEqual(saved.filterText, "{ total: { $gt: 500 } }", "the filter round-tripped")
                try expectEqual(saved.options.sortText ?? "", "{ total: -1 }", "the options round-tripped")

                model.apply(saved)
                try await waitForLoad(model)
                try expect(!model.documents.isEmpty, "the saved query runs")
                try expect(
                    model.documents.allSatisfy { document in
                        guard let total = document["total"] as? Double else { return true }
                        return total > 500
                    },
                    "the saved filter really was applied"
                )

                model.removeSavedQuery(id: saved.id)
                try expect(!model.savedQueries.contains { $0.id == saved.id }, "removal sticks")
            },

            SelfTestCase.mainActor(area: area, name: "history-retention-follows-settings") {
                let harness = try makeHarness { $0.historyRetention = .hundred }
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                for index in 0 ..< 120 {
                    harness.history.record(
                        QueryHistoryEntry(
                            namespace: model.namespace,
                            filterText: "{ seq: \(index) }",
                            durationMS: 1,
                            resultCount: 0
                        )
                    )
                }
                try expectEqual(harness.history.entries.count, 100, "SET-3 retention trimmed the history")
                try expectEqual(model.recentHistory.count, 10, "CTX-7 offers the ten most recent")
                try expectEqual(model.recentHistory.first?.filterText ?? "", "{ seq: 119 }", "newest first")
                let newest = try expectUnwrap(model.recentHistory.first, "newest entry")
                try expectEqual(
                    QueryHistoryFormat.filterText(newest),
                    "{ seq: 119 }",
                    "the popover shows the recorded filter text"
                )

                model.clearHistory()
                try expect(model.collectionHistory.isEmpty, "clearing empties this collection's history")
            },
        ]
    }

    // MARK: Cancellation and failure (QRY-4, STATE-3)

    private static var cancellationCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "cancel-stops-a-long-query-on-the-server") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.draft.filterText = expensiveFilter
                // Safety valve: even if the kill fails, the server abandons the scan.
                model.draft.maxTimeMSText = "20000"
                try expect(model.draft.isRunnable, "the $where filter parses")

                model.run()
                try await wait("the query to be visibly running", seconds: 10) {
                    model.phase.isRunning && (model.phase.elapsedMS ?? 0) > 400
                }

                let probe = MongoSession(profile: harness.profile, secret: nil)
                let namespace = model.namespaceText
                let before = try await probe.currentOps().filter { $0.namespace == namespace }
                try expect(!before.isEmpty, "currentOp shows the running query on \(namespace)")

                model.cancel()
                try expect(!model.phase.isRunning, "Cancel returns the bar to Run immediately")
                try expectEqual(model.phase, .idle, "a cancelled run is not an error state")

                var remaining = before
                let deadline = Date().addingTimeInterval(15)
                while Date() < deadline {
                    remaining = try await probe.currentOps().filter { $0.namespace == namespace }
                    if remaining.isEmpty { break }
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
                await probe.disconnect()
                try expect(
                    remaining.isEmpty,
                    "the server operation was killed; currentOp still lists \(remaining.map(\.opid))"
                )

                // The tab is usable straight afterwards.
                model.draft.filterText = QueryDraft.seededFilter
                model.draft.maxTimeMSText = String(harness.settings.defaultMaxTimeMS)
                model.run()
                try await waitForLoad(model)
                try expect(!model.documents.isEmpty, "a normal query runs after a cancellation")
            },

            SelfTestCase.mainActor(area: area, name: "server-errors-land-on-a-retryable-banner") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                // The same expensive scan, this time left to hit its own maxTimeMS ceiling.
                model.draft.filterText = expensiveFilter
                model.draft.maxTimeMSText = "700"
                model.start()
                try await wait("the server error", seconds: 30) {
                    if case .error = model.phase { return true }
                    return false
                }
                let error = try expectUnwrap(model.phase.error, "STATE-3 error")
                try expectEqual(error, .timeout, "maxTimeMS surfaces as a timeout")
                try expect(error.isRetryable, "a timeout offers Retry")
                try expect(model.count == nil, "a failed run clears the stale count")

                model.copyError()
                let copied = try expectUnwrap(NSPasteboard.general.string(forType: .string), "copied error")
                try expect(copied.contains(model.namespaceText), "Copy error names the namespace")
                try expect(copied.contains("db.orders.find("), "Copy error carries the command")

                model.draft.filterText = QueryDraft.seededFilter
                model.draft.maxTimeMSText = String(harness.settings.defaultMaxTimeMS)
                model.retry()
                try await waitForLoad(model)
                try expect(!model.documents.isEmpty, "Retry recovers the tab")
            },

            SelfTestCase.mainActor(area: area, name: "documents-tab-and-view-modes-are-wired") {
                DocumentsModule.install()
                try expect(
                    TabContentRegistry.isRegistered(.documents),
                    "DocumentsModule.install() fills the documents tab"
                )

                let modes = DocumentResultViewRegistry.registeredModes
                try expect(
                    modes.isSubset(of: Set(DocumentViewMode.allCases)),
                    "only known view modes are registered, got \(modes)"
                )
                for mode in DocumentViewMode.allCases {
                    try expect(
                        Shortcuts.shortcut(for: mode.command) != nil,
                        "\(mode.title) has a real registered shortcut"
                    )
                }
                try expect(Shortcuts.shortcut(for: .runQuery) != nil, "Run has a registered shortcut")
                try expect(Shortcuts.shortcut(for: .queryHistory) != nil, "History has a registered shortcut")
            },
        ]
    }
}
