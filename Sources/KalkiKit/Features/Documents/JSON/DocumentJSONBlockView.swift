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
        .padding(.vertical, Theme.gapInline)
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
        HStack(spacing: Theme.gapInline) {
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

            Spacer(minLength: Theme.gapInline)

            Text(block.byteText)
                .font(Theme.monoTiny)
                .foregroundColor(Theme.textQuaternary)
        }
        .padding(.horizontal, Theme.gutterTight)
        .frame(height: Theme.headerRowHeight)
    }

    // MARK: - Body

    @ViewBuilder
    private var bodyLines: some View {
        let ranges = json.foldRanges(for: block.key)
        let lines = ForEach(json.visibleLines(for: block.key)) { line in
            JSONLineView(
                line: line,
                highlights: json.highlights(key: block.key, lineID: line.id),
                foldsTo: ranges[line.id],
                isFolded: json.isLineCollapsed(key: block.key, lineID: line.id),
                toggleFold: { json.toggleLineCollapse(key: block.key, lineID: line.id) }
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
        .padding(.trailing, Theme.gutterTight)
    }

    // MARK: - Footer (VIEW-6 gate)

    @ViewBuilder
    private var footer: some View {
        if json.isRendering(block.key) {
            HStack(spacing: Theme.gapInline) {
                ProgressView()
                    .controlSize(.small)
                Text("Rendering \(block.byteText)…")
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondary)
            }
            .padding(.horizontal, Theme.gutterTight)
            .padding(.top, Theme.gapInline)
        } else if json.isGated(block.key) {
            HStack(spacing: Theme.gapInline) {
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
            .padding(.horizontal, Theme.gutterTight)
            .padding(.top, Theme.gapInline)
        }
    }
}

/// Scroll identity of a line inside the results scroll view — what the find bar jumps to.
struct DocumentJSONScrollID: Hashable {
    let key: DocumentKey
    let lineID: Int
}

// MARK: - Line

/// One logical line of JSON: line number, fold chevron, indent guides, then the coloured text.
///
/// The gutter and the guides are deliberately outside the `.textSelection(.enabled)` region that
/// wraps only the text column — otherwise selecting a block of JSON to copy would pick up the line
/// numbers too, and paste something that is no longer valid JSON.
struct JSONLineView: View {

    let line: JSONLine
    let highlights: [DocumentFindHighlight]
    /// Closing line id when this line opens a foldable block, `nil` when it does not.
    var foldsTo: Int?
    var isFolded: Bool = false
    var toggleFold: () -> Void = {}

    /// Density-aware indent per nesting level.
    @MainActor static var indentStep: CGFloat { Theme.documentIndentStep }
    /// Density-aware line height.
    @MainActor static var lineHeight: CGFloat { Theme.jsonLineHeight }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            gutter
            foldColumn
            textColumn
                .padding(.leading, CGFloat(line.indent) * Self.indentStep)
                .overlay(alignment: .leading) { indentGuides }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }

    // MARK: Gutter

    private var gutter: some View {
        Text(String(line.id + 1))
            .font(Theme.monoTiny)
            .foregroundColor(Theme.textQuaternary)
            .lineLimit(1)
            .frame(width: Theme.jsonGutterWidth, alignment: .trailing)
            .padding(.trailing, Theme.gapInline)
            .frame(minHeight: Self.lineHeight, alignment: .top)
            .background(Theme.jsonGutterBackground)
            .textSelection(.disabled)
    }

    @ViewBuilder
    private var foldColumn: some View {
        if foldsTo != nil {
            Button(action: toggleFold) {
                Image(systemName: isFolded ? "chevron.right" : "chevron.down")
                    .font(Theme.uiFixed(8, .semibold))
                    .foregroundColor(Theme.textTertiary)
                    .frame(width: Theme.jsonFoldColumnWidth, height: Self.lineHeight)
            }
            .buttonStyle(.plain)
            .help(isFolded ? "Expand this block" : "Collapse this block")
            .accessibilityLabel(isFolded ? "Expand block on line \(line.id + 1)" : "Collapse block on line \(line.id + 1)")
        } else {
            Color.clear.frame(width: Theme.jsonFoldColumnWidth, height: Self.lineHeight)
        }
    }

    // MARK: Text

    private var textColumn: some View {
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
                .frame(minHeight: Self.lineHeight, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            if isFolded {
                Text("…")
                    .font(Theme.dataFont())
                    .foregroundColor(Theme.textQuaternary)
                    .frame(minHeight: Self.lineHeight, alignment: .leading)
                    .textSelection(.disabled)
                    .accessibilityHidden(true)
            }
        }
        .textSelection(.enabled)
    }

    /// One rule per nesting level, drawn behind the text rather than between characters so it
    /// costs nothing in layout and cannot push the document sideways.
    @ViewBuilder
    private var indentGuides: some View {
        if line.indent > 0 {
            HStack(spacing: 0) {
                ForEach(0 ..< line.indent, id: \.self) { _ in
                    Rectangle()
                        .fill(Theme.documentIndentGuide)
                        .frame(width: Theme.hairline)
                        .frame(width: Self.indentStep, alignment: .leading)
                }
            }
            .frame(maxHeight: .infinity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private var accessibilityText: String {
        let folded = isFolded ? ", collapsed" : ""
        return "Line \(line.id + 1). \(line.text)\(folded)"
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
