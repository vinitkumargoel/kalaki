import AppKit
import SwiftUI

// MARK: - Context handed in from SwiftUI

/// What an editor needs to supply for assistance to work (QRY-5).
///
/// Assembled in the SwiftUI layer, where `SettingsStore` and the caches live, and passed down as
/// plain values — the AppKit layer never reaches back up, the same discipline ``QueryEditorStyle``
/// follows for colours.
struct AssistContext {

    let dialect: QueryDialect
    let sources: CompletionSources
    /// SET: `Settings ▸ Query ▸ Autocomplete`.
    let isEnabled: Bool
    /// Runs a `$sample` to fill in field names. `nil` when the editor has no collection behind it.
    let sample: (() -> Void)?

    init(
        dialect: QueryDialect,
        sources: CompletionSources? = nil,
        isEnabled: Bool = true,
        sample: (() -> Void)? = nil
    ) {
        self.dialect = dialect
        self.sources = sources ?? .empty(dialect: dialect)
        self.isEnabled = isEnabled
        self.sample = sample
    }
}

// MARK: - Panel

/// The floating list under the caret.
///
/// A borderless non-activating panel rather than a SwiftUI `.popover`: a popover takes first
/// responder, and an autocomplete that stops you typing is worse than no autocomplete. This never
/// becomes key, so every keystroke continues to land in the editor.
final class CompletionPanel: NSPanel {

    init() {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Theme.completionPanelWidth, height: 10),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: true
        )
        isFloatingPanel = true
        level = .popUpMenu
        backgroundColor = .clear
        isOpaque = false
        // SwiftUI draws the card's own shadow, so AppKit must not draw a second one.
        hasShadow = false
        hidesOnDeactivate = true
        isMovable = false
        collectionBehavior = [.transient, .fullScreenAuxiliary]
    }

    /// Never key, never main: the editor keeps focus the whole time the panel is up.
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Controller

/// Drives completion for one text view (QRY-5).
///
/// Owned by the editor's `Coordinator`, so its lifetime matches the text view's.
@MainActor
final class CompletionController: NSObject {

    // MARK: State

    private weak var textView: NSTextView?

    // Lazy so the controller can be constructed from the editor coordinators, which are not
    // themselves main-actor isolated. Nothing touches these until `attach(to:)` runs, which the
    // representable calls from `makeNSView` — on the main actor by construction.
    private lazy var panel = CompletionPanel()
    private lazy var host = NSHostingView(rootView: AnyView(EmptyView()))

    private(set) var list: CompletionList = .none
    private(set) var selection = 0
    private(set) var isVisible = false

    private var context: AssistContext = AssistContext(dialect: .findFilter)
    /// The character range accepting will replace.
    private var replacementRange: Range<Int> = 0 ..< 0

    /// Remaining snippet placeholders, in document UTF-16 coordinates.
    private var snippetStops: [NSRange] = []

    /// Set by ⌃Space. An explicitly requested list shows even with nothing typed yet.
    private var wasRequestedExplicitly = false

    /// Guards the re-entrant text change our own insertion causes.
    private var isInserting = false

    // MARK: Wiring

    nonisolated override init() { super.init() }

    func attach(to textView: NSTextView) {
        self.textView = textView
        panel.contentView = host
    }

    func update(context: AssistContext) {
        self.context = context
        if !context.isEnabled { dismiss() }
    }

    // MARK: - Recomputing

