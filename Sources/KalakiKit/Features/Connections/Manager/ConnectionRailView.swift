import SwiftUI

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
            railRow(.all, symbol: nil)
            railRow(.favorites, symbol: "star.fill")

            SectionLabel("GROUPS")
                .padding(.horizontal, Theme.spacing10)
                .padding(.top, Theme.spacing12)
                .padding(.bottom, Theme.spacing4)

            if model.store.allGroups.isEmpty {
                Text("No groups yet")
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                    .padding(.horizontal, Theme.spacing10)
                    .padding(.vertical, Theme.spacing4)
            } else {
                ForEach(model.store.allGroups, id: \.self) { group in
                    railRow(.group(group), symbol: "chevron.right")
                }
            }

            Spacer(minLength: Theme.spacing8)

            Divider().overlay(Theme.borderMid)

            importExport
        }
        .padding(.horizontal, Theme.spacing6)
        .padding(.vertical, Theme.spacing10)
        .frame(width: 176, alignment: .leading)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.railBackground)
        .overlay(alignment: .trailing) {
            Rectangle().fill(Theme.borderMid).frame(width: Theme.hairline)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Connection scopes")
    }

    // MARK: Rows

    private func railRow(_ item: ConnectionRailItem, symbol: String?) -> some View {
        let isSelected = model.rail == item
        let count = model.count(for: item)

        return Button {
            model.rail = item
            model.reconcileSelection()
        } label: {
            HStack(spacing: Theme.spacing6) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(Theme.badge)
                        .foregroundColor(isSelected ? Theme.accentDark : Theme.textTertiary)
                        .accessibilityHidden(true)
                }
                Text(item.title)
                    .font(isSelected ? Theme.bodyStrong : Theme.body)
                    .foregroundColor(isSelected ? Theme.accentDark : Theme.textPrimarySoft)
                    .lineLimit(1)
                Spacer(minLength: Theme.spacing4)
                Text("\(count)")
                    .font(Theme.monoSmall)
                    .foregroundColor(isSelected ? Theme.accent : Theme.textTertiary)
            }
            .padding(.horizontal, Theme.spacing10)
            .frame(height: 26)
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
                .padding(.horizontal, Theme.spacing10)
                .padding(.vertical, Theme.spacing8)
        } else {
            Menu {
                Button("Import…") { model.runImport() }
                    .help("Read connections from a Kalaki export or a Compass favorites file")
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
            .padding(.horizontal, Theme.spacing10)
            .padding(.vertical, Theme.spacing8)
            .help("Import or export connection profiles")
            .accessibilityLabel("Import or export connections")
        }
    }

    private var importExportLabel: some View {
        HStack(spacing: Theme.spacing6) {
            Image(systemName: "arrow.up.arrow.down")
                .font(Theme.badge)
                .accessibilityHidden(true)
            Text("Import / Export…")
                .font(Theme.footnote)
        }
        .foregroundColor(Theme.textSecondary)
    }
}
