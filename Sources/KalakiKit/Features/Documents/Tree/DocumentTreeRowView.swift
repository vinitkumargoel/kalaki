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

    /// Design 1b: 14 pt per nesting level.
    static let indentStep: CGFloat = 14
    /// Design 1b: 22 pt line height in the document inspector.
    static let rowHeight: CGFloat = 22
    /// Width reserved for the chevron column.
    static let chevronWidth: CGFloat = 12

    private var isExpanded: Bool { tree.isExpanded(node.id) }
    private var settings: DisplaySettings { model.displaySettings }

    var body: some View {
        HStack(spacing: 0) {
            indentGuides
            chevron
            label
            Spacer(minLength: Theme.spacing8)
        }
        .padding(.horizontal, Theme.spacing12)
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
                    .fill(Theme.borderHairline)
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

    private var label: some View {
        HStack(spacing: Theme.spacing6) {
            Text(node.isRoot ? node.label : node.label + ":")
                .font(Theme.dataFont())
                .foregroundColor(node.isRoot ? Theme.textSecondary : Theme.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)

            if let badge = node.kind.badge {
                Text(badge)
                    .font(Theme.dataFont())
                    .foregroundColor(Theme.textTertiary)
            }

            if !node.isRoot {
                if node.kind.isContainer {
                    Text(containerPreview)
                        .font(Theme.dataFont())
                        .foregroundColor(Theme.textQuaternary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text(BSONBridge.display(node.value, settings: settings))
                        .font(Theme.dataFont())
                        .italic(BSONBridge.color(node.value).isItalic)
                        .foregroundColor(Theme.color(for: BSONBridge.color(node.value)))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text(BSONBridge.typeName(node.value))
                        .font(Theme.monoTiny)
                        .foregroundColor(Theme.textQuaternary)
                }
            }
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
