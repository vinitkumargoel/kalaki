import Foundation
import MongoKitten
import XCTest
import os

@testable import KalakiKit

/// PRD §4 performance budgets, measured rather than eyeballed.
///
/// Every case here reports a real number through ``PerfReport`` (printed as
/// `PERF <budget> …` lines so a run's numbers can be pasted verbatim into a report) and then
/// asserts it against the budget. Timing uses `DispatchTime.now().uptimeNanoseconds`
/// (`mach_absolute_time` under the hood) and every measured region is bracketed by an
/// `os_signpost` interval on the `dev.kalaki.perf` subsystem, so the same run can be re-taken
/// under Instruments' "Points of Interest" track without changing a line of code.
///
/// Budgets covered (PRD §4 / NFR-1):
/// * cold launch → welcome window < 1 s  (`testColdLaunchToWelcomeWindow`)
/// * idle RAM, one live connection < 150 MB (`testIdleMemoryWithOneLiveConnection`)
/// * `shop.orders` (1.2M) first page < 500 ms after connect (`testOrdersFirstPageAfterConnect`)
/// * 60 fps table scroll — per-frame model work < 16.6 ms (`testTableScrollFrameBudget`)
/// * sidebar expand of a 200-collection database < 200 ms after data arrives
///   (`testSidebarExpandOf200CollectionDatabase`)
/// * palette open < 100 ms (`testPaletteOpenBudget`)
/// * no polling loop faster than 2 s (`testNoPollingLoopFasterThanTwoSeconds`)
final class PerformanceTests: XCTestCase {

    override func setUpWithError() throws {
        try super.setUpWithError()
        try TestEnv.skipUnlessHeavySuitesEnabled("PerformanceTests")
    }

    // MARK: - Cold launch (PRD §4: < 1 s to the welcome window)

    /// Spawns the **already built** `Kalaki` binary in smoke mode and times the interval from
    /// `posix_spawn` to the moment the app has a window on screen.
    ///
    /// `SmokeRunner.runAndExit` waits for `NSApp.windows` to contain a visible window before it
    /// runs a single step, so the timestamp of the first `SMOKE STEP OK` line is an upper bound
    /// on "launch → welcome window visible": it includes the first step's own work.
    /// `swift run` is deliberately *not* used — that would time SwiftPM, not the app.
    func testColdLaunchToWelcomeWindow() throws {
        let binary = try PerfProcess.builtKalakiBinary()
        var samples: [Double] = []
        for _ in 0 ..< 3 {
            samples.append(try PerfProcess.timeToFirstWindow(binary: binary))
        }
        let best = samples.min() ?? .infinity
        let median = PerfReport.median(samples)
        PerfReport.record(
            budget: "cold launch → welcome window",
            value: median,
            unit: "ms",
            limit: 1_000,
            method: "spawn \(binary.lastPathComponent) with KALAKI_SMOKE=1; "
                + "elapsed from posix_spawn to the first `SMOKE STEP OK` line "
                + "(SmokeRunner only emits it after a window is on screen). "
                + "3 runs, samples \(PerfReport.list(samples)), best \(PerfReport.ms(best))"
        )
        XCTAssertLessThan(median, 1_000, "cold launch → welcome exceeded the 1 s budget")
    }

    // MARK: - Idle memory (PRD §4: < 150 MB with one connection)

    /// Opens one live session, does the work a freshly connected workspace does (list databases,
    /// list one database's collections with `$collStats`), lets everything settle, and reads the
    /// process's `phys_footprint` — the same number Activity Monitor shows as "Memory".
    /// Measured in a **freshly spawned Kalaki process**, not in the test host.
    ///
    /// Reading `phys_footprint` from inside XCTest measures XCTest: every suite that ran before
    /// this one is still counted. That made the budget a function of test order — 8 MB when the
    /// suite ran alone, 189 MB when it ran after the other heavy suites, failing a budget the app
    /// never violated. `Kalaki --idle-footprint` does the same connect + list work and reports its
    /// own footprint, so the number describes the shipped app and nothing else.
    func testIdleMemoryWithOneLiveConnection() throws {
        let binary = try PerfProcess.builtKalakiBinary()
        var samples: [Double] = []
        for _ in 0 ..< 3 {
            samples.append(try PerfProcess.idleFootprintMB(binary: binary))
        }
        let median = PerfReport.median(samples)
        PerfReport.record(
            budget: "idle RAM, one live connection",
            value: median,
            unit: "MB",
            limit: 150,
            method: "spawn \(binary.lastPathComponent) --idle-footprint (connect + listDatabases + "
                + "listCollections(shop) + 1.5 s idle), read task_info(TASK_VM_INFO).phys_footprint "
                + "of that process. 3 runs, samples \(PerfReport.list(samples))"
        )
        XCTAssertLessThan(median, 150, "idle footprint exceeded the 150 MB budget")
    }

