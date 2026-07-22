import AppKit
import SwiftUI

// MARK: - Type distribution bar

/// Horizontal, segmented type-distribution bar (SCHEMA-2). Each segment is a real control:
/// clicking it seeds `{ field: { $type: "…" } }` into the Documents tab (SCHEMA-4), and hovering
/// it names the type and its share.
struct SchemaTypeBar: View {

    let node: SchemaFieldNode
    let width: CGFloat
    var height: CGFloat = 7
    let run: (SchemaQueryAction) -> Void

    var body: some View {
        HStack(spacing: 1) {
            ForEach(node.types) { share in
                Button {
                    run(.type(path: node.queryPath, share: share))
                } label: {
                    Rectangle()
                        .fill(Theme.color(for: share.colorToken))
                        .frame(width: max(2, width * share.fraction), height: height)
                }
                .buttonStyle(.plain)
                .help("\(SchemaTypeVocabulary.fullName(for: share.typeName)) · \(share.percentText) · "
                      + "\(ShortCount.exact(Int64(share.count))) values — click to filter Documents by this type")
                .accessibilityLabel(
                    "\(SchemaTypeVocabulary.fullName(for: share.typeName)) \(share.percentText). "
                    + "Filter documents where \(node.queryPath) has this type"
                )
            }
        }
        .frame(width: width, height: height, alignment: .leading)
        .clipShape(RoundedRectangle(cornerRadius: 2, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
        )
    }
}

// MARK: - Value chip

/// A type-coloured sample-value chip (SCHEMA-2). Clicking it filters Documents by that value.
struct SchemaValueChip: View {

    let value: SchemaSampleValue
    let path: String
    var count: Int?
    let run: (SchemaQueryAction) -> Void
    let copy: (SchemaQueryAction) -> Void

    private var action: SchemaQueryAction? { .equals(path: path, value: value) }

    var body: some View {
        Button {
            if let action { run(action) }
        } label: {
            HStack(spacing: Theme.spacing4) {
                Text(value.display)
                    .font(Theme.mono(10.5))
                    .foregroundColor(Theme.color(for: value.colorToken))
                    .italic(value.colorToken == .null)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let count {
                    Text(ShortCount.exact(Int64(count)))
                        .font(Theme.mono(9.5))
                        .foregroundColor(Theme.textTertiary)
                }
            }
            .padding(.horizontal, Theme.spacing6)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusChip, style: .continuous)
                    .fill(Theme.chipBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusChip, style: .continuous)
                    .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
            )
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .help(action.map { "\($0.filterText) — click to filter Documents" } ?? value.exactDisplay)
        .accessibilityLabel("Sample value \(value.exactDisplay). Filter documents by this value")
        .contextMenu {
            if let action {
                Button("Query this value") { run(action) }
                Button("Copy filter") { copy(action) }
            }
        }
    }
}

// MARK: - Field row

/// One 24 px outline row: disclosure, mono field name, mixed-type flag, type bar, presence %.
struct SchemaFieldRow: View {

    let node: SchemaFieldNode
    let isExpanded: Bool
    let isSelected: Bool
    let toggle: () -> Void
    let select: () -> Void
    let run: (SchemaQueryAction) -> Void
    let copy: (SchemaQueryAction) -> Void

    private var indent: CGFloat { CGFloat(node.depth) * 12 + Theme.spacing8 }

    var body: some View {
        HStack(spacing: Theme.spacing6) {
            disclosure
            name
            if node.isMixedType { mixedTypeFlag }
            Spacer(minLength: Theme.spacing8)
            typeSummary
            SchemaTypeBar(node: node, width: 120, run: run)
            presence
        }
        .padding(.leading, indent)
        .padding(.trailing, Theme.spacing12)
        .frame(height: Theme.sidebarRowHeight)
        .background(rowBackground)
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .contextMenu { menu }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(node.accessibilityText)
        // NFR-2: selecting a field is what opens its detail panel, so the row is a control and
        // VoiceOver must announce the selected one.
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: Pieces

    @ViewBuilder
    private var disclosure: some View {
        if node.hasChildren {
            Button(action: toggle) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundColor(Theme.textTertiary)
                    .frame(width: 10, height: 10)
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "Collapse \(node.displayPath)" : "Expand \(node.displayPath)")
            .accessibilityLabel(isExpanded ? "Collapse \(node.displayPath)" : "Expand \(node.displayPath)")
        } else {
            Color.clear.frame(width: 10, height: 10)
        }
    }

