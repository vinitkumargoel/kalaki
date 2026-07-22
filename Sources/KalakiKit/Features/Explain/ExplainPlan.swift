import Foundation
import MongoKitten

// MARK: - Stage

/// One node of the execution plan (EXPLAIN-2).
///
/// A stage is built by merging what the two halves of an `explain` reply say about it:
/// `queryPlanner.winningPlan` describes the *shape* (`IXSCAN`, its `indexName`, its
/// `keyPattern`), while `executionStats.executionStages` describes what actually happened
/// (`nReturned`, `docsExamined`, `keysExamined`, `executionTimeMillisEstimate`). MongoDB emits
/// both trees in the same order, so Kalaki walks the execution tree — which repeats the planner's
/// descriptive fields — and falls back to the planner tree when `executionStats` is absent
/// (a `queryPlanner`-verbosity reply, or a server that refused to execute the plan).
struct ExplainStage: Identifiable, Hashable, Sendable {

    /// Path of child indices from the root, e.g. `0.1.0` — stable across re-runs.
    let id: String
    /// `IXSCAN`, `FETCH`, `COLLSCAN`, `$group`, …
    let name: String
    /// Indentation level in the tree.
    let depth: Int
    /// `indexName` for an `IXSCAN` / `COUNT_SCAN` / `DISTINCT_SCAN`.
    let indexName: String?
    /// `{ status: 1, placedAt: -1 }` for an index scan, `nil` otherwise.
    let keyPattern: BSONDocument?
    /// The stage's own residual filter, in mongosh literal syntax.
    let filterText: String?
    /// Documents this stage handed upwards.
    let nReturned: Int64?
    /// The server's own per-stage estimate, in milliseconds.
    let executionMS: Double?
    /// Documents this stage read from the collection (`FETCH` / `COLLSCAN`).
    let docsExamined: Int64?
    /// Index keys this stage read (`IXSCAN`).
    let keysExamined: Int64?
    /// Sort key for a `SORT` stage, or the aggregation stage's own specification.
    let specText: String?

    /// The stage that means "no index supported this query" (EXPLAIN-2's burnt-orange banner).
    var isCollectionScan: Bool { name == "COLLSCAN" }

    /// An in-memory sort — the other stage worth calling out, since it is the usual cause of a
    /// 32 MB `QueryExceededMemoryLimit`.
    var isBlockingSort: Bool { name == "SORT" || name == "$sort" }

    /// A pipeline stage rather than a query-planner stage.
    var isPipelineStage: Bool { name.hasPrefix("$") }

    /// Second line of the row: index name, key pattern, sort key or residual filter.
    var detailText: String? {
        if let indexName, let keyPattern {
            return indexName + "  " + ExplainFormat.document(keyPattern)
        }
        if let indexName { return indexName }
        if let specText { return specText }
        if let filterText { return filterText }
        return nil
    }

