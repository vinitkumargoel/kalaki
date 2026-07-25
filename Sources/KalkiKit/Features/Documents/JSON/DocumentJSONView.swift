import SwiftUI

/// The JSON result view (VIEW-3): one syntax-coloured block per document, a per-block collapse
/// chevron, the VIEW-6 chunk gate on oversized documents, and the ⌘F find bar over the page.
///
/// Selection is shared with the table and the tree through ``DocumentsModel/selection``, so
/// ⌘1 / ⌘2 / ⌘3 keep the same document in view.
struct DocumentJSONView: View {

    @ObservedObject var model: DocumentsModel
    @StateObject private var json: DocumentJSONModel
    @Environment(\.documentsStaticRendering) private var staticRendering

    init(model: DocumentsModel) {
        self.model = model
        _json = StateObject(wrappedValue: DocumentJSONModel())
    }

    /// Direct initialiser for snapshots and self-tests that pre-build the JSON model.
    init(model: DocumentsModel, json: DocumentJSONModel) {
        self.model = model
        _json = StateObject(wrappedValue: json)
    }

    var body: some View {
        VStack(spacing: 0) {
            if json.find.isPresented {
                DocumentFindBar(json: json, staticRendering: staticRendering)
            }
            blocks
        }
        .background(Theme.contentBackground)
        .onAppear { json.sync(with: model) }
        .onDisappear { json.stop() }
        .onChange(of: DocumentJSONModel.signature(for: model)) { json.sync(with: model) }
        .appAction(.findInResults) { json.openFind() }
        .appAction(.copyDocument, enabled: !model.selectedDocuments.isEmpty) {
            JSONTreeCopy.copyDocuments(model.selectedDocuments, settings: model.displaySettings)
        }
        .appAction(.copyCanonicalJSON, enabled: model.selectedDocuments.count == 1) {
            guard let document = model.selectedDocuments.first else { return }
            JSONTreeCopy.copyCanonical(document)
        }
        .appAction(.copyDocumentID, enabled: model.selectedDocuments.count == 1) {
            guard let document = model.selectedDocuments.first else { return }
            JSONTreeCopy.copyIdentifier(document)
        }
        .appAction(.editSelection, enabled: canMutate) {
            postSelection { $0.editDocument($1) }
        }
        .appAction(.deleteSelection, enabled: canMutate) {
            postSelection { $0.deleteDocuments($1) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("JSON view of \(model.namespaceText)")
    }

    /// ⌘E / ⌫ only fire when the editing module is installed and the connection is writable —
    /// the same rule that decides whether the context-menu items are enabled, so the shortcut
    /// hints those items show are never a lie.
    private var canMutate: Bool {
        !model.selectedDocuments.isEmpty && JSONTreeMenu.mutationReason(model) == nil
    }

    private func postSelection(_ body: (any DocumentActions, DocumentActionRequest) -> Void) {
        guard let provider = DocumentActionsRegistry.provider else { return }
        body(provider, DocumentActionRequest(model: model, documents: model.selectedDocuments))
    }

    @ViewBuilder
    private var blocks: some View {
        if staticRendering {
            // `ImageRenderer` cannot rasterise a `ScrollView`'s clipped, lazily materialised
            // content — it comes out empty — so the snapshot harness lays the same blocks out in a
            // plain stack. The running app never takes this branch.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(json.blocks) { block in
                    DocumentJSONBlockView(model: model, json: json, block: block)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.contentBackground)
        } else {
            scrollingBlocks
        }
    }

    private var scrollingBlocks: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(json.blocks) { block in
                        DocumentJSONBlockView(model: model, json: json, block: block)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Theme.contentBackground)
            // NFR-2: without this the only way to select a block is a click, which would leave
            // ⌘E / ⌫ / ⌘⌥C and the CTX-2 menu unreachable in a keyboard-only session.
            .focusable()
            .focusEffectDisabled()
            .onMoveCommand { direction in
                switch direction {
                case .up: moveSelection(by: -1)
                case .down: moveSelection(by: 1)
                default: break
                }
            }
            .onKeyPress(.space) {
                guard let key = model.selection.first else { return .ignored }
                json.toggleCollapse(key)
                return .handled
            }
            // ⌫ (KEY). Bound to the focused block list rather than to the menu item, because a
            // modifier-free menu key equivalent pre-empts the responder chain and would fire
            // while the caret is in the filter editor or the find bar.
            .onKeyPress(.delete) {
                guard canMutate else { return .ignored }
                postSelection { $0.deleteDocuments($1) }
                return .handled
            }
            .onChange(of: json.find.currentMatch) { scrollToCurrentMatch(proxy) }
            .onChange(of: model.selection) { scrollToSelection(proxy) }
        }
    }

    /// ↑/↓ walk the page of blocks. With nothing selected, ↓ starts at the first block and ↑ at
    /// the last, matching the connection manager and the overview table.
    private func moveSelection(by delta: Int) {
        guard !json.blocks.isEmpty else { return }
        guard
            let current = model.selection.first,
            let index = json.blocks.firstIndex(where: { $0.key == current })
        else {
            model.selection = Set([(delta < 0 ? json.blocks.last : json.blocks.first)?.key].compactMap { $0 })
            return
        }
        let next = min(max(index + delta, 0), json.blocks.count - 1)
        model.selection = [json.blocks[next].key]
    }

    private func scrollToCurrentMatch(_ proxy: ScrollViewProxy) {
        guard let match = json.find.currentMatch else { return }
        // §5 lists scroll position among the things that never animate, and `scrollToSelection`
        // below has always jumped. Sliding to the next find match makes ⌘G feel slower than it
        // is and leaves the previous match on screen for two frames, which reads as the wrong
        // hit being highlighted.
        proxy.scrollTo(DocumentJSONScrollID(key: match.key, lineID: match.lineID), anchor: .center)
    }

    private func scrollToSelection(_ proxy: ScrollViewProxy) {
        guard let key = model.selection.first, json.blocks.contains(where: { $0.key == key }) else { return }
        proxy.scrollTo(key, anchor: .top)
    }
}

// MARK: - Module

/// Installs the JSON rendering into the ⌘2 slot of the result-view switcher (VIEW-1).
///
/// The wave integrator calls this from `KalkiModules.installAll()`; it is idempotent, so
/// self-tests and snapshots call it too.
enum DocumentJSONModule {

    @MainActor
    static func install() {
        DocumentResultViewRegistry.register(.json) { model in
            AnyView(DocumentJSONView(model: model))
        }
    }
}

#Preview("JSON view") {
    DocumentJSONView(model: JSONTreePreviewFixtures.loadedModel())
        .frame(width: 900, height: 520)
}
