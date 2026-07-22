import Foundation

/// One thing the scanner found at the top level of a JSON / NDJSON file.
enum JSONStreamElement: Equatable {
    /// A complete `{ … }`, with the 1-based line it started on.
    case document(text: String, line: Int)
    /// Text that is not part of a document — reported so a malformed file produces per-row
    /// errors instead of silently importing fewer rows (IMPEX-2, STATE-3).
    case failure(message: String, excerpt: String, line: Int)
}

/// Splits a JSON array or an NDJSON stream into top-level documents without parsing them.
///
/// Works on arbitrary chunks, so the importer holds one document at a time no matter how large
/// the file is (IMPEX-3). It deliberately does not validate JSON — `BSONBridge.parseRelaxed`
/// does that, and its error message is the one the user should see.
final class JSONDocumentScanner {

    /// Largest single document accepted. `playground.monster` is ~5 MB, so 64 MB is generous
    /// while still stopping a file with an unbalanced brace from eating memory.
    static let maximumElementBytes = 64 * 1024 * 1024

    private var depth = 0
    private var isInsideString = false
    private var isEscaped = false
    private var current = ""
    private var currentLine = 1
    private var elementLine = 1
    private var stray = ""
    private var strayLine = 1

    init() {}

    /// Feeds a chunk, calling `emit` for every element completed inside it.
    func consume(_ text: String, emit: (JSONStreamElement) -> Void) {
        for character in text {
            consume(character, emit: emit)
        }
    }

    /// Reports anything left over at end of file.
    func finish(emit: (JSONStreamElement) -> Void) {
        flushStray(emit: emit)
        if depth > 0 || !current.isEmpty {
            emit(
                .failure(
                    message: "unterminated document — the file ends inside a JSON object",
                    excerpt: Self.excerpt(current),
                    line: elementLine
                )
            )
            reset()
        }
    }

    private func consume(_ character: Character, emit: (JSONStreamElement) -> Void) {
        if character == "\n" { currentLine += 1 }

        if depth > 0 {
            current.append(character)
            if current.utf8.count > Self.maximumElementBytes {
                emit(
                    .failure(
                        message: "document exceeds the \(Self.maximumElementBytes / (1024 * 1024)) MB limit",
                        excerpt: Self.excerpt(current),
                        line: elementLine
                    )
                )
                reset()
                return
            }
            if isInsideString {
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == "\"" {
                    isInsideString = false
                }
                return
            }
            switch character {
            case "\"": isInsideString = true
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 {
                    emit(.document(text: current, line: elementLine))
                    reset()
                }
            default: break
            }
            return
        }

        // Depth 0: structural punctuation of the enclosing array, whitespace, or junk.
        switch character {
        case "{":
            flushStray(emit: emit)
            depth = 1
            elementLine = currentLine
            current = "{"
        case "[", "]", ",":
            break
        case "\n":
            flushStray(emit: emit)
        case _ where character.isWhitespace:
            break
        default:
            if stray.isEmpty { strayLine = currentLine }
            stray.append(character)
        }
    }

    private func flushStray(emit: (JSONStreamElement) -> Void) {
        let trimmed = stray.trimmingCharacters(in: .whitespacesAndNewlines)
        stray = ""
        guard !trimmed.isEmpty else { return }
        emit(
            .failure(
                message: "not a JSON object",
                excerpt: Self.excerpt(trimmed),
                line: strayLine
            )
        )
    }

    private func reset() {
        depth = 0
        isInsideString = false
        isEscaped = false
        current = ""
    }

    static func excerpt(_ text: String) -> String {
        let flattened = text.replacingOccurrences(of: "\n", with: " ")
        return String(flattened.prefix(160))
    }
}
