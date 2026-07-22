import Foundation

// MARK: - Completion

/// One row in the completion panel (QRY-5).
struct Completion: Identifiable, Equatable, Sendable {

    /// What this row is, which is what the panel's tag column shows. "Is this a key, is this a
    /// keyword" is answered by this being visible on every row rather than inferred.
    enum Role: Equatable, Sendable {
        case field(FieldCandidate)
        case term(QueryTerm)

        var tag: String {
            switch self {
            case .field: return "fld"
            case .term(let term): return term.kind.tag
            }
        }

        var spokenName: String {
            switch self {
            case .field: return "field"
            case .term(let term): return term.kind.spokenName
            }
        }
    }

    let role: Role
    /// What the row reads as — `status`, `$elemMatch`.
    let label: String
    /// Section header this row sits under.
    let section: String
    /// One sentence shown beside the highlighted row.
    let summary: String
    /// `str · int` for a field, `nil` for a term.
    let detail: String?
    /// `63%`.
    let presenceText: String?
    /// `idx 1`.
    let indexBadge: String?
    /// The text accepting inserts, and its tab stops.
    let insertion: Snippet.Expansion

    var id: String { section + "\u{1}" + label }

    /// Full spoken row for VoiceOver (NFR-2).
    var accessibilityText: String {
        var parts = [label, role.spokenName]
        if let detail { parts.append(detail) }
        if let presenceText { parts.append("present in \(presenceText) of documents") }
        if indexBadge != nil { parts.append("indexed") }
        parts.append(summary)
        return parts.joined(separator: ", ")
    }
}

/// What the panel should show, including why it has nothing.
struct CompletionList: Equatable, Sendable {

    let items: [Completion]
    /// Honest provenance line — `fields from this page + indexes`.
    let footer: String
    /// `true` when running a sample would meaningfully improve this list.
    let offersSample: Bool

    var isEmpty: Bool { items.isEmpty }

    static let none = CompletionList(items: [], footer: "", offersSample: false)
}

// MARK: - Engine

/// Turns a caret position plus what is known about the collection into a ranked list (QRY-5).
///
/// Pure and synchronous: it runs inside a keystroke, so it may not touch the network, the cache or
/// the view. Everything it needs arrives in ``CompletionSources``.
enum CompletionEngine {

    /// Rows shown at once. Beyond this the list stops being scannable and starts being a database.
    static let defaultLimit = 40

    /// Ranked suggestions for `context`.
    static func completions(
        for context: QueryContext.Resolved,
        sources: CompletionSources,
        limit: Int = defaultLimit
    ) -> CompletionList {

        guard context.acceptsCompletions else { return .none }

        let dialect = sources.dialect
        let prefix = context.prefix
        var items: [Completion] = []

        switch context.slot {
        case .key, .string(_, _, isKeyPosition: true):
            items = keyCompletions(context: context, sources: sources, prefix: prefix)

        case .value(let field, let op):
            items = valueCompletions(
                field: field, op: op, dialect: dialect, sources: sources,
                prefix: prefix, quoted: false
            )

        case .string(let field, let op, _):
            items = valueCompletions(
                field: field, op: op, dialect: dialect, sources: sources,
                prefix: prefix, quoted: true
            )

        case .none, .helperArgument:
            return .none
        }

        return CompletionList(
            items: Array(items.prefix(limit)),
            footer: sources.provenanceText,
            offersSample: sources.canOfferSample
        )
    }

    // MARK: Key position

    /// A key slot takes field names and the operators that are legal as keys (`$and`, `$or`).
    private static func keyCompletions(
        context: QueryContext.Resolved,
        sources: CompletionSources,
        prefix: String
    ) -> [Completion] {

        let dialect = sources.dialect
        var items: [Completion] = []

        // An explicit `$` means the user is after an operator, so field names would be noise.
        let wantsOperatorsOnly = prefix.hasPrefix("$")

        if dialect.suggestsFieldNames && !wantsOperatorsOnly {
            items += rankedFields(sources.fields, prefix: prefix, path: context.path)
                .map { field in
                    Completion(
                        role: .field(field),
                        label: relativeLabel(field.path, under: context.path),
                        section: field.isIndexed ? Section.indexed : Section.fields,
                        summary: fieldSummary(field),
                        detail: field.typeSummary,
                        presenceText: field.presenceText,
                        indexBadge: field.indexBadgeText,
                        insertion: keyInsertion(
                            relativeLabel(field.path, under: context.path),
                            quoted: isQuotedContext(context)
                        )
                    )
                }
        }

        items += rankedTerms(QueryVocabulary.terms(for: dialect), prefix: prefix)
            .map { term in
                Completion(
                    role: .term(term),
                    label: term.name,
                    section: term.group,
                    summary: term.summary,
                    detail: nil,
                    presenceText: nil,
                    indexBadge: nil,
                    insertion: term.insertion()
                )
            }

        return items
    }

