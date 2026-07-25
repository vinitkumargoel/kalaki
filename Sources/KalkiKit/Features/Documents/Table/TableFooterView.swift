import SwiftUI

// MARK: - Grid footer (visual.html §3)

/// The 26 pt band under the last row: how many rows are on screen, what the focused numeric
/// column adds up to, and where in the result set this page sits.
///
/// It is always present, including on an empty page. That is the point of it — a grid that simply
/// stopped left 400–650 pt of unstyled white below the last row and no way of telling whether the
/// page had ended or the query had. The band closes the table off and states the three facts that
/// were previously only inferable.
///
/// It sits **outside** the horizontal scroll view: it describes the page, not the columns, so it
/// must stay put while the grid scrolls sideways.
struct TableFooterBar: View {

    @ObservedObject var table: DocumentsTableModel

    var body: some View {
        let summary = table.footerSummary
        return HStack(spacing: Theme.gapInline) {
            Text(summary.rowCountText)

            if let aggregate = summary.aggregate {
                separator
                HStack(spacing: Theme.step1) {
                    Text("sum")
                    Text(aggregate.field)
                        .font(Theme.monoSmall)
                        .foregroundColor(Theme.textPrimarySoft)
                    Text(aggregate.text)
                        .font(Theme.monoSmall)
                        .foregroundColor(Theme.textPrimarySoft)
                }
                // A column only some rows carry would otherwise read as a total of the page.
                if !aggregate.isComplete {
                    Text("(\(aggregate.sampleCount) of \(aggregate.rowCount))")
                        .foregroundColor(Theme.textSecondarySoft)
                }
            }

            Spacer(minLength: Theme.gapInline)

            Text(summary.positionText)
        }
        .font(Theme.footnote)
        .foregroundColor(Theme.textSecondary)
        .lineLimit(1)
        .padding(.horizontal, Theme.gutter)
        .frame(height: TableMetrics.footerHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.tableHeaderBackground)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(spokenLabel(summary))
    }

    private var separator: some View {
        Text("·").foregroundColor(Theme.borderStrong)
    }

    private func spokenLabel(_ summary: TableFooterSummary) -> String {
        var parts = [summary.rowCountText]
        if let aggregate = summary.aggregate {
            parts.append("sum of \(aggregate.field) is \(aggregate.text)")
        }
        parts.append(summary.positionText)
        return parts.joined(separator: ", ")
    }
}
