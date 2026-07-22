import Foundation
import MongoKitten

// MARK: - Tokens

/// How one run of JSON text is painted (PRD VIEW-3 / §3.1).
///
/// The renderer is deliberately UI-free: it emits *tokens* with a style bucket, and the view layer
/// asks `Theme` for the actual colour. That keeps the whole syntax pass off the main actor —
/// which is what makes the 5 MB `playground.monster` document renderable without freezing the UI.
enum JSONTokenStyle: Hashable, Sendable {
    /// A field name. `Theme.textPrimarySoft` (`#3A3A3C`).
    case key
    /// Braces, brackets, colons, commas, the truncation ellipsis. `Theme.textSecondary` (`#6E6E73`).
    case punctuation
    /// A value, coloured by its BSON type bucket (ObjectId purple, string umber, number blue,
    /// date teal, boolean magenta, null italic grey).
    case value(BSONColorToken)
}

/// One painted run of text.
struct JSONToken: Hashable, Sendable {
    let text: String
    let style: JSONTokenStyle
}

/// A slice of a logical line, sized so a single `Text` never has to lay out an unbounded string.
///
/// `playground.monster` stores 100 KB string values; one of those is a single logical JSON line.
/// Splitting it into bounded segments is purely a *display* concern — matching, copying and the
/// character offsets the find bar works in are all against ``JSONLine/text``, which stays whole.
struct JSONSegment: Hashable, Sendable, Identifiable {
    /// Ordinal within the line.
    let id: Int
    /// Character offset of this segment inside the logical line's ``JSONLine/text``.
    let offset: Int
    let tokens: [JSONToken]

    /// Number of characters this segment covers.
    var length: Int { tokens.reduce(0) { $0 + $1.text.count } }
}

/// One logical line of pretty-printed extended JSON.
struct JSONLine: Hashable, Sendable, Identifiable {
    /// Ordinal within the document — also the scroll target the find bar jumps to.
    let id: Int
    /// Indent depth; the view multiplies by the indent step.
    let indent: Int
    /// The line's characters with no indent, i.e. every token's text concatenated.
    let text: String
    /// Display slices. Exactly one for every line short enough to draw in one go.
    let segments: [JSONSegment]
}

/// The output of one render pass.
struct RenderedJSON: Sendable {
    let lines: [JSONLine]
    /// `true` when the character budget ran out — the block then shows the VIEW-6 chunk gate.
    let isTruncated: Bool
    /// Characters actually emitted (excluding indentation).
    let characterCount: Int
    /// Wall-clock cost of the pass, asserted against a budget by the self-tests.
    let renderMS: Double

    static let empty = RenderedJSON(lines: [], isTruncated: false, characterCount: 0, renderMS: 0)
}

// MARK: - Renderer

/// Turns a BSON document into coloured, pretty-printed extended JSON (VIEW-3).
///
/// Two properties matter more than anything else here:
///
/// * **Bounded work.** Every pass takes a character budget and stops the moment it is exceeded —
///   including *inside* an oversized string value, which is checked before the value is
///   serialised. Rendering the preview of a 5 MB document therefore costs the same as rendering
///   the preview of a 200-byte one.
/// * **No main-actor dependency.** `Document` and `Primitive` are `Sendable`, so a full render of
///   a huge document runs on a background task and only the finished `RenderedJSON` comes back.
enum JSONSyntaxRenderer {

    /// Characters rendered before the VIEW-6 "Show full document" gate takes over.
    static let previewCharacterBudget = 4_000

    /// Longest display segment. Long enough that ordinary documents are never split, short enough
    /// that a 100 KB string value cannot stall text layout.
    static let maximumSegmentCharacters = 2_000

