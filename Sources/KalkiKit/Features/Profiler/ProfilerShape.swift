import Foundation
import MongoKitten

/// Everything the profiler tab knows how to *derive* from `system.profile`, kept free of I/O and
/// of SwiftUI so it can be asserted directly.
///
/// The service layer (``ProfilerEntry``, ``ScanEfficiency``) answers "what did the server record".
/// This file answers the three questions that make the recording worth reading:
///
/// 1. which of these ten thousand rows are the same query (``ProfilerShape``),
/// 2. is this one slow because an index is missing (``ProfilerInsight``),
/// 3. and if so, which index (``ProfilerIndexSuggestion``).

// MARK: - Shape

/// One profiled operation reduced to its *shape*: the same query with its values removed.
///
/// A busy server writes one entry per operation, so reading `system.profile` row by row is reading
/// a log. The object worth looking at is the query shape — `{ tier: ?, n: { $gt: ? } }` — because
/// one missing index shows up as ten thousand rows and exactly one fix.
///
/// Values are replaced by `?`; operators are kept, because `$gt` and `$eq` want different index
/// positions; and keys are sorted, so `{ a: 1, b: 2 }` and `{ b: 2, a: 1 }` fold into one shape
/// the way the server's own `queryHash` folds them. Sort documents are the exception — their key
/// order and direction *are* the shape, since that is what an index has to match.
struct ProfilerShape: Hashable, Sendable {

    /// The marker a removed value leaves behind.
    static let placeholder = "?"

    /// The command that ran: `find`, `update`, `aggregate`, `count`, … Derived from the entry's
    /// coarse `op` plus the first key of the recorded command, because the profiler files
    /// `aggregate`, `count` and `distinct` all under `op: "command"`.
    var command: String
    /// `shop.orders`.
    var namespace: String
    /// The predicate with its values removed, or `nil` for an operation that has none (an insert).
    var predicate: BSONDocument?
    /// The sort exactly as recorded.
    var sort: BSONDocument?
    /// Aggregation stage names in pipeline order.
    var stages: [String]
    /// The canonical one-line signature. This is the grouping key and what the table shows.
    var text: String

    /// ``text`` without its `command namespace` prefix, for the table — which already spends a
    /// column on each. Empty for an operation that carries no predicate, pipeline or sort.
    var detailText: String {
        let prefix = "\(command) \(namespace)"
        guard text.hasPrefix(prefix) else { return text }
        return String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
    }

    /// The collection half of ``namespace``.
    var collection: String? {
        let parts = namespace.split(separator: ".", maxSplits: 1)
        return parts.count == 2 ? String(parts[1]) : nil
    }

    var database: String? {
        namespace.split(separator: ".", maxSplits: 1).first.map(String.init)
    }

    /// `true` when this shape is a read whose predicate an index could serve — the only kind of
    /// operation the tab offers an index for or hands to Explain.
    var isIndexableRead: Bool {
        guard let predicate, !predicate.keys.isEmpty else { return false }
        return ProfilerShape.readCommands.contains(command)
    }

    /// Commands whose predicate is a `find`-shaped filter. `insert` is absent because it has no
    /// predicate; `getmore` because the profiler records the continuation, not the query.
    static let readCommands: Set<String> = [
        "find", "count", "distinct", "aggregate", "update", "delete", "findAndModify",
    ]

    // MARK: Derivation

    static func of(_ entry: ProfilerEntry) -> ProfilerShape {
        let command = commandName(op: entry.op, command: entry.command)
        let predicate = rawPredicate(of: entry).map(normalised)
        let sort = rawSort(of: entry)
        let stages = pipelineStages(in: entry.command)

        return ProfilerShape(
            command: command,
            namespace: entry.ns,
            predicate: predicate,
            sort: sort,
            stages: stages,
            text: signature(
                command: command,
                namespace: entry.ns,
                predicate: predicate,
                sort: sort,
                stages: stages
            )
        )
    }

