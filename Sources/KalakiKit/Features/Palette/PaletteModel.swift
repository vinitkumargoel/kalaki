import AppKit
import Combine
import Foundation

/// The ⌘K overlay's controller (PAL-1).
///
/// One instance per window host. It owns the assembled index, the live query, the grouped
/// results and the keyboard selection; the view is a pure function of its published state, which
/// is what lets the self-tests drive a complete round trip — open, type, arrow, ↩ — with no UI.
///
/// Performance contract (T27 acceptance), measured rather than assumed:
/// * ``lastOpenMS`` — index assembly + first filter, must stay under 100 ms.
/// * ``lastFilterMS`` — one keystroke over the whole index, must stay under 16 ms at 2 000 entries.
@MainActor
final class PaletteModel: ObservableObject {

    // MARK: Published state

    /// Live search text. Every mutation re-filters synchronously.
    @Published var query: String = "" {
        didSet {
            guard query != oldValue else { return }
            applyQuery()
        }
    }

    /// Grouped, capped, relevance-ordered results.
    @Published private(set) var groups: [PaletteGroup] = []

    /// Keyboard selection; always one of ``flatResults`` while there is anything to select.
    @Published private(set) var selectedID: String?

    /// The entry currently doing async work (connecting), for the inline progress row.
    @Published private(set) var busyEntryID: String?

    /// Inline failure text shown under the results (STATE-3), e.g. a failed connect.
    @Published private(set) var inlineError: String?

    /// Measured cost of the last ``open(context:)``, in milliseconds.
    @Published private(set) var lastOpenMS: Double = 0

    /// Measured cost of the last keystroke, in milliseconds.
    @Published private(set) var lastFilterMS: Double = 0

    // MARK: Collaborators

    private let namespaceIndex: PaletteNamespaceIndex
    private let mru: PaletteMRUStore
    private let profiles: ProfilesStore
    private let hub: SessionHub
    private let toasts: ToastCenter

    /// Section membership of one indexed row, as trivial values — no reference counting.
    private struct ScanRow {
        let slot: Int32
        let weight: Int32
    }

    private var context = PaletteContext()
    private var index: [PaletteEntry] = []
    private var scanTokens: [PaletteFuzzy.Tokens] = []
    private var scanRows: [ScanRow] = []
    private var cancellables: Set<AnyCancellable> = []
    private var connectTask: Task<Void, Never>?

    init(
        namespaceIndex: PaletteNamespaceIndex? = nil,
        mru: PaletteMRUStore? = nil,
        profiles: ProfilesStore? = nil,
        hub: SessionHub? = nil,
        toasts: ToastCenter? = nil
    ) {
        self.namespaceIndex = namespaceIndex ?? .shared
        self.mru = mru ?? .shared
        self.profiles = profiles ?? .shared
        self.hub = hub ?? .shared
        self.toasts = toasts ?? .shared
    }

    // MARK: - Derived state

    /// Results in draw order — this is the ↑↓ ring.
    var flatResults: [PaletteResult] { groups.flatMap(\.results) }

    var isEmptyResult: Bool { groups.isEmpty }

    var selectedResult: PaletteResult? {
        guard let selectedID else { return nil }
        return flatResults.first { $0.id == selectedID }
    }

    /// How many rows the index holds right now — the number the performance cases assert on.
    var indexedCount: Int { index.count }

    /// Background namespace refresh is in flight.
    var isRefreshing: Bool { namespaceIndex.isRefreshing }

    /// A background failure from the namespace index, when the palette itself has none.
    var backgroundError: String? { inlineError ?? namespaceIndex.lastError }

    /// `true` when ⌘↩ does something different for the selection.
    var selectionSupportsNewTab: Bool { selectedResult?.entry.payload.supportsNewTab ?? false }

    // MARK: - Opening

    /// Assembles the index for `context` and applies the current query.
    ///
    /// Namespace rows are already tokenized by ``PaletteNamespaceIndex``; only the command rows
    /// are built here, which is why this stays far inside the 100 ms budget even with thousands
    /// of namespaces.
    func open(context: PaletteContext) {
        let start = DispatchTime.now().uptimeNanoseconds

        self.context = context
        inlineError = nil
        busyEntryID = nil
        query = ""
        rebuildIndex()
        applyQuery()

        lastOpenMS = Self.milliseconds(since: start)

        // Live data, refreshed behind the already-visible overlay.
        namespaceIndex.refreshAll()
        observeIndex()
    }

