import Foundation
import MongoKitten

/// "Is this correct?" answered about *cost* rather than syntax (QRY-5).
///
/// A filter can parse perfectly, run without complaint and still read every document in the
/// collection. On the collections this app is built for that is the difference between a query
/// that returns and one you cancel — and nothing on screen says so until you have already waited.
///
/// This is the one check that reads the index catalogue as a *planner* would: not "does this field
/// exist" but "can any index start here". It is pure, and it is deliberately quiet — silence has
/// to mean something, so anything short of a confident answer produces no warning at all.
enum QueryPlanHint {

    // MARK: - Result

    struct ScanWarning: Equatable, Sendable {

        /// The fields the filter constrains that no index can start on.
        let fields: [String]

        /// Documents the collection holds, from stats already on screen.
        let documentCount: Int64

        /// `customer.email is not indexed — this filter reads all 1.2M documents.`
        var message: String {
            let names = ListPhrase.and(fields)
            let verb = fields.count == 1 ? "is" : "are"
            // Abbreviated, like every other count in the chrome — the point is the order of
            // magnitude, and this sits on one line under a query bar.
            return "\(names) \(verb) not indexed — this filter reads all "
                + "\(ShortCount.text(documentCount)) documents."
        }

        /// What the fix is, without pretending to know the right index.
        var advice: String {
            "Add an index whose first key is \(ListPhrase.or(fields)), "
                + "or narrow the filter to a field that already has one."
        }
    }

    // MARK: - Thresholds

    /// Below this, a collection scan is not worth interrupting anyone over. A few thousand
    /// documents is a scan the server finishes before the panel could have finished drawing.
    static let smallCollectionCeiling: Int64 = 10_000

    // MARK: - Entry point

    /// The warning for `filter`, or `nil` when there is nothing worth saying.
    ///
    /// Returns `nil` — silently and on purpose — when the filter is empty (reading everything is
    /// what was asked for), when the collection is small, when its size is unknown, or when the
    /// indexes have never been fetched. A warning that fires on a guess teaches people to ignore
    /// warnings.
    static func warning(
        filter: BSONDocument?,
        indexes: [IndexKeyPath],
        documentCount: Int64?
    ) -> ScanWarning? {
        guard let filter, !filter.keys.isEmpty else { return nil }
        guard let documentCount, documentCount > smallCollectionCeiling else { return nil }
        guard !indexes.isEmpty else { return nil }

        // Only a leading key can start an index scan: in `{ status: 1, placedAt: -1 }`, `status`
        // makes a filter fast and `placedAt` alone does not.
        let leadingKeys = Set(
            indexes.filter { !$0.isHidden && $0.position == 0 }.map(\.path)
        )
        guard !leadingKeys.isEmpty else { return nil }

        switch coverage(of: filter, leadingKeys: leadingKeys) {
        case .covered, .unknown:
            return nil
        case .uncovered(let fields):
            let named = fields.filter { !$0.isEmpty }
            guard !named.isEmpty else { return nil }
            return ScanWarning(fields: named, documentCount: documentCount)
        }
    }

    // MARK: - Coverage

    /// Whether an index can be used for a filter, and if not, which fields are to blame.
    enum Coverage: Equatable {
        /// Some index can start here.
        case covered
        /// No index can, and these are the fields the filter constrains instead.
        case uncovered(fields: [String])
        /// Something is in the way — `$where`, `$text`, an operator whose planning this does not
        /// model. Treated as covered everywhere it propagates: saying nothing beats saying wrong.
        case unknown
    }

    static func coverage(of filter: BSONDocument, leadingKeys: Set<String>) -> Coverage {
        var uncovered: [String] = []

        for pair in filter.pairs {
            switch clause(key: pair.key, value: pair.value, leadingKeys: leadingKeys) {
            case .covered:
                // An implicit `{ a: …, b: … }` is an AND, and one usable index is enough.
                return .covered
            case .unknown:
                return .unknown
            case .uncovered(let fields):
                uncovered.append(contentsOf: fields)
            }
        }

        return uncovered.isEmpty ? .unknown : .uncovered(fields: dedupe(uncovered))
    }

    /// One `key: value` pair of a filter document.
    private static func clause(
        key: String,
        value: Primitive,
        leadingKeys: Set<String>
    ) -> Coverage {
        guard key.hasPrefix("$") else {
            // A plain field. `{ status: { $ne: … } }` cannot use an index on `status` efficiently,
            // but it can still be planned as one, and second-guessing the planner here would
            // produce warnings nobody can act on.
            return leadingKeys.contains(key) ? .covered : .uncovered(fields: [key])
        }

        switch key {
        case "$and":
            // Any one branch with a usable index is enough for the whole clause.
            return branches(value, leadingKeys: leadingKeys, requiresEvery: false)

        case "$or", "$nor":
            // Every branch needs its own index, or the server falls back to a collection scan.
            return branches(value, leadingKeys: leadingKeys, requiresEvery: true)

        case "$expr", "$where", "$text", "$comment", "$jsonSchema":
            // `$text` has its own index kind, `$expr` and `$where` are planned in ways this does
            // not model, and `$comment` is metadata. None of them are a scan this can prove.
            return .unknown

        default:
            // A top-level operator this does not know. Same rule: say nothing.
            return .unknown
        }
    }

    /// `$and` / `$or` / `$nor`, whose value is an array of sub-filters.
    private static func branches(
        _ value: Primitive,
        leadingKeys: Set<String>,
        requiresEvery: Bool
    ) -> Coverage {
        guard let array = value as? BSONDocument, !array.keys.isEmpty else { return .unknown }

        var uncovered: [String] = []
        var sawCovered = false

        for pair in array.pairs {
            guard let branch = pair.value as? BSONDocument else { return .unknown }
            switch coverage(of: branch, leadingKeys: leadingKeys) {
            case .unknown:
                return .unknown
            case .covered:
                sawCovered = true
                // An `$and` needs only this one.
                if !requiresEvery { return .covered }
            case .uncovered(let fields):
                uncovered.append(contentsOf: fields)
            }
        }

        if uncovered.isEmpty { return sawCovered ? .covered : .unknown }
        // An `$or` with one unindexed branch scans regardless of how good the others are.
        return .uncovered(fields: dedupe(uncovered))
    }

    /// Order-preserving, so the message names fields in the order they were typed.
    private static func dedupe(_ fields: [String]) -> [String] {
        var seen = Set<String>()
        return fields.filter { seen.insert($0).inserted }
    }
}

// MARK: - Phrasing

/// `a`, `a and b`, `a, b and c` — used wherever a sentence has to name a handful of things.
enum ListPhrase {

    static func and(_ items: [String]) -> String { join(items, conjunction: "and") }
    static func or(_ items: [String]) -> String { join(items, conjunction: "or") }

    private static func join(_ items: [String], conjunction: String) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) \(conjunction) \(items[1])"
        default:
            return items.dropLast().joined(separator: ", ") + " \(conjunction) " + (items.last ?? "")
        }
    }
}