    // MARK: Value position

    private static func valueCompletions(
        field: String?,
        op: String?,
        dialect: QueryDialect,
        sources: CompletionSources,
        prefix: String,
        quoted: Bool
    ) -> [Completion] {

        // Inside quotes only literal text belongs — inserting `{ $gt: … }` into the middle of a
        // string would produce nonsense.
        if quoted { return [] }

        var items: [Completion] = []

        // `{ total: ⌶` — the most useful thing here is a whole operator expression, brace and all.
        if op == nil, dialect.termKinds.contains(.queryOperator) || dialect.termKinds.contains(.updateOperator) {
            let operators = QueryVocabulary.terms(for: dialect)
                .filter { $0.kind == .queryOperator || $0.kind == .updateOperator }
            items += rankedTerms(operators, prefix: prefix).map { term in
                Completion(
                    role: .term(term),
                    label: term.name,
                    section: term.group,
                    summary: term.summary,
                    detail: nil,
                    presenceText: nil,
                    indexBadge: nil,
                    insertion: wrappedInBraces(term)
                )
            }
        }

        // Anything else the dialect allows in a value slot: literals, type helpers, `1` / `-1`.
        let valueKinds: [QueryTerm.Kind] = [
            .literal, .typeHelper, .projectionValue, .sortValue, .variable, .aggregationExpression,
        ]
        let valueTerms = QueryVocabulary.terms(for: dialect).filter { valueKinds.contains($0.kind) }
        items += rankedTerms(valueTerms, prefix: prefix).map { term in
            Completion(
                role: .term(term),
                label: term.name,
                section: term.group,
                summary: term.summary,
                detail: nil,
                presenceText: nil,
                indexBadge: nil,
                insertion: term.insertion()
            )
        }

        return items
    }

    // MARK: Ranking

    enum Section {
        static let indexed = "Indexed fields"
        static let fields = "Fields"
    }

    /// Prefix matches beat substring matches; within each, indexed fields beat unindexed, then
    /// how common the field is, then alphabetical so the order is stable between keystrokes.
    static func rankedFields(
        _ fields: [FieldCandidate],
        prefix: String,
        path: [String] = []
    ) -> [FieldCandidate] {

        // Inside `{ customer: { ⌶` only `customer.*` fields are reachable, and they should read as
        // `email`, not `customer.email`.
        let scoped = path.isEmpty
            ? fields
            : fields.filter { $0.path.hasPrefix(path.joined(separator: ".") + ".") }

        let needle = prefix.lowercased()
        guard !needle.isEmpty else {
            return scoped.sorted(by: fieldOrder)
        }

        let prefixed = scoped.filter { relativeLabel($0.path, under: path).lowercased().hasPrefix(needle) }
        let contained = scoped.filter {
            let label = relativeLabel($0.path, under: path).lowercased()
            return !label.hasPrefix(needle) && label.contains(needle)
        }
        return prefixed.sorted(by: fieldOrder) + contained.sorted(by: fieldOrder)
    }

    private static func fieldOrder(_ a: FieldCandidate, _ b: FieldCandidate) -> Bool {
        // A field on the leading edge of an index is the one that actually makes a query fast.
        let aIndex = a.indexPosition ?? Int.max
        let bIndex = b.indexPosition ?? Int.max
        if aIndex != bIndex { return aIndex < bIndex }

        let aWeight = a.presenceFraction ?? a.pageWeight
        let bWeight = b.presenceFraction ?? b.pageWeight
        if aWeight != bWeight { return aWeight > bWeight }

        return a.path < b.path
    }

