import Foundation

/// BSON-aware lexer for the query editor (QRY-1: "operators purple, strings umber, numbers
/// blue").
///
/// Deliberately a *lexer*, not the parser: it must colour text that does not parse yet — the
/// user is mid-keystroke almost all the time — so it never throws and never gives up on the
/// remainder of the line. The grammar it recognises is the same one ``RelaxedJSONParser``
/// accepts, which is what keeps the colours honest: anything painted as a helper call really is
/// one Kalki can evaluate.
enum QuerySyntaxHighlighter {

    /// What a run of characters means. ``QueryEditorView`` maps these onto `Theme` colours.
    enum TokenKind: String, Equatable, Sendable, CaseIterable {
        /// `{ } [ ] : ,`
        case punctuation
        /// A field name — `status` in `status: "paid"`.
        case fieldName
        /// A `$`-prefixed key: `$gt`, `$and`, `$elemMatch`.
        case operatorName
        case string
        case number
        /// `true` / `false`
        case boolean
        /// `null` / `undefined`
        case null
        /// `ObjectId`, `ISODate`, `Date`, `NumberDecimal`, `NumberLong`, `UUID`, …
        case helper
        /// `/^AB-/i`
        case regex
        /// Anything the lexer does not recognise, including a half-typed word.
        case unknown
    }

    /// One coloured run. `range` is in **character** offsets so it lines up with the parse
    /// positions ``KalkiError/parse(_:position:)`` reports.
    struct Token: Equatable, Sendable {
        let range: Range<Int>
        let kind: TokenKind
    }

    /// Helper constructors the relaxed parser understands, keyed to the colour they take.
    static let helperKinds: [String: TokenKind] = [
        "ObjectId": .helper,
        "ISODate": .helper,
        "Date": .helper,
        "NumberDecimal": .helper,
        "NumberLong": .helper,
        "NumberInt": .helper,
        "NumberDouble": .helper,
        "UUID": .helper,
        "BinData": .helper,
        "Timestamp": .helper,
        "MinKey": .helper,
        "MaxKey": .helper,
        "RegExp": .helper,
        "Code": .helper,
    ]

    private static let literals: [String: TokenKind] = [
        "true": .boolean,
        "false": .boolean,
        "null": .null,
        "undefined": .null,
        "NaN": .number,
        "Infinity": .number,
        "MinKey": .helper,
        "MaxKey": .helper,
    ]

    /// One lexing pass, kept whole.
    ///
    /// Token ranges are character offsets, so everything downstream — the highlighter's colouring
    /// and the completion resolver alike — needs the text as an array of `Character`. Building
    /// that array is the most expensive part of either, and a keystroke should pay for it once.
    struct Lex {
        let characters: [Character]
        let tokens: [Token]

        static let empty = Lex(characters: [], tokens: [])
    }

    /// Splits and tokenises in one go, for callers that need both halves.
    static func lex(_ text: String) -> Lex {
        let characters = Array(text)
        return Lex(characters: characters, tokens: tokens(in: characters))
    }

    /// Tokenises `text`. Always succeeds; unrecognised characters become `.unknown` runs.
    static func tokens(in text: String) -> [Token] {
        tokens(in: Array(text))
    }

    static func tokens(in characters: [Character]) -> [Token] {
        var tokens: [Token] = []
        var index = 0

        func skipWhitespace(from start: Int) -> Int {
            var cursor = start
            while cursor < characters.count, characters[cursor].isWhitespace { cursor += 1 }
            return cursor
        }

        while index < characters.count {
            let character = characters[index]

            if character.isWhitespace {
                index += 1
                continue
            }

            switch character {
            case "{", "}", "[", "]", ":", ",", "(", ")":
                tokens.append(Token(range: index ..< (index + 1), kind: .punctuation))
                index += 1

            case "\"", "'":
                let start = index
                index += 1
                while index < characters.count {
                    if characters[index] == "\\" { index += 2; continue }
                    if characters[index] == character { index += 1; break }
                    index += 1
                }
                let end = min(index, characters.count)
                let afterWhitespace = skipWhitespace(from: end)
                let isKey = afterWhitespace < characters.count && characters[afterWhitespace] == ":"
                let inner = String(characters[min(start + 1, end) ..< max(min(start + 1, end), end - 1)])
                let kind: TokenKind = isKey ? (inner.hasPrefix("$") ? .operatorName : .fieldName) : .string
                tokens.append(Token(range: start ..< end, kind: kind))

            case "/":
                let start = index
                index += 1
                var closed = false
                while index < characters.count {
                    if characters[index] == "\\" { index += 2; continue }
                    if characters[index] == "/" { index += 1; closed = true; break }
                    index += 1
                }
                while closed, index < characters.count, characters[index].isLetter { index += 1 }
                tokens.append(Token(range: start ..< min(index, characters.count), kind: closed ? .regex : .unknown))

            case "-", "+", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9":
                let start = index
                index += 1
                while index < characters.count,
                      characters[index].isNumber
                        || characters[index] == "."
                        || characters[index] == "e"
                        || characters[index] == "E"
                        || ((characters[index] == "-" || characters[index] == "+")
                            && (characters[index - 1] == "e" || characters[index - 1] == "E")) {
                    index += 1
                }
                tokens.append(Token(range: start ..< index, kind: .number))

            default:
                if character.isLetter || character == "_" || character == "$" {
                    let start = index
                    index += 1
                    while index < characters.count,
                          characters[index].isLetter || characters[index].isNumber
                            || characters[index] == "_" || characters[index] == "$"
                            || characters[index] == "." {
                        index += 1
                    }
                    let word = String(characters[start ..< index])
                    let afterWhitespace = skipWhitespace(from: index)
                    let next: Character? = afterWhitespace < characters.count ? characters[afterWhitespace] : nil

                    let kind: TokenKind
                    if next == "(" , helperKinds[word] != nil {
                        kind = .helper
                    } else if next == ":" {
                        kind = word.hasPrefix("$") ? .operatorName : .fieldName
                    } else if let literal = literals[word] {
                        kind = literal
                    } else if word.hasPrefix("$") {
                        kind = .operatorName
                    } else {
                        kind = .unknown
                    }
                    tokens.append(Token(range: start ..< index, kind: kind))
                } else {
                    tokens.append(Token(range: index ..< (index + 1), kind: .unknown))
                    index += 1
                }
            }
        }
        return tokens
    }

    // MARK: - Range conversion

    /// Converts a character range into the UTF-16 `NSRange` `NSTextStorage` wants.
    ///
    /// Filters routinely contain emoji and accented text, where character and UTF-16 offsets
    /// diverge; doing this conversion in one place is what keeps highlighting from drifting.
    static func nsRange(for range: Range<Int>, in text: String) -> NSRange? {
        let characters = Array(text)
        guard range.lowerBound >= 0, range.upperBound <= characters.count, range.lowerBound < range.upperBound else {
            return nil
        }
        let location = String(characters[0 ..< range.lowerBound]).utf16.count
        let length = String(characters[range.lowerBound ..< range.upperBound]).utf16.count
        return NSRange(location: location, length: length)
    }

    /// UTF-16 offset of a 0-based character position — used to put the caret on a parse error.
    static func utf16Offset(ofCharacter position: Int, in text: String) -> Int {
        let characters = Array(text)
        let clamped = max(0, min(position, characters.count))
        return String(characters[0 ..< clamped]).utf16.count
    }
}
