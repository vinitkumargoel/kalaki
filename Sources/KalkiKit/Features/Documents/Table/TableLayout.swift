import CoreGraphics
import Foundation

// MARK: - Metrics

/// Grid geometry taken straight out of design 1a's table markup.
///
/// The design's orders grid is `34px 150px 96px 90px 56px 170px 150px 60px 1fr` with a 26 pt
/// header and 28 pt rows, so those numbers are the type defaults below rather than invented ones:
/// rendering `shop.orders` reproduces the mock column for column.
enum TableMetrics {

    /// Header row, 26 pt (PRD §3.1 "26–28px header rows").
    static let headerHeight: CGFloat = Theme.headerRowHeight

    /// Grid footer, 26 pt — the same band as the status bar it sits above (visual.html §3).
    static let footerHeight: CGFloat = Theme.statusBarHeight

    /// Row-number gutter, 34 pt, right-aligned with a 10 pt inset.
    static let gutterWidth: CGFloat = 34
    static let gutterTrailingPadding: CGFloat = 10

    /// Cells have no leading inset — the grid column edge is the text edge — and a 10 pt trailing
    /// gap so neighbouring values never touch. Numeric columns are right-aligned with 14 pt.
    static let cellTrailingPadding: CGFloat = 10
    static let numericTrailingPadding: CGFloat = 14

    /// Narrowest a column may be dragged (task: "min 60").
    static let minColumnWidth: CGFloat = 60
    /// Widest a drag or an autosize will produce, so one long string cannot eat the viewport.
    static let maxColumnWidth: CGFloat = 640

    /// Hit area of the drag handle straddling a header's trailing edge.
    static let resizeHandleWidth: CGFloat = 7

    /// Gap between a header's field name and its mono type hint (design: `gap:5px`).
    static let headerNameTypeGap: CGFloat = 5
    /// Type hint size (design: `font:9.5px ui-monospace`).
    static let typeHintSize: CGFloat = 9.5
    /// Row-number size (design: `font-size:10px`).
    static let rowNumberSize: CGFloat = 10
    /// `{…}` chip size (design: `font-size:9.5px`).
    static let chipSize: CGFloat = 9.5

    /// Extra columns rendered either side of the horizontal viewport, so a fast fling never
    /// exposes an unbuilt cell.
    static let columnOverscan = 2

    /// Horizontal scroll is quantised to this many points before the visible column window is
    /// recomputed. Combined with ``columnOverscan`` (≥ 2 × ``minColumnWidth`` = 120 pt of slack)
    /// this keeps the window correct while cutting rebuilds during a fling from once per frame
    /// to once per 48 pt of travel.
    static let scrollQuantum: CGFloat = 48
}

// MARK: - Default widths (VIEW-2)

/// Sensible default widths by BSON type, and which types are right-aligned.
enum TableColumnWidths {

    /// Type hint → width, using design 1a's own column sizes.
    static let byTypeHint: [String: CGFloat] = [
        "oid": 150,
        "str": 96,
        "int": 90,
        "long": 90,
        "dbl": 90,
        "dec": 90,
        "date": 150,
        "bool": 60,
        "[ ]": 60,
        "{ }": 170,
        "null": 90,
        "bin": 120,
        "regex": 130,
        "ts": 130,
        "code": 150,
        "minKey": 80,
        "maxKey": 80,
        "mixed": 120,
    ]

    /// `_id` is always the design's 150 pt, whatever type the page happens to carry.
    static func standardWidth(for column: DocumentColumn) -> CGFloat {
        if column.field == "_id" { return 150 }
        return byTypeHint[column.typeHint] ?? 120
    }

    /// Numerics are right-aligned, matching the design's `total` column.
    static let numericTypeHints: Set<String> = ["int", "long", "dbl", "dec"]

    static func isNumeric(_ typeHint: String) -> Bool { numericTypeHints.contains(typeHint) }

    /// Clamps any width — dragged, autosized or restored from disk — into the legal range.
    static func clamp(_ width: CGFloat) -> CGFloat {
        min(TableMetrics.maxColumnWidth, max(TableMetrics.minColumnWidth, width.rounded()))
    }
}

// MARK: - Persisted layout

/// The per-collection column layout that survives a relaunch (CTX-6).
struct TableColumnLayout: Codable, Equatable, Sendable {

    /// User-chosen column order. Fields absent from this list keep their first-appearance order
    /// after the ones that are in it.
    var order: [String]

    /// Fields hidden through **Hide Column**.
    var hidden: [String]

    /// Dragged / autosized widths in points. Fields without an entry use the type default.
    var widths: [String: Double]

    init(order: [String] = [], hidden: [String] = [], widths: [String: Double] = [:]) {
        self.order = order
        self.hidden = hidden
        self.widths = widths
    }