    /// The profiler's `op` is coarse — `query`, `command`, `update`, `remove`, `insert`,
    /// `getmore`. For `command` the useful name is the first key of the recorded command, which
    /// is where `aggregate`, `count`, `distinct` and `findAndModify` hide.
    static func commandName(op: String, command: BSONDocument) -> String {
        switch op {
        case "query": return "find"
        case "remove": return "delete"
        case "command", "": break
        default: return op
        }
        guard let first = command.keys.first(where: { !$0.hasPrefix("$") }) else { return "command" }
        return first
    }

    /// The predicate exactly as the server recorded it, values intact.
    ///
    /// Field names differ per operation: a find carries `filter`, the write commands carry `q`
    /// (either directly, as the profiler writes them, or inside a `updates`/`deletes` batch), and
    /// `count`/`distinct`/`findAndModify` carry `query`. An aggregation's predicate is its leading
    /// `$match`, and only a *leading* one — a `$match` after a `$group` filters computed rows and
    /// no index on the collection can serve it.
    static func rawPredicate(of entry: ProfilerEntry) -> BSONDocument? {
        let command = entry.command
        if let filter = command["filter"] as? Document { return filter }
        if let query = command["q"] as? Document { return query }
        if let query = command["query"] as? Document { return query }
        if let batch = (command["updates"] ?? command["deletes"]) as? Document,
           let first = batch.values.first as? Document,
           let query = first["q"] as? Document {
            return query
        }
        if let pipeline = command["pipeline"] as? Document,
           let first = pipeline.values.first as? Document,
           let match = first["$match"] as? Document {
            return match
        }
        return nil
    }

    static func rawSort(of entry: ProfilerEntry) -> BSONDocument? {
        let command = entry.command
        if let sort = command["sort"] as? Document, !sort.keys.isEmpty { return sort }
        if let pipeline = command["pipeline"] as? Document {
            for case let stage as Document in pipeline.values {
                if let sort = stage["$sort"] as? Document, !sort.keys.isEmpty { return sort }
                // Only a $sort the planner can still push into the index scan counts, and once a
                // reshaping stage has run it cannot.
                if stage["$group"] != nil || stage["$unwind"] != nil { return nil }
            }
        }
        return nil
    }

    static func pipelineStages(in command: BSONDocument) -> [String] {
        guard let pipeline = command["pipeline"] as? Document else { return [] }
        return pipeline.values.compactMap { ($0 as? Document)?.keys.first }
    }

    // MARK: Normalisation

    /// Replaces every value with ``placeholder`` and sorts keys, leaving operators in place.
    static func normalised(_ document: BSONDocument) -> BSONDocument {
        guard !document.isArray else { return collapsedArray(document) }
        var result = BSONDocument()
        for key in document.keys.sorted() {
            result[key] = normalisedValue(document[key])
        }
        return result
    }

    private static func normalisedValue(_ value: Primitive?) -> Primitive {
        guard let nested = value as? Document else { return placeholder }
        return normalised(nested)
    }

    /// An `$in` of three values and an `$in` of three hundred are the same query; the array is
    /// collapsed to a single element so the count cannot split one shape into many.
    private static func collapsedArray(_ document: BSONDocument) -> BSONDocument {
        guard let first = document.values.first else { return Document(isArray: true) }
        return Document.array([normalisedValue(first)])
    }

    // MARK: Rendering

    static func signature(
        command: String,
        namespace: String,
        predicate: BSONDocument?,
        sort: BSONDocument?,
        stages: [String]
    ) -> String {
        var text = "\(command) \(namespace)"
        if let predicate { text += " " + render(predicate) }
        if !stages.isEmpty { text += " [" + stages.joined(separator: ", ") + "]" }
        if let sort, !sort.keys.isEmpty { text += " sort " + renderSort(sort) }
        return text
    }

