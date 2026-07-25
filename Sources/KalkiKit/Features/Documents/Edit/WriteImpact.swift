import Foundation
import MongoKitten

// MARK: - Policy

/// The Safe Mode rules that decide how hard a bulk write is to perform (SET-10).
///
/// A value type rather than a read of `SettingsStore.shared`, so the gate can be reasoned about
/// and tested without a preferences store, and so a self-test can drive it with an explicit
/// policy instead of mutating the developer's own settings.
struct SafeModePolicy: Equatable, Sendable {

    /// Typed confirmation is demanded *above* this many affected documents.
    var typedConfirmationThreshold: Int64
    /// Demand it on a PROD connection whatever the count.
    var requiresTypedConfirmationOnProduction: Bool

    /// What the shipped defaults produce, and what a user who never opens Settings gets.
    static let shipped = SafeModePolicy(
        typedConfirmationThreshold: SettingsStore.Defaults.writeImpactThreshold.threshold,
        requiresTypedConfirmationOnProduction: SettingsStore.Defaults.requiresTypedConfirmationOnProduction
    )

    @MainActor
    init(_ settings: SettingsStore) {
        self.typedConfirmationThreshold = settings.writeImpactThreshold.threshold
        self.requiresTypedConfirmationOnProduction = settings.requiresTypedConfirmationOnProduction
    }

    init(typedConfirmationThreshold: Int64, requiresTypedConfirmationOnProduction: Bool) {
        self.typedConfirmationThreshold = typedConfirmationThreshold
        self.requiresTypedConfirmationOnProduction = requiresTypedConfirmationOnProduction
    }
}

// MARK: - Impact

/// The blast radius of a bulk write, measured against the live server before the write runs.
///
/// Two real `countDocuments` calls stand behind every value here: how many documents the filter
/// matches, and how many the collection holds. The no-mock rule applies — there is no code path
/// that guesses either number, and a count that could not be taken is carried as `nil` and said
/// out loud rather than assumed to be small.
struct WriteImpact: Equatable {

    enum Operation: String, Equatable, Sendable {
        case update
        case delete

        /// "update" / "delete", for a sentence.
        var verb: String { rawValue }
        /// "Update" / "Delete", for a button.
        var buttonVerb: String { self == .update ? "Update" : "Delete" }
        var auditOperation: WriteAuditOperation { self == .update ? .updateMany : .deleteMany }
    }

    let operation: Operation
    let namespaceText: String
    /// The collection name — what the user types to unlock the confirm button.
    let collection: String
    let isProduction: Bool
    /// `true` when the filter is `{ }`. A blank or whitespace-only filter box parses to exactly
    /// that, which is the bypass this flag exists to close.
    let matchesWholeCollection: Bool
    /// Live count with the write's own filter. `nil` when the server would not give one.
    let affected: CountResult?
    /// Live count of the whole collection. `nil` when the server would not give one.
    let total: CountResult?
    /// Why a count is missing, when one is. Carried so the dialog can say what went wrong rather
    /// than only that something did.
    let countFailure: KalkiError?
    /// The filter as the user wrote it, single-lined for the dialog's mono block. This is the
    /// user's own screen, so it shows real values; only ``WriteAuditLog`` gets the redacted shape.
    let filterText: String

    init(
        operation: Operation,
        namespaceText: String,
        collection: String,
        isProduction: Bool,
        matchesWholeCollection: Bool,
        affected: CountResult?,
        total: CountResult?,
        countFailure: KalkiError? = nil,
        filterText: String
    ) {
        self.operation = operation
        self.namespaceText = namespaceText
        self.collection = collection
        self.isProduction = isProduction
        self.matchesWholeCollection = matchesWholeCollection
        self.affected = affected
        self.total = total
        self.countFailure = countFailure
        self.filterText = filterText
    }

    // MARK: Numbers

    var affectedCount: Int64? { affected?.value }
    var totalCount: Int64? { total?.value }
    /// `false` when the blast radius could not be measured — the case the gate treats as maximal.
    var isMeasured: Bool { affected != nil }
    /// `true` when `affected` is not the true count but a floor under it — a capped count that
    /// hit its cap, most often because the exact `$match`/`$count` timed out on a collection large
    /// enough that the gate exists for exactly this case. The real number can be arbitrarily
    /// larger than what is shown, so this is the flag every place that renders or gates on
    /// ``affectedCount`` has to check before treating it as exact (SAFE-1).
    var affectedIsLowerBound: Bool { affected?.isEstimate ?? false }

    /// Share of the collection this write touches, `0…1`. `nil` when either count is missing or
    /// the collection is empty. When ``affectedIsLowerBound`` this is itself only a floor on the
    /// true fraction, never an overstatement of it.
    var fractionOfCollection: Double? {
        guard let affected = affectedCount, let total = totalCount, total > 0 else { return nil }
        return min(1, Double(affected) / Double(total))
    }

    /// `80%`, or `nil` when there is nothing to divide. When the affected count is a lower bound,
    /// this is written as `≥N%` and dropped entirely rather than rounded up into a number the true
    /// fraction is not guaranteed to reach.
    var percentText: String? {
        guard let fraction = fractionOfCollection else { return nil }
        if affectedIsLowerBound {
            let flooredPercent = Int((fraction * 100).rounded(.down))
            return flooredPercent >= 1 ? "≥\(flooredPercent)%" : nil
        }
        if fraction > 0, fraction < 0.01 { return "<1%" }
        return "\(Int((fraction * 100).rounded()))%"
    }

