import SwiftUI

// MARK: - Formatting

/// Shared rendering rules for a history row, so the ⌘Y popover and the CTX-7 submenu agree.
enum QueryHistoryFormat {

    /// `{ status: "paid" } · 24 ms · 50 rows` — one line for a menu item.
    static func menuTitle(_ entry: QueryHistoryEntry) -> String {
        "\(filterText(entry)) · \(durationText(entry.durationMS)) · \(entry.resultCount) rows"
    }

    /// The filter, collapsed to one line and middle-truncated so a huge `$or` stays readable.
    static func filterText(_ entry: QueryHistoryEntry) -> String {
        // Collapses newlines *and* indentation runs, so a pretty-printed filter still reads as
        // one tidy line in the menu.
        let flattened = entry.filterText
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        return BSONBridge.middleTruncate(flattened.isEmpty ? "{ }" : flattened, limit: 72)
    }

    static func durationText(_ milliseconds: Double) -> String {
        milliseconds >= 1_000
            ? String(format: "%.2f s", milliseconds / 1_000)
            : "\(Int(milliseconds.rounded())) ms"
    }

    /// `4 min ago`.
    static func relativeTime(_ date: Date, now: Date = Date()) -> String {
        RelativeTime.text(since: date, now: now) ?? ""
    }
}

// MARK: - Popover

/// QRY-6 history browser: every run against this collection, newest first, plus the saved
/// queries. Click re-runs; the pin button names and saves; saved rows can be removed.
struct QueryHistoryPopover: View {

    @ObservedObject var model: DocumentsModel
    @ObservedObject private var history = HistoryStore.shared

    @State private var pinTarget: QueryHistoryEntry?
    @State private var pinName = ""

    @Environment(\.documentsStaticRendering) private var staticRendering

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider().overlay(Theme.borderMid)
            list
            footer
        }
        .frame(width: 420)
        .background(Theme.contentBackground)
        .sheet(item: $pinTarget) { entry in
            SaveQueryPrompt(name: $pinName) { name in
                model.pin(entry, name: name)
            }
        }
    }

    // MARK: Sections

    @ViewBuilder
    private var list: some View {
        if staticRendering {
            // `ImageRenderer` rasterises a `ScrollView` as empty, so the snapshot harness draws
            // the same rows in a plain stack. Only the container differs; every row is identical.
            // See `EnvironmentValues.documentsStaticRendering`.
            VStack(alignment: .leading, spacing: 0) { rows }
                .frame(maxWidth: .infinity, maxHeight: 320, alignment: .top)
                .clipped()
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) { rows }
            }
            .frame(maxHeight: 320)
        }
    }

    @ViewBuilder
    private var rows: some View {
        sectionLabel("Saved")
        if model.savedQueries.isEmpty {
            // STATE-1 "no saved queries": the section used to vanish entirely, which left no way
            // to learn that the pin button on a history row is how queries get saved.
            emptyNote("No saved queries for \(model.namespaceText). Pin a history row to name and keep it.")
        } else {
            ForEach(model.savedQueries) { saved in
                savedRow(saved)
            }
        }
        sectionLabel("History")
        if model.collectionHistory.isEmpty {
            emptyNote("No queries have been run against \(model.namespaceText) yet.")
        } else {
            ForEach(model.collectionHistory) { entry in
                historyRow(entry)
            }
        }
    }

    private var header: some View {
        HStack(spacing: Theme.gapInline) {
            Text("Query history")
                .font(Theme.title)
                .foregroundColor(Theme.textPrimary)
            Spacer()
            Text(model.namespaceText)
                .font(Theme.monoSmall)
                .foregroundColor(Theme.textSecondarySoft)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, Theme.gutterTight)
        .padding(.vertical, Theme.gutterTight)
    }

    private func emptyNote(_ text: String) -> some View {
        Text(text)
            .font(Theme.footnote)
            .foregroundColor(Theme.textSecondarySoft)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, Theme.gutterTight)
            .padding(.vertical, Theme.gutterTight)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func sectionLabel(_ text: String) -> some View {
        SectionLabel(text)
            .padding(.horizontal, Theme.gutterTight)
            .padding(.top, Theme.gutterTight)
            .padding(.bottom, Theme.step1)
    }

    private func historyRow(_ entry: QueryHistoryEntry) -> some View {
        Button {
            model.apply(entry)
        } label: {
            HStack(alignment: .top, spacing: Theme.gapInline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(QueryHistoryFormat.filterText(entry))
                        .font(Theme.monoData)
                        .foregroundColor(Theme.textPrimarySoft)
                        .lineLimit(1)
                    Text("\(entry.options.summary) · \(QueryHistoryFormat.durationText(entry.durationMS))"
                         + " · \(entry.resultCount) rows · \(QueryHistoryFormat.relativeTime(entry.executedAt))")
                        .font(Theme.monoTiny)
                        .foregroundColor(Theme.textSecondarySoft)
                        .lineLimit(1)
                }
                Spacer(minLength: Theme.gapLabel)
                Button {
                    pinName = QueryHistoryFormat.filterText(entry)
                    pinTarget = entry
                } label: {
                    Image(systemName: "pin")
                        .font(Theme.control)
                }
                .buttonStyle(.kalkiIcon)
                .help("Save this query under a name")
                .accessibilityLabel("Save this query under a name")
            }
            .padding(.horizontal, Theme.gutterTight)
            .padding(.vertical, Theme.gapInline)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Re-run this query")
    }

    private func savedRow(_ saved: SavedQuery) -> some View {
        Button {
            model.apply(saved)
        } label: {
            HStack(alignment: .top, spacing: Theme.gapInline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(saved.name)
                        .font(Theme.controlStrong)
                        .foregroundColor(Theme.textPrimary)
                        .lineLimit(1)
                    Text(BSONBridge.middleTruncate(saved.filterText, limit: 72))
                        .font(Theme.monoTiny)
                        .foregroundColor(Theme.textSecondarySoft)
                        .lineLimit(1)
                }
                Spacer(minLength: Theme.gapLabel)
                Button {
                    model.removeSavedQuery(id: saved.id)
                } label: {
                    Image(systemName: "xmark")
                        .font(Theme.control)
                }
                .buttonStyle(.kalkiIcon)
                .help("Remove this saved query")
                .accessibilityLabel("Remove saved query \(saved.name)")
            }
            .padding(.horizontal, Theme.gutterTight)
            .padding(.vertical, Theme.gapInline)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Load and run “\(saved.name)”")
    }

    private var footer: some View {
        HStack(spacing: Theme.gapInline) {
            Text("Retention: \(SettingsStore.shared.historyRetention.title)")
                .font(Theme.caption)
                .foregroundColor(Theme.textTertiary)
            Spacer()
            Button("Clear History") { model.clearHistory() }
                .buttonStyle(.kalkiQuiet)
                .disabled(model.collectionHistory.isEmpty)
                .help("Remove every history entry for \(model.namespaceText)")
        }
        .padding(.horizontal, Theme.gutterTight)
        .padding(.vertical, Theme.step2)
        .background(Theme.sheetFooterBackground)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
        }
    }
}

#Preview("Query history") {
    QueryHistoryPopover(model: DocumentsPreviewFixtures.model())
}
