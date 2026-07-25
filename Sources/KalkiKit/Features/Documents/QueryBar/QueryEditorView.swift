import AppKit
import SwiftUI

// MARK: - Style

/// Resolved AppKit paint for the query editor.
///
/// Built on the main actor from `Theme` tokens and handed to the `NSTextView` as plain values,
/// so the AppKit layer never reaches back into the theme (and no colour or font literal appears
/// outside `UI/Theme.swift`).
struct QueryEditorStyle {

    let font: NSFont
    let defaultColor: NSColor
    let insertionPointColor: NSColor
    let selectionColor: NSColor
    let colors: [QuerySyntaxHighlighter.TokenKind: NSColor]

    /// The one token → colour table. The AppKit editor and the snapshot label both read it, so
    /// a rendered image can never disagree with the live editor about what a token looks like.
    @MainActor
    static let tokenColors: [QuerySyntaxHighlighter.TokenKind: Color] = [
        .punctuation: Theme.textSecondary,
        .fieldName: Theme.textPrimarySoft,
        .operatorName: Theme.bsonObjectID,
        .string: Theme.bsonString,
        .number: Theme.bsonNumber,
        .boolean: Theme.bsonBoolean,
        .null: Theme.bsonNull,
        .helper: Theme.bsonDate,
        .regex: Theme.bsonString,
        .unknown: Theme.textPrimarySoft,
    ]

    @MainActor
    static func current() -> QueryEditorStyle {
        let size = ThemeSettings.dataFontSize
        let font: NSFont
        if let name = ThemeSettings.dataFontName, !name.isEmpty, let custom = NSFont(name: name, size: size) {
            font = custom
        } else {
            font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
        }
        return QueryEditorStyle(
            font: font,
            defaultColor: NSColor(Theme.textPrimarySoft),
            insertionPointColor: NSColor(Theme.textPrimary),
            selectionColor: NSColor(Theme.accentTint),
            colors: tokenColors.mapValues { NSColor($0) }
        )
    }
}

// MARK: - Static rendering seam

private struct DocumentsStaticRenderingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// `true` only inside the snapshot harness. `ImageRenderer` cannot rasterise AppKit-backed
    /// editors — they come out as a yellow hazard bar — so every query field paints its text as
    /// a coloured label instead. The running app never sets this.
    var documentsStaticRendering: Bool {
        get { self[DocumentsStaticRenderingKey.self] }
        set { self[DocumentsStaticRenderingKey.self] = newValue }
    }
}

// MARK: - Text view

/// `NSTextView` tuned for BSON literals.
///
/// SwiftUI's `TextField` cannot give QRY-1 what it needs: per-token colouring, a caret Kalki can
/// move to a parse position, and a Return key that runs the query instead of inserting a
/// newline. Smart quotes and dash substitution are off — macOS would otherwise turn a typed `"`
/// into `”` and make every filter unparseable.
final class KalkiQueryTextView: NSTextView {}

// MARK: - Representable

/// Mono editor with live BSON-aware highlighting (QRY-1).
struct QueryEditorView: NSViewRepresentable {

    @Binding var text: String
    /// Requested caret position in 0-based characters; cleared once applied (QRY-3).
    var caret: Binding<Int?>?
    var isEnabled: Bool = true
    var accessibilityLabel: String
    var style: QueryEditorStyle
    /// Completion vocabulary and field sources (QRY-5). `nil` switches assistance off entirely.
    var assist: AssistContext?
    var onSubmit: () -> Void = {}
    var onEscape: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = KalkiQueryTextView()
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
        textView.textContainerInset = NSSize(width: Theme.gapInline, height: Theme.step1)
        textView.font = style.font
        textView.insertionPointColor = style.insertionPointColor
        textView.selectedTextAttributes = [.backgroundColor: style.selectionColor]
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = true
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = false
        textView.textContainer?.containerSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.setAccessibilityLabel(accessibilityLabel)
        textView.string = text
        context.coordinator.applyHighlight(to: textView, style: style)
        context.coordinator.completion.attach(to: textView)

        let scroll = NSScrollView()
        scroll.documentView = textView
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.verticalScrollElasticity = .none
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let textView = scroll.documentView as? KalkiQueryTextView else { return }
        context.coordinator.parent = self
        context.coordinator.isApplyingModelChange = true
        defer { context.coordinator.isApplyingModelChange = false }

        if textView.string != text {
            let selected = textView.selectedRange()
            textView.string = text
            let length = (text as NSString).length
            textView.setSelectedRange(NSRange(location: min(selected.location, length), length: 0))
        }
        textView.isEditable = isEnabled
        textView.isSelectable = true
        textView.font = style.font
        textView.setAccessibilityLabel(accessibilityLabel)
        context.coordinator.applyHighlight(to: textView, style: style)
        context.coordinator.completion.update(
            context: assist ?? AssistContext(dialect: .findFilter, isEnabled: false)
        )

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

        var parent: QueryEditorView
        /// Guards against echoing a programmatic change back into the binding.
        var isApplyingModelChange = false
        /// QRY-5 completion for this editor.
        let completion = CompletionController()

        init(_ parent: QueryEditorView) { self.parent = parent }

