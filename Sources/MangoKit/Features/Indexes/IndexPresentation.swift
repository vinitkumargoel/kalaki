import Foundation
import MongoKitten

// MARK: - Structural kind (IDX-1 "type" column)

/// What *shape* an index is, derived from its key document alone.
///
/// Deliberately separate from its *properties* (unique / TTL / partial / sparse / hidden), which
/// are rendered as chips: a unique compound index is still structurally compound, and conflating
/// the two is what makes other tools' index tables unreadable.
enum IndexKind: String, CaseIterable, Sendable {
    /// The protected `_id_` index every collection has.
    case identifier
    case single
    case compound
    case text
    case geo2dsphere
    case geo2d
    case hashed
    case wildcard

    /// Chip label.
    var label: String {
        switch self {
        case .identifier: return "_id"
        case .single: return "single"
        case .compound: return "compound"
        case .text: return "text"
        case .geo2dsphere: return "2dsphere"
        case .geo2d: return "2d"
        case .hashed: return "hashed"
        case .wildcard: return "wildcard"
        }
    }

    /// Tooltip — one honest sentence about what the server does with this shape.
    var help: String {
        switch self {
        case .identifier:
            return "The default index on _id. MongoDB creates it with the collection and it cannot be dropped or hidden."
        case .single:
            return "A single-field index."
        case .compound:
            return "A compound index. The planner can use a prefix of its keys."
        case .text:
            return "A text index — supports $text search on the indexed string fields."
        case .geo2dsphere:
            return "A 2dsphere index — supports geospatial queries on GeoJSON geometry."
        case .geo2d:
            return "A legacy 2d index — supports geospatial queries on coordinate pairs."
        case .hashed:
            return "A hashed index — equality only, commonly used as a shard key."
        case .wildcard:
            return "A wildcard index — indexes every field matched by the key pattern."
        }
    }

    /// Reads the shape out of a live index definition.
    static func of(_ index: IndexInfo) -> IndexKind {
        if index.isDefaultIDIndex { return .identifier }

        for pair in index.key.pairs {
            guard let type = pair.value as? String else { continue }
            switch type {
            case "text": return .text
            case "2dsphere": return .geo2dsphere
            case "2d": return .geo2d
            case "hashed": return .hashed
            default: continue
            }
        }

        if index.key.pairs.contains(where: { IndexKind.isWildcardPath($0.key) }) { return .wildcard }
        return index.key.count > 1 ? .compound : .single
    }

    /// `$**`, `a.$**` — MongoDB's wildcard key syntax.
    static func isWildcardPath(_ path: String) -> Bool {
        path == "$**" || path.hasSuffix(".$**")
    }
}

// MARK: - Property chips

/// One property chip under the index name (UNIQUE / TTL 3600s / PARTIAL / SPARSE / HIDDEN / CASE-INS).
struct IndexPropertyChip: Identifiable, Hashable {

    /// Only two tones are used: neutral for a plain fact, warning for a property that changes
    /// whether the planner will pick the index at all.
    enum Tone: String, Hashable {
        case neutral
        case warning
    }

    let label: String
    let help: String
    var tone: Tone = .neutral

    var id: String { label }
}

// MARK: - Presentation

/// Pure rendering rules for the indexes table. No view, no server — so every string in the table
/// is unit-testable without a window.
enum IndexPresentation {

    // MARK: Key spec

    /// `status ↑ · placedAt ↓`, `about (text)`, `location (2dsphere)`.
    ///
    /// Delegates to ``IndexInfo/keyDescription`` (the T03 contract) so the table, the tooltip and
    /// the mongosh snippet can never disagree about what an index is on.
    static func keySpec(_ index: IndexInfo) -> String { index.keyDescription }

    // MARK: Properties

    static func chips(for index: IndexInfo) -> [IndexPropertyChip] {
        var chips: [IndexPropertyChip] = []

        if index.isUnique {
            chips.append(
                IndexPropertyChip(
                    label: "UNIQUE",
                    help: "The server rejects a write that would duplicate this key."
                )
            )
        }
        if let seconds = index.expireAfterSeconds {
            chips.append(
                IndexPropertyChip(
                    label: "TTL \(seconds)s",
                    help: "Documents are removed \(seconds) seconds after the indexed date value."
                )
            )
        }
        if let partial = index.partialFilterExpression {
            chips.append(
                IndexPropertyChip(
                    label: "PARTIAL",
                    help: "Only documents matching \(shellJSON(partial)) are indexed."
                )
            )
        }
        if index.isSparse {
            chips.append(
                IndexPropertyChip(
                    label: "SPARSE",
                    help: "Documents that do not contain the indexed field are left out of the index."
                )
            )
        }
        if index.isHidden {
            chips.append(
                IndexPropertyChip(
                    label: "HIDDEN",
                    help: "Hidden from the query planner. The server still maintains it on every write.",
                    tone: .warning
                )
            )
        }
        if let collation = index.collation, isCaseInsensitive(collation) {
            chips.append(
                IndexPropertyChip(
                    label: "CASE-INS",
                    help: "Collation \(collationDescription(collation)) — comparisons ignore case."
                )
            )
        }
        return chips
    }