    /// Recomputes after a keystroke. Cheap enough to run inline: the resolver is a single pass
    /// over tokens the highlighter has already produced.
    func refresh(lex: QuerySyntaxHighlighter.Lex? = nil) {
        guard !isInserting, context.isEnabled, let textView else { return dismiss() }

        let text = textView.string
        // The same ceiling the highlighter uses — past it the editor stops colouring, and
        // suggesting into a document that large would cost more than it returns.
        guard (text as NSString).length <= BSONEditorView.highlightCharacterLimit else {
            return dismiss()
        }

        let caret = Self.characterOffset(ofUTF16: textView.selectedRange().location, in: text)
        let resolved = QueryContext.resolve(
            text: text,
            caret: caret,
            dialect: context.dialect,
            lex: lex
        )

        // The panel opens on its own only once a word is being typed.
        //
        // This is what keeps ↩ safe. `{ ⌶ }` is a legal place to suggest every field in the
        // collection, but it is also where someone sits with a finished `{ }` filter about to
        // press ↩ to run it — and a panel that opened by itself would swallow that keystroke.
        // With something half-typed the filter cannot parse, so ↩ was never going to run anything.
        // ⌃Space overrides this for the times you do want the whole list.
        guard wasRequestedExplicitly || !resolved.prefix.isEmpty else { return dismiss() }

        let computed = CompletionEngine.completions(for: resolved, sources: context.sources)
        guard !computed.isEmpty else { return dismiss() }

        // Keep the highlighted row where it was if it survived the keystroke.
        let previousLabel = list.items.indices.contains(selection) ? list.items[selection].label : nil
        list = computed
        replacementRange = resolved.replacementRange
        selection = previousLabel.flatMap { label in
            computed.items.firstIndex { $0.label == label }
        } ?? 0

        present()
    }

    /// ⌃Space — show the full list for wherever the caret is.
    func requestExplicitly() {
        wasRequestedExplicitly = true
        refresh()
    }

    // MARK: - Key handling
    //
    // Consulted *before* the editor's own handling, so ↑↓/⇥/↩ drive the list while it is up.
    // Every path returns `false` when the panel is closed, which leaves the editor's existing
    // behaviour — Return runs the query, Esc cancels it — completely untouched.

    func handle(_ selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveUp(_:)):
            guard isVisible else { return false }
            move(by: -1)
            return true

        case #selector(NSResponder.moveDown(_:)):
            guard isVisible else { return false }
            move(by: 1)
            return true

        case #selector(NSResponder.insertTab(_:)):
            if isVisible { accept(); return true }
            // With the panel closed, Tab still walks the placeholders of a snippet just inserted.
            return advanceSnippet()

        case #selector(NSResponder.insertNewline(_:)):
            guard isVisible else { return false }
            accept()
            return true

        case #selector(NSResponder.cancelOperation(_:)):
            // Esc closes the panel first; a second Esc reaches the editor's own handler.
            guard isVisible else { return false }
            dismiss()
            return true

        case #selector(NSResponder.complete(_:)):
            requestExplicitly()
            return true

