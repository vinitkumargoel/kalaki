import Foundation
import MongoKitten

// MARK: - Block

/// One document in the JSON view (VIEW-3 "one document per block with separators").
struct JSONBlock: Identifiable, Sendable {

    let key: DocumentKey
    /// Position in the page, 1-based — the number drawn in the block header.
    let ordinal: Int
    let document: BSONDocument
    /// Wire size of the document. Cheap (it is the buffer's readable byte count) and honest, which
    /// is what the VIEW-6 gate label quotes.
    let byteCount: Int
    /// `_id: ObjectId("…")`, drawn beside the chevron when the block is collapsed.
    let summary: String

    var id: DocumentKey { key }

    /// `4.8 MB` — the size shown on the "Show full document" button.
    var byteText: String { BSONBridge.byteCountText(byteCount) }
}

// MARK: - Model

/// State for the JSON result view: which blocks exist, how much of each is rendered, and the
/// ⌘F find session over them.
///
/// # Why rendering is split in two
///
/// Every block is rendered twice at most. The **preview** pass is bounded by
/// ``JSONSyntaxRenderer/previewCharacterBudget`` and runs synchronously for the whole page the
/// moment the page changes — 50 documents × 4 000 characters is a few milliseconds even when one
/// of those documents is 5 MB, because the budget is checked inside oversized string values as
/// well as between fields. The **full** pass is opt-in (VIEW-6's "Show full document" gate, or
/// opening the find bar) and always runs on a background task, because that one really can cost
/// seconds on `playground.monster`.
///
/// Nothing here fabricates data: blocks come from ``DocumentsModel/documents``, which only ever
/// holds what `MongoSession` returned.
@MainActor
final class DocumentJSONModel: ObservableObject {

    // MARK: Published state

    @Published private(set) var blocks: [JSONBlock] = []

    /// Blocks whose body is hidden (VIEW-3 per-document collapse).
    @Published private(set) var collapsed: Set<DocumentKey> = []

    /// Bounded renders, one per block, always present once ``sync(with:)`` has run.
    @Published private(set) var previews: [DocumentKey: RenderedJSON] = [:]

    /// Complete renders for the blocks whose gate the user opened (or that find needed).
    @Published private(set) var fullRenders: [DocumentKey: RenderedJSON] = [:]

    /// Blocks with a full render in flight — the block shows a "Rendering…" row.
    @Published private(set) var rendering: Set<DocumentKey> = []

    /// The ⌘F session (VIEW-3 find-in-results).
    @Published private(set) var find = DocumentFindSession()

    // MARK: Dependencies

    private let settingsStore: SettingsStore
    private var renderTasks: [DocumentKey: Task<Void, Never>] = [:]
    /// Identity of the page the current blocks were built from.
    private var pageSignature: String?
    /// SET-4 rules captured at the last ``sync(with:)``, so a deferred full render paints exactly
    /// like the preview it replaces.
    private var displaySettings: DisplaySettings = .default

    init(settings: SettingsStore? = nil) {
        let store = settings ?? .shared
        self.settingsStore = store
        self.displaySettings = store.displaySettings
    }

    /// Cancels every background render. Called when the tab's JSON view goes away.
    func stop() {
        for task in renderTasks.values { task.cancel() }
        renderTasks.removeAll()
        rendering.removeAll()
    }

    // MARK: - Page synchronisation

    /// Identity of a page: window plus contents. `executionMS` changes on every run, so a re-run
    /// that happens to return identical documents still refreshes the blocks.
    static func signature(for model: DocumentsModel) -> String {
        guard let page = model.page else { return "none" }
        return "\(page.page.skip)/\(page.docs.count)/\(page.executionMS)/\(model.displaySettings.hashValue)"
    }

