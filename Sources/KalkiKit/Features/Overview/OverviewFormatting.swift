import CoreGraphics
import Foundation

// MARK: - Columns (DBOV-3)

/// The stats-table column vocabulary of the database overview.
///
/// Widths come straight from the design 2f grid — `1fr 120 110 100 100 80 100 90` — where the
/// leading `1fr` is ``name`` and the trailing `90` is the hover-actions gutter
/// (``OverviewLayout/actionsWidth``).
enum OverviewColumn: String, CaseIterable, Identifiable, Sendable {
    case name
    case documents
    case averageSize
    case dataSize
    case storageSize
    case indexes
    case indexSize

    var id: String { rawValue }

    /// Header label, lower case exactly as the design renders it.
    var title: String {
        switch self {
        case .name: return "name"
        case .documents: return "documents"
        case .averageSize: return "avg. doc"
        case .dataSize: return "data"
        case .storageSize: return "storage"
        case .indexes: return "indexes"
        case .indexSize: return "index size"
        }
    }

    /// Spoken/hover description — the header buttons are the sort control (CTX-6-style), so they
    /// need to say what they sort by.
    var describedAs: String {
        switch self {
        case .name: return "Collection name"
        case .documents: return "Document count"
        case .averageSize: return "Average document size"
        case .dataSize: return "Uncompressed data size"
        case .storageSize: return "Size on disk"
        case .indexes: return "Number of indexes"
        case .indexSize: return "Total index size"
        }
    }

    /// Fixed width from the design grid; `nil` is the flexible `1fr` name column.
    var width: CGFloat? {
        switch self {
        case .name: return nil
        case .documents: return 120
        case .averageSize: return 110
        case .dataSize: return 100
        case .storageSize: return 100
        case .indexes: return 80
        case .indexSize: return 100
        }
    }

    /// Numeric columns are mono and right-aligned (DBOV-3).
    var isNumeric: Bool { self != .name }

    /// Direction the column takes when it is first clicked: names read A→Z, numbers largest-first.
    var defaultAscending: Bool { self == .name }

    /// The sortable number behind the column, or `nil` when the row has no statistics
    /// (views, and collections whose `$collStats` was refused — STATE-3).
    func value(for info: CollectionInfo) -> Int64? {
        guard let stats = info.stats else { return nil }
        switch self {
        case .name: return nil
        case .documents: return stats.documentCount
        case .averageSize: return stats.averageObjectSize
        case .dataSize: return stats.dataSize
        case .storageSize: return stats.storageSize
        case .indexes: return Int64(stats.indexCount)
        case .indexSize: return stats.totalIndexSize
        }
    }

    /// The rendered cell text: `1,248,003`, `1.6 KB`, `812 MB`, `6`, or `—` when unavailable.
    func text(for info: CollectionInfo) -> String {
        guard self != .name else { return info.name }
        guard let value = value(for: info) else { return OverviewFormat.unavailable }
        switch self {
        case .name: return info.name
        case .documents, .indexes: return GroupedCount.text(value)
        case .averageSize, .dataSize, .storageSize, .indexSize: return ByteCount.text(value)
        }
    }
}

// MARK: - Sort state (DBOV-3)

/// Which column the table is sorted by and in which direction. Sorting is client-side: the whole
/// collection list is already in memory after one `listCollections` round trip.
struct OverviewSort: Equatable, Sendable {
    var column: OverviewColumn
    var ascending: Bool

    /// Design 2f opens on `name ▲`.
    static let `default` = OverviewSort(column: .name, ascending: true)

    /// The state after clicking `column`: same column flips direction, a new column starts at its
    /// natural direction.
    func toggled(_ column: OverviewColumn) -> OverviewSort {
        if self.column == column {
            return OverviewSort(column: column, ascending: !ascending)
        }
        return OverviewSort(column: column, ascending: column.defaultAscending)
    }

    /// `▲` / `▼`, drawn next to the active column header.
    var indicator: String { ascending ? "▲" : "▼" }

    /// Sorts `collections`. Rows without statistics (views, refused `$collStats`) always sink to
    /// the bottom of a numeric sort — they have no number to compare, and the design shows them
    /// as `—` rather than as zero.
    func apply(to collections: [CollectionInfo]) -> [CollectionInfo] {
        collections.sorted { lhs, rhs in
            if column == .name {
                return compareNames(lhs, rhs, ascending: ascending)
            }
            switch (column.value(for: lhs), column.value(for: rhs)) {
            case let (left?, right?):
                if left == right { return compareNames(lhs, rhs, ascending: true) }
                return ascending ? left < right : left > right
            case (nil, nil):
                return compareNames(lhs, rhs, ascending: true)
            case (nil, _):
                return false
            case (_, nil):
                return true
            }
        }
    }

    private func compareNames(_ lhs: CollectionInfo, _ rhs: CollectionInfo, ascending: Bool) -> Bool {
        let order = lhs.name.localizedStandardCompare(rhs.name)
        if order == .orderedSame { return false }
        return ascending ? order == .orderedAscending : order == .orderedDescending
    }
}

// MARK: - Totals (DBOV-1)