    /// Renders a normalised document as `{ tier: ?, n: { $gt: ? } }`. Not JSON — the placeholder
    /// is deliberately unquoted, because this is a signature a human reads, not a value.
    static func render(_ document: BSONDocument) -> String {
        if document.isArray {
            let elements = document.values.map(renderValue)
            return "[" + elements.joined(separator: ", ") + "]"
        }
        guard !document.keys.isEmpty else { return "{}" }
        let body = document.pairs
            .map { "\($0.key): \(renderValue($0.value))" }
            .joined(separator: ", ")
        return "{ " + body + " }"
    }

    private static func renderValue(_ value: Primitive) -> String {
        if let nested = value as? Document { return render(nested) }
        return placeholder
    }

    /// Sorts keep their real directions: `{ placedAt: -1 }`.
    static func renderSort(_ sort: BSONDocument) -> String {
        let body = sort.pairs
            .map { "\($0.key): \(direction(of: $0.value))" }
            .joined(separator: ", ")
        return "{ " + body + " }"
    }

    /// `-1` for anything negative, `1` otherwise. A `$meta` sort has no direction an index can
    /// match, and reads as ascending rather than pretending to know better.
    static func direction(of value: Primitive?) -> Int {
        switch value {
        case let number as Int: return number < 0 ? -1 : 1
        case let number as Int32: return number < 0 ? -1 : 1
        case let number as Double: return number < 0 ? -1 : 1
        default: return 1
        }
    }
}

// MARK: - Insight

/// What a profiled shape is telling you. The whole point of the tab: `millis` says a query was
/// slow, this says why, and whether an index is the fix.
enum ProfilerInsight: String, Hashable, Sendable, CaseIterable {

    /// Scanned the collection and threw most of it away. The query a missing index would fix.
    case missingIndex
    /// Scanned the collection even though an index starts on a field this filter constrains —
    /// so the index exists and the planner did not use it. Worth an explain, not a `createIndex`.
    case unusedIndex
    /// An index was used and still read far more than it returned: wrong index, or not selective
    /// enough for this filter.
    case inefficientIndex
    /// A collection scan that returned most of what it read — a full read, which is what was
    /// asked for. Noted, not flagged.
    case collectionScan
    /// Efficient by ratio and still over the slow threshold: a blocking sort, a lock wait, very
    /// large documents. The profiler cannot tell which; explain can.
    case slow
    case healthy
    /// The profiler recorded no counters for this operation (an insert, a command).
    case unmeasured

    /// Table label.
    var label: String {
        switch self {
        case .missingIndex: return "Missing index"
        case .unusedIndex: return "Index not used"
        case .inefficientIndex: return "Poor index"
        case .collectionScan: return "Full scan"
        case .slow: return "Slow"
        case .healthy: return "OK"
        case .unmeasured: return "—"
        }
    }

    /// One sentence for the detail card and the row tooltip.
    var detail: String {
        switch self {
        case .missingIndex:
            return "MongoDB read the whole collection and returned a fraction of it. This is the "
                + "shape an index would fix."
        case .unusedIndex:
            return "An index already starts on a field this filter constrains, and the query "
                + "still scanned. Check the plan before adding another index."
        case .inefficientIndex:
            return "An index was used and the server still examined far more than it returned — "
                + "the index is not selective enough for this filter, or its fields are in the "
                + "wrong order."
        case .collectionScan:
            return "A collection scan that returned most of what it read. That is a full read, "
                + "not a missing index — but it will not scale."
        case .slow:
            return "Efficient by examined-to-returned ratio and still slow: usually a blocking "
                + "sort, a lock wait, or very large documents."
        case .healthy:
            return "Examined about as much as it returned."
        case .unmeasured:
            return "The profiler recorded no examined or returned counters for this operation."
        }
    }

    /// Sort order for "worst first". Higher is worse.
    var severity: Int {
        switch self {
        case .missingIndex: return 5
        case .inefficientIndex: return 4
        case .unusedIndex: return 3
        case .collectionScan: return 2
        case .slow: return 1
        case .healthy, .unmeasured: return 0
        }
    }