    // MARK: - First page of 1.2M orders (PRD §4: < 500 ms after connect)

    /// Times the real `DocumentsModel` path — connect, then `run()` with the default `{}` query —
    /// against the 1.2M-document `shop.orders`, stopping when the page is on the model *and* the
    /// table's columns and rows have been derived (what the user actually waits for).
    @MainActor
    func testOrdersFirstPageAfterConnect() async throws {
        let profile = PerfFixtures.profile(name: "perf-orders", database: DevServers.Seeded.shop)

        var samples: [Double] = []
        var connectSamples: [Double] = []
        var countSamples: [Double] = []
        for _ in 0 ..< 5 {
            // A fresh session per sample: the budget is "after connect", and reusing one session
            // would let the previous sample's still-running exact count contend for it.
            let session = MongoSession(profile: profile, secret: nil)
            let connectStart = DispatchTime.now().uptimeNanoseconds
            try await session.connect()
            connectSamples.append(PerfReport.msSince(connectStart))

            let model = PerfFixtures.documentsModel(
                profile: profile,
                session: session,
                database: DevServers.Seeded.shop,
                collection: DevServers.Seeded.ordersCollection
            )
            let signpost = PerfSignpost.begin("orders-first-page")
            let start = DispatchTime.now().uptimeNanoseconds
            model.run(resetSkip: true, recordHistory: false)
            try await PerfWait.until("the first orders page", seconds: 20) {
                model.phase == .loaded || model.phase.error != nil
            }
            // The page is not "rendered" until the columns and rows exist.
            _ = model.columns
            let table = DocumentsTableModel(model: model, store: PerfFixtures.layoutStore())
            table.apply(page: model.page)
            _ = table.visibleColumns
            let elapsed = PerfReport.msSince(start)
            PerfSignpost.end("orders-first-page", signpost)
            if let error = model.phase.error { XCTFail("query failed: \(error)") }
            XCTAssertFalse(model.documents.isEmpty, "orders page came back empty")
            samples.append(elapsed)

            // QRY-4 fires the count behind the page. On 1.2M documents the exact
            // `$match:{} + $count` is a full scan, so its cost is recorded as context: it is
            // what a *second* query on the same session would have to queue behind.
            try? await PerfWait.until("the count", seconds: 20) { model.count != nil }
            if let count = model.count { countSamples.append(count.elapsedMS) }
            model.stop()
            await session.disconnect()
        }

        let median = PerfReport.median(samples)
        PerfReport.record(
            budget: "shop.orders first page after connect",
            value: median,
            unit: "ms",
            limit: 500,
            method: "fresh MongoSession.connect() per sample, then DocumentsModel.run() on "
                + "shop.orders (1.2M docs) until phase == .loaded, plus column derivation and "
                + "DocumentsTableModel.apply(page:). 5 runs, samples \(PerfReport.list(samples)). "
                + "connect itself \(PerfReport.list(connectSamples)) ms; the QRY-4 exact count "
                + "that follows the page (full-collection scan, off the critical path) "
                + "\(PerfReport.list(countSamples)) ms"
        )
        XCTAssertLessThan(median, 500, "first orders page exceeded the 500 ms budget")
        XCTAssertLessThan(samples.max() ?? .infinity, 500, "an orders page exceeded the budget")
    }

    // MARK: - 60 fps table scroll (PRD §4)