    /// `12 returned · 0.4 ms · 20 docs · 20 keys` — the mono metrics tail of a row.
    var metricsText: String {
        var parts: [String] = []
        if let nReturned { parts.append(ExplainFormat.count(nReturned) + " returned") }
        if let executionMS { parts.append(ExplainFormat.milliseconds(executionMS)) }
        if let docsExamined { parts.append(ExplainFormat.count(docsExamined) + " docs") }
        if let keysExamined { parts.append(ExplainFormat.count(keysExamined) + " keys") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Rejected plan

/// A plan the query planner considered and threw away (EXPLAIN-2 "winning/rejected plans").
struct ExplainRejectedPlan: Identifiable, Hashable, Sendable {
    let id: Int
    /// `IXSCAN placedAt_-1 → FETCH → LIMIT`, read root-last like the planner prints it.
    let summary: String
    /// Index names the plan would have used.
    let indexNames: [String]
}

// MARK: - Metrics

/// The header cards of the Explain tab (EXPLAIN-2).
struct ExplainMetrics: Hashable, Sendable {
    var nReturned: Int64?
    var docsExamined: Int64?
    var keysExamined: Int64?
    var executionMS: Double?
    /// `true` when the server reported `executionSuccess: false` (a plan that hit maxTimeMS).
    var executionSucceeded: Bool = true
    /// Server-reported reason an execution stopped early.
    var executionFailureMessage: String?

    /// Documents examined per document returned — the number that tells you whether the index
    /// is doing its job. `nil` when nothing was returned (the ratio would be meaningless).
    var examinedToReturnedRatio: Double? {
        guard let docsExamined, let nReturned, nReturned > 0 else { return nil }
        return Double(docsExamined) / Double(nReturned)
    }

    /// `1.0×` / `24.6×` / `—`.
    var ratioText: String {
        guard let ratio = examinedToReturnedRatio else { return "—" }
        return ExplainFormat.ratio(ratio)
    }

    /// A ratio this high means the query reads far more than it returns (EXPLAIN-2's warning
    /// tone on the ratio card). MongoDB's own guidance is 1:1 for a well-indexed query.
    static let concerningRatio: Double = 4
}

// MARK: - Plan

/// A parsed `explain("executionStats")` reply — everything the Explain tab renders.
struct ExplainPlan: Hashable, Sendable {

    /// What was explained, so the tab header can echo it.
    enum Kind: String, Hashable, Sendable {
        case find
        case aggregate
    }

    let kind: Kind
    /// `shop.orders`, straight from `queryPlanner.namespace` when the server supplies it.
    let namespace: String?
    /// Flattened, depth-annotated stage tree in execution order (root first).
    let stages: [ExplainStage]
    let rejectedPlans: [ExplainRejectedPlan]
    let metrics: ExplainMetrics
    /// Index names any stage of the winning plan actually used, in tree order.
    let indexNames: [String]
    /// The server version string from `serverInfo`, when the reply carries one.
    let serverVersion: String?
    /// The whole reply, kept for the raw-JSON disclosure and for Copy.
    let raw: BSONDocument

    /// EXPLAIN-2: a `COLLSCAN` anywhere in the winning plan raises the burnt-orange banner.
    var hasCollectionScan: Bool { stages.contains(where: \.isCollectionScan) }

    var hasBlockingSort: Bool { stages.contains(where: \.isBlockingSort) }

    /// The index the plan leans on, for the metrics card and its link to the Indexes tab.
    var primaryIndexName: String? { indexNames.first }

    /// `IXSCAN status_1_placedAt_-1 → FETCH → LIMIT` — the one-line plan summary.
    var summary: String {
        ExplainParser.summarise(stageNames: stages.filter { !$0.isPipelineStage }.map(\.name))
    }
}

// MARK: - Parser

/// Turns a raw `explain` reply into an ``ExplainPlan``.
///
/// Written as free functions over `BSONDocument` rather than as part of the view model so the
/// whole of EXPLAIN-2's interpretation is unit-testable against captured server replies, and so
/// a shape Kalaki has not seen degrades into "fewer fields shown" instead of a crash.
enum ExplainParser {

    /// Child keys a plan node can hang other nodes off, in the order MongoDB nests them.
    private static let childKeys = ["inputStage", "thenStage", "elseStage"]
    private static let childArrayKeys = ["inputStages", "shards"]

    /// Parses a reply from `explain: {find: …}` or `explain: {aggregate: …}`.
    static func parse(_ reply: BSONDocument) -> ExplainPlan {
        if let pipelineStages = reply["stages"] as? Document, !pipelineStages.isEmpty {
            return parseAggregation(reply, pipelineStages: pipelineStages)
        }
        return parseFind(reply)
    }

    // MARK: Find

    private static func parseFind(_ reply: BSONDocument) -> ExplainPlan {
        let planner = (reply["queryPlanner"] as? Document) ?? [:]
        let execution = reply["executionStats"] as? Document

        let root = executionRoot(execution) ?? plannerRoot(planner)
        var stages: [ExplainStage] = []
        if let root {
            appendStages(root, into: &stages, depth: 0, path: "0")
        }

        return ExplainPlan(
            kind: .find,
            namespace: planner.string(atPath: "namespace"),
            stages: stages,
            rejectedPlans: rejectedPlans(planner),
            metrics: metrics(execution),
            indexNames: indexNames(in: stages),
            serverVersion: reply.string(atPath: "serverInfo.version"),
            raw: reply
        )
    }

    // MARK: Aggregation

    /// An aggregation explain is a `stages` array: `$cursor` first (carrying a whole nested find
    /// explain), then one entry per pipeline stage with its own `nReturned` and time estimate.
    private static func parseAggregation(_ reply: BSONDocument, pipelineStages: Document) -> ExplainPlan {
        var stages: [ExplainStage] = []
        var namespace: String?
        var rejected: [ExplainRejectedPlan] = []
        var cursorMetrics = ExplainMetrics()
        var pipelineMS: Double = 0
        var lastReturned: Int64?

        for (offset, entry) in pipelineStages.values.enumerated() {
            guard let stage = entry as? Document, let name = stage.keys.first else { continue }
            let nReturned = stage.int64(atPath: "nReturned")
            let ms = stage.double(atPath: "executionTimeMillisEstimate")
            pipelineMS = max(pipelineMS, ms ?? 0)
            if let nReturned { lastReturned = nReturned }

            if name == "$cursor", let cursor = stage["$cursor"] as? Document {
                let planner = (cursor["queryPlanner"] as? Document) ?? [:]
                namespace = planner.string(atPath: "namespace")
                rejected = rejectedPlans(planner)
                let execution = cursor["executionStats"] as? Document
                cursorMetrics = metrics(execution)
                stages.append(
                    ExplainStage(
                        id: String(offset),
                        name: "$cursor",
                        depth: 0,
                        indexName: nil,
                        keyPattern: nil,
                        filterText: nil,
                        nReturned: nReturned,
                        executionMS: ms,
                        docsExamined: cursorMetrics.docsExamined,
                        keysExamined: cursorMetrics.keysExamined,
                        specText: nil
                    )
                )
                if let root = executionRoot(execution) ?? plannerRoot(planner) {
                    appendStages(root, into: &stages, depth: 1, path: "\(offset).0")
                }
            } else {
                stages.append(
                    ExplainStage(
                        id: String(offset),
                        name: name,
                        depth: 0,
                        indexName: nil,
                        keyPattern: nil,
                        filterText: nil,
                        nReturned: nReturned,
                        executionMS: ms,
                        docsExamined: nil,
                        keysExamined: nil,
                        specText: (stage[name] as? Document).map(ExplainFormat.document)
                    )
                )
            }
        }

        var metrics = cursorMetrics
        // The pipeline's own output, not the cursor's, is what the user asked for.
        metrics.nReturned = lastReturned ?? cursorMetrics.nReturned
        if let total = reply.double(atPath: "executionStats.executionTimeMillis") {
            metrics.executionMS = total
        } else {
            metrics.executionMS = max(cursorMetrics.executionMS ?? 0, pipelineMS)
        }

        return ExplainPlan(
            kind: .aggregate,
            namespace: namespace ?? reply.string(atPath: "command.aggregate"),
            stages: stages,
            rejectedPlans: rejected,
            metrics: metrics,
            indexNames: indexNames(in: stages),
            serverVersion: reply.string(atPath: "serverInfo.version"),
            raw: reply
        )
    }

    // MARK: Roots

    /// The execution tree, which repeats the planner's descriptive fields and adds the counters.
    private static func executionRoot(_ execution: Document?) -> Document? {
        execution?["executionStages"] as? Document
    }

    /// The planner tree. MongoDB 6+ wraps the classic plan in `queryPlan` when the SBE engine
    /// ran the query, so both spellings are accepted.
    private static func plannerRoot(_ planner: Document) -> Document? {
        guard let winning = planner["winningPlan"] as? Document else { return nil }
        return (winning["queryPlan"] as? Document) ?? winning
    }

    // MARK: Tree walk

    private static func appendStages(
        _ node: Document,
        into stages: inout [ExplainStage],
        depth: Int,
        path: String
    ) {
        let name = node.string(atPath: "stage") ?? node.string(atPath: "type") ?? "UNKNOWN"
        let keyPattern = node["keyPattern"] as? Document
        let sortPattern = node["sortPattern"] as? Document

        stages.append(
            ExplainStage(
                id: path,
                name: name,
                depth: depth,
                indexName: node.string(atPath: "indexName"),
                keyPattern: keyPattern,
                filterText: (node["filter"] as? Document).map(ExplainFormat.document),
                nReturned: node.int64(atPath: "nReturned"),
                executionMS: node.double(atPath: "executionTimeMillisEstimate"),
                docsExamined: node.int64(atPath: "docsExamined"),
                keysExamined: node.int64(atPath: "keysExamined"),
                specText: sortPattern.map(ExplainFormat.document)
            )
        )

        var childIndex = 0
        for key in childKeys {
            guard let child = node[key] as? Document else { continue }
            appendStages(child, into: &stages, depth: depth + 1, path: path + "." + String(childIndex))
            childIndex += 1
        }
        for key in childArrayKeys {
            guard let array = node[key] as? Document else { continue }
            for value in array.values {
                guard let child = value as? Document else { continue }
                appendStages(child, into: &stages, depth: depth + 1, path: path + "." + String(childIndex))
                childIndex += 1
            }
        }
    }

    // MARK: Pieces

    private static func metrics(_ execution: Document?) -> ExplainMetrics {
        guard let execution else { return ExplainMetrics() }
        let succeeded = execution.bool(atPath: "executionSuccess") ?? true
        return ExplainMetrics(
            nReturned: execution.int64(atPath: "nReturned"),
            docsExamined: execution.int64(atPath: "totalDocsExamined"),
            keysExamined: execution.int64(atPath: "totalKeysExamined"),
            executionMS: execution.double(atPath: "executionTimeMillis"),
            executionSucceeded: succeeded,
            executionFailureMessage: succeeded ? nil : execution.string(atPath: "errorMessage")
        )
    }

    private static func rejectedPlans(_ planner: Document) -> [ExplainRejectedPlan] {
        guard let rejected = planner["rejectedPlans"] as? Document else { return [] }
        return rejected.values.enumerated().compactMap { offset, value in
            guard let plan = value as? Document else { return nil }
            var stages: [ExplainStage] = []
            let root = (plan["queryPlan"] as? Document) ?? plan
            appendStages(root, into: &stages, depth: 0, path: "r\(offset)")
            return ExplainRejectedPlan(
                id: offset,
                summary: summarise(stageNames: stages.map(\.name)),
                indexNames: indexNames(in: stages)
            )
        }
    }

    private static func indexNames(in stages: [ExplainStage]) -> [String] {
        var seen: Set<String> = []
        var names: [String] = []
        for stage in stages {
            guard let name = stage.indexName, seen.insert(name).inserted else { continue }
            names.append(name)
        }
        return names
    }

    /// `IXSCAN → FETCH → LIMIT`: leaf first, because that is the order the work happens in.
    static func summarise(stageNames: [String]) -> String {
        guard !stageNames.isEmpty else { return "—" }
        return stageNames.reversed().joined(separator: " → ")
    }
}

// MARK: - Formatting

/// Number and document formatting for the Explain tab.
///
/// Grouping is fixed to `en_US_POSIX` for the same reason the status bar's counts are: an
/// examined-document figure is a technical number that has to read identically on every machine.
enum ExplainFormat {

    static func count(_ value: Int64) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        // en_US_POSIX does not group by default, which is the whole reason it is safe to pin to.
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.groupingSize = 3
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }

    /// `0.4 ms`, `12 ms`, `1,204 ms`.
    static func milliseconds(_ value: Double) -> String {
        if value < 1 { return String(format: "%.1f ms", value) }
        return count(Int64(value.rounded())) + " ms"
    }

    /// `1.0×`, `24.6×`, `1,204×`.
    static func ratio(_ value: Double) -> String {
        if value >= 100 { return count(Int64(value.rounded())) + "×" }
        return String(format: "%.1f×", value)
    }

    /// Compact shell-flavour extended JSON for a small document — key patterns, filters, sort
    /// keys. One line, because these are row subtitles.
    static func document(_ document: BSONDocument) -> String {
        BSONBridge.extendedJSON(value: document, flavor: .shell, pretty: false)
    }
}