        default:
            return false
        }
    }

    private func move(by delta: Int) {
        guard !list.items.isEmpty else { return }
        selection = (selection + delta + list.items.count) % list.items.count
        render()
        announceSelection()
    }

    // MARK: - Accepting

    func accept(_ index: Int? = nil) {
        guard let textView else { return }
        let index = index ?? selection
        guard list.items.indices.contains(index) else { return }
        let completion = list.items[index]
        let insertion = completion.insertion

        let text = textView.string
        let start = QuerySyntaxHighlighter.utf16Offset(ofCharacter: replacementRange.lowerBound, in: text)
        let end = QuerySyntaxHighlighter.utf16Offset(ofCharacter: replacementRange.upperBound, in: text)
        let target = NSRange(location: start, length: max(0, end - start))

        isInserting = true
        // `insertText(_:replacementRange:)` rather than editing the storage directly, so the
        // insertion joins the editor's undo stack as one step.
        textView.insertText(insertion.text, replacementRange: target)
        isInserting = false

        // Placeholder ranges are relative to the inserted text; move them into the document.
        snippetStops = insertion.stops.map { stop in
            let lower = QuerySyntaxHighlighter.utf16Offset(ofCharacter: stop.lowerBound, in: insertion.text)
            let upper = QuerySyntaxHighlighter.utf16Offset(ofCharacter: stop.upperBound, in: insertion.text)
            return NSRange(location: start + lower, length: upper - lower)
        }

        dismiss()

        if let first = snippetStops.first {
            snippetStops.removeFirst()
            textView.setSelectedRange(first)
            textView.scrollRangeToVisible(first)
        }
    }

    /// Tab through the placeholders of the snippet just inserted.
    @discardableResult
    private func advanceSnippet() -> Bool {
        guard let textView, !snippetStops.isEmpty else { return false }
        let next = snippetStops.removeFirst()
        let length = (textView.string as NSString).length
        guard next.location <= length else {
            snippetStops.removeAll()
            return false
        }
        let clamped = NSRange(location: next.location, length: min(next.length, length - next.location))
        textView.setSelectedRange(clamped)
        textView.scrollRangeToVisible(clamped)
        return true
    }

    /// Keeps the remaining placeholders pointing at the right characters while the user types
    /// into the current one.
    func textChanged(oldLength: Int, newLength: Int, editedLocation: Int) {
        guard !snippetStops.isEmpty else { return }
        let delta = newLength - oldLength
        guard delta != 0 else { return }
        snippetStops = snippetStops.compactMap { stop in
            guard stop.location >= editedLocation else { return stop }
            let moved = stop.location + delta
            return moved >= 0 ? NSRange(location: moved, length: stop.length) : nil
        }
    }

    // MARK: - Presentation

    private func present() {
        guard let textView, let window = textView.window else { return dismiss() }
        render()

        let anchor = caretRectOnScreen(textView)
        let size = host.fittingSize
        var origin = NSPoint(
            x: anchor.minX,
            y: anchor.minY - size.height - Theme.completionCaretGap
        )

        // Flip above the caret when there is no room below, and pull back inside the screen when
        // the caret is near the right edge — a panel half off-screen helps nobody.
        if let screen = window.screen ?? NSScreen.main {
            let frame = screen.visibleFrame
            if origin.y < frame.minY {
                origin.y = anchor.maxY + Theme.completionCaretGap
            }
            origin.x = min(origin.x, frame.maxX - size.width - Theme.spacing8)
            origin.x = max(origin.x, frame.minX + Theme.spacing8)
        }

        panel.setFrame(NSRect(origin: origin, size: size), display: true)

        if !isVisible {
            window.addChildWindow(panel, ordered: .above)
            isVisible = true
            announceSelection()
        }
    }

    private func render() {
        host.rootView = AnyView(
            CompletionListView(
                list: list,
                selection: selection,
                accept: { [weak self] index in self?.accept(index) },
                sample: context.sample
            )
        )
        host.layoutSubtreeIfNeeded()
    }

    func dismiss() {
        wasRequestedExplicitly = false
        guard isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        isVisible = false
    }

    /// NFR-2: the highlighted row has to be spoken, since sighted users get it from the tint.
    private func announceSelection() {
        guard isVisible, list.items.indices.contains(selection) else { return }
        NSAccessibility.post(
            element: panel,
            notification: .announcementRequested,
            userInfo: [
                .announcement: list.items[selection].accessibilityText,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
    }

    // MARK: - Geometry

    /// The caret's rectangle in screen coordinates — where the panel hangs from.
    private func caretRectOnScreen(_ textView: NSTextView) -> NSRect {
        let range = NSRange(location: textView.selectedRange().location, length: 0)
        var actual = NSRange()
        let rect = textView.firstRect(forCharacterRange: range, actualRange: &actual)
        guard rect.width.isFinite, rect.height.isFinite, rect != .zero else {
            // No layout yet — fall back to the editor's own frame so the panel still appears
            // somewhere sensible rather than at the origin of the screen.
            let bounds = textView.convert(textView.bounds, to: nil)
            return textView.window?.convertToScreen(bounds) ?? .zero
        }
        return rect
    }

    // MARK: - Offsets

    /// UTF-16 offset → character offset. The inverse of
    /// ``QuerySyntaxHighlighter/utf16Offset(ofCharacter:in:)``; the two together are the only
    /// places the editor's coordinates and the resolver's are converted.
    static func characterOffset(ofUTF16 offset: Int, in text: String) -> Int {
        let clamped = max(0, min(offset, text.utf16.count))
        let utf16Index = text.utf16.index(text.utf16.startIndex, offsetBy: clamped)
        guard let index = String.Index(utf16Index, within: text) else {
            // Landed inside a surrogate pair — round down to the character that contains it.
            return max(0, Self.characterOffset(ofUTF16: clamped - 1, in: text))
        }
        return text.distance(from: text.startIndex, to: index)
    }
}
