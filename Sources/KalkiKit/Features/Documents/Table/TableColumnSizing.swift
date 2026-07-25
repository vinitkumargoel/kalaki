import CoreGraphics
import Foundation
import MongoKitten

// MARK: - Text ruler

/// The font measurements the sizer needs, taken once on the main thread and then carried into the
/// background pass.
///
/// AppKit text measurement is a main-thread affair and `NSFont` is not something to hand to a
/// detached task, so the two proportionally-set strings a column can contain — its field name and
/// its type hint — are measured up front and arrive here as plain numbers. Everything below the
/// header is drawn in the data font, which is monospaced (SF Mono, or whatever SET-2 names), so
/// `advance × columns` is not an estimate: it is the width the glyph run will actually take.
struct TableTextRuler: Sendable {

    /// Width of one monospaced character in the data font.
    let advance: CGFloat

    /// Width of the `{…}` chip drawn ahead of a nested document's preview, its own padding and the
    /// gap to the preview text included.
    let chipWidth: CGFloat

    /// Fully laid-out header width per field: name + gap + type hint + sort room + trailing pad.
    /// A field missing from the map has never been measured, and falls back to the clamp floor.
    let headerWidths: [String: CGFloat]

    func headerWidth(for field: String) -> CGFloat {
        headerWidths[field] ?? TableColumnSizer.minimumWidth
    }

    /// A ruler that measures nothing — used by tests that supply widths directly, and as the
    /// safe answer when the app has no font metrics yet.
    static let zero = TableTextRuler(advance: 0, chipWidth: 0, headerWidths: [:])
}

// MARK: - Sizer

/// Content-aware column widths (visual.html §3.1).
///
/// # The bug this exists to kill
///
/// Column width used to come from a per-type lookup table, so `status` was 96 pt whatever it held
/// and rendered `"ful…lled"` while 200 pt of the window sat empty beside it. Width now comes from
/// the data: a column truncates only when it hits the clamp, never while it has slack.
///
/// # Why the 95th percentile and not the maximum
///
/// One 5 000-character note in a column of two-word values would, under `max`, make every row in
/// that column 320 pt wide and push the useful columns off screen — a single outlier deciding the
/// layout for the whole page. p95 lets the top 5 % of values truncate (they were never going to
/// fit anyway) and sizes the column for the 95 % that can be read in full. `max` is still the
/// answer for small samples, and falls out of the maths for free: at n ≤ 20 the p95 index *is*
/// the last one.
///
/// # Why it is a value type with injected metrics
///
/// Every rule below is arithmetic over `[CGFloat]`, so the adversarial cases — an all-empty
/// column, one 5 000-character value, 200 identical values, a column of nulls — are unit tests
/// rather than screenshots.
enum TableColumnSizer {

    // MARK: Rules

    /// Narrowest a measured column may be (visual.html §3.1 "clamped to 80–320px"). Below this a
    /// header is unreadable, so an empty column is padding, not a sliver.
    static let minimumWidth: CGFloat = 80

    /// Widest a measured column may be. Past this one column starts deciding the page, and the
    /// full value is a tooltip or an inspector away.
    static let maximumWidth: CGFloat = 320

    /// Rows sampled from the page (visual.html §3.1 "the header plus the first 200 rows").
    static let sampleRowLimit = 200

    /// The percentile the width is cut at.
    static let percentile = 0.95

    /// Hard ceiling on cells rendered for one measurement pass. 200 rows × 200 columns already
    /// sits at this number; a wider document sheds rows rather than blocking the pass, because a
    /// column measured over 40 rows is still measured over its own data, and a page nobody can
    /// scroll to the end of is not worth a second of CPU.
    static let maximumSampleCells = 40_000

    /// Below this many cells the pass is cheap enough to run inline on the main thread, which is
    /// what makes snapshots and self-tests deterministic: `attach()` → `apply(page:)` → render
    /// produces measured widths with no run loop in between. A design-1a orders page is 108 cells;
    /// a 200-column page is 40 000 and goes to a background task.
    static let synchronousCellBudget = 2_000

    // MARK: Sampling

    /// How many rows this page can afford to measure.
    static func sampleRowCount(rows: Int, columns: Int) -> Int {
        guard rows > 0, columns > 0 else { return 0 }
        let affordable = max(1, maximumSampleCells / columns)
        return min(rows, sampleRowLimit, affordable)
    }

    /// `true` when a page of this shape is measured inline rather than on a background task.
    static func fitsSynchronousBudget(rows: Int, columns: Int) -> Bool {
        sampleRowCount(rows: rows, columns: columns) * columns <= synchronousCellBudget
    }

    // MARK: Percentile

    /// Index into a sorted sample of `count` values that cuts at `percentile`.
    ///
    /// `ceil(n · p) − 1` is the nearest-rank definition: for n = 200, p = .95 it is index 189, the
    /// 190th smallest, so exactly ten values are allowed to overflow. It degenerates correctly —
    /// n = 1 gives index 0, n = 2 gives index 1 (the larger, because discarding half a
    /// two-value sample is not a percentile, it is a coin toss).
    static func percentileIndex(count: Int, percentile: Double) -> Int {
        guard count > 0 else { return 0 }
        let rank = Int((Double(count) * percentile).rounded(.up))
        return min(count - 1, max(0, rank - 1))
    }

    /// The `percentile` value of an **already sorted** ascending sample.
    static func percentile(ofSorted sorted: [CGFloat], _ percentile: Double) -> CGFloat {
        guard !sorted.isEmpty else { return 0 }
        return sorted[percentileIndex(count: sorted.count, percentile: percentile)]
    }

