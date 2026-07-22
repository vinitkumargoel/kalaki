import Foundation

/// Where the caret is, in grammatical terms (QRY-5).
///
/// ``QuerySyntaxHighlighter`` answers *what is this token*; completion needs *what may be typed
/// here*, which is a different question. `{ status: ` and `{ status` differ by one character and
/// want completely different suggestions — field names in one, values in the other.
///
/// This is a pure function over the lexer's output. It never throws and never gives up: the user
/// is mid-keystroke almost all the time, so unbalanced braces and unterminated strings are the
/// normal case, not the error case.
enum QueryContext {

    // MARK: - Types

    /// What kind of container the caret sits directly inside.
    enum ContainerKind: Equatable, Sendable {
        case object
        case array
        /// Inside the parentheses of a helper call — `ObjectId(⌶`.
        case call(name: String)
    }

    /// The grammatical slot the caret occupies.
    enum Slot: Equatable, Sendable {

        /// A key is expected: `{ ⌶` or `{ status: 1, ⌶`.
        case key(container: ContainerKind)

        /// A value is expected. `field` is the nearest enclosing non-operator key and `op` the
        /// nearest enclosing `$`-operator, so `{ total: { $gt: ⌶ }` reports
        /// `field: "total", op: "$gt"` — enough to suggest a *number*, and to know the number
        /// should look like the `total` values in this collection.
        case value(field: String?, op: String?)

        /// Inside string quotes. A quoted key still wants field completion, which is why this is
        /// separate from `.value` rather than folded into it.
        case string(field: String?, op: String?, isKeyPosition: Bool)

        /// Inside a helper's parentheses — `ObjectId("⌶")`. Nothing generic to suggest, and
        /// suggesting operators here would be actively wrong.
        case helperArgument(name: String)

        /// Nothing useful can be suggested: after a complete value, inside a number, at the very
        /// top level before any brace.
        case none
    }

    /// The resolved answer.
    struct Resolved: Equatable, Sendable {

        let slot: Slot

        /// The partial word already typed, which the suggestion list filters on.
        let prefix: String

        /// The **character** range accepting a completion replaces. Empty when the caret sits in
        /// whitespace. Character offsets, not UTF-16 — the same currency
        /// ``QuerySyntaxHighlighter`` and ``KalkiError/parse(_:position:)`` use.
        let replacementRange: Range<Int>

        /// Enclosing non-operator keys, outermost first: `["customer", "address"]` inside
        /// `{ customer: { address: { ⌶`. What makes `customer.address.city` completable.
        let path: [String]

        /// The container stack, innermost last. Used to decide whether a snippet needs to bring
        /// its own braces.
        let containers: [ContainerKind]

        /// `true` when the caret can accept a suggestion at all.
        var acceptsCompletions: Bool {
            switch slot {
            case .none, .helperArgument: return false
            case .key, .value, .string: return true
            }
        }

        /// The container directly holding the caret.
        var innermost: ContainerKind? { containers.last }

        static let empty = Resolved(
            slot: .none,
            prefix: "",
            replacementRange: 0 ..< 0,
            path: [],
            containers: []
        )
    }

    // MARK: - Resolution

    /// Resolves the caret position. `caret` is a 0-based **character** offset.
    ///
    /// `lex` is injectable so the editor coordinators can hand over the pass they already made
    /// for highlighting instead of splitting and lexing the same string twice per keystroke — at
    /// the editor's size ceiling that duplicate is most of the cost of resolving at all.
    static func resolve(
        text: String,
        caret: Int,
        dialect: QueryDialect,
        lex: QuerySyntaxHighlighter.Lex? = nil
    ) -> Resolved {
        let lex = lex ?? QuerySyntaxHighlighter.lex(text)
        let characters = lex.characters
        let tokens = lex.tokens
        let caret = max(0, min(caret, characters.count))

        // 1. Which token, if any, is the caret sitting in the middle (or at the end) of?
        let partial = partialToken(tokens: tokens, caret: caret, characters: characters)

        // Everything strictly before the text we are about to replace describes the context.
        let boundary = partial?.replacement.lowerBound ?? caret

        // 2. Walk the containers up to that boundary.
        var frames: [Frame] = []
        var pendingHelper: String?

        for token in tokens where token.range.upperBound <= boundary {
            consume(token, characters: characters, frames: &frames, pendingHelper: &pendingHelper)
        }

        let containers = frames.map(\.kind)
        let path = frames.compactMap { frame -> String? in
            guard let key = frame.openedBy, !key.hasPrefix("$") else { return nil }
            return key
        }
        let field = nearestField(in: frames)
        let op = nearestOperator(in: frames)

        // 3. Name the slot.
        let slot = self.slot(
            frames: frames,
            partial: partial,
            field: field,
            op: op,
            dialect: dialect
        )

        return Resolved(
            slot: slot,
            prefix: partial?.text ?? "",
            replacementRange: partial?.replacement ?? (caret ..< caret),
            path: path,
            containers: containers
        )
    }