    /// One scroll frame's model work on the worst page Kalaki can be asked to draw: a full
    /// 200-document page where every document carries 200 fields.
    ///
    /// `playground.wide_docs` is 200 fields but only **one** document, which is not a scroll at
    /// all, so the case seeds its own scratch database (`kalaki_perf_wide`, dropped afterwards)
    /// with 200 such documents.
    ///
    /// A frame at 60 fps has 16.6 ms of wall clock for *everything*. This measures the part
    /// Kalaki owns — column derivation, geometry, the visible-column window and every visible
    /// cell's render — which must be a small fraction of that so SwiftUI and the compositor keep
    /// the rest. Both axes are scrolled: `scrollX` advances a fling step per frame and the row
    /// window advances too, so freshly exposed rows are genuine ``TableCellCache`` misses.
    @MainActor
    func testTableScrollFrameBudget() async throws {
        let database = "kalaki_perf_wide"
        let profile = PerfFixtures.profile(name: "perf-scroll", database: database)
        let session = MongoSession(profile: profile, secret: nil)
        try await session.connect()

        do {
            try await PerfFixtures.makeWidePage(
                documents: 200, fields: 200, database: database, collection: "wide", session: session
            )

            let model = PerfFixtures.documentsModel(
                profile: profile,
                session: session,
                database: database,
                collection: "wide"
            )
            model.draft.limitText = "200"
            model.run(resetSkip: true, recordHistory: false)
            try await PerfWait.until("the wide page", seconds: 30) {
                model.phase == .loaded || model.phase.error != nil
            }
            if let error = model.phase.error { throw error }
            let table = DocumentsTableModel(model: model, store: PerfFixtures.layoutStore())
            table.apply(page: model.page)

            let columnCount = table.visibleColumns.count
            XCTAssertGreaterThan(columnCount, 190, "the wide page should expose ~201 columns")
            XCTAssertEqual(table.rows.count, 200, "the wide page should hold 200 rows")

            let viewport = CGSize(width: 1_200, height: 700)
            let visibleRows = Int(viewport.height / Theme.rowHeight) + 2
            let display = model.displaySettings

            var samples: [Double] = []
            var scrollX: CGFloat = 0
            var firstRow = 0
            for frame in 0 ..< 120 {
                let signpost = PerfSignpost.begin("table-frame")
                let start = DispatchTime.now().uptimeNanoseconds
                // Exactly what DocumentsTableView.surface(viewport:) does per body evaluation.
                let columns = table.visibleColumns
                let geometry = TableGeometry.make(
                    columns: columns,
                    width: { table.width(for: $0) },
                    viewportWidth: viewport.width
                )
                let range = geometry.visibleColumnRange(scrollX: scrollX, viewportWidth: viewport.width)
                for row in table.rows.dropFirst(firstRow).prefix(visibleRows) {
                    for index in range {
                        _ = table.cache.render(
                            row: row.index,
                            field: geometry.columns[index].field,
                            document: row.document,
                            settings: display
                        )
                    }
                }
                samples.append(PerfReport.msSince(start))
                PerfSignpost.end("table-frame", signpost)
                scrollX += TableMetrics.scrollQuantum
                if scrollX > geometry.totalWidth - viewport.width { scrollX = 0 }
                // A vertical fling exposes a fresh band of rows every frame.
                firstRow = (frame + 1) * 2 % max(1, table.rows.count - visibleRows)
            }

            // Frame 0 is the first paint after the page arrived, not a scroll frame: it builds
            // the column union and fills an empty cell cache. It is reported, not budgeted.
            let firstFrame = samples[0]
            let scrollFrames = Array(samples.dropFirst())
            let median = PerfReport.median(scrollFrames)
            let worst = scrollFrames.max() ?? .infinity
            let overBudget = scrollFrames.filter { $0 >= 16.6 }
            PerfReport.record(
                budget: "table scroll frame work (60 fps ⇒ 16.6 ms)",
                value: worst,
                unit: "ms",
                limit: 16.6,
                method: "live kalaki_perf_wide.wide page (\(columnCount) columns × "
                    + "\(table.rows.count) rows); 120 simulated fling frames scrolling both axes, "
                    + "each doing DocumentsTableView.surface() work — visibleColumns + "
                    + "TableGeometry.make + visibleColumnRange + every visible cell render. "
                    + "scroll frames (1…119): median \(PerfReport.ms(median)), "
                    + "worst \(PerfReport.ms(worst)), \(overBudget.count) over budget. "
                    + "First paint after the page arrived (union build + cold cell cache, not a "
                    + "scroll frame): \(PerfReport.ms(firstFrame))"
            )
            XCTAssertTrue(
                overBudget.isEmpty,
                "\(overBudget.count) scroll frames exceeded the 60 fps budget: "
                    + PerfReport.list(overBudget)
            )
            model.stop()
        } catch {
            try? await PerfFixtures.dropDatabase(database, session: session)
            await session.disconnect()
            throw error
        }
        try await PerfFixtures.dropDatabase(database, session: session)
        await session.disconnect()
    }

    // MARK: - Sidebar expand of a 200-collection database (PRD §4: < 200 ms after data arrives)

