import SwiftUI

@MainActor
enum ConnectionRailMetrics {
    /// Rail width (design 2c). Wide enough for `★ Favorites` plus its count without wrapping, and
    /// narrow enough that the row list — the thing being read — keeps the window.
    static let width: CGFloat = 176
}

/// The 176 pt left rail of design 2c: `All (n)`, `★ Favorites (n)`, a GROUPS section with one row
/// per user-defined group, and the Import / Export… menu pinned to the bottom.
struct ConnectionRailView: View {

    @ObservedObject var model: ConnectionManagerModel

    /// Renders the Import / Export entry as a plain label instead of a `Menu`. `ImageRenderer`
    /// cannot rasterise an AppKit pop-up, so the snapshots draw the chrome and the app draws the
    /// real menu.
    var staticRendering: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            railRow(.all, icon: nil)
            railRow(.favorites, icon: .star)

            SectionLabel("GROUPS")
                .padding(.horizontal, Theme.gutterTight)
                .padding(.top, Theme.gapRow)
                .padding(.bottom, Theme.gapLabel)

            if model.store.allGroups.isEmpty {
                Text("No groups yet")
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                    .padding(.horizontal, Theme.gutterTight)
                    .padding(.vertical, Theme.gapLabel)
            } else {
                ForEach(model.store.allGroups, id: \.self) { group in
                    railRow(.group(group), icon: .chevronRight)
                }
            }

            Spacer(minLength: Theme.gapInline)

            Divider().overlay(Theme.borderMid)

            importExport
        }
        .padding(.horizontal, ConnectionRowMetrics.listInset)
        .padding(.vertical, Theme.gapInline)
        .frame(width: ConnectionRailMetrics.width, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.railBackground)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Theme.borderMid).frame(width: Theme.hairline)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Connection scopes")
    }

    // MARK: Rows

    private func railRow(_ item: ConnectionRailItem, icon: Icon?) -> some View {
        let isSelected = model.rail == item
        let count = model.count(for: item)

        return Button {
            model.rail = item
            model.reconcileSelection()
        } label: {
            HStack(spacing: Theme.gapTight) {
                if let icon {
                    IconView(icon, size: Theme.iconChrome)
                        .foregroundColor(isSelected ? Theme.accentDark : Theme.textTertiary)
                }
                Text(item.title)
                    .font(isSelected ? Theme.bodyStrong : Theme.body)
                    .foregroundColor(isSelected ? Theme.accentDark : Theme.textPrimarySoft)
                    .lineLimit(1)
                Spacer(minLength: Theme.gapInline)
                Text("\(count)")
                    .font(Theme.monoSmall)
                    .foregroundColor(isSelected ? Theme.accent : Theme.textTertiary)
            }
            .padding(.horizontal, Theme.gutterTight)
            .frame(height: Theme.sidebarGroupRowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                    .fill(isSelected ? Theme.accentTint : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(helpText(for: item, count: count))
        .accessibilityLabel("\(item.title), \(ConnectionRelativeTime.plural(count, "connection"))")
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }

    private func helpText(for item: ConnectionRailItem, count: Int) -> String {
        switch item {
        case .all: return "Show every saved connection (\(count))"
        case .favorites: return "Show starred connections (\(count))"
        case .group(let name): return "Show the \(name) group (\(count))"
        }
    }

    // MARK: Import / export

    @ViewBuilder
    private var importExport: some View {
        if staticRendering {
            importExportLabel
                .padding(.horizontal, Theme.gutterTight)
                .padding(.vertical, Theme.gapInline)
        } else {
            Menu {
                Button("Import…") { model.runImport() }
                    .help("Read connections from a Kalki export or a Compass favorites file")
                Divider()
                Button("Export All…") { model.runExportAll() }
                    .help("Write every saved connection to a file, without passwords")
                Button("Export Selected…") { model.runExportVisible() }
                    .help("Write the connections currently in view to a file, without passwords")
            } label: {
                importExportLabel
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .padding(.horizontal, Theme.gutterTight)
            .padding(.vertical, Theme.gapInline)
            .help("Import or export connection profiles")
            .accessibilityLabel("Import or export connections")
        }
    }

    private var importExportLabel: some View {
        HStack(spacing: Theme.gapTight) {
            // The old `arrow.up.arrow.down` was a two-way arrow standing in for "in and out",
            // not a sort control — §6's `.chevronUpDown` is the sort affordance and would read
            // as one here. This menu's first item is Import, so it takes Import's glyph.
            IconView(.importDocs, size: Theme.iconChrome)
            Text("Import / Export…")
                .font(Theme.footnote)
        }
        .foregroundColor(Theme.textSecondary)
    }
}
