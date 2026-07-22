import Foundation
import MongoKitten

/// Sampling-based schema inference (SCHEMA-1/2/3).
///
/// Pure Swift, no SwiftUI, no server access: it is handed the documents `$sample` returned and
/// walks them into a field tree. That is what lets the whole thing run off the main actor inside
/// a cancellable `Task` and be unit-tested against hand-verified counts.
///
/// Counting rules, because every percentage in the UI depends on them:
///
/// * **Presence** of a field is `values recorded ÷ containers observed`. The container of a
///   top-level field is the sampled document; of a nested field, the parent *document value*
///   (so `customer.address.city` is a percentage of the documents that actually had
///   `customer.address`, not of the whole sample).
/// * **Type share** is `values of that type ÷ values recorded for the field`. It is kept separate
///   from presence so an `items[]` node — whose values are array elements, not documents — can
///   report both honestly.
/// * An **`items[]`** node holds the element-wise analysis of its parent array: its `valueCount`
///   is the number of elements seen, its parent count is the number of arrays, and it reports
///   "2.0 avg" rather than a meaningless presence percentage.
enum SchemaAnalyzer {

    // MARK: - Entry point

    /// Walks `documents` into a field tree.
    ///
    /// - Throws: `CancellationError` if the enclosing `Task` is cancelled mid-walk.
    static func analyse(
        documents: [BSONDocument],
        namespace: String,
        requestedSampleSize: Int,
        effectiveSampleSize: Int? = nil,
        collectionDocumentCount: Int64? = nil,
        samplingMilliseconds: Double = 0,
        options: SchemaAnalysisOptions = .default,
        analysedAt: Date = Date(),
        progress: ((Double) -> Void)? = nil
    ) throws -> SchemaAnalysisResult {

        let clock = ContinuousClock()
        let start = clock.now

        let root = NodeBuilder(name: "", queryPath: "", displayPath: "", kind: .field, depth: -1)
        var budget = NodeBudget(remaining: options.maximumTotalNodes)

        for (index, document) in documents.enumerated() {
            if index % 32 == 0 { try Task.checkCancellation() }
            ingest(document: document, into: root, depth: 0, options: options, budget: &budget)
            if let progress, documents.count > 0, index % 64 == 0 {
                progress(Double(index + 1) / Double(documents.count))
            }
        }
        progress?(1)

        let fields = root.orderedChildren.map {
            freeze($0, parentCount: root.objectObservations, options: options)
        }

        let elapsed = milliseconds(since: start, clock: clock)

        return SchemaAnalysisResult(
            namespace: namespace,
            requestedSampleSize: requestedSampleSize,
            effectiveSampleSize: effectiveSampleSize ?? documents.count,
            sampledDocumentCount: documents.count,
            collectionDocumentCount: collectionDocumentCount,
            samplingMilliseconds: samplingMilliseconds,
            analysisMilliseconds: elapsed,
            fields: fields,
            truncated: budget.truncated || root.subtreeTruncated,
            analysedAt: analysedAt
        )
    }

    // MARK: - Walk

    /// Ingests one document *as a container*: bumps the denominator its children are measured
    /// against, then records every field value.
    private static func ingest(
        document: BSONDocument,
        into node: NodeBuilder,
        depth: Int,
        options: SchemaAnalysisOptions,
        budget: inout NodeBudget
    ) {
        node.objectObservations += 1

        guard depth < options.maximumDepth else {
            node.depthTruncated = true
            return
        }

        for (key, value) in document {
            guard let child = node.child(
                named: key,
                queryPath: append(node.queryPath, key),
                displayPath: append(node.displayPath, key),
                kind: .field,
                depth: depth,
                options: options,
                budget: &budget
            ) else {
                node.childrenTruncated = true
                continue
            }
            record(value: value, into: child, depth: depth, options: options, budget: &budget)
        }
    }

