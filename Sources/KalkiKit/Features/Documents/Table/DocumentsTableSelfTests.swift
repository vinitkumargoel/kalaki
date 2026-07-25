import AppKit
import Foundation
import MongoKitten

/// End-to-end self-tests for the table view, driven through the real ``DocumentsModel`` and
/// ``DocumentsTableModel`` against the live dev server.
///
///     swift run Kalki --selftest table
///
/// Registration: the integrator adds `+ DocumentsTableSelfTests.cases` to `Registry.selfTests`.
///
/// There are no stubbed sessions and no fixture pages: every column, type hint, colour token and
/// cell string below is derived from documents `shop.orders`, `playground.wide_docs`,
/// `playground.mixed_types` and `playground.monster` actually returned. Nothing here writes to a
/// seeded database.
enum DocumentsTableSelfTests {

    static let area = "table"

    // MARK: - Harness

    @MainActor
    struct Harness {
        let model: DocumentsModel
        let table: DocumentsTableModel
        let session: MongoSession
        let settings: SettingsStore
        let toasts: ToastCenter
        let store: TableLayoutStore
        let defaults: UserDefaults
        let suiteName: String
        let directory: URL

        func tearDown() async {
            model.stop()
            table.detach()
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
        limit: Int = 50
    ) throws -> Harness {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalki-t15-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let suiteName = "kalki.t15.\(UUID().uuidString)"
        let defaults = try expectUnwrap(UserDefaults(suiteName: suiteName), "isolated defaults")
        let settings = SettingsStore(defaults: defaults)
        settings.defaultQueryLimit = limit

        let history = HistoryStore(directory: directory, fileName: "history.json")
        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600
        let store = TableLayoutStore(defaults: defaults)

        var profile = ConnectionProfile(
            name: "t15-dev",
            environment: .dev,
            uriString: DevServers.standalone(database: database)
        )
        profile.isReadOnly = readOnly
        profile.advanced.connectTimeoutMS = 8_000
        profile.advanced.socketTimeoutMS = 60_000

        let session = MongoSession(profile: profile, secret: nil)
        let model = DocumentsModel(
            tabID: UUID(),
            target: TabTarget(connectionID: profile.id, database: database, collection: collection),
            database: database,
            collection: collection,
            session: session,
            profile: profile,
            settings: settings,
            history: history,
            toasts: toasts
        )
        let table = DocumentsTableModel(model: model, store: store, settings: settings, toasts: toasts)
        table.attach()

        return Harness(
            model: model,
            table: table,
            session: session,
            settings: settings,
            toasts: toasts,
            store: store,
            defaults: defaults,
            suiteName: suiteName,
            directory: directory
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
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        throw SelfTestFailure("timed out after \(Int(seconds)) s waiting for \(label)")
    }

    @MainActor
    static func load(_ harness: Harness, seconds: Double = 60) async throws {
        try await wait("the query to finish", seconds: seconds) {
            switch harness.model.phase {
            case .loaded, .error: return true
            case .idle, .running: return false
            }
        }
        if let error = harness.model.phase.error {
            throw SelfTestFailure("query failed: \(error.localizedDescription)")
        }
        harness.table.apply(page: harness.model.page)
        try expectEqual(
            harness.table.rows.count,
            harness.model.documents.count,
            "the table rows follow the page"
        )
    }

    @MainActor
    private static func column(_ table: DocumentsTableModel, _ field: String) throws -> DocumentColumn {
        try expectUnwrap(
            table.orderedColumns.first { $0.field == field },
            "column \(field) (page has \(table.orderedColumns.map(\.field)))"
        )
    }

    /// Width one string occupies in the grid's own data font, so a self-test can assert "this
    /// column has room for that value" against the same metric the sizer used.
    @MainActor
    private static func dataWidth(_ text: String) -> CGFloat {
        width(text, NSFont.monospacedSystemFont(ofSize: ThemeSettings.dataFontSize, weight: .regular))
    }

    private static func width(_ text: String, _ font: NSFont) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        return ceil(NSAttributedString(string: text, attributes: [.font: font]).size().width)
    }

    /// Reads a BSON number whatever width the server stored it at — `shop.orders.orderNumber`
    /// comes back as an `Int32`, so a plain `as? Int` cast silently drops every row.
    private static func numeric(_ value: Primitive?) -> Double? {
        switch value {
        case let number as Int32: return Double(number)
        case let number as Int: return Double(number)
        case let number as Double: return number
        default: return nil
        }
    }

    // MARK: - Cases

    static var cases: [SelfTestCase] {
        gridCases + sizingCases + sortCases + layoutCases
            + copyCases + selectionCases + stressCases + wiringCases
    }

    // MARK: Content-aware sizing, truncation and the footer (visual.html §3.1)

    private static var sizingCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "columns-fit-their-content-not-a-type-default") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                harness.model.start()
                try await load(harness)
                let table = harness.table
                await table.waitForColumnSizing()

                let settings = harness.model.displaySettings
                // The `{…}` chip is drawn at its own smaller size with 4 pt of padding each side
                // and a 6 pt gap to the preview text — measuring it in the data font would ask
                // every sub-document column for ~4 pt it was never going to need.
                let chip = width("{…}", NSFont.monospacedSystemFont(ofSize: TableMetrics.chipSize, weight: .regular))
                    + 2 * Theme.step1
                    + Theme.stepChip
                // The sizer models a monospaced run as `advance × columns`; this test lays the
                // same strings out through AppKit. They agree to well under a point on ASCII, so
                // a point of slack keeps the comparison about the rule and not about rounding.
                let tolerance: CGFloat = 1

