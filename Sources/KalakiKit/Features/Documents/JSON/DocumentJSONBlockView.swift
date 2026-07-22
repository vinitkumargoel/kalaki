import AppKit
import SwiftUI

/// One document rendered as syntax-coloured extended JSON, with a header that collapses it and a
/// VIEW-6 gate in front of documents too large to draw whole (VIEW-3).
struct DocumentJSONBlockView: View {

    @ObservedObject var model: DocumentsModel
    @ObservedObject var json: DocumentJSONModel
    let block: JSONBlock

    /// See `EnvironmentValues.documentsStaticRendering` — lazy stacks rasterise empty.
    @Environment(\.documentsStaticRendering) private var staticRendering

    private var isSelected: Bool { model.selection.contains(block.key) }
    private var isCollapsed: Bool { json.isCollapsed(block.key) }
    private var rendered: RenderedJSON { json.lines(for: block.key) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if !isCollapsed {
                bodyLines
                footer
            }
        }
        .padding(.vertical, Theme.spacing6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isSelected ? Theme.accentRowTint : Color.clear)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Theme.borderHairline)
                .frame(height: Theme.hairline)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.selection = [block.key] }
        .contextMenu {
            JSONTreeMenuContent(items: JSONTreeMenu.documentItems(model: model, document: block.document))
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Document \(block.ordinal), \(block.summary)")
        // NFR-2: selecting a block is what enables ⌘E / ⌫ / the CTX-2 menu, so VoiceOver must
        // say whether this one is the selected block.
        .accessibilityAddTraits(
            model.selection.contains(block.key) ? [.isButton, .isSelected] : .isButton
        )
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: Theme.spacing8) {
            Button {
                json.toggleCollapse(
                    block.key,
                    all: NSEvent.modifierFlags.contains(.command)
                )
            } label: {
                Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                    .font(Theme.uiFixed(9, .semibold))
                    .foregroundColor(Theme.textTertiary)
                    .frame(width: 12, alignment: .center)
            }
            .buttonStyle(.plain)
            .help(
                isCollapsed
                    ? "Expand this document (⌘-click to expand all)"
                    : "Collapse this document (⌘-click to collapse all)"
            )
            .accessibilityLabel(isCollapsed ? "Expand document \(block.ordinal)" : "Collapse document \(block.ordinal)")

            Text(String(block.ordinal))
                .font(Theme.monoTiny)
                .foregroundColor(Theme.textQuaternary)
                .frame(minWidth: 18, alignment: .trailing)

            Text(block.summary)
                .font(Theme.monoSmall)
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: Theme.spacing8)

            Text(block.byteText)
                .font(Theme.monoTiny)
                .foregroundColor(Theme.textQuaternary)
        }
        .padding(.horizontal, Theme.spacing12)
        .frame(height: Theme.headerRowHeight)
    }

    // MARK: - Body

    @ViewBuilder
    private var bodyLines: some View {
        let lines = ForEach(rendered.lines) { line in
            JSONLineView(
                line: line,
                highlights: json.highlights(key: block.key, lineID: line.id)
            )
            .id(DocumentJSONScrollID(key: block.key, lineID: line.id))
        }
        Group {
            if staticRendering {
                VStack(alignment: .leading, spacing: 0) { lines }
            } else {
                LazyVStack(alignment: .leading, spacing: 0) { lines }
            }
        }
        .padding(.horizontal, Theme.spacing12)
        .textSelection(.enabled)
    }

    // MARK: - Footer (VIEW-6 gate)

    @ViewBuilder
    private var footer: some View {
        if json.isRendering(block.key) {
            HStack(spacing: Theme.spacing8) {
                ProgressView()
                    .controlSize(.small)
                Text("Rendering \(block.byteText)…")
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondary)
            }
            .padding(.horizontal, Theme.spacing12)
            .padding(.top, Theme.spacing6)
        } else if json.isGated(block.key) {
            HStack(spacing: Theme.spacing8) {
                SecondaryButton(
                    "Show full document (\(block.byteText))",
                    help: "Render all \(block.byteText) of this document. Large documents render in the background."
                ) {
                    json.showFullDocument(block)
                }
                Text("Showing the first \(GroupedCount.text(rendered.characterCount)) characters")
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.spacing12)
            .padding(.top, Theme.spacing6)
        }
    }
}

/// Scroll identity of a line inside the results scroll view — what the find bar jumps to.
struct DocumentJSONScrollID: Hashable {
    let key: DocumentKey
    let lineID: Int
}

// MARK: - Line

/// One logical line of JSON, drawn as one `Text` per display segment.
struct JSONLineView: View {

    let line: JSONLine
    let highlights: [DocumentFindHighlight]

    /// Design 1b's document inspector: 14 pt per nesting level.
    static let indentStep: CGFloat = 14
    /// Design 1b's document inspector: 22 pt line height.
    static let lineHeight: CGFloat = 22

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(line.segments) { segment in
                Text(
                    JSONTextPainter.attributed(
                        segment: segment,
                        highlights: highlights,
                        font: Theme.dataFont()
                    )
                )
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: JSONLineView.lineHeight, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, CGFloat(line.indent) * JSONLineView.indentStep)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(line.text)
    }
}

// MARK: - Context menu

/// Renders a CTX-5 item list as real menu content. Disabled items keep their truthful tooltip.
struct JSONTreeMenuContent: View {

    let items: [JSONTreeMenuItem]

    var body: some View {
        ForEach(items) { item in
            switch item.kind {
            case .separator:
                Divider()
            case .action, .destructive:
                Button(item.title) { item.run() }
                    .disabled(!item.isEnabled)
                    .help(item.disabledReason ?? item.title)
            }
        }
    }
}
