import AppKit
import Foundation
import MongoKitten

/// End-to-end self-tests for the JSON and tree result views, run through the real models against
/// the live dev server.
///
///     swift run Kalaki --selftest json-tree
///
/// Registration: the integrator adds `+ JSONTreeSelfTests.cases` to `Registry.selfTests`.
///
/// Every case drives ``DocumentsModel``, ``DocumentJSONModel`` and ``DocumentTreeModel`` exactly
/// as the views do, against the seeded `playground` collections — `mixed_types` for BSON type
/// coverage, `deep_nesting` for 40-level keyboard navigation, `wide_docs` for the tree's batched
/// child materialisation and `monster` for the VIEW-6 chunk gate. Nothing is stubbed and nothing
/// is mutated.
enum JSONTreeSelfTests {

    static let area = "json-tree"

    // MARK: - Harness

    @MainActor
    struct Harness {
        let model: DocumentsModel
        let json: DocumentJSONModel
        let tree: DocumentTreeModel
        let session: MongoSession
        let settings: SettingsStore
        let toasts: ToastCenter
        let profile: ConnectionProfile
        let directory: URL
        let suiteName: String

        func tearDown() async {
            model.stop()
            json.stop()
            await session.disconnect()
            UserDefaults.standard.removeSuite(named: suiteName)
            try? FileManager.default.removeItem(at: directory)
        }
    }

    @MainActor
    static func makeHarness(
        database: String = DevServers.Seeded.playground,
        collection: String,
        readOnly: Bool = false,
        configure: (SettingsStore) -> Void = { _ in }
    ) throws -> Harness {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-t16-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let suiteName = "kalaki.t16.\(UUID().uuidString)"
        let defaults = try expectUnwrap(UserDefaults(suiteName: suiteName), "isolated defaults")
        let settings = SettingsStore(defaults: defaults)
        configure(settings)

        let history = HistoryStore(directory: directory, fileName: "history.json")
        let toasts = ToastCenter()
        toasts.autoDismissSeconds = 3_600

        var profile = ConnectionProfile(
            name: "t16-dev",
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
        return Harness(
            model: model,
            json: DocumentJSONModel(settings: settings),
            tree: DocumentTreeModel(settings: settings, toasts: toasts),
            session: session,
            settings: settings,
            toasts: toasts,
            profile: profile,
            directory: directory,
            suiteName: suiteName
        )
    }

    /// Runs the tab's query and waits for the page, then syncs both result models — the exact
    /// sequence `onAppear` + `onChange` performs in the views.
    @MainActor
    static func load(_ harness: Harness) async throws {
        harness.model.start()
        try await DocumentsSelfTests.waitForLoad(harness.model)
        harness.json.sync(with: harness.model)
        harness.tree.sync(with: harness.model)
    }

    /// All rendered token text of one block, joined — what the user can read on screen.
    @MainActor
    static func text(of block: JSONBlock, in json: DocumentJSONModel) -> String {
        json.lines(for: block.key).lines.map(\.text).joined(separator: "\n")
    }

    @MainActor
    static func tokens(of block: JSONBlock, in json: DocumentJSONModel) -> [JSONToken] {
        json.lines(for: block.key).lines.flatMap { $0.segments.flatMap(\.tokens) }
    }

    static var cases: [SelfTestCase] {
        jsonCases + findCases + treeCases + wiringCases
    }

    // MARK: - JSON view (VIEW-3, VIEW-5, VIEW-6)

    private static var jsonCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "json-renders-every-live-bson-type") {
                let harness = try makeHarness(collection: "mixed_types")
                defer { Task { await harness.tearDown() } }
                try await load(harness)

                let blocks = harness.json.blocks
                try expectEqual(blocks.count, 6, "playground.mixed_types page size")
                let block = try expectUnwrap(
                    blocks.first { ($0.document["_id"] as? String) == "all-types" },
                    "the all-types document"
                )
                let body = text(of: block, in: harness.json)

                for expected in [
                    "ObjectId(\"", "ISODate(\"", "NumberDecimal(\"", "BinData(",
                    "Timestamp(", "Code(", "MinKey", "MaxKey", "/^sample.*$/i",
                    "\"hello\"", "true", "null",
                ] {
                    try expect(body.contains(expected), "JSON body is missing \(expected):\n\(body)")
                }
                try expect(
                    body.contains("NumberDecimal(\"1234.56789012345678901234\")"),
                    "decimal128 came back exact, not as the driver stub:\n\(body)"
                )

                // The colours are what VIEW-3 actually specifies, so assert the token styles.
                let tokens = tokens(of: block, in: harness.json)
                func style(ofTokenStartingWith prefix: String) throws -> JSONTokenStyle {
                    let token = try expectUnwrap(
                        tokens.first { $0.text.hasPrefix(prefix) },
                        "a token starting with \(prefix)"
                    )
                    return token.style
                }
                try expectEqual(try style(ofTokenStartingWith: "ObjectId("), .value(.objectId), "ObjectId colour")
                try expectEqual(try style(ofTokenStartingWith: "\"hello\""), .value(.string), "string colour")
                try expectEqual(try style(ofTokenStartingWith: "ISODate("), .value(.date), "date colour")
                try expectEqual(try style(ofTokenStartingWith: "true"), .value(.boolean), "boolean colour")
                try expectEqual(try style(ofTokenStartingWith: "null"), .value(.null), "null colour")
                try expectEqual(try style(ofTokenStartingWith: "3.14159"), .value(.number), "double colour")
                try expectEqual(try style(ofTokenStartingWith: "\"_id\""), .key, "key colour")
                try expectEqual(try style(ofTokenStartingWith: "{"), .punctuation, "punctuation colour")

                try expect(!harness.json.isGated(block.key), "a small document is not behind the chunk gate")
            },

