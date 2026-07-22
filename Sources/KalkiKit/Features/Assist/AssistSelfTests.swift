import AppKit
import SwiftUI

/// Live-path coverage for query assistance (QRY-5).
///
/// `AssistTests` covers the pure core — the resolver, the vocabulary, the ranking — at a level of
/// detail no live test could reach. What lives here is everything those cannot touch: a real
/// `NSTextView` in a real window, with the real representable's coordinator wired to it, being
/// typed into. Panel visibility, key routing and snippet placeholders are AppKit behaviour, and
/// asserting them anywhere else would be asserting a re-implementation.
///
/// The keystroke that matters most is Return. It has always run the query, and completion must not
/// quietly take it away — two cases below exist for that one key alone.
enum AssistSelfTests {

    private static let area = "assist"

    static var cases: [SelfTestCase] {
        [
            typingOpensThePanel,
            aFinishedFilterKeepsReturnForRunning,
            returnAcceptsOnlyWhileThePanelIsUp,
            controlSpaceOpensTheFullList,
            escapeClosesThePanelBeforeReachingTheEditor,
            arrowKeysMoveTheHighlight,
            anOperatorArrivesWholeAndTabWalksIt,
            indexedFieldsComeFirstAndSayWhichIndex,
            turningAutocompleteOffSilencesThePanel,
            aHugeDocumentTurnsCompletionOff,
            resolvingTheCaretStaysInsideAKeystroke,
            theScanWarningReadsTheLiveCatalogue,
        ]
    }

    // MARK: - Opening

    private static var typingOpensThePanel: SelfTestCase {
        .mainActor(area: area, name: "typing-a-field-name-opens-the-panel-under-the-caret") {
            let editor = try EditorProbe()
            defer { editor.close() }

            editor.type("{ st")

            try expect(editor.completion.isVisible, "the panel did not open after typing `{ st`")
            let first = try expectUnwrap(editor.completion.list.items.first, "first suggestion")
            try expectEqual(first.label, "status", "the leading indexed match is not first")
            try expectEqual(first.indexBadge, "idx 1", "`status` lost its index badge")
        }
    }

    /// The whole reason the panel does not open on its own with nothing typed.
    private static var aFinishedFilterKeepsReturnForRunning: SelfTestCase {
        .mainActor(area: area, name: "a-finished-filter-keeps-return-for-running") {
            let editor = try EditorProbe()
            defer { editor.close() }

            // `{ status: "paid" }` with the caret parked inside — a runnable filter, and exactly
            // where someone reaches for Return.
            editor.type("{ status: \"paid\" }")
            editor.moveCaret(to: 17)          // `{ status: "paid" ⌶}`

            try expect(!editor.completion.isVisible, "the panel opened over a finished filter")
            try expect(editor.send(.insertNewline), "Return was not handled at all")
            try expect(editor.didSubmit, "Return did not run the query")
            try expectEqual(editor.text, "{ status: \"paid\" }", "Return changed the filter text")
        }
    }

    private static var returnAcceptsOnlyWhileThePanelIsUp: SelfTestCase {
        .mainActor(area: area, name: "return-accepts-a-suggestion-only-while-the-panel-is-up") {
            let editor = try EditorProbe()
            defer { editor.close() }

            editor.type("{ st")
            try expect(editor.completion.isVisible, "the panel did not open")

            try expect(editor.send(.insertNewline), "Return was not routed to the panel")
            try expect(!editor.didSubmit, "Return both accepted and ran the query")
            // A field arrives with its value placeholder selected, so the next keystroke types
            // the value rather than landing between two colons.
            try expectEqual(editor.text, "{ status: value", "accepting did not insert the field")
            try expectEqual(
                (editor.text as NSString).substring(with: editor.textView.selectedRange()), "value",
                "the value placeholder was not selected"
            )
            try expect(!editor.completion.isVisible, "the panel stayed up after accepting")

            // Second Return, panel now closed: the editor gets it back.
            try expect(editor.send(.insertNewline), "Return stopped reaching the editor")
            try expect(editor.didSubmit, "Return did not run the query once the panel had closed")
        }
    }