    /// The extended-JSON dialect the JSON view paints in.
    ///
    /// SET-4 offers relaxed or canonical. VIEW-3 spells the relaxed rendering out explicitly —
    /// `ObjectId("…")`, `ISODate("…")`, `NumberDecimal("…")`, `BinData(n, "…")` — which is the
    /// `shell` dialect in ``JSONFlavor``. Canonical is emitted verbatim, because the whole point
    /// of picking it is to see the `$oid` / `$numberLong` wrappers.
    static func displayFlavor(for settings: DisplaySettings) -> JSONFlavor {
        settings.jsonFlavor == .canonical ? .canonical : .shell
    }

    /// Renders `document` to coloured lines.
    ///
    /// - Parameters:
    ///   - characterBudget: Stop after this many characters. `Int.max` renders everything.
    ///   - segmentLimit: Longest display segment; see ``JSONSegment``.
    static func render(
        document: BSONDocument,
        settings: DisplaySettings,
        flavor: JSONFlavor? = nil,
        characterBudget: Int = .max,
        segmentLimit: Int = maximumSegmentCharacters
    ) -> RenderedJSON {
        render(
            value: document,
            settings: settings,
            flavor: flavor,
            characterBudget: characterBudget,
            segmentLimit: segmentLimit
        )
    }

    /// Renders any value — used by the tree's "Copy Subtree" preview and by the unit tests.
    static func render(
        value: Primitive,
        settings: DisplaySettings,
        flavor: JSONFlavor? = nil,
        characterBudget: Int = .max,
        segmentLimit: Int = maximumSegmentCharacters
    ) -> RenderedJSON {
        let started = DispatchTime.now().uptimeNanoseconds
        var builder = Builder(
            budget: characterBudget,
            segmentLimit: max(64, segmentLimit),
            flavor: flavor ?? displayFlavor(for: settings),
            settings: settings
        )
        builder.write(value: value, depth: 0)
        builder.finish()
        let elapsed = Double(DispatchTime.now().uptimeNanoseconds &- started) / 1_000_000
        return RenderedJSON(
            lines: builder.lines,
            isTruncated: builder.truncated,
            characterCount: builder.emitted,
            renderMS: elapsed
        )
    }

    // MARK: - Builder

    private struct Builder {

        let budget: Int
        let segmentLimit: Int
        let flavor: JSONFlavor
        let settings: DisplaySettings

        init(budget: Int, segmentLimit: Int, flavor: JSONFlavor, settings: DisplaySettings) {
            self.budget = budget
            self.segmentLimit = segmentLimit
            self.flavor = flavor
            self.settings = settings
        }

        var lines: [JSONLine] = []
        var truncated = false
        var emitted = 0

        private var lineTokens: [JSONToken] = []
        private var lineText = ""
        private var indent = 0

        var isFull: Bool { emitted >= budget }
        var remaining: Int { budget == .max ? .max : max(0, budget - emitted) }

        // MARK: Emission

        mutating func append(_ text: String, _ style: JSONTokenStyle) {
            guard !text.isEmpty else { return }
            lineTokens.append(JSONToken(text: text, style: style))
            lineText += text
            emitted = emitted.addingReportingOverflow(text.count).partialValue
        }

        /// Ends the current line and starts a new one at `newIndent`.
        mutating func newLine(indent newIndent: Int) {
            flush()
            indent = newIndent
            if emitted < .max { emitted += 1 }
        }

        mutating func flush() {
            lines.append(
                JSONLine(
                    id: lines.count,
                    indent: indent,
                    text: lineText,
                    segments: JSONSyntaxRenderer.segments(of: lineTokens, limit: segmentLimit)
                )
            )
            lineTokens = []
            lineText = ""
        }

        mutating func finish() {
            flush()
        }

        /// Emits the `…` marker and marks the pass truncated.
        mutating func markTruncated(indent markerIndent: Int) {
            guard !truncated else { return }
            truncated = true
            newLine(indent: markerIndent)
            append("…", .punctuation)
        }

        // MARK: Walk

