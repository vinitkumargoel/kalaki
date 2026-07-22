import Foundation
import MongoKitten

// MARK: - Node identity

/// Identity of a tree node: which document, and where inside it.
///
/// Keyed by ``DocumentKey`` rather than by row position so expansion survives a re-query or a
/// sort change as long as the document itself is still on the page (VIEW-4 "state preserved while
/// paging within the tab where doc ids persist").
struct TreeNodeID: Hashable, Sendable {
    let document: DocumentKey
    /// `""` for the document root, otherwise the dot/bracket path.
    let path: String
}

/// What a node holds — the counts are what the `{4}` / `[4]` badges show.
enum TreeNodeKind: Hashable, Sendable {
    case object(count: Int)
    case array(count: Int)
    case scalar

    var isContainer: Bool {
        switch self {
        case .object(let count), .array(let count): return count > 0
        case .scalar: return false
        }
    }

    /// `{4}` / `[4]`, or `nil` for a scalar.
    var badge: String? {
        switch self {
        case .object(let count): return "{\(count)}"
        case .array(let count): return "[\(count)]"
        case .scalar: return nil
        }
    }
}

/// One row's worth of document structure.
struct TreeNode: Identifiable, Sendable {
    let id: TreeNodeID
    /// Index of the owning document in the page, so the row can address the whole document.
    let documentIndex: Int
    let depth: Int
    /// Field name, array index, or the root's `_id` summary.
    let label: String
    let path: BSONFieldPath
    let value: Primitive
    let kind: TreeNodeKind
    var isRoot: Bool { path.isEmpty }
}

/// A drawn row: a node, or the "Show N more" continuation of a very wide container.
enum TreeRow: Identifiable, Sendable {
    case node(TreeNode)
    case more(parent: TreeNodeID, depth: Int, remaining: Int)

    var id: String {
        switch self {
        case .node(let node): return node.id.document.rawValue + "|" + node.id.path
        case .more(let parent, _, _): return parent.document.rawValue + "|" + parent.path + "|more"
        }
    }

    var node: TreeNode? {
        if case .node(let node) = self { return node }
        return nil
    }

    var depth: Int {
        switch self {
        case .node(let node): return node.depth
        case .more(_, let depth, _): return depth
        }
    }
}

// MARK: - Model

/// State for the tree result view (VIEW-4).
///
/// # Laziness
///
/// Children are materialised the first time a node is expanded and cached afterwards, and a
/// container wider than ``childBatchSize`` reveals its children in batches behind a "Show N more"
/// row. That is what keeps `playground.wide_docs` (201 fields), `playground.monster` (a 5 MB
/// document) and `playground.deep_nesting` (40 levels) all instant: the tree never walks more of
/// the BSON than is on screen.
@MainActor
final class DocumentTreeModel: ObservableObject {

    /// Children revealed per batch before the "Show N more" row appears.
    static let childBatchSize = 200

    // MARK: Published state

    @Published private(set) var rows: [TreeRow] = []
    @Published private(set) var expanded: Set<TreeNodeID> = []
    /// Index into ``rows`` that the keyboard is on. `nil` before the first interaction.
    @Published var focusedIndex: Int?

    // MARK: Storage

    private var roots: [TreeNode] = []
    private var childrenCache: [TreeNodeID: [TreeNode]] = [:]
    private var revealed: [TreeNodeID: Int] = [:]
    private var settingsStore: SettingsStore
    private var toasts: ToastCenter
    private var pageSignature: String?
    /// Documents that have already had their SET-4 auto-expansion applied.
    private var autoExpanded: Set<DocumentKey> = []

    init(settings: SettingsStore? = nil, toasts: ToastCenter? = nil) {
        self.settingsStore = settings ?? .shared
        self.toasts = toasts ?? .shared
    }

    /// SET-4 "max auto-expanded tree depth", also the cap on ⌥→ deep expansion.
    var autoExpandDepth: Int { max(0, settingsStore.maxAutoExpandedTreeDepth) }

    // MARK: - Page synchronisation

    static func signature(for model: DocumentsModel) -> String {
        guard let page = model.page else { return "none" }
        return "\(page.page.skip)/\(page.docs.count)/\(page.executionMS)/\(model.displaySettings.hashValue)"
    }

