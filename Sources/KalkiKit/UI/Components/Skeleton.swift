import SwiftUI

/// The shape a loading placeholder should take. STATE-2 is explicit: loading a result page must
/// show "skeleton rows in the shape of the table, never a centered spinner".
enum SkeletonShape: Equatable {
    /// Data table: a gutter plus the given column widths (`nil` = flexible).
    case table(columns: [CGFloat?])
    /// Sidebar tree rows — indented, 24 pt.
    case sidebarTree
    /// Simple list rows (connection manager, history).
    case list
    /// Database-overview stats table (2f): name column plus six right-aligned numeric columns.
    case statsTable

    var rowHeight: CGFloat {
        switch self {
        case .table: return Theme.dataRowHeight
        case .sidebarTree: return Theme.sidebarRowHeight
        case .list: return Theme.dataRowHeight
        case .statsTable: return Theme.overviewRowHeight
        }
    }

    /// Column widths, `nil` meaning "take the remaining space".
    var columns: [CGFloat?] {
        switch self {
        case .table(let columns): return columns
        case .sidebarTree: return [nil]
        case .list: return [nil, 90]
        case .statsTable: return [nil, 120, 110, 100, 100, 80, 100]
        }
    }

    var indented: Bool { self == .sidebarTree }
}

/// Shimmering placeholder rows (STATE-2). Honours Reduce Motion by holding a static tint
/// instead of animating (NFR-2).
struct SkeletonRows: View {

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let shape: SkeletonShape
    var rows: Int = 8
    /// Draws the table header strip above the rows.
    var showsHeader: Bool = false

    @State private var phase: CGFloat = -1

    init(shape: SkeletonShape, rows: Int = 8, showsHeader: Bool = false) {
        self.shape = shape
        self.rows = rows
        self.showsHeader = showsHeader
    }

    var body: some View {
        VStack(spacing: 0) {
            if showsHeader {
                headerStrip
            }
            ForEach(0..<rows, id: \.self) { index in
                row(index: index)
            }
        }
        .background(Theme.contentBackground)
        .onAppear { startShimmer() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Loading")
        .accessibilityAddTraits(.updatesFrequently)
    }

    private var headerStrip: some View {
        HStack(spacing: Theme.spacing12) {
            ForEach(Array(shape.columns.enumerated()), id: \.offset) { _, width in
                bar(width: width.map { min($0, 70) } ?? 90, height: 7, opacity: 0.5)
                    .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
            }
        }
        .padding(.horizontal, Theme.spacing14)
        .frame(height: Theme.headerRowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.tableHeaderBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
        }
    }

    private func row(index: Int) -> some View {
        HStack(spacing: Theme.spacing12) {
            if shape.indented {
                Spacer().frame(width: CGFloat(20 + (index % 2) * 14))
            }
            ForEach(Array(shape.columns.enumerated()), id: \.offset) { column, width in
                bar(
                    width: width ?? 0,
                    height: 9,
                    opacity: 1
                )
                .frame(maxWidth: width == nil ? .infinity : nil, alignment: .leading)
                .padding(.trailing, column == shape.columns.count - 1 ? 0 : 0)
            }
        }
        .padding(.horizontal, Theme.spacing14)
        .frame(height: shape.rowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderHairline).frame(height: Theme.hairline)
        }
    }

    private func bar(width: CGFloat, height: CGFloat, opacity: Double) -> some View {
        RoundedRectangle(cornerRadius: 3, style: .continuous)
            .fill(Theme.borderHairline)
            .overlay(shimmer.opacity(reduceMotion ? 0 : 1))
            .frame(width: width == 0 ? nil : width, height: height)
            .opacity(opacity)
            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
    }

    private var shimmer: some View {
        LinearGradient(
            colors: [.clear, Theme.borderMid.opacity(0.9), .clear],
            startPoint: .leading,
            endPoint: .trailing
        )
        .offset(x: phase * 120)
    }

    private func startShimmer() {
        guard !reduceMotion else { return }
        withAnimation(.linear(duration: 1.2).repeatForever(autoreverses: false)) {
            phase = 1
        }
    }
}

#Preview("Skeletons") {
    HStack(alignment: .top, spacing: 20) {
        SkeletonRows(shape: .table(columns: [34, 150, 96, 90, nil]), rows: 6, showsHeader: true)
            .frame(width: 460)
        SkeletonRows(shape: .sidebarTree, rows: 6)
            .frame(width: 200)
    }
    .padding(20)
    .background(Theme.contentBackground)
}