    /// Records one observed value on `node` and recurses into documents and arrays.
    private static func record(
        value: Primitive,
        into node: NodeBuilder,
        depth: Int,
        options: SchemaAnalysisOptions,
        budget: inout NodeBudget
    ) {
        node.valueCount += 1
        let typeName = BSONBridge.typeName(value)
        node.bump(typeName)

        guard let document = value as? Document else {
            node.recordScalar(value, typeName: typeName, options: options)
            return
        }

        node.recordStructuralSample(document, typeName: typeName, options: options)

        if document.isArray {
            node.arrayObservations += 1

            guard let elementNode = node.child(
                named: "items[]",
                queryPath: node.queryPath,
                displayPath: node.displayPath + "[]",
                kind: .arrayElement,
                depth: depth + 1,
                options: options,
                budget: &budget
            ) else {
                node.childrenTruncated = true
                return
            }

            // Iterated rather than materialised through `document.values`: a 4 000-element array
            // must not allocate a 4 000-element Swift array just to be counted.
            var elementCount = 0
            for (_, element) in document {
                guard elementCount < options.maximumArrayElementsPerValue else {
                    node.childrenTruncated = true
                    break
                }
                elementCount += 1
                record(value: element, into: elementNode, depth: depth + 1, options: options, budget: &budget)
            }
            if elementCount > 0 { elementNode.nonEmptyParentObservations += 1 }
        } else {
            ingest(document: document, into: node, depth: depth + 1, options: options, budget: &budget)
        }
    }

    // MARK: - Freeze

    private static func freeze(
        _ node: NodeBuilder,
        parentCount: Int,
        options: SchemaAnalysisOptions
    ) -> SchemaFieldNode {

        let totalValues: Int = max(node.typeCounts.values.reduce(0, +), 1)
        var types: [SchemaTypeShare] = []
        types.reserveCapacity(node.typeCounts.count)
        for (typeName, count) in node.typeCounts {
            let fraction = Double(count) / Double(totalValues)
            types.append(SchemaTypeShare(typeName: typeName, count: count, fraction: fraction))
        }
        types.sort { lhs, rhs in
            lhs.count == rhs.count ? lhs.typeName < rhs.typeName : lhs.count > rhs.count
        }

        var samples: [SchemaSampleValue] = []
        for share in types {
            for box in node.sampleValues[share.typeName] ?? [] {
                if let value = SchemaSampleValue(box: box) { samples.append(value) }
            }
        }

        let trackedTotal: Int = node.distinct.values.reduce(0) { $0 + $1.count }
        var topValues: [SchemaValueCount] = []
        if !node.distinctOverflow, node.distinct.count <= options.lowCardinalityThreshold, trackedTotal > 0 {
            topValues.reserveCapacity(node.distinct.count)
            for entry in node.distinct.values {
                guard let value = SchemaSampleValue(box: entry.box) else { continue }
                topValues.append(
                    SchemaValueCount(
                        value: value,
                        count: entry.count,
                        fraction: Double(entry.count) / Double(trackedTotal)
                    )
                )
            }
            topValues.sort { lhs, rhs in
                lhs.count == rhs.count ? lhs.value.exactDisplay < rhs.value.exactDisplay : lhs.count > rhs.count
            }
        }

        let children = node.orderedChildren.map { child -> SchemaFieldNode in
            let denominator = child.kind == .arrayElement ? node.arrayObservations : node.objectObservations
            return freeze(child, parentCount: denominator, options: options)
        }

        return SchemaFieldNode(
            name: node.name,
            queryPath: node.queryPath,
            displayPath: node.displayPath,
            kind: node.kind,
            depth: max(node.depth, 0),
            valueCount: node.valueCount,
            parentCount: parentCount,
            nonEmptyParentCount: node.nonEmptyParentObservations,
            types: types,
            sampleValues: Array(samples.prefix(12)),
            topValues: topValues,
            distinctCount: node.distinctOverflow ? nil : node.distinct.count,
            numericRange: node.numericRange,
            dateRange: node.dateRange,
            children: children,
            childrenTruncated: node.childrenTruncated,
            depthTruncated: node.depthTruncated
        )
    }

    // MARK: - Helpers

    private static func append(_ path: String, _ segment: String) -> String {
        path.isEmpty ? segment : path + "." + segment
    }

    private static func milliseconds(since start: ContinuousClock.Instant, clock: ContinuousClock) -> Double {
        let duration = clock.now - start
        return Double(duration.components.seconds) * 1_000
            + Double(duration.components.attoseconds) / 1e15
    }

    // MARK: - Node budget

    /// Global cap on how many nodes one result may contain.
    private struct NodeBudget {
        var remaining: Int
        var truncated = false

        mutating func take() -> Bool {
            guard remaining > 0 else {
                truncated = true
                return false
            }
            remaining -= 1
            return true
        }
    }

    // MARK: - Mutable tree