    private static var controlSpaceOpensTheFullList: SelfTestCase {
        .mainActor(area: area, name: "control-space-opens-the-full-list-with-nothing-typed") {
            let editor = try EditorProbe()
            defer { editor.close() }

            editor.type("{ ")
            try expect(!editor.completion.isVisible, "the panel opened by itself on an empty prefix")

            try expect(editor.send(.complete), "⌃Space was not routed")
            try expect(editor.completion.isVisible, "⌃Space did not open the panel")
            try expect(
                editor.completion.list.items.count > 5,
                "⌃Space offered only \(editor.completion.list.items.count) suggestion(s)"
            )
        }
    }

    // MARK: - Dismissing and moving

    private static var escapeClosesThePanelBeforeReachingTheEditor: SelfTestCase {
        .mainActor(area: area, name: "escape-closes-the-panel-before-it-reaches-the-editor") {
            let editor = try EditorProbe()
            defer { editor.close() }

            editor.type("{ st")
            try expect(editor.completion.isVisible, "the panel did not open")

            try expect(editor.send(.cancelOperation), "Escape was not routed to the panel")
            try expect(!editor.completion.isVisible, "Escape did not close the panel")
            try expect(!editor.didEscape, "Escape reached the editor while the panel was up")

            // A second Escape has no panel to close, so it belongs to the editor again.
            try expect(editor.send(.cancelOperation), "Escape stopped reaching the editor")
            try expect(editor.didEscape, "the editor never got its Escape back")
        }
    }

    private static var arrowKeysMoveTheHighlight: SelfTestCase {
        .mainActor(area: area, name: "arrow-keys-move-the-highlight-and-wrap-around") {
            let editor = try EditorProbe()
            defer { editor.close() }

            editor.type("{ ")
            try expect(editor.send(.complete), "⌃Space was not routed")
            let count = editor.completion.list.items.count
            try expect(count > 1, "need more than one suggestion to move between")
            try expectEqual(editor.completion.selection, 0, "the first row is not highlighted")

            try expect(editor.send(.moveDown), "Down was not routed to the panel")
            try expectEqual(editor.completion.selection, 1, "Down did not move the highlight")

            try expect(editor.send(.moveUp), "Up was not routed")
            try expect(editor.send(.moveUp), "Up was not routed")
            try expectEqual(
                editor.completion.selection, count - 1,
                "moving up past the first row did not wrap to the last"
            )
        }
    }

    // MARK: - Snippets

    private static var anOperatorArrivesWholeAndTabWalksIt: SelfTestCase {
        .mainActor(area: area, name: "an-operator-arrives-as-a-whole-shape-and-tab-walks-it") {
            let editor = try EditorProbe()
            defer { editor.close() }

            editor.type("{ items: { $elemM")
            try expect(editor.completion.isVisible, "the panel did not open on `$elemM`")
            try expectEqual(
                editor.completion.list.items.first?.label, "$elemMatch",
                "`$elemMatch` was not the first match"
            )

            try expect(editor.send(.insertTab), "Tab was not routed to the panel")
            try expectEqual(
                editor.text, "{ items: { $elemMatch: { field: value }",
                "`$elemMatch` did not arrive as a whole shape"
            )

            // The first placeholder is selected, so typing replaces it.
            let firstStop = editor.textView.selectedRange()
            try expectEqual(
                (editor.text as NSString).substring(with: firstStop), "field",
                "the first placeholder was not selected"
            )

            // Tab with the panel closed walks to the next placeholder rather than inserting a tab.
            try expect(editor.send(.insertTab), "Tab did not advance the snippet")
            let secondStop = editor.textView.selectedRange()
            try expectEqual(
                (editor.text as NSString).substring(with: secondStop), "value",
                "Tab did not land on the second placeholder"
            )
        }
    }

    // MARK: - Index awareness