    /// `true` for the insights the table badges and the summary counts as "worth acting on".
    var isFlagged: Bool { severity >= 3 }
}

// MARK: - Classification

/// Turns the server's counters into a ``ProfilerInsight``.
enum ProfilerAdvice {

    /// A scan of a few hundred documents is not news — it is what a small collection looks like,
    /// and flagging it teaches people to ignore the flag. Above this a scan is reported even when
    /// its ratio looks fine, because it is the thing that falls over at ten times the data.
    static let collectionScanFloor: Int64 = 1_000

    /// - Parameter hasIndexOnConstrainedField: whether any non-hidden index *starts* on a field
    ///   this filter constrains. `nil` when the index catalogue has never been read — in which
    ///   case the answer is left as "missing index", because the server itself reported a scan.
    static func insight(
        planSummary: String?,
        efficiency: ScanEfficiency,
        millis: Int,
        slowMS: Int,
        hasIndexOnConstrainedField: Bool?
    ) -> ProfilerInsight {
        let scanned = efficiency.isCollectionScan
            || (planSummary?.uppercased().contains("COLLSCAN") ?? false)

        switch efficiency.verdict {
        case .unknown:
            return millis >= slowMS ? .slow : .unmeasured

        case .wasteful, .severe:
            guard scanned else { return .inefficientIndex }
            return hasIndexOnConstrainedField == true ? .unusedIndex : .missingIndex

        case .ideal, .acceptable:
            if scanned, efficiency.docsExamined >= collectionScanFloor { return .collectionScan }
            return millis >= slowMS ? .slow : .healthy
        }
    }

    /// `true` when a non-hidden index starts on one of the fields this predicate constrains.
    ///
    /// Delegates to ``QueryPlanHint/coverage(of:leadingKeys:)`` — the same planner-shaped reading
    /// of the index catalogue the query bar uses for its scan warning, so the two features cannot
    /// disagree about what "indexed" means. An `.unknown` coverage (a `$expr`, a `$text`) is
    /// reported as `nil`: not knowing is not the same as knowing there is no index.
    static func hasIndexOnConstrainedField(
        predicate: BSONDocument?,
        indexes: [IndexKeyPath]
    ) -> Bool? {
        guard let predicate, !predicate.keys.isEmpty, !indexes.isEmpty else { return nil }
        let leadingKeys = Set(indexes.filter { !$0.isHidden && $0.position == 0 }.map(\.path))
        guard !leadingKeys.isEmpty else { return false }

        switch QueryPlanHint.coverage(of: predicate, leadingKeys: leadingKeys) {
        case .covered: return true
        case .uncovered: return false
        case .unknown: return nil
        }
    }
}

// MARK: - Index suggestion

/// A concrete index for a shape, in equality → sort → range order.
struct ProfilerIndexSuggestion: Hashable, Sendable {

    struct Key: Hashable, Sendable {
        let field: String
        /// `1` or `-1`.
        let direction: Int
    }

    let namespace: String
    let keys: [Key]
    /// Why the keys are in this order, in one sentence.
    let rationale: String

    /// `{ tier: 1, when: -1 }`.
    var keyText: String {
        "{ " + keys.map { "\($0.field): \($0.direction)" }.joined(separator: ", ") + " }"
    }

    /// `db.orders.createIndex({ tier: 1, when: -1 })` — pasteable into `mongosh`.
    var mongoshText: String {
        let collection = namespace.split(separator: ".", maxSplits: 1).last.map(String.init) ?? namespace
        return "db.\(BSONBridge.shellCollectionAccessor(collection)).createIndex(\(keyText))"
    }

    var keyDocument: BSONDocument {
        var document = BSONDocument()
        for key in keys { document[key.field] = key.direction }
        return document
    }
}

