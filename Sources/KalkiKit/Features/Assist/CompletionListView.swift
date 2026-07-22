import SwiftUI

/// The completion dropdown's contents (QRY-5).
///
/// Every row carries a kind tag, so "is this a field or is this a keyword" is readable rather than
/// inferred, and the highlighted row's one-sentence summary sits under the list — that is where
/// the answer to "what does `$elemMatch` actually do" lives, without leaving the editor.
struct CompletionListView: View {

    let list: CompletionList
    let selection: Int
    /// Accepting a row. Clicking one is equivalent to highlighting it and pressing Tab.
    let accept: (Int) -> Void
    /// Runs a `$sample` to fill in the field list. `nil` hides the offer entirely.
    var sample: (() -> Void)?

    @Environment(\.documentsStaticRendering) private var staticRendering

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            rows
            Divider().overlay(Theme.borderMid)
            summary
            footer
        }
        .frame(width: Theme.completionPanelWidth)
        .background(Theme.completionBackground)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.borderStrong, lineWidth: Theme.hairline)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous))
        .shadow(
            color: Theme.floatingShadow.color,
            radius: Theme.floatingShadow.radius,
            y: Theme.floatingShadow.y
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Suggestions")
    }

    // MARK: - Rows

    @ViewBuilder
    private var rows: some View {
        if staticRendering {
            // `ImageRenderer` never runs the scroll geometry pass a `LazyVStack` needs, so under
            // the snapshot harness every row would come out blank — a picture of a panel that
            // proves nothing. See `EnvironmentValues.documentsStaticRendering`.
            VStack(alignment: .leading, spacing: 0) {
                ForEach(sections) { section in
                    sectionHeader(section.title)
                    ForEach(section.entries, id: \.index) { entry in
                        row(entry.completion, index: entry.index)
                    }
                }
            }
            .frame(height: listHeight, alignment: .top)
            .clipped()
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                        ForEach(sections) { section in
                            Section {
                                ForEach(section.entries, id: \.index) { entry in
                                    row(entry.completion, index: entry.index)
                                        .id(entry.index)
                                }
                            } header: {
                                sectionHeader(section.title)
                            }
                        }
                    }
                }
                .frame(height: listHeight)
                .onChange(of: selection) { proxy.scrollTo(selection, anchor: nil) }
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title.uppercased())
            .font(Theme.uiFixed(9, .semibold))
            .kerning(0.4)
            .foregroundColor(Theme.textTertiary)
            .padding(.horizontal, Theme.spacing8)
            .frame(height: 16, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.completionSectionBackground)
            .accessibilityHidden(true)
    }

    private func row(_ completion: Completion, index: Int) -> some View {
        let isSelected = index == selection
        return HStack(spacing: Theme.spacing6) {
            Text(completion.role.tag)
                .font(Theme.monoTiny)
                .foregroundColor(Theme.textQuaternary)
                .frame(width: Theme.completionTagWidth, alignment: .leading)

            Text(completion.label)
                .font(Theme.monoField)
                .foregroundColor(Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: Theme.spacing6)

            if let detail = completion.detail {
                Text(detail)
                    .font(Theme.monoTiny)
                    .foregroundColor(Theme.textQuaternary)
                    .lineLimit(1)
            }

            if let presence = completion.presenceText {
                Text(presence)
                    .font(Theme.monoTiny)
                    .foregroundColor(Theme.textQuaternary)
                    .monospacedDigit()
            }

            if let badge = completion.indexBadge {
                Text(badge)
                    .font(Theme.monoTiny)
                    .foregroundColor(Theme.indexBadgeText)
                    .padding(.horizontal, Theme.spacing4)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusBadgeSmall, style: .continuous)
                            .fill(Theme.indexBadgeBackground)
                    )
            }
        }
        .padding(.horizontal, Theme.spacing8)
        .frame(height: Theme.completionRowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isSelected ? Theme.accentRowTint : Color.clear)
        .contentShape(Rectangle())
        .onTapGesture { accept(index) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(completion.accessibilityText)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: - Summary and footer

    /// The highlighted row explained. This is what turns the panel from a list of names into
    /// something you can learn an operator from.
    @ViewBuilder
    private var summary: some View {
        if let completion = list.items.indices.contains(selection) ? list.items[selection] : nil {
            Text(completion.summary)
                .font(Theme.caption)
                .foregroundColor(Theme.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Theme.spacing8)
                .padding(.vertical, Theme.spacing6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.completionSummaryBackground)
                .accessibilityHidden(true)
        }
    }

    private var footer: some View {
        HStack(spacing: Theme.spacing6) {
            Text(list.footer)
                .font(Theme.monoTiny)
                .foregroundColor(Theme.textQuaternary)
                .lineLimit(1)

            Spacer(minLength: Theme.spacing6)

            if let sample, list.offersSample {
                Button("Sample for all fields", action: sample)
                    .buttonStyle(.kalkiQuiet(tone: Theme.textSecondary))
                    .help("Read a sample of documents so every field path can be suggested. One read, nothing is changed.")
            } else {
                Text("⇥ accept")
                    .font(Theme.monoTiny)
                    .foregroundColor(Theme.textQuaternary)
            }
        }
        .padding(.horizontal, Theme.spacing8)
        .padding(.vertical, Theme.spacing4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Layout

    private struct Group: Identifiable {
        let title: String
        var entries: [(index: Int, completion: Completion)]

        /// Keyed on the first row rather than the title: two sections can legitimately share a
        /// name, and duplicate `ForEach` identities make SwiftUI draw one of them twice.
        var id: Int { entries.first?.index ?? -1 }
    }

    /// Sections in the order the engine ranked them, each keeping its rows' global indices so
    /// keyboard selection and the visual list can never disagree.
    private var sections: [Group] {
        var groups: [Group] = []
        for (index, completion) in list.items.enumerated() {
            if groups.last?.title == completion.section {
                groups[groups.count - 1].entries.append((index, completion))
            } else {
                groups.append(Group(title: completion.section, entries: [(index, completion)]))
            }
        }
        return groups
    }

    private var listHeight: CGFloat {
        let rows = min(list.items.count, Theme.completionVisibleRows)
        let headers = min(sections.count, 3)
        return CGFloat(rows) * Theme.completionRowHeight + CGFloat(headers) * 16
    }
}

#Preview("Completions") {
    CompletionListView(
        list: AssistFixtures.previewList(),
        selection: 0,
        accept: { _ in },
        sample: {}
    )
    .padding(Theme.spacing20)
    .background(Theme.contentBackground)
}
