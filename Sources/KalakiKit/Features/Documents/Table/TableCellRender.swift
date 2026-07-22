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

    let kind: Kind
    /// The text drawn in the cell — already capped and middle-truncated.
    let text: String
    let token: BSONColorToken
    let isItalic: Bool
    /// Right-aligned, per design 1a's `total` column.
    let isNumeric: Bool
    /// Longer rendering shown on hover (`.help`), capped so a 5 MB string cannot build a
    /// multi-megabyte tooltip.
    let tooltip: String

    static let empty = TableCellRender(
        kind: .missing,
        text: "",
        token: .neutral,
        isItalic: false,
        isNumeric: false,
        tooltip: "Field not present in this document"
    )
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
        } else {
            text = truncate(raw, limit: limit)
        }

        return TableCellRender(
            kind: .scalar,
            text: text,
            token: token,
            isItalic: token.isItalic,
            isNumeric: TableColumnWidths.isNumeric(typeName),
            tooltip: truncate(raw, limit: tooltipLimit)
        )
    }

    /// The text drawn beside a nested document's `{…}` chip (VIEW-2).
    ///
    /// Design 1a shows `{…} A. Sørensen` for the `customer` column — the identifying value, not a
    /// list of keys — so the preview is the first **scalar** field's value. A document that leads
    /// with another document or an array has no such value, and falls back to naming its fields,
    /// which is still more informative than an empty cell.
    static func documentPreview(_ document: Document, settings: DisplaySettings) -> String {
        for pair in document.pairs {
            if pair.value is Document || pair.value is Null { continue }
            return rawText(pair.value, settings: settings)
        }
        let keys = document.keys
        return keys.prefix(4).joined(separator: ", ") + (keys.count > 4 ? ", …" : "")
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