/// Reads a candidate index out of a query shape.
///
/// Follows MongoDB's own **equality, sort, range** ordering: fields matched exactly first (they
/// turn into a single point in the index), then the sort (so the scan comes out already ordered
/// and no blocking sort is needed), then range bounds (which can only be the last useful key).
///
/// It refuses far more often than it guesses. `$or`, `$expr`, `$text`, `$where` and friends are
/// planned in ways this does not model, and a wrong index costs write throughput and disk for
/// nothing — so when the shape is not one this can reason about, it says nothing at all.
enum ProfilerIndexAdvisor {

    /// More keys than this and the suggestion stops being an index and starts being a guess.
    static let maximumKeys = 4

    /// Operators whose field is matched exactly, so it belongs at the front of the key.
    static let equalityOperators: Set<String> = ["$eq", "$in", "$all"]

    /// Operators that bound a range. Useful, but only as the last key.
    static let rangeOperators: Set<String> = ["$gt", "$gte", "$lt", "$lte"]

    /// Operators that cannot select through an index in a way worth promising: a negation reads
    /// almost everything, `$exists: false` has no key to look up, `$regex` only helps when it is
    /// left-anchored, which the shape has thrown away.
    static let unusableOperators: Set<String> = [
        "$ne", "$nin", "$not", "$exists", "$regex", "$options", "$size", "$type", "$mod",
        "$elemMatch", "$near", "$nearSphere", "$geoWithin", "$geoIntersects", "$bitsAllSet",
        "$bitsAnySet", "$bitsAllClear", "$bitsAnyClear",
    ]

    static func suggestion(for shape: ProfilerShape) -> ProfilerIndexSuggestion? {
        guard shape.isIndexableRead, let predicate = shape.predicate else { return nil }

        var equality: [String] = []
        var range: [String] = []

        for pair in predicate.pairs {
            // A top-level operator ($or, $and, $expr, $text, …) is a planning question this does
            // not answer. Silence beats a wrong index.
            guard !pair.key.hasPrefix("$") else { return nil }

            switch classify(pair.value) {
            case .equality: equality.append(pair.key)
            case .range: range.append(pair.key)
            case .unusable: continue
            case .unknown: return nil
            }
        }

        var keys: [ProfilerIndexSuggestion.Key] = equality.map { .init(field: $0, direction: 1) }
        var sortFields: [String] = []

        if let sort = shape.sort {
            for pair in sort.pairs where !equality.contains(pair.key) {
                guard !pair.key.hasPrefix("$") else { continue }
                sortFields.append(pair.key)
                keys.append(.init(field: pair.key, direction: ProfilerShape.direction(of: pair.value)))
            }
        }

        let rangeFields = range.filter { !sortFields.contains($0) }
        keys.append(contentsOf: rangeFields.map { .init(field: $0, direction: 1) })

        guard !keys.isEmpty else { return nil }
        let trimmed = Array(keys.prefix(maximumKeys))

        return ProfilerIndexSuggestion(
            namespace: shape.namespace,
            keys: trimmed,
            rationale: rationale(
                equality: equality,
                sort: sortFields,
                range: rangeFields,
                truncated: keys.count > trimmed.count
            )
        )
    }

    // MARK: Classification

    private enum Role {
        case equality
        case range
        case unusable
        /// An operator this does not model — the whole suggestion is abandoned.
        case unknown
    }

    private static func classify(_ value: Primitive) -> Role {
        guard let document = value as? Document, !document.isArray else {
            // A bare value is an equality match.
            return .equality
        }
        let operators = document.keys.filter { $0.hasPrefix("$") }
        guard !operators.isEmpty else {
            // An embedded document is matched whole, which an index on the field can serve.
            return .equality
        }
        if operators.contains(where: unusableOperators.contains) { return .unusable }
        if operators.allSatisfy(equalityOperators.contains) { return .equality }
        if operators.allSatisfy({ rangeOperators.contains($0) || equalityOperators.contains($0) }) {
            return .range
        }
        return .unknown
    }