    /// Creates `kalaki_perf_200` with 200 collections, measures both halves of the expand —
    /// the server round trip (`listCollections` + the `$collStats` fan-out) and the part the
    /// budget names, "after data arrives": applying the infos to the tree and producing the rows
    /// the sidebar draws — then drops the database again.
    @MainActor
    func testSidebarExpandOf200CollectionDatabase() async throws {
        let database = "kalaki_perf_200"
        let profile = PerfFixtures.profile(name: "perf-sidebar", database: database)
        let session = MongoSession(profile: profile, secret: nil)
        try await session.connect()

        do {
            try await PerfFixtures.makeCollections(count: 200, in: database, session: session)

            let fetchStart = DispatchTime.now().uptimeNanoseconds
            let signpost = PerfSignpost.begin("sidebar-list-collections")
            let infos = try await session.listCollections(db: database)
            PerfSignpost.end("sidebar-list-collections", signpost)
            let fetchMS = PerfReport.msSince(fetchStart)
            XCTAssertEqual(infos.count, 200)

            let sidebar = WorkspaceSidebarModel(
                hub: SessionHub(),
                profiles: PerfFixtures.profilesStore(seed: profile),
                settings: SettingsStore.shared
            )
            let key = DatabaseKey(connectionID: profile.id, database: database)
            sidebar.installFixtureTree([
                profile.id: SidebarConnection(
                    profileID: profile.id,
                    databases: [
                        SidebarDatabase(name: database, sizeOnDisk: 0, isEmptyDatabase: false)
                    ]
                )
            ])

            var samples: [Double] = []
            for _ in 0 ..< 5 {
                let applySignpost = PerfSignpost.begin("sidebar-expand-apply")
                let start = DispatchTime.now().uptimeNanoseconds
                sidebar.installFixtureTree([
                    profile.id: SidebarConnection(
                        profileID: profile.id,
                        databases: [
                            SidebarDatabase(
                                name: database,
                                sizeOnDisk: 0,
                                isEmptyDatabase: false,
                                collections: infos.sorted {
                                    $0.name.localizedStandardCompare($1.name) == .orderedAscending
                                },
                                phase: .loaded,
                                refreshedAt: Date()
                            )
                        ]
                    )
                ])
                sidebar.expandedDatabases.insert(key)
                // What the sidebar view reads to draw the expanded subtree.
                let rows = sidebar.visibleCollections(for: key)
                XCTAssertEqual(rows.count, 200)
                samples.append(PerfReport.msSince(start))
                PerfSignpost.end("sidebar-expand-apply", applySignpost)
                sidebar.expandedDatabases.remove(key)
            }

            let median = PerfReport.median(samples)
            PerfReport.record(
                budget: "sidebar expand, 200-collection DB, after data arrives",
                value: median,
                unit: "ms",
                limit: 200,
                method: "live kalaki_perf_200 (200 collections). Measured region = applying the "
                    + "listCollections result to WorkspaceSidebarModel + visibleCollections() "
                    + "row derivation, 5 runs, samples \(PerfReport.list(samples)). "
                    + "Server round trip for the same data (listCollections + bounded $collStats "
                    + "fan-out, reported separately because the budget starts after it): "
                    + "\(PerfReport.ms(fetchMS))"
            )
            XCTAssertLessThan(median, 200, "sidebar expand exceeded the 200 ms budget")
        } catch {
            try? await PerfFixtures.dropDatabase(database, session: session)
            await session.disconnect()
            throw error
        }
        try await PerfFixtures.dropDatabase(database, session: session)
        await session.disconnect()
    }

    // MARK: - Palette open (PRD §4 / CMD: < 100 ms)

    /// Opens the palette over an index the size of a large deployment (2 000 namespaces plus
    /// every registered command) and reads the model's own `mach_absolute_time` measurement.
    /// PAL-2: typing narrows the list in under 16 ms per keystroke on a 2 000-entry index.
    ///
    /// The palette self-test also measures this, but it runs on every `swift test` and so judges
    /// the median — a worst-case assertion there failed intermittently on scheduler jitter alone.
    /// The strict per-keystroke ceiling lives here instead, in the heavy tier, which is run
    /// deliberately rather than on every edit.
    @MainActor
    func testPaletteFilterKeystrokeBudget() async throws {
        let harness = PaletteSelfTests.makeHarness()
        defer { Task { await harness.tearDown() } }

        // Populate the *namespace index*, not the model's index seam: `open(context:)` calls
        // `rebuildIndex()`, which rebuilds from the context and discards anything
        // `installIndexForTesting` put there. Installing the fixture the way the app's own data
        // arrives is the only way this measures a full palette rather than an empty one.
        harness.index.installFixture(namespaces: PaletteSelfTests.syntheticEntries(count: 2_000))
        harness.open()
        let palette = harness.model
        XCTAssertGreaterThan(palette.indexedCount, 1_500, "fixture did not reach the model")

        // Warm-up pass: the first filter in a fresh process pays for lazily initialised
        // Foundation string-folding tables, which is a one-off, not the steady state PAL-2 budgets.
        var typed = ""
        for character in "collection_1234_orders" {
            typed.append(character)
            palette.query = typed
        }

        var samples: [Double] = []
        let signpost = PerfSignpost.begin("palette-filter")
        typed = ""
        for character in "collection_1234_orders" {
            typed.append(character)
            palette.query = typed
            samples.append(palette.lastFilterMS)
        }
        while !typed.isEmpty {                       // backspacing re-widens the candidate set
            typed.removeLast()
            palette.query = typed
            samples.append(palette.lastFilterMS)
        }
        PerfSignpost.end("palette-filter", signpost)

        let worst = samples.max() ?? 0
        PerfReport.record(
            budget: "palette filter, per keystroke",
            value: worst,
            unit: "ms",
            limit: 16,
            method: "PaletteModel.query set for every keystroke of `collection_1234_orders` and "
                + "every backspace over a 2 000-entry index (\(samples.count) keystrokes), after a "
                + "warm-up pass; PaletteModel.lastFilterMS. worst reported, "
                + "median \(PerfReport.ms(PerfReport.median(samples)))"
        )
        XCTAssertLessThan(worst, 16, "a keystroke exceeded the 16 ms budget")
    }

