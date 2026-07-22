import Foundation
import MongoKitten

// MARK: - Sampled value

/// One value observed while sampling, kept in a one-key BSON box so the original `Primitive`
/// survives into the UI (SCHEMA-4 builds `{ field: value }` filters out of exactly this value)
/// while the surrounding struct stays `Sendable` and `Hashable`.
struct SchemaSampleValue: Hashable, Sendable, Identifiable {

    /// ``BSONBridge/typeName(_:)`` vocabulary: `oid`, `str`, `int`, `dec`, `date`, `{ }`, `[ ]`…
    let typeName: String

    /// Rendered exactly as the table and tree render it (SET-4 display settings).
    let display: String

    /// Full, untruncated rendering — the identity used for distinct-value counting and the
    /// tooltip on a truncated chip.
    let exactDisplay: String

    /// `["v": value]`. `Document` is `Sendable` + `Hashable`, a bare `Primitive` is neither.
    private let box: BSONDocument

    var id: String { typeName + "\u{1}" + exactDisplay }

    /// The original BSON value, or `nil` if the box was somehow emptied.
    var primitive: Primitive? { box["v"] }

    var colorToken: BSONColorToken { primitive.map(BSONBridge.color) ?? .neutral }

    /// `true` when the chip's short form hides characters, so the row shows a tooltip.
    var isTruncated: Bool { display != exactDisplay }

    init(value: Primitive, settings: DisplaySettings = SchemaAnalysisOptions.valueDisplaySettings) {
        typeName = BSONBridge.typeName(value)
        exactDisplay = BSONBridge.rawDisplay(value, settings: SchemaAnalysisOptions.identityDisplaySettings)
        display = BSONBridge.display(value, settings: settings)
        box = ["v": value]
    }

    /// Renders a value the analyzer kept in its boxed form. Rendering is deferred to here so the
    /// walk never pays for a Decimal128 → string conversion it will throw away.
    init?(box: BSONDocument, settings: DisplaySettings = SchemaAnalysisOptions.valueDisplaySettings) {
        guard let value = box["v"] else { return nil }
        typeName = BSONBridge.typeName(value)
        exactDisplay = BSONBridge.rawDisplay(value, settings: SchemaAnalysisOptions.identityDisplaySettings)
        display = BSONBridge.display(value, settings: settings)
        self.box = box
    }
}

// MARK: - Type share

/// One BSON type found on a field, with its share of the field's recorded values (SCHEMA-2).
struct SchemaTypeShare: Hashable, Sendable, Identifiable {

    let typeName: String
    let count: Int
    /// Share of the values recorded for the field — the segment width of the distribution bar.
    let fraction: Double

    var id: String { typeName }

    var colorToken: BSONColorToken { SchemaTypeVocabulary.colorToken(for: typeName) }

    /// `$type` alias for the SCHEMA-4 "same type as this" filter.
    var mongoTypeAlias: String { SchemaTypeVocabulary.mongoAlias(for: typeName) }

    var percentText: String { SchemaFormat.percent(fraction) }
}

/// A distinct value with how often it was sampled (SCHEMA-3 top values).
struct SchemaValueCount: Hashable, Sendable, Identifiable {
    let value: SchemaSampleValue
    let count: Int
    let fraction: Double

    var id: String { value.id }
    var percentText: String { SchemaFormat.percent(fraction) }
}

/// Min–max span of a numeric or date field (SCHEMA-3).
struct SchemaRange: Hashable, Sendable {
    let minimum: SchemaSampleValue
    let maximum: SchemaSampleValue
    /// `numeric` or `date`, used for the row label.
    let label: String
}

// MARK: - Field node

/// What a node in the field tree represents.
enum SchemaNodeKind: String, Hashable, Sendable {
    /// A named field of a document.
    case field
    /// The synthetic `items[]` node holding the element-wise analysis of an array (SCHEMA-2).
    case arrayElement
}