    /// Rebuilds the index from the current context. Called on open and whenever the live
    /// namespace index publishes new rows while the overlay is up.
    func rebuildIndex() {
        var entries: [PaletteEntry] = []

        // Namespace rows only make sense where a tab can be opened for them.
        if context.workspace != nil {
            entries.append(contentsOf: namespaceIndex.entries)
        }
        entries.append(contentsOf: namespaceIndex.connectionEntries)
        entries.append(contentsOf: commandEntries())

        index = entries
        rebuildScanTable()
    }

    /// Rebuilds the flat, ARC-free scan table the per-keystroke filter reads.
    ///
    /// Touching a `PaletteEntry` in the hot loop means retaining and releasing its half-dozen
    /// strings and arrays; over 2 000 rows that dominates the keystroke. The filter therefore
    /// walks these two parallel arrays instead and only reaches for the entry once a row has
    /// actually earned a place in a section's shortlist.
    private func rebuildScanTable() {
        scanTokens = index.map(\.tokens)
        scanRows = index.map {
            ScanRow(slot: Int32($0.section.slot), weight: Int32($0.section.weight + $0.bias))
        }
    }

    private func commandEntries() -> [PaletteEntry] {
        PaletteCommandRegistry.available(in: context).map { command in
            let title = command.title(context)
            return PaletteEntry(
                id: "cmd:" + command.id,
                section: .commands,
                title: title,
                symbol: command.symbol,
                shortcutHint: command.shortcutHint,
                accessibilityLabel: "Command, \(title)",
                bias: command.priority,
                payload: .command(command)
            )
        }
    }

