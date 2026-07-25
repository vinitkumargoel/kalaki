import Foundation
import MongoKitten

// MARK: - Rendered cell

/// Everything one table cell needs to draw itself, computed once and cached.
struct TableCellRender: Equatable {

    /// How the cell is drawn (VIEW-2: nested docs as a `{…}` chip plus a name preview, arrays as
    /// `[n]`, everything else as a coloured value).
    enum Kind: Equatable {
        /// The document on this row does not carry the column's field at all.
        case missing
        case scalar
        /// `{…}` chip followed by the first field names.
        case document(fieldCount: Int)
        /// `[n]`.
        case array(count: Int)
    }

    /// Where the ellipsis goes when the value is wider than its column (visual.html §3.1).
    ///
    /// Only ObjectIds middle-truncate. They are the one type whose ends carry the meaning — the
    /// leading bytes are a timestamp and the trailing bytes a counter, so `68a1f0c2…3b9e4d1a`
    /// still identifies a document while `68a1f0c200000…` identifies a minute. Every other type
    /// reads left to right and loses least from the tail: `"ful…lled"` was the bug.
    enum Truncation: Equatable {
        case middle
        case tail
    }

    let kind: Kind
    /// The text drawn in the cell — already capped and middle-truncated.
    let text: String
    let token: BSONColorToken
    let isItalic: Bool
    /// Right-aligned, per design 1a's `total` column.
    let isNumeric: Bool
    /// Where the view puts the ellipsis when the text overflows its column.
    let truncation: Truncation
    /// Longer rendering shown on hover (`.help`), capped so a 5 MB string cannot build a
    /// multi-megabyte tooltip.
    let tooltip: String

    init(
        kind: Kind,
        text: String,
        token: BSONColorToken,
        isItalic: Bool,
        isNumeric: Bool,
        truncation: Truncation = .tail,
        tooltip: String
    ) {
        self.kind = kind
        self.text = text
        self.token = token
        self.isItalic = isItalic
        self.isNumeric = isNumeric
        self.truncation = truncation
        self.tooltip = tooltip
    }

    static let empty = TableCellRender(
        kind: .missing,
        text: "",
        token: .neutral,
        isItalic: false,
        isNumeric: false,
        tooltip: "Field not present in this document"
    )
}

// MARK: - Grid date formatters

/// The two compact date shapes the grid draws (visual.html §3.1).
///
/// Built once, like `KalkiFormatters`: a `DateFormatter` costs microseconds to construct and is
/// asked for a string once per date cell. Both are configured here and never mutated afterwards,
/// which is what makes them safe to read from the background sizing pass as well as from the main
/// thread.
enum TableDateFormatters {

    /// `2026-07-18 12:11Z` — the design's own rendering.
    static let compactUTC: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm'Z'"
        return formatter
    }()

    /// The same shape in the viewer's own zone. No `Z`: the value is not UTC and must not claim
    /// to be.
    static let compactLocal: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()
}

// MARK: - Formatter

/// Turns a `Primitive` into a ``TableCellRender``.
///
/// The only interesting part is what it refuses to do. `BSONBridge.display` middle-truncates with
/// `String.count`, which is O(n) — on `playground.monster` (a ~5 MB document) that is a five
/// million character walk per cell per render pass. Everything here is O(limit) instead:
/// ``truncate(_:limit:)`` probes only `limit + 1` characters before deciding, and oversized
/// binaries never get hex- or base64-encoded at all. That is the VIEW-6 guarantee — "a 200-field
/// or 5 MB document must not freeze the UI" — implemented rather than hoped for.
enum TableCellFormatter {

    /// Longest tooltip built for a cell.
    static let tooltipLimit = 2_000

    /// Binaries larger than this are described by size only, whatever SET-4 asks for: encoding a
    /// megabyte of base64 for a 96 pt cell is pure waste.
    static let binaryInlineLimit = 512

    /// The per-cell preview cap (VIEW-6 / SET-4). Bounded above because a table cell is at most
    /// 640 pt wide and can physically show ~110 monospaced characters.
    static func cellLimit(_ settings: DisplaySettings) -> Int {
        max(24, min(settings.maximumPreviewCharacters, 160))
    }

    /// Middle-truncates without ever measuring the whole string.
    ///
    /// `String.prefix` / `String.suffix` walk only as far as they are asked to, so the cost is
    /// O(limit) regardless of how long `text` is.
    static func truncate(_ text: String, limit: Int) -> String {
        guard limit > 4 else { return String(text.prefix(max(0, limit))) }

        var index = text.startIndex
        var counted = 0
        while index < text.endIndex, counted <= limit {
            index = text.index(after: index)
            counted += 1
        }
        guard counted > limit else { return text }

        let keep = limit - 1
        let head = keep - keep / 2
        let tail = keep / 2
        return String(text.prefix(head)) + "…" + String(text.suffix(tail))
    }

