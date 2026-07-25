import AppKit
import SwiftUI

// MARK: - Overlay

/// The ⌘K overlay, drawn exactly as design 1c: a dimmed backdrop over the whole window and a
/// 560 pt card pinned 110 pt from the top.
struct PaletteOverlayView: View {

    @ObservedObject var model: PaletteModel
    /// Esc, a backdrop click, or a completed activation.
    var onClose: () -> Void
    /// Snapshot mode: `ImageRenderer` cannot rasterise a live `TextField`, so the query is drawn
    /// as text plus the design's caret rule instead.
    var staticRendering = false

    var body: some View {
        ZStack(alignment: .top) {
            PaletteTheme.scrim
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture { onClose() }
                .accessibilityLabel("Dismiss command palette")
                .accessibilityAddTraits(.isButton)

            PaletteCardView(model: model, onClose: onClose, staticRendering: staticRendering)
                .padding(.top, PaletteTheme.cardTopInset)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Command palette")
    }
}

// MARK: - Card

struct PaletteCardView: View {

    @ObservedObject var model: PaletteModel
    var onClose: () -> Void
    var staticRendering = false

    @FocusState private var queryFocused: Bool

    /// NFR-2: ↑/↓ jump the result list to the selected row instead of gliding to it.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            searchRow
            Rectangle()
                .fill(Theme.borderHairlineWarm)
                .frame(height: Theme.hairline)
            resultsList
            Rectangle()
                .fill(Theme.borderHairlineWarm)
                .frame(height: Theme.hairline)
            footer
        }
        .frame(width: PaletteTheme.cardWidth)
        .background(PaletteTheme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusPalette, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusPalette, style: .continuous)
                .stroke(PaletteTheme.cardBorder, lineWidth: Theme.hairline)
        )
        .shadow(
            color: PaletteTheme.cardShadow.color,
            radius: PaletteTheme.cardShadow.radius,
            y: PaletteTheme.cardShadow.y
        )
        .onAppear {
            guard !staticRendering else { return }
            queryFocused = true
            model.startKeyMonitor()
        }
        .onDisappear { model.stopKeyMonitor() }
    }

    // MARK: Search row

    private var searchRow: some View {
        HStack(spacing: Theme.gapInline) {
            Image(systemName: "magnifyingglass")
                .font(Theme.uiFixed(PaletteTheme.searchFontSize - 1))
                .foregroundColor(Theme.textTertiary)
                .accessibilityHidden(true)

            if staticRendering {
                HStack(spacing: 1) {
                    Text(model.query)
                        .font(Theme.ui(PaletteTheme.searchFontSize))
                        .foregroundColor(Theme.textPrimary)
                    Rectangle()
                        .fill(Theme.accent)
                        .frame(width: 1.5, height: PaletteTheme.searchFontSize + 3)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                TextField("Search collections, connections and commands", text: $model.query)
                    .textFieldStyle(.plain)
                    .font(Theme.ui(PaletteTheme.searchFontSize))
                    .foregroundColor(Theme.textPrimary)
                    .focused($queryFocused)
                    .accessibilityLabel("Command palette search")
            }

            Text("esc")
                .font(Theme.keyHintFont)
                .foregroundColor(Theme.shortcutHint)
                .accessibilityLabel("Press Escape to close")
        }
        .padding(.horizontal, PaletteTheme.searchPaddingH)
        .padding(.vertical, PaletteTheme.searchPaddingV)
    }

    // MARK: Results

    @ViewBuilder
    private var resultsList: some View {
        if model.groups.isEmpty {
            emptyState
        } else if staticRendering {
            // `ImageRenderer` never lays out a `ScrollView`'s content, so a snapshot would draw an
            // empty card. The rows are identical; only the scrolling container is dropped.
            rows
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    rows
                }
                .frame(maxHeight: PaletteTheme.resultsMaxHeight)
                .onChange(of: model.selectedID) {
                    guard let id = model.selectedID else { return }
                    withAnimation(Theme.motion(.easeOut(duration: 0.12), reduced: reduceMotion)) {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(model.groups.enumerated()), id: \.element.id) { offset, group in
                sectionHeader(group.section, isFirst: offset == 0)
                ForEach(group.results) { result in
                    PaletteRowView(
                        result: result,
                        isSelected: result.id == model.selectedID,
                        isBusy: result.id == model.busyEntryID,
                        onActivate: { activate(result, inNewTab: false) },
                        onHover: { model.select(result.id) },
                        staticRendering: staticRendering
                    )
                    .id(result.id)
                }
            }
            if let error = model.backgroundError {
                inlineError(error)
            }
        }
        .padding(.horizontal, PaletteTheme.listPaddingH)
        .padding(.top, PaletteTheme.listPaddingTop)
        .padding(.bottom, PaletteTheme.listPaddingBottom)
    }

    private func sectionHeader(_ section: PaletteSection, isFirst: Bool) -> some View {
        Text(section.title)
            .font(Theme.sectionLabel)
            .kerning(0.5)
            .foregroundColor(Theme.textTertiary)
            .padding(.horizontal, PaletteTheme.rowPaddingH)
            .padding(.top, isFirst ? PaletteTheme.sectionHeaderTopFirst : PaletteTheme.sectionHeaderTop)
            .padding(.bottom, PaletteTheme.sectionHeaderBottom)
            .accessibilityAddTraits(.isHeader)
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: Theme.gapLabel) {
            Text(model.query.isEmpty
                 ? "Connect to a server to search its collections."
                 : "No matches for “\(model.query)”.")
                .font(Theme.body)
                .foregroundColor(Theme.textSecondary)
            Text(model.query.isEmpty
                 ? "Commands are always available."
                 : "Try a database name, a collection name, or part of a command.")
                .font(Theme.footnote)
                .foregroundColor(Theme.textTertiary)
            if let error = model.backgroundError {
                inlineError(error)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, PaletteTheme.rowPaddingH + PaletteTheme.listPaddingH)
        .padding(.vertical, Theme.gutter)
    }

    private func inlineError(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.gapInline) {
            Image(systemName: MessageTone.error.symbol)
                .font(Theme.uiFixed(10))
                .foregroundColor(Theme.errorText)
            Text(text)
                .font(Theme.footnote)
                .foregroundColor(Theme.errorText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, PaletteTheme.rowPaddingH)
        .padding(.vertical, PaletteTheme.rowPaddingV)
        .accessibilityLabel("Error. \(text)")
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: PaletteTheme.footerGap) {
            footerHint("↑↓", "navigate")
            footerHint("↩", "open")
            footerHint("⌘↩", "open in new tab")
            Spacer(minLength: 0)
            if model.isRefreshing {
                Text("refreshing…")
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
            }
        }
        .padding(.horizontal, PaletteTheme.footerPaddingH)
        .padding(.vertical, PaletteTheme.footerPaddingV)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Up and down arrows navigate, Return opens, Command Return opens in a new tab")
    }

    private func footerHint(_ key: String, _ label: String) -> some View {
        (Text(key).font(Theme.caption) + Text(" " + label).font(Theme.caption))
            .foregroundColor(Theme.textTertiary)
    }

    // MARK: Actions

    private func activate(_ result: PaletteResult, inNewTab: Bool) {
        if model.activate(result.entry, inNewTab: inNewTab) { onClose() }
    }
}