    @MainActor
    func testPaletteOpenBudget() async throws {
        let harness = PaletteSelfTests.makeHarness()
        defer { Task { await harness.tearDown() } }

        // See testPaletteFilterKeystrokeBudget: the fixture has to go through the namespace index,
        // because open() rebuilds the model's index from the context every time.
        harness.index.installFixture(namespaces: PaletteSelfTests.syntheticEntries(count: 2_000))
        let palette = harness.model

        var samples: [Double] = []
        for _ in 0 ..< 10 {
            let signpost = PerfSignpost.begin("palette-open")
            harness.open()
            PerfSignpost.end("palette-open", signpost)
            samples.append(palette.lastOpenMS)
        }
        XCTAssertGreaterThan(palette.indexedCount, 1_500, "fixture did not reach the model")

        let median = PerfReport.median(samples)
        PerfReport.record(
            budget: "command palette open",
            value: median,
            unit: "ms",
            limit: 100,
            method: "PaletteModel.open(context:) over a \(palette.indexedCount)-entry index (2 000 "
                + "namespace fixtures plus the real command registry); PaletteModel.lastOpenMS "
                + "(DispatchTime uptime) over 10 opens, samples \(PerfReport.list(samples))"
        )
        XCTAssertLessThan(median, 100, "palette open exceeded the 100 ms budget")
    }

    // MARK: - Polling floor (PRD §4: no polling loop faster than 2 s)

    /// Static audit of every repeating sleep in shipped source. A loop that talks to the server
    /// must not wake more often than every 2 s; a purely local clock (no I/O) is allowed to tick
    /// faster but is listed in the report so the exemption is visible rather than assumed.
    func testNoPollingLoopFasterThanTwoSeconds() throws {
        let loops = try PerfPollAudit.repeatingLoops()
        XCTAssertFalse(loops.isEmpty, "the audit found no loops at all — the scan is broken")

        let unresolved = loops.filter { $0.intervalSeconds < 0 }
        XCTAssertTrue(
            unresolved.isEmpty,
            "the scan could not resolve a sleep interval — it would hide a fast poller: "
                + unresolved.map(\.location).joined(separator: ", ")
        )

        let offenders = loops.filter { $0.touchesServer && $0.intervalSeconds >= 0 && $0.intervalSeconds < 2 }
        let localTicks = loops.filter { !$0.touchesServer && $0.intervalSeconds >= 0 && $0.intervalSeconds < 2 }

        PerfReport.record(
            budget: "polling floor",
            value: loops.filter(\.touchesServer).map(\.intervalSeconds).min() ?? .infinity,
            unit: "s (fastest server-touching loop)",
            limit: .infinity,
            method: "source scan of Sources/KalakiKit for `while !Task.isCancelled` loops "
                + "containing Task.sleep, excluding *SelfTests/*SmokeSteps/*Snapshots. "
                + "server-touching loops: "
                + loops.filter(\.touchesServer)
                    .map { "\($0.location)=\($0.intervalSeconds)s" }
                    .sorted().joined(separator: ", ")
                + " · local-only ticks (no I/O, exempt): "
                + (localTicks.isEmpty
                    ? "none"
                    : localTicks.map { "\($0.location)=\($0.intervalSeconds)s" }
                        .sorted().joined(separator: ", "))
        )
        XCTAssertTrue(
            offenders.isEmpty,
            "server-touching loops faster than 2 s: "
                + offenders.map { "\($0.location) = \($0.intervalSeconds)s" }.joined(separator: ", ")
        )
    }
}

// MARK: - Reporting

/// Prints one machine-greppable line per budget so a run's numbers can be quoted verbatim.
enum PerfReport {

    static func record(budget: String, value: Double, unit: String, limit: Double, method: String) {
        let verdict: String
        if limit.isFinite {
            verdict = value < limit ? "PASS" : "FAIL"
        } else {
            verdict = "INFO"
        }
        let limitText = limit.isFinite ? String(format: "%.1f", limit) : "n/a"
        print("PERF \(verdict) | \(budget) | \(String(format: "%.2f", value)) \(unit) "
            + "| budget \(limitText) | \(method)")
        fflush(stdout)
    }

    static func msSince(_ start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds &- start) / 1_000_000
    }

    static func median(_ samples: [Double]) -> Double {
        guard !samples.isEmpty else { return .infinity }
        let sorted = samples.sorted()
        return sorted[sorted.count / 2]
    }

    static func ms(_ value: Double) -> String { String(format: "%.2f ms", value) }
    static func mb(_ value: Double) -> String { String(format: "%.1f MB", value) }
    static func list(_ samples: [Double]) -> String {
        "[" + samples.map { String(format: "%.2f", $0) }.joined(separator: ", ") + "]"
    }
}