    /// Renders `value`, or the missing-field cell when it is `nil`.
    static func render(_ value: Primitive?, settings: DisplaySettings) -> TableCellRender {
        guard let value else { return .empty }

        let token = BSONBridge.color(value)
        let typeName = BSONBridge.typeName(value)
        let limit = cellLimit(settings)

        if let document = value as? Document {
            if document.isArray {
                let count = document.count
                return TableCellRender(
                    kind: .array(count: count),
                    text: "[\(count)]",
                    token: .neutral,
                    isItalic: false,
                    isNumeric: false,
                    tooltip: "Array with \(count) element\(count == 1 ? "" : "s")"
                )
            }
            return TableCellRender(
                kind: .document(fieldCount: document.count),
                text: truncate(documentPreview(document, settings: settings), limit: limit),
                token: .neutral,
                isItalic: false,
                isNumeric: false,
                tooltip: truncate(
                    BSONBridge.extendedJSON(document, flavor: settings.jsonFlavor, pretty: false),
                    limit: tooltipLimit
                )
            )
        }

        let raw = rawText(value, settings: settings)
        // Strings carry their quotes in the grid, exactly as design 1a draws them
        // (`"fulfilled"`, `"SUMMER26"`). It is not decoration: it is what separates the string
        // `"null"` from a null value and `"12"` from the number 12 in a column of mixed types.
        // Copy Value copies the bare string — the quotes are presentation only.
        let text: String
        if value is String {
            text = "\"" + truncate(raw, limit: max(4, limit - 2)) + "\""
        } else if let date = value as? Date {
            // The grid shows the minute; the tooltip and the inspector keep the full instant.
            text = gridDateText(date, settings: settings)
        } else {
            text = truncate(raw, limit: limit)
        }

        return TableCellRender(
            kind: .scalar,
            text: text,
            token: token,
            isItalic: token.isItalic,
            isNumeric: TableColumnWidths.isNumeric(typeName),
            truncation: value is ObjectId ? .middle : .tail,
            tooltip: truncate(raw, limit: tooltipLimit)
        )
    }

    /// The date as the grid draws it: `2026-07-18 12:11Z` (visual.html §3.1).
    ///
    /// A full ISO 8601 instant is 24 characters of which the seconds, the milliseconds and the
    /// `T` are noise at a glance — they are what forced a 290 pt `placedAt` column to
    /// middle-truncate the one part of the value anybody scans. The minute is what a table is
    /// read for; the seconds are one hover away, because ``render(_:settings:)`` builds the
    /// tooltip from the uncapped ``rawText(_:settings:)``.
    ///
    /// SET-4's other two date styles are explicit user choices and are left alone: `local` gets
    /// the same compact shape in the viewer's own zone (no `Z`, because it is not UTC), and
    /// `relative` is already short.
    static func gridDateText(_ date: Date, settings: DisplaySettings) -> String {
        switch settings.dateStyle {
        case .isoUTC: return TableDateFormatters.compactUTC.string(from: date)
        case .local: return TableDateFormatters.compactLocal.string(from: date)
        case .relative: return KalkiFormatters.relative.localizedString(for: date, relativeTo: Date())
        }
    }

    /// Field names that identify a sub-document to a human, **best first**.
    ///
    /// Matched case-insensitively against the sub-document's keys before anything else is
    /// considered, so `{ seq: 4, name: "A. Sørensen" }` previews as the name rather than as `4`.
    ///
    /// The order is a preference, not a fallback chain, and it beats the document's own field
    /// order — see ``identifyingRank``.
    static let identifyingKeys = [
        "name", "displayname", "fullname", "title", "label",
        "email", "username", "slug", "sku", "code", "key", "id", "_id",
    ]

    /// ``identifyingKeys`` as a lowercased key → preference map, so ranking a field is a lookup
    /// rather than a linear scan of the list once per field of every nested document on the page.
    private static let identifyingRank: [String: Int] = {
        var rank: [String: Int] = [:]
        rank.reserveCapacity(identifyingKeys.count)
        for (index, key) in identifyingKeys.enumerated() { rank[key] = index }
        return rank
    }()

