import XCTest

@testable import KalakiKit

/// Unit coverage for the ⌘K palette (T27 / PAL-1): the matcher, the ranking, the MRU file, the
/// command registry and the keyboard ring.
///
///     swift test --filter Palette
///
/// Everything here is deterministic and offline; the live-server half lives in
/// `PaletteSelfTests` (`swift run Kalaki --selftest palette`).
final class PaletteTests: XCTestCase {

    // MARK: - Helpers

    private func temporaryDirectory(_ name: String = #function) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-palette-tests-\(name)-\(UUID().uuidString)", isDirectory: true)
        return url
    }

    @MainActor
    private func entry(
        database: String,
        collection name: String,
        docs: Int64 = 100,
        kind: CollectionInfo.Kind = .collection,
        connectionID: UUID = UUID(uuidString: "AAAAAAAA-0000-4000-8000-000000000001") ?? UUID()
    ) -> PaletteEntry {
        PaletteNamespaceIndex.collectionEntry(
            connectionID: connectionID,
            connectionName: "dev",
            info: CollectionInfo(
                name: name,
                database: database,
                kind: kind,
                stats: kind == .view ? nil : CollectionStats(
                    documentCount: docs,
                    averageObjectSize: 100,
                    dataSize: 1_000,
                    storageSize: 1_000,
                    indexCount: 1,
                    totalIndexSize: 100
                )
            ),
            showsConnectionName: false
        )
    }

    @MainActor
    private func commandEntry(id: String, title: String, priority: Int = 0) -> PaletteEntry {
        PaletteEntry(
            id: "cmd:" + id,
            section: .commands,
            title: title,
            symbol: "chevron.right",
            bias: priority,
            payload: .command(
                PaletteCommand(id: id, title: title, priority: priority, run: { _ in })
            )
        )
    }

    @MainActor
    private func model(mruDirectory: URL? = nil) -> PaletteModel {
        PaletteModel(
            namespaceIndex: PaletteNamespaceIndex(),
            mru: PaletteMRUStore(
                directory: mruDirectory ?? temporaryDirectory("model"),
                fileName: "palette-mru.json"
            )
        )
    }

    // MARK: - Fuzzy matcher

    func testMatchesSubsequenceAndRejectsMisses() {
        XCTAssertNotNil(PaletteFuzzy.match("ord", in: "shop.orders"))
        XCTAssertNotNil(PaletteFuzzy.match("sord", in: "shop.orders"), "scattered subsequence still matches")
        XCTAssertNil(PaletteFuzzy.match("zzz", in: "shop.orders"))
        XCTAssertNil(
            PaletteFuzzy.match("orders_and_more", in: "shop.orders"),
            "a needle longer than the haystack cannot match"
        )
    }

    func testEmptyNeedleMatchesEverythingWithoutHighlight() {
        let match = PaletteFuzzy.match("", in: "shop.orders")
        XCTAssertEqual(match?.indices, [])
        XCTAssertEqual(match?.score, 0)
    }

    func testHighlightIndicesPointAtTheMatchedCharacters() throws {
        let match = try XCTUnwrap(PaletteFuzzy.match("ord", in: "shop.orders"))
        XCTAssertEqual(match.indices, [5, 6, 7])

        let title = "shop.orders"
        let scalars = Array(title.unicodeScalars)
        let highlighted = String(String.UnicodeScalarView(match.indices.map { scalars[$0] }))
        XCTAssertEqual(highlighted, "ord")
    }

    func testMatchingIsCaseAndDiacriticInsensitive() {
        XCTAssertNotNil(PaletteFuzzy.match("ORD", in: "shop.Orders"))
        XCTAssertNotNil(PaletteFuzzy.match("sorensen", in: "Sørensen"))
    }

    func testLastComponentPrefixOutscoresAMidwordMatch() throws {
        let onLastComponent = try XCTUnwrap(PaletteFuzzy.match("ord", in: "shop.orders"))
        let midWord = try XCTUnwrap(PaletteFuzzy.match("ord", in: "shop.recorded_events"))
        XCTAssertGreaterThan(onLastComponent.score, midWord.score)
    }

    func testContiguousMatchOutscoresAScatteredOne() throws {
        let contiguous = try XCTUnwrap(PaletteFuzzy.match("ord", in: "zz.orders"))
        let scattered = try XCTUnwrap(PaletteFuzzy.match("ord", in: "zz.oxxrxxd"))
        XCTAssertGreaterThan(contiguous.score, scattered.score)
    }