/// One field (or array-element pseudo-field) of the sampled schema.
struct SchemaFieldNode: Identifiable, Hashable, Sendable {

    /// Unique within a result — the display path, which includes `items[]` segments.
    var id: String { displayPath }

    /// Last path segment: `customer`, `postal`, or `items[]`.
    let name: String

    /// Dot path usable in a MongoDB filter. Array-element segments are dropped, because
    /// `{ "items.sku": … }` is how MongoDB matches inside an array of subdocuments.
    let queryPath: String

    /// Path as shown to the reader, `items[].sku`.
    let displayPath: String

    let kind: SchemaNodeKind
    let depth: Int

    /// How many values were recorded for this field across the sample.
    let valueCount: Int

    /// How many parent containers could have carried it (documents for a field, arrays for an
    /// `items[]` node) — the denominator of the presence percentage.
    let parentCount: Int

    /// For an `items[]` node only: how many array instances were non-empty.
    let nonEmptyParentCount: Int

    /// Types found, most frequent first.
    let types: [SchemaTypeShare]

    /// First distinct values per type (SCHEMA-2 sample values).
    let sampleValues: [SchemaSampleValue]

    /// Non-nil when the field had ≤ ``SchemaAnalysisOptions/lowCardinalityThreshold`` distinct
    /// sampled values (SCHEMA-3).
    let topValues: [SchemaValueCount]

    /// Distinct sampled values, or `nil` once the analyzer stopped tracking them.
    let distinctCount: Int?

    let numericRange: SchemaRange?
    let dateRange: SchemaRange?

    let children: [SchemaFieldNode]

    /// `true` when the width cap dropped further sibling fields (VIEW-6 spirit).
    let childrenTruncated: Bool

    /// `true` when the depth cap stopped the walk here.
    let depthTruncated: Bool

    // MARK: Derived

    var hasChildren: Bool { !children.isEmpty }

    /// Presence of a field in its parent (SCHEMA-2). Meaningless for `items[]`, which reports
    /// ``averagePerParent`` instead.
    var presenceFraction: Double {
        guard parentCount > 0 else { return 0 }
        switch kind {
        case .field: return Double(valueCount) / Double(parentCount)
        case .arrayElement: return Double(nonEmptyParentCount) / Double(parentCount)
        }
    }

    var presenceText: String { SchemaFormat.percent(presenceFraction) }

    /// Elements per array, for the `items[]` node.
    var averagePerParent: Double? {
        guard kind == .arrayElement, parentCount > 0 else { return nil }
        return Double(valueCount) / Double(parentCount)
    }

    var averagePerParentText: String? {
        averagePerParent.map { String(format: "%.1f avg", $0) }
    }

    /// The right-hand mono column of the row.
    var trailingText: String {
        switch kind {
        case .field: return presenceText
        case .arrayElement: return averagePerParentText ?? presenceText
        }
    }

    /// More than one non-null type was sampled — the SCHEMA-2 mixed-type flag.
    var isMixedType: Bool {
        types.filter { $0.typeName != "null" }.count > 1
    }

    /// Tooltip for the mixed-type warning glyph. `nil` when the field is single-typed.
    var mixedTypeWarning: String? {
        guard isMixedType else { return nil }
        let parts = types.map { "\($0.typeName) \($0.percentText)" }.joined(separator: " · ")
        return "Mixed types on \(displayPath): \(parts). A field with more than one type breaks "
            + "range queries and sorts."
    }

    /// `str · int · date` — compact type list for the row and for autocomplete.
    var typeSummary: String {
        types.map(\.typeName).joined(separator: " · ")
    }

    /// Accessible one-liner covering everything the row shows visually.
    var accessibilityText: String {
        var text = "\(displayPath), \(typeSummary)"
        switch kind {
        case .field:
            text += ", present in \(presenceText) of \(ShortCount.exact(Int64(parentCount))) documents"
        case .arrayElement:
            text += ", \(averagePerParentText ?? presenceText) elements per array"
        }
        if isMixedType { text += ", mixed types" }
        return text
    }