            SelfTestCase.mainActor(area: area, name: "json-monster-document-stays-behind-the-chunk-gate") {
                let harness = try makeHarness(collection: "monster")
                defer { Task { await harness.tearDown() } }

                let started = Date()
                try await load(harness)
                let syncSeconds = Date().timeIntervalSince(started)

                let block = try expectUnwrap(harness.json.blocks.first, "the monster document")
                try expect(
                    block.byteCount > 4_000_000,
                    "playground.monster is ~5 MB, measured \(block.byteCount) bytes"
                )
                try expect(
                    syncSeconds < 3,
                    "loading + previewing the 5 MB document took \(String(format: "%.2f", syncSeconds)) s"
                )

                let preview = harness.json.lines(for: block.key)
                try expect(preview.isTruncated, "the preview stopped early")
                try expect(
                    preview.characterCount <= JSONSyntaxRenderer.previewCharacterBudget + 4_096,
                    "the preview respected its budget, emitted \(preview.characterCount) characters"
                )
                try expect(
                    preview.renderMS < 250,
                    "previewing cost \(Int(preview.renderMS)) ms — the UI would stutter"
                )
                try expect(harness.json.isGated(block.key), "VIEW-6 gate is up")
                try expect(
                    block.byteText.hasSuffix(" MB"),
                    "the gate quotes a megabyte size, got \(block.byteText)"
                )

                // "Show full document" renders off the main actor and then replaces the preview.
                harness.json.showFullDocument(block)
                try expect(harness.json.isRendering(block.key), "the full render started in the background")
                try await DocumentsSelfTests.wait("the full render", seconds: 60) {
                    !harness.json.isRendering(block.key)
                }
                let full = harness.json.lines(for: block.key)
                try expect(!full.isTruncated, "the full render is complete")
                try expect(
                    full.characterCount > 4_000_000,
                    "the full render carries the whole document, got \(full.characterCount) characters"
                )
                try expect(!harness.json.isGated(block.key), "the gate is gone once the document is whole")
                try expect(
                    full.lines.contains { $0.segments.count > 1 },
                    "the 100 KB blob values were split into bounded display segments"
                )
            },

