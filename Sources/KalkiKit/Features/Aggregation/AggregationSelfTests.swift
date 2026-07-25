import AppKit
import Foundation
import MongoKitten

/// End-to-end self-tests for the aggregation builder, run through the real ``AggregationModel``
/// against the live dev server.
///
///     swift run Kalki --selftest aggregation
///
/// Registration: the integrator adds `+ AggregationSelfTests.cases` to `Registry.selfTests`.
///
/// Nothing here mutates `shop`, `analytics` or `logs`. The `$out` and Create View cases run in
/// `kalki_test_t20`, which is dropped again at the end of each case.
enum AggregationSelfTests {

    static let area = "aggregation"

    static let scratchDatabase = DevServers.scratchDatabase(forTask: "t20")

    // MARK: - Harness

    @MainActor
    struct Harness {
        let model: AggregationModel
        let profile: ConnectionProfile
        let session: MongoSession
        let store: PipelineStore
        let toasts: ToastCenter
        let confirms: ConfirmCenter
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
        readOnly: Bool = false,
        configure: (SettingsStore) -> Void = { _ in }
    ) throws -> Harness {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalki-t20-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let suiteName = "kalki.t20.\(UUID().uuidString)"
        let defaults = try expectUnwrap(UserDefaults(suiteName: suiteName), "isolated defaults")
        let settings = SettingsStore(defaults: defaults)
        configure(settings)

        let store = PipelineStore(directory: directory, fileName: PipelineStore.fileName)
        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600
        let confirms = ConfirmCenter()
        confirms.prodDelaySeconds = 0

        var profile = ConnectionProfile(
            name: "t20-dev",
            environment: .dev,
            uriString: DevServers.standalone(database: database)
        )
        profile.isReadOnly = readOnly
        profile.advanced.connectTimeoutMS = 8_000
        profile.advanced.socketTimeoutMS = 60_000

        let session = MongoSession(profile: profile, secret: nil)
        let target = TabTarget(connectionID: profile.id, database: database, collection: collection)
        let model = AggregationModel(
            tabID: UUID(),
            target: target,
            database: database,
            collection: collection,
            session: session,
            profile: profile,
            settings: settings,
            store: store,
            toasts: toasts,
            confirms: confirms
        )
        return Harness(
            model: model,
            profile: profile,
            session: session,
            store: store,
            toasts: toasts,
            confirms: confirms,
            settings: settings,
            directory: directory,
            suiteName: suiteName
        )
    }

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

    @MainActor
    static func waitForRun(_ model: AggregationModel, seconds: Double = 120) async throws {
        try await wait("the pipeline to finish", seconds: seconds) {
            switch model.phase {
            case .loaded, .error: return true
            case .idle, .running: return false
            }
        }
        if let error = model.phase.error {
            throw SelfTestFailure("pipeline failed: \(error.localizedDescription)")
        }
    }

    /// Answers the AGG-5 write dialog the way a user would.
    @MainActor
    static func answerConfirm(_ center: ConfirmCenter, with outcome: ConfirmOutcome) async throws {
        try await wait("the confirmation dialog", seconds: 10) { center.current != nil }
        center.resolve(outcome)
    }

    /// The acceptance pipeline from the task file, built stage by stage.
    static let designPipeline: [String] = [
        "{ $match: { status: \"pending\" } }",
        "{ $group: { _id: \"$customer.email\", total: { $sum: \"$total\" }, orders: { $sum: 1 } } }",
        "{ $sort: { total: -1 } }",
    ]

    @MainActor
    static func stages(_ texts: [String]) -> [AggregationStage] {
        texts.map { AggregationStage(text: $0) }
    }

    // MARK: - Cases

    static var cases: [SelfTestCase] {
        buildingCases + previewCases + rawModeCases + writeCases + viewCases + persistenceCases
            + exportCases
    }

    // MARK: Export to language (GAPS §3)