    /// Depth-first flattening, self first.
    var flattened: [SchemaFieldNode] {
        [self] + children.flatMap(\.flattened)
    }
}

// MARK: - Result

/// Everything one analysis run produced (SCHEMA-1).
struct SchemaAnalysisResult: Hashable, Sendable {

    let namespace: String
    /// Sample size the user asked for.
    let requestedSampleSize: Int
    /// Sample size actually used — clamped to the collection size.
    let effectiveSampleSize: Int
    /// Documents `$sample` really returned.
    let sampledDocumentCount: Int
    /// Live document count of the collection at analysis time, when it was cheap to read.
    let collectionDocumentCount: Int64?
    let samplingMilliseconds: Double
    let analysisMilliseconds: Double
    let fields: [SchemaFieldNode]
    /// `true` when a depth or width cap dropped part of the schema.
    let truncated: Bool
    let analysedAt: Date

    /// Every node, depth-first.
    var allNodes: [SchemaFieldNode] { fields.flatMap(\.flattened) }

    var fieldCount: Int { allNodes.count }

    var mixedTypeFieldCount: Int { allNodes.filter(\.isMixedType).count }

    var totalMilliseconds: Double { samplingMilliseconds + analysisMilliseconds }

    /// "Analyzed 1,000 docs · 42 fields · 1.2 s" (SCHEMA-1 summary line).
    var summaryText: String {
        "Analyzed \(ShortCount.exact(Int64(sampledDocumentCount))) docs · "
            + "\(ShortCount.exact(Int64(fieldCount))) fields · \(SchemaFormat.duration(totalMilliseconds))"
    }

    /// Honest sampling caveat: the sample never proves the whole collection.
    var confidenceText: String {
        guard let total = collectionDocumentCount, total > 0 else {
            return "Sampled \(ShortCount.exact(Int64(sampledDocumentCount))) documents — percentages describe the sample, not the whole collection."
        }
        if Int64(sampledDocumentCount) >= total {
            return "Sampled every document (\(ShortCount.exact(total))) — percentages are exact."
        }
        let coverage = Double(sampledDocumentCount) / Double(total)
        return "Sampled \(ShortCount.exact(Int64(sampledDocumentCount))) of \(ShortCount.exact(total)) documents "
            + "(\(SchemaFormat.percent(coverage, minimumDecimals: true))) — percentages are an estimate."
    }

    func node(displayPath: String) -> SchemaFieldNode? {
        allNodes.first { $0.displayPath == displayPath }
    }

    /// Field paths usable in a query filter, deduplicated — the QRY-5 autocomplete source.
    var queryPaths: [String] {
        var seen = Set<String>()
        var paths: [String] = []
        for node in allNodes where node.kind == .field {
            if seen.insert(node.queryPath).inserted { paths.append(node.queryPath) }
        }
        return paths
    }
}

// MARK: - Options

/// Defensive caps and display rules for one analysis run (VIEW-6 spirit: never let one pathological
/// document — `playground.monster`, `playground.deep_nesting` — stall the UI).
struct SchemaAnalysisOptions: Hashable, Sendable {

    /// Deepest nesting level walked. `playground.deep_nesting` is 40 levels; we stop at 12 and
    /// say so in the row.
    var maximumDepth: Int = 12

    /// Most fields kept per document level (`playground.wide_docs` has 200).
    var maximumFieldsPerLevel: Int = 256

    /// Hard ceiling on nodes in one result.
    var maximumTotalNodes: Int = 4_000

    /// Most array elements inspected per array instance.
    var maximumArrayElementsPerValue: Int = 100

    /// Distinct sample values kept per type (SCHEMA-2 "first K distinct").
    var maximumSampleValuesPerType: Int = 4

    /// Distinct values tracked before the analyzer gives up on cardinality (SCHEMA-3).
    var distinctTrackingLimit: Int = 64