    /// Accumulator for one field. A class, because the walk mutates it in place millions of times.
    private final class NodeBuilder {

        let name: String
        let queryPath: String
        let displayPath: String
        let kind: SchemaNodeKind
        let depth: Int

        var valueCount = 0
        var typeCounts: [String: Int] = [:]
        /// Boxed values (`["v": value]`) kept per type. Boxes rather than rendered
        /// ``SchemaSampleValue``s: rendering a Decimal128 or an ObjectId costs far more than the
        /// walk itself, so it happens once per *kept* value at freeze time, not once per
        /// *observed* value.
        var sampleValues: [String: [BSONDocument]] = [:]
        private var sampleValueKeys: Set<SchemaValueKey> = []

        /// Distinct sampled values with one representative box each.
        var distinct: [SchemaValueKey: (count: Int, box: BSONDocument)] = [:]
        var distinctOverflow = false

        var numericExtremes: (low: (Double, BSONDocument), high: (Double, BSONDocument))?
        var dateExtremes: (low: (Date, BSONDocument), high: (Date, BSONDocument))?

        /// Documents ingested here — the denominator of this node's field children.
        var objectObservations = 0
        /// Arrays observed here — the denominator of this node's `items[]` child.
        var arrayObservations = 0
        /// For an `items[]` node: how many of the parent's arrays had at least one element.
        var nonEmptyParentObservations = 0

        var childrenTruncated = false
        var depthTruncated = false

        private var children: [String: NodeBuilder] = [:]
        private var childOrder: [String] = []

        init(name: String, queryPath: String, displayPath: String, kind: SchemaNodeKind, depth: Int) {
            self.name = name
            self.queryPath = queryPath
            self.displayPath = displayPath
            self.kind = kind
            self.depth = depth
        }

        var orderedChildren: [NodeBuilder] {
            childOrder.compactMap { children[$0] }
        }

        var subtreeTruncated: Bool {
            childrenTruncated || depthTruncated || orderedChildren.contains { $0.subtreeTruncated }
        }

        func bump(_ typeName: String) {
            typeCounts[typeName, default: 0] += 1
        }

        /// Returns the child for `name`, creating it if the width and node budgets allow.
        func child(
            named name: String,
            queryPath: String,
            displayPath: String,
            kind: SchemaNodeKind,
            depth: Int,
            options: SchemaAnalysisOptions,
            budget: inout NodeBudget
        ) -> NodeBuilder? {
            if let existing = children[name] { return existing }
            guard children.count < options.maximumFieldsPerLevel, budget.take() else { return nil }
            let node = NodeBuilder(
                name: name,
                queryPath: queryPath,
                displayPath: displayPath,
                kind: kind,
                depth: depth
            )
            children[name] = node
            childOrder.append(name)
            return node
        }

        // MARK: Values

        func recordScalar(_ value: Primitive, typeName: String, options: SchemaAnalysisOptions) {
            let wantsSample = (sampleValues[typeName]?.count ?? 0) < options.maximumSampleValuesPerType

            // Boxing a value costs an allocation, and the walk sees tens of thousands of values;
            // only values the result will actually keep are boxed. The cheap identity key is
            // enough to decide.
            if wantsSample || !distinctOverflow {
                let key = SchemaValueKey(value)
                if wantsSample, sampleValueKeys.insert(key).inserted {
                    sampleValues[typeName, default: []].append(["v": value])
                }
                if !distinctOverflow {
                    if let existing = distinct[key] {
                        distinct[key] = (count: existing.count + 1, box: existing.box)
                    } else if distinct.count < options.distinctTrackingLimit {
                        distinct[key] = (count: 1, box: ["v": value])
                    } else {
                        distinctOverflow = true
                        distinct.removeAll(keepingCapacity: false)
                    }
                }
            }

            if let number = SchemaNumeric.double(from: value) {
                if var extremes = numericExtremes {
                    if number < extremes.low.0 { extremes.low = (number, ["v": value]) }
                    if number > extremes.high.0 { extremes.high = (number, ["v": value]) }
                    numericExtremes = extremes
                } else {
                    let box: BSONDocument = ["v": value]
                    numericExtremes = (low: (number, box), high: (number, box))
                }
            }
            if let date = value as? Date {
                if var extremes = dateExtremes {
                    if date < extremes.low.0 { extremes.low = (date, ["v": value]) }
                    if date > extremes.high.0 { extremes.high = (date, ["v": value]) }
                    dateExtremes = extremes
                } else {
                    let box: BSONDocument = ["v": value]
                    dateExtremes = (low: (date, box), high: (date, box))
                }
            }
        }