    /// Operators match with or without the leading `$`, so typing `elem` finds `$elemMatch`
    /// without having to remember the sigil first.
    static func rankedTerms(_ terms: [QueryTerm], prefix: String) -> [QueryTerm] {
        let needle = prefix.lowercased()
        guard !needle.isEmpty else { return grouped(terms) }

        let bare = needle.hasPrefix("$") ? String(needle.dropFirst()) : needle

        func score(_ term: QueryTerm) -> Int? {
            let name = term.name.lowercased()
            let stripped = name.hasPrefix("$") ? String(name.dropFirst()) : name
            if name.hasPrefix(needle) { return 0 }
            if stripped.hasPrefix(bare) { return 1 }
            if stripped.contains(bare) { return 2 }
            return nil
        }

        // Ties break on the vocabulary's own order, not alphabetically. `QueryVocabulary` lists
        // terms by kind and then by usefulness, and that ordering carries real information a name
        // sort throws away: at a pipeline stage position every candidate scores the same, and
        // alphabetically that puts `$$CURRENT` and `$add` above `$match`.
        return grouped(
            terms
                .enumerated()
                .compactMap { position, term in score(term).map { (term, $0, position) } }
                .sorted { left, right in
                    left.1 != right.1 ? left.1 < right.1 : left.2 < right.2
                }
                .map(\.0)
        )
    }

    /// Keeps each group's rows together.
    ///
    /// Rank alone interleaves groups — `$all`, `$and`, `$bitsAllSet` come from Arrays, Logical and
    /// Bitwise in turn — which shatters the panel into one-row sections and repeats the same
    /// header further down. Groups are emitted in the order their best-ranked member appeared, so
    /// the closest match still leads the list and the section it belongs to comes with it.
    private static func grouped(_ terms: [QueryTerm]) -> [QueryTerm] {
        var order: [String] = []
        var buckets: [String: [QueryTerm]] = [:]
        for term in terms {
            if buckets[term.group] == nil { order.append(term.group) }
            buckets[term.group, default: []].append(term)
        }
        return order.flatMap { buckets[$0] ?? [] }
    }

    // MARK: Insertion

    /// `customer.email` shown as `email` when the caret is already inside `{ customer: {`.
    static func relativeLabel(_ path: String, under prefixPath: [String]) -> String {
        guard !prefixPath.isEmpty else { return path }
        let scope = prefixPath.joined(separator: ".") + "."
        return path.hasPrefix(scope) ? String(path.dropFirst(scope.count)) : path
    }

    /// A key needs its colon. A dotted path needs quoting, because `customer.email: 1` is not
    /// legal relaxed JSON while `"customer.email": 1` is.
    private static func keyInsertion(_ label: String, quoted: Bool) -> Snippet.Expansion {
        if quoted {
            // Already between quotes — insert the bare name and let the existing quotes stand.
            return Snippet.plain.expanded(fallback: label)
        }
        let needsQuotes = label.contains(".")
            || label.isEmpty
            || !label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
            || (label.first?.isNumber ?? false)
        let key = needsQuotes ? "\"\(label)\"" : label
        return Snippet("\(key): ${1:value}").expanded()
    }

    /// In a value slot an operator needs to bring its own braces: `{ total: ⌶` accepting `$gt`
    /// must yield `{ total: { $gt: value } }`, not `{ total: $gt: value }`.
    private static func wrappedInBraces(_ term: QueryTerm) -> Snippet.Expansion {
        let inner = term.snippet.isPlain ? "\(term.name): ${1:value}" : term.snippet.template
        return Snippet("{ \(inner) }").expanded()
    }

    private static func isQuotedContext(_ context: QueryContext.Resolved) -> Bool {
        if case .string = context.slot { return true }
        return false
    }

    private static func fieldSummary(_ field: FieldCandidate) -> String {
        if let name = field.indexName, let position = field.indexPosition {
            let place = position == 0 ? "leads" : "is field \(position + 1) of"
            return "\(field.path) — \(place) index \(name)."
        }
        if field.provenance.contains(.schemaSample), let presence = field.presenceText {
            return "\(field.path) — present in \(presence) of sampled documents."
        }
        return "\(field.path) — seen in the current page of results."
    }
}