    func testTokenizerReportsIndexAlignmentAndWordStarts() {
        let tokens = PaletteFuzzy.tokenize("shop.order_events")
        XCTAssertTrue(tokens.isIndexAligned)
        XCTAssertEqual(tokens.count, 17)
        XCTAssertEqual(tokens.lastComponentStart, 5)
        XCTAssertTrue(tokens.wordStarts.contains(0))
        XCTAssertTrue(tokens.wordStarts.contains(5), "after the dot")
        XCTAssertTrue(tokens.wordStarts.contains(11), "after the underscore")
    }

    // MARK: - Ranking

    @MainActor
    func testOrdRanksShopOrdersFirstLikeDesign1c() {
        let palette = model()
        palette.installIndexForTesting([
            entry(database: "analytics", collection: "orders_daily", kind: .view),
            entry(database: "shop", collection: "order_events", docs: 3_400_000),
            entry(database: "shop", collection: "orders", docs: 1_248_003),
        ])
        palette.query = "ord"

        let titles = palette.flatResults.map(\.entry.title)
        XCTAssertEqual(titles.first, "shop.orders")
        XCTAssertEqual(
            titles,
            ["shop.orders", "shop.order_events", "analytics.orders_daily"],
            "design 1c's exact result order"
        )
    }

    /// Design 1c's COMMANDS group: the primary namespace action leads, `Export …` follows.
    @MainActor
    func testDeclaredPriorityOrdersTheCommandsSectionLikeDesign1c() {
        let palette = model()
        palette.installIndexForTesting([
            commandEntry(id: "x.export", title: "Export orders…"),
            commandEntry(id: "palette.openInNewTab", title: "Open orders in new tab", priority: 30),
        ])
        palette.query = "ord"

        XCTAssertEqual(
            palette.flatResults.map(\.entry.title),
            ["Open orders in new tab", "Export orders…"]
        )
    }

    /// A command's declared priority must not lift COMMANDS above CONNECTIONS: it is an
    /// intra-section nudge only.
    @MainActor
    func testCommandPriorityDoesNotReorderSections() {
        var profile = ConnectionProfile(name: "local-dev", uriString: DevServers.standalone)
        profile.isReadOnly = false
        let palette = model()
        palette.installIndexForTesting([
            commandEntry(id: "palette.openInNewTab", title: "Open orders in new tab", priority: 30),
            PaletteNamespaceIndex.connectionEntry(profile: profile, state: .connected),
        ])

        XCTAssertEqual(
            palette.groups.map(\.section),
            [.connections, .commands],
            "with nothing typed the declared section order holds"
        )
    }

    @MainActor
    func testSectionsAreCappedAtSixRows() {
        let palette = model()
        let entries = (0..<20).map { entry(database: "shop", collection: "orders_\($0)") }
        palette.installIndexForTesting(entries)
        palette.query = "ord"

        let collections = palette.groups.first { $0.section == .collections }
        XCTAssertEqual(collections?.results.count, PaletteTheme.sectionLimit)
        XCTAssertEqual(palette.flatResults.count, PaletteTheme.sectionLimit)
    }

    @MainActor
    func testSectionsAreOrderedByRelevance() {
        let palette = model()
        palette.installIndexForTesting([
            entry(database: "shop", collection: "orders"),
            commandEntry(id: "x.export", title: "Export orders…"),
        ])

        palette.query = "ord"
        XCTAssertEqual(palette.groups.first?.section, .collections, "a namespace query leads with COLLECTIONS")

        palette.query = "export"
        XCTAssertEqual(palette.groups.first?.section, .commands, "a command query leads with COMMANDS")
    }

    @MainActor
    func testNoQueryKeepsEverythingIndexedAndSelectsTheFirstRow() {
        let palette = model()
        palette.installIndexForTesting([
            entry(database: "shop", collection: "orders"),
            commandEntry(id: "x.settings", title: "Settings…"),
        ])
        XCTAssertEqual(palette.flatResults.count, 2)
        XCTAssertNotNil(palette.selectedID)
        XCTAssertEqual(palette.selectedID, palette.flatResults.first?.id)
    }

    // MARK: - MRU

    @MainActor
    func testMRUSurvivesAStoreRebuiltFromDisk() {
        let directory = temporaryDirectory("mru-persist")
        defer { try? FileManager.default.removeItem(at: directory) }

        let first = PaletteMRUStore(directory: directory, fileName: "palette-mru.json")
        XCTAssertTrue(first.isEmpty)
        first.record("ns:a:shop.orders")
        first.record("ns:a:shop.customers")

        let second = PaletteMRUStore(directory: directory, fileName: "palette-mru.json")
        XCTAssertEqual(second.recents.first, "ns:a:shop.customers", "most recent first")
        XCTAssertGreaterThan(
            second.bonus(for: "ns:a:shop.customers"),
            second.bonus(for: "ns:a:shop.orders")
        )
        XCTAssertEqual(second.bonus(for: "ns:a:never-used"), 0)
    }