    private static var indexedFieldsComeFirstAndSayWhichIndex: SelfTestCase {
        .mainActor(area: area, name: "indexed-fields-come-first-and-say-which-index-covers-them") {
            // Straight through the cache the Indexes tab publishes into, rather than a
            // hand-written key-path list — that is the path the running app takes.
            let cache = IndexHintCache()
            let connection = UUID()
            cache.store(
                [
                    IndexInfo(name: "_id_", key: ["_id": 1], isUnique: true,
                              isSparse: false, isHidden: false),
                    IndexInfo(name: "status_1_placedAt_-1", key: ["status": 1, "placedAt": -1],
                              isUnique: false, isSparse: false, isHidden: false),
                    IndexInfo(name: "archived_1", key: ["archived": 1], isUnique: false,
                              isSparse: false, isHidden: true),
                ],
                connectionID: connection,
                namespace: "shop.orders"
            )

            let keyPaths = cache.keyPaths(connectionID: connection, namespace: "shop.orders")
            let sources = CompletionSources(
                dialect: .findFilter,
                fields: CompletionSources.merge(
                    schema: [
                        SchemaCache.Field(path: "archived", typeSummary: "bool",
                                          presenceFraction: 1, isMixedType: false),
                        SchemaCache.Field(path: "placedAt", typeSummary: "date",
                                          presenceFraction: 1, isMixedType: false),
                        SchemaCache.Field(path: "status", typeSummary: "str",
                                          presenceFraction: 1, isMixedType: false),
                    ],
                    indexes: keyPaths
                ),
                hasSchemaSample: true,
                namespace: "shop.orders"
            )

            let editor = try EditorProbe(sources: sources)
            defer { editor.close() }

            editor.type("{ ")
            try expect(editor.send(.complete), "⌃Space was not routed")

            let labels = editor.completion.list.items.compactMap { item -> String? in
                if case .field(let candidate) = item.role { return candidate.path }
                return nil
            }
            let leading = try expectUnwrap(labels.first, "first field")
            try expectEqual(leading, "status", "the leading key of the compound index is not first")

            let statusRow = try expectUnwrap(
                editor.completion.list.items.first { $0.label == "status" }, "the `status` row"
            )
            try expectEqual(statusRow.indexBadge, "idx 1", "`status` did not say it leads its index")
            try expectEqual(statusRow.section, CompletionEngine.Section.indexed, "wrong section")

            let placedAt = try expectUnwrap(
                editor.completion.list.items.first { $0.label == "placedAt" }, "the `placedAt` row"
            )
            try expectEqual(
                placedAt.indexBadge, "idx 2",
                "`placedAt` claimed to lead an index it only trails"
            )

            // A hidden index is not an index the planner will use, so it must not earn a badge.
            let archived = try expectUnwrap(
                editor.completion.list.items.first { $0.label == "archived" }, "the `archived` row"
            )
            try expect(archived.indexBadge == nil, "a hidden index produced a badge")
        }
    }

    // MARK: - Switching off

    private static var turningAutocompleteOffSilencesThePanel: SelfTestCase {
        .mainActor(area: area, name: "turning-autocomplete-off-silences-the-panel") {
            let editor = try EditorProbe(isEnabled: false)
            defer { editor.close() }

            editor.type("{ st")
            try expect(!editor.completion.isVisible, "the panel opened with the setting off")

            // Not even on explicit request: off means off.
            _ = editor.send(.complete)
            try expect(!editor.completion.isVisible, "⌃Space overrode the setting")

            // And Return still runs the query, exactly as it did before this feature existed.
            try expect(editor.send(.insertNewline), "Return was not handled")
            try expect(editor.didSubmit, "Return did not run the query with assistance off")
        }
    }

