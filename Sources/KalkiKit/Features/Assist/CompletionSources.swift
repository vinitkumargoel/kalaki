import Foundation

// MARK: - Index key

/// One field path covered by an index, and where it sits in that index's key (QRY-5).
///
/// Position is the point of this type. A compound index on `{ status: 1, placedAt: -1 }` makes
/// `status` a fast thing to filter on and `placedAt` fast only *alongside* `status`; an index does
/// not make every field in it equally good. Suggesting them as if it did would be a lie dressed up
/// as a hint.
struct IndexKeyPath: Hashable, Sendable {

    let path: String
    let indexName: String
    /// 0-based position within the index key. `0` is the leading field.
    let position: Int
    let isUnique: Bool
    /// A hidden index is invisible to the planner, so it cannot help this query.
    let isHidden: Bool

    /// `idx 1` — shown as the completion row's badge. 1-based, because "the second field of the
    /// index" reads better than "index position 1".
    var badgeText: String { "idx \(position + 1)" }
}

// MARK: - Field candidate

/// One field path the panel can suggest, with everything known about where it came from.
struct FieldCandidate: Hashable, Sendable, Identifiable {

    /// Where the knowledge of this field came from. More than one may apply.
    enum Provenance: String, Hashable, Sendable, CaseIterable {
        /// A real `$sample` run by ``SchemaAnalyzer`` — the only source with honest statistics.
        case schemaSample
        /// Read off the documents currently on screen. Free, but only as representative as the page.
        case resultPage
        /// Named in an index key. Proves the field exists without saying anything about its values.
        case index
    }

    let path: String
    /// `str · int`, when a schema sample supplied one.
    let typeSummary: String?
    /// Fraction of sampled documents containing this field. `nil` when only the page or an index
    /// vouched for it — deliberately not faked from the page, which would invent a statistic.
    let presenceFraction: Double?
    let provenance: Set<Provenance>
    /// Best (lowest) position this field occupies in any usable index.
    let indexPosition: Int?
    let indexName: String?
    /// Fraction of the documents *on the current page* carrying this field.
    ///
    /// Deliberately not `presenceFraction`: a page is not a sample of the collection. It ranks,
    /// it never gets displayed as a percentage.
    let pageWeight: Double

    var id: String { path }

    var isIndexed: Bool { indexPosition != nil }

    /// `63%`, or `nil` when no sample backs it.
    var presenceText: String? {
        presenceFraction.map { SchemaFormat.percent($0) }
    }

    /// `idx 1`, or `nil`.
    var indexBadgeText: String? {
        indexPosition.map { "idx \($0 + 1)" }
    }
}

// MARK: - Sources

/// Everything the engine draws on for one editor, at one moment (QRY-5).
///
/// Assembled on the main actor by the editor's controller and then handed to a pure function, so
/// ranking can be tested without a connection, a cache or a view.
struct CompletionSources: Sendable {

    let dialect: QueryDialect
    let fields: [FieldCandidate]
    /// `true` when a real `$sample` backs `fields`.
    ///
    /// Gates two things: the panel's footer text, and ``QueryLint``'s "no such field" diagnostic —
    /// which must stay silent when all we have is one page of results, because calling a field
    /// unknown on that evidence would be worse than saying nothing.
    let hasSchemaSample: Bool
    /// `shop.orders`, for the footer and accessibility.
    let namespace: String

    init(
        dialect: QueryDialect,
        fields: [FieldCandidate] = [],
        hasSchemaSample: Bool = false,
        namespace: String = ""
    ) {
        self.dialect = dialect
        self.fields = fields
        self.hasSchemaSample = hasSchemaSample
        self.namespace = namespace
    }

    static func empty(dialect: QueryDialect) -> CompletionSources {
        CompletionSources(dialect: dialect)
    }

    /// Honest one-line provenance for the panel footer — never claims more than it has.
    var provenanceText: String {
        var parts: [String] = []
        if hasSchemaSample { parts.append("sampled schema") }
        if fields.contains(where: { $0.provenance.contains(.resultPage) }) { parts.append("this page") }
        if fields.contains(where: { $0.provenance.contains(.index) }) { parts.append("indexes") }
        guard !parts.isEmpty else { return "operators only" }
        return "fields from " + parts.joined(separator: " + ")
    }

    /// `true` when offering to run a sample would actually add something.
    var canOfferSample: Bool { !hasSchemaSample && dialect.suggestsFieldNames }

    // MARK: Merging

    /// Folds the three feeds into one candidate list, cheapest source last so the richest
    /// description of a field wins.
    ///
    /// A field known to all three appears once, carrying the schema's type summary *and* the
    /// index position — the union of what is known, not whichever source happened to be asked
    /// first.
    static func merge(
        schema: [SchemaCache.Field] = [],
        indexes: [IndexKeyPath] = [],
        pageFrequencies: [String: Int] = [:],
        pageOrder: [String] = [],
        pageDocumentCount: Int = 0
    ) -> [FieldCandidate] {

        /// Best index position per path — the leading key of *some* index beats a trailing one.
        var bestIndex: [String: IndexKeyPath] = [:]
        for key in indexes where !key.isHidden {
            if let existing = bestIndex[key.path], existing.position <= key.position { continue }
            bestIndex[key.path] = key
        }

        var typeSummary: [String: String] = [:]
        var presence: [String: Double] = [:]
        for field in schema {
            typeSummary[field.path] = field.typeSummary
            presence[field.path] = field.presenceFraction
        }

        var provenance: [String: Set<FieldCandidate.Provenance>] = [:]
        var ordered: [String] = []

        func note(_ path: String, _ source: FieldCandidate.Provenance) {
            if provenance[path] == nil { ordered.append(path) }
            provenance[path, default: []].insert(source)
        }

        // Order of these three loops is the order fields appear before ranking: the sampled
        // schema is the most trustworthy, then what is on screen in its column order, then bare
        // index keys.
        for field in schema { note(field.path, .schemaSample) }
        let pagePaths = pageOrder.isEmpty ? pageFrequencies.keys.sorted() : pageOrder
        for path in pagePaths { note(path, .resultPage) }
        for key in bestIndex.keys.sorted() { note(key, .index) }

        return ordered.map { path in
            // Presence is only claimed when a real sample measured it. A page of 50 documents is
            // not a sample of the collection, so its ratio never becomes a percentage.
            FieldCandidate(
                path: path,
                typeSummary: typeSummary[path],
                presenceFraction: presence[path],
                provenance: provenance[path] ?? [],
                indexPosition: bestIndex[path]?.position,
                indexName: bestIndex[path]?.indexName,
                pageWeight: pageDocumentCount > 0
                    ? Double(pageFrequencies[path] ?? 0) / Double(pageDocumentCount)
                    : 0
            )
        }
    }
}