    /// The `percentile` value of a sample in any order.
    static func percentile(of sample: [CGFloat], _ percentile: Double) -> CGFloat {
        guard !sample.isEmpty else { return 0 }
        return self.percentile(ofSorted: sample.sorted(), percentile)
    }

    // MARK: Width

    /// Clamps a measured width into the legal range, rounding up so a fractional glyph advance
    /// never costs the last character.
    static func clamp(_ width: CGFloat) -> CGFloat {
        min(maximumWidth, max(minimumWidth, width.rounded(.up)))
    }

    /// The rule, in one line: as wide as the header, or as wide as 95 % of the values, whichever
    /// is more — and then clamped.
    static func width(header: CGFloat, cells: [CGFloat]) -> CGFloat {
        clamp(max(header, percentile(of: cells, percentile)))
    }

    /// What one rendered cell occupies: the chip if it has one, the glyph run, and the trailing
    /// gap that stops neighbouring values touching.
    static func contentWidth(of render: TableCellRender, ruler: TableTextRuler) -> CGFloat {
        var width = ruler.advance * CGFloat(displayColumns(of: render.text))
        if case .document = render.kind { width += ruler.chipWidth }
        width += render.isNumeric
            ? TableMetrics.numericTrailingPadding
            : TableMetrics.cellTrailingPadding
        return width
    }

    /// Monospaced cell count of `text`, counting East Asian wide characters as two.
    ///
    /// A monospaced font gives every Latin glyph the same advance, but CJK, Hangul, kana and the
    /// fullwidth forms are drawn double-width. Ignoring that halves the measured width of a
    /// Japanese product-name column — precisely the truncation this file exists to prevent — so
    /// the two cases are counted apart.
    static func displayColumns(of text: String) -> Int {
        var columns = 0
        for scalar in text.unicodeScalars {
            columns += isWide(scalar) ? 2 : 1
        }
        return columns
    }

    /// The East Asian Wide / Fullwidth blocks, coarsely: enough to size a column, not a Unicode
    /// database.
    private static func isWide(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1100 ... 0x115F,       // Hangul Jamo initial consonants
             0x2E80 ... 0x303E,       // CJK radicals, Kangxi, CJK symbols and punctuation
             0x3041 ... 0x33FF,       // Hiragana, katakana, bopomofo, Hangul compat, CJK compat
             0x3400 ... 0x4DBF,       // CJK Unified Ideographs Extension A
             0x4E00 ... 0x9FFF,       // CJK Unified Ideographs
             0xA000 ... 0xA4CF,       // Yi
             0xAC00 ... 0xD7A3,       // Hangul syllables
             0xF900 ... 0xFAFF,       // CJK compatibility ideographs
             0xFE30 ... 0xFE6F,       // CJK compatibility forms
             0xFF00 ... 0xFF60,       // Fullwidth forms
             0xFFE0 ... 0xFFE6,       // Fullwidth signs
             0x1F300 ... 0x1F64F,     // Emoji
             0x1F900 ... 0x1F9FF,
             0x20000 ... 0x3FFFD:     // CJK extensions B…
            return true
        default:
            return false
        }
    }

    // MARK: The pass

    /// Measures every column of `documents` and returns the width each should get.
    ///
    /// `nil` means the caller cancelled — a page landed while the previous page was still being
    /// measured — and the result must be discarded rather than applied to the wrong grid.
    ///
    /// Deliberately `nonisolated` and free of AppKit: the expensive shapes run on a detached task
    /// (see ``DocumentsTableModel``). Every input is a value type, and `BSONDocument` is a
    /// copy-on-write struct over an immutable page buffer, so the pass owns everything it reads.
    static func widths(
        documents: [BSONDocument],
        columns: [DocumentColumn],
        settings: DisplaySettings,
        ruler: TableTextRuler,
        isCancelled: () -> Bool = { false }
    ) -> [String: CGFloat]? {
        guard !columns.isEmpty else { return [:] }

        let rowCount = sampleRowCount(rows: documents.count, columns: columns.count)

        // One bucket per column, filled row-major so each document is walked exactly once.
        var samples: [String: [CGFloat]] = [:]
        samples.reserveCapacity(columns.count)
        for column in columns {
            var bucket: [CGFloat] = []
            bucket.reserveCapacity(rowCount)
            samples[column.field] = bucket
        }

        for index in 0 ..< rowCount {
            if isCancelled() { return nil }

            // `BSONDocument`'s subscript is a linear walk of the field headers, so asking a
            // 200-field document for 200 fields one at a time is quadratic. Scan the row once.
            let document = documents[index]
            var fields: [String: Primitive] = [:]
            fields.reserveCapacity(document.count)
            for pair in document.pairs where fields[pair.key] == nil {
                fields[pair.key] = pair.value
            }

            for column in columns {
                // A document that simply does not carry the field contributes nothing. Counting
                // its blank cell as a zero-width sample would drag the percentile of a sparse
                // column to zero and truncate the few rows that *do* have a value — the opposite
                // of the rule.
                guard let value = fields[column.field] else { continue }
                let render = TableCellFormatter.render(value, settings: settings)
                samples[column.field]?.append(contentWidth(of: render, ruler: ruler))
            }
        }

        var widths: [String: CGFloat] = [:]
        widths.reserveCapacity(columns.count)
        for column in columns {
            widths[column.field] = width(
                header: ruler.headerWidth(for: column.field),
                cells: samples[column.field] ?? []
            )
        }
        return widths
    }
}