    private static var aHugeDocumentTurnsCompletionOff: SelfTestCase {
        .mainActor(area: area, name: "a-document-past-the-highlight-ceiling-turns-completion-off") {
            let editor = try EditorProbe()
            defer { editor.close() }

            // The same ceiling the highlighter stops colouring at: past it, suggesting would cost
            // more than it returns, and the editor is already in plain-text mode anyway.
            let filler = String(repeating: "x", count: BSONEditorView.highlightCharacterLimit + 100)
            editor.setText("{ note: \"\(filler)\", st")

            try expect(
                !editor.completion.isVisible,
                "completion stayed on past the \(BSONEditorView.highlightCharacterLimit)-character ceiling"
            )
            try expect(editor.send(.insertNewline), "Return was not handled")
            try expect(editor.didSubmit, "Return did not run the query in a huge document")
        }
    }

    // MARK: - Scan warning

    /// The warning end to end: real indexes, real collection stats, real filter text.
    ///
    /// `AssistTests` pins down the coverage rules against hand-written key paths. What only a live
    /// run can show is that the two feeds it depends on — `listIndexes` and `collStats` — actually
    /// arrive, agree about the same collection, and reach the model. A rule that is right about a
    /// fixture and never fires against a server is worth nothing.
    ///
    /// Reads only. Nothing here writes to the dev server.
    private static var theScanWarningReadsTheLiveCatalogue: SelfTestCase {
        SelfTestCase(area: area, name: "the-scan-warning-reads-the-live-index-catalogue") {
            let harness = try await MainActor.run { try DocumentsSelfTests.makeHarness() }
            defer { Task { await harness.tearDown() } }
            let model = harness.model

            await MainActor.run {
                model.draft.limitText = "1"
                model.start()
                model.loadIndexHintsForAssist()
            }
            try await DocumentsSelfTests.waitForLoad(model)

            // Both feeds are asynchronous and neither blocks the page.
            try await DocumentsSelfTests.wait("the index hints and collection stats") {
                !IndexHintCache.shared
                    .keyPaths(connectionID: model.profile.id, namespace: model.namespaceText)
                    .isEmpty
                    && model.collectionStats != nil
            }

            try await MainActor.run {
                let keyPaths = IndexHintCache.shared.keyPaths(
                    connectionID: model.profile.id, namespace: model.namespaceText
                )
                let stats = try expectUnwrap(model.collectionStats, "collection stats")
                try expect(
                    stats.documentCount > QueryPlanHint.smallCollectionCeiling,
                    "shop.orders holds \(stats.documentCount) documents, too few to warn about — "
                        + "this test can no longer prove anything"
                )

                // A field no index starts on. Named so it cannot accidentally become indexed.
                model.draft.filterText = "{ \"noIndexCoversThisField\": 1 }"
                let warning = try expectUnwrap(
                    model.filterScanWarning,
                    "an unindexed filter over \(stats.documentCount) documents produced no warning"
                )
                try expectEqual(warning.fields, ["noIndexCoversThisField"], "the field named")
                try expectEqual(warning.documentCount, stats.documentCount, "the count quoted")

                // The leading key of an index the server really reports. Whatever `shop.orders`
                // is indexed on today, filtering on it must be quiet.
                let leading = try expectUnwrap(
                    keyPaths.first { $0.position == 0 && !$0.isHidden },
                    "a leading index key on \(model.namespaceText)"
                )
                model.draft.filterText = "{ \"\(leading.path)\": 1 }"
                try expect(
                    model.filterScanWarning == nil,
                    "filtering on `\(leading.path)`, the leading key of \(leading.indexName), "
                        + "was still reported as a collection scan"
                )

                // And an empty filter asks for everything on purpose.
                model.draft.filterText = "{ }"
                try expect(model.filterScanWarning == nil, "`{ }` was reported as a scan")

                // A filter that does not parse has a parse error to show instead.
                model.draft.filterText = "{ \"noIndexCoversThisField\": }"
                try expect(
                    model.filterScanWarning == nil,
                    "an unparseable filter produced a plan warning as well as a parse error"
                )
            }
        }
    }

    // MARK: - Budget

