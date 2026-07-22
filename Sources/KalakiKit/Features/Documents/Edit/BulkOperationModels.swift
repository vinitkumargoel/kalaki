import Foundation
import MongoKitten

// MARK: - Live match count

/// The debounced `countDocuments` behind both bulk sheets' "will match N documents" line.
enum BulkMatchState: Equatable {
    case idle
    case counting
    case counted(CountResult)
    case failed(String)

    var count: Int64? {
        if case .counted(let result) = self { return result.value }
        return nil
    }

    var isCounting: Bool { self == .counting }
}

// MARK: - Shared base

/// What Update Many… and Delete Many… have in common: the read-only echo of the query bar's
/// filter and a debounced live count of what it matches (CRUD-5).
@MainActor
class BulkOperationModel: ObservableObject {

    let mutations: DocumentMutations
    /// The filter the sheet acts on — a snapshot of the bar's filter at the moment it opened, so
    /// the number in the dialog and the documents that get written can never drift apart.
    let filter: BSONDocument
    /// Mono echo of that filter, rendered read-only at the top of the sheet.
    let filterText: String

    @Published fileprivate(set) var match: BulkMatchState = .idle
    @Published private(set) var isRunning = false

    private var countTask: Task<Void, Never>?

    /// - Parameter previewFilter: snapshot/preview seam only. The app never passes it, so the
    ///   sheet always acts on the filter the tab actually ran; `ImageRenderer` has no way to run
    ///   a query first, so the fixtures hand the picture the filter its page came from.
    init(mutations: DocumentMutations, previewFilter: BSONDocument? = nil) {
        self.mutations = mutations
        let filter = previewFilter ?? mutations.currentFilter
        self.filter = filter
        self.filterText = filter.keys.isEmpty
            ? "{ }"
            : BSONBridge.extendedJSON(value: filter, flavor: .shell, pretty: true)
    }

    var namespaceText: String { mutations.namespaceText }
    var blockedReason: String? { mutations.blockedReason }
    var isProduction: Bool { mutations.isProduction }

    /// `{ }` matches everything — worth saying out loud before a bulk write.
    var matchesWholeCollection: Bool { filter.keys.isEmpty }

    /// "will match 1,204 documents" / "…" while counting / the error when it failed.
    var matchText: String {
        switch match {
        case .idle: return "Counting matching documents…"
        case .counting: return "Counting matching documents…"
        case .counted(let result):
            let noun = result.value == 1 ? "document" : "documents"
            return "Will match \(result.displayText) \(noun)"
        case .failed(let message): return "Could not count matching documents: \(message)"
        }
    }

    var matchTone: MessageTone {
        switch match {
        case .failed: return .error
        case .counted(let result) where result.value == 0: return .warning
        default: return .neutral
        }
    }

    /// Starts (or restarts) the debounced count. Called on appear and whenever the sheet changes
    /// something that affects the number.
    func refreshMatchCount(debounce: TimeInterval = DocumentEditMetrics.matchCountDebounceSeconds) {
        countTask?.cancel()
        match = .counting
        let filter = self.filter
        countTask = Task { [weak self] in
            if debounce > 0 {
                try? await Task.sleep(nanoseconds: UInt64(debounce * 1_000_000_000))
            }
            guard !Task.isCancelled, let self else { return }
            do {
                let result = try await self.mutations.matchCount(filter: filter)
                guard !Task.isCancelled else { return }
                self.match = .counted(result)
            } catch {
                guard !Task.isCancelled else { return }
                let kalaki = MongoErrorClassifier.classify(error)
                guard kalaki != .cancelled else { return }
                self.match = .failed(kalaki.localizedDescription)
            }
        }
    }

    func cancelCounting() {
        countTask?.cancel()
        countTask = nil
    }

    /// Test/self-test seam: installs a count without a server round trip.
    func installMatch(_ state: BulkMatchState) {
        countTask?.cancel()
        match = state
    }

    func beginRun() { isRunning = true }
    func endRun() { isRunning = false }
}

// MARK: - Update Many… (CRUD-5)

/// Bulk update against the current filter.
@MainActor
final class BulkUpdateModel: BulkOperationModel {

    @Published var draft = DocumentDraft(role: .updateOperators, text: BulkUpdateModel.seed)
    @Published var caretRequest: Int?
    @Published private(set) var didRun = false

    /// The `{ $set: { } }` seed CRUD-5 asks for.
    static let seed = "{\n  $set: {\n    \n  }\n}"

    var title: String { "Update many documents" }
    var status: BSONParseStatus { draft.status }
    var isDirty: Bool { draft.isDirty }

