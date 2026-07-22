import AppKit
import SwiftUI

// MARK: - Metrics

/// Layout constants for the document-editing surfaces.
///
/// Colours and fonts stay in `Theme`; these are the sizes the design language implies for a
/// sheet built on the 2d card (11 pt radius, 18 pt gutters) around a mono editor.
enum DocumentEditMetrics {

    /// Sheet body width — the connection sheet's 660 pt, so both sheets read as one family.
    static let sheetWidth: CGFloat = 660

    /// Editor height inside the insert/edit sheets.
    static let editorHeight: CGFloat = 300

    /// Editor height inside the bulk sheets, which carry a filter echo above it.
    static let bulkEditorHeight: CGFloat = 168

    static let gutter: CGFloat = 18

    /// STATE-10 accent-tint fade for a newly inserted or updated row.
    static let flashSeconds: TimeInterval = 1.5

    /// Debounce before the bulk sheets ask the server how many documents match.
    static let matchCountDebounceSeconds: TimeInterval = 0.35

    /// Above this live match count, Delete Many… demands the collection name be typed (CRUD-5).
    static let typeToConfirmThreshold: Int64 = 10_000

    /// Width of the inline cell editor when the focused column is unusually narrow.
    static let inlineEditorMinimumWidth: CGFloat = 180
    static let inlineEditorMaximumWidth: CGFloat = 520
}

// MARK: - Multi-line mono editor

/// `NSTextView` for a whole BSON literal.
///
/// The query bar's ``QueryEditorView`` is a *one-line* field: Return runs the query. A document
/// editor needs the opposite — Return inserts a newline, ⌘S saves — so this is a second
/// representable over the same ``QueryEditorStyle`` and the same
/// ``QuerySyntaxHighlighter``. Sharing the style table is what keeps a value the same colour in
/// the bar, the JSON view and this editor.
final class KalakiBSONTextView: NSTextView {}

/// Mono, syntax-coloured, multi-line editor over relaxed BSON text (CRUD-1/2/5).
struct BSONEditorView: NSViewRepresentable {

    @Binding var text: String
    /// Requested caret position in 0-based characters; cleared once applied.
    var caret: Binding<Int?>?
    var isEditable: Bool = true
    var accessibilityLabel: String
    var style: QueryEditorStyle
    /// Esc — the sheets route this to their own close guard.
    var onEscape: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = KalakiBSONTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: Theme.spacing10, height: Theme.spacing8)
        textView.font = style.font
        textView.insertionPointColor = style.insertionPointColor
        textView.selectedTextAttributes = [.backgroundColor: style.selectionColor]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.setAccessibilityLabel(accessibilityLabel)
        textView.string = text
        context.coordinator.applyHighlight(to: textView, style: style)

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? KalakiBSONTextView else { return }
        context.coordinator.parent = self
        context.coordinator.isApplyingModelChange = true
        defer { context.coordinator.isApplyingModelChange = false }

        if textView.string != text {
            let selected = textView.selectedRange()
            textView.string = text
            let length = (text as NSString).length
            textView.setSelectedRange(NSRange(location: min(selected.location, length), length: 0))
        }
        textView.isEditable = isEditable
        textView.isSelectable = true
        textView.font = style.font
        textView.setAccessibilityLabel(accessibilityLabel)
        context.coordinator.applyHighlight(to: textView, style: style)

        if let caret, let position = caret.wrappedValue {
            let offset = QuerySyntaxHighlighter.utf16Offset(ofCharacter: position, in: text)
            let length = (text as NSString).length
            let location = min(offset, length)
            textView.window?.makeFirstResponder(textView)
            textView.setSelectedRange(NSRange(location: location, length: min(1, length - location)))
            textView.scrollRangeToVisible(NSRange(location: location, length: 0))
            DispatchQueue.main.async { caret.wrappedValue = nil }
        }
    }

    // MARK: Coordinator

    final class Coordinator: NSObject, NSTextViewDelegate {

        var parent: BSONEditorView
        var isApplyingModelChange = false

        init(_ parent: BSONEditorView) { self.parent = parent }

        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onEscape()
                return true
            }
            return false
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingModelChange,
                  let textView = notification.object as? KalakiBSONTextView else { return }
            parent.text = textView.string
            applyHighlight(to: textView, style: parent.style)
        }

        /// Repaints every token. A document editor holds far more text than the query bar, so the
        /// highlighter runs over the visible string only when it is short enough to stay
        /// imperceptible; beyond that the text is painted in the default colour rather than
        /// dropping frames on every keystroke (VIEW-6's "a 5 MB document must not freeze the UI"
        /// applies to editing it too).
        func applyHighlight(to textView: NSTextView, style: QueryEditorStyle) {
            guard let storage = textView.textStorage else { return }
            let text = textView.string
            let full = NSRange(location: 0, length: (text as NSString).length)
            storage.beginEditing()
            storage.setAttributes([.font: style.font, .foregroundColor: style.defaultColor], range: full)
            if full.length <= BSONEditorView.highlightCharacterLimit {
                for token in QuerySyntaxHighlighter.tokens(in: text) {
                    guard let range = QuerySyntaxHighlighter.nsRange(for: token.range, in: text),
                          NSMaxRange(range) <= full.length,
                          let color = style.colors[token.kind] else { continue }
                    storage.addAttribute(.foregroundColor, value: color, range: range)
                }
            }
            storage.endEditing()
            textView.typingAttributes = [.font: style.font, .foregroundColor: style.defaultColor]
        }
    }

    /// Above this many characters the editor stops re-colouring on every keystroke.
    static let highlightCharacterLimit = 40_000
}