    private static func rationale(
        equality: [String],
        sort: [String],
        range: [String],
        truncated: Bool
    ) -> String {
        var parts: [String] = []
        if !equality.isEmpty { parts.append("equality on \(ListPhrase.and(equality))") }
        if !sort.isEmpty { parts.append("then the sort on \(ListPhrase.and(sort))") }
        if !range.isEmpty { parts.append("then the range on \(ListPhrase.and(range))") }
        var text = parts.joined(separator: ", ")
        text += " — MongoDB's equality, sort, range key order."
        if truncated {
            text += " Trimmed to \(maximumKeys) keys; a longer index costs more to maintain than "
                + "it saves."
        }
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

// MARK: - Group

/// Every entry that shares one shape, folded into one row.
struct ProfilerGroup: Identifiable, Hashable, Sendable {

    /// The shape signature when this row is a group, and a per-entry key when the table is showing
    /// every operation — two runs of one query are one shape but two rows, and a `ForEach` needs
    /// them to be distinguishable.
    let id: String
    let shape: ProfilerShape
    var count: Int
    var totalMillis: Int
    var maxMillis: Int
    var lastSeen: Date
    var docsExamined: Int64
    var keysExamined: Int64
    var returned: Int64
    /// Distinct plan summaries seen for this shape, in first-seen order. More than one means the
    /// planner changed its mind between runs — usually a plan-cache eviction.
    var planSummaries: [String]
    /// The slowest entry of the group, kept whole so Explain can be handed the real values.
    var slowest: ProfilerEntry

    /// The group's efficiency, summed rather than averaged: a thousand runs of one bad query
    /// should read as the work it actually cost, not as one instance of it.
    var efficiency: ScanEfficiency {
        ScanEfficiency(docsExamined: docsExamined, keysExamined: keysExamined, returned: returned)
    }

    var averageMillis: Double { count == 0 ? 0 : Double(totalMillis) / Double(count) }

    var planSummaryText: String {
        planSummaries.isEmpty ? "—" : planSummaries.joined(separator: " / ")
    }

    /// Free-text match for the filter field: namespace, command, shape and plan.
    func matches(_ needle: String) -> Bool {
        let trimmed = needle.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return true }
        let haystack = [shape.text, shape.namespace, shape.command, planSummaryText]
            .joined(separator: " ")
        return haystack.localizedCaseInsensitiveContains(trimmed)
    }
}

// MARK: - Grouping

enum ProfilerGrouping {

    /// Folds entries into shapes. Input order is preserved for ties, and the server hands them
    /// back newest-first, so equal rows stay in "most recent first" order.
    static func groups(from entries: [ProfilerEntry]) -> [ProfilerGroup] {
        var order: [String] = []
        var byKey: [String: ProfilerGroup] = [:]

        for entry in entries {
            let shape = ProfilerShape.of(entry)
            let key = shape.text

            if var group = byKey[key] {
                group.count += 1
                group.totalMillis += entry.millis
                group.docsExamined += entry.docsExamined
                group.keysExamined += entry.keysExamined
                group.returned += entry.nreturned
                group.lastSeen = max(group.lastSeen, entry.ts)
                if entry.millis > group.maxMillis {
                    group.maxMillis = entry.millis
                    group.slowest = entry
                }
                if let plan = entry.planSummary, !group.planSummaries.contains(plan) {
                    group.planSummaries.append(plan)
                }
                byKey[key] = group
            } else {
                order.append(key)
                byKey[key] = ProfilerGroup(
                    id: key,
                    shape: shape,
                    count: 1,
                    totalMillis: entry.millis,
                    maxMillis: entry.millis,
                    lastSeen: entry.ts,
                    docsExamined: entry.docsExamined,
                    keysExamined: entry.keysExamined,
                    returned: entry.nreturned,
                    planSummaries: entry.planSummary.map { [$0] } ?? [],
                    slowest: entry
                )
            }
        }

        return order.compactMap { byKey[$0] }
    }