/// Everything the 2f header summary line reports, summed from the same live `$collStats`
/// numbers the table rows show — so the header can never disagree with the rows under it.
///
/// The sums equal `db.stats()`'s `objects` / `dataSize` / `storageSize` / `indexSize`, because
/// the server derives those the same way.
struct OverviewTotals: Equatable, Sendable {
    var collectionCount = 0
    var viewCount = 0
    var documentCount: Int64 = 0
    var dataSize: Int64 = 0
    var storageSize: Int64 = 0
    var indexCount = 0
    var indexSize: Int64 = 0
    /// Collections whose statistics could not be read (STATE-3).
    var unavailableStats: [String] = []

    init() {}

    init(_ collections: [CollectionInfo]) {
        for info in collections {
            if info.isView {
                viewCount += 1
                continue
            }
            collectionCount += 1
            guard let stats = info.stats else {
                unavailableStats.append(info.name)
                continue
            }
            documentCount += stats.documentCount
            dataSize += stats.dataSize
            storageSize += stats.storageSize
            indexCount += stats.indexCount
            indexSize += stats.totalIndexSize
        }
    }

    var isEmpty: Bool { collectionCount == 0 && viewCount == 0 }

    /// `6 collections · 1 view · 1.57M docs · 1.24 GB data · 216 MB indexes` (DBOV-1, design 2f).
    ///
    /// Segments that would read as zero are dropped rather than printed as `0 views` noise.
    var summaryText: String {
        var parts: [String] = []
        parts.append("\(collectionCount) collection\(collectionCount == 1 ? "" : "s")")
        if viewCount > 0 { parts.append("\(viewCount) view\(viewCount == 1 ? "" : "s")") }
        if collectionCount > 0 { parts.append("\(CompactCount.text(documentCount)) docs") }
        if dataSize > 0 { parts.append("\(ByteCount.text(dataSize)) data") }
        if indexSize > 0 { parts.append("\(ByteCount.text(indexSize)) indexes") }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Formatting

/// Number shapes used only by the overview.
enum OverviewFormat {
    /// Shown where a statistic does not exist — views, and `$collStats` refusals (design 2f).
    static let unavailable = "—"

    /// `Stats refreshed 4 min ago —` (DBOV-2 / STATE-7). The trailing dash is part of the design
    /// copy: the `refresh` link renders immediately after it.
    static func stalenessText(refreshedAt: Date?, now: Date = Date()) -> String {
        guard let relative = RelativeTime.text(since: refreshedAt, now: now) else {
            return "Stats not loaded yet —"
        }
        return "Stats refreshed \(relative) —"
    }
}

/// Exact counts with fixed three-digit grouping: `1_248_003` → `1,248,003`.
///
/// Deliberately not `NumberFormatter`, whose grouping follows the host locale — on an `en_IN`
/// machine the design's `1,248,003` would render `12,48,003` and the stats column would stop
/// matching `mongosh`.
enum GroupedCount {

    static func text(_ value: Int64) -> String {
        let magnitude = value.magnitude
        var grouped: [Character] = []
        var placed = 0
        for digit in String(magnitude).reversed() {
            if placed > 0, placed % 3 == 0 { grouped.append(",") }
            grouped.append(digit)
            placed += 1
        }
        return (value < 0 ? "-" : "") + String(grouped.reversed())
    }

    static func text(_ value: Int) -> String { text(Int64(value)) }
}

/// Three-significant-digit compact counts (`1.57M`, `210k`, `842`), as the 2f header summary
/// renders them. Distinct from ``ShortCount``, which the sidebar uses at a lower precision
/// because it has 40 pt of column to work in.
enum CompactCount {

    private static let units: [(threshold: Double, divisor: Double, suffix: String)] = [
        (1_000_000_000_000, 1_000_000_000_000, "T"),
        (1_000_000_000, 1_000_000_000, "B"),
        (1_000_000, 1_000_000, "M"),
        (1_000, 1_000, "k"),
    ]

    static func text(_ value: Int64) -> String {
        if value < 0 { return OverviewFormat.unavailable }
        let magnitude = Double(value)
        guard let unit = units.first(where: { magnitude >= $0.threshold }) else {
            return String(value)
        }
        let scaled = magnitude / unit.divisor
        let digits: Int
        if scaled < 10 {
            digits = 2
        } else if scaled < 100 {
            digits = 1
        } else {
            digits = 0
        }
        var text = String(format: "%.\(digits)f", scaled)
        while text.contains("."), text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + unit.suffix
    }
}

// MARK: - Layout metrics

/// Fixed geometry of the 2f content column.
enum OverviewLayout {
    /// Trailing gutter that holds the hover-revealed `Open` + `⋯` controls.
    static let actionsWidth: CGFloat = 90
    /// Horizontal padding of every row and of the header strip.
    static let rowPadding: CGFloat = 14
    /// Gap between grid cells.
    static let columnGap: CGFloat = 10
    /// Corner radius of the hover-revealed `Open` / `⋯` pills (design 2f).
    static let actionPillRadius: CGFloat = 5
    /// Rows the loading skeleton draws before real data arrives (STATE-2).
    static let skeletonRows = 7
}