                var checked = 0
                for candidate in table.visibleColumns {
                    let width = table.width(for: candidate)
                    try expect(
                        width >= TableColumnSizer.minimumWidth && width <= TableColumnSizer.maximumWidth,
                        "\(candidate.field) is \(width) pt, outside the 80–320 clamp"
                    )

                    var present = 0
                    var fitting = 0
                    for row in table.rows {
                        let render = table.cache.render(
                            row: row.index,
                            field: candidate.field,
                            document: row.document,
                            settings: settings
                        )
                        guard render.kind != .missing else { continue }
                        present += 1
                        var needed = dataWidth(render.text)
                            + (render.isNumeric
                                ? TableMetrics.numericTrailingPadding
                                : TableMetrics.cellTrailingPadding)
                        if case .document = render.kind { needed += chip }
                        if needed <= width + tolerance { fitting += 1 }
                    }
                    guard present > 0 else { continue }
                    checked += 1

                    // The rule, stated as the rule: at least 95 % of the values a column holds
                    // are drawn in full, unless the column has run into the 320 pt clamp — the
                    // only place a column is allowed to truncate while it still has slack.
                    let required = Int((Double(present) * TableColumnSizer.percentile).rounded(.up))
                    try expect(
                        fitting >= required || width >= TableColumnSizer.maximumWidth,
                        "\(candidate.field): only \(fitting) of \(present) values fit in \(width) pt"
                    )
                }
                try expect(checked >= 5, "the orders page should have measured several columns, got \(checked)")
            },

            SelfTestCase.mainActor(area: area, name: "dates-render-to-the-minute-and-keep-the-instant-in-the-tooltip") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                harness.model.start()
                try await load(harness)
                let table = harness.table
                let row = try expectUnwrap(table.rows.first, "first row")
                let settings = harness.model.displaySettings

                let date = table.cache.render(
                    row: 0,
                    field: "placedAt",
                    document: row.document,
                    settings: settings
                )
                try expectEqual(date.token, .date, "placedAt is date-coloured")
                try expect(
                    date.text.range(of: "^[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}Z$", options: .regularExpression) != nil,
                    "the grid draws `2026-07-18 12:11Z`, got \(date.text)"
                )
                try expect(!date.text.contains("T"), "no ISO `T` separator in the grid, got \(date.text)")
                try expect(
                    date.tooltip.contains("T") && date.tooltip.count > date.text.count,
                    "the full instant stays in the tooltip, got \(date.tooltip)"
                )
                try expectEqual(date.truncation, .tail, "dates truncate at the end")

                let id = table.cache.render(row: 0, field: "_id", document: row.document, settings: settings)
                try expectEqual(id.truncation, .middle, "ObjectIds middle-truncate — the ends carry the meaning")
            },

            SelfTestCase.mainActor(area: area, name: "footer-reports-rows-sum-and-page-position") {
                let harness = try makeHarness(limit: 20)
                defer { Task { await harness.tearDown() } }
                harness.model.start()
                try await load(harness)
                let table = harness.table

                let summary = table.footerSummary
                try expectEqual(
                    summary.rowCountText,
                    "\(table.rows.count) rows shown",
                    "the footer counts the rows on screen"
                )

                let aggregate = try expectUnwrap(summary.aggregate, "the footer's numeric aggregate")
                try expectEqual(
                    aggregate.field,
                    try expectUnwrap(table.aggregateField, "the aggregate column"),
                    "the footer totals the column it names"
                )
                try expect(
                    aggregate.sampleCount > 0 && aggregate.sampleCount <= table.rows.count,
                    "the aggregate samples \(aggregate.sampleCount) of \(table.rows.count) rows"
                )

                // Summed a second way, straight off the documents, so the footer cannot quietly
                // report the wrong total.
                let (independent, count) = TableFooterMath.sum(table.rows.map(\.document), field: aggregate.field)
                try expectEqual(aggregate.sampleCount, count, "both sums see the same rows")
                try expectEqual(aggregate.text, TableFooterMath.format(independent), "the printed total")

                try expect(
                    summary.positionText.contains("page 1"),
                    "the first page says so, got \(summary.positionText)"
                )

                // shop.orders holds ~60 k documents, so page 1 of 20 is not the end of the story.
                try expect(
                    summary.positionText.contains("more available"),
                    "page 1 of a 60 k collection has more after it, got \(summary.positionText)"
                )
            },

            SelfTestCase.mainActor(area: area, name: "a-200-column-page-is-measured-off-the-main-thread") {
                let harness = try makeHarness(
                    database: DevServers.Seeded.playground,
                    collection: "wide_docs",
                    limit: 50
                )
                defer { Task { await harness.tearDown() } }
                harness.model.start()
                try await load(harness)
                let table = harness.table

                try expect(
                    table.orderedColumns.count >= 200,
                    "wide_docs has \(table.orderedColumns.count) columns"
                )
                await table.waitForColumnSizing()

                // Whichever route the page took — inline for a small sample, detached for a big
                // one — every column ends up measured and inside the clamp.
                for candidate in table.visibleColumns {
                    let width = table.width(for: candidate)
                    try expect(
                        width >= TableColumnSizer.minimumWidth && width <= TableColumnSizer.maximumWidth,
                        "\(candidate.field) is \(width) pt, outside the 80–320 clamp"
                    )
                }

                // The frame budget is the point of the split: reading the widths back for every
                // column is what the grid does once per scroll frame, and it must be a dictionary
                // lookup rather than a measurement.
                let start = Date()
                for _ in 0 ..< 60 {
                    for candidate in table.visibleColumns { _ = table.width(for: candidate) }
                }
                let elapsedMS = Date().timeIntervalSince(start) * 1_000
                try expect(
                    elapsedMS < 60,
                    "60 frames of width lookups over \(table.visibleColumns.count) columns took \(elapsedMS) ms"
                )
            },
        ]
    }

    // MARK: Grid shape (VIEW-2)

    private static var gridCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "orders-page-builds-the-design-1a-grid") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                harness.model.start()
                try await load(harness)
                let table = harness.table

                let fields = table.visibleColumns.map(\.field)
                try expectEqual(fields.first ?? "", "_id", "_id is first (VIEW-2)")
                for expected in ["status", "total", "items", "customer", "placedAt", "paid", "coupon"] {
                    try expect(fields.contains(expected), "\(expected) column present, got \(fields)")
                }

                // The design's header type hints, read off the live documents.
                try expectEqual(try column(table, "_id").typeHint, "oid", "_id hint")
                try expectEqual(try column(table, "status").typeHint, "str", "status hint")
                try expectEqual(try column(table, "total").typeHint, "dec", "total hint")
                try expectEqual(try column(table, "items").typeHint, "[ ]", "items hint")
                try expectEqual(try column(table, "customer").typeHint, "{ }", "customer hint")
                try expectEqual(try column(table, "placedAt").typeHint, "date", "placedAt hint")
                try expectEqual(try column(table, "paid").typeHint, "bool", "paid hint")

                // …and column widths derived from what the columns actually hold (visual.html
                // §3.1). The old assertions pinned the per-type lookup table that produced
                // `"ful…lled"` in a 96 pt column, so what is checked now is the rule, not the
                // number: every column inside the clamp, and every column wide enough for its
                // own content.
                await table.waitForColumnSizing()
                for candidate in table.visibleColumns {
                    let width = table.width(for: candidate)
                    try expect(
                        width >= TableColumnSizer.minimumWidth && width <= TableColumnSizer.maximumWidth,
                        "\(candidate.field) is \(width) pt, outside the 80–320 clamp"
                    )
                }

                let row = try expectUnwrap(table.rows.first, "first row")
                let settings = harness.model.displaySettings

                let id = table.cache.render(row: 0, field: "_id", document: row.document, settings: settings)
                try expectEqual(id.token, .objectId, "_id is objectId-coloured")
                try expect(id.text.contains("…"), "the ObjectId middle-truncates, got \(id.text)")

                let status = table.cache.render(row: 0, field: "status", document: row.document, settings: settings)
                try expectEqual(status.token, .string, "status is string-coloured")
                try expectEqual(
                    status.text,
                    "\"\((row.document["status"] as? String) ?? "")\"",
                    "strings carry their quotes in the grid, as design 1a draws them"
                )
                try expectEqual(
                    status.tooltip,
                    (row.document["status"] as? String) ?? "",
                    "…and the tooltip carries the bare value"
                )

                let total = table.cache.render(row: 0, field: "total", document: row.document, settings: settings)
                try expectEqual(total.token, .number, "total is number-coloured")
                try expect(total.isNumeric, "decimal columns are right-aligned")
                try expect(Double(total.text) != nil, "decimal128 renders as a number, got \(total.text)")

                let items = table.cache.render(row: 0, field: "items", document: row.document, settings: settings)
                guard case .array(let count) = items.kind else {
                    throw SelfTestFailure("items should render as an array chip, got \(items.kind)")
                }
                try expectEqual(items.text, "[\(count)]", "arrays render as [n]")

                let customer = table.cache.render(row: 0, field: "customer", document: row.document, settings: settings)
                guard case .document(let fieldCount) = customer.kind else {
                    throw SelfTestFailure("customer should render as a document chip, got \(customer.kind)")
                }
                try expect(fieldCount > 0, "the nested document reports its field count")
                let customerName = try expectUnwrap(
                    (row.document["customer"] as? BSONDocument)?["name"] as? String,
                    "the nested customer name"
                )
                try expectEqual(
                    customer.text,
                    customerName,
                    "the chip previews the identifying value, as design 1a shows `{…} A. Sørensen`"
                )
                try expect(customer.tooltip.contains("email"), "the tooltip carries the whole subdocument")

                let date = table.cache.render(row: 0, field: "placedAt", document: row.document, settings: settings)
                try expectEqual(date.token, .date, "placedAt is date-coloured")

                let paid = table.cache.render(row: 0, field: "paid", document: row.document, settings: settings)
                try expectEqual(paid.token, .boolean, "paid is boolean-coloured")
                try expect(["true", "false"].contains(paid.text), "booleans render as true/false, got \(paid.text)")
            },

            SelfTestCase.mainActor(area: area, name: "null-and-missing-cells-are-distinguishable") {
                let harness = try makeHarness(
                    database: DevServers.Seeded.playground,
                    collection: "mixed_types",
                    limit: 20
                )
                defer { Task { await harness.tearDown() } }
                harness.model.start()
                try await load(harness)
                let table = harness.table
                let settings = harness.model.displaySettings

                let full = try expectUnwrap(
                    table.rows.first { ($0.document["_id"] as? String) == "all-types" },
                    "the all-types document"
                )
                let nullCell = table.cache.render(row: full.index, field: "nil", document: full.document, settings: settings)
                try expectEqual(nullCell.kind, .scalar, "an explicit null is a value, not a gap")
                try expectEqual(nullCell.text, "null", "null renders as null")
                try expectEqual(nullCell.token, .null, "null uses the null colour")
                try expect(nullCell.isItalic, "null renders italic (PRD §3.1)")

                let sparse = try expectUnwrap(
                    table.rows.first { ($0.document["_id"] as? String) == "sparse-1" },
                    "a sparse document"
                )
                let missing = table.cache.render(row: sparse.index, field: "nil", document: sparse.document, settings: settings)
                try expectEqual(missing.kind, .missing, "an absent field is a gap, not a null")
                try expectEqual(missing.text, "", "a missing field draws nothing")
                try expect(missing.tooltip.contains("not present"), "the tooltip says why the cell is blank")
            },

            SelfTestCase.mainActor(area: area, name: "mixed-types-render-every-bson-type") {
                let harness = try makeHarness(
                    database: DevServers.Seeded.playground,
                    collection: "mixed_types",
                    limit: 20
                )
                defer { Task { await harness.tearDown() } }
                harness.model.start()
                try await load(harness)
                let table = harness.table
                let settings = harness.model.displaySettings

                let row = try expectUnwrap(
                    table.rows.first { ($0.document["_id"] as? String) == "all-types" },
                    "the all-types document"
                )

                let expectations: [(field: String, hint: String, token: BSONColorToken)] = [
                    ("str", "str", .string),
                    ("int32", "int", .number),
                    ("int64", "long", .number),
                    ("dbl", "dbl", .number),
                    ("dec", "dec", .number),
                    ("bool", "bool", .boolean),
                    ("date", "date", .date),
                    ("oid", "oid", .objectId),
                    ("arr", "[ ]", .neutral),
                    ("obj", "{ }", .neutral),
                    ("bin", "bin", .neutral),
                    ("uuid", "bin", .neutral),
                    ("rex", "regex", .neutral),
                    ("ts", "ts", .number),
                    ("code", "code", .neutral),
                    ("minK", "minKey", .neutral),
                    ("maxK", "maxKey", .neutral),
                ]

                for expectation in expectations {
                    let value = try expectUnwrap(row.document[expectation.field], "value for \(expectation.field)")
                    try expectEqual(
                        BSONBridge.typeName(value),
                        expectation.hint,
                        "type hint for \(expectation.field)"
                    )
                    let render = table.cache.render(
                        row: row.index,
                        field: expectation.field,
                        document: row.document,
                        settings: settings
                    )
                    try expect(
                        !render.text.isEmpty,
                        "\(expectation.field) rendered an empty cell"
                    )
                    try expect(
                        render.tooltip.count <= TableCellFormatter.tooltipLimit,
                        "\(expectation.field) tooltip is capped"
                    )
                    if case .scalar = render.kind {
                        try expectEqual(render.token, expectation.token, "colour token for \(expectation.field)")
                    }
                }

                try expectEqual(
                    try column(table, "dec").typeHint,
                    "dec",
                    "decimal128 survives the sentinel round-trip as a decimal"
                )
                let decimal = table.cache.render(row: row.index, field: "dec", document: row.document, settings: settings)
                try expectEqual(decimal.text, "1234.56789012345678901234", "decimal128 renders its full precision")

                // Columns whose type disagrees across the page report the union honestly.
                let conflict = table.orderedColumns.first { $0.field == "conflict" }
                if let conflict {
                    try expectEqual(conflict.typeHint, "mixed", "a column with several types is 'mixed'")
                }
            },
        ]
    }

    // MARK: Sorting (VIEW-2, server-side)

    private static var sortCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "header-sort-round-trips-through-the-server") {
                let harness = try makeHarness(limit: 25)
                defer { Task { await harness.tearDown() } }
                let table = harness.table
                harness.model.start()
                try await load(harness)

                try expect(table.sortDirection(for: "placedAt") == nil, "no sort to begin with")

                table.cycleSort("placedAt")
                try expectEqual(table.sortDirection(for: "placedAt") ?? 0, 1, "first click sorts ascending")
                try await load(harness)
                let ascending = table.rows.compactMap { $0.document["placedAt"] as? Date }
                try expectEqual(ascending.count, table.rows.count, "every row carries placedAt")
                try expect(
                    zip(ascending, ascending.dropFirst()).allSatisfy { $0 <= $1 },
                    "the server returned ascending order"
                )

                table.cycleSort("placedAt")
                try expectEqual(table.sortDirection(for: "placedAt") ?? 0, -1, "second click sorts descending")
                try await load(harness)
                let descending = table.rows.compactMap { $0.document["placedAt"] as? Date }
                try expect(
                    zip(descending, descending.dropFirst()).allSatisfy { $0 >= $1 },
                    "the server returned descending order"
                )

                table.cycleSort("placedAt")
                try expect(table.sortDirection(for: "placedAt") == nil, "third click clears the sort")
                try await load(harness)

                // The CTX-6 items set a direction outright rather than cycling.
                table.setSort("orderNumber", direction: -1)
                try expectEqual(table.sortDirection(for: "orderNumber") ?? 0, -1, "Sort Descending applied")
                try await load(harness)
                let numbers = table.rows.compactMap { numeric($0.document["orderNumber"]) }
                try expectEqual(numbers.count, table.rows.count, "every row carries orderNumber")
                try expect(
                    zip(numbers, numbers.dropFirst()).allSatisfy { $0 >= $1 },
                    "descending order really came from the server, got \(numbers.prefix(4))"
                )
                try expect(table.hasSort, "Clear Sort is enabled while a sort is set")

                table.setSort("orderNumber", direction: nil)
                try expect(!table.hasSort, "Clear Sort empties the sort text")
                try await load(harness)
            },
        ]
    }

    // MARK: Column layout (CTX-6)

    private static var layoutCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "hide-resize-reorder-persist-across-relaunch") {
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let table = harness.table
                harness.model.start()
                try await load(harness)

                let before = table.visibleColumns.map(\.field)
                try expect(before.contains("coupon"), "coupon starts visible")

                table.hide("coupon")
                try expect(!table.visibleColumns.map(\.field).contains("coupon"), "Hide Column removed it")
                try expect(table.hiddenColumns.map(\.field).contains("coupon"), "Show Hidden ▸ lists it")

                table.commitWidth(240, for: "status")
                try expectEqual(table.width(for: try column(table, "status")), 240, "the drag width stuck")

                table.moveRight("status")
                let movedIndex = try expectUnwrap(
                    table.orderedColumns.firstIndex { $0.field == "status" },
                    "status after the move"
                )
                try expect(movedIndex >= 2, "status moved right, index \(movedIndex)")

                table.hide("_id")
                try expect(
                    table.visibleColumns.map(\.field).contains("_id"),
                    "_id refuses to hide — it identifies every row"
                )

                // A fresh store over the same defaults is exactly what a relaunch does.
                let reopened = TableLayoutStore(defaults: harness.defaults)
                let key = TableLayoutStore.key(
                    connectionID: harness.model.profile.id,
                    database: harness.model.database,
                    collection: harness.model.collection
                )
                let restored = reopened.layout(for: key)
                try expect(restored.hidden.contains("coupon"), "the hidden set survived, got \(restored.hidden)")
                try expectEqual(restored.widths["status"] ?? 0, 240, "the width survived")
                try expect(
                    restored.order.firstIndex(of: "status") ?? 0 >= 2,
                    "the order survived, got \(restored.order.prefix(4))"
                )

                table.resetColumns()
                try expect(table.hiddenColumns.isEmpty, "Reset Columns un-hides everything")
                let reset = table.width(for: try column(table, "status"))
                try expect(
                    reset != 240 && reset <= TableColumnSizer.maximumWidth,
                    "Reset Columns drops the drag width back to the measured one, got \(reset)"
                )
                try expect(
                    TableLayoutStore(defaults: harness.defaults).layout(for: key).isDefault,
                    "Reset Columns cleared the stored layout"
                )
            },

            SelfTestCase.mainActor(area: area, name: "autosize-fits-the-widest-value-on-the-page") {
                let harness = try makeHarness(limit: 30)
                defer { Task { await harness.tearDown() } }
                let table = harness.table
                harness.model.start()
                try await load(harness)

                let customer = try column(table, "customer")
                let standard = table.width(for: customer)
                table.autosize(customer)
                let sized = table.width(for: customer)
                // Autosize fits the *widest* value on the page; the content-aware default fits
                // the 95th percentile, so autosize can only ever be the same or wider.
                try expect(sized >= standard, "autosize \(sized) is not narrower than the measured \(standard)")
                try expect(
                    sized >= TableMetrics.minColumnWidth && sized <= TableMetrics.maxColumnWidth,
                    "autosize stays inside the legal range, got \(sized)"
                )

                // A boolean column carries only `true` / `false`, so it autosizes narrow — but not
                // to the floor: the fit has to include the header itself ("paid" plus its `bool`
                // type hint), or the column would clip its own title. It must still end up well
                // inside the legal range and clearly narrower than a column of names and emails.
                let paid = try column(table, "paid")
                table.autosize(paid)
                let paidWidth = table.width(for: paid)
                try expect(
                    paidWidth >= TableMetrics.minColumnWidth && paidWidth <= 130,
                    "a boolean column autosizes to roughly its header width, got \(paidWidth)"
                )
                try expect(
                    paidWidth < sized,
                    "the boolean column is narrower than the autosized customer column (\(sized))"
                )
            },
        ]
    }

    // MARK: Copy (VIEW-5 / CTX-5)

    private static var copyCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "copy-actions-put-real-bson-on-the-pasteboard") {
                let harness = try makeHarness(limit: 5)
                defer { Task { await harness.tearDown() } }
                let table = harness.table
                harness.model.start()
                try await load(harness)

                let row = try expectUnwrap(table.rows.first, "first row")
                let identifier = try expectUnwrap(row.document["_id"] as? ObjectId, "_id")

                table.copyDocuments([row])
                let document = try expectUnwrap(NSPasteboard.general.string(forType: .string), "copied document")
                try expect(document.hasPrefix("{"), "Copy Document produces a JSON object")
                try expect(document.contains(identifier.hexString), "…containing this document's _id")
                try expect(document.contains("\"status\""), "…and its fields")

                table.copyCanonical([row])
                let canonical = try expectUnwrap(NSPasteboard.general.string(forType: .string), "copied canonical")
                try expect(canonical.contains("$oid"), "canonical extended JSON wraps the ObjectId")
                try expect(canonical.contains("$numberDecimal"), "…and the decimal128 total")

                table.copyIdentifiers([row])
                try expectEqual(
                    NSPasteboard.general.string(forType: .string) ?? "",
                    identifier.hexString,
                    "Copy _id copies the bare hex"
                )

                table.focus(row: row, field: "status")
                table.copyFocusedValue()
                try expectEqual(
                    NSPasteboard.general.string(forType: .string) ?? "",
                    (row.document["status"] as? String) ?? "",
                    "Copy Value copies the cell verbatim"
                )

                table.copyFocusedFieldPath()
                try expectEqual(
                    NSPasteboard.general.string(forType: .string) ?? "",
                    "status",
                    "Copy Field Path copies dot notation"
                )

                // Copy Value on a nested document copies JSON, not the chip preview.
                table.focus(row: row, field: "customer")
                table.copyFocusedValue()
                let nested = try expectUnwrap(NSPasteboard.general.string(forType: .string), "copied nested value")
                try expect(nested.hasPrefix("{"), "a nested document copies as JSON, got \(nested.prefix(20))")
                try expect(nested.contains("name"), "…with its fields")

                // Multi-selection copies an array.
                let two = Array(table.rows.prefix(2))
                try expectEqual(two.count, 2, "two rows to copy")
                table.copyDocuments(two)
                let array = try expectUnwrap(NSPasteboard.general.string(forType: .string), "copied array")
                try expect(array.hasPrefix("[") && array.hasSuffix("]"), "multi-copy produces a JSON array")

                table.copyIdentifiers(two)
                let ids = try expectUnwrap(NSPasteboard.general.string(forType: .string), "copied ids")
                try expectEqual(ids.split(separator: "\n").count, 2, "one _id per line")
            },
        ]
    }

    // MARK: Selection and keyboard (VIEW-2, KEY)

    private static var selectionCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "selection-cell-focus-and-arrow-keys") {
                let harness = try makeHarness(limit: 10)
                defer { Task { await harness.tearDown() } }
                let table = harness.table
                let model = harness.model
                model.start()
                try await load(harness)
                try expect(table.rows.count >= 5, "enough rows to navigate, got \(table.rows.count)")

                table.select(row: table.rows[0], extend: false, toggle: false)
                try expectEqual(model.selection.count, 1, "a plain click selects one row")

                table.select(row: table.rows[3], extend: true, toggle: false)
                try expectEqual(model.selection.count, 4, "⇧-click extends from the anchor")

                table.select(row: table.rows[0], extend: false, toggle: false)
                table.select(row: table.rows[2], extend: false, toggle: true)
                try expectEqual(model.selection.count, 2, "⌘-click adds a row")
                table.select(row: table.rows[2], extend: false, toggle: true)
                try expectEqual(model.selection.count, 1, "⌘-click again removes it")

                table.focus(row: table.rows[0], field: "status")
                try expectEqual(table.focusedCell?.field ?? "", "status", "clicking a cell focuses it")
                try expect(table.focusedValueIsScalar, "a string cell is inline-editable")

                table.moveSelection(by: 1)
                try expectEqual(table.focusedRow?.index ?? -1, 1, "↓ moves down one row")
                try expectEqual(table.focusedCell?.field ?? "", "status", "…keeping the focused column")
                try expectEqual(model.selection.count, 1, "…and collapsing the selection onto it")

                table.moveSelection(by: -1)
                try expectEqual(table.focusedRow?.index ?? -1, 0, "↑ moves back")
                table.moveSelection(by: -1)
                try expectEqual(table.focusedRow?.index ?? -1, 0, "↑ stops at the top")

                table.moveFocusedColumn(by: 1)
                let columns = table.visibleColumns.map(\.field)
                let statusIndex = try expectUnwrap(columns.firstIndex(of: "status"), "status column")
                try expectEqual(
                    table.focusedCell?.field ?? "",
                    columns[statusIndex + 1],
                    "→ moves the focused cell one column right"
                )

                table.focus(row: table.rows[0], field: "customer")
                try expect(!table.focusedValueIsScalar, "a nested document is not inline-editable")

                // The action target falls back to the focused row when nothing is selected.
                model.selection = []
                try expectEqual(table.actionTargets.count, 1, "the focused row is the implicit target")

                // A re-query drops a focus that no longer addresses a row on the page.
                model.draft.filterText = "{ status: \"no-such-status-\(UUID().uuidString)\" }"
                model.run()
                try await wait("the empty result") { model.phase == .loaded }
                table.apply(page: model.page)
                try expect(table.rows.isEmpty, "the filter matched nothing")
                try expect(table.focusedCell == nil, "the stale cell focus was dropped")
                try expect(table.actionTargets.isEmpty, "…and there is nothing to act on")
            },
        ]
    }

    // MARK: Stress (VIEW-6)

    private static var stressCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "wide-docs-200-columns-virtualise-horizontally") {
                let harness = try makeHarness(
                    database: DevServers.Seeded.playground,
                    collection: "wide_docs",
                    limit: 10
                )
                defer { Task { await harness.tearDown() } }
                let table = harness.table
                harness.model.start()
                try await load(harness)

                let columns = table.visibleColumns
                try expect(columns.count >= 200, "wide_docs really is wide, got \(columns.count) columns")
                try expectEqual(columns.first?.field ?? "", "_id", "_id still leads a 200-column page")

                let geometry = TableGeometry.make(
                    columns: columns,
                    width: { table.width(for: $0) },
                    viewportWidth: 1_200
                )
                try expect(
                    geometry.totalWidth > 10_000,
                    "200 columns are much wider than the window, got \(Int(geometry.totalWidth)) pt"
                )

                let firstScreen = geometry.visibleColumnRange(scrollX: 0, viewportWidth: 1_200)
                try expect(
                    firstScreen.count < 25,
                    "only the columns on screen are built, got \(firstScreen.count) of \(columns.count)"
                )
                try expectEqual(firstScreen.lowerBound, 0, "the window starts at the first column")
                try expectEqual(geometry.leadingPad(before: firstScreen), 0, "no leading pad at the origin")

                let deep = geometry.visibleColumnRange(scrollX: 8_000, viewportWidth: 1_200)
                try expect(deep.lowerBound > 50, "scrolling right moves the window, got \(deep)")
                try expect(deep.count < 25, "…and it stays small, got \(deep.count)")
                try expect(
                    geometry.leadingPad(before: deep) > 7_000,
                    "the skipped columns are replaced by a spacer of the right width"
                )
                try expectEqual(
                    geometry.leadingPad(before: deep)
                        + geometry.widths[deep].reduce(0, +)
                        + geometry.trailingPad(after: deep)
                        + TableMetrics.gutterWidth,
                    geometry.totalWidth,
                    "a virtualised row is geometrically identical to a complete one"
                )

                // Formatting one screenful must be a frame-budget operation, not a page-wide one.
                let row = try expectUnwrap(table.rows.first, "the wide document")
                let settings = harness.model.displaySettings
                let start = Date()
                for index in firstScreen {
                    _ = table.cache.render(
                        row: row.index,
                        field: columns[index].field,
                        document: row.document,
                        settings: settings
                    )
                }
                let elapsed = Date().timeIntervalSince(start) * 1_000
                try expect(elapsed < 16, "one screenful of a 200-column row formatted in \(elapsed) ms")
            },

            SelfTestCase.mainActor(area: area, name: "monster-document-does-not-materialise-per-cell") {
                let harness = try makeHarness(
                    database: DevServers.Seeded.playground,
                    collection: "monster",
                    limit: 5
                )
                defer { Task { await harness.tearDown() } }
                let table = harness.table
                harness.model.start()
                try await load(harness)

                let row = try expectUnwrap(table.rows.first, "the monster document")
                let settings = harness.model.displaySettings

                let start = Date()
                for column in table.visibleColumns {
                    let render = table.cache.render(
                        row: row.index,
                        field: column.field,
                        document: row.document,
                        settings: settings
                    )
                    try expect(
                        render.text.count <= TableCellFormatter.cellLimit(settings),
                        "cell \(column.field) is capped, got \(render.text.count) characters"
                    )
                    try expect(
                        render.tooltip.count <= TableCellFormatter.tooltipLimit,
                        "tooltip \(column.field) is capped, got \(render.tooltip.count) characters"
                    )
                }
                let elapsed = Date().timeIntervalSince(start) * 1_000
                try expect(elapsed < 50, "the whole 5 MB document rendered in \(elapsed) ms")

                // The O(limit) truncation is the reason: prove it directly on a 5 M character
                // string, which `String.count` alone could not survive inside a frame.
                let huge = String(repeating: "x", count: 5_000_000)
                let truncateStart = Date()
                let capped = TableCellFormatter.truncate(huge, limit: 120)
                let truncateMS = Date().timeIntervalSince(truncateStart) * 1_000
                try expectEqual(capped.count, 120, "the cap is exact")
                try expect(capped.contains("…"), "…and middle-truncated")
                try expect(truncateMS < 5, "truncation is O(limit), took \(truncateMS) ms")
            },

            SelfTestCase.mainActor(area: area, name: "full-page-scroll-work-fits-the-frame-budget") {
                let harness = try makeHarness(limit: 200)
                defer { Task { await harness.tearDown() } }
                let table = harness.table
                harness.model.start()
                try await load(harness, seconds: 90)
                try expectEqual(table.rows.count, 200, "a 200-document page")

                let columns = table.visibleColumns
                let settings = harness.model.displaySettings
                let geometry = TableGeometry.make(
                    columns: columns,
                    width: { table.width(for: $0) },
                    viewportWidth: 1_240
                )
                let window = geometry.visibleColumnRange(scrollX: 0, viewportWidth: 1_240)

                // Cold: every cell on the page, formatted once. This is the work a full scroll
                // through the page does in total.
                let coldStart = Date()
                for row in table.rows {
                    for index in window {
                        _ = table.cache.render(
                            row: row.index,
                            field: columns[index].field,
                            document: row.document,
                            settings: settings
                        )
                    }
                }
                let coldMS = Date().timeIntervalSince(coldStart) * 1_000

                // Warm: one frame's worth of rows re-entering the viewport (~26 rows at 28 pt in
                // a 760 pt window). This is what has to fit in 16.7 ms.
                let warmStart = Date()
                for row in table.rows.prefix(26) {
                    for index in window {
                        _ = table.cache.render(
                            row: row.index,
                            field: columns[index].field,
                            document: row.document,
                            settings: settings
                        )
                    }
                }
                let warmMS = Date().timeIntervalSince(warmStart) * 1_000

                try expect(
                    coldMS < 400,
                    "formatting all 200 rows × \(window.count) columns took \(coldMS) ms"
                )
                try expect(
                    warmMS < 4,
                    "a cached frame of 26 rows took \(warmMS) ms — 16.7 ms is the 60 fps budget"
                )
            },
        ]
    }

    // MARK: Wiring (VIEW-1, CONN-8, CTX-5)

    private static var wiringCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "table-registers-as-the-view-1-table-mode") {
                DocumentsTableModule.install()
                try expect(
                    DocumentResultViewRegistry.isRegistered(.table),
                    "DocumentsTableModule.install() fills the Table segment"
                )
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                try expect(
                    DocumentResultViewRegistry.makeView(for: .table, model: harness.model) != nil,
                    "the registry hands back a table view"
                )
                try expect(
                    Shortcuts.shortcut(for: DocumentViewMode.table.command) != nil,
                    "⌘1 is a real registered shortcut"
                )
                // The three commands the grid binds to keys, per the KEY table.
                for command in [AppCommand.copyDocument, .editSelection, .deleteSelection] {
                    try expect(
                        Shortcuts.shortcut(for: command) != nil,
                        "\(command.title) carries a registered key equivalent"
                    )
                }
                // The rest are reachable only from the CTX-5 menu, so what has to be true of them
                // is that they are real commands with real titles — never a blank menu row.
                for command in [AppCommand.copyValue, .copyFieldPath, .copyDocumentID, .copyCanonicalJSON] {
                    try expect(
                        !command.title.isEmpty,
                        "the menu-only command \(command.rawValue) has a title"
                    )
                }
            },

            SelfTestCase.mainActor(area: area, name: "mutating-items-stay-disabled-until-crud-registers") {
                DocumentActionsRegistry.reset()
                let harness = try makeHarness()
                defer { Task { await harness.tearDown() } }
                let table = harness.table
                harness.model.start()
                try await load(harness)

                try expect(!table.canMutate, "nothing writable before the CRUD module registers")
                try expectEqual(
                    table.mutationUnavailableReason ?? "",
                    DocumentActionsRegistry.notInstalledHelp,
                    "…and the tooltip says exactly that"
                )
                try expect(!table.canInspect, "View Document… is unavailable too")

                let recorder = RecordingDocumentActions()
                DocumentActionsRegistry.register(recorder)
                defer { DocumentActionsRegistry.reset() }

                try expect(table.canMutate, "registering the module enables the items")
                try expect(table.mutationUnavailableReason == nil, "…and clears the tooltip")

                let row = try expectUnwrap(table.rows.first, "first row")
                table.select(row: row, extend: false, toggle: false)
                table.focus(row: row, field: "status")

                table.editDocument(table.actionTargets)
                try expectEqual(recorder.calls, ["edit"], "Edit Document… reached the module")
                table.cloneDocument(table.actionTargets)
                table.deleteDocuments(table.actionTargets)
                table.beginInlineEdit()
                table.changeType(to: .string)
                try expectEqual(
                    recorder.calls,
                    ["edit", "clone", "delete", "inlineEdit", "changeType(string)"],
                    "every CTX-5 mutation posts through DocumentActions"
                )
                try expectEqual(recorder.lastFieldPath ?? "", "status", "cell actions carry the field path")
                try expectEqual(recorder.lastDocumentCount, 1, "…and the targeted documents")

                // A container cell cannot be inline-edited: it opens the document editor instead.
                recorder.calls.removeAll()
                table.focus(row: row, field: "customer")
                table.beginInlineEdit()
                try expectEqual(recorder.calls, ["edit"], "a nested document opens the full editor")
            },

            SelfTestCase.mainActor(area: area, name: "read-only-profile-disables-every-mutation") {
                let recorder = RecordingDocumentActions()
                DocumentActionsRegistry.register(recorder)
                defer { DocumentActionsRegistry.reset() }

                let harness = try makeHarness(readOnly: true)
                defer { Task { await harness.tearDown() } }
                let table = harness.table
                harness.model.start()
                try await load(harness)

                try expect(harness.model.isReadOnly, "the profile is read-only (CONN-8)")
                try expect(!table.canMutate, "mutating items are disabled")
                try expectEqual(
                    table.mutationUnavailableReason ?? "",
                    DocumentActionsRegistry.readOnlyHelp,
                    "…with the read-only explanation, not the not-installed one"
                )
                try expect(table.canInspect, "reading a document is still allowed")

                let row = try expectUnwrap(table.rows.first, "first row")
                table.focus(row: row, field: "status")
                table.editDocument([row])
                table.deleteDocuments([row])
                table.beginInlineEdit()
                table.changeType(to: .string)
                try expect(recorder.calls.isEmpty, "no mutation escaped the read-only guard, got \(recorder.calls)")

                // Copying is not a mutation and stays available.
                table.copyDocuments([row])
                try expect(
                    (NSPasteboard.general.string(forType: .string) ?? "").hasPrefix("{"),
                    "Copy Document still works on a read-only connection"
                )
            },
        ]
    }
}

// MARK: - Recording double

/// A ``DocumentActions`` implementation that records instead of mutating.
///
/// This is verification scaffolding, not app behaviour: it exists so the self-tests can prove the
/// CTX-5 items really reach the seam T17 plugs into, without writing to the shared dev server.
@MainActor
final class RecordingDocumentActions: DocumentActions {

    var calls: [String] = []
    var lastFieldPath: String?
    var lastDocumentCount = 0

    private func record(_ name: String, _ request: DocumentActionRequest) {
        calls.append(name)
        lastFieldPath = request.fieldPath
        lastDocumentCount = request.documents.count
    }

    func viewDocument(_ request: DocumentActionRequest) { record("view", request) }
    func editDocument(_ request: DocumentActionRequest) { record("edit", request) }
    func cloneDocument(_ request: DocumentActionRequest) { record("clone", request) }
    func deleteDocuments(_ request: DocumentActionRequest) { record("delete", request) }
    func beginInlineEdit(_ request: DocumentActionRequest) { record("inlineEdit", request) }
    func changeType(_ request: DocumentActionRequest, to type: BSONTypeChoice) {
        record("changeType(\(type.rawValue))", request)
    }
}