    private var name: some View {
        Text(node.name)
            .font(Theme.mono(11.5, node.depth == 0 ? .medium : .regular))
            .foregroundColor(node.kind == .arrayElement ? Theme.textSecondary : Theme.textPrimary)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    private var mixedTypeFlag: some View {
        Image(systemName: "exclamationmark.triangle.fill")
            .font(.system(size: 8.5))
            .foregroundColor(Theme.warningDot)
            .help(node.mixedTypeWarning ?? "Mixed types")
            .accessibilityLabel(node.mixedTypeWarning ?? "Mixed types")
    }

    private var typeSummary: some View {
        Text(node.typeSummary)
            .font(Theme.mono(10))
            .foregroundColor(Theme.textTertiary)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(width: 96, alignment: .trailing)
            .help("Types sampled on \(node.displayPath): \(node.typeSummary)")
    }

    private var presence: some View {
        Text(node.trailingText)
            .font(Theme.mono(10.5))
            .foregroundColor(node.presenceFraction < 0.999 ? Theme.textSecondary : Theme.textTertiary)
            .frame(width: 54, alignment: .trailing)
            .help(presenceHelp)
    }

    private var presenceHelp: String {
        switch node.kind {
        case .field:
            return "Present in \(ShortCount.exact(Int64(node.valueCount))) of "
                + "\(ShortCount.exact(Int64(node.parentCount))) sampled parent documents"
        case .arrayElement:
            return "\(ShortCount.exact(Int64(node.valueCount))) elements across "
                + "\(ShortCount.exact(Int64(node.parentCount))) sampled arrays"
        }
    }

    @ViewBuilder
    private var rowBackground: some View {
        if isSelected {
            Theme.accentRowTint
        } else {
            Color.clear
        }
    }

    @ViewBuilder
    private var menu: some View {
        ForEach(SchemaQueryAction.actions(for: node)) { action in
            Button(action.title) { run(action) }
        }
        Divider()
        Button("Copy field path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(node.queryPath, forType: .string)
            ToastCenter.shared.success("Copied \(node.queryPath)")
        }
        if let first = SchemaQueryAction.actions(for: node).first {
            Button("Copy filter") { copy(first) }
        }
    }
}

// MARK: - Detail row

/// The expandable detail strip under the selected field: sample values, top values with counts
/// and the min–max range (SCHEMA-2 sample values, SCHEMA-3 ranges and low cardinality).
struct SchemaFieldDetail: View {

    let node: SchemaFieldNode
    let run: (SchemaQueryAction) -> Void
    let copy: (SchemaQueryAction) -> Void

    private var indent: CGFloat { CGFloat(node.depth) * 12 + Theme.spacing20 }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing8) {
            if let range = node.numericRange ?? node.dateRange {
                labelled(node.dateRange != nil && node.numericRange == nil ? "Date range" : "Range") {
                    HStack(spacing: Theme.spacing6) {
                        SchemaValueChip(value: range.minimum, path: node.queryPath, run: run, copy: copy)
                        Text("→")
                            .font(Theme.mono(10))
                            .foregroundColor(Theme.textTertiary)
                        SchemaValueChip(value: range.maximum, path: node.queryPath, run: run, copy: copy)
                    }
                }
            }

            if !node.topValues.isEmpty {
                labelled("Top values (\(node.topValues.count) distinct)") {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(node.topValues.prefix(8)) { entry in
                            topValueRow(entry)
                        }
                    }
                }
            } else if !node.sampleValues.isEmpty {
                labelled("Sample values") {
                    FlowRow(spacing: Theme.spacing4) {
                        ForEach(node.sampleValues) { value in
                            SchemaValueChip(value: value, path: node.queryPath, run: run, copy: copy)
                        }
                    }
                }
            }

            labelled("Query") {
                HStack(spacing: Theme.spacing6) {
                    ForEach(SchemaQueryAction.actions(for: node).prefix(4)) { action in
                        Button(shortTitle(action)) { run(action) }
                            .buttonStyle(.kalakiSecondary)
                            .help(action.help)
                    }
                }
            }

            if node.depthTruncated || node.childrenTruncated {
                Text(truncationNote)
                    .font(Theme.caption)
                    .foregroundColor(Theme.warningText)
            }
        }
        .padding(.leading, indent)
        .padding(.trailing, Theme.spacing12)
        .padding(.vertical, Theme.spacing8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.contentBackgroundAlt)
        .overlay(alignment: .top) { Rectangle().fill(Theme.borderHairline).frame(height: Theme.hairline) }
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.borderHairline).frame(height: Theme.hairline) }
    }

    private var truncationNote: String {
        node.depthTruncated
            ? "Nesting below this level was not walked (depth cap)."
            : "Some sibling fields or array elements were not walked (width cap)."
    }

    private func shortTitle(_ action: SchemaQueryAction) -> String {
        switch action.shape {
        case .exists: return "exists"
        case .missing: return "missing"
        case .type: return "$type: " + (action.filterText.contains("\"") ? typeAlias(action) : "?")
        case .equals: return "= value"
        }
    }

    private func typeAlias(_ action: SchemaQueryAction) -> String {
        guard let inner = action.filter[action.path] as? BSONDocument,
              let alias = inner["$type"] as? String else { return "?" }
        return alias
    }

    private func topValueRow(_ entry: SchemaValueCount) -> some View {
        HStack(spacing: Theme.spacing6) {
            SchemaValueChip(
                value: entry.value,
                path: node.queryPath,
                count: entry.count,
                run: run,
                copy: copy
            )
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Theme.borderHairline)
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Theme.color(for: entry.value.colorToken).opacity(0.55))
                        .frame(width: max(2, proxy.size.width * entry.fraction))
                }
            }
            .frame(width: 90, height: 6)
            Text(entry.percentText)
                .font(Theme.mono(9.5))
                .foregroundColor(Theme.textTertiary)
                .frame(width: 44, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.value.exactDisplay): \(ShortCount.exact(Int64(entry.count))) documents, \(entry.percentText)")
    }

    @ViewBuilder
    private func labelled<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: Theme.spacing8) {
            Text(title.uppercased())
                .font(Theme.sectionLabel)
                .foregroundColor(Theme.textTertiary)
                .frame(width: 128, alignment: .leading)
            content()
        }
    }
}

// MARK: - Flow layout

/// Minimal wrapping row used for value chips.
struct FlowRow: Layout {

    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 400
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if rowWidth > 0, rowWidth + spacing + size.width > maxWidth {
                totalHeight += rowHeight + spacing
                rowWidth = size.width
                rowHeight = size.height
            } else {
                rowWidth += rowWidth > 0 ? spacing + size.width : size.width
                rowHeight = max(rowHeight, size.height)
            }
        }
        return CGSize(width: maxWidth, height: totalHeight + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