    /// Rebuilds the blocks when the page (or a SET-4 display rule) changed. Cheap and idempotent,
    /// so the view can call it from `onAppear` and from `onChange`.
    func sync(with model: DocumentsModel) {
        let signature = DocumentJSONModel.signature(for: model)
        guard signature != pageSignature else { return }
        pageSignature = signature

        let settings = model.displaySettings
        displaySettings = settings
        let documents = model.documents
        var blocks: [JSONBlock] = []
        blocks.reserveCapacity(documents.count)
        var previews: [DocumentKey: RenderedJSON] = [:]

        for (index, document) in documents.enumerated() {
            let key = DocumentKey(document: document, index: index)
            blocks.append(
                JSONBlock(
                    key: key,
                    ordinal: index + 1,
                    document: document,
                    byteCount: document.makeByteBuffer().readableBytes,
                    summary: DocumentJSONModel.summary(of: document, settings: settings)
                )
            )
            previews[key] = JSONSyntaxRenderer.render(
                document: document,
                settings: settings,
                characterBudget: JSONSyntaxRenderer.previewCharacterBudget
            )
        }

        let keys = Set(blocks.map(\.key))
        for (key, task) in renderTasks where !keys.contains(key) {
            task.cancel()
            renderTasks[key] = nil
        }
        self.blocks = blocks
        self.previews = previews
        // Expansion state survives paging for documents that are still on screen (VIEW-3/4).
        collapsed.formIntersection(keys)
        fullRenders = fullRenders.filter { keys.contains($0.key) }
        rendering.formIntersection(keys)
        // Every preview above was re-rendered, so line ids have been reissued: a fold range from
        // the previous page would hide the wrong lines of this one.
        invalidateFolds(keeping: keys)

        recomputeMatches()
        if find.isPresented { requestFullRendersForFind() }
    }

    /// `_id: ObjectId("68a1e9b8…5c77de") · 12 fields`.
    static func summary(of document: BSONDocument, settings: DisplaySettings) -> String {
        let fields = document.count == 1 ? "1 field" : "\(document.count) fields"
        guard let identifier = document["_id"] else { return "no _id · \(fields)" }
        return "_id: " + BSONBridge.display(identifier, settings: settings) + " · " + fields
    }

    // MARK: - Rendering

    /// The lines a block should draw right now: the full render when there is one, the bounded
    /// preview otherwise.
    func lines(for key: DocumentKey) -> RenderedJSON {
        fullRenders[key] ?? previews[key] ?? .empty
    }

    /// `true` when the preview stopped early, i.e. the VIEW-6 chunk gate applies.
    func isGated(_ key: DocumentKey) -> Bool {
        guard fullRenders[key] == nil else { return false }
        return previews[key]?.isTruncated ?? false
    }

    func isRendering(_ key: DocumentKey) -> Bool { rendering.contains(key) }

    func isCollapsed(_ key: DocumentKey) -> Bool { collapsed.contains(key) }

