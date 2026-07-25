import SwiftUI

/// Snapshot coverage for every state the JSON and tree result views can be in.
///
///     swift run Kalki --snapshot .artifacts/snapshots
///
/// Registration: the integrator adds `+ JSONTreeSnapshots.cases` to `Registry.snapshots`.
///
/// The pages come from ``JSONTreePreviewFixtures`` through
/// ``DocumentsModel/installPreviewState(page:count:phase:stats:)`` — `ImageRenderer` is
/// synchronous and cannot await a server. The live behaviour these pictures stand for is proven
/// by `swift run Kalki --selftest json-tree`.
enum JSONTreeSnapshots {

    static var cases: [SnapshotCase] {
        jsonCases + findCases + treeCases + menuCases
    }

    private static let paneSize = CGSize(width: 900, height: 480)
    private static let menuSize = CGSize(width: 380, height: 340)
    private static let nodeMenuSize = CGSize(width: 380, height: 420)
    private static let findBarSize = CGSize(width: 900, height: 96)

    /// Frames a pane at its natural height and pins it to the top of the picture.
    ///
    /// Result panes scroll in the app; `ImageRenderer` has no scroll geometry, so the content is
    /// laid out at full height and the frame shows its first screenful — otherwise a page of three
    /// documents rasterises centred on its middle and the block headers never appear.
    /// `anchor: .bottom` shows the *end* of a pane — the only way to picture the VIEW-6 gate that
    /// sits under a screenful of truncated blob text.
    private static func frame<Content: View>(
        size: CGSize = paneSize,
        anchor: Alignment = .top,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .frame(width: size.width, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: size.width, height: size.height, alignment: anchor)
            .clipped()
            .background(Theme.contentBackground)
            .environment(\.documentsStaticRendering, true)
    }

    /// Builds a JSON pane whose model is already synced, so the picture shows real rendered lines.
    @MainActor
    private static func jsonPane(
        model: DocumentsModel,
        anchor: Alignment = .top,
        configure: (DocumentJSONModel) -> Void = { _ in }
    ) -> some View {
        let json = DocumentJSONModel()
        json.sync(with: model)
        configure(json)
        return frame(anchor: anchor) { DocumentJSONView(model: model, json: json) }
    }

    @MainActor
    private static func treePane(
        model: DocumentsModel,
        configure: (DocumentTreeModel) -> Void = { _ in }
    ) -> some View {
        let tree = DocumentTreeModel()
        tree.sync(with: model)
        configure(tree)
        return frame { DocumentTreeView(model: model, tree: tree) }
    }

    // MARK: - JSON (VIEW-3, VIEW-6)

    private static var jsonCases: [SnapshotCase] {
        [
            SnapshotCase(name: "json-loaded", size: paneSize) {
                jsonPane(model: JSONTreePreviewFixtures.loadedModel())
            },

            SnapshotCase(name: "json-selected-block", size: paneSize) {
                let model = JSONTreePreviewFixtures.loadedModel()
                if let first = model.documents.first {
                    model.selection = [DocumentKey(document: first, index: 0)]
                }
                return jsonPane(model: model)
            },

            SnapshotCase(name: "json-collapsed-blocks", size: paneSize) {
                jsonPane(model: JSONTreePreviewFixtures.loadedModel()) { $0.setAllCollapsed(true) }
            },

            SnapshotCase(name: "json-mixed-types", size: paneSize) {
                jsonPane(
                    model: JSONTreePreviewFixtures.singleDocumentModel(
                        JSONTreePreviewFixtures.mixedTypes(),
                        collection: "mixed_types"
                    )
                )
            },

            SnapshotCase(name: "json-large-document-gate", size: paneSize) {
                jsonPane(
                    model: JSONTreePreviewFixtures.singleDocumentModel(
                        JSONTreePreviewFixtures.oversizedDocument(),
                        collection: "monster"
                    ),
                    anchor: .bottom
                )
            },

            SnapshotCase(name: "json-large-document-rendering", size: paneSize) {
                let model = JSONTreePreviewFixtures.singleDocumentModel(
                    JSONTreePreviewFixtures.oversizedDocument(),
                    collection: "monster"
                )
                return jsonPane(model: model, anchor: .bottom) { json in
                    guard let key = json.blocks.first?.key else { return }
                    json.installRenderingState(key)
                }
            },

            SnapshotCase(name: "json-large-document-expanded", size: paneSize) {
                let document = JSONTreePreviewFixtures.oversizedDocument(blobs: 3, blobLength: 600)
                let model = JSONTreePreviewFixtures.singleDocumentModel(document, collection: "monster")
                return jsonPane(model: model) { json in
                    guard let block = json.blocks.first else { return }
                    json.installPreviewRender(
                        JSONSyntaxRenderer.render(document: document, settings: model.displaySettings),
                        for: block.key
                    )
                }
            },
        ]
    }