    @MainActor
    func testMRUIsCappedAndDropsTheOldest() {
        let directory = temporaryDirectory("mru-cap")
        defer { try? FileManager.default.removeItem(at: directory) }

        let store = PaletteMRUStore(directory: directory, fileName: "palette-mru.json")
        for index in 0...(PaletteMRUStore.capacity + 10) {
            store.record("id-\(index)")
        }
        XCTAssertEqual(store.recents.count, PaletteMRUStore.capacity)
        XCTAssertEqual(store.bonus(for: "id-0"), 0, "the oldest entry fell out of the window")
        XCTAssertEqual(store.recents.first, "id-\(PaletteMRUStore.capacity + 10)")
    }

    @MainActor
    func testMRUReordersResults() {
        let directory = temporaryDirectory("mru-reorder")
        defer { try? FileManager.default.removeItem(at: directory) }

        let orders = entry(database: "shop", collection: "orders")
        let events = entry(database: "shop", collection: "order_events")

        let store = PaletteMRUStore(directory: directory, fileName: "palette-mru.json")
        let before = PaletteModel(namespaceIndex: PaletteNamespaceIndex(), mru: store)
        before.installIndexForTesting([orders, events])
        before.query = "ord"
        XCTAssertEqual(before.flatResults.first?.entry.title, "shop.orders")

        store.record(events.id)
        let after = PaletteModel(namespaceIndex: PaletteNamespaceIndex(), mru: store)
        after.installIndexForTesting([orders, events])
        after.query = "ord"
        XCTAssertEqual(after.flatResults.first?.entry.title, "shop.order_events")
    }

    @MainActor
    func testCorruptMRUFileStartsEmptyAndReportsWhy() throws {
        let directory = temporaryDirectory("mru-corrupt")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appendingPathComponent("palette-mru.json"))

