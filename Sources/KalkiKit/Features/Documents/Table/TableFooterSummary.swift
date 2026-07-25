import Foundation
import MongoKitten

// MARK: - Summary

/// What the grid footer says (visual.html §3, `.tfoot`).
///
/// The footer is not decoration. Below the last row of a short page sat 400–650 pt of unstyled
/// white, and a data grid that simply stops has no way of telling you whether it stopped because
/// the page ended or because the query did. Three facts close that: how many rows are on screen,
/// what the focused numeric column adds up to, and where in the result set you are.
struct TableFooterSummary: Equatable, Sendable {

    /// The aggregate of one numeric column over the whole page.
    struct Aggregate: Equatable, Sendable {
        /// The column the number belongs to.
        let field: String
        /// The sum, grouped and rounded for display.
        let text: String
        /// How many rows actually carried a number — a sparse column must not claim the page.
        let sampleCount: Int
        /// Rows on the page, so the view can say "of 12" when the column is sparse.
        let rowCount: Int

        /// `true` when every row on the page contributed.
        var isComplete: Bool { sampleCount == rowCount }
    }

    let rowCountText: String
    let aggregate: Aggregate?
    let positionText: String
}

// MARK: - Maths

/// The footer's arithmetic, kept apart from the view so the totals are unit-testable and so the
/// money column is summed in base 10 rather than in binary floating point.
enum TableFooterMath {

    // MARK: Row count

    static func rowCountText(_ rows: Int) -> String {
        switch rows {
        case 0: return "No rows"
        case 1: return "1 row shown"
        default: return "\(rows.formatted(.number.grouping(.automatic))) rows shown"
        }
    }

    // MARK: Position

    /// `end of page 1` / `page 3 · more available` (design 1a's footer, right-aligned).
    ///
    /// `limit` of zero would be a query with no page size, which cannot happen through the query
    /// bar but is cheap to survive: the page number falls back to 1 rather than trapping.
    static func positionText(skip: Int, limit: Int, rowsOnPage: Int, hasMore: Bool) -> String {
        guard rowsOnPage > 0 else { return "no rows on this page" }
        let page = limit > 0 ? skip / limit + 1 : 1
        return hasMore ? "page \(page) · more available" : "end of page \(page)"
    }

    // MARK: Aggregate

    /// The sum of `field` across `documents`, and how many of them carried a number.
    ///
    /// Accumulated in `Decimal`, not `Double`: `total` is a `Decimal128` money column, and a
    /// footer that reports `1896.3400000000001` for a column of prices is worse than no footer.
    static func sum(_ documents: [BSONDocument], field: String) -> (total: Decimal, count: Int) {
        var total = Decimal.zero
        var count = 0
        for document in documents {
            guard let value = numericValue(document[field]) else { continue }
            total += value
            count += 1
        }
        return (total, count)
    }

    /// The numeric worth of a BSON value, or `nil` when it has none.
    ///
    /// `Decimal128` reaches the table two ways — as the library's own type when it kept the bits,
    /// and as the `RawBSON` sentinel binary when it did not — so both are unwrapped here through
    /// the same decimal string the cell is drawn from. Nothing else is coerced: `"12"` is a
    /// string column, and a footer that silently sums text is a footer that lies.
    static func numericValue(_ value: Primitive?) -> Decimal? {
        switch value {
        case let number as Int32:
            return Decimal(Int(number))
        case let number as Int:
            return Decimal(number)
        case let number as Double:
            return number.isFinite ? Decimal(number) : nil
        case let binary as Binary:
            guard let payload = RawBSON.sentinelPayload(binary),
                  let recovered = KalkiDecimal128(rawLittleEndian: payload) else { return nil }
            return Decimal(string: recovered.description)
        case let decimal as Decimal128:
            guard let recovered = KalkiDecimal128.fromLibraryValue(decimal) else { return nil }
            return Decimal(string: recovered.description)
        default:
            return nil
        }
    }

    /// Grouped, with as many decimals as the value actually has, up to four.
    ///
    /// A whole-number sum (`37` items) must not read `37.00`, and a money sum (`5,318.74`) must
    /// not read `5,319`, so the fraction digits are a range rather than a fixed width.
    static func format(_ value: Decimal) -> String {
        numberFormatter.string(from: value as NSDecimalNumber) ?? "\(value)"
    }

    private static let numberFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = true
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 4
        return formatter
    }()

    /// Builds the aggregate for `field`, or `nil` when no row on the page carried a number under
    /// it — an all-null numeric column gets no total rather than a misleading `0`.
    static func aggregate(_ documents: [BSONDocument], field: String) -> TableFooterSummary.Aggregate? {
        let (total, count) = sum(documents, field: field)
        guard count > 0 else { return nil }
        return TableFooterSummary.Aggregate(
            field: field,
            text: format(total),
            sampleCount: count,
            rowCount: documents.count
        )
    }
}