    /// ICU strength 1 (base letters) and 2 (base letters + accents) both ignore case.
    static func isCaseInsensitive(_ collation: BSONDocument) -> Bool {
        guard let strength = collation.int64(atPath: "strength") else { return false }
        return strength <= 2
    }

    /// `en, strength 2` — the part of a collation worth showing inline.
    static func collationDescription(_ collation: BSONDocument) -> String {
        let locale = collation.string(atPath: "locale") ?? "simple"
        guard let strength = collation.int64(atPath: "strength") else { return locale }
        return "\(locale), strength \(strength)"
    }

    // MARK: Usage ($indexStats)

    /// `1,284 ops` — the operation count `$indexStats` reports since the server last started.
    static func usageCount(_ index: IndexInfo) -> String {
        guard let count = index.usageCount else { return "—" }
        return ShortCount.exact(count) + " ops"
    }

    /// `since 21 Jul 08:54` — when the server started counting.
    static func usageSince(_ index: IndexInfo) -> String? {
        guard let since = index.usageSince else { return nil }
        return "since " + sinceFormatter.string(from: since)
    }

    /// Shared short timestamp, also used by the unused-index tooltip.
    static func timestamp(_ date: Date) -> String { sinceFormatter.string(from: date) }

    /// Full sentence for the usage column's tooltip.
    static func usageHelp(_ index: IndexInfo) -> String {
        guard let count = index.usageCount else {
            return "$indexStats did not report usage for this index on this server."
        }
        let base = "\(ShortCount.exact(count)) operation\(count == 1 ? "" : "s") have used this index"
        guard let since = index.usageSince else { return base + "." }
        return base + " since the server started counting on \(sinceFormatter.string(from: since))."
    }

    private static let sinceFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM HH:mm"
        return formatter
    }()

    // MARK: Size

    /// `148 MB`, or `—` when `$collStats` did not report a size for this index.
    static func size(_ index: IndexInfo) -> String {
        guard let bytes = index.sizeBytes else { return "—" }
        return ByteCount.text(bytes)
    }

    // MARK: Footer summary

    /// `6 indexes · 148 MB` (IDX-1 footer). The byte total is omitted when the server reported
    /// no sizes at all, rather than printing a fake `0 B`.
    static func summary(_ indexes: [IndexInfo]) -> String {
        let count = indexes.count
        var text = "\(count) index\(count == 1 ? "" : "es")"
        let sizes = indexes.compactMap(\.sizeBytes)
        if !sizes.isEmpty {
            text += " · " + ByteCount.text(sizes.reduce(0, +))
        }
        let unused = UnusedIndexRule.unused(in: indexes).count
        if unused > 0 {
            text += " · \(unused) unused"
        }
        return text
    }

    // MARK: mongosh

    /// `db.orders.createIndex({ "status": 1, "placedAt": -1 }, { name: "…", unique: true })` —
    /// the CTX "Copy Key Spec" payload, pasteable into mongosh verbatim.
    static func createIndexCommand(collection: String, index: IndexInfo) -> String {
        var options: [String] = ["name: \(quoted(index.name))"]
        if index.isUnique { options.append("unique: true") }
        if index.isSparse { options.append("sparse: true") }
        if index.isHidden { options.append("hidden: true") }
        if let seconds = index.expireAfterSeconds { options.append("expireAfterSeconds: \(seconds)") }
        if let partial = index.partialFilterExpression {
            options.append("partialFilterExpression: \(shellJSON(partial))")
        }
        if let collation = index.collation {
            options.append("collation: \(shellJSON(collation))")
        }
        return "db.\(BSONBridge.shellCollectionAccessor(collection)).createIndex("
            + shellJSON(index.key)
            + ", { " + options.joined(separator: ", ") + " })"
    }

    static func shellJSON(_ document: BSONDocument) -> String {
        BSONBridge.extendedJSON(value: document, flavor: .shell, pretty: false)
    }

    private static func quoted(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

// MARK: - Unused index detection

/// Flags indexes the server is paying for on every write and never reading.
///
/// The rule is deliberately narrow, because `$indexStats` counts only since the server last
/// started: an index is called unused when the server reports usage for it and that usage is
/// exactly zero. `_id_` is never flagged — it cannot be dropped, so calling it unused would be
/// advice the user cannot act on.
enum UnusedIndexRule {

    static func isUnused(_ index: IndexInfo) -> Bool {
        guard !index.isDefaultIDIndex else { return false }
        guard let count = index.usageCount else { return false }
        return count == 0
    }

    static func unused(in indexes: [IndexInfo]) -> [IndexInfo] {
        indexes.filter(isUnused)
    }

    /// Tooltip for the UNUSED marker — states the caveat instead of hiding it.
    static func help(for index: IndexInfo) -> String {
        var text = "No operation has used this index since the server started counting"
        if let since = index.usageSince {
            text += " on " + IndexPresentation.timestamp(since)
        }
        return text + ". Dropping it would save write and storage cost — check that no periodic job needs it first."
    }
}
