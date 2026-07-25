import SwiftUI

/// The results header row from design 1a: Table / JSON / Tree segmented switcher with its
/// `⌘1–3` hint on the left, and `1–50 of ~1,248,003 · 24 ms` plus ‹ › paging on the right
/// (VIEW-1, QRY-4, SHELL-3).
struct ResultsHeaderView: View {

    @ObservedObject var model: DocumentsModel

    var body: some View {
        HStack(spacing: Theme.gapInline) {
            viewSwitcher

            Text("⌘1–3")
                .font(Theme.keyHintFont)
                .foregroundColor(Theme.shortcutHint)
                .accessibilityHidden(true)

            Spacer(minLength: Theme.gapRow)

            rangeText

            pagingControls
        }
        // §3's caption names the view switcher as one of the edges that must share the window
        // gutter. `.rhead` is drawn at `--gutter` in the mock for exactly that reason.
        .padding(.horizontal, Theme.gutter)
        .frame(height: 32)
        .background(Theme.contentBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderHairlineWarm).frame(height: Theme.hairline)
        }
    }

    // MARK: View switcher (VIEW-1)

    private var viewSwitcher: some View {
        HStack(spacing: 0) {
            ForEach(DocumentViewMode.allCases) { mode in
                segment(mode)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.segmentedBackground)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Result view")
    }

    private func segment(_ mode: DocumentViewMode) -> some View {
        let isSelected = model.viewMode == mode
        let isInstalled = DocumentResultViewRegistry.isRegistered(mode)
        return Button {
            model.viewMode = mode
        } label: {
            Text(mode.title)
                .font(Theme.uiFixed(11, .semibold))
                .foregroundColor(isSelected ? Theme.textPrimary : Theme.textSecondary)
                .padding(.horizontal, Theme.gutterTight)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(isSelected ? Theme.contentBackground : Color.clear)
                        .shadow(
                            color: isSelected ? Color.black.opacity(0.12) : .clear,
                            radius: 1,
                            y: 1
                        )
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isInstalled
              ? "Show results as \(mode.title.lowercased()) (\(Shortcuts.display(for: mode.command) ?? ""))"
              : "\(mode.owningModule) is not installed in this build.")
        .accessibilityLabel("\(mode.title) view")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: Range and paging (QRY-4)

    @ViewBuilder
    private var rangeText: some View {
        if let text = model.resultRangeText {
            Text(text)
                .font(Theme.mono(11))
                .foregroundColor(Theme.textSecondary)
                .monospacedDigit()
                .lineLimit(1)
                .help(rangeHelp)
                .accessibilityLabel("Results \(text)")
        } else if model.phase.isRunning {
            Text("Running… \(QueryBarView.elapsedText(model.phase.elapsedMS ?? 0))")
                .font(Theme.mono(11))
                .foregroundColor(Theme.textSecondary)
                .monospacedDigit()
        }
    }

    private var rangeHelp: String {
        guard let count = model.count else { return "Counting matching documents…" }
        switch count.strategy {
        case .exact:
            return "Exact count of matching documents."
        case .metadata:
            return "Estimated from collection metadata — the exact count did not finish inside the budget."
        case .capped:
            return count.isEstimate
                ? "Counted up to \(ShortCount.exact(Int64(MongoSession.cappedCountLimit))) matches, then stopped."
                : "Exact count, obtained with a capped scan."
        }
    }

    private var pagingControls: some View {
        HStack(spacing: Theme.gapInline) {
            Button(action: model.previousPage) {
                Image(systemName: "chevron.left").font(Theme.control)
            }
            .buttonStyle(.plain)
            .foregroundColor(model.canGoPreviousPage ? Theme.textPrimarySoft : Theme.statusIdle)
            .disabled(!model.canGoPreviousPage)
            .help(model.canGoPreviousPage ? "Previous page" : "You are on the first page")
            .accessibilityLabel("Previous page")

            Button(action: model.nextPage) {
                Image(systemName: "chevron.right").font(Theme.control)
            }
            .buttonStyle(.plain)
            .foregroundColor(model.canGoNextPage ? Theme.textPrimarySoft : Theme.statusIdle)
            .disabled(!model.canGoNextPage)
            .help(model.canGoNextPage ? "Next page" : "You are on the last page")
            .accessibilityLabel("Next page")
        }
    }
}

#Preview("Results header") {
    ResultsHeaderView(model: DocumentsPreviewFixtures.loadedModel())
        .frame(width: 900)
        .background(Theme.contentBackground)
}