        mutating func write(value: Primitive, depth: Int) {
            if let document = value as? Document {
                document.isArray
                    ? writeArray(document, depth: depth)
                    : writeObject(document, depth: depth)
            } else {
                let (text, wasCut) = scalarText(value)
                append(text, .value(BSONBridge.color(value)))
                if wasCut { truncated = true }
            }
        }

        private mutating func writeObject(_ document: Document, depth: Int) {
            if document.isEmpty {
                append("{}", .punctuation)
                return
            }
            append("{", .punctuation)
            var isFirst = true
            var index = 0
            let count = document.count
            for pair in document.pairs {
                if isFull {
                    markTruncated(indent: depth + 1)
                    break
                }
                if !isFirst { append(",", .punctuation) }
                isFirst = false
                newLine(indent: depth + 1)
                append(quoted(pair.key), .key)
                append(":", .punctuation)
                append(" ", .punctuation)
                write(value: pair.value, depth: depth + 1)
                index += 1
                if truncated, index < count { break }
            }
            newLine(indent: depth)
            append("}", .punctuation)
        }

        private mutating func writeArray(_ document: Document, depth: Int) {
            if document.isEmpty {
                append("[]", .punctuation)
                return
            }
            append("[", .punctuation)
            var isFirst = true
            var index = 0
            let count = document.count
            for pair in document.pairs {
                if isFull {
                    markTruncated(indent: depth + 1)
                    break
                }
                if !isFirst { append(",", .punctuation) }
                isFirst = false
                newLine(indent: depth + 1)
                write(value: pair.value, depth: depth + 1)
                index += 1
                if truncated, index < count { break }
            }
            newLine(indent: depth)
            append("]", .punctuation)
        }

        // MARK: Scalars

        /// Serialises one scalar, never producing more than the remaining budget plus a small
        /// allowance.
        ///
        /// The `String` case is checked *before* serialisation on purpose: `playground.monster`
        /// holds 100 KB string values, and building them only to throw the text away is exactly
        /// the kind of work that makes a preview pass cost megabytes.
        private func scalarText(_ value: Primitive) -> (text: String, truncated: Bool) {
            let cap = remaining == .max ? Int.max : max(64, remaining)

            if let text = value as? String, cap != .max, text.count > cap {
                let head = String(text.prefix(cap))
                let serialised = BSONBridge.extendedJSON(value: head, flavor: flavor, pretty: false)
                return (serialised + " …", true)
            }

            let serialised = BSONBridge.extendedJSON(value: value, flavor: flavor, pretty: false)
            if cap != .max, serialised.count > cap {
                return (String(serialised.prefix(cap)) + " …", true)
            }
            return (serialised, false)
        }

        private func quoted(_ key: String) -> String {
            BSONBridge.extendedJSON(value: key, flavor: flavor, pretty: false)
        }
    }

    // MARK: - Segmentation

    /// Splits a line's tokens into display segments of at most `limit` characters.
    static func segments(of tokens: [JSONToken], limit: Int) -> [JSONSegment] {
        let total = tokens.reduce(0) { $0 + $1.text.count }
        if total <= limit {
            return [JSONSegment(id: 0, offset: 0, tokens: tokens)]
        }

        var segments: [JSONSegment] = []
        var current: [JSONToken] = []
        var currentCount = 0
        var offset = 0
        var segmentOffset = 0

        for token in tokens {
            var remainder = Substring(token.text)
            while !remainder.isEmpty {
                if currentCount >= limit {
                    segments.append(JSONSegment(id: segments.count, offset: segmentOffset, tokens: current))
                    current = []
                    currentCount = 0
                    segmentOffset = offset
                }
                let take = remainder.prefix(limit - currentCount)
                let taken = take.count
                current.append(JSONToken(text: String(take), style: token.style))
                currentCount += taken
                offset += taken
                remainder = remainder.dropFirst(taken)
            }
        }
        segments.append(JSONSegment(id: segments.count, offset: segmentOffset, tokens: current))
        return segments
    }
}