    // MARK: - Find bar (⌘F)

    private static var findCases: [SnapshotCase] {
        [
            SnapshotCase(name: "json-find-matches", size: paneSize) {
                jsonPane(model: JSONTreePreviewFixtures.loadedModel()) { json in
                    json.openFind()
                    json.setFindQuery("Kaiser")
                }
            },

            SnapshotCase(name: "json-find-no-matches", size: paneSize) {
                jsonPane(model: JSONTreePreviewFixtures.loadedModel()) { json in
                    json.openFind()
                    json.setFindQuery("no such value")
                }
            },

            SnapshotCase(name: "json-find-empty-query", size: findBarSize) {
                let model = JSONTreePreviewFixtures.loadedModel()
                let json = DocumentJSONModel()
                json.sync(with: model)
                json.openFind()
                return frame(size: findBarSize) { DocumentFindBar(json: json, staticRendering: true) }
            },
        ]
    }

    // MARK: - Tree (VIEW-4)

    private static var treeCases: [SnapshotCase] {
        [
            SnapshotCase(name: "tree-loaded", size: paneSize) {
                treePane(model: JSONTreePreviewFixtures.loadedModel())
            },

            SnapshotCase(name: "tree-focused-row", size: paneSize) {
                treePane(model: JSONTreePreviewFixtures.loadedModel()) { $0.focus(index: 3) }
            },

            SnapshotCase(name: "tree-mixed-types", size: paneSize) {
                treePane(
                    model: JSONTreePreviewFixtures.singleDocumentModel(
                        JSONTreePreviewFixtures.mixedTypes(),
                        collection: "mixed_types"
                    )
                )
            },

            SnapshotCase(name: "tree-deep-nesting", size: paneSize) {
                let model = JSONTreePreviewFixtures.singleDocumentModel(
                    JSONTreePreviewFixtures.deepNesting(),
                    collection: "deep_nesting"
                )
                return treePane(model: model) { tree in
                    for _ in 0 ..< 24 { tree.expandOrDescend() }
                }
            },

            SnapshotCase(name: "tree-wide-document-batched", size: paneSize) {
                treePane(
                    model: JSONTreePreviewFixtures.singleDocumentModel(
                        JSONTreePreviewFixtures.wideDocument(),
                        collection: "wide_docs"
                    )
                )
            },

            SnapshotCase(name: "tree-collapsed-root", size: paneSize) {
                let model = JSONTreePreviewFixtures.loadedModel()
                return treePane(model: model) { tree in
                    for node in tree.rows.compactMap(\.node) where node.isRoot {
                        tree.collapse(node)
                    }
                }
            },
        ]
    }

    // MARK: - Context menus (CTX-5)