    func sync(with model: DocumentsModel) {
        let signature = DocumentTreeModel.signature(for: model)
        guard signature != pageSignature else { return }
        pageSignature = signature

        let settings = model.displaySettings
        var roots: [TreeNode] = []
        roots.reserveCapacity(model.documents.count)
        for (index, document) in model.documents.enumerated() {
            let key = DocumentKey(document: document, index: index)
            roots.append(
                TreeNode(
                    id: TreeNodeID(document: key, path: ""),
                    documentIndex: index,
                    depth: 0,
                    label: DocumentJSONModel.summary(of: document, settings: settings),
                    path: .root,
                    value: document,
                    kind: .object(count: document.count)
                )
            )
        }
        self.roots = roots

        // Drop state for documents that left the page; keep it for those that stayed.
        let keys = Set(roots.map(\.id.document))
        expanded = expanded.filter { keys.contains($0.document) }
        childrenCache = childrenCache.filter { keys.contains($0.key.document) }
        revealed = revealed.filter { keys.contains($0.key.document) }
        autoExpanded.formIntersection(keys)

        for root in roots where !autoExpanded.contains(root.id.document) {
            autoExpanded.insert(root.id.document)
            autoExpand(root, remainingDepth: autoExpandDepth)
        }

        rebuildRows()
        focusSelection(model)
    }

    /// VIEW-4 "auto-expand first level per SET-4 default depth".
    private func autoExpand(_ node: TreeNode, remainingDepth: Int) {
        guard remainingDepth > 0, node.kind.isContainer else { return }
        expanded.insert(node.id)
        for child in children(of: node) {
            autoExpand(child, remainingDepth: remainingDepth - 1)
        }
    }

    // MARK: - Children

    /// Materialises (and caches) the children of a container node.
    func children(of node: TreeNode) -> [TreeNode] {
        if let cached = childrenCache[node.id] { return cached }
        guard let container = node.value as? Document else { return [] }

        var children: [TreeNode] = []
        children.reserveCapacity(container.count)
        if container.isArray {
            for (index, pair) in container.pairs.enumerated() {
                let path = node.path.appending(index: index)
                children.append(
                    TreeNode(
                        id: TreeNodeID(document: node.id.document, path: path.text),
                        documentIndex: node.documentIndex,
                        depth: node.depth + 1,
                        label: String(index),
                        path: path,
                        value: pair.value,
                        kind: DocumentTreeModel.kind(of: pair.value)
                    )
                )
            }
        } else {
            for pair in container.pairs {
                let path = node.path.appending(key: pair.key)
                children.append(
                    TreeNode(
                        id: TreeNodeID(document: node.id.document, path: path.text),
                        documentIndex: node.documentIndex,
                        depth: node.depth + 1,
                        label: pair.key,
                        path: path,
                        value: pair.value,
                        kind: DocumentTreeModel.kind(of: pair.value)
                    )
                )
            }
        }
        childrenCache[node.id] = children
        return children
    }

    static func kind(of value: Primitive) -> TreeNodeKind {
        guard let document = value as? Document else { return .scalar }
        return document.isArray ? .array(count: document.count) : .object(count: document.count)
    }

    // MARK: - Expansion

    func isExpanded(_ id: TreeNodeID) -> Bool { expanded.contains(id) }

    func toggle(_ node: TreeNode) {
        if expanded.contains(node.id) {
            collapse(node)
        } else {
            expand(node)
        }
    }

    func expand(_ node: TreeNode) {
        guard node.kind.isContainer else { return }
        expanded.insert(node.id)
        rebuildRows()
    }

    func collapse(_ node: TreeNode) {
        expanded.remove(node.id)
        rebuildRows()
    }

    /// ⌥→ — expands this node and everything beneath it, capped at the SET-4 depth so a 40-level
    /// document can never be flattened into thousands of rows by one keystroke.
    func deepExpand(_ node: TreeNode) {
        autoExpand(node, remainingDepth: max(1, autoExpandDepth))
        rebuildRows()
    }

    /// "Show N more" — reveals the next batch of a wide container's children.
    func revealMore(_ id: TreeNodeID) {
        revealed[id] = (revealed[id] ?? DocumentTreeModel.childBatchSize) + DocumentTreeModel.childBatchSize
        rebuildRows()
    }