        let store = PaletteMRUStore(directory: directory, fileName: "palette-mru.json")
        XCTAssertTrue(store.isEmpty)
        XCTAssertNotNil(store.lastError, "a corrupt file is reported, never swallowed")
    }

    // MARK: - Keyboard ring

    @MainActor
    func testSelectionWrapsInBothDirections() {
        let palette = model()
        palette.installIndexForTesting([
            entry(database: "shop", collection: "orders"),
            entry(database: "shop", collection: "order_events"),
            commandEntry(id: "x.open", title: "Open orders in new tab"),
        ])
        palette.query = "ord"

        let flat = palette.flatResults
        XCTAssertEqual(flat.count, 3)
        XCTAssertEqual(palette.selectedID, flat[0].id)

        palette.handleKey(keyCode: 125, modifiers: 0)
        XCTAssertEqual(palette.selectedID, flat[1].id)
        palette.handleKey(keyCode: 125, modifiers: 0)
        palette.handleKey(keyCode: 125, modifiers: 0)
        XCTAssertEqual(palette.selectedID, flat[0].id, "↓ wraps past the last row")

        palette.handleKey(keyCode: 126, modifiers: 0)
        XCTAssertEqual(palette.selectedID, flat[2].id, "↑ wraps past the first row")
    }

    @MainActor
    func testEscapeAsksTheHostToClose() {
        let palette = model()
        palette.installIndexForTesting([entry(database: "shop", collection: "orders")])
        var closed = false
        palette.requestClose = { closed = true }

        XCTAssertTrue(palette.handleKey(keyCode: 53, modifiers: 0))
        XCTAssertTrue(closed)
    }

    @MainActor
    func testUnhandledKeysFallThroughToTheTextField() {
        let palette = model()
        palette.installIndexForTesting([entry(database: "shop", collection: "orders")])
        // 'a' — must not be swallowed, or the search field could never be typed into.
        XCTAssertFalse(palette.handleKey(keyCode: 0, modifiers: 0))
    }

    @MainActor
    func testReturnRunsACommandAndRecordsIt() {
        let directory = temporaryDirectory("activate")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = PaletteMRUStore(directory: directory, fileName: "palette-mru.json")
        let palette = PaletteModel(namespaceIndex: PaletteNamespaceIndex(), mru: store)

        var ran = 0
        let command = PaletteCommand(id: "test.run", title: "Run the thing", run: { _ in ran += 1 })
        let entry = PaletteEntry(
            id: "cmd:test.run",
            section: .commands,
            title: "Run the thing",
            symbol: "chevron.right",
            payload: .command(command)
        )
        palette.installIndexForTesting([entry])

        var closed = false
        palette.requestClose = { closed = true }
        palette.handleKey(keyCode: 36, modifiers: 0)

        XCTAssertEqual(ran, 1)
        XCTAssertTrue(closed, "a completed command dismisses the palette")
        XCTAssertGreaterThan(store.bonus(for: "cmd:test.run"), 0)
    }

    // MARK: - Command registry

    @MainActor
    func testRegistryReplacesByIDAndKeepsOrder() {
        PaletteCommandRegistry.reset()
        defer { PaletteCommandRegistry.reset() }

        PaletteCommandRegistry.register(PaletteCommand(id: "a", title: "A", run: { _ in }))
        PaletteCommandRegistry.register(PaletteCommand(id: "b", title: "B", run: { _ in }))
        PaletteCommandRegistry.register(PaletteCommand(id: "a", title: "A prime", run: { _ in }))

        XCTAssertEqual(PaletteCommandRegistry.all.count, 2)
        XCTAssertEqual(PaletteCommandRegistry.all.map(\.id), ["a", "b"])
        XCTAssertEqual(PaletteCommandRegistry.all.first?.title(PaletteContext()), "A prime")
    }

    @MainActor
    func testAvailabilityPredicateAndReadOnlySuppression() {
        PaletteCommandRegistry.reset()
        defer { PaletteCommandRegistry.reset() }

        let store = ProfilesStore(
            directory: temporaryDirectory("ro-profiles"),
            fileName: "connections.json",
            purgesKeychainOnRemove: false
        )
        var readOnly = ConnectionProfile(name: "reader", uriString: DevServers.standalone)
        readOnly.isReadOnly = true
        store.upsert(readOnly)

        PaletteCommandRegistry.register(
            PaletteCommand(id: "safe", title: "Safe", run: { _ in })
        )
        PaletteCommandRegistry.register(
            PaletteCommand(id: "drop", title: "Drop…", isDestructive: true, run: { _ in })
        )
        PaletteCommandRegistry.register(
            PaletteCommand(
                id: "needs-namespace",
                title: "Needs a namespace",
                isAvailable: { $0.collection != nil },
                run: { _ in }
            )
        )

        var context = PaletteContext()
        context.profiles = store
        context.connectionID = readOnly.id
        XCTAssertTrue(context.isReadOnly)

        let ids = PaletteCommandRegistry.available(in: context).map(\.id)
        XCTAssertEqual(ids, ["safe"], "destructive and namespace-scoped commands drop out")

        context.database = "shop"
        context.collection = "orders"
        XCTAssertEqual(
            PaletteCommandRegistry.available(in: context).map(\.id),
            ["safe", "needs-namespace"]
        )
    }

    @MainActor
    func testAppCommandWrapperFollowsTheActionRegistry() {
        let actions = AppActions()
        var context = PaletteContext()
        context.actions = actions

        let command = PaletteCommand(command: .refresh, symbol: "arrow.clockwise")
        XCTAssertFalse(command.isAvailable(context), "an unregistered command is not offered")
        XCTAssertEqual(command.shortcutHint, Shortcuts.display(for: .refresh))
        XCTAssertEqual(command.title(context), AppCommand.refresh.title)

        var ran = 0
        actions.register(.refresh) { ran += 1 }
        XCTAssertTrue(command.isAvailable(context))
        command.run(context)
        XCTAssertEqual(ran, 1)
    }

    @MainActor
    func testShippedCommandHintsNameRealShortcuts() {
        PaletteDefaultCommands.install()
        for command in PaletteCommandRegistry.all {
            guard let hint = command.shortcutHint else { continue }
            XCTAssertTrue(
                Shortcuts.all.contains { $0.display == hint },
                "\(command.id) advertises \(hint), which no registered shortcut binds"
            )
        }
    }

    // MARK: - Entries

    @MainActor
    func testCollectionEntryCarriesLiveCountsAndBadges() {
        let collection = entry(database: "shop", collection: "orders", docs: 1_248_003)
        XCTAssertEqual(collection.title, "shop.orders")
        XCTAssertEqual(collection.detail, "1.2M docs")
        XCTAssertTrue(collection.badges.isEmpty)
        XCTAssertEqual(collection.section, .collections)

        let view = entry(database: "analytics", collection: "orders_daily", kind: .view)
        XCTAssertEqual(view.badges, [.view])
        XCTAssertNil(view.detail, "a view has no document count to show")
    }

    @MainActor
    func testConnectionEntryCarriesEnvironmentAndReadOnlyBadges() {
        var profile = ConnectionProfile(
            name: "prod-atlas",
            environment: .prod,
            uriString: "mongodb://user:secret@example.com:27017"
        )
        profile.isReadOnly = true

        let row = PaletteNamespaceIndex.connectionEntry(profile: profile, state: .disconnected)
        XCTAssertEqual(row.section, .connections)
        XCTAssertEqual(row.badges, [.environment(.prod), .readOnly])
        XCTAssertFalse(row.detail?.contains("secret") ?? true, "the row never shows a password")
    }

    @MainActor
    func testEntryIDsAreStableAcrossRebuilds() {
        let id = UUID()
        let first = entry(database: "shop", collection: "orders", connectionID: id)
        let second = entry(database: "shop", collection: "orders", connectionID: id)
        XCTAssertEqual(first.id, second.id, "MRU keys must survive an index refresh")
    }

    // MARK: - Performance budgets (T27 acceptance)

    @MainActor
    func testFilteringTwoThousandEntriesStaysUnderSixteenMilliseconds() {
        let palette = model()
        let entries = (0..<2_000).map { index in
            entry(database: "db\(index % 6)", collection: "collection_\(index)_orders")
        }
        palette.installIndexForTesting(entries)
        XCTAssertEqual(palette.indexedCount, 2_000)

        var worst: Double = 0
        var typed = ""
        for character in "collection_1234_orders" {
            typed.append(character)
            palette.query = typed
            worst = max(worst, palette.lastFilterMS)
        }
        XCTAssertLessThan(worst, 16, "worst keystroke was \(worst) ms on a 2 000-entry index")
    }

    @MainActor
    func testTokenizingTwoThousandEntriesStaysUnderTheOpenBudget() {
        let start = DispatchTime.now().uptimeNanoseconds
        let entries = (0..<2_000).map { index in
            entry(database: "db\(index % 6)", collection: "collection_\(index)_orders")
        }
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
        XCTAssertEqual(entries.count, 2_000)
        XCTAssertLessThan(
            elapsed,
            100,
            "index construction (the slowest half of opening) took \(elapsed) ms"
        )
    }

    // MARK: - Theme conformance to design 1c

    func testOverlayMetricsMatchTheDesign() {
        XCTAssertEqual(PaletteTheme.cardWidth, 560)
        XCTAssertEqual(PaletteTheme.cardTopInset, 110)
        XCTAssertEqual(Theme.radiusPalette, 12)
        XCTAssertEqual(PaletteTheme.sectionLimit, 6)
    }

    func testSectionTitlesMatchTheDesign() {
        XCTAssertEqual(PaletteSection.collections.title, "COLLECTIONS")
        XCTAssertEqual(PaletteSection.databases.title, "DATABASES")
        XCTAssertEqual(PaletteSection.connections.title, "CONNECTIONS")
        XCTAssertEqual(PaletteSection.commands.title, "COMMANDS")
    }

    // MARK: - Harness runners
    //
    // `Support/Registry.swift` is integrator-owned (ORCHESTRATION §4), so until
    // `+ PaletteSelfTests.cases` / `+ PaletteSnapshots.cases` land there,
    // `swift run Kalaki --selftest palette` has nothing to run. These two tests execute exactly
    // the same case lists through exactly the same runners, so the verification is real now and
    // stays real after the integrator wires them up.

    @MainActor
    func testPaletteSelfTestsPassAgainstTheLiveServer() async throws {
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            PaletteSelfTests.cases,
            area: PaletteSelfTests.area,
            emit: { line in lines.append(line) }
        )
        for line in lines { print(line) }
        XCTAssertEqual(report.total, PaletteSelfTests.cases.count)
        XCTAssertTrue(report.allPassed, "self-test failures:\n" + lines.joined(separator: "\n"))
    }

    @MainActor
    func testEveryPaletteSnapshotRenders() throws {
        SnapshotRunner.prepareHeadlessAppKit()
        let directory = URL(fileURLWithPath: ".artifacts/snapshots", isDirectory: true)

        XCTAssertFalse(PaletteSnapshots.cases.isEmpty)
        for snapshot in PaletteSnapshots.cases {
            let url = try SnapshotRunner.write(snapshot, to: directory)
            let pixels = try SnapshotRunner.inspect(imageData: try Data(contentsOf: url))
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name).png rendered blank")
            print("rendered \(url.path) (\(pixels.width)×\(pixels.height), \(pixels.distinctColors) colours)")
        }
    }
}