    private static var menuCases: [SnapshotCase] {
        [
            SnapshotCase(name: "json-context-menu", size: menuSize) {
                let model = JSONTreePreviewFixtures.loadedModel()
                let document = model.documents.first ?? [:]
                return frame(size: menuSize) {
                    JSONTreeMenuPreview(
                        title: "JSON block",
                        items: JSONTreeMenu.documentItems(model: model, document: document)
                    )
                }
            },

            SnapshotCase(name: "json-context-menu-multi-selection", size: menuSize) {
                let model = JSONTreePreviewFixtures.loadedModel()
                model.selection = Set(
                    model.documents.enumerated().map { DocumentKey(document: $0.element, index: $0.offset) }
                )
                let document = model.documents.first ?? [:]
                return frame(size: menuSize) {
                    JSONTreeMenuPreview(
                        title: "JSON block · 3 selected",
                        items: JSONTreeMenu.documentItems(model: model, document: document)
                    )
                }
            },

            SnapshotCase(name: "tree-context-menu", size: nodeMenuSize) {
                let model = JSONTreePreviewFixtures.loadedModel()
                let document = model.documents.first ?? [:]
                let path = BSONFieldPath().appending(key: "items").appending(index: 0).appending(key: "sku")
                return frame(size: nodeMenuSize) {
                    JSONTreeMenuPreview(
                        title: "Tree node · items[0].sku",
                        items: JSONTreeMenu.nodeItems(
                            model: model,
                            document: document,
                            value: path.value(in: document) ?? "SKU-1000",
                            path: path
                        )
                    )
                }
            },

            SnapshotCase(name: "tree-context-menu-read-only", size: nodeMenuSize) {
                let model = JSONTreePreviewFixtures.loadedModel(readOnly: true)
                let document = model.documents.first ?? [:]
                let path = BSONFieldPath().appending(key: "customer").appending(key: "tier")
                return frame(size: nodeMenuSize) {
                    JSONTreeMenuPreview(
                        title: "Tree node · read-only connection",
                        items: JSONTreeMenu.nodeItems(
                            model: model,
                            document: document,
                            value: path.value(in: document) ?? "bronze",
                            path: path
                        )
                    )
                }
            },
        ]
    }
}

// MARK: - Menu preview

/// Draws a CTX-5 item list the way the real context menu shows it, so the snapshot proves that
/// every item exists, that destructive items are red, and that disabled items carry a reason.
///
/// AppKit menus cannot be rasterised by `ImageRenderer`, and a menu whose items are only ever
/// built inline could not be inspected at all — which is exactly why ``JSONTreeMenuItem`` is data.
struct JSONTreeMenuPreview: View {

    let title: String
    let items: [JSONTreeMenuItem]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(Theme.sectionLabel)
                .foregroundColor(Theme.textTertiary)
                .padding(.horizontal, Theme.gutterTight)
                .padding(.vertical, Theme.gapInline)

            ForEach(items) { item in
                switch item.kind {
                case .separator:
                    Rectangle()
                        .fill(Theme.borderHairline)
                        .frame(height: Theme.hairline)
                        .padding(.vertical, Theme.step1)
                case .action, .destructive:
                    HStack(spacing: Theme.gapInline) {
                        Text(item.title)
                            .font(Theme.body)
                            .foregroundColor(color(for: item))
                        Spacer(minLength: Theme.gapInline)
                        if let hint = item.shortcutText {
                            KeyHint(hint)
                        }
                    }
                    .padding(.horizontal, Theme.gutterTight)
                    .frame(height: Theme.sidebarRowHeight, alignment: .leading)
                    .help(item.disabledReason ?? item.title)
                }
            }

            // Every distinct tooltip, not just the first: a read-only connection and a missing
            // editing module disable different items for different, both-true reasons.
            ForEach(distinctReasons, id: \.self) { reason in
                Text(reason)
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, Theme.gutterTight)
                    .padding(.top, Theme.gapInline)
            }
        }
        .padding(.vertical, Theme.gapInline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .fill(Theme.contentBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.borderStrong, lineWidth: Theme.hairline)
        )
        .padding(Theme.gutterTight)
    }

    private var distinctReasons: [String] {
        var seen: Set<String> = []
        return items.compactMap(\.disabledReason).filter { seen.insert($0).inserted }
    }

    private func color(for item: JSONTreeMenuItem) -> Color {
        guard item.isEnabled else { return Theme.textTertiary }
        return item.kind == .destructive ? Theme.destructive : Theme.textPrimary
    }
}