/// `os_signpost` intervals on a dedicated subsystem, so the same test run can be re-taken under
/// Instruments without editing code.
enum PerfSignpost {

    private static let log = OSLog(subsystem: "dev.kalaki.perf", category: .pointsOfInterest)

    static func begin(_ name: StaticString) -> OSSignpostID {
        let id = OSSignpostID(log: log)
        os_signpost(.begin, log: log, name: name, signpostID: id)
        return id
    }

    static func end(_ name: StaticString, _ id: OSSignpostID) {
        os_signpost(.end, log: log, name: name, signpostID: id)
    }
}

// MARK: - Process launch timing

enum PerfProcess {

    struct MissingBinary: Error, CustomStringConvertible {
        let searched: [String]
        var description: String {
            "no built Kalaki binary found; run `swift build` first. Searched: "
                + searched.joined(separator: ", ")
        }
    }

    /// The most recently built `Kalaki` executable. Never invokes SwiftPM — building inside a
    /// measurement would time the compiler, not the app.
    static func builtKalakiBinary() throws -> URL {
        let root = PerfSource.repositoryRoot()
        let candidates = ["release", "debug"].map {
            root.appendingPathComponent(".build/\($0)/Kalaki")
        }
        let existing = candidates.filter { FileManager.default.isExecutableFile(atPath: $0.path) }
        guard !existing.isEmpty else { throw MissingBinary(searched: candidates.map(\.path)) }
        return existing.max {
            (modified($0) ?? .distantPast) < (modified($1) ?? .distantPast)
        } ?? existing[0]
    }

    private static func modified(_ url: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }

    /// Runs `Kalaki --idle-footprint` to completion and returns the megabytes it reported.
    ///
    /// The measurement has to happen inside a process that only ran Kalaki, so the app reports its
    /// own footprint and this just parses the line.
    static func idleFootprintMB(binary: URL) throws -> Double {
        let process = Process()
        process.executableURL = binary
        process.arguments = ["--idle-footprint"]
        process.environment = ProcessInfo.processInfo.environment

        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors

        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let errorData = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let text = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "PerfProcess", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: "--idle-footprint exited \(process.terminationStatus): "
                    + (String(data: errorData, encoding: .utf8) ?? "") + text,
            ])
        }
        guard let line = text.split(separator: "\n").first(where: { $0.hasPrefix("IDLE_FOOTPRINT_MB ") }),
              let value = Double(line.dropFirst("IDLE_FOOTPRINT_MB ".count).trimmingCharacters(in: .whitespaces))
        else {
            throw NSError(domain: "PerfProcess", code: -1, userInfo: [
                NSLocalizedDescriptionKey: "no IDLE_FOOTPRINT_MB line in output: \(text)",
            ])
        }
        return value
    }

    /// Milliseconds from spawn to the first `SMOKE STEP OK` line, which `SmokeRunner` only
    /// prints once a window is on screen.
    static func timeToFirstWindow(binary: URL) throws -> Double {
        let process = Process()
        process.executableURL = binary
        var environment = ProcessInfo.processInfo.environment
        environment["KALAKI_SMOKE"] = "1"
        process.environment = environment

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()

        let start = DispatchTime.now().uptimeNanoseconds
        try process.run()

        var buffer = Data()
        var elapsed: Double?
        let handle = pipe.fileHandleForReading
        while elapsed == nil {
            let chunk = handle.availableData
            if chunk.isEmpty { break }
            buffer.append(chunk)
            if let text = String(data: buffer, encoding: .utf8),
               text.contains("SMOKE STEP OK") || text.contains("SMOKE OK") {
                elapsed = PerfReport.msSince(start)
            }
        }
        process.terminate()
        process.waitUntilExit()
        guard let elapsed else {
            let text = String(data: buffer, encoding: .utf8) ?? ""
            throw NSError(
                domain: "PerfProcess", code: 1,
                userInfo: [NSLocalizedDescriptionKey:
                    "smoke run never reported a window. Output:\n\(text)"]
            )
        }
        return elapsed
    }
}

// MARK: - Polling audit

enum PerfPollAudit {

    struct Loop {
        let location: String
        let intervalSeconds: Double
        /// True when the loop body issues a server call (or calls something that does).
        let touchesServer: Bool
    }

    /// Names of loop-body calls that reach MongoDB. A loop whose body only mutates local state
    /// (a `now = Date()` clock) is not a polling loop in the PRD's sense.
    private static let serverCalls = [
        "session.", "await poll()", "currentOps", "serverStatus", "runCommand",
        "listCollections", "listDatabases", "refresh(", "reload(",
        // MongoSession's own internals reach the wire without going through a `session.` call.
        "Self.execute(", "Self.nextConnection(", "await run(", "try await self.run("
    ]