    /// One row per entry, for the "every operation" view. Same row type as a group with a count of
    /// one, so the table draws one shape of row either way.
    static func rows(from entries: [ProfilerEntry]) -> [ProfilerGroup] {
        entries.enumerated().map { offset, entry in
            let shape = ProfilerShape.of(entry)
            return ProfilerGroup(
                id: "\(offset)|\(entry.id)",
                shape: shape,
                count: 1,
                totalMillis: entry.millis,
                maxMillis: entry.millis,
                lastSeen: entry.ts,
                docsExamined: entry.docsExamined,
                keysExamined: entry.keysExamined,
                returned: entry.nreturned,
                planSummaries: entry.planSummary.map { [$0] } ?? [],
                slowest: entry
            )
        }
    }
}

// MARK: - Sorting

/// The two orderings the task exists for, plus the two a human asks for next.
enum ProfilerSort: String, CaseIterable, Identifiable, Sendable {
    /// Slowest single run first.
    case duration
    /// Worst examined-to-returned ratio first — the missing-index order.
    case waste
    /// Most frequent shape first.
    case count
    case recent

    var id: String { rawValue }

    var label: String {
        switch self {
        case .duration: return "Slowest"
        case .waste: return "Most wasteful"
        case .count: return "Most frequent"
        case .recent: return "Most recent"
        }
    }

    var help: String {
        switch self {
        case .duration: return "Order by the slowest single run of each shape."
        case .waste: return "Order by documents examined per document returned — worst first."
        case .count: return "Order by how many times each shape ran."
        case .recent: return "Order by when each shape last ran."
        }
    }

    /// Sorts a list of groups. Ties fall back to duration, then to the shape text, so the order is
    /// total and a re-render cannot shuffle rows about.
    func sorted(_ groups: [ProfilerGroup]) -> [ProfilerGroup] {
        groups.sorted { lhs, rhs in
            switch self {
            case .duration:
                if lhs.maxMillis != rhs.maxMillis { return lhs.maxMillis > rhs.maxMillis }
            case .waste:
                let left = lhs.efficiency.documentsPerReturn ?? -1
                let right = rhs.efficiency.documentsPerReturn ?? -1
                if left != right { return left > right }
            case .count:
                if lhs.count != rhs.count { return lhs.count > rhs.count }
            case .recent:
                if lhs.lastSeen != rhs.lastSeen { return lhs.lastSeen > rhs.lastSeen }
            }
            if lhs.maxMillis != rhs.maxMillis { return lhs.maxMillis > rhs.maxMillis }
            return lhs.shape.text < rhs.shape.text
        }
    }
}

// MARK: - Formatting

/// Number and duration formatting for the profiler table. Layout metrics live in the view;
/// nothing here paints.
enum ProfilerFormat {

    /// `4 ms`, `1.2 s`.
    static func milliseconds(_ value: Int) -> String {
        value >= 1_000 ? String(format: "%.1f s", Double(value) / 1_000) : "\(value) ms"
    }

    /// `1.2k`, `842`.
    static func count(_ value: Int64) -> String { ShortCount.text(value) }

    static func count(_ value: Int) -> String { ShortCount.text(Int64(value)) }

    /// `1200×`, `3.4×`, `—` when nothing was examined.
    static func ratio(_ value: Double?) -> String {
        guard let value else { return "—" }
        if value >= 10 { return "\(Int(value.rounded()))×" }
        return String(format: "%.1f×", value)
    }

    /// `14:22:07` — the profiler is read within minutes of the operation, so the date is noise.
    static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter.string(from: date)
    }

    /// `2.1k examined → 5 returned` for the detail card.
    static func examined(_ efficiency: ScanEfficiency) -> String {
        "\(count(efficiency.docsExamined)) examined → \(count(efficiency.returned)) returned"
    }
}