            SelfTestCase.mainActor(area: area, name: "json-blocks-collapse-and-share-selection") {
                let harness = try makeHarness(
                    database: DevServers.Seeded.shop,
                    collection: DevServers.Seeded.ordersCollection
                ) { $0.defaultQueryLimit = 5 }
                defer { Task { await harness.tearDown() } }
                try await load(harness)

                let blocks = harness.json.blocks
                try expectEqual(blocks.count, 5, "five orders on the page")
                let first = try expectUnwrap(blocks.first, "first block")

                harness.json.toggleCollapse(first.key)
                try expect(harness.json.isCollapsed(first.key), "the chevron collapsed one block")
                try expect(!harness.json.allCollapsed, "the other blocks are untouched")

                // ⌘-click carries the clicked block's *new* state to the page, exactly like an
                // option-click on a macOS disclosure triangle: it is collapsed, so this expands all.
                harness.json.toggleCollapse(first.key, all: true)
                try expectEqual(harness.json.collapsed.count, 0, "⌘-click expanded every block")
                harness.json.toggleCollapse(first.key, all: true)
                try expect(harness.json.allCollapsed, "⌘-click then collapsed every block")
                harness.json.setAllCollapsed(false)

                // Selection is shared with the table and the tree, which is what makes ⌘1–3
                // keep the same document in view.
                harness.model.selection = [first.key]
                harness.tree.sync(with: harness.model)
                harness.tree.focusSelection(harness.model)
                let focused = try expectUnwrap(harness.tree.focusedRow?.node, "the tree focused a row")
                try expectEqual(focused.id.document, first.key, "the tree landed on the selected document")

                let last = try expectUnwrap(blocks.last, "last block")
                harness.tree.select(
                    try expectUnwrap(
                        harness.tree.rows.compactMap(\.node).first { $0.id.document == last.key },
                        "the last document's root row"
                    ),
                    in: harness.model
                )
                try expectEqual(harness.model.selection, [last.key], "selecting in the tree updates the tab")
            },