// MARK: - Framed editor

/// The bordered white box the editor sits in, with the same static-rendering fallback the query
/// bar uses (`ImageRenderer` rasterises an AppKit editor as a hazard bar).
struct BSONEditorBox: View {

    @Binding var text: String
    var caret: Binding<Int?>?
    var accessibilityLabel: String
    var isEditable: Bool = true
    var isInvalid: Bool = false
    var height: CGFloat = DocumentEditMetrics.editorHeight
    var onEscape: () -> Void = {}

    @Environment(\.documentsStaticRendering) private var staticRendering

    var body: some View {
        Group {
            if staticRendering {
                ScrollViewReaderFreeText(text: text)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, Theme.spacing10)
                    .padding(.vertical, Theme.spacing8)
            } else {
                BSONEditorView(
                    text: $text,
                    caret: caret,
                    isEditable: isEditable,
                    accessibilityLabel: accessibilityLabel,
                    style: .current(),
                    onEscape: onEscape
                )
            }
        }
        // Top-aligned and clipped: the static fallback lays the whole document out at its
        // intrinsic height, which for a long document is taller than the box it belongs in.
        .frame(height: height, alignment: .top)
        .clipped()
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .fill(isEditable ? Theme.contentBackground : Theme.tabStripBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .strokeBorder(isInvalid ? Theme.errorBorder : Theme.inputBorder, lineWidth: Theme.hairline)
        )
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Snapshot stand-in for the AppKit editor: the same tokens, painted as an `AttributedString`.
private struct ScrollViewReaderFreeText: View {

    let text: String

    var body: some View {
        Text(QueryEditorField.highlighted(text))
            .font(Theme.monoField)
            .lineSpacing(2)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

// MARK: - Parse status line

/// The live status line under an editor (CRUD-1): green tick when the text parses, burnt-orange
/// message with a clickable character position when it does not.
struct BSONParseStatusLine: View {

    let status: BSONParseStatus
    /// Moves the editor caret to the reported position.
    var focusPosition: ((Int) -> Void)?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.spacing6) {
            Image(systemName: status.isValid ? "checkmark.circle" : "exclamationmark.triangle")
                .font(Theme.caption)
                .foregroundColor(status.isValid ? Theme.successText : Theme.errorText)
                .accessibilityHidden(true)

            Text(status.message)
                .font(Theme.caption)
                .foregroundColor(status.isValid ? Theme.successText : Theme.errorText)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            if let position = status.position, let focusPosition {
                Button("Go to character \(position + 1)") { focusPosition(position) }
                    .buttonStyle(.kalakiQuiet(tone: Theme.errorText))
                    .help("Move the caret to the character the parser stopped at")
            }

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(status.isValid ? "Valid: \(status.message)" : "Invalid: \(status.message)")
    }
}

// MARK: - Locked `_id` line

/// The immutable `_id` line shown above the edit sheet's editor (CRUD-2).
///
/// `_id` is not editable in MongoDB, so it is lifted out of the editable text entirely and
/// rendered here — locked, mono, BSON-coloured, with a padlock and a truthful tooltip.
struct LockedIdentifierLine: View {

    let text: String
    let typeName: String

    var body: some View {
        HStack(spacing: Theme.spacing8) {
            Image(systemName: "lock.fill")
                .font(Theme.monoTiny)
                .foregroundColor(Theme.textTertiary)
                .accessibilityHidden(true)

            Text("_id")
                .font(Theme.monoField)
                .foregroundColor(Theme.textPrimarySoft)

            Text(typeName)
                .font(Theme.monoTiny)
                .foregroundColor(Theme.textQuaternary)

            Text(text)
                .font(Theme.monoField)
                .foregroundColor(Theme.bsonObjectID)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.spacing10)
        .frame(height: Theme.dataRowHeight)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .fill(Theme.tabStripBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
        )
        .help("_id identifies the document and cannot be changed. Clone the document to give it a new _id.")
        .accessibilityLabel("Identifier, locked: \(text)")
    }
}
