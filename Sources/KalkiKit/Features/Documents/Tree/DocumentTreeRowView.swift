import AppKit
import SwiftUI
import MongoKitten

/// One outline row: indent guides, chevron, field label, `{4}` / `[4]` badge and the value in its
/// BSON colour (VIEW-4, design 1b right inspector).
struct DocumentTreeRowView: View {

    @ObservedObject var model: DocumentsModel
    @ObservedObject var tree: DocumentTreeModel
    let node: TreeNode
    let isFocused: Bool
    let isSelected: Bool
    let onSelect: () -> Void

    /// Zebra striping needs to know whether this row is odd or even.
    var rowIndex: Int = 0

    /// Density-aware indent per nesting level, shared with the JSON view.
    @MainActor static var indentStep: CGFloat { Theme.documentIndentStep }
    /// Design 1b: 22 pt line height in the document inspector.
    static let rowHeight: CGFloat = 22
    /// Width reserved for the chevron column.
    static let chevronWidth: CGFloat = 12

    private var isExpanded: Bool { tree.isExpanded(node.id) }
    private var settings: DisplaySettings { model.displaySettings }

    var body: some View {
        HStack(spacing: 0) {
            if node.isRoot {
                // The document header is a heading, not a key/value pair — it spans the row.
                indentGuides
                chevron
                rootLabel
                Spacer(minLength: Theme.gapInline)
            } else {
                keyColumn
                valueColumn
                typeColumn
                // The three lanes sit together at the leading edge. Letting the value lane eat
                // the whole window instead would push the type badge a thousand points away from
                // the value it describes on a maximised window.
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, Theme.gutterTight)
        .frame(height: DocumentTreeRowView.rowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onSelect()
            tree.toggle(node)
        }
        .onTapGesture {
            onSelect()
        }
        .contextMenu { JSONTreeMenuContent(items: menuItems) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected || isFocused ? [.isButton, .isSelected] : .isButton)
    }

    // MARK: - Pieces

    private var indentGuides: some View {
        HStack(spacing: 0) {
            ForEach(0 ..< max(0, node.depth), id: \.self) { _ in
                Rectangle()
                    .fill(Theme.documentIndentGuide)
                    .frame(width: Theme.hairline)
                    .frame(width: DocumentTreeRowView.indentStep, alignment: .leading)
            }
        }
        .frame(height: DocumentTreeRowView.rowHeight)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var chevron: some View {
        if node.kind.isContainer {
            Button {
                onSelect()
                tree.toggle(node)
            } label: {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(Theme.uiFixed(9, .semibold))
                    .foregroundColor(Theme.textTertiary)
                    .frame(width: DocumentTreeRowView.chevronWidth, alignment: .leading)
            }
            .buttonStyle(.plain)
            .help(isExpanded ? "Collapse \(node.label)" : "Expand \(node.label)")
            .accessibilityLabel(isExpanded ? "Collapse \(node.label)" : "Expand \(node.label)")
        } else {
            Color.clear
                .frame(width: DocumentTreeRowView.chevronWidth, height: 1)
                .accessibilityHidden(true)
        }
    }

    /// The document header row: label only, spanning the row.
    private var rootLabel: some View {
        HStack(spacing: Theme.gapLabel) {
            Text(node.label)
                .font(Theme.dataFont())
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)

            if let badge = node.kind.badge {
                Text(badge)
                    .font(Theme.dataFont())
                    .foregroundColor(Theme.textTertiary)
            }
        }
    }

    // MARK: Columns
    //
    // Key, value and type each occupy a fixed lane so a column of values reads straight down the
    // page. Before this the three ran inline at whatever x the key happened to end at, which made
    // scanning "what is the status of every row" impossible — the thing an outline view of
    // documents exists to do.

    private var keyColumn: some View {
        HStack(spacing: 0) {
            indentGuides
            chevron
            Text(node.label + ":")
                .font(Theme.dataFont())
                .foregroundColor(Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: Theme.gapInline)
        }
        .frame(width: Theme.treeKeyColumnWidth, alignment: .leading)
        // A key truncated by the column still has to be readable somehow.
        .help(node.path.text)
    }

    @ViewBuilder
    private var valueColumn: some View {
        Group {
            if node.kind.isContainer {
                HStack(spacing: Theme.gapLabel) {
                    if let badge = node.kind.badge {
                        Text(badge)
                            .font(Theme.dataFont())
                            .foregroundColor(Theme.textTertiary)
                    }
                    Text(containerPreview)
                        .font(Theme.dataFont())
                        .foregroundColor(Theme.textQuaternary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            } else {
                Text(BSONBridge.display(node.value, settings: settings))
                    .font(Theme.dataFont())
                    .italic(BSONBridge.color(node.value).isItalic)
                    .foregroundColor(Theme.color(for: BSONBridge.color(node.value)))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .frame(width: Theme.treeValueColumnWidth, alignment: .leading)
    }

    /// Right-aligned so the badges form their own edge instead of floating after values of
    /// varying length.
    @ViewBuilder
    private var typeColumn: some View {
        if node.kind.isContainer {
            Color.clear
                .frame(width: Theme.treeTypeColumnWidth, height: 1)
                .accessibilityHidden(true)
        } else {
            Text(BSONBridge.typeName(node.value))
                .font(Theme.monoTiny)
                .foregroundColor(Theme.textQuaternary)
                .lineLimit(1)
                .frame(width: Theme.treeTypeColumnWidth, alignment: .trailing)
        }
    }

    /// `{sku, qty, price}` — design 1b's preview beside a collapsed child object.
    private var containerPreview: String {
        guard !isExpanded, let document = node.value as? Document, !document.isArray else { return "" }
        let keys = Array(document.keys.prefix(3))
        guard !keys.isEmpty else { return "" }
        let suffix = document.count > keys.count ? ", …" : ""
        return "{" + keys.joined(separator: ", ") + suffix + "}"
    }

    @ViewBuilder
    private var background: some View {
        if isFocused {
            RoundedRectangle(cornerRadius: Theme.radiusBadge, style: .continuous)
                .fill(Theme.accentRowTint)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusBadge, style: .continuous)
                        .strokeBorder(Theme.accentRowBorder, lineWidth: Theme.hairline)
                )
        } else if isSelected {
            Theme.accentRowTint
        } else if rowIndex.isMultiple(of: 2) {
            // Zebra striping: with key, value and type now in separate lanes there is real
            // horizontal distance between them, and a tint is what keeps the eye on one row
            // while crossing it.
            Theme.treeRowStripe
        } else {
            Color.clear
        }
    }

    // MARK: - Menu (CTX-5)

    private var menuItems: [JSONTreeMenuItem] {
        guard let document = tree.document(for: node, in: model) else { return [] }
        return JSONTreeMenu.nodeItems(
            model: model,
            document: document,
            value: node.value,
            path: node.path
        )
    }

    // MARK: - Accessibility

    private var accessibilityText: String {
        if node.isRoot { return "Document, \(node.label)" }
        if let badge = node.kind.badge {
            return "\(node.path.text), \(badge), \(isExpanded ? "expanded" : "collapsed")"
        }
        return "\(node.path.text), \(BSONBridge.display(node.value, settings: settings))"
    }
}