    /// VIEW-6 "Show full document (2.1 MB)". Always renders off the main actor.
    func showFullDocument(_ block: JSONBlock) {
        guard fullRenders[block.key] == nil, !rendering.contains(block.key) else { return }
        rendering.insert(block.key)
        let settings = displaySettings
        let document = block.document
        let key = block.key
        renderTasks[key] = Task { [weak self] in
            let rendered = await Task.detached(priority: .userInitiated) {
                JSONSyntaxRenderer.render(document: document, settings: settings)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.rendering.remove(key)
            self.renderTasks[key] = nil
            self.fullRenders[key] = rendered
            // The block now draws the full render instead of the preview, so its line ids — and
            // therefore its folds — are new.
            self.foldCache[key] = nil
            self.collapsedLines[key] = nil
            self.recomputeMatches()
        }
    }

    // MARK: - Collapse (VIEW-3)

    /// Chevron click. ⌥/⌘-click (`all: true`) applies the new state to every block.
    func toggleCollapse(_ key: DocumentKey, all: Bool = false) {
        let willCollapse = !collapsed.contains(key)
        if all {
            collapsed = willCollapse ? Set(blocks.map(\.key)) : []
        } else if willCollapse {
            collapsed.insert(key)
        } else {
            collapsed.remove(key)
        }
    }

    var allCollapsed: Bool { !blocks.isEmpty && collapsed.count == blocks.count }

    func setAllCollapsed(_ collapsed: Bool) {
        self.collapsed = collapsed ? Set(blocks.map(\.key)) : []
    }

    // MARK: - Folding within a document (VIEW-3)

    /// Which `{`/`[` lines the user has folded shut, per document.
    @Published private(set) var collapsedLines: [DocumentKey: Set<Int>] = [:]

    /// Fold ranges are a pure function of a render, so they are derived once per render rather
    /// than on every line's body — a 4 000-character preview is ~200 lines and SwiftUI asks each
    /// of them what to draw far more often than the render changes.
    private var foldCache: [DocumentKey: [Int: Int]] = [:]

    func foldRanges(for key: DocumentKey) -> [Int: Int] {
        if let cached = foldCache[key] { return cached }
        let ranges = JSONFold.ranges(in: lines(for: key).lines)
        foldCache[key] = ranges
        return ranges
    }

    /// The lines this block should actually draw, with folded blocks removed.
    func visibleLines(for key: DocumentKey) -> [JSONLine] {
        let all = lines(for: key).lines
        guard let folded = collapsedLines[key], !folded.isEmpty else { return all }
        return JSONFold.visibleLines(all, collapsed: folded, ranges: foldRanges(for: key))
    }

    func isLineCollapsed(key: DocumentKey, lineID: Int) -> Bool {
        collapsedLines[key]?.contains(lineID) ?? false
    }

    /// Chevron click on a `{`/`[` line inside a document.
    func toggleLineCollapse(key: DocumentKey, lineID: Int) {
        var folded = collapsedLines[key] ?? []
        if folded.contains(lineID) { folded.remove(lineID) } else { folded.insert(lineID) }
        collapsedLines[key] = folded.isEmpty ? nil : folded
    }

    /// Drops derived fold state for documents that are no longer on screen, and for any document
    /// whose render was replaced — a stale fold range would hide the wrong lines.
    func invalidateFolds(keeping keys: Set<DocumentKey>? = nil) {
        if let keys {
            foldCache = foldCache.filter { keys.contains($0.key) }
            collapsedLines = collapsedLines.filter { keys.contains($0.key) }
        } else {
            foldCache = [:]
            collapsedLines = [:]
        }
    }

    // MARK: - Find (⌘F)

    func openFind() {
        find.isPresented = true
        requestFullRendersForFind()
        recomputeMatches()
    }

    func closeFind() {
        find.isPresented = false
    }

    func setFindQuery(_ query: String) {
        find.query = query
        recomputeMatches()
    }

    func nextMatch() { find.step(by: 1) }
    func previousMatch() { find.step(by: -1) }

    /// Searching has to see the whole page, so every gated block gets a full render first.
    private func requestFullRendersForFind() {
        for block in blocks where isGated(block.key) {
            showFullDocument(block)
        }
    }

    /// Rebuilds the match list from the lines that are actually on screen.
    private func recomputeMatches() {
        guard find.isPresented, !find.query.isEmpty else {
            find.apply(matches: [])
            return
        }
        var matches: [DocumentFindMatch] = []
        for block in blocks {
            let rendered = lines(for: block.key)
            for line in rendered.lines {
                for range in DocumentFindSession.ranges(of: find.query, in: line.text) {
                    matches.append(
                        DocumentFindMatch(
                            key: block.key,
                            blockOrdinal: block.ordinal,
                            lineID: line.id,
                            start: range.location,
                            length: range.length
                        )
                    )
                }
            }
        }
        find.apply(matches: matches)
    }

    /// Highlight ranges (in logical-line character offsets) for one line, plus which of them is the
    /// current match.
    func highlights(key: DocumentKey, lineID: Int) -> [DocumentFindHighlight] {
        guard find.isPresented, !find.matches.isEmpty else { return [] }
        let current = find.currentMatch
        return find.matches
            .filter { $0.key == key && $0.lineID == lineID }
            .map {
                DocumentFindHighlight(
                    start: $0.start,
                    length: $0.length,
                    isCurrent: $0 == current
                )
            }
    }

    // MARK: - Verification seam

    /// Installs a finished full render without a background task, so a snapshot can show a
    /// gated block already open. Never called from app code.
    func installPreviewRender(_ rendered: RenderedJSON, for key: DocumentKey) {
        fullRenders[key] = rendered
        rendering.remove(key)
        recomputeMatches()
    }

    /// Marks a block as mid-render, for the "Rendering…" snapshot.
    func installRenderingState(_ key: DocumentKey) {
        rendering.insert(key)
    }
}
