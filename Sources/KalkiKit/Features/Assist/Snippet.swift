import Foundation

/// A completion's insertion text, with the placeholders Tab walks between (QRY-5).
///
/// "For an advanced query, give me the whole thing" — picking `$elemMatch` should not leave you
/// staring at `$elemMatch:` wondering what shape it wants. It should hand you
/// `{ $elemMatch: { field: value } }` with `field` selected, so the operator arrives complete and
/// correct and you only fill in the parts that are yours.
///
/// ## Template syntax
///
/// `${1:field}` — a placeholder, numbered for Tab order, with the text to pre-select.
/// `${0}` — where the caret lands after the last Tab.
///
/// A placeholder starts at `${` specifically, so every Mongo operator is safe as a literal:
/// `$gt`, `$elemMatch` and `$$ROOT` have no `{` after the `$` and pass through untouched. That is
/// the whole reason for the brace — an escape character would have been needed on nearly every
/// template otherwise.
struct Snippet: Hashable, Sendable {

    /// The raw template. `""` means "insert the term's own name and nothing else".
    let template: String

    init(_ template: String) {
        self.template = template
    }

    /// The plain-token snippet: whatever the caller is inserting, with no placeholders.
    static let plain = Snippet("")

    var isPlain: Bool { template.isEmpty }

    // MARK: - Expansion

    /// The literal text to insert, and the ranges Tab visits, in Tab order.
    struct Expansion: Equatable, Sendable {

        /// Text with every `${…}` replaced by its label.
        let text: String

        /// **Character** ranges into `text`, in the order Tab should visit them. `${0}` is always
        /// last. Empty when the template had no placeholders.
        let stops: [Range<Int>]

        /// Where the caret goes when there is nothing to tab through.
        var caretWhenFinished: Int { text.count }
    }

    /// Expands the template. Pure, total, and the only place placeholder syntax is understood.
    func expanded(fallback: String = "") -> Expansion {
        guard !template.isEmpty else {
            return Expansion(text: fallback, stops: [])
        }

        let characters = Array(template)
        var output: [Character] = []
        var found: [(order: Int, index: Int, range: Range<Int>)] = []
        var cursor = 0
        var discovered = 0

        while cursor < characters.count {
            guard characters[cursor] == "$",
                  cursor + 1 < characters.count,
                  characters[cursor + 1] == "{",
                  let placeholder = parsePlaceholder(characters, from: cursor) else {
                output.append(characters[cursor])
                cursor += 1
                continue
            }

            let start = output.count
            output.append(contentsOf: placeholder.label)
            // `${0}` is the finish line, so it sorts after every numbered stop no matter where it
            // appears in the template.
            found.append(
                (
                    order: placeholder.index == 0 ? Int.max : placeholder.index,
                    index: discovered,
                    range: start ..< output.count
                )
            )
            discovered += 1
            cursor = placeholder.end
        }

        // Stable within a repeated number: template order breaks the tie.
        let stops = found
            .sorted { ($0.order, $0.index) < ($1.order, $1.index) }
            .map(\.range)

        return Expansion(text: String(output), stops: stops)
    }

    // MARK: - Parsing

    private struct Placeholder {
        let index: Int
        let label: [Character]
        /// Offset just past the closing `}`.
        let end: Int
    }

    /// Reads `${1:label}` or `${1}` starting at `start` (which must point at the `$`).
    ///
    /// Returns `nil` for anything malformed, which then passes through as literal text — a
    /// template with a typo in it should render visibly wrong, not silently swallow characters.
    private func parsePlaceholder(_ characters: [Character], from start: Int) -> Placeholder? {
        var cursor = start + 2
        var digits: [Character] = []
        while cursor < characters.count, characters[cursor].isNumber {
            digits.append(characters[cursor])
            cursor += 1
        }
        guard !digits.isEmpty, let index = Int(String(digits)), cursor < characters.count else {
            return nil
        }

        if characters[cursor] == "}" {
            return Placeholder(index: index, label: [], end: cursor + 1)
        }
        guard characters[cursor] == ":" else { return nil }
        cursor += 1

        var label: [Character] = []
        while cursor < characters.count, characters[cursor] != "}" {
            label.append(characters[cursor])
            cursor += 1
        }
        guard cursor < characters.count else { return nil }
        return Placeholder(index: index, label: label, end: cursor + 1)
    }
}
