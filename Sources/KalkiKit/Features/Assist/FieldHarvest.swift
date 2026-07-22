import Foundation
import MongoKitten

/// Field paths read straight off the documents already on screen (QRY-5).
///
/// The cheapest possible completion source: the current page of results is in memory, so this
/// costs one walk over it and no server round trip at all. It is what makes the filter bar useful
/// the moment you have any results, long before anyone has thought to run Schema ▸ Analyze.
///
/// It is deliberately *not* a schema analyser. It knows nothing about presence percentages or type
/// distributions across the collection — only "these paths exist in the documents you can see".
/// ``SchemaAnalyzer`` remains the authority when a real sample has been taken.
enum FieldHarvest {

    /// How deep to walk into nested documents. Two levels covers `customer.email` and
    /// `address.geo.lat` stops at the level below; deeper paths are a rounding error in practice
    /// and each level multiplies the walk.
    static let defaultMaxDepth = 3

    /// Ceiling on the number of distinct paths collected, so a collection of wildly heterogeneous
    /// documents cannot turn one keystroke into an unbounded walk (VIEW-6's spirit).
    static let defaultLimit = 400

    /// Distinct dotted field paths across `documents`, in first-appearance order.
    ///
    /// First-appearance order matters: it mirrors ``DocumentsTable``'s column order, so the
    /// suggestions arrive in the same sequence as the columns the user is looking at.
    static func paths(
        in documents: [BSONDocument],
        maxDepth: Int = defaultMaxDepth,
        limit: Int = defaultLimit
    ) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []

        for document in documents {
            collect(document, prefix: "", depth: 1, maxDepth: maxDepth,
                    limit: limit, seen: &seen, ordered: &ordered)
            if ordered.count >= limit { break }
        }
        return ordered
    }

    /// Counts how often each path appears, so a field present in every document outranks one that
    /// showed up in a single stray document.
    static func frequencies(
        in documents: [BSONDocument],
        maxDepth: Int = defaultMaxDepth,
        limit: Int = defaultLimit
    ) -> [String: Int] {
        var counts: [String: Int] = [:]
        for document in documents {
            var seen = Set<String>()
            var ordered: [String] = []
            collect(document, prefix: "", depth: 1, maxDepth: maxDepth,
                    limit: limit, seen: &seen, ordered: &ordered)
            for path in ordered { counts[path, default: 0] += 1 }
        }
        return counts
    }

    // MARK: - Walk

    private static func collect(
        _ document: BSONDocument,
        prefix: String,
        depth: Int,
        maxDepth: Int,
        limit: Int,
        seen: inout Set<String>,
        ordered: inout [String]
    ) {
        // An array's keys are "0", "1", "2" — indices, not field names. In MongoDB a filter
        // reaches into an array by naming the field *inside* it (`items.sku`, not `items.0.sku`),
        // so array elements contribute their children under the array's own path.
        guard !document.isArray else {
            for pair in document.pairs {
                guard let nested = pair.value as? BSONDocument else { continue }
                collect(nested, prefix: prefix, depth: depth, maxDepth: maxDepth,
                        limit: limit, seen: &seen, ordered: &ordered)
            }
            return
        }

        for pair in document.pairs {
            guard ordered.count < limit else { return }
            let path = prefix.isEmpty ? pair.key : prefix + "." + pair.key
            if seen.insert(path).inserted { ordered.append(path) }

            guard depth < maxDepth, let nested = pair.value as? BSONDocument else { continue }
            collect(nested, prefix: path, depth: depth + 1, maxDepth: maxDepth,
                    limit: limit, seen: &seen, ordered: &ordered)
        }
    }
}
