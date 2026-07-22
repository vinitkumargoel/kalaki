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
        .frame(height: Theme.dataRowHeight)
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

/// One collection or view. Hovering reveals `Open` and `⋯`; right-clicking anywhere opens the
/// full CTX-9 menu.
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
            ForEach(OverviewColumn.allCases) { column in
                overviewCell(column) { cell(column) }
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
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { model.open(info) }
        .onTapGesture { model.selectedCollection = info.name }
        .onHover { isHovered = $0 }
        .contextMenu { OverviewRowMenu(model: model, info: info) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(accessibilityLabel)
        // NFR-2: the row is actionable (↩ / double-click opens it) and carries the outline's
        // selection, so VoiceOver has to announce both.
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: Cells

    @ViewBuilder
    private func cell(_ column: OverviewColumn) -> some View {
        if column == .name {
            HStack(spacing: 7) {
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
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(Theme.ui(9))
                        .foregroundColor(Theme.warningDot)
                        .help(info.statsError ?? "Statistics unavailable")
                        .accessibilityLabel("Statistics unavailable")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            MonoText(
                column.text(for: info),
                color: emphasises(column) ? Theme.textPrimarySoft : Theme.textSecondarySoft,
                alignment: .trailing
            )
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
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

    @ViewBuilder
    private var actions: some View {
        HStack(spacing: Theme.spacing6) {
            Button("Open") { model.open(info) }
                .buttonStyle(OverviewRowActionStyle())
                .help("Open \(info.namespace) in a Documents tab")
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

/// The small bordered pill the design uses for the hover-revealed row actions.
struct OverviewRowActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        StyleBody(configuration: configuration)
    }

    private struct StyleBody: View {
        @Environment(\.isEnabled) private var isEnabled
        let configuration: Configuration

        var body: some View {
            configuration.label
                .font(Theme.footnote)
                .foregroundColor(Theme.textPrimarySoft)
                .padding(.horizontal, 9)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: OverviewLayout.actionPillRadius, style: .continuous)
                        .fill(configuration.isPressed ? Theme.tabStripBackground : Theme.contentBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: OverviewLayout.actionPillRadius, style: .continuous)
                        .strokeBorder(Theme.inputBorder, lineWidth: Theme.hairline)
                )
                .opacity(isEnabled ? 1 : 0.45)
                .contentShape(Rectangle())
        }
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
        HStack(spacing: Theme.spacing10) {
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
            Spacer(minLength: Theme.spacing8)
            Button("Cancel", action: cancel)
                .buttonStyle(.kalakiQuiet)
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