            SelfTestCase.mainActor(area: area, name: "json-copy-actions-write-the-pasteboard") {
                let harness = try makeHarness(collection: "mixed_types")
                defer { Task { await harness.tearDown() } }
                try await load(harness)

                let block = try expectUnwrap(
                    harness.json.blocks.first { ($0.document["_id"] as? String) == "all-types" },
                    "the all-types document"
                )

                JSONTreeCopy.copyDocument(
                    block.document,
                    settings: harness.model.displaySettings,
                    toasts: harness.toasts
                )
                let relaxed = try expectUnwrap(NSPasteboard.general.string(forType: .string), "copied document")
                try expect(relaxed.contains("\"$oid\""), "relaxed extended JSON wraps the ObjectId:\n\(relaxed)")

                JSONTreeCopy.copyCanonical(block.document, toasts: harness.toasts)
                let canonical = try expectUnwrap(NSPasteboard.general.string(forType: .string), "copied canonical")
                try expect(canonical.contains("\"$numberInt\""), "canonical wraps int32:\n\(canonical)")
                try expect(
                    canonical.contains("\"$numberDecimal\": \"1234.56789012345678901234\""),
                    "canonical carries the exact decimal128:\n\(canonical)"
                )

                JSONTreeCopy.copyIdentifier(block.document, toasts: harness.toasts)
                try expectEqual(
                    NSPasteboard.general.string(forType: .string) ?? "",
                    "\"all-types\"",
                    "Copy _id copied the identifier"
                )

                // A round trip proves the copied text is really the document.
                let reparsed = try BSONBridge.parseRelaxed(canonical)
                try expectEqual(
                    reparsed["_id"] as? String ?? "",
                    "all-types",
                    "the canonical copy parses back into a document"
                )
            },
        ]
    }

    // MARK: - Find bar (⌘F)

    private static var findCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "find-counts-and-steps-through-live-matches") {
                let harness = try makeHarness(
                    database: DevServers.Seeded.shop,
                    collection: DevServers.Seeded.ordersCollection
                ) { $0.defaultQueryLimit = 10 }
                defer { Task { await harness.tearDown() } }
                harness.model.draft.filterText = "{ status: \"pending\" }"
                try await load(harness)
                try expectEqual(harness.json.blocks.count, 10, "ten pending orders on the page")

                harness.json.openFind()
                try expect(harness.json.find.isPresented, "⌘F opened the find bar")
                try expect(harness.json.find.countText == nil, "an empty query counts nothing")

                harness.json.setFindQuery("pending")
                let matches = harness.json.find.matches.count
                try expect(matches >= 10, "every pending order matched, got \(matches)")
                try expectEqual(harness.json.find.countText ?? "", "1 of \(matches)", "the count reads '1 of N'")

                harness.json.nextMatch()
                try expectEqual(harness.json.find.countText ?? "", "2 of \(matches)", "↩ steps forward")
                harness.json.previousMatch()
                harness.json.previousMatch()
                try expectEqual(
                    harness.json.find.countText ?? "",
                    "\(matches) of \(matches)",
                    "⇧↩ wraps around to the last match"
                )

                // Matches must be able to land on keys as well as values.
                harness.json.setFindQuery("orderNumber")
                try expectEqual(harness.json.find.matches.count, 10, "the field name matched once per document")

                harness.json.setFindQuery("no-such-text-\(UUID().uuidString)")
                try expectEqual(harness.json.find.countText ?? "", "No results", "a miss says so")
                try expect(!harness.json.find.hasMatches, "the steppers are disabled with no matches")

                harness.json.closeFind()
                try expect(!harness.json.find.isPresented, "Esc closed the find bar")
            },

            SelfTestCase.mainActor(area: area, name: "find-treats-regex-characters-literally") {
                let harness = try makeHarness(collection: "mixed_types")
                defer { Task { await harness.tearDown() } }
                try await load(harness)
                harness.json.openFind()

                // The seeded regex value prints as /^sample.*$/i. Typed literally it must match it;
                // interpreted as a pattern it would match almost every line instead.
                harness.json.setFindQuery("^sample.*$")
                try expectEqual(harness.json.find.matches.count, 1, "the literal pattern text matched once")
                let match = try expectUnwrap(harness.json.find.currentMatch, "the match")
                let rendered = harness.json.lines(for: match.key)
                let line = try expectUnwrap(
                    rendered.lines.first { $0.id == match.lineID },
                    "the matched line"
                )
                try expect(line.text.contains("/^sample.*$/i"), "the match is on the regex value: \(line.text)")

                harness.json.setFindQuery(".*")
                try expectEqual(
                    harness.json.find.matches.count,
                    1,
                    "'.*' matched only where those two characters really occur"
                )

                harness.json.setFindQuery("HELLO")
                try expect(harness.json.find.matches.count >= 1, "matching is case-insensitive")
            },

            SelfTestCase.mainActor(area: area, name: "find-searches-behind-the-chunk-gate") {
                let harness = try makeHarness(collection: "monster")
                defer { Task { await harness.tearDown() } }
                try await load(harness)

                let block = try expectUnwrap(harness.json.blocks.first, "the monster document")
                try expect(harness.json.isGated(block.key), "the document starts behind the gate")

                // Opening find has to see the whole page, so it lifts the gate itself.
                harness.json.openFind()
                harness.json.setFindQuery("rendering stress")
                try await DocumentsSelfTests.wait("the background render find asked for", seconds: 60) {
                    !harness.json.isRendering(block.key)
                }
                try expect(
                    harness.json.find.matches.count >= 1,
                    "the note field was found after the full render landed"
                )
                harness.json.setFindQuery("\"i\": 47")
                try expect(
                    harness.json.find.matches.count >= 1,
                    "a match far past the preview budget is found too"
                )
            },
        ]
    }

    // MARK: - Tree view (VIEW-4)

    private static var treeCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "tree-auto-expands-to-the-set4-depth") {
                let harness = try makeHarness(
                    database: DevServers.Seeded.shop,
                    collection: DevServers.Seeded.ordersCollection
                ) {
                    $0.defaultQueryLimit = 2
                    $0.maxAutoExpandedTreeDepth = 2
                }
                defer { Task { await harness.tearDown() } }
                try await load(harness)

                let labels = harness.tree.rows.compactMap(\.node).map(\.label)
                try expect(labels.contains("customer"), "the first level is expanded, got \(labels.prefix(12))")
                try expect(labels.contains("address"), "the second level is expanded")
                try expect(
                    !labels.contains("line1"),
                    "the third level is not — SET-4 caps auto-expansion at 2"
                )

                let address = try expectUnwrap(
                    harness.tree.rows.compactMap(\.node).first { $0.label == "address" },
                    "the address node"
                )
                try expect(!harness.tree.isExpanded(address.id), "the capped level is collapsed")

                // ⌥→ opens it (and its own children, again capped).
                harness.tree.deepExpand(address)
                let deeper = harness.tree.rows.compactMap(\.node).map(\.label)
                try expect(deeper.contains("line1"), "⌥→ deep-expanded the node")

                let rowCount = harness.tree.rows.count
                harness.tree.collapse(address)
                try expect(harness.tree.rows.count < rowCount, "collapsing removes the children again")
            },

            SelfTestCase.mainActor(area: area, name: "tree-navigates-40-levels-by-keyboard") {
                let harness = try makeHarness(collection: "deep_nesting") {
                    $0.maxAutoExpandedTreeDepth = 1
                }
                defer { Task { await harness.tearDown() } }
                try await load(harness)

                try expectEqual(harness.tree.rows.count > 0, true, "the deep document produced rows")
                harness.tree.focus(index: 0)

                // → walks in one level at a time: expand, then step onto the child.
                var guardCounter = 0
                while guardCounter < 400 {
                    guardCounter += 1
                    harness.tree.expandOrDescend()
                    guard let node = harness.tree.focusedRow?.node else { break }
                    if node.label == "leaf" { break }
                }
                let leaf = try expectUnwrap(harness.tree.focusedRow?.node, "the focused row")
                try expectEqual(leaf.label, "leaf", "→ reached the bottom of the 40-level chain")
                try expectEqual(leaf.depth, 41, "the leaf sits 41 levels below the root")
                try expect(
                    leaf.path.text.hasPrefix("level_39.level_38.level_37."),
                    "the path spells the whole chain, got \(leaf.path.text.prefix(60))"
                )
                try expectEqual(leaf.value as? String ?? "", "bottom", "the leaf carries the seeded value")

                // ← walks back out.
                harness.tree.collapseOrAscend()
                let parent = try expectUnwrap(harness.tree.focusedRow?.node, "the parent row")
                try expectEqual(parent.depth, 40, "← stepped out one level")

                harness.tree.moveFocus(by: -1_000)
                try expectEqual(harness.tree.focusedIndex ?? -1, 0, "↑ stops at the first row")
                harness.tree.moveFocus(by: 10_000)
                try expectEqual(
                    harness.tree.focusedIndex ?? -1,
                    harness.tree.rows.count - 1,
                    "↓ stops at the last row"
                )
            },

            SelfTestCase.mainActor(area: area, name: "tree-copies-exact-field-paths-from-a-seeded-order") {
                let harness = try makeHarness(
                    database: DevServers.Seeded.shop,
                    collection: DevServers.Seeded.ordersCollection
                ) {
                    $0.defaultQueryLimit = 1
                    $0.maxAutoExpandedTreeDepth = 3
                }
                defer { Task { await harness.tearDown() } }
                harness.model.draft.filterText = "{ \"items.1\": { $exists: true } }"
                try await load(harness)

                let document = try expectUnwrap(harness.model.documents.first, "a seeded order")
                let nodes = harness.tree.rows.compactMap(\.node)

                let city = try expectUnwrap(
                    nodes.first { $0.path.text == "customer.address.city" },
                    "the customer.address.city node, got \(nodes.map(\.path.text).prefix(24))"
                )
                JSONTreeCopy.copyFieldPath(city.path, toasts: harness.toasts)
                try expectEqual(
                    NSPasteboard.general.string(forType: .string) ?? "",
                    "customer.address.city",
                    "Copy Field Path produced dot notation"
                )
                try expectEqual(
                    city.path.value(in: document) as? String ?? "",
                    document.string(atPath: "customer.address.city") ?? "",
                    "the path really addresses that value"
                )

                let sku = try expectUnwrap(
                    nodes.first { $0.path.text == "items[1].sku" },
                    "the items[1].sku node"
                )
                JSONTreeCopy.copyFieldPath(sku.path, toasts: harness.toasts)
                try expectEqual(
                    NSPasteboard.general.string(forType: .string) ?? "",
                    "items[1].sku",
                    "array indices use bracket notation"
                )
                try expectEqual(sku.path.dotNotation, "items.1.sku", "the server-facing form uses dots")
                let expectedSKU = try expectUnwrap(
                    (document["items"] as? Document)?["1"] as? Document,
                    "the second item"
                )["sku"] as? String
                try expectEqual(
                    sku.path.value(in: document) as? String ?? "",
                    expectedSKU ?? "",
                    "items[1].sku resolves to the seeded value"
                )

                JSONTreeCopy.copyValue(sku.value, settings: harness.model.displaySettings, toasts: harness.toasts)
                try expectEqual(
                    NSPasteboard.general.string(forType: .string) ?? "",
                    expectedSKU ?? "",
                    "Copy Value copied the scalar itself"
                )

                let items = try expectUnwrap(nodes.first { $0.path.text == "items" }, "the items node")
                JSONTreeCopy.copySubtree(
                    items.value,
                    settings: harness.model.displaySettings,
                    toasts: harness.toasts
                )
                let subtree = try expectUnwrap(NSPasteboard.general.string(forType: .string), "copied subtree")
                try expect(subtree.hasPrefix("["), "the subtree copied as a JSON array:\n\(subtree.prefix(40))")
                try expect(subtree.contains(expectedSKU ?? "—"), "the subtree carries the seeded sku")
            },

            SelfTestCase.mainActor(area: area, name: "tree-materialises-wide-documents-in-batches") {
                let harness = try makeHarness(collection: "wide_docs") {
                    $0.maxAutoExpandedTreeDepth = 1
                }
                defer { Task { await harness.tearDown() } }
                try await load(harness)

                let root = try expectUnwrap(harness.tree.rows.first?.node, "the root row")
                let fieldCount = root.kind.badge ?? ""
                try expect(fieldCount.hasPrefix("{2"), "wide_docs really is ~200 fields, badge \(fieldCount)")

                let batch = DocumentTreeModel.childBatchSize
                try expectEqual(
                    harness.tree.rows.count,
                    1 + batch + 1,
                    "the root plus one batch plus the 'Show N more' row"
                )
                let more = try expectUnwrap(
                    harness.tree.rows.last.flatMap { row -> Int? in
                        if case .more(_, _, let remaining) = row { return remaining }
                        return nil
                    },
                    "the 'Show N more' row"
                )
                try expect(more > 0, "there really are more children, got \(more)")

                harness.tree.revealMore(root.id)
                try expectEqual(
                    harness.tree.rows.count,
                    1 + batch + more,
                    "revealing the next batch showed the rest"
                )
                try expect(
                    !harness.tree.rows.contains { if case .more = $0 { return true } else { return false } },
                    "the continuation row is gone once everything is revealed"
                )
            },

            SelfTestCase.mainActor(area: area, name: "tree-renders-every-live-bson-type") {
                let harness = try makeHarness(collection: "mixed_types") {
                    $0.maxAutoExpandedTreeDepth = 1
                }
                defer { Task { await harness.tearDown() } }
                try await load(harness)

                let nodes = harness.tree.rows.compactMap(\.node)
                func node(_ path: String) throws -> TreeNode {
                    try expectUnwrap(nodes.first { $0.path.text == path }, "the \(path) node")
                }

                let settings = harness.model.displaySettings
                try expectEqual(BSONBridge.typeName(try node("oid").value), "oid", "ObjectId type hint")
                try expectEqual(BSONBridge.typeName(try node("dec").value), "dec", "decimal128 type hint")
                try expectEqual(BSONBridge.typeName(try node("rex").value), "regex", "regex type hint")
                try expectEqual(BSONBridge.typeName(try node("ts").value), "ts", "timestamp type hint")
                try expectEqual(BSONBridge.typeName(try node("code").value), "code", "code type hint")
                try expectEqual(BSONBridge.typeName(try node("minK").value), "minKey", "minKey type hint")
                try expectEqual(BSONBridge.typeName(try node("maxK").value), "maxKey", "maxKey type hint")
                try expectEqual(
                    BSONBridge.display(try node("dec").value, settings: settings),
                    "1234.56789012345678901234",
                    "decimal128 renders exactly in the tree"
                )
                try expect(
                    BSONBridge.display(try node("uuid").value, settings: settings).hasPrefix("UUID(\""),
                    "the UUID binary renders as a UUID"
                )
                try expectEqual(
                    (try node("arr")).kind.badge ?? "",
                    "[4]",
                    "the array badge counts its elements"
                )
                try expectEqual(
                    (try node("obj")).kind.badge ?? "",
                    "{1}",
                    "the object badge counts its fields"
                )
            },
        ]
    }

    // MARK: - Wiring (VIEW-1, CTX-5, CONN-8)

    private static var wiringCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "view-modes-register-into-the-switcher") {
                DocumentJSONModule.install()
                DocumentTreeModule.install()
                try expect(
                    DocumentResultViewRegistry.isRegistered(.json),
                    "⌘2 has a renderer"
                )
                try expect(
                    DocumentResultViewRegistry.isRegistered(.tree),
                    "⌘3 has a renderer"
                )
                for mode in [DocumentViewMode.json, .tree] {
                    try expect(
                        Shortcuts.shortcut(for: mode.command) != nil,
                        "\(mode.title) has a real registered shortcut"
                    )
                }
                try expect(
                    Shortcuts.shortcut(for: .findInResults) != nil,
                    "⌘F is a real registered shortcut"
                )

                // Every shortcut the two menus advertise must exist, and both views must handle
                // it — otherwise the hint next to the menu item is a lie.
                let harness = try makeHarness(collection: "mixed_types")
                defer { Task { await harness.tearDown() } }
                try await load(harness)
                let document = try expectUnwrap(harness.model.documents.first, "a document")
                let node = try expectUnwrap(harness.tree.rows.compactMap(\.node).last, "a node")
                let items = JSONTreeMenu.nodeItems(
                    model: harness.model,
                    document: document,
                    value: node.value,
                    path: node.path
                )
                for item in items where item.shortcut != nil {
                    // A hint is drawn only when the command really carries a key equivalent, and
                    // it is always that key equivalent — never invented text.
                    let command = try expectUnwrap(item.shortcut, "\(item.title) shortcut")
                    try expectEqual(
                        item.shortcutText,
                        Shortcuts.shortcut(for: command).map { $0.display },
                        "\(item.title) shows a hint that is not its registered shortcut"
                    )
                }
                try expect(
                    items.contains { $0.id == "copy" && $0.shortcutText == "⌘⌥C" },
                    "Copy Document advertises the registered ⌘⌥C"
                )
            },

            SelfTestCase.mainActor(area: area, name: "menus-disable-mutations-honestly") {
                DocumentActionsRegistry.reset()
                let harness = try makeHarness(collection: "mixed_types")
                defer { Task { await harness.tearDown() } }
                try await load(harness)

                let document = try expectUnwrap(harness.model.documents.first, "a document")
                let items = JSONTreeMenu.documentItems(model: harness.model, document: document)
                try expect(!items.isEmpty, "the block menu has items")

                for item in items where item.kind != .separator {
                    try expect(!item.title.isEmpty, "every menu item has a title")
                    if !item.isEnabled {
                        try expect(
                            (item.disabledReason ?? "").count > 10,
                            "\(item.title) is disabled with a real explanation"
                        )
                    }
                }
                for id in ["edit", "clone", "delete", "view"] {
                    let item = try expectUnwrap(items.first { $0.id == id }, "the \(id) item")
                    try expectEqual(
                        item.disabledReason ?? "",
                        DocumentActionsRegistry.notInstalledHelp,
                        "\(id) says the editing module is missing"
                    )
                }
                for id in ["copy", "copy-canonical", "copy-id"] {
                    let item = try expectUnwrap(items.first { $0.id == id }, "the \(id) item")
                    try expect(item.isEnabled, "\(id) works without the editing module")
                }

                // ↩ on a tree row with nothing installed explains itself instead of doing nothing.
                let root = try expectUnwrap(harness.tree.rows.first?.node, "a root row")
                harness.tree.beginEdit(root, in: harness.model)
                try expect(
                    harness.toasts.toasts.contains { $0.message == DocumentActionsRegistry.notInstalledHelp },
                    "the keystroke surfaced a warning, got \(harness.toasts.toasts.map(\.message))"
                )
            },

            SelfTestCase.mainActor(area: area, name: "read-only-profiles-cannot-mutate-from-either-view") {
                DocumentActionsRegistry.reset()
                let harness = try makeHarness(collection: "mixed_types", readOnly: true)
                defer { Task { await harness.tearDown() } }
                try await load(harness)

                try expect(harness.model.isReadOnly, "the profile is read-only (CONN-8)")
                let document = try expectUnwrap(harness.model.documents.first, "a document")
                let node = try expectUnwrap(harness.tree.rows.compactMap(\.node).first, "a node")
                let items = JSONTreeMenu.nodeItems(
                    model: harness.model,
                    document: document,
                    value: node.value,
                    path: node.path
                )
                for id in ["edit", "clone", "delete"] {
                    let item = try expectUnwrap(items.first { $0.id == id }, "the \(id) item")
                    try expectEqual(
                        item.disabledReason ?? "",
                        DocumentActionsRegistry.readOnlyHelp,
                        "\(id) blames read-only mode first"
                    )
                }
                try expect(
                    items.first { $0.id == "copy-value" }?.isEnabled == true,
                    "copies still work on a read-only connection"
                )
            },
        ]
    }
}
