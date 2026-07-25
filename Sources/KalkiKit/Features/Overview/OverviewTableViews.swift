import AppKit
import SwiftUI

// MARK: - Grid helper

/// Lays one cell into the design 2f grid: fixed-width numeric columns, flexible name column.
@ViewBuilder
func overviewCell<Content: View>(
    _ column: OverviewColumn,
    @ViewBuilder content: () -> Content
) -> some View {
    if let width = column.width {
        content().frame(width: width, alignment: .trailing)
    } else {
        content().frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Header (DBOV-3)

/// Sortable column headers. Every header is a real button: clicking sorts, clicking again flips
/// (`▲` / `▼`), exactly as CTX-6 does in the results table.
struct OverviewTableHeader: View {

    @ObservedObject var model: DatabaseOverviewModel

    var body: some View {
        HStack(spacing: OverviewLayout.columnGap) {
            ForEach(OverviewColumn.allCases) { column in
                overviewCell(column) {
                    Button { model.toggleSort(column) } label: {
                        Text(label(for: column))
                            .font(Theme.ui(11, .semibold))
                            .foregroundColor(model.sort.column == column ? Theme.textPrimary : Theme.textSecondary)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: column.isNumeric ? .trailing : .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(sortHelp(for: column))
                    .accessibilityLabel("\(column.describedAs), sort")
                    .accessibilityValue(model.sort.column == column
                                        ? (model.sort.ascending ? "ascending" : "descending")
                                        : "not sorted")
                }
            }
            Color.clear.frame(width: OverviewLayout.actionsWidth, height: 1)
        }
        .padding(.horizontal, OverviewLayout.rowPadding)
        // 26 pt, not the 28 pt data-row height it used to borrow (visual.html §2.3): the header
        // is chrome, and reading fractionally tighter than the rows is what marks it as such.
        .frame(height: Theme.headerRowHeight)
        .frame(maxWidth: .infinity)
        .background(Theme.tableHeaderBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
        }
    }

    private func label(for column: OverviewColumn) -> String {
        model.sort.column == column ? "\(column.title) \(model.sort.indicator)" : column.title
    }

    private func sortHelp(for column: OverviewColumn) -> String {
        guard model.sort.column == column else { return "Sort by \(column.describedAs.lowercased())" }
        return model.sort.ascending
            ? "Sorted by \(column.describedAs.lowercased()), ascending — click to reverse"
            : "Sorted by \(column.describedAs.lowercased()), descending — click to reverse"
    }
}

// MARK: - Row (DBOV-3, CTX-9)

/// One collection or view. The whole row opens the collection; right-clicking anywhere opens the
/// full CTX-9 menu, and hovering reveals the same menu's `⋯` affordance.
struct OverviewRow: View {

    @ObservedObject var model: DatabaseOverviewModel
    let info: CollectionInfo
    /// `ImageRenderer` cannot rasterise an AppKit-backed `Menu` (it comes out as a hazard glyph),
    /// so the snapshot pass draws the same `⋯` affordance as static text.
    var staticRendering = false

    @State private var isHovered = false

    private var isSelected: Bool { model.selectedCollection == info.name }

    var body: some View {
        HStack(spacing: OverviewLayout.columnGap) {
            overviewCell(.name) { nameCell }
            if info.isView {
                viewNote
            } else {
                ForEach(OverviewColumn.allCases.filter(\.isNumeric)) { column in
                    overviewCell(column) { numericCell(column) }
                }
            }
            actions
                .frame(width: OverviewLayout.actionsWidth, alignment: .trailing)
        }
        .padding(.horizontal, OverviewLayout.rowPadding)
        .frame(height: Theme.overviewRowHeight)
        .frame(maxWidth: .infinity)
        .background(background)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderHairline).frame(height: Theme.hairline)
        }
        // Selection is a tint *and* an inset border (visual.html §3.1). The tint alone is 9 %
        // accent, which on the row above or below a hovered row is not a reliable difference.
        .overlay {
            if isSelected {
                Rectangle()
                    .strokeBorder(Theme.accentRowBorder, lineWidth: Theme.hairline)
            }
        }
        .contentShape(Rectangle())
        // The row is the target, not a pill inside it: a collection name is what you are aiming
        // at, so aiming at it should be what opens it (visual.html §5). `open` selects as it
        // goes, so a single click still leaves the row marked.
        .onTapGesture { model.open(info) }
        .onHover { hovering in
            isHovered = hovering
            // The pointing hand is the only part of "this row is clickable" that arrives before
            // the click. Balanced by the `onDisappear` below, so a row scrolled away mid-hover
            // cannot leave the cursor stuck.
            if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
        }
        .onDisappear {
            if isHovered {
                NSCursor.pop()
                isHovered = false
            }
        }
        .contextMenu { OverviewRowMenu(model: model, info: info) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
        // NFR-2: the row is actionable (↩ / click opens it) and carries the outline's selection,
        // so VoiceOver has to announce both.
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: Cells

    private var nameCell: some View {
        HStack(spacing: Theme.gapTight) {
            Text(info.name)
                .font(Theme.bodyStrong)
                .foregroundColor(Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            if info.isView { ViewBadge() }
            if info.kind == .timeseries {
                OutlineBadge(
                    text: "TIME SERIES",
                    accessibilityText: "Time-series collection",
                    help: "A time-series collection — measurements bucketed by time"
                )
            }
            if info.statsError != nil {
                // The label goes *into* `IconView`, not onto it: an icon with no `label:` is
                // hidden from VoiceOver, and a modifier chained outside would land on an element
                // that is already hidden and never be read.
                IconView(.warning, size: Theme.iconRow, label: "Statistics unavailable")
                    .foregroundColor(Theme.warningDot)
                    .help(info.statsError ?? "Statistics unavailable")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func numericCell(_ column: OverviewColumn) -> some View {
        MonoText(
            column.text(for: info),
            color: emphasises(column) ? Theme.textPrimarySoft : Theme.textSecondarySoft,
            alignment: .trailing
        )
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    /// A view row says why it has no numbers, across the span the numbers would have occupied.
    ///
    /// The six em-dashes this replaces were indistinguishable from the `—` a refused `$collStats`
    /// leaves behind, so a perfectly healthy view looked like six failed reads (visual.html §5).
    /// It is sized to ``OverviewLayout/numericSpanWidth`` rather than allowed to fill, so the
    /// view's name stays in the same column as every other name.
    private var viewNote: some View {
        Text(OverviewFormat.viewStatsNote)
            .font(Theme.footnote)
            .foregroundColor(Theme.textTertiary)
            .lineLimit(1)
            .frame(width: OverviewLayout.numericSpanWidth, alignment: .leading)
            .accessibilityHidden(true)
    }

    /// The design alternates cell weight: counts and sizes that matter are darker than the
    /// derived ones next to them.
    private func emphasises(_ column: OverviewColumn) -> Bool {
        switch column {
        case .documents, .dataSize, .indexes: return true
        default: return false
        }
    }

    // MARK: Hover actions

    /// The `⋯` menu, revealed on hover or selection.
    ///
    /// The `Open` pill that used to sit beside it is gone: the row itself opens the collection
    /// now, and a 44 pt button offering the same thing inside a 32 pt row you can already click
    /// is a smaller target for an action you already have. Its track is reserved on every row, so
    /// revealing it moves nothing.
    @ViewBuilder
    private var actions: some View {
        Group {
            if staticRendering {
                Text("⋯")
                    .font(Theme.bodyStrong)
                    .foregroundColor(Theme.textSecondary)
                    .accessibilityLabel("More actions for \(info.name)")
            } else {
                Menu {
                    OverviewRowMenu(model: model, info: info)
                } label: {
                    Text("⋯")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("More actions for \(info.name)")
                .accessibilityLabel("More actions for \(info.name)")
            }
        }
        .opacity(isHovered || isSelected ? 1 : 0)
        .allowsHitTesting(isHovered || isSelected)
    }

    private var background: some View {
        Group {
            if isSelected {
                Theme.accentRowTint
            } else if isHovered {
                Theme.toolbarBackground
            } else {
                Color.clear
            }
        }
    }

    private var accessibilityLabel: String {
        var parts = [info.name]
        if info.isView {
            parts.append("view")
            parts.append(OverviewFormat.viewStatsNote)
        } else if let stats = info.stats {
            parts.append("\(GroupedCount.text(stats.documentCount)) documents")
            parts.append("\(ByteCount.text(stats.dataSize)) data")
            parts.append("\(stats.indexCount) index\(stats.indexCount == 1 ? "" : "es")")
        } else {
            parts.append("statistics unavailable")
        }
        return parts.joined(separator: ", ")
    }
}

// MARK: - Footer (DBOV-1, visual.html §5)

/// The totals row that closes the table.
///
/// Its first job is structural: a six-row listing used to end at row six and hand the remaining
/// ~650 pt of the tab to unstyled white, which reads as a rendering fault rather than as the end
/// of the data. Its second is arithmetic — this is the only place the *exact* document total
/// appears, since the toolbar summary compacts it to `1.57M`, and a total you cannot check
/// against the column above it is not much of a total.
struct OverviewTableFooter: View {

    let totals: OverviewTotals

    var body: some View {
        HStack(spacing: Theme.gapInline) {
            Text(totals.footerCountText)
                .font(Theme.controlStrong)
                .foregroundColor(Theme.textPrimarySoft)
                .lineLimit(1)

            Spacer(minLength: Theme.gapInline)

            MonoText(totals.footerTotalsText, color: Theme.textSecondarySoft, size: 11)
                .lineLimit(1)
        }
        .padding(.horizontal, OverviewLayout.rowPadding)
        .frame(height: OverviewLayout.footerHeight)
        .frame(maxWidth: .infinity)
        .background(Theme.tableHeaderBackground)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        let totalsText = totals.footerTotalsText
        guard !totalsText.isEmpty else { return "Totals: \(totals.footerCountText)" }
        return "Totals: \(totals.footerCountText), \(totalsText)"
    }
}

// MARK: - Progress strip

/// Determinate progress for a long overview operation — today the DBOV-5 clone — with a working
/// Cancel (STATE-2 / STATE-8).
struct OverviewOperationStrip: View {

    let operation: OverviewOperation
    let cancel: () -> Void
    /// `ImageRenderer` cannot rasterise `ProgressView`; the snapshot pass draws the same bar.
    var staticRendering = false

    var body: some View {
        HStack(spacing: Theme.gapInline) {
            if staticRendering {
                StaticProgressBar(fraction: operation.fraction)
                    .frame(width: 160)
                    .accessibilityLabel("\(operation.title) progress")
            } else if let fraction = operation.fraction {
                ProgressView(value: fraction)
                    .progressViewStyle(.linear)
                    .frame(width: 160)
                    .accessibilityLabel("\(operation.title) progress")
            } else {
                ProgressView()
                    .progressViewStyle(.linear)
                    .frame(width: 160)
                    .accessibilityLabel("\(operation.title) progress")
            }
            Text(operation.title)
                .font(Theme.footnote)
                .foregroundColor(Theme.textPrimarySoft)
                .lineLimit(1)
            MonoText(operation.detailText, color: Theme.textSecondarySoft, size: 10.5)
            Spacer(minLength: Theme.gapInline)
            Button("Cancel", action: cancel)
                .buttonStyle(.kalkiQuiet)
                .help("Stop waiting for this copy. The server may have copied part of it already.")
        }
        .padding(.horizontal, OverviewLayout.rowPadding)
        .frame(height: Theme.headerRowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.tabStripBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderHairline).frame(height: Theme.hairline)
        }
    }
}

/// Snapshot stand-in for SwiftUI's linear `ProgressView`, which `ImageRenderer` cannot rasterise.
/// Same geometry and the same accent fill; an indeterminate bar draws an empty track.
struct StaticProgressBar: View {
    let fraction: Double?

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.borderMid)
                if let fraction {
                    Capsule()
                        .fill(Theme.accent)
                        .frame(width: geometry.size.width * max(0, min(1, fraction)))
                }
            }
        }
        .frame(height: 5)
    }
}