    /// Scans shipped source for `while !Task.isCancelled { … Task.sleep … }` loops.
    ///
    /// The body is delimited by real brace matching, not a fixed line window: a window that
    /// overruns the closing brace picks up the *next* function's server calls and reports a
    /// local clock as a poller.
    static func repeatingLoops() throws -> [Loop] {
        let sources = PerfSource.shippedSwiftFiles()
        var loops: [Loop] = []

        for url in sources {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            let lines = text.components(separatedBy: .newlines)
            for (index, line) in lines.enumerated() where line.contains("while !Task.isCancelled") {
                let body = loopBody(lines, from: index)
                let bodyText = body.joined(separator: "\n")
                // A sleep call may be wrapped across lines, so the interval is resolved from a
                // whitespace-collapsed form of the whole body rather than a single line.
                let flat = body
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .joined(separator: " ")
                guard let sleepRange = flat.range(of: "Task.sleep(") else { continue }
                let sleepCall = String(flat[sleepRange.lowerBound...].prefix(200))
                let relative = PerfSource.relativePath(url)
                // An unresolved interval must fail loudly: a silently skipped loop is exactly
                // how a fast poller would slip past this audit.
                let seconds = interval(in: sleepCall, source: text) ?? -1
                let touchesServer = serverCalls.contains { bodyText.contains($0) }
                loops.append(
                    Loop(
                        location: "\(relative):\(index + 1)",
                        intervalSeconds: seconds,
                        touchesServer: touchesServer
                    )
                )
            }
        }
        return loops
    }

    /// The lines between the `while` line's opening brace and its matching close.
    private static func loopBody(_ lines: [String], from start: Int) -> [String] {
        var depth = 0
        var opened = false
        var body: [String] = []
        for index in start ..< lines.count {
            let line = lines[index]
            body.append(line)
            for character in line {
                if character == "{" { depth += 1; opened = true }
                if character == "}" { depth -= 1 }
            }
            if opened, depth <= 0 { return body }
        }
        return body
    }

    /// Resolves the sleep argument to seconds.
    ///
    /// Two forms appear in this codebase and they must not be confused:
    /// * a literal, `Task.sleep(nanoseconds: 900_000_000)`;
    /// * a scaled constant, `UInt64(pollInterval * 1_000_000_000)` — here the `1_000_000_000`
    ///   is the *unit*, not the interval, so the identifier being scaled is what matters.
    private static func interval(in line: String, source: String) -> Double? {
        if let scaled = scaledIdentifier(in: line) {
            if let value = declaredValue(of: scaled, in: source) { return value }
            // Intervals that come from the shared polling floor rather than a local constant:
            // `pollInterval` is injected at init and clamped to it, `minimumInterval` is it.
            if scaled == "minimumInterval" || line.contains("pollInterval") {
                return MonitoringPolling.minimumInterval
            }
            return nil
        }
        if let literal = firstNanosecondLiteral(in: line) { return literal / 1_000_000_000 }
        return nil
    }

    /// The identifier multiplied by `1_000_000_000` on a sleep line, if any.
    private static func scaledIdentifier(in line: String) -> String? {
        let unit = "* 1_000_000_000"
        guard let range = line.range(of: unit) else { return nil }
        let prefix = line[line.startIndex ..< range.lowerBound]
        let token = prefix
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "_" })
            .last
            .map(String.init)
        guard let token, token.first?.isLetter == true else { return nil }
        return token
    }

    private static func firstNanosecondLiteral(in line: String) -> Double? {
        var digits = ""
        var found: Double?
        for character in line {
            if character.isNumber { digits.append(character) }
            else if character == "_" { continue }
            else {
                if digits.count >= 6, let value = Double(digits) { found = found ?? value }
                digits = ""
            }
        }
        if digits.count >= 6, let value = Double(digits) { found = found ?? value }
        return found
    }

    /// Value of `static let <name>[: Type] = <number>` in the same file.
    private static func declaredValue(of name: String, in source: String) -> Double? {
        for line in source.components(separatedBy: .newlines)
        where line.contains("let \(name)") && line.contains("=") {
            let tail = line.components(separatedBy: "=").dropFirst().joined(separator: "=")
            let cleaned = tail.filter { $0.isNumber || $0 == "." }
            if let value = Double(cleaned) { return value }
        }
        return nil
    }
}

// MARK: - Source helpers

enum PerfSource {

    /// Repo root, derived from this file's own path (`#filePath` survives any cwd).
    static func repositoryRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // KalakiKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    static func relativePath(_ url: URL) -> String {
        let root = repositoryRoot().standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path.hasPrefix(root) ? String(path.dropFirst(root.count + 1)) : path
    }

    /// Every shipped `.swift` file under `Sources/KalakiKit`, excluding the verification harnesses
    /// (self-tests, smoke steps, snapshots, fixtures) — those are not shipped behaviour.
    static func shippedSwiftFiles() -> [URL] {
        let root = repositoryRoot().appendingPathComponent("Sources/KalakiKit")
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: nil
        ) else { return [] }
        let harnessSuffixes = ["SelfTests.swift", "SmokeSteps.swift", "Snapshots.swift", "Fixtures.swift"]
        return walker.compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" }
            .filter { url in !harnessSuffixes.contains { url.lastPathComponent.hasSuffix($0) } }
            .sorted { $0.path < $1.path }
    }
}

