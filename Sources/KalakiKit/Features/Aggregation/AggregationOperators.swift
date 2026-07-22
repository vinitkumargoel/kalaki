import Foundation

/// One stage operator the "＋ Add Stage" picker can insert (AGG-1).
///
/// Every entry carries a **template body** rather than an empty `{ $match: {} }`, because a
/// half-written stage that already has the right shape is the difference between "I can see what
/// this operator wants" and a trip to the manual. The templates use field names that exist in
/// the seeded `shop` data where that is meaningful, and generic ones elsewhere.
struct AggregationOperator: Identifiable, Hashable, Sendable {

    /// Picker grouping — the picker lists sections in this order.
    enum Category: String, CaseIterable, Identifiable, Sendable {
        case filtering = "Filtering & paging"
        case shaping = "Reshaping"
        case grouping = "Grouping & counting"
        case joining = "Joining & arrays"
        case output = "Output (writes to the server)"

        var id: String { rawValue }
    }

    /// Operator key, including the leading `$`.
    let name: String
    let category: Category
    /// One sentence, shown under the name in the picker and as the card tooltip.
    let summary: String
    /// The full stage document the picker inserts.
    let template: String

    var id: String { name }

    /// `$out` and `$merge` write to the server — everything else is a pure read (AGG-5).
    var writes: Bool { AggregationOperator.writeOperators.contains(name) }

    /// The two stages that write. Also used by ``AggregationPipeline`` to raise the AGG-5 warning.
    static let writeOperators: Set<String> = ["$out", "$merge"]

    // MARK: - Catalogue