    private func observeIndex() {
        guard cancellables.isEmpty else { return }
        namespaceIndex.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.rebuildIndex()
                self.applyQuery(preservingSelection: true)
            }
            .store(in: &cancellables)
    }

    /// Drops observation and cancels in-flight work. Called when the overlay closes.
    func teardown() {
        cancellables.removeAll()
        connectTask?.cancel()
        connectTask = nil
        busyEntryID = nil
        stopKeyMonitor()
    }

    // MARK: - Filtering

    /// Scores the whole index against ``query`` and regroups. Synchronous by design: the budget
    /// is 16 ms and an async hop would cost more than the work.
    func applyQuery(preservingSelection: Bool = false) {
        let start = DispatchTime.now().uptimeNanoseconds

        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let needle = PaletteFuzzy.needleBytes(trimmed)
        let usesMRU = mru.hasRecents

        // Only the top `sectionLimit` rows of each section are ever drawn, so the scan keeps a
        // bounded, already-ordered shortlist per section instead of scoring-then-sorting the whole
        // index. That is what holds a 2 000-entry keystroke inside the 16 ms budget in a debug
        // build: no per-row allocation, no O(n log n) sort, and highlight indices computed only
        // for the two dozen rows that actually survive.
        let limit = PaletteTheme.sectionLimit
        let sectionCount = PaletteSection.allCases.count
        var buckets = [[Candidate]](repeating: [], count: sectionCount)

        // Mirror of "how full is this section's shortlist, and what does its last row score" in
        // plain `Int`s. On a broad query most of the 2 000 rows are rejected, and rejecting them
        // by an integer compare avoids ever touching the candidate arrays — reading a nested
        // `[[Candidate]]` element is a reference-counted copy, which is exactly the traffic that
        // pushed a keystroke past the budget.
        var worstScores = [Int](repeating: Int.min, count: sectionCount)
        var counts = [Int](repeating: 0, count: sectionCount)

        needle.withUnsafeBufferPointer { pin in
            for position in scanTokens.indices {
                guard let base = PaletteFuzzy.score(needle: pin, in: scanTokens[position]) else { continue }
                let row = scanRows[position]
                let slot = Int(row.slot)
                let score = Int(row.weight)
                    + base
                    + (usesMRU ? mru.bonus(for: index[position].id) : 0)

                if counts[slot] >= limit, score < worstScores[slot] { continue }
                Self.insert(Candidate(entry: index[position], score: score), into: &buckets[slot], limit: limit)
                counts[slot] = buckets[slot].count
                worstScores[slot] = buckets[slot][counts[slot] - 1].score
            }
        }

        var built: [PaletteGroup] = []
        for section in PaletteSection.allCases {
            let candidates = buckets[section.slot]
            guard !candidates.isEmpty else { continue }
            let results: [PaletteResult] = candidates.map { candidate in
                let highlight = candidate.entry.tokens.isIndexAligned
                    ? (PaletteFuzzy.match(needle: needle, in: candidate.entry.tokens)?.indices ?? [])
                    : []
                return PaletteResult(entry: candidate.entry, score: candidate.score, highlight: highlight)
            }
            built.append(PaletteGroup(section: section, results: results))
        }

        // Sections themselves are ordered by relevance: the section holding the best row leads.
        // A command's declared priority is discounted here — it settles the order *within*
        // COMMANDS and must never lift the whole section above CONNECTIONS.
        built.sort { lhs, rhs in
            let leftBest = lhs.results.first.map { $0.score - $0.entry.bias } ?? Int.min
            let rightBest = rhs.results.first.map { $0.score - $0.entry.bias } ?? Int.min
            if leftBest != rightBest { return leftBest > rightBest }
            return lhs.section.tieBreak > rhs.section.tieBreak
        }

        groups = built

        let previous = selectedID
        if preservingSelection, let previous, built.contains(where: { $0.results.contains { $0.id == previous } }) {
            selectedID = previous
        } else {
            selectedID = built.first?.results.first?.id
        }

        lastFilterMS = Self.milliseconds(since: start)
    }

    // MARK: - Bounded shortlist

    /// A scored entry on its way into a section's shortlist. Deliberately not a ``PaletteResult``:
    /// highlight indices are the expensive part and are only wanted for rows that make the cut.
    private struct Candidate {
        let entry: PaletteEntry
        let score: Int
    }

    /// Higher score wins; equal scores fall back to title order, so the list is stable.
    private static func isBetter(_ lhs: Candidate, than rhs: Candidate) -> Bool {
        if lhs.score != rhs.score { return lhs.score > rhs.score }
        return lhs.entry.title < rhs.entry.title
    }

    /// Insertion-sorts `candidate` into an already-ordered list capped at `limit`.
    private static func insert(_ candidate: Candidate, into list: inout [Candidate], limit: Int) {
        if list.count >= limit, !isBetter(candidate, than: list[limit - 1]) { return }
        var position = list.count
        while position > 0, isBetter(candidate, than: list[position - 1]) { position -= 1 }
        list.insert(candidate, at: position)
        if list.count > limit { list.removeLast() }
    }

    // MARK: - Keyboard selection (wraps across sections)

    func moveSelection(by delta: Int) {
        let flat = flatResults
        guard !flat.isEmpty else { return }
        guard let current = selectedID, let index = flat.firstIndex(where: { $0.id == current }) else {
            selectedID = delta >= 0 ? flat.first?.id : flat.last?.id
            return
        }
        let next = (index + delta % flat.count + flat.count) % flat.count
        selectedID = flat[next].id
    }

    func select(_ id: String) { selectedID = id }

    // MARK: - Activation

    /// Runs the selection. `inNewTab` is the ⌘↩ variant.
    ///
    /// Returns `true` when the overlay should close; a connect-in-progress row keeps it open so
    /// the user can watch the progress state (T27: "connects then opens … with inline progress
    /// row state").
    @discardableResult
    func activateSelection(inNewTab: Bool = false) -> Bool {
        guard let result = selectedResult else { return false }
        return activate(result.entry, inNewTab: inNewTab)
    }

    @discardableResult
    func activate(_ entry: PaletteEntry, inNewTab: Bool = false) -> Bool {
        inlineError = nil

        switch entry.payload {
        case .collection(let target, _):
            guard let workspace = context.workspace else { return false }
            mru.record(entry.id)
            workspace.openTab(kind: .documents, target: target, inNewTab: inNewTab)
            return true

        case .database(let target):
            guard let workspace = context.workspace else { return false }
            mru.record(entry.id)
            workspace.openTab(kind: .overview, target: target, inNewTab: inNewTab)
            return true

        case .connection(let id):
            return activateConnection(id: id, entryID: entry.id)

        case .command(let command):
            mru.record(entry.id)
            command.run(context)
            return true
        }
    }

    /// A connected profile opens straight away; a disconnected one connects first, with the row
    /// showing progress, and only then opens.
    private func activateConnection(id: UUID, entryID: String) -> Bool {
        guard let profile = profiles.profile(id: id) else {
            inlineError = "That connection no longer exists."
            return false
        }
        mru.record(entryID)

        if hub.state(id: id).isConnected {
            reveal(profile)
            return true
        }

        busyEntryID = entryID
        connectTask?.cancel()
        connectTask = Task { [weak self] in
            guard let self else { return }
            defer { self.busyEntryID = nil }
            do {
                let secret = SecretsStore.shared.secret(profileID: profile.id)
                // Honours the Settings › Connections auto-reconnect preference (CONN-7/STATE-6).
                _ = try await self.hub.connect(
                    profile.mongoTarget(applying: SettingsStore.shared),
                    secret: secret
                )
                if Task.isCancelled { return }
                self.profiles.touch(id: profile.id)
                self.namespaceIndex.refresh(connectionID: profile.id)
                self.reveal(profile)
                self.requestClose?()
            } catch {
                if Task.isCancelled { return }
                let message = (error as? KalakiError)?.errorDescription ?? error.localizedDescription
                self.inlineError = "Could not connect to \(profile.name) — \(message)"
                self.toasts.error("Could not connect to \(profile.name) — \(message)")
            }
        }
        return false
    }

    /// Shows a connected profile in the workspace, or opens a workspace window when the palette
    /// was raised somewhere that has none.
    private func reveal(_ profile: ConnectionProfile) {
        if let workspace = context.workspace {
            workspace.connect(profile)
            workspace.sidebar.selection = .connection(profile.id)
        } else {
            hub.activeConnectionID = profile.id
            AppActions.shared.perform(.newWindow)
        }
    }

    /// Set by the host so an async activation (connect-then-open) can dismiss the overlay.
    var requestClose: (() -> Void)?

    // MARK: - Key ring

    /// AppKit key-code constants the overlay answers to.
    private enum Key {
        static let escape: UInt16 = 53
        static let down: UInt16 = 125
        static let up: UInt16 = 126
        static let tab: UInt16 = 48
        static let `return`: UInt16 = 36
        static let keypadEnter: UInt16 = 76
    }

    private var keyMonitorToken: Any?

    /// Installs a local `keyDown` monitor for the lifetime of the overlay.
    ///
    /// SwiftUI's `onKeyPress` never sees ↑ / ↓ / ↩ while the search field is focused — AppKit's
    /// field editor consumes them first. A local monitor sits ahead of the field editor, which is
    /// the only reliable way to give the palette its own key ring while the user is still typing.
    func startKeyMonitor() {
        stopKeyMonitor()
        keyMonitorToken = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Only Sendable primitives cross into the isolated call; the event itself stays here.
            let keyCode = event.keyCode
            let modifiers = event.modifierFlags.rawValue
            let consumed = MainActor.assumeIsolated {
                self?.handleKey(keyCode: keyCode, modifiers: modifiers) ?? false
            }
            return consumed ? nil : event
        }
    }

    func stopKeyMonitor() {
        if let keyMonitorToken { NSEvent.removeMonitor(keyMonitorToken) }
        keyMonitorToken = nil
    }

    /// Handles one key. Returns `true` when the palette swallowed it.
    @discardableResult
    func handleKey(keyCode: UInt16, modifiers: UInt) -> Bool {
        let flags = NSEvent.ModifierFlags(rawValue: modifiers)
        switch keyCode {
        case Key.escape:
            requestClose?()
            return true
        case Key.down:
            moveSelection(by: 1)
            return true
        case Key.up:
            moveSelection(by: -1)
            return true
        case Key.tab:
            moveSelection(by: flags.contains(.shift) ? -1 : 1)
            return true
        case Key.return, Key.keypadEnter:
            if activateSelection(inNewTab: flags.contains(.command)) { requestClose?() }
            return true
        default:
            return false
        }
    }

    // MARK: - Helpers

    private static func milliseconds(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds &- start) / 1_000_000
    }

    // MARK: - Harness seam

    /// Verification seam: installs an index directly, so the performance cases can measure a
    /// 2 000-entry filter without needing 2 000 live namespaces. Never called from app code.
    func installIndexForTesting(_ entries: [PaletteEntry], context: PaletteContext? = nil) {
        self.context = context ?? PaletteContext()
        index = entries
        rebuildScanTable()
        applyQuery()
    }

    /// Verification seam: the context the model is currently working against.
    var currentContext: PaletteContext { context }

    /// Verification seam: poses the transient row states (connect in progress, inline failure) a
    /// snapshot case has to draw. Never called from app code — both are only ever set by
    /// ``activate(_:inNewTab:)``.
    func installStateForTesting(busyEntryID: String? = nil, inlineError: String? = nil) {
        self.busyEntryID = busyEntryID
        self.inlineError = inlineError
    }
}
