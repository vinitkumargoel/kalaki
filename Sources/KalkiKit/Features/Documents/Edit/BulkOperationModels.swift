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
    /// The Safe Mode measurement taken immediately before the confirmation. `nil` until the user
    /// presses Run — the debounced ``match`` is what the sheet shows while they type.
    @Published private(set) var impact: WriteImpact?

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
                let kalki = MongoErrorClassifier.classify(error)
                guard kalki != .cancelled else { return }
                self.match = .failed(kalki.localizedDescription)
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

    /// Snapshot fixture seam: `ImageRenderer` is synchronous and cannot await the two counts a
    /// real measurement needs, so the pictures are handed the impact their dialog would carry.
    func installFixture(impact: WriteImpact) {
        self.impact = impact
        if let affected = impact.affected { installMatch(.counted(affected)) }
    }

    func beginRun() { isRunning = true }
    func endRun() { isRunning = false }

    /// Measures the blast radius against the live server, publishes it, and returns it.
    ///
    /// The number in the dialog has to be the number *now*, not the number when the sheet opened,
    /// so this runs fresh and undebounced immediately before asking.
    fileprivate func measure(_ operation: WriteImpact.Operation) async -> WriteImpact {
        let impact = await mutations.writeImpact(
            operation: operation,
            filter: filter,
            filterText: filterText
        )
        self.impact = impact
        if let affected = impact.affected {
            match = .counted(affected)
        } else if let failure = impact.countFailure, failure != .cancelled {
            match = .failed(failure.localizedDescription)
        }
        return impact
    }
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

    /// Runs the update behind a Safe Mode impact preview and a destructive-weight confirmation.
    /// Returns `true` when the sheet should close.
    @discardableResult
    func run(confirms: ConfirmCenter? = nil) async -> Bool {
        let confirms = confirms ?? .shared
        guard canRun, let update = status.document else { return false }

        let impact = await measure(.update)
        let policy = mutations.safeModePolicy
        let typeToConfirm = impact.typeToConfirm(policy: policy)

        let confirmed = await confirms.destructive(
            title: impact.title,
            message: impact.message,
            confirmLabel: impact.confirmLabel,
            countText: impact.countText,
            typeToConfirm: typeToConfirm,
            prodWeight: isProduction
        )
        guard confirmed else {
            mutations.recordCancelledBulkWrite(
                operation: .update,
                filter: filter,
                update: update,
                impact: impact,
                typedConfirmation: typeToConfirm != nil
            )
            return false
        }

        beginRun()
        defer { endRun() }
        switch await mutations.updateMany(
            filter: filter,
            update: update,
            impact: impact,
            typedConfirmation: typeToConfirm != nil
        ) {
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

    /// CRUD-5's original rule, kept as the policy-free form used by the CRUD-5 tests: above the
    /// shipped threshold the user types the collection name to enable the button.
    ///
    /// The live path no longer calls this — it goes through
    /// ``WriteImpact/typeToConfirm(policy:)``, which knows about the empty filter, the PROD flag
    /// and the SET-10 setting as well as the count. A `nil` count still demands the typed name:
    /// an unmeasurable count is most likely on exactly the huge collections the gate exists for.
    nonisolated static func typeToConfirm(collection: String, count: Int64?) -> String? {
        guard let count else { return collection }
        guard count > DocumentEditMetrics.typeToConfirmThreshold else { return nil }
        return collection
    }

    @discardableResult
    func run(confirms: ConfirmCenter? = nil) async -> Bool {
        let confirms = confirms ?? .shared
        guard canRun else { return false }

        let impact = await measure(.delete)

        if let affected = impact.affectedCount, affected == 0 {
            ToastCenter.shared.warning("Nothing to delete — the current filter matches no documents.")
            return false
        }

        let policy = mutations.safeModePolicy
        let typeToConfirm = impact.typeToConfirm(policy: policy)

        let confirmed = await confirms.destructive(
            title: impact.title,
            message: impact.message,
            confirmLabel: impact.confirmLabel,
            countText: impact.countText,
            typeToConfirm: typeToConfirm,
            prodWeight: isProduction
        )
        guard confirmed else {
            mutations.recordCancelledBulkWrite(
                operation: .delete,
                filter: filter,
                impact: impact,
                typedConfirmation: typeToConfirm != nil
            )
            return false
        }

        beginRun()
        defer { endRun() }
        switch await mutations.deleteMany(
            filter: filter,
            impact: impact,
            typedConfirmation: typeToConfirm != nil
        ) {
        case .success:
            didRun = true
            return true
        case .failure:
            return false
        }
    }
}