// MARK: - Fixtures (live data only — no mocks)

enum PerfFixtures {

    static func profile(name: String, database: String) -> ConnectionProfile {
        var profile = ConnectionProfile(
            name: name,
            environment: .dev,
            uriString: DevServers.standalone(database: database)
        )
        profile.advanced.connectTimeoutMS = 8_000
        profile.advanced.socketTimeoutMS = 60_000
        return profile
    }

    @MainActor
    static func profilesStore(seed: ConnectionProfile) -> ProfilesStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-perf-\(UUID().uuidString)", isDirectory: true)
        let store = ProfilesStore(
            directory: directory,
            fileName: "connections.json",
            purgesKeychainOnRemove: false
        )
        store.upsert(seed)
        return store
    }

    @MainActor
    static func layoutStore() -> TableLayoutStore {
        TableLayoutStore(
            defaults: UserDefaults(suiteName: "dev.kalaki.perf.layout.\(UUID().uuidString)") ?? .standard
        )
    }

    @MainActor
    static func documentsModel(
        profile: ConnectionProfile,
        session: MongoSession,
        database: String,
        collection: String
    ) -> DocumentsModel {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-perf-docs-\(UUID().uuidString)", isDirectory: true)
        let suiteName = "dev.kalaki.perf.\(UUID().uuidString)"
        let settings = SettingsStore(defaults: UserDefaults(suiteName: suiteName) ?? .standard)
        let history = HistoryStore(
            directory: directory,
            fileName: "history.json",
            retentionLimit: { [weak settings] in settings?.historyRetention.limit }
        )
        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600
        return DocumentsModel(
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
    }

    /// 200 real collections in a scratch database, created concurrently so the fixture itself
    /// does not dominate the test's wall clock.
    static func makeCollections(count: Int, in database: String, session: MongoSession) async throws {
        try? await dropDatabase(database, session: session)
        try await withThrowingTaskGroup(of: Void.self) { group in
            var launched = 0
            var index = 0
            func addNext() {
                guard index < count else { return }
                let name = String(format: "perf_%03d", index)
                index += 1
                launched += 1
                group.addTask {
                    try await session.createCollection(db: database, name: name)
                }
            }
            for _ in 0 ..< 12 { addNext() }
            while try await group.next() != nil {
                launched -= 1
                addNext()
            }
        }
    }

    /// A full page of very wide documents in a scratch database — the worst case the table has
    /// to draw. Mixed BSON types so cell formatting is exercised, not just string copying.
    static func makeWidePage(
        documents: Int,
        fields: Int,
        database: String,
        collection: String,
        session: MongoSession
    ) async throws {
        try? await dropDatabase(database, session: session)
        try await session.createCollection(db: database, name: collection)
        var batch: [BSONDocument] = []
        for row in 0 ..< documents {
            var document: BSONDocument = [:]
            for field in 0 ..< fields {
                let key = String(format: "field_%03d", field)
                switch field % 5 {
                case 0: document[key] = "value \(row)-\(field) with enough text to need truncation"
                case 1: document[key] = row * field
                case 2: document[key] = Double(row) + Double(field) / 7
                case 3: document[key] = Date(timeIntervalSince1970: Double(1_700_000_000 + row * 60))
                default: document[key] = (row + field) % 2 == 0
                }
            }
            batch.append(document)
        }
        _ = try await session.insert(db: database, coll: collection, documents: batch)
    }

    static func dropDatabase(_ database: String, session: MongoSession) async throws {
        try await session.dropDatabase(name: database)
    }

    /// Namespace rows shaped exactly like the ones `PaletteNamespaceIndex` builds from a live
    /// server, at the scale of a large deployment.
    static func namespaceEntries(count: Int) -> [PaletteEntry] {
        let connectionID = UUID()
        return (0 ..< count).map { index in
            let database = "db\(index % 40)"
            let collection = "collection_\(index)"
            let title = "\(database).\(collection)"
            return PaletteEntry(
                id: "ns:\(title)",
                section: .collections,
                title: title,
                detail: "\(index * 37) docs",
                symbol: "tablecells",
                accessibilityLabel: "Open \(title)",
                payload: .collection(
                    TabTarget(connectionID: connectionID, database: database, collection: collection),
                    isView: false
                )
            )
        }
    }
}

// MARK: - Waiting

enum PerfWait {

    @MainActor
    static func until(
        _ label: String,
        seconds: Double,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        throw NSError(
            domain: "PerfWait", code: 1,
            userInfo: [NSLocalizedDescriptionKey: "timed out waiting for \(label)"]
        )
    }
}