    /// The resolver runs on every keystroke, at the largest size the editor still colours.
    ///
    /// Two numbers, because only one of them is new. The editor already lexed the document to
    /// paint it, and the coordinator hands that same token array to the resolver — so what
    /// completion *adds* to a keystroke is the resolve pass alone, and that is what gets the tight
    /// budget. The lex-plus-resolve total is checked against the 60 fps frame it has to fit in.
    ///
    /// Measured at ~2.8 ms added / ~7.2 ms total in a debug build, so both budgets sit on real
    /// headroom rather than on the number of the day.
    private static var resolvingTheCaretStaysInsideAKeystroke: SelfTestCase {
        .mainActor(area: area, name: "resolving-the-caret-stays-inside-a-keystroke") {
            let text = budgetDocument()
            let limit = BSONEditorView.highlightCharacterLimit
            try expect(
                text.count > limit - 2_000 && text.count <= limit,
                "the budget document is \(text.count) characters, not the \(limit)-character ceiling"
            )
            let caret = text.count - 1

            // Warm-up: the first pass in a fresh process pays for lazily built Unicode tables.
            _ = QueryContext.resolve(
                text: text, caret: caret, dialect: .findFilter, lex: QuerySyntaxHighlighter.lex(text)
            )

            var resolveOnly: [Double] = []
            var lexAndResolve: [Double] = []
            for _ in 0 ..< 10 {
                let lexStarted = DispatchTime.now().uptimeNanoseconds
                let fresh = QuerySyntaxHighlighter.lex(text)

                let resolveStarted = DispatchTime.now().uptimeNanoseconds
                let resolved = QueryContext.resolve(
                    text: text, caret: caret, dialect: .findFilter, lex: fresh
                )
                let finished = DispatchTime.now().uptimeNanoseconds

                resolveOnly.append(Double(finished - resolveStarted) / 1_000_000)
                lexAndResolve.append(Double(finished - lexStarted) / 1_000_000)
                try expect(resolved.acceptsCompletions, "the resolver gave up on the document")
            }

            let added = median(resolveOnly)
            let total = median(lexAndResolve)
            try expect(
                added < 4,
                "completion added \(ms(added)) to a keystroke on a \(text.count)-character document "
                    + "(lex + resolve \(ms(total)))"
            )
            try expect(
                total < 16,
                "a keystroke on a \(text.count)-character document costs \(ms(total)), "
                    + "which is more than one 60 fps frame (resolve alone \(ms(added)))"
            )
        }
    }

    private static func median(_ samples: [Double]) -> Double {
        samples.sorted()[samples.count / 2]
    }

    private static func ms(_ value: Double) -> String {
        String(format: "%.2f ms", value)
    }

    /// A filter that fills the editor's highlight ceiling with real structure — nested objects,
    /// operators and strings. A flat run of `x` would let the lexer off far too lightly.
    private static func budgetDocument() -> String {
        var text = "{ $or: ["
        var index = 0
        while text.count < BSONEditorView.highlightCharacterLimit - 90 {
            text += "{ \"customer.tier\": \"gold\", total: { $gt: \(index) }, "
            text += "note: \"order \(index) placed\" }, "
            index += 1
        }
        text += "], st"
        return text
    }

    // MARK: - Probe

    /// A real query editor in a real window.
    ///
    /// Mounts the shipping ``QueryEditorField`` rather than a stand-in, so what is under test is
    /// the coordinator the app actually installs: its `doCommandBy` ordering, its highlight pass,
    /// and the tokens it hands the resolver.
    @MainActor
    final class EditorProbe {

        let window: NSWindow
        let textView: NSTextView
        let coordinator: QueryEditorView.Coordinator

        private let box = TextBox()
        private let flags = Flags()
        private let host: NSHostingView<Probe>

        var text: String { textView.string }
        var completion: CompletionController { coordinator.completion }
        var didSubmit: Bool { flags.submitted }
        var didEscape: Bool { flags.escaped }