        /// Documents and arrays get a preview chip but never take part in distinct counting —
        /// "how many distinct sub-documents" is not a question the schema tab answers.
        func recordStructuralSample(_ document: Document, typeName: String, options: SchemaAnalysisOptions) {
            distinctOverflow = true
            distinct.removeAll(keepingCapacity: false)
            guard (sampleValues[typeName]?.count ?? 0) < options.maximumSampleValuesPerType else { return }
            sampleValues[typeName, default: []].append(["v": document])
        }

        // MARK: Ranges

        var numericRange: SchemaRange? {
            guard let extremes = numericExtremes,
                  let minimum = SchemaSampleValue(box: extremes.low.1),
                  let maximum = SchemaSampleValue(box: extremes.high.1) else { return nil }
            return SchemaRange(minimum: minimum, maximum: maximum, label: "range")
        }

        var dateRange: SchemaRange? {
            guard let extremes = dateExtremes,
                  let minimum = SchemaSampleValue(box: extremes.low.1),
                  let maximum = SchemaSampleValue(box: extremes.high.1) else { return nil }
            return SchemaRange(minimum: minimum, maximum: maximum, label: "range")
        }
    }
}

// MARK: - Value identity

/// Allocation-free identity of a sampled scalar, used to count distinct values and to
/// de-duplicate sample chips.
///
/// Boxing every observed value into a BSON document to use it as a dictionary key more than
/// doubled the cost of the walk (measured on 1 000 `shop.orders` documents), so the walk hashes
/// this instead and boxes only the values the result keeps.
///
/// Int32 and Int64 with the same magnitude share a key: the *type distribution* still counts them
/// apart, only the "distinct values" list treats `5` as one value.
enum SchemaValueKey: Hashable {
    case string(String)
    case integer(Int64)
    case double(Double)
    case boolean(Bool)
    case date(Date)
    case objectID(String)
    case decimal(UInt64, UInt64)
    case null
    case other(String)

    init(_ value: Primitive) {
        switch value {
        case let text as String: self = .string(text)
        case let number as Int32: self = .integer(Int64(number))
        case let number as Int: self = .integer(Int64(number))
        case let number as Double: self = .double(number)
        case let flag as Bool: self = .boolean(flag)
        case let date as Date: self = .date(date)
        case let objectID as ObjectId: self = .objectID(objectID.hexString)
        case is Null: self = .null
        default:
            if let decimal = BSONBridge.decimal128(value) {
                self = .decimal(decimal.high, decimal.low)
            } else {
                self = .other(BSONBridge.rawDisplay(value, settings: SchemaAnalysisOptions.identityDisplaySettings))
            }
        }
    }
}

// MARK: - Numeric coercion

/// Turns every numeric BSON type into a `Double`, used **only** to order values when tracking a
/// field's min and max (SCHEMA-3). The extremes themselves are kept as the original BSON values,
/// so what the reader sees is never a `Double` round-trip of their Decimal128 money.
///
/// The decimal128 conversion goes straight from the coefficient bits and the exponent rather than
/// through ``KalakiDecimal128/description`` — the exact decimal renderer divides a 128-bit integer
/// digit by digit, which costs more than the entire schema walk when a collection carries four
/// decimals per document (`shop.orders` does).
enum SchemaNumeric {

    /// 2^64, the weight of the coefficient's high word.
    private static let highWordScale = 18_446_744_073_709_551_616.0

    static func double(from value: Primitive) -> Double? {
        switch value {
        case let number as Int32: return Double(number)
        case let number as Int: return Double(number)
        case let number as Double: return number
        default:
            guard let decimal = BSONBridge.decimal128(value) else { return nil }
            return self.double(from: decimal)
        }
    }

    static func double(from decimal: KalakiDecimal128) -> Double? {
        if decimal.isNaN { return nil }
        if decimal.isInfinite { return decimal.isNegative ? -.infinity : .infinity }
        let coefficient = decimal.coefficient
        let magnitude = Double(coefficient.high) * highWordScale + Double(coefficient.low)
        let scaled = magnitude * pow(10, Double(decimal.exponent))
        return decimal.isNegative ? -scaled : scaled
    }
}