// MARK: - Row

/// One result row. Design 1c: icon, namespace with the matched substring bolded, mono detail,
/// optional badge, trailing hint.
struct PaletteRowView: View {

    let result: PaletteResult
    let isSelected: Bool
    let isBusy: Bool
    let onActivate: () -> Void
    var onHover: (() -> Void)?
    /// Snapshot mode: `ImageRenderer` cannot rasterise an indeterminate `ProgressView`, so the
    /// connect-in-progress row draws a static glyph instead of the live spinner.
    var staticRendering = false

    private var entry: PaletteEntry { result.entry }

    var body: some View {
        Button(action: onActivate) {
            HStack(spacing: Theme.gapInline) {
                Image(systemName: entry.symbol)
                    .font(Theme.uiFixed(PaletteTheme.rowFontSize - 1))
                    .foregroundColor(isSelected ? Theme.accent : Theme.textTertiary)
                    .frame(width: 14, alignment: .center)
                    .accessibilityHidden(true)

                PaletteHighlightedText(
                    text: entry.title,
                    highlight: result.highlight,
                    isSelected: isSelected
                )
                .lineLimit(1)

                if let detail = entry.detail {
                    Text(detail)
                        .font(Theme.footnote)
                        .foregroundColor(Theme.textSecondarySoft)
                        .lineLimit(1)
                }

                ForEach(Array(entry.badges.enumerated()), id: \.offset) { _, badge in
                    PaletteBadgeView(badge: badge)
                }

                Spacer(minLength: Theme.gapInline)

                if isBusy {
                    HStack(spacing: Theme.gapInline) {
                        if staticRendering {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(Theme.uiFixed(10))
                                .foregroundColor(Theme.accent)
                                .frame(width: 12, height: 12)
                                .accessibilityHidden(true)
                        } else {
                            ProgressView()
                                .controlSize(.small)
                                .scaleEffect(0.6)
                                .frame(width: 12, height: 12)
                        }
                        Text("Connecting…")
                            .font(Theme.caption)
                            .foregroundColor(Theme.textSecondary)
                    }
                } else if isSelected {
                    Text("↩")
                        .font(Theme.keyHintFont)
                        .foregroundColor(Theme.accent)
                } else if let hint = entry.shortcutHint {
                    KeyHint(hint)
                }
            }
            .padding(.horizontal, PaletteTheme.rowPaddingH)
            .padding(.vertical, PaletteTheme.rowPaddingV)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: PaletteTheme.rowRadius, style: .continuous)
                    .fill(isSelected ? Theme.accentTint : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in if inside { onHover?() } }
        .help(entry.accessibilityLabel)
        .accessibilityLabel(entry.accessibilityLabel + (isBusy ? ", connecting" : ""))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Highlighted label

/// Draws `shop.**ord**ers`: the matched characters in bold, the rest regular.
struct PaletteHighlightedText: View {

    let text: String
    let highlight: [Int]
    let isSelected: Bool

    var body: some View {
        PaletteHighlightedText.build(
            text: text,
            highlight: highlight,
            regular: Theme.ui(PaletteTheme.rowFontSize),
            bold: Theme.ui(PaletteTheme.rowFontSize, .bold),
            selectedFont: Theme.ui(PaletteTheme.rowFontSize, .semibold),
            color: isSelected ? Theme.accentDark : Theme.textPrimarySoft,
            isSelected: isSelected
        )
    }

    /// Concatenates one `Text` run per contiguous highlighted / unhighlighted stretch.
    static func build(
        text: String,
        highlight: [Int],
        regular: Font,
        bold: Font,
        selectedFont: Font,
        color: Color,
        isSelected: Bool
    ) -> Text {
        let marked = Set(highlight)
        let scalars = Array(text.unicodeScalars)
        guard !scalars.isEmpty else { return Text("") }

        var runs: [(text: String, isMatch: Bool)] = []
        var current = String.UnicodeScalarView()
        var currentIsMatch = marked.contains(0)

        for (index, scalar) in scalars.enumerated() {
            let isMatch = marked.contains(index)
            if isMatch != currentIsMatch {
                runs.append((String(current), currentIsMatch))
                current = String.UnicodeScalarView()
                currentIsMatch = isMatch
            }
            current.append(scalar)
        }
        runs.append((String(current), currentIsMatch))

        let base = isSelected ? selectedFont : regular
        return runs.reduce(Text("")) { partial, run in
            partial + Text(run.text).font(run.isMatch ? bold : base).foregroundColor(color)
        }
    }
}

// MARK: - Badge

/// The small pills a row can carry: VIEW, TS, PROD/STG/DEV, RO.
struct PaletteBadgeView: View {

    let badge: PaletteBadge

    var body: some View {
        switch badge {
        case .environment(let tone):
            EnvBadge(tone)
        default:
            Text(badge.text)
                .font(Theme.badgeSmall)
                .foregroundColor(Theme.textSecondarySoft)
                .padding(.horizontal, PaletteTheme.listPaddingH - 2)
                .padding(.vertical, 1)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusBadgeSmall, style: .continuous)
                        .stroke(Theme.statusIdle, lineWidth: Theme.hairline)
                )
                .accessibilityLabel(accessibilityLabel)
        }
    }