    /// The wiring between the builder and `CodeExport`. Everything asserted here is checked
    /// against the live server: the exported array is sent back to `shop.orders` and has to
    /// return the rows the tab is showing, which is the only way to prove "what you see is what
    /// you export".
    private static var exportCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "export-carries-the-pipeline-that-actually-ran") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.installPreviewState(stages: stages(designPipeline), page: nil, phase: .idle)
                model.run()
                try await waitForRun(model)

                let shown = try expectUnwrap(model.page, "result page").docs
                try expect(!shown.isEmpty, "the tab is showing rows to export")

                try expect(model.canExportCode, "export is offered: \(model.codeExportBlockedReason ?? "")")
                let exported = try expectUnwrap(model.executablePipeline, "exported pipeline")

                // AGG-4's page window is part of the export, or the snippet would read the whole
                // collection where the tab reads one page.
                let compiled = try expectUnwrap(model.pipeline.compiled, "compiled stages")
                try expectEqual(
                    exported.count,
                    compiled.count + 1,
                    "the trailing $limit the session appends is carried into the export"
                )
                try expectEqual(exported.last?.keys.first, "$limit", "the window is the last stage")
                try expectEqual(
                    exported.last.flatMap { $0.int64(atPath: "$limit") },
                    Int64(model.pageSpec.limit),
                    "the exported $limit is the page limit the tab used"
                )

                // The real proof: send the exported array back and compare against the screen.
                let replay = try await harness.session.aggregate(
                    db: DevServers.Seeded.shop,
                    coll: DevServers.Seeded.ordersCollection,
                    pipeline: exported,
                    page: PageSpec(skip: 0, limit: 1_000)
                )
                try expectEqual(
                    replay.docs.count,
                    shown.count,
                    "the exported pipeline returns exactly the page the tab is showing"
                )
                try expectEqual(
                    replay.docs.first.flatMap { $0.string(atPath: "_id") },
                    shown.first.flatMap { $0.string(atPath: "_id") },
                    "…starting at the same group"
                )

                // And the generated code says the same thing in every language.
                let offer = model.codeExportOffer
                let source = try expectUnwrap(offer.source, "offered source")
                try expectEqual(offer.kind, .pipeline, "the offer is a pipeline export")
                try expectEqual(offer.namespace, "shop.orders", "the offer names the source")
                for language in CodeLanguage.allCases {
                    let code = CodeExporter.code(
                        CodeExportRequest(
                            source: source,
                            language: language,
                            connectionURI: harness.profile.uriString
                        )
                    )
                    try expect(
                        code.contains("$group"),
                        "\(language.title) carries the pipeline body"
                    )
                    try expect(
                        code.contains("$limit"),
                        "\(language.title) carries the page window"
                    )
                    try expect(
                        code.contains("orders"),
                        "\(language.title) names the collection"
                    )
                }
            },

            SelfTestCase.mainActor(area: area, name: "export-follows-the-page-the-user-is-on") {
                let harness = try makeHarness(collection: "inventory")
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.installPreviewState(
                    stages: stages(["{ $sort: { _id: 1 } }"]),
                    page: nil,
                    phase: .idle
                )
                model.run()
                try await waitForRun(model)
                let firstPage = try expectUnwrap(model.page, "first page").docs
                try expect(firstPage.count > 1, "the seeded inventory has more than one row")

                try expect(model.canGoNextPage, "there is a second page to walk to")
                model.nextPage()
                try await waitForRun(model)

                let exported = try expectUnwrap(model.executablePipeline, "exported pipeline")
                try expectEqual(
                    exported.dropLast().last?.keys.first,
                    "$skip",
                    "paging forward puts a $skip in the export: \(exported)"
                )
                try expectEqual(
                    exported.dropLast().last.flatMap { $0.int64(atPath: "$skip") },
                    Int64(model.pageSpec.skip),
                    "the exported $skip is the page the user is on"
                )

                let replay = try await harness.session.aggregate(
                    db: DevServers.Seeded.shop,
                    coll: "inventory",
                    pipeline: exported,
                    page: PageSpec(skip: 0, limit: 1_000)
                )
                let shown = try expectUnwrap(model.page, "second page").docs
                try expectEqual(
                    replay.docs.count,
                    shown.count,
                    "the export replays page two, not page one"
                )
                try expect(
                    replay.docs.first?["_id"].map { BSONBridge.rawDisplay($0) }
                        != firstPage.first?["_id"].map { BSONBridge.rawDisplay($0) },
                    "…and page two really is a different first row"
                )
            },

            SelfTestCase.mainActor(area: area, name: "export-is-refused-while-the-pipeline-is-invalid") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                // Nothing to export yet.
                model.installPreviewState(stages: [], page: nil, phase: .idle)
                try expect(!model.canExportCode, "an empty pipeline offers nothing to export")
                let empty = try expectUnwrap(model.codeExportBlockedReason, "empty-pipeline reason")
                try expect(empty.contains("stage"), "the tooltip says what to do, got: \(empty)")
                try expect(model.codeExportOffer.source == nil, "no source is offered")

                // A stage that does not parse.
                model.installPreviewState(
                    stages: stages([
                        "{ $match: { status: \"pending\" } }",
                        "{ $group: { _id: \"$customer.email\", total: { $sum: } } }",
                    ]),
                    page: nil,
                    phase: .idle
                )
                try expect(!model.canExportCode, "a broken stage blocks the export")
                let broken = try expectUnwrap(model.codeExportBlockedReason, "parse-error reason")
                try expect(broken.contains("Stage 2"), "the tooltip names the stage, got: \(broken)")
                try expect(broken.contains("$group"), "…and its operator, got: \(broken)")

                // The action must be inert rather than throwing: a stale ⌘⇧E cannot raise a sheet.
                CodeExportPresenter.shared.dismiss()
                model.exportToLanguage()
                try expect(
                    !CodeExportPresenter.shared.isPresenting,
                    "a blocked export raises no sheet"
                )

                // A misplaced write stage is refused for the server's reason, not Kalki's.
                model.installPreviewState(
                    stages: stages([
                        "{ $match: { status: \"pending\" } }",
                        "{ $out: \"scratch\" }",
                        "{ $sort: { _id: 1 } }",
                    ]),
                    page: nil,
                    phase: .idle
                )
                let misplaced = try expectUnwrap(model.codeExportBlockedReason, "misplaced-write reason")
                try expect(
                    misplaced.contains("$out"),
                    "the tooltip names the write stage, got: \(misplaced)"
                )

                // Fixing the pipeline re-enables it, with no restart and no stale reason.
                model.installPreviewState(stages: stages(designPipeline), page: nil, phase: .idle)
                try expect(model.canExportCode, "a valid pipeline is exportable again")
                try expect(model.codeExportBlockedReason == nil, "and the tooltip clears")
            },

            SelfTestCase.mainActor(area: area, name: "export-reaches-the-palette-for-the-active-tab") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                let workspace = WorkspaceSelfTests.makeHarness(profiles: [harness.profile])
                defer { Task { await workspace.tearDown() } }
                CodeExportTargets.reset()
                PaletteDefaultCommands.install()

                // A real tab, so the palette's `activeTabID` is the one the model publishes under.
                AggregationModule.install()
                workspace.model.openTab(
                    kind: .aggregation,
                    target: TabTarget(
                        connectionID: harness.profile.id,
                        database: DevServers.Seeded.shop,
                        collection: DevServers.Seeded.ordersCollection
                    )
                )
                let tab = try expectUnwrap(workspace.model.activeTabID, "the aggregation tab is active")
                CodeExportTargets.register(tab: tab) { [weak model] in model?.codeExportOffer }

                let context = PaletteContext.from(
                    workspace: workspace.model,
                    profiles: workspace.profiles,
                    hub: workspace.hub,
                    toasts: workspace.toasts
                )

                // Blocked pipeline: the palette shows no row at all (it has no disabled state).
                model.installPreviewState(stages: [], page: nil, phase: .idle)
                try expect(
                    !PaletteCommandRegistry.available(in: context).contains { $0.id == "codeexport.pipeline" },
                    "an empty pipeline offers no palette row"
                )

                // Valid pipeline: the row appears, titled with the live namespace.
                model.installPreviewState(stages: stages(designPipeline), page: nil, phase: .idle)
                let available = PaletteCommandRegistry.available(in: context)
                let command = try expectUnwrap(
                    available.first { $0.id == "codeexport.pipeline" },
                    "the pipeline export row: got \(available.map(\.id))"
                )
                try expect(
                    command.title(context).contains("shop.orders"),
                    "the row names the namespace, got “\(command.title(context))”"
                )
                try expect(
                    !available.contains { $0.id == "codeexport.find" },
                    "an aggregation tab does not offer the *find* export"
                )

                // Selecting it raises the real sheet, then closes it again.
                CodeExportPresenter.shared.dismiss()
                command.run(context)
                CodeExportPresenter.shared.dismiss()
                try expect(
                    !CodeExportPresenter.shared.isPresenting,
                    "the sheet closes cleanly after the palette raised it"
                )

                CodeExportTargets.forget(tab: tab)
                try expect(
                    !PaletteCommandRegistry.available(in: context).contains { $0.id == "codeexport.pipeline" },
                    "a closed tab stops offering its export"
                )
            },
        ]
    }

    // MARK: Building and running (AGG-1, AGG-4)

    private static var buildingCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "design-pipeline-runs-against-seed-data") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.installPreviewState(stages: stages(designPipeline), page: nil, phase: .idle)
                try expectEqual(model.pipeline.stages.count, 3, "three stages")
                try expectEqual(
                    model.pipeline.stages.map(\.displayOperator),
                    ["$match", "$group", "$sort"],
                    "operators in order"
                )
                try expect(model.runBlockedReason == nil, "runnable: \(model.runBlockedReason ?? "")")

                model.run()
                try await waitForRun(model)

                let page = try expectUnwrap(model.page, "result page")
                try expect(!page.docs.isEmpty, "the pipeline returned rows")
                try expect(page.executionMS > 0, "execution time measured, got \(page.executionMS)")

                // Every row is a { _id, total, orders } group document, ordered by total desc.
                let totals = page.docs.compactMap { document -> KalkiDecimal128? in
                    document["total"].flatMap { BSONBridge.decimal128($0) }
                }
                try expectEqual(totals.count, page.docs.count, "every group carries a decimal total")
                let counts = page.docs.compactMap { $0.int64(atPath: "orders") }
                try expectEqual(counts.count, page.docs.count, "every group carries an order count")
                try expect(counts.allSatisfy { $0 >= 1 }, "group counts are positive")

                // Cross-check against the same pipeline issued directly, exactly as mongosh would.
                let compiled = try expectUnwrap(model.pipeline.compiled, "compiled pipeline")
                let direct = try await harness.session.aggregate(
                    db: DevServers.Seeded.shop,
                    coll: DevServers.Seeded.ordersCollection,
                    pipeline: compiled,
                    page: PageSpec(skip: 0, limit: 5)
                )
                try expectEqual(
                    direct.docs.first.flatMap { $0.string(atPath: "_id") },
                    page.docs.first.flatMap { $0.string(atPath: "_id") },
                    "the tab's top group matches a direct aggregate"
                )

                // The shared result views draw from the same page.
                try expectEqual(
                    model.results.documents.count,
                    page.docs.count,
                    "the hosted documents model carries the aggregation page"
                )
                try expect(
                    model.results.isReadOnly,
                    "aggregation output is not editable through the CRUD menus"
                )
                let status = try expectUnwrap(model.tabStatusText, "status bar text")
                try expect(status.contains("shop.orders"), "status names the source, got \(status)")
                try expect(status.contains("3 stages"), "status names the stage count, got \(status)")
            },

            SelfTestCase.mainActor(area: area, name: "reordering-stages-changes-the-result") {
                let harness = try makeHarness(collection: "inventory")
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                // $sort then $limit gives the five priciest items; $limit then $sort sorts an
                // arbitrary five. The server result must follow the stage order.
                model.installPreviewState(
                    stages: stages([
                        "{ $match: { category: \"coffee\" } }",
                        "{ $sort: { price: -1 } }",
                        "{ $limit: 5 }",
                    ]),
                    page: nil,
                    phase: .idle
                )
                model.run()
                try await waitForRun(model)
                let sortedFirst = try expectUnwrap(model.page, "sorted page").docs
                try expectEqual(sortedFirst.count, 5, "five documents")

                let sortStageID = try expectUnwrap(
                    model.pipeline.stages.first { $0.displayOperator == "$sort" }?.id,
                    "the $sort stage"
                )
                model.moveStage(id: sortStageID, by: 1)
                try expectEqual(
                    model.pipeline.stages.map(\.displayOperator),
                    ["$match", "$limit", "$sort"],
                    "the drag/menu reorder moved $sort after $limit"
                )
                model.run()
                try await waitForRun(model)
                let limitedFirst = try expectUnwrap(model.page, "reordered page").docs

                let sortedSKUs = sortedFirst.compactMap { $0.string(atPath: "sku") }
                let limitedSKUs = limitedFirst.compactMap { $0.string(atPath: "sku") }
                try expectEqual(limitedSKUs.count, 5, "still five documents")
                try expect(
                    sortedSKUs != limitedSKUs,
                    "reordering $sort after $limit must change the result, got the same five: \(sortedSKUs)"
                )

                // Disabling a stage takes it out of the wire pipeline without deleting it.
                model.setEnabled(false, forStage: sortStageID)
                let compiled = try expectUnwrap(model.pipeline.compiled, "compiled pipeline")
                try expectEqual(compiled.count, 2, "the disabled stage is not sent")
                try expectEqual(model.pipeline.stages.count, 3, "but it is still in the editor")
                try expectEqual(model.stageSummary, "2 of 3 stages enabled", "summary reports the split")
            },

            SelfTestCase.mainActor(area: area, name: "invalid-stage-blocks-the-run-and-reports-a-position") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.installPreviewState(stages: stages(designPipeline), page: nil, phase: .idle)
                model.run()
                try await waitForRun(model)
                let goodExecution = try expectUnwrap(model.page, "page").executionMS

                let stageID = try expectUnwrap(model.pipeline.stages.first?.id, "first stage")
                model.binding(forStage: stageID).wrappedValue = "{ $match: { status: } }"

                let status = model.pipeline.stages[0].status
                try expect(!status.isValid, "the broken stage does not parse")
                try expect(status.position != nil, "the parse error carries a character position")
                try expectEqual(
                    status.operatorName,
                    "$match",
                    "the operator is scanned out of the text so the card keeps its label mid-keystroke"
                )
                try expectEqual(model.pipeline.stages[0].displayOperator, "$match", "the label still reads $match")

                let reason = try expectUnwrap(model.runBlockedReason, "run blocked reason")
                try expect(reason.contains("$match"), "the reason names the stage, got \(reason)")
                try expect(!model.canRun, "Run is disabled while a stage is broken")

                model.run()
                try expect(!model.phase.isRunning, "a broken pipeline is never sent to the server")
                try expectEqual(model.page?.executionMS ?? -1, goodExecution, "the previous page is untouched")

                model.binding(forStage: stageID).wrappedValue = "{ $match: { status: \"pending\" } }"
                try expect(model.runBlockedReason == nil, "fixing the stage re-enables Run")

                // Two operators in one stage is also rejected, with its own message.
                model.binding(forStage: stageID).wrappedValue = "{ $match: { }, $limit: 5 }"
                let multi = model.pipeline.stages[0].status
                try expect(!multi.isValid, "two operators in one stage is invalid")
                try expect(
                    multi.message.contains("exactly one operator"),
                    "the message explains the rule, got \(multi.message)"
                )
            },

            SelfTestCase.mainActor(area: area, name: "paging-drives-the-page-window") {
                let harness = try makeHarness(collection: "inventory") { $0.defaultQueryLimit = 20 }
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.installPreviewState(
                    stages: stages(["{ $match: { active: true } }", "{ $sort: { _id: 1 } }"]),
                    page: nil,
                    phase: .idle
                )
                model.run()
                try await waitForRun(model)
                try expectEqual(model.page?.docs.count ?? 0, 20, "the settings page size reached the server")
                try expect(!model.canGoPreviousPage, "‹ disabled on the first page")
                try expect(model.canGoNextPage, "› enabled while more documents exist")
                let firstSKUs = model.page?.docs.compactMap { $0.string(atPath: "sku") } ?? []

                model.nextPage()
                try await waitForRun(model)
                try expectEqual(model.pageSpec.skip, 20, "the window advanced by one page")
                let secondSKUs = model.page?.docs.compactMap { $0.string(atPath: "sku") } ?? []
                try expectEqual(secondSKUs.count, 20, "a full second page")
                try expect(Set(firstSKUs).isDisjoint(with: Set(secondSKUs)), "page 2 holds different documents")

                model.previousPage()
                try await waitForRun(model)
                try expectEqual(model.pageSpec.skip, 0, "‹ steps back one page")
                try expectEqual(
                    model.page?.docs.compactMap { $0.string(atPath: "sku") } ?? [],
                    firstSKUs,
                    "and shows page 1 again"
                )
            },

            SelfTestCase.mainActor(area: area, name: "cancel-returns-the-tab-to-idle") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                // A full-collection group over 1.2 M orders is in flight long enough to cancel.
                model.installPreviewState(
                    stages: stages([
                        "{ $match: { total: { $gt: 0 } } }",
                        "{ $group: { _id: \"$customer.email\", n: { $sum: 1 } } }",
                        "{ $sort: { n: -1 } }",
                    ]),
                    page: nil,
                    phase: .idle
                )
                model.run()
                try expect(model.phase.isRunning, "Run switches the button to Cancel immediately")
                try expect(model.page == nil, "nothing is shown while the first run is in flight")

                model.cancel()
                try expect(!model.phase.isRunning, "Cancel returns the button to Run immediately")
                try expectEqual(model.phase, .idle, "a cancelled run is not an error state")
                try expect(model.page == nil, "and no half-page is shown")

                // The tab is usable again straight away.
                model.installPreviewState(
                    stages: stages(["{ $match: { status: \"pending\" } }", "{ $limit: 3 }"]),
                    page: nil,
                    phase: .idle
                )
                model.run()
                try await waitForRun(model)
                try expectEqual(model.page?.docs.count ?? 0, 3, "a cancelled tab runs again cleanly")
            },

            SelfTestCase.mainActor(area: area, name: "explain-returns-a-server-plan") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.installPreviewState(stages: stages(designPipeline), page: nil, phase: .idle)
                try expect(model.canExplain, "a valid read pipeline can be explained")
                model.explain()
                try await waitForRun(model)

                try expect(model.isShowingExplain, "the results area is showing a plan")
                let plan = try expectUnwrap(model.page?.docs.first, "explain document")
                try expect(
                    plan["stages"] != nil || plan["queryPlanner"] != nil || plan["shards"] != nil,
                    "the plan carries a stage list or a query planner, got \(plan.keys)"
                )
                try expectEqual(model.results.viewMode, .tree, "a plan opens in the tree view")
                let range = try expectUnwrap(model.resultRangeText, "range text")
                try expect(range.hasPrefix("explain plan"), "the header says it is a plan, got \(range)")

                model.run()
                try await waitForRun(model)
                try expect(!model.isShowingExplain, "running again goes back to documents")
            },

            SelfTestCase.mainActor(area: area, name: "module-and-shortcuts-are-wired") {
                AggregationModule.install()
                try expect(
                    TabContentRegistry.isRegistered(.aggregation),
                    "AggregationModule.install() fills the aggregation tab"
                )
                try expect(TabKind.aggregation.isOfferable, "CTX-3 can offer Open Aggregation")
                try expect(Shortcuts.shortcut(for: .runQuery) != nil, "Run has a registered shortcut")
                for mode in DocumentViewMode.allCases {
                    try expect(
                        Shortcuts.shortcut(for: mode.command) != nil,
                        "\(mode.title) has a real registered shortcut"
                    )
                }
                try expect(
                    AggregationOperator.all.contains { $0.name == "$match" },
                    "the picker catalogue holds $match"
                )
                try expect(
                    AggregationOperator.search("grou").first?.name == "$group",
                    "the picker search finds $group from a prefix"
                )
                let freeform = try expectUnwrap(AggregationOperator.freeform("$vectorSearch"), "free-text operator")
                try expectEqual(freeform.name, "$vectorSearch", "free text keeps the typed name")
            },
        ]
    }

    // MARK: Previews (AGG-2)

    private static var previewCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "per-stage-previews-sample-the-prefix") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                model.sampleSize = 5

                model.installPreviewState(stages: stages(designPipeline), page: nil, phase: .idle)
                let ids = model.pipeline.stages.map(\.id)

                for id in ids { model.togglePreview(stageID: id) }
                for id in ids {
                    try await wait("the preview of stage \(id)", seconds: 90) {
                        model.previews[id]?.hasResult == true
                    }
                }

                let matchPreview = try expectUnwrap(model.previews[ids[0]], "$match preview")
                try expect(matchPreview.error == nil, "$match preview succeeded")
                try expectEqual(matchPreview.documents.count, 5, "the sample honours the sample size")
                try expect(
                    matchPreview.documents.allSatisfy { $0.string(atPath: "status") == "pending" },
                    "the $match preview only shows pending orders"
                )

                let groupPreview = try expectUnwrap(model.previews[ids[1]], "$group preview")
                try expect(groupPreview.error == nil, "$group preview succeeded")
                try expect(!groupPreview.documents.isEmpty, "the $group preview returned groups")
                try expect(
                    groupPreview.documents.allSatisfy { $0["orders"] != nil },
                    "the $group preview shows the accumulated fields"
                )
                try expect(
                    groupPreview.documents.allSatisfy { $0["status"] == nil },
                    "the $group preview no longer carries the source fields"
                )

                // Editing a stage invalidates the preview; the debounce then refreshes it.
                model.binding(forStage: ids[0]).wrappedValue = "{ $match: { status: \"shipped\" } }"
                try await wait("the debounced refresh", seconds: 90) {
                    model.previews[ids[0]]?.documents.first?.string(atPath: "status") == "shipped"
                }

                // A broken stage clears its own preview instead of showing stale documents.
                model.binding(forStage: ids[0]).wrappedValue = "{ $match: { status: }"
                model.refreshPreview(stageID: ids[0])
                try expectEqual(model.previews[ids[0]]?.documents.count ?? -1, 0, "the stale sample is dropped")

                // Turning live preview off stops sampling.
                model.binding(forStage: ids[0]).wrappedValue = "{ $match: { status: \"pending\" } }"
                model.livePreviewEnabled = false
                model.refreshPreview(stageID: ids[0])
                try expectEqual(
                    model.previews[ids[0]]?.hasResult ?? true,
                    false,
                    "no sample is taken while live preview is off"
                )
            },

            SelfTestCase.mainActor(area: area, name: "preview-errors-land-inline") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                // Parses fine, but the server rejects it — the failure belongs on the stage.
                model.installPreviewState(
                    stages: stages(["{ $group: { _id: \"$status\", n: { $notAnOperator: 1 } } }"]),
                    page: nil,
                    phase: .idle
                )
                let id = try expectUnwrap(model.pipeline.stages.first?.id, "stage")
                model.togglePreview(stageID: id)
                try await wait("the preview error", seconds: 60) { model.previews[id]?.error != nil }

                let error = try expectUnwrap(model.previews[id]?.error, "preview error")
                try expect(
                    error.localizedDescription.lowercased().contains("unknown")
                        || error.localizedDescription.contains("$notAnOperator"),
                    "the server's own message is shown, got \(error.localizedDescription)"
                )
                try expect(model.previews[id]?.documents.isEmpty == true, "no documents alongside the error")
            },
        ]
    }

    // MARK: Raw mode (AGG-3)

    private static var rawModeCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "raw-and-stage-modes-round-trip") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.installPreviewState(stages: stages(designPipeline), page: nil, phase: .idle)
                let disabledID = try expectUnwrap(model.pipeline.stages.last?.id, "last stage")
                model.setEnabled(false, forStage: disabledID)
                let before = model.pipeline.stages

                model.setMode(.raw)
                try expectEqual(model.mode, .raw, "the raw editor is showing")
                try expect(model.rawText.hasPrefix("["), "raw text is an array literal")
                try expect(model.rawText.contains("$group"), "raw text carries every stage")
                try expect(model.rawError == nil, "the generated raw text parses")

                model.setMode(.stages)
                try expectEqual(model.mode, .stages, "back in stage mode")
                try expectEqual(
                    model.pipeline.stages.map(\.text),
                    before.map(\.text),
                    "every stage's text survived the round trip verbatim"
                )
                try expectEqual(
                    model.pipeline.stages.map(\.isEnabled),
                    before.map(\.isEnabled),
                    "the enable flags survived the round trip"
                )
                try expectEqual(
                    model.pipeline.stages.map(\.id),
                    before.map(\.id),
                    "unchanged stages keep their identity, so open previews stay open"
                )

                // Editing in raw mode reaches the stage list.
                model.setMode(.raw)
                model.rawText = "[\n  { $match: { status: \"shipped\" } },\n  { $count: \"n\" }\n]"
                model.validateRawText()
                try expect(model.rawError == nil, "the edited array parses")
                model.setMode(.stages)
                try expectEqual(model.pipeline.stages.count, 2, "the edit replaced the stage list")
                try expectEqual(
                    model.pipeline.stages.map(\.displayOperator),
                    ["$match", "$count"],
                    "with the operators the user typed"
                )

                model.run()
                try await waitForRun(model)
                let count = try expectUnwrap(model.page?.docs.first?.int64(atPath: "n"), "$count result")
                try expect(count > 0, "the round-tripped pipeline really ran, got \(count)")
            },

            SelfTestCase.mainActor(area: area, name: "unparseable-raw-text-keeps-the-user-in-raw-mode") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.installPreviewState(stages: stages(designPipeline), page: nil, phase: .idle)
                model.setMode(.raw)
                model.rawText = "[ { $match: { status: \"pending\" } "
                model.validateRawText()

                let issue = try expectUnwrap(model.rawError, "raw parse error")
                try expect(!issue.displayText.isEmpty, "the error is user-facing")

                model.setMode(.stages)
                try expectEqual(model.mode, .raw, "AGG-3: a broken array keeps the user in raw mode")
                try expect(model.runBlockedReason != nil, "Run is blocked while the array is broken")

                model.rawText = "[ { $match: { status: \"pending\" } } ]"
                model.validateRawText()
                try expect(model.rawError == nil, "fixing the text clears the error")
                model.setMode(.stages)
                try expectEqual(model.mode, .stages, "and the mode switch now succeeds")
                try expectEqual(model.pipeline.stages.count, 1, "one stage came back")
            },

            SelfTestCase.mainActor(area: area, name: "raw-splitter-preserves-comments-and-nesting") {
                let text = """
                [
                  // narrow first
                  { $match: { note: "a, b", nested: { deep: [1, 2] } } },
                  { $group: { _id: "$k", n: { $sum: 1 } } }
                ]
                """
                let elements = try AggregationRawSplitter.elements(of: text)
                try expectEqual(elements.count, 2, "two top-level stages")
                try expect(
                    elements[0].contains("\"a, b\""),
                    "a comma inside a string does not split the array: \(elements[0])"
                )
                try expect(elements[1].hasPrefix("{ $group"), "the second element is the $group stage")

                let stages = try AggregationPipeline.stages(fromRawText: text)
                try expectEqual(stages.map(\.displayOperator), ["$match", "$group"], "both stages parsed")
            },
        ]
    }

    // MARK: Writes (AGG-5)

    private static var writeCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "read-only-profile-blocks-out-and-merge") {
                let harness = try makeHarness(readOnly: true)
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.installPreviewState(
                    stages: stages([
                        "{ $match: { status: \"pending\" } }",
                        "{ $out: \"pipeline_output\" }",
                    ]),
                    page: nil,
                    phase: .idle
                )
                try expect(model.pipeline.writesToServer, "the pipeline is detected as writing")
                let targets = model.pipeline.writeTargets(defaultDatabase: DevServers.Seeded.shop)
                try expectEqual(targets.count, 1, "one write target")
                try expectEqual(targets.first?.namespace ?? "", "shop.pipeline_output", "resolved namespace")

                let reason = try expectUnwrap(model.runBlockedReason, "blocked reason")
                try expect(reason.contains("read-only"), "CONN-8 reason names read-only, got \(reason)")
                try expect(!model.canRun, "Run is disabled on a read-only profile")

                model.run()
                try expect(!model.phase.isRunning, "nothing was sent")
                try expect(harness.confirms.current == nil, "no warning dialog on a blocked run")

                try expect(
                    model.createViewBlockedReason?.contains("read-only") == true,
                    "Create View… is blocked too, got \(model.createViewBlockedReason ?? "nil")"
                )

                // And the service layer refuses independently of the UI.
                do {
                    _ = try await harness.session.runWritePipeline(
                        db: DevServers.Seeded.shop,
                        coll: DevServers.Seeded.ordersCollection,
                        pipeline: [["$out": "pipeline_output"] as BSONDocument],
                        destination: (database: DevServers.Seeded.shop, collection: "pipeline_output")
                    )
                    throw SelfTestFailure("the session accepted a write pipeline on a read-only target")
                } catch let error as KalkiError {
                    try expectEqual(error, .readOnlyProfile, "the session refuses read-only targets")
                }
            },

            SelfTestCase.mainActor(area: area, name: "out-pipeline-warns-then-writes") {
                let harness = try makeHarness(database: scratchDatabase, collection: "source")
                defer {
                    Task {
                        try? await harness.session.dropDatabase(name: scratchDatabase)
                        await harness.tearDown()
                    }
                }
                let model = harness.model

                let seed: [BSONDocument] = (1 ... 40).map { index in
                    ["n": index, "bucket": index % 4 == 0 ? "even" : "odd"]
                }
                _ = try await harness.session.insert(db: scratchDatabase, coll: "source", documents: seed)

                model.installPreviewState(
                    stages: stages([
                        "{ $match: { bucket: \"even\" } }",
                        "{ $out: \"even_only\" }",
                    ]),
                    page: nil,
                    phase: .idle
                )
                try expect(model.runBlockedReason == nil, "a writable profile may run it")

                model.run()
                try await answerConfirm(harness.confirms, with: .cancel)
                try? await Task.sleep(nanoseconds: 300_000_000)
                try expect(!model.phase.isRunning, "cancelling the warning cancels the run")
                let cancelledCount = try? await harness.session.countDocuments(
                    db: scratchDatabase,
                    coll: "even_only",
                    filter: nil,
                    timeoutMS: 10_000
                )
                try expectEqual(cancelledCount?.value ?? 0, 0, "nothing was written after Cancel")

                model.run()
                try await wait("the warning dialog", seconds: 10) { harness.confirms.current != nil }
                let request = try expectUnwrap(harness.confirms.current, "confirm request")
                try expect(
                    request.title.contains("\(scratchDatabase).even_only"),
                    "the warning names the destination, got \(request.title)"
                )
                try expect(request.style == .destructive, "the warning is destructive-styled")
                harness.confirms.resolve(.confirm)

                try await waitForRun(model)
                let written = try await harness.session.countDocuments(
                    db: scratchDatabase,
                    coll: "even_only",
                    filter: nil,
                    timeoutMS: 10_000
                )
                try expectEqual(written.value, 10, "the $out pipeline wrote the matching documents")
                try expect(
                    harness.toasts.toasts.contains { $0.message.contains("even_only") },
                    "a success toast names the destination"
                )
            },

            SelfTestCase.mainActor(area: area, name: "write-stage-must-be-last-and-is-never-previewed") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.installPreviewState(
                    stages: stages([
                        "{ $match: { status: \"pending\" } }",
                        "{ $merge: { into: \"pipeline_output\" } }",
                        "{ $limit: 5 }",
                    ]),
                    page: nil,
                    phase: .idle
                )
                let reason = try expectUnwrap(model.runBlockedReason, "blocked reason")
                try expect(
                    reason.contains("last enabled stage"),
                    "Kalki explains the server's rule before it is hit, got \(reason)"
                )

                model.removeStage(id: model.pipeline.stages[2].id)
                try expect(model.runBlockedReason == nil, "removing the trailing stage unblocks Run")

                // A $merge stage is never sampled — sampling it would perform the write.
                let mergeID = model.pipeline.stages[1].id
                model.togglePreview(stageID: mergeID)
                try? await Task.sleep(nanoseconds: 400_000_000)
                try expectEqual(model.previews[mergeID]?.hasResult ?? true, false, "no sample for a write stage")
                try expect(model.previews[mergeID]?.documents.isEmpty ?? true, "and no documents")
            },
        ]
    }

    // MARK: Views (AGG-5, CTX-3)

    private static var viewCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "seeded-daily-revenue-view-loads-its-own-pipeline") {
                let harness = try makeHarness(collection: "daily_revenue")
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.start()
                try await wait("the view definition", seconds: 60) { model.editingViewName != nil }

                try expectEqual(model.editingViewName ?? "", "daily_revenue", "the tab knows it edits a view")
                try expectEqual(model.sourceCollection, "orders", "it runs against the view's viewOn source")
                try expectEqual(
                    model.pipeline.stages.map(\.displayOperator),
                    ["$match", "$group", "$sort"],
                    "the stored pipeline was loaded stage by stage"
                )
                try expect(!model.hasUnsavedChanges, "loading a definition is not an edit")
                try expect(
                    model.mongoshCommand.hasPrefix("db.orders.aggregate(["),
                    "Copy as mongosh targets the source collection, got \(model.mongoshCommand)"
                )

                model.run()
                try await waitForRun(model)
                let rebuilt = try expectUnwrap(model.page?.docs.first, "top row of the rebuilt pipeline")

                // The same rows come back from reading the view itself.
                let direct = try await harness.session.aggregate(
                    db: DevServers.Seeded.shop,
                    coll: "daily_revenue",
                    pipeline: [],
                    page: PageSpec(skip: 0, limit: 1)
                )
                let stored = try expectUnwrap(direct.docs.first, "top row of the stored view")
                try expectEqual(
                    rebuilt.string(atPath: "_id"),
                    stored.string(atPath: "_id"),
                    "rebuilding the view's pipeline reproduces the view's own output"
                )
                try expectEqual(
                    rebuilt.int64(atPath: "orders"),
                    stored.int64(atPath: "orders"),
                    "including the accumulated order count"
                )
            },

            SelfTestCase.mainActor(area: area, name: "create-view-produces-a-queryable-view") {
                let harness = try makeHarness(database: scratchDatabase, collection: "source")
                defer {
                    Task {
                        try? await harness.session.dropDatabase(name: scratchDatabase)
                        await harness.tearDown()
                    }
                }
                let model = harness.model

                let seed: [BSONDocument] = (1 ... 30).map { index in
                    ["n": index, "tier": index % 3 == 0 ? "gold" : "silver"]
                }
                _ = try await harness.session.insert(db: scratchDatabase, coll: "source", documents: seed)

                model.installPreviewState(
                    stages: stages([
                        "{ $match: { tier: \"gold\" } }",
                        "{ $group: { _id: \"$tier\", n: { $sum: 1 } } }",
                    ]),
                    page: nil,
                    phase: .idle
                )
                try expect(model.createViewBlockedReason == nil, "Create View… is offered")

                let viewName = "gold_totals"
                model.createView(named: viewName)
                try await wait("the view to exist", seconds: 30) {
                    harness.toasts.toasts.contains { $0.message.contains(viewName) }
                }

                let collections = try await harness.session.listCollections(db: scratchDatabase)
                let created = try expectUnwrap(
                    collections.first { $0.name == viewName },
                    "the view appears in listCollections, so the sidebar shows it with a VIEW badge"
                )
                try expect(created.isView, "it really is a view")
                try expectEqual(created.options.string(atPath: "viewOn") ?? "", "source", "viewOn is the source")

                let page = try await harness.session.aggregate(
                    db: scratchDatabase,
                    coll: viewName,
                    pipeline: [],
                    page: PageSpec(skip: 0, limit: 10)
                )
                try expectEqual(page.docs.count, 1, "the view is queryable like a collection")
                try expectEqual(page.docs.first?.int64(atPath: "n") ?? 0, 10, "and returns the aggregated value")

                // A pipeline that writes cannot become a view.
                model.installPreviewState(
                    stages: stages(["{ $out: \"copy\" }"]),
                    page: nil,
                    phase: .idle
                )
                try expect(
                    model.createViewBlockedReason?.contains("$out") == true,
                    "a $out pipeline cannot become a view, got \(model.createViewBlockedReason ?? "nil")"
                )
            },
        ]
    }

    // MARK: Persistence and copy (AGG-5)

    private static var persistenceCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "saved-pipelines-and-drafts-survive-a-relaunch") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.installPreviewState(stages: stages(designPipeline), page: nil, phase: .idle)
                model.setEnabled(false, forStage: model.pipeline.stages[2].id)
                try expect(model.hasUnsavedChanges, "an edit marks the tab dirty (STATE-9)")

                model.savePipeline(name: "Pending by customer")
                try expect(!model.hasUnsavedChanges, "saving clears the dirty flag")
                try expectEqual(model.savedPipelines.count, 1, "one saved pipeline for this namespace")

                // A fresh store over the same file is exactly what a relaunch does.
                let reopened = PipelineStore(directory: harness.directory, fileName: PipelineStore.fileName)
                let saved = try expectUnwrap(
                    reopened.pipelines(for: model.namespace).first { $0.name == "Pending by customer" },
                    "the saved pipeline survived a reload"
                )
                try expectEqual(saved.stages.count, 3, "every stage round-tripped")
                try expectEqual(saved.stages[2].isEnabled, false, "including the disable flag")
                try expect(saved.summary.contains("$group"), "the load-menu summary lists the operators")

                // Closing the tab stores the working draft, so nothing is lost.
                model.stop()
                let draft = try expectUnwrap(
                    reopened.draft(for: model.namespace)
                        ?? PipelineStore(directory: harness.directory, fileName: PipelineStore.fileName)
                            .draft(for: model.namespace),
                    "the working draft was persisted on close"
                )
                try expectEqual(draft.count, 3, "the draft holds every stage")

                // Loading over a clean editor replaces the stages.
                model.installPreviewState(stages: stages(["{ $limit: 1 }"]), page: nil, phase: .idle)
                model.load(saved)
                try await wait("the load to apply", seconds: 10) { model.pipeline.stages.count == 3 }
                try expectEqual(
                    model.pipeline.stages.map(\.displayOperator),
                    ["$match", "$group", "$sort"],
                    "the saved stages came back"
                )
                try expectEqual(model.pipeline.stages[2].isEnabled, false, "with their enable flags")

                model.removeSavedPipeline(id: saved.id)
                try expect(model.savedPipelines.isEmpty, "removal sticks")
            },

            SelfTestCase.mainActor(area: area, name: "copy-as-mongosh-round-trips-through-the-parser") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.installPreviewState(stages: stages(designPipeline), page: nil, phase: .idle)
                let command = model.mongoshCommand
                try expect(command.hasPrefix("db.orders.aggregate(["), "targets the collection: \(command)")
                try expect(command.contains("$group"), "carries every stage: \(command)")
                try expect(command.contains("\"pending\""), "carries the filter value: \(command)")

                model.copyMongoshCommand()
                try expectEqual(
                    NSPasteboard.general.string(forType: .string) ?? "",
                    command,
                    "the command reached the pasteboard"
                )

                // The copied array is itself valid input for raw mode.
                let inner = command
                    .replacingOccurrences(of: "db.orders.aggregate(", with: "")
                    .trimmingCharacters(in: CharacterSet(charactersIn: ")"))
                let reparsed = try AggregationPipeline.stages(fromRawText: inner)
                try expectEqual(
                    reparsed.map(\.displayOperator),
                    ["$match", "$group", "$sort"],
                    "the copied command pastes straight back into raw mode"
                )
            },
        ]
    }
}