    // MARK: - Slot

    private static func slot(
        frames: [Frame],
        partial: Partial?,
        field: String?,
        op: String?,
        dialect: QueryDialect
    ) -> Slot {
        // A helper's argument outranks everything, including being inside quotes: the string in
        // `ObjectId("⌶")` is the helper's argument, and field names have no business there.
        if case .call(let name) = frames.last?.kind {
            return .helperArgument(name: name)
        }

        // Otherwise being inside quotes wins: you cannot open a nested object inside a string.
        if let partial, partial.isString {
            let expectsKey = frames.last.map { $0.kind == .object && $0.expecting == .key } ?? false
            return .string(field: field, op: op, isKeyPosition: expectsKey)
        }

        guard let top = frames.last else {
            // Before the outermost brace. A pipeline editor starting from scratch is the one case
            // where there is still something to offer, so leave that to the engine via `.key`.
            return dialect.isPipeline ? .key(container: .array) : .none
        }

        switch top.kind {
        case .call(let name):
            return .helperArgument(name: name)

        case .array:
            // Arrays hold values only. `[ ⌶` in a pipeline is a stage position, which the engine
            // recognises from the dialect rather than from a distinct slot.
            return top.hasValue && partial == nil ? .none : .value(field: field, op: op)

        case .object:
            switch top.expecting {
            case .key:
                return .key(container: .object)
            case .value:
                // A value has already been typed and no comma has followed it — the next
                // legal character is `,` or `}`, so suggesting anything would be noise.
                if top.hasValue && partial == nil { return .none }
                return .value(field: field, op: op)
            }
        }
    }

    /// Enclosing keys, innermost first — each frame contributes the key read inside it and then
    /// the key it was opened by.
    private static func keyChain(in frames: [Frame]) -> [String] {
        frames.reversed().flatMap { [$0.lastKey, $0.openedBy] }.compactMap { $0 }
    }

    /// The field a value belongs to.
    ///
    /// The key immediately governing the caret decides this. In `{ items: { $elemMatch: { sku: ⌶`
    /// the caret is giving a value to `sku`, so the field is `sku` — the enclosing `$elemMatch`
    /// has already been spent by opening its document and no longer constrains what may be typed.
    private static func nearestField(in frames: [Frame]) -> String? {
        let chain = keyChain(in: frames)
        guard let immediate = chain.first else { return nil }
        if !immediate.hasPrefix("$") { return immediate }
        return chain.first { !$0.hasPrefix("$") }
    }

    /// The `$`-operator whose argument the caret is typing — what says a value must be an array,
    /// a regex or a number. `nil` unless the operator governs the caret *directly*.
    private static func nearestOperator(in frames: [Frame]) -> String? {
        guard let immediate = keyChain(in: frames).first, immediate.hasPrefix("$") else {
            return nil
        }
        return immediate
    }

    // MARK: - Partial token

    /// The half-typed word (or string body) the caret is in, and the range accepting replaces.
    private struct Partial {
        let text: String
        let replacement: Range<Int>
        let isString: Bool
    }

    private static func partialToken(
        tokens: [QuerySyntaxHighlighter.Token],
        caret: Int,
        characters: [Character]
    ) -> Partial? {
        for token in tokens {
            // Tokens are in order, so once one starts at or after the caret nothing later can
            // contain it.
            if token.range.lowerBound >= caret { return nil }
            // `caret == upperBound` counts: typing `st` leaves the caret just past the `t`.
            guard caret <= token.range.upperBound else { continue }

            switch token.kind {
            case .string:
                return stringPartial(token: token, caret: caret, characters: characters)

            case .fieldName, .operatorName, .helper, .boolean, .null, .unknown:
                return Partial(
                    text: String(characters[token.range.lowerBound ..< caret]),
                    replacement: token.range.lowerBound ..< token.range.upperBound,
                    isString: false
                )

            case .punctuation, .number, .regex:
                // Nothing to complete from `{`, `,` or a half-typed number.
                return nil
            }
        }
        return nil
    }