    private var accessibilityLabel: String {
        switch badge {
        case .view: return "View"
        case .timeSeries: return "Time-series collection"
        case .readOnly: return "Read-only connection"
        case .environment(let tone): return tone.accessibilityLabel
        }
    }
}

#Preview("Command palette") {
    let model = PaletteModel(namespaceIndex: PaletteNamespaceIndex(), mru: PaletteMRUStore(
        directory: FileManager.default.temporaryDirectory,
        fileName: "preview-palette-mru.json"
    ))
    model.installIndexForTesting(PalettePreviewFixture.entries)
    model.query = "ord"
    return PaletteOverlayView(model: model, onClose: {}, staticRendering: true)
        .frame(width: Theme.workspaceWidth, height: Theme.workspaceHeight)
        .background(Theme.contentBackground)
}

/// Fixture rows for `#Preview` only — the shipped palette is filled exclusively by
/// ``PaletteNamespaceIndex`` from live `listDatabases` / `listCollections` calls.
enum PalettePreviewFixture {
    @MainActor
    static var entries: [PaletteEntry] {
        let connection = UUID()
        func collection(_ database: String, _ name: String, _ docs: Int64, view: Bool = false) -> PaletteEntry {
            PaletteNamespaceIndex.collectionEntry(
                connectionID: connection,
                connectionName: "local-dev",
                info: CollectionInfo(
                    name: name,
                    database: database,
                    kind: view ? .view : .collection,
                    stats: view ? nil : CollectionStats(
                        documentCount: docs,
                        averageObjectSize: 1_600,
                        dataSize: 812_000_000,
                        storageSize: 402_000_000,
                        indexCount: 6,
                        totalIndexSize: 148_000_000
                    )
                ),
                showsConnectionName: false
            )
        }
        return [
            collection("shop", "orders", 1_248_003),
            collection("shop", "order_events", 3_400_000),
            collection("analytics", "orders_daily", 0, view: true),
        ]
    }
}