    // MARK: - Flattening

    func rebuildRows() {
        var rows: [TreeRow] = []
        for root in roots {
            append(node: root, into: &rows)
        }
        self.rows = rows
        if let focusedIndex, focusedIndex >= rows.count {
            self.focusedIndex = rows.isEmpty ? nil : rows.count - 1
        }
    }

    private func append(node: TreeNode, into rows: inout [TreeRow]) {
        rows.append(.node(node))
        guard expanded.contains(node.id), node.kind.isContainer else { return }
        let all = children(of: node)
        let limit = revealed[node.id] ?? DocumentTreeModel.childBatchSize
        for child in all.prefix(limit) {
            append(node: child, into: &rows)
        }
        if all.count > limit {
            rows.append(.more(parent: node.id, depth: node.depth + 1, remaining: all.count - limit))
        }
    }

    // MARK: - Keyboard (VIEW-4)

    func focus(index: Int) {
        guard rows.indices.contains(index) else { return }
        focusedIndex = index
    }

    /// Bounds-checked read; the page can shrink under the tree between a keystroke and a redraw.
    func row(at index: Int) -> TreeRow? {
        rows.indices.contains(index) ? rows[index] : nil
    }

    var focusedRow: TreeRow? {
        guard let focusedIndex else { return nil }
        return row(at: focusedIndex)
    }

    func moveFocus(by offset: Int) {
        guard !rows.isEmpty else { return }
        let current = focusedIndex ?? (offset > 0 ? -1 : rows.count)
        focusedIndex = min(max(0, current + offset), rows.count - 1)
    }

    /// → : expand a collapsed container, otherwise step into it.
    func expandOrDescend() {
        guard let index = focusedIndex, let node = row(at: index)?.node else {
            moveFocus(by: 1)
            return
        }
        if node.kind.isContainer, !expanded.contains(node.id) {
            expand(node)
        } else {
            moveFocus(by: 1)
        }
    }

    /// ← : collapse an expanded container, otherwise step out to the parent row.
    func collapseOrAscend() {
        guard let index = focusedIndex, let node = row(at: index)?.node else {
            moveFocus(by: -1)
            return
        }
        if node.kind.isContainer, expanded.contains(node.id) {
            collapse(node)
        } else if node.depth > 0 {
            var cursor = index - 1
            while cursor >= 0 {
                if rows[cursor].depth < node.depth {
                    focusedIndex = cursor
                    return
                }
                cursor -= 1
            }
        }
    }

    /// ⌥→ on the focused row.
    func deepExpandFocused() {
        guard let node = focusedRow?.node else { return }
        deepExpand(node)
    }

    // MARK: - Selection

    /// Clicking or focusing a row selects its document, so ⌘1–3 keep the same document in view.
    func select(_ node: TreeNode, in model: DocumentsModel) {
        model.selection = [node.id.document]
    }

    /// Puts the keyboard on the selected document's root row after a page or selection change.
    func focusSelection(_ model: DocumentsModel) {
        guard let key = model.selection.first else { return }
        if let index = rows.firstIndex(where: { $0.node?.id == TreeNodeID(document: key, path: "") }) {
            focusedIndex = index
        }
    }

    // MARK: - Edit hook (↩)

    /// ↩ on a row asks the editing module to open the document (CRUD-2).
    ///
    /// When that module is absent — or the connection is read-only — the keystroke says so
    /// instead of doing nothing silently.
    func beginEdit(_ node: TreeNode, in model: DocumentsModel) {
        if let reason = DocumentActionsRegistry.unavailableReason(readOnly: model.isReadOnly) {
            toasts.warning(reason)
            return
        }
        guard let provider = DocumentActionsRegistry.provider,
              let document = document(for: node, in: model) else { return }
        provider.editDocument(
            DocumentActionRequest(
                model: model,
                documents: [document],
                fieldPath: node.path.isEmpty ? nil : node.path.dotNotation
            )
        )
    }

    /// The document a row belongs to.
    func document(for node: TreeNode, in model: DocumentsModel) -> BSONDocument? {
        let documents = model.documents
        guard documents.indices.contains(node.documentIndex) else { return nil }
        return documents[node.documentIndex]
    }
}