    var isDefault: Bool { order.isEmpty && hidden.isEmpty && widths.isEmpty }

    // MARK: Ordering

    /// Applies a stored order to the page's columns: `_id` first (VIEW-2), then the stored order,
    /// then any field the stored order has never seen, in first-appearance order.
    ///
    /// Static and value-typed so the rule is unit-testable without a session or a view.
    static func apply(order: [String], to columns: [DocumentColumn]) -> [DocumentColumn] {
        var remaining = columns
        var result: [DocumentColumn] = []

        if let index = remaining.firstIndex(where: { $0.field == "_id" }) {
            result.append(remaining.remove(at: index))
        }
        for field in order where field != "_id" {
            guard let index = remaining.firstIndex(where: { $0.field == field }) else { continue }
            result.append(remaining.remove(at: index))
        }
        result.append(contentsOf: remaining)
        return result
    }

    /// Moves `field` so it lands at `destination` in the ordered list, returning the new order.
    static func moving(
        field: String,
        to destination: Int,
        in ordered: [DocumentColumn]
    ) -> [String] {
        var fields = ordered.map(\.field)
        guard let current = fields.firstIndex(of: field) else { return fields }
        // `_id` stays pinned first, and nothing may be moved in front of it (VIEW-2).
        let lowerBound = fields.first == "_id" ? 1 : 0
        let target = min(max(destination, lowerBound), fields.count - 1)
        guard field != "_id", target != current else { return fields }
        fields.remove(at: current)
        fields.insert(field, at: target)
        return fields
    }
}

// MARK: - Geometry

/// Resolved pixel geometry of one render pass: every visible column's width and x offset, plus
/// the window of columns that actually intersects the viewport.
///
/// Horizontal virtualisation lives here: a `playground.wide_docs` page has 200 columns, and
/// building 200 cells per row would cost more than the whole rest of the frame. Rows render the
/// slice ``visibleColumnRange(scrollX:viewportWidth:)`` returns, padded left and right by plain
/// rectangles, so the row is geometrically identical to a fully built one.
struct TableGeometry: Equatable {

    let columns: [DocumentColumn]
    /// Widths in `columns` order, gutter excluded.
    let widths: [CGFloat]
    /// `offsets[i]` is the x of column `i`; `offsets[columns.count]` is the total content width.
    /// `offsets[0]` is the gutter width, so index arithmetic never has to add it back.
    let offsets: [CGFloat]

    var totalWidth: CGFloat { offsets.last ?? TableMetrics.gutterWidth }

    /// Builds the geometry, stretching the **last** column to fill any slack — design 1a's final
    /// `1fr` track — so a narrow page has no dead strip on the right.
    static func make(
        columns: [DocumentColumn],
        width: (DocumentColumn) -> CGFloat,
        viewportWidth: CGFloat
    ) -> TableGeometry {
        var widths = columns.map { TableColumnWidths.clamp(width($0)) }
        let natural = widths.reduce(TableMetrics.gutterWidth, +)
        if let last = widths.indices.last, viewportWidth > natural {
            widths[last] += viewportWidth - natural
        }

        var offsets: [CGFloat] = [TableMetrics.gutterWidth]
        offsets.reserveCapacity(widths.count + 1)
        var x = TableMetrics.gutterWidth
        for width in widths {
            x += width
            offsets.append(x)
        }
        return TableGeometry(columns: columns, widths: widths, offsets: offsets)
    }

    /// Half-open range of column indices intersecting `[scrollX, scrollX + viewportWidth)`,
    /// widened by ``TableMetrics/columnOverscan`` on both sides.
    func visibleColumnRange(scrollX: CGFloat, viewportWidth: CGFloat) -> Range<Int> {
        guard !columns.isEmpty else { return 0 ..< 0 }
        guard viewportWidth > 0 else { return 0 ..< columns.count }

        let leading = max(0, scrollX)
        let trailing = leading + viewportWidth

        var first = 0
        while first < columns.count, offsets[first + 1] <= leading { first += 1 }
        var last = first
        while last < columns.count, offsets[last] < trailing { last += 1 }

        let lower = max(0, first - TableMetrics.columnOverscan)
        let upper = min(columns.count, last + TableMetrics.columnOverscan)
        return lower ..< max(lower, upper)
    }

    /// Width of the blank strip standing in for the columns before `range`.
    func leadingPad(before range: Range<Int>) -> CGFloat {
        guard range.lowerBound > 0 else { return 0 }
        return offsets[range.lowerBound] - TableMetrics.gutterWidth
    }

    /// Width of the blank strip standing in for the columns after `range`.
    func trailingPad(after range: Range<Int>) -> CGFloat {
        guard range.upperBound < columns.count else { return 0 }
        return totalWidth - offsets[range.upperBound]
    }
}