        init(
            sources: CompletionSources = AssistFixtures.orderSources(),
            isEnabled: Bool = true
        ) throws {
            let flags = self.flags
            let probe = Probe(
                box: box,
                assist: AssistContext(dialect: .findFilter, sources: sources, isEnabled: isEnabled),
                onSubmit: { flags.submitted = true },
                onEscape: { flags.escaped = true }
            )
            host = NSHostingView(rootView: probe)
            host.frame = NSRect(x: 0, y: 0, width: 480, height: 44)

            window = NSWindow(
                contentRect: host.frame,
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
            window.contentView = host
            window.orderFront(nil)
            host.layoutSubtreeIfNeeded()

            guard let found = Self.firstTextView(in: host) else {
                window.orderOut(nil)
                throw SelfTestFailure("the mounted editor produced no text view")
            }
            guard let coordinator = found.delegate as? QueryEditorView.Coordinator else {
                window.orderOut(nil)
                throw SelfTestFailure("the mounted editor has no Kalki coordinator")
            }
            textView = found
            self.coordinator = coordinator
            window.makeFirstResponder(found)
        }

        func close() {
            completion.dismiss()
            window.orderOut(nil)
            window.contentView = nil
        }

        // MARK: Driving

        /// Types `string` at the end, one character at a time, through the same
        /// `insertText` path a keyboard uses — so the delegate's `textDidChange` runs for each.
        func type(_ string: String) {
            for character in string {
                let end = (textView.string as NSString).length
                textView.insertText(String(character), replacementRange: NSRange(location: end, length: 0))
            }
            refreshAfterEdit()
        }

        /// Replaces the whole document in one edit — for sizes nobody would type by hand.
        func setText(_ string: String) {
            textView.insertText(
                string,
                replacementRange: NSRange(location: 0, length: (textView.string as NSString).length)
            )
            refreshAfterEdit()
        }

        func moveCaret(to characterOffset: Int) {
            let utf16 = QuerySyntaxHighlighter.utf16Offset(ofCharacter: characterOffset, in: textView.string)
            textView.setSelectedRange(NSRange(location: utf16, length: 0))
            refreshAfterEdit()
        }

        /// `insertText` does not always post `textDidChange` when the view is offscreen, so the
        /// coordinator's own refresh is invoked directly afterwards — the same call, from the same
        /// object, that a keystroke in the running app makes.
        private func refreshAfterEdit() {
            let lex = coordinator.applyHighlight(to: textView, style: .current())
            coordinator.completion.refresh(lex: lex)
        }

        /// Sends a key command down the editor's real `doCommandBy` path.
        /// Returns whether the editor claimed it.
        func send(_ key: Key) -> Bool {
            textView.delegate?.textView?(textView, doCommandBy: key.selector) ?? false
        }

        enum Key {
            case moveUp, moveDown, insertTab, insertNewline, cancelOperation, complete

            var selector: Selector {
                switch self {
                case .moveUp: return #selector(NSResponder.moveUp(_:))
                case .moveDown: return #selector(NSResponder.moveDown(_:))
                case .insertTab: return #selector(NSResponder.insertTab(_:))
                case .insertNewline: return #selector(NSResponder.insertNewline(_:))
                case .cancelOperation: return #selector(NSResponder.cancelOperation(_:))
                case .complete: return #selector(NSResponder.complete(_:))
                }
            }
        }

        // MARK: Plumbing

        private static func firstTextView(in view: NSView) -> NSTextView? {
            if let textView = view as? NSTextView { return textView }
            for subview in view.subviews {
                if let found = firstTextView(in: subview) { return found }
            }
            return nil
        }

        @MainActor
        final class TextBox: ObservableObject {
            @Published var text: String = ""
        }

        /// Reference cell so the editor's callbacks can be built before `self` exists.
        @MainActor
        final class Flags {
            var submitted = false
            var escaped = false
        }

        struct Probe: View {
            @ObservedObject var box: TextBox
            let assist: AssistContext
            let onSubmit: () -> Void
            let onEscape: () -> Void

            var body: some View {
                QueryEditorField(
                    text: $box.text,
                    placeholder: "{ }",
                    accessibilityLabel: "Filter for shop.orders",
                    assist: assist,
                    onSubmit: onSubmit,
                    onEscape: onEscape
                )
                .padding(Theme.spacing8)
            }
        }
    }
}