    var canRun: Bool { status.isValid && !isRunning && blockedReason == nil }

    var runHelp: String {
        if let blockedReason { return blockedReason }
        if isRunning { return "Running…" }
        if !status.isValid { return "Fix the update document first: \(status.message)" }
        return "Apply this update to every document matching the filter"
    }

    func focusParsePosition(_ position: Int) { caretRequest = position }

    /// The confirm button label, with the exact live count (STATE-4).
    var confirmLabel: String {
        guard let count = match.count else { return "Update Matching Documents" }
        return count == 1 ? "Update 1 Document" : "Update \(ShortCount.exact(count)) Documents"
    }

    /// Runs the update behind a destructive-weight confirmation. Returns `true` when the sheet
    /// should close.
    @discardableResult
    func run(confirms: ConfirmCenter? = nil) async -> Bool {
        let confirms = confirms ?? .shared
        guard canRun, let update = status.document else { return false }

        // The number in the dialog has to be the number now, not the number when the sheet
        // opened, so the count is taken fresh and undebounced immediately before asking.
        let live = try? await mutations.matchCount(filter: filter)
        if let live { match = .counted(live) }

        let countText: String
        if let live {
            countText = "\(live.displayText) document(s) match \(filterText.replacingOccurrences(of: "\n", with: " "))"
        } else {
            countText = "Kalaki could not count the matching documents; the update still applies to all of them."
        }

        let confirmed = await confirms.destructive(
            title: "Update many documents?",
            message: matchesWholeCollection
                ? "The filter is empty, so this updates every document in \(namespaceText)."
                : "This applies the update to every document matching the current filter in \(namespaceText).",
            confirmLabel: confirmLabel,
            countText: countText,
            prodWeight: isProduction
        )
        guard confirmed else { return false }

        beginRun()
        defer { endRun() }
        switch await mutations.updateMany(filter: filter, update: update) {
        case .success:
            draft.markClean()
            didRun = true
            return true
        case .failure:
            return false
        }
    }
}

// MARK: - Delete Many… (CRUD-5)

/// Bulk delete against the current filter, with the type-safe confirmation above 10k matches.
@MainActor
final class BulkDeleteModel: BulkOperationModel {

    @Published private(set) var didRun = false

    var title: String { "Delete many documents" }

    var canRun: Bool { !isRunning && blockedReason == nil }

    var runHelp: String {
        if let blockedReason { return blockedReason }
        if isRunning { return "Deleting…" }
        return "Delete every document matching the filter"
    }

    var confirmLabel: String {
        guard let count = match.count else { return "Delete Matching Documents" }
        return count == 1 ? "Delete 1 Document" : "Delete \(ShortCount.exact(count)) Documents"
    }

    /// CRUD-5: above ten thousand matches the user types the collection name to enable the button.
    ///
    /// A `nil` count means the live count could not be taken (the `countDocuments` timed out or
    /// the server refused it) — which is most likely on exactly the huge collections the gate
    /// exists for, so an unknown count demands the typed name too.
    nonisolated static func typeToConfirm(collection: String, count: Int64?) -> String? {
        guard let count else { return collection }
        guard count > DocumentEditMetrics.typeToConfirmThreshold else { return nil }
        return collection
    }

    @discardableResult
    func run(confirms: ConfirmCenter? = nil) async -> Bool {
        let confirms = confirms ?? .shared
        guard canRun else { return false }

        let live = try? await mutations.matchCount(filter: filter)
        if let live { match = .counted(live) }

        if let live, live.value == 0 {
            ToastCenter.shared.warning("Nothing to delete — the current filter matches no documents.")
            return false
        }

        let countText: String
        if let live {
            countText = "\(live.displayText) document(s) match \(filterText.replacingOccurrences(of: "\n", with: " "))"
        } else {
            countText = "Kalaki could not count the matching documents; the delete still removes all of them."
        }

        let confirmed = await confirms.destructive(
            title: "Delete many documents?",
            message: matchesWholeCollection
                ? "The filter is empty, so this permanently removes every document in \(namespaceText)."
                : "This permanently removes every document matching the current filter in \(namespaceText).",
            confirmLabel: confirmLabel,
            countText: countText,
            typeToConfirm: Self.typeToConfirm(collection: mutations.collection, count: live?.value),
            prodWeight: isProduction
        )
        guard confirmed else { return false }

        beginRun()
        defer { endRun() }
        switch await mutations.deleteMany(filter: filter) {
        case .success:
            didRun = true
            return true
        case .failure:
            return false
        }
    }
}