    /// At or below this many distinct values, the field shows top values with counts (SCHEMA-3).
    var lowCardinalityThreshold: Int = 20

    /// Longest string kept as a chip.
    var maximumValueCharacters: Int = 64

    static let `default` = SchemaAnalysisOptions()

    /// Chip rendering: middle-truncated, ISO dates, full ObjectIds are too long for a chip.
    static let valueDisplaySettings = DisplaySettings(
        dateStyle: .isoUTC,
        objectIdStyle: .middleTruncated,
        binaryStyle: .sizeOnly,
        maximumPreviewCharacters: 64
    )

    /// Identity rendering used for distinct counting — never truncated, so two different
    /// ObjectIds can never collapse into one "distinct" value.
    static let identityDisplaySettings = DisplaySettings(
        dateStyle: .isoUTC,
        objectIdStyle: .full,
        binaryStyle: .base64,
        maximumPreviewCharacters: 4_096
    )
}

// MARK: - Type vocabulary

/// Mapping between ``BSONBridge/typeName(_:)`` short names, MongoDB `$type` aliases and the
/// PRD §3.1 colour tokens. One table, so the bar, the chips and the `$type` filter can never
/// disagree.
enum SchemaTypeVocabulary {

    /// `$type` alias accepted by the server for each short name.
    static func mongoAlias(for typeName: String) -> String {
        switch typeName {
        case "oid": return "objectId"
        case "str": return "string"
        case "int": return "int"
        case "long": return "long"
        case "dbl": return "double"
        case "dec": return "decimal"
        case "bool": return "bool"
        case "date": return "date"
        case "null": return "null"
        case "regex": return "regex"
        case "ts": return "timestamp"
        case "code": return "javascript"
        case "minKey": return "minKey"
        case "maxKey": return "maxKey"
        case "bin": return "binData"
        case "{ }": return "object"
        case "[ ]": return "array"
        default: return typeName
        }
    }

    /// Longer name for tooltips: `str` → `string`.
    static func fullName(for typeName: String) -> String {
        switch typeName {
        case "{ }": return "document"
        case "[ ]": return "array"
        default: return mongoAlias(for: typeName)
        }
    }

    /// Colour bucket of a type name (PRD §3.1 BSON type colours).
    static func colorToken(for typeName: String) -> BSONColorToken {
        switch typeName {
        case "oid": return .objectId
        case "str": return .string
        case "int", "long", "dbl", "dec", "ts": return .number
        case "date": return .date
        case "bool": return .boolean
        case "null": return .null
        default: return .neutral
        }
    }
}

// MARK: - Formatting

/// Percentages and durations, in one place so every schema surface reads the same.
enum SchemaFormat {

    /// `0.6314` → `63.1%`; `2/3` → `66.7%`; `0.5` → `50%`; `1` → `100%`; `0.0004` → `<0.1%`.
    ///
    /// One decimal unless the number is whole: a three-way type split has to read
    /// `33.3% · 33.3% · 33.3%`, not three thirty-threes that add up to 99.
    static func percent(_ fraction: Double, minimumDecimals: Bool = false) -> String {
        guard fraction.isFinite else { return "—" }
        let value = fraction * 100
        if value <= 0 { return "0%" }
        if value >= 99.95 && !minimumDecimals { return "100%" }
        if value < 0.1 { return "<0.1%" }
        var text = String(format: "%.1f", value)
        if text.hasSuffix(".0") { text.removeLast(2) }
        return text + "%"
    }

    /// `842` → `842 ms`; `1234` → `1.2 s`.
    static func duration(_ milliseconds: Double) -> String {
        guard milliseconds.isFinite, milliseconds >= 0 else { return "—" }
        if milliseconds < 1_000 { return "\(Int(milliseconds.rounded())) ms" }
        return String(format: "%.1f s", milliseconds / 1_000)
    }
}