    // MARK: Copy

    /// The headline the user reads before they commit: *"Will delete 48,213 of 60,000 documents
    /// (80%)."*
    ///
    /// Deliberately kept to one short line. The confirm dialog renders this through ``MonoText``,
    /// which is single-line and *middle*-truncating by design (PRD §3.1 — data values truncate,
    /// never wrap). A sentence that overflows therefore loses its middle, and the middle is the
    /// number the whole feature exists to show. Anything that needs room to breathe belongs in
    /// ``message``, which wraps.
    var impactLine: String {
        guard let affected else {
            return "Blast radius unknown."
        }
        let noun = affected.value == 1 ? "document" : "documents"
        // A lower-bound count is written out in full, not through `displayText`'s `~`: `~` reads
        // as "approximately this many", but a capped count can be understated by an unbounded
        // amount, which is a floor, not an approximation (SAFE-1).
        let countPhrase = affected.isEstimate
            ? "at least \(ShortCount.exact(affected.value))"
            : ShortCount.exact(affected.value)
        guard let total else {
            return "Will \(operation.verb) \(countPhrase) \(noun)."
        }
        var line = "Will \(operation.verb) \(countPhrase) of \(total.displayText) \(noun)"
        if let percentText { line += " (\(percentText))" }
        return line + "."
    }

    /// The mono line under the message. One line, because that is all the dialog renders.
    var countText: String { impactLine }

    /// Prose above the mono line. This is the surface that wraps, so the explanation of an
    /// unmeasurable blast radius lives here rather than in the mono line where it would be
    /// silently clipped.
    var message: String {
        var parts: [String] = [baseMessage]
        if !isMeasured {
            parts.append(
                "Kalki could not count the matching documents, so the blast radius of this "
                    + "\(operation.verb) is unknown — it applies to every document the filter "
                    + "matches, however many that is."
            )
            if let countFailure, countFailure != .cancelled {
                parts.append(countFailure.localizedDescription)
            }
        } else if affectedIsLowerBound {
            parts.append(
                "Kalki could not finish counting the matching documents in time, so the number "
                    + "above is a floor, not the true count — this \(operation.verb) may affect "
                    + "far more than that."
            )
        }
        return parts.joined(separator: "\n\n")
    }

    private var baseMessage: String {
        if matchesWholeCollection {
            return operation == .delete
                ? "The filter is empty, so this permanently removes every document in \(namespaceText)."
                : "The filter is empty, so this updates every document in \(namespaceText)."
        }
        return operation == .delete
            ? "This permanently removes every document matching the current filter in \(namespaceText)."
            : "This applies the update to every document matching the current filter in \(namespaceText)."
    }

    var title: String {
        operation == .delete ? "Delete many documents?" : "Update many documents?"
    }

    /// `Delete 42,118 Documents` — the exact live count, in the button (STATE-4). When the count is
    /// only a floor (``affectedIsLowerBound``), the button says so rather than presenting the
    /// capped number as if it were exact.
    var confirmLabel: String {
        guard let affected else {
            return "\(operation.buttonVerb) Matching Documents"
        }
        if affected.value == 1 { return "\(operation.buttonVerb) 1 Document" }
        let countPhrase = affected.isEstimate
            ? "At Least \(ShortCount.exact(affected.value))"
            : ShortCount.exact(affected.value)
        return "\(operation.buttonVerb) \(countPhrase) Documents"
    }

    var tone: MessageTone {
        if !isMeasured { return .error }
        if matchesWholeCollection { return .warning }
        if affectedIsLowerBound { return .warning }
        if let fraction = fractionOfCollection, fraction >= 0.5 { return .warning }
        return .neutral
    }

    // MARK: - The gate

    /// Whether the user must type the collection name to proceed.
    ///
    /// Five ways in, and the first three cannot be switched off, because they are the promise the
    /// feature is named after:
    ///
    /// 1. **The blast radius is unknown.** A `countDocuments` that timed out or was refused is
    ///    most likely on exactly the enormous collection the gate exists for, so an unmeasured
    ///    write is treated as the largest possible one.
    /// 2. **The affected count is a lower bound, not the true count.** A capped count (SAFE-1) is
    ///    exactly the shape a `countDocuments` timeout takes on a collection large enough that its
    ///    real size could be many times the cap — comparing that floor to the threshold as if it
    ///    were exact is the bypass this rule closes. A non-exact count therefore escalates
    ///    unconditionally, the same as an unmeasured one, regardless of where the cap sits
    ///    relative to the configured threshold.
    /// 3. **The filter is empty.** `{ }` — including the blank and whitespace-only filter box,
    ///    which parses to `{ }` — means the whole collection.
    /// 4. The connection is PROD and the PROD rule is on (default).
    /// 5. The affected count is above the configured threshold.
    func requiresTypedConfirmation(policy: SafeModePolicy) -> Bool {
        guard let affected else { return true }
        if affected.isEstimate { return true }
        if matchesWholeCollection { return true }
        if isProduction, policy.requiresTypedConfirmationOnProduction { return true }
        return affected.value > policy.typedConfirmationThreshold
    }

    /// The string the confirm dialog demands, or `nil` when this write is small enough to go
    /// through on a single click.
    func typeToConfirm(policy: SafeModePolicy) -> String? {
        requiresTypedConfirmation(policy: policy) ? collection : nil
    }
}
