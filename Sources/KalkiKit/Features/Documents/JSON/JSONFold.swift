import Foundation

/// Which lines of a rendered document open a foldable block, and where each one closes (VIEW-3).
///
/// Derived from the emitted lines rather than tracked inside ``JSONSyntaxRenderer``. The renderer
/// is the hot path — it runs against a character budget on every keystroke of the find bar and on
/// every re-render of a 5 MB document — and folding is a pure function of its output, so there is
/// no reason to make it carry the bookkeeping. Deriving it here also means the rule is one short
/// piece of code that can be tested on its own, against lines, with no BSON in sight.
enum JSONFold {

    /// Opening line id → the id of the line that closes it.
    ///
    /// A line opens a block when its last non-space character is `{` or `[`; it closes one when
    /// its first is `}` or `]`. That is exactly the shape ``JSONSyntaxRenderer`` emits: an opener
    /// always ends its line, and a closer always begins one.
    ///
    /// Single-line `{}` / `[]` never appear here — there is nothing to fold away — and an
    /// unbalanced opener (a truncated document, which stops mid-structure by design) simply has no
    /// entry, so it renders with no chevron rather than with one that does nothing.
    static func ranges(in lines: [JSONLine]) -> [Int: Int] {
        var ranges: [Int: Int] = [:]
        var open: [Int] = []

        for line in lines {
            let text = line.text.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }

            if text.hasPrefix("}") || text.hasPrefix("]"), let opener = open.popLast() {
                // Only worth a chevron if it actually hides something.
                if line.id > opener + 1 { ranges[opener] = line.id }
            }
            if text.hasSuffix("{") || text.hasSuffix("[") {
                open.append(line.id)
            }
        }
        return ranges
    }

    /// The lines still on screen once every block in `collapsed` is folded shut.
    ///
    /// A fold hides the lines *between* its opener and closer, never the opener itself — you must
    /// be able to see (and re-open) what you folded. Nested folds inside a collapsed block are
    /// skipped wholesale rather than consulted, so collapsing an outer block cannot be undone by
    /// the state of an inner one.
    static func visibleLines(
        _ lines: [JSONLine],
        collapsed: Set<Int>,
        ranges: [Int: Int]
    ) -> [JSONLine] {
        guard !collapsed.isEmpty else { return lines }

        var visible: [JSONLine] = []
        var hiddenUntil: Int?

        for line in lines {
            if let limit = hiddenUntil {
                if line.id < limit { continue }
                hiddenUntil = nil
            }
            visible.append(line)
            if collapsed.contains(line.id), let close = ranges[line.id] {
                // Keep the closing line so the block reads as `{ … }` rather than losing its brace.
                hiddenUntil = close
            }
        }
        return visible
    }
}
