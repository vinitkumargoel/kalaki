import AppKit
import SwiftUI

/// The tree result view (VIEW-4): one expandable outline per document, keyboard-navigable, with
/// the same BSON colours the table and the JSON view use.
///
/// Layout follows design 1b's document inspector — 22 pt rows, 14 pt per nesting level, 9 pt
/// chevrons, `{4}` / `[4]` counts in the muted grey.
struct DocumentTreeView: View {

    @ObservedObject var model: DocumentsModel
    @StateObject private var tree: DocumentTreeModel
    @FocusState private var focused: Bool

    /// Snapshot rendering: `ImageRenderer` cannot rasterise a live `ScrollView`'s lazily
    /// materialised content, so the same rows are laid out in a plain stack instead.
    /// See `EnvironmentValues.documentsStaticRendering`; the running app never sets it.
    @Environment(\.documentsStaticRendering) private var staticRendering

    init(model: DocumentsModel) {
        self.model = model
        _tree = StateObject(wrappedValue: DocumentTreeModel())
    }

    /// Direct initialiser for snapshots and self-tests that pre-build the tree model.
    init(model: DocumentsModel, tree: DocumentTreeModel) {
        self.model = model
        _tree = StateObject(wrappedValue: tree)
    }

    var body: some View {
        surface
        .background(Theme.contentBackground)
        .focusable(!staticRendering)
        .focusEffectDisabled()
        .focused($focused)
        .onAppear {
            tree.sync(with: model)
            if !staticRendering { focused = true }
        }
        .onChange(of: DocumentTreeModel.signature(for: model)) { tree.sync(with: model) }
        .onChange(of: model.selection) { tree.focusSelection(model) }
        .onKeyPress(phases: [.down, .repeat]) { press in handle(press) }
        .appAction(.copyDocument, enabled: !model.selectedDocuments.isEmpty) {
            JSONTreeCopy.copyDocuments(model.selectedDocuments, settings: model.displaySettings)
        }
        .appAction(.copyValue, enabled: tree.focusedRow?.node != nil) {
            guard let node = tree.focusedRow?.node else { return }
            JSONTreeCopy.copyValue(node.value, settings: model.displaySettings)
        }
        .appAction(.copyFieldPath, enabled: tree.focusedRow?.node.map { !$0.path.isEmpty } ?? false) {
            guard let node = tree.focusedRow?.node else { return }
            JSONTreeCopy.copyFieldPath(node.path)
        }
        .appAction(.copyCanonicalJSON, enabled: focusedDocument != nil) {
            guard let document = focusedDocument else { return }
            JSONTreeCopy.copyCanonical(document)
        }
        .appAction(.copyDocumentID, enabled: focusedDocument != nil) {
            guard let document = focusedDocument else { return }
            JSONTreeCopy.copyIdentifier(document)
        }
        .appAction(.editSelection, enabled: canMutate) {
            guard let node = tree.focusedRow?.node else { return }
            tree.beginEdit(node, in: model)
        }
        .appAction(.deleteSelection, enabled: canMutate) {
            guard let provider = DocumentActionsRegistry.provider,
                  let document = focusedDocument else { return }
            provider.deleteDocuments(DocumentActionRequest(model: model, documents: [document]))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tree view of \(model.namespaceText)")
    }

    /// The document the focused row belongs to — the target of the document-scoped shortcuts.
    private var focusedDocument: BSONDocument? {
        guard let node = tree.focusedRow?.node else { return nil }
        return tree.document(for: node, in: model)
    }

    /// ⌘E / ⌫ only fire when the editing module is installed and the connection is writable, which
    /// is exactly when the matching context-menu items are enabled.
    private var canMutate: Bool {
        focusedDocument != nil && JSONTreeMenu.mutationReason(model) == nil
    }

    // MARK: - Rows

    @ViewBuilder
    private var surface: some View {
        if staticRendering {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(tree.rows.enumerated()), id: \.element.id) { index, row in
                    rowView(row, index: index)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.vertical, Theme.spacing4)
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(tree.rows.enumerated()), id: \.element.id) { index, row in
                            rowView(row, index: index)
                                .id(row.id)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, Theme.spacing4)
                }
                .onChange(of: tree.focusedIndex) { scrollToFocus(proxy) }
            }
        }
    }

    @ViewBuilder
    private func rowView(_ row: TreeRow, index: Int) -> some View {
        switch row {
        case .node(let node):
            DocumentTreeRowView(
                model: model,
                tree: tree,
                node: node,
                isFocused: tree.focusedIndex == index,
                isSelected: model.selection.contains(node.id.document),
                onSelect: {
                    tree.focus(index: index)
                    tree.select(node, in: model)
                },
                rowIndex: index
            )
        case .more(let parent, let depth, let remaining):
            Button {
                tree.revealMore(parent)
            } label: {
                HStack(spacing: Theme.spacing6) {
                    Image(systemName: "ellipsis.circle")
                        .font(Theme.uiFixed(9))
                    Text("Show \(remaining) more")
                        .font(Theme.caption)
                }
                .foregroundColor(Theme.textSecondary)
                .padding(.leading, DocumentTreeRowView.indentStep * CGFloat(depth) + Theme.spacing12)
                .frame(height: DocumentTreeRowView.rowHeight, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Show the next \(min(remaining, DocumentTreeModel.childBatchSize)) children")
            .accessibilityLabel("Show \(remaining) more children")
        }
    }

    // MARK: - Keyboard (VIEW-4)

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        switch press.key {
        case .upArrow:
            tree.moveFocus(by: -1)
            selectFocused()
            return .handled
        case .downArrow:
            tree.moveFocus(by: 1)
            selectFocused()
            return .handled
        case .rightArrow:
            if press.modifiers.contains(.option) {
                tree.deepExpandFocused()
            } else {
                tree.expandOrDescend()
            }
            selectFocused()
            return .handled
        case .leftArrow:
            tree.collapseOrAscend()
            selectFocused()
            return .handled
        case .return:
            guard let node = tree.focusedRow?.node else { return .ignored }
            tree.beginEdit(node, in: model)
            return .handled
        case .space:
            guard let node = tree.focusedRow?.node else { return .ignored }
            tree.toggle(node)
            return .handled
        // ⌫ (KEY). Bound here, not on the menu item: a modifier-free menu key equivalent is
        // matched ahead of the responder chain and would delete documents mid-typing.
        case .delete:
            guard canMutate,
                  let provider = DocumentActionsRegistry.provider,
                  let document = focusedDocument else { return .ignored }
            provider.deleteDocuments(DocumentActionRequest(model: model, documents: [document]))
            return .handled
        default:
            return .ignored
        }
    }

    private func selectFocused() {
        guard let node = tree.focusedRow?.node else { return }
        tree.select(node, in: model)
    }

    private func scrollToFocus(_ proxy: ScrollViewProxy) {
        guard let index = tree.focusedIndex, let row = tree.row(at: index) else { return }
        proxy.scrollTo(row.id, anchor: nil)
    }
}

// MARK: - Module

/// Installs the tree rendering into the ⌘3 slot of the result-view switcher (VIEW-1).
enum DocumentTreeModule {

    @MainActor
    static func install() {
        DocumentResultViewRegistry.register(.tree) { model in
            AnyView(DocumentTreeView(model: model))
        }
    }
}

#Preview("Tree view") {
    DocumentTreeView(model: JSONTreePreviewFixtures.loadedModel())
        .frame(width: 900, height: 520)
}