    static let all: [AggregationOperator] = [
        AggregationOperator(
            name: "$match",
            category: .filtering,
            summary: "Keeps only the documents that match a query filter.",
            template: "{ $match: { status: \"pending\" } }"
        ),
        AggregationOperator(
            name: "$limit",
            category: .filtering,
            summary: "Passes on at most N documents.",
            template: "{ $limit: 20 }"
        ),
        AggregationOperator(
            name: "$skip",
            category: .filtering,
            summary: "Discards the first N documents.",
            template: "{ $skip: 0 }"
        ),
        AggregationOperator(
            name: "$sample",
            category: .filtering,
            summary: "Takes N documents at random.",
            template: "{ $sample: { size: 100 } }"
        ),
        AggregationOperator(
            name: "$sort",
            category: .filtering,
            summary: "Orders documents by one or more fields (1 ascending, -1 descending).",
            template: "{ $sort: { placedAt: -1 } }"
        ),
        AggregationOperator(
            name: "$project",
            category: .shaping,
            summary: "Chooses which fields to keep, rename or compute.",
            template: "{ $project: { _id: 0, status: 1, total: 1 } }"
        ),
        AggregationOperator(
            name: "$addFields",
            category: .shaping,
            summary: "Adds computed fields, keeping everything already there.",
            template: "{ $addFields: { itemCount: { $size: \"$items\" } } }"
        ),
        AggregationOperator(
            name: "$set",
            category: .shaping,
            summary: "Alias of $addFields — adds or overwrites fields.",
            template: "{ $set: { itemCount: { $size: \"$items\" } } }"
        ),
        AggregationOperator(
            name: "$unset",
            category: .shaping,
            summary: "Removes fields from every document.",
            template: "{ $unset: [\"coupon\"] }"
        ),
        AggregationOperator(
            name: "$replaceRoot",
            category: .shaping,
            summary: "Promotes a sub-document to be the whole document.",
            template: "{ $replaceRoot: { newRoot: \"$customer\" } }"
        ),
        AggregationOperator(
            name: "$group",
            category: .grouping,
            summary: "Groups documents by a key and accumulates values.",
            template: "{ $group: { _id: \"$customer.email\", total: { $sum: \"$total\" }, orders: { $sum: 1 } } }"
        ),
        AggregationOperator(
            name: "$count",
            category: .grouping,
            summary: "Replaces the stream with a single count document.",
            template: "{ $count: \"total\" }"
        ),
        AggregationOperator(
            name: "$sortByCount",
            category: .grouping,
            summary: "Groups by an expression and sorts by frequency, descending.",
            template: "{ $sortByCount: \"$status\" }"
        ),
        AggregationOperator(
            name: "$bucket",
            category: .grouping,
            summary: "Buckets documents into explicit boundaries.",
            template: "{ $bucket: { groupBy: \"$total\", boundaries: [0, 100, 500, 1000], "
                + "default: \"other\", output: { count: { $sum: 1 } } } }"
        ),
        AggregationOperator(
            name: "$bucketAuto",
            category: .grouping,
            summary: "Buckets documents into N automatically chosen ranges.",
            template: "{ $bucketAuto: { groupBy: \"$total\", buckets: 5 } }"
        ),
        AggregationOperator(
            name: "$facet",
            category: .grouping,
            summary: "Runs several sub-pipelines over the same input in one pass.",
            template: "{ $facet: { byStatus: [ { $sortByCount: \"$status\" } ], "
                + "totals: [ { $count: \"documents\" } ] } }"
        ),
        AggregationOperator(
            name: "$unwind",
            category: .joining,
            summary: "Emits one document per element of an array field.",
            template: "{ $unwind: \"$items\" }"
        ),
        AggregationOperator(
            name: "$lookup",
            category: .joining,
            summary: "Left-outer-joins another collection in this database.",
            template: "{ $lookup: { from: \"customers\", localField: \"customer.email\", "
                + "foreignField: \"email\", as: \"customerDoc\" } }"
        ),
        AggregationOperator(
            name: "$graphLookup",
            category: .joining,
            summary: "Recursively follows a reference to build a hierarchy.",
            template: "{ $graphLookup: { from: \"categories\", startWith: \"$parentId\", "
                + "connectFromField: \"parentId\", connectToField: \"_id\", as: \"ancestors\" } }"
        ),
        AggregationOperator(
            name: "$unionWith",
            category: .joining,
            summary: "Appends the results of another collection's pipeline.",
            template: "{ $unionWith: { coll: \"carts\", pipeline: [ { $limit: 10 } ] } }"
        ),
        AggregationOperator(
            name: "$out",
            category: .output,
            summary: "Replaces a collection with the pipeline's output. Writes to the server.",
            template: "{ $out: \"pipeline_output\" }"
        ),
        AggregationOperator(
            name: "$merge",
            category: .output,
            summary: "Merges the pipeline's output into a collection. Writes to the server.",
            template: "{ $merge: { into: \"pipeline_output\", whenMatched: \"merge\", "
                + "whenNotMatched: \"insert\" } }"
        ),
    ]

    static func named(_ name: String) -> AggregationOperator? {
        all.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    /// Case-insensitive substring search over name and summary, name matches first (AGG-1).
    static func search(_ query: String) -> [AggregationOperator] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return all }
        let needle = trimmed.hasPrefix("$") ? String(trimmed.dropFirst()) : trimmed
        let byName = all.filter { $0.name.dropFirst().lowercased().contains(needle) }
        let bySummary = all.filter { operatorValue in
            !byName.contains(operatorValue) && operatorValue.summary.lowercased().contains(needle)
        }
        return byName + bySummary
    }

    /// A free-text operator the catalogue does not know about (AGG-1 "+ free-text any operator").
    ///
    /// The picker offers this whenever the search box holds something that could be an operator
    /// name, so a stage added by a future server release is one keystroke away rather than
    /// impossible.
    static func freeform(_ query: String) -> AggregationOperator? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let bare = trimmed.hasPrefix("$") ? String(trimmed.dropFirst()) : trimmed
        guard !bare.isEmpty,
              bare.allSatisfy({ $0.isLetter || $0.isNumber }),
              bare.first?.isNumber == false,
              named("$" + bare) == nil else { return nil }
        return AggregationOperator(
            name: "$" + bare,
            category: .shaping,
            summary: "Insert $\(bare) as a free-text stage — Kalaki does not validate unknown operators.",
            template: "{ $\(bare): {  } }"
        )
    }
}
