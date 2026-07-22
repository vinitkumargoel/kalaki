import SwiftUI

/// Turns renderer tokens into painted `AttributedString`s, applying the find bar's amber
/// highlights on the way (VIEW-3).
///
/// One segment produces one `AttributedString`, so a long line's cost is bounded by
/// ``JSONSyntaxRenderer/maximumSegmentCharacters`` no matter how big the underlying value is.
@MainActor
enum JSONTextPainter {

    /// Soft amber behind every match.
    static var matchBackground: Color { Theme.warningBackground }
    /// Stronger amber behind the match the find bar is currently on.
    static var currentMatchBackground: Color { Theme.warningDot }

    static func color(for style: JSONTokenStyle) -> Color {
        switch style {
        case .key: return Theme.textPrimarySoft
        case .punctuation: return Theme.textSecondary
        case .value(let token): return Theme.color(for: token)
        }
    }

    static func isItalic(_ style: JSONTokenStyle) -> Bool {
        if case .value(let token) = style { return token.isItalic }
        return false
    }

    /// Paints one display segment.
    ///
    /// - Parameter highlights: ranges in *logical line* character offsets; the segment's own
    ///   `offset` is subtracted here, so callers never have to do the arithmetic.
    static func attributed(
        segment: JSONSegment,
        highlights: [DocumentFindHighlight],
        font: Font
    ) -> AttributedString {
        var output = AttributedString()
        var position = segment.offset

        for token in segment.tokens {
            let color = color(for: token.style)
            let italic = isItalic(token.style)
            let tokenFont = italic ? font.italic() : font
            let length = token.text.count
            let tokenRange = position ..< (position + length)

            for piece in split(text: token.text, from: position, by: highlights) {
                var run = AttributedString(piece.text)
                run.foregroundColor = color
                run.font = tokenFont
                if let highlight = piece.highlight {
                    run.backgroundColor = highlight ? currentMatchBackground : matchBackground
                }
                output.append(run)
            }
            position = tokenRange.upperBound
        }
        return output
    }

    /// Plain text of a segment — used by the accessibility label and by copy-of-selection.
    static func plainText(_ segment: JSONSegment) -> String {
        segment.tokens.map(\.text).joined()
    }

    // MARK: - Splitting

    private struct Piece {
        let text: String
        /// `nil` = no highlight, `false` = a match, `true` = the current match.
        let highlight: Bool?
    }

    /// Cuts `text` (which starts at character offset `start`) at every highlight boundary.
    private static func split(
        text: String,
        from start: Int,
        by highlights: [DocumentFindHighlight]
    ) -> [Piece] {
        let end = start + text.count
        let overlapping = highlights
            .filter { $0.start < end && $0.end > start }
            .sorted { $0.start < $1.start }
        guard !overlapping.isEmpty else { return [Piece(text: text, highlight: nil)] }

        var pieces: [Piece] = []
        var cursor = start
        let characters = Array(text)

        func slice(_ from: Int, _ to: Int, highlight: Bool?) {
            guard to > from else { return }
            let lower = max(0, from - start)
            let upper = min(characters.count, to - start)
            guard upper > lower else { return }
            pieces.append(Piece(text: String(characters[lower ..< upper]), highlight: highlight))
        }

        for highlight in overlapping {
            let lower = max(cursor, highlight.start)
            slice(cursor, lower, highlight: nil)
            let upper = min(end, highlight.end)
            slice(lower, upper, highlight: highlight.isCurrent)
            cursor = max(cursor, upper)
        }
        slice(cursor, end, highlight: nil)
        return pieces
    }
}