    /// A string token carries its quotes. Completion replaces the *body*, so `"pai⌶"` accepting
    /// `paid` yields `"paid"` rather than `"paid""`.
    private static func stringPartial(
        token: QuerySyntaxHighlighter.Token,
        caret: Int,
        characters: [Character]
    ) -> Partial? {
        let open = token.range.lowerBound
        let end = token.range.upperBound
        guard caret > open else { return nil }

        let quote = characters[open]
        let isTerminated = end - open >= 2 && characters[end - 1] == quote
        let bodyEnd = isTerminated ? end - 1 : end
        // The caret is past the closing quote — we are no longer inside the string.
        guard caret <= bodyEnd else { return nil }

        return Partial(
            text: String(characters[(open + 1) ..< caret]),
            replacement: (open + 1) ..< bodyEnd,
            isString: true
        )
    }

    // MARK: - Container walk

    private enum Expecting { case key, value }

    private struct Frame {
        let kind: ContainerKind
        /// The key this container was the value of — `total` for the inner object of
        /// `{ total: { $gt: 1 } }`.
        let openedBy: String?
        var expecting: Expecting
        /// The most recent key read inside this container.
        var lastKey: String?
        /// A complete value has been consumed since the last `:` or `,`.
        var hasValue: Bool
    }

    private static func consume(
        _ token: QuerySyntaxHighlighter.Token,
        characters: [Character],
        frames: inout [Frame],
        pendingHelper: inout String?
    ) {
        // Materialising `String(characters[token.range])` up front costs one allocation per token,
        // and a filter at the editor's highlight ceiling has thousands of them — of which only
        // keys and helper names are ever read. Punctuation is compared as a single character and
        // values need no text at all, so the allocation happens only where it is used.
        guard token.range.lowerBound < characters.count, !token.range.isEmpty else { return }

        switch token.kind {
        case .punctuation:
            switch characters[token.range.lowerBound] {
            case "{":
                frames.append(
                    Frame(
                        kind: .object,
                        openedBy: frames.last?.lastKey,
                        expecting: .key,
                        lastKey: nil,
                        hasValue: false
                    )
                )
            case "[":
                frames.append(
                    Frame(
                        kind: .array,
                        openedBy: frames.last?.lastKey,
                        expecting: .value,
                        lastKey: nil,
                        hasValue: false
                    )
                )
            case "(":
                frames.append(
                    Frame(
                        kind: .call(name: pendingHelper ?? ""),
                        openedBy: frames.last?.lastKey,
                        expecting: .value,
                        lastKey: nil,
                        hasValue: false
                    )
                )
                pendingHelper = nil
            case "}", "]", ")":
                // Tolerant of a stray closer: the user may have deleted the opener a moment ago.
                if !frames.isEmpty { frames.removeLast() }
                markValueConsumed(&frames)
            case ":":
                mutateTop(&frames) { $0.expecting = .value; $0.hasValue = false }
            case ",":
                mutateTop(&frames) { frame in
                    frame.expecting = frame.kind == .object ? .key : .value
                    frame.hasValue = false
                }
            default:
                break
            }
            pendingHelper = nil

        case .fieldName, .operatorName:
            // The lexer only assigns these kinds to words followed by a colon, so this really is
            // a key — including the quoted form, whose quotes have to come off.
            let key = unquoted(String(characters[token.range]))
            mutateTop(&frames) { $0.lastKey = key }
            pendingHelper = nil

        case .helper:
            // Remembered so the `(` that follows knows whose call it opens.
            pendingHelper = String(characters[token.range])

        case .string, .number, .boolean, .null, .regex, .unknown:
            markValueConsumed(&frames)
            pendingHelper = nil
        }
    }

    private static func markValueConsumed(_ frames: inout [Frame]) {
        mutateTop(&frames) { frame in
            if frame.expecting == .value { frame.hasValue = true }
        }
    }

    /// Mutates the innermost frame in place. Popping and re-appending would be tidier to read but
    /// runs once per token, and a filter at the editor's size ceiling has thousands of them.
    private static func mutateTop(_ frames: inout [Frame], _ body: (inout Frame) -> Void) {
        guard !frames.isEmpty else { return }
        body(&frames[frames.count - 1])
    }

    /// Strips the surrounding quotes from a key the lexer read as a quoted string.
    private static func unquoted(_ text: String) -> String {
        guard let first = text.first, first == "\"" || first == "'" else { return text }
        var inner = text.dropFirst()
        if inner.last == first { inner = inner.dropLast() }
        return String(inner)
    }
}