        /// Return runs the query instead of inserting a newline; Esc cancels a running one.
        ///
        /// The completion panel is consulted first: while it is up, ↑↓ move its selection and
        /// ⇥/↩ accept. It returns `false` whenever it is closed, so with no panel this behaves
        /// exactly as it always has.
        func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if completion.handle(commandSelector) { return true }

            switch commandSelector {
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                parent.onEscape()
                return true
            default:
                return false
            }
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingModelChange,
                  let textView = notification.object as? KalkiQueryTextView else { return }
            parent.text = textView.string
            let lex = applyHighlight(to: textView, style: parent.style)
            completion.refresh(lex: lex)
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            // Moving the caret away from the word being completed makes the list stale.
            guard !isApplyingModelChange, completion.isVisible else { return }
            completion.refresh()
        }

        /// Repaints every token. Cheap: a filter is a handful of characters and the lexer is a
        /// single pass, so this runs comfortably inside a keystroke.
        ///
        /// Returns the whole lexing pass so the completion controller can resolve the caret
        /// against it rather than splitting and lexing the string a second time per keystroke.
        @discardableResult
        func applyHighlight(
            to textView: NSTextView,
            style: QueryEditorStyle
        ) -> QuerySyntaxHighlighter.Lex {
            guard let storage = textView.textStorage else { return .empty }
            let text = textView.string
            let full = NSRange(location: 0, length: (text as NSString).length)
            let lex = QuerySyntaxHighlighter.lex(text)
            storage.beginEditing()
            storage.setAttributes([.font: style.font, .foregroundColor: style.defaultColor], range: full)
            for token in lex.tokens {
                guard let range = QuerySyntaxHighlighter.nsRange(for: token.range, in: text),
                      NSMaxRange(range) <= full.length,
                      let color = style.colors[token.kind] else { continue }
                storage.addAttribute(.foregroundColor, value: color, range: range)
            }
            storage.endEditing()
            textView.typingAttributes = [.font: style.font, .foregroundColor: style.defaultColor]
            return lex
        }
    }
}

// MARK: - Field wrapper

/// The bordered white field the editor sits in, with a mono placeholder when it is empty.
struct QueryEditorField: View {

    @Binding var text: String
    var caret: Binding<Int?>?
    var placeholder: String
    var accessibilityLabel: String
    var isEnabled: Bool = true
    var isInvalid: Bool = false
    var height: CGFloat = 26
    /// QRY-5 assistance. `nil` leaves the editor exactly as it was before completion existed.
    var assist: AssistContext?
    var onSubmit: () -> Void = {}
    var onEscape: () -> Void = {}

    @Environment(\.documentsStaticRendering) private var staticRendering

    var body: some View {
        ZStack(alignment: .leading) {
            // All three leading insets below — placeholder, static twin and the live NSTextView's
            // `textContainerInset` — must be the same number, or the text jumps sideways when you
            // start typing and the snapshot stops showing what the app draws. visual.html §3 sets
            // it: `.qinput{padding:0 var(--s2)}`, i.e. `gapInline`.
            if text.isEmpty {
                Text(placeholder)
                    .font(Theme.monoField)
                    .foregroundColor(Theme.textTertiary)
                    .padding(.leading, Theme.gapInline)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            if staticRendering {
                Text(QueryEditorField.highlighted(text))
                    .font(Theme.monoField)
                    .lineLimit(1)
                    .padding(.leading, Theme.gapInline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel(accessibilityLabel)
            } else {
                QueryEditorView(
                    text: $text,
                    caret: caret,
                    isEnabled: isEnabled,
                    accessibilityLabel: accessibilityLabel,
                    style: .current(),
                    assist: assist,
                    onSubmit: onSubmit,
                    onEscape: onEscape
                )
            }
        }
        .frame(height: height)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .fill(isEnabled ? Theme.contentBackground : Theme.tabStripBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                .strokeBorder(isInvalid ? Theme.errorBorder : Theme.inputBorder, lineWidth: Theme.hairline)
        )
        .accessibilityLabel(accessibilityLabel)
    }

    /// The same tokens the `NSTextView` paints, as an `AttributedString` a snapshot can render.
    @MainActor
    static func highlighted(_ text: String) -> AttributedString {
        let characters = Array(text)
        let fallback = Theme.textPrimarySoft
        var result = AttributedString()

        func append(_ slice: ArraySlice<Character>, _ color: Color) {
            guard !slice.isEmpty else { return }
            var piece = AttributedString(String(slice))
            piece.foregroundColor = color
            result += piece
        }

        var cursor = 0
        for token in QuerySyntaxHighlighter.tokens(in: text) {
            append(characters[cursor ..< token.range.lowerBound], fallback)
            append(characters[token.range], QueryEditorStyle.tokenColors[token.kind] ?? fallback)
            cursor = token.range.upperBound
        }
        append(characters[cursor...], fallback)
        return result
    }
}

#Preview("Query editor") {
    QueryEditorFieldPreview()
}

private struct QueryEditorFieldPreview: View {
    @State private var text = "{ status: \"pending\", total: { $gt: 100 }, placedAt: { $gte: ISODate(\"2024-01-01\") } }"
    @State private var caret: Int?

    var body: some View {
        QueryEditorField(
            text: $text,
            caret: $caret,
            placeholder: "{ }",
            accessibilityLabel: "Filter"
        )
        .padding(12)
        .frame(width: 620)
        .background(Theme.contentBackground)
    }
}