    /// The text drawn beside a nested document's `{…}` chip (VIEW-2, visual.html §3.1).
    ///
    /// Design 1a shows `{…} A. Sørensen` for the `customer` column — the identifying value, not a
    /// list of keys, and emphatically not an index. The old rule ("first field that is not a
    /// document or a null") produced `{…} 0` and `{…} 1` for the very common shape whose first
    /// field is a counter, position or quantity, which tells the reader nothing and is what
    /// §3.1 calls out. The order is now:
    ///
    /// 1. the **best-ranked** value under one of ``identifyingKeys`` — that is what the field is
    ///    *for*;
    /// 2. otherwise the first non-empty **string**, because prose identifies and numbers do not;
    /// 3. otherwise the first scalar of any type, **carrying its key** (`seq 0`, not a naked `0`)
    ///    so the number the reader is left with at least says what it counts;
    /// 4. otherwise the field names, which beats an empty cell.
    ///
    /// Step 1 ranks by ``identifyingKeys`` order rather than by the document's own field order,
    /// and that distinction is the whole point of it. A denormalised or `$lookup`-ed sub-document
    /// almost always leads with `_id`, so "first identifying key encountered" would preview
    /// `{ _id: ObjectId(…), name: "A. Sørensen" }` as a raw ObjectId — a different flavour of the
    /// same useless cell §3.1 is about. `name` outranks `_id` wherever the two sit in the document.
    ///
    /// A purely positional key (`0`, `1`, `12`) is never used as the label in step 3: a document
    /// shaped like an array carries its meaning in the values, and `0 0` is worse than `0`.
    static func documentPreview(_ document: Document, settings: DisplaySettings) -> String {
        var identified: (rank: Int, value: Primitive)?
        var firstString: Primitive?
        var firstScalar: (key: String, value: Primitive)?

        for pair in document.pairs {
            guard isScalar(pair.value) else { continue }
            if let rank = identifyingRank[pair.key.lowercased()], rank < identified?.rank ?? .max {
                // Nothing outranks the top of the list, so the scan can stop the moment it is hit.
                guard rank > 0 else { return rawText(pair.value, settings: settings) }
                identified = (rank, pair.value)
            }
            if firstString == nil, let text = pair.value as? String, !text.isEmpty {
                firstString = pair.value
            }
            if firstScalar == nil {
                firstScalar = (pair.key, pair.value)
            }
        }

        if let identified { return rawText(identified.value, settings: settings) }
        if let firstString { return rawText(firstString, settings: settings) }
        if let firstScalar {
            let text = rawText(firstScalar.value, settings: settings)
            return isPositionalKey(firstScalar.key) ? text : "\(firstScalar.key) \(text)"
        }

        let keys = document.keys
        return keys.prefix(4).joined(separator: ", ") + (keys.count > 4 ? ", …" : "")
    }

    /// A value that can stand on its own in a one-line preview.
    private static func isScalar(_ value: Primitive) -> Bool {
        !(value is Document) && !(value is Null)
    }

    /// `"0"`, `"12"` — a key that is only a position, never a label.
    private static func isPositionalKey(_ key: String) -> Bool {
        !key.isEmpty && key.allSatisfy(\.isNumber)
    }

    /// Uncapped rendering of a scalar, with the oversized-binary guard applied.
    static func rawText(_ value: Primitive, settings: DisplaySettings) -> String {
        if let binary = value as? Binary,
           binary.data.count > binaryInlineLimit,
           RawBSON.sentinelPayload(binary) == nil {
            var capped = settings
            capped.binaryStyle = .sizeOnly
            return BSONBridge.rawDisplay(binary, settings: capped)
        }
        return BSONBridge.rawDisplay(value, settings: settings)
    }

    /// The full value as it goes on the pasteboard (CTX-5 "Copy Value"): scalars verbatim,
    /// containers as extended JSON.
    static func copyText(_ value: Primitive, settings: DisplaySettings) -> String {
        if value is Document {
            return BSONBridge.extendedJSON(value: value, flavor: settings.jsonFlavor, pretty: true)
        }
        return rawText(value, settings: settings)
    }
}

// MARK: - Cache

/// Memoises ``TableCellRender`` values for the current page.
///
/// A LazyVStack rebuilds a row every time it re-enters the viewport, and a horizontal scroll
/// rebuilds every visible row; formatting from scratch each time is what turns a 60 fps scroll
/// into a 40 fps one. Entries are plain stored state — deliberately **not** `@Published` — so
/// filling the cache during a render pass cannot invalidate the view that is filling it.
@MainActor
final class TableCellCache {

    private struct Slot: Hashable {
        let row: Int
        let field: String
    }

    private var entries: [Slot: TableCellRender] = [:]

    /// One row's fields, keyed, built on the row's first cell miss.
    ///
    /// `BSONDocument`'s subscript is a linear walk of the document's field headers, so asking a
    /// 200-field document for 14 different fields costs 14 walks. On a vertical fling a whole
    /// band of rows misses the cache at once and those walks were the remaining frame spike
    /// (measured: worst scroll frame 58.8 ms). Scanning each row once and serving every field
    /// of it from the resulting dictionary turns that into one walk per row.
    private var rowFields: [Int: [String: Primitive]] = [:]

    /// Called when the page or the SET-4 display rules change.
    func invalidate() {
        entries.removeAll(keepingCapacity: true)
        rowFields.removeAll(keepingCapacity: true)
    }

    var count: Int { entries.count }

    func render(
        row: Int,
        field: String,
        document: BSONDocument,
        settings: DisplaySettings
    ) -> TableCellRender {
        let slot = Slot(row: row, field: field)
        if let cached = entries[slot] { return cached }
        let rendered = TableCellFormatter.render(
            fields(row: row, document: document)[field],
            settings: settings
        )
        entries[slot] = rendered
        return rendered
    }

    /// The row's fields, scanned once. Duplicate keys (legal in BSON, rare in practice) keep the
    /// first occurrence, which is what `BSONDocument`'s own subscript returns.
    private func fields(row: Int, document: BSONDocument) -> [String: Primitive] {
        if let cached = rowFields[row] { return cached }
        var built: [String: Primitive] = [:]
        built.reserveCapacity(document.count)
        for pair in document.pairs where built[pair.key] == nil {
            built[pair.key] = pair.value
        }
        rowFields[row] = built
        return built
    }
}
