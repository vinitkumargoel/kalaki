import Foundation

/// A bracket-balance check over generated source, used by the tests and the self-tests.
///
/// It is not a parser and does not pretend to be one. What it does catch is the class of bug this
/// feature is most likely to ship — a string escape that terminates a literal early, a comment
/// that eats a closing parenthesis, a container written with the wrong closer — because every one
/// of those shows up as an imbalance once strings and comments have been skipped correctly.
/// Skipping them correctly is the point: a checker that did not understand escapes would agree
/// with a generator that did not understand escapes.
enum CodeSyntaxCheck {

    /// `nil` when every bracket balances, otherwise a sentence naming the first problem.
    static func imbalance(in code: String, language: CodeLanguage) -> String? {
        var stack: [(character: Character, line: Int)] = []
        var line = 1
        var index = code.startIndex
        // The last character that was not whitespace, which is how a `/` is told apart from a
        // division sign in the one language that emits regex literals.
        var previousSignificant: Character?

        func peek(_ offset: Int) -> Character? {
            var cursor = index
            for _ in 0 ..< offset {
                guard cursor < code.endIndex else { return nil }
                cursor = code.index(after: cursor)
            }
            return cursor < code.endIndex ? code[cursor] : nil
        }

        while index < code.endIndex {
            let character = code[index]

            if character == "\n" {
                line += 1
                index = code.index(after: index)
                continue
            }

            // Comments.
            if language == .python, character == "#" {
                while index < code.endIndex, code[index] != "\n" { index = code.index(after: index) }
                continue
            }
            if language != .python, character == "/", peek(1) == "/" {
                while index < code.endIndex, code[index] != "\n" { index = code.index(after: index) }
                continue
            }
            if language != .python, character == "/", peek(1) == "*" {
                index = code.index(index, offsetBy: 2)
                while index < code.endIndex {
                    if code[index] == "\n" { line += 1 }
                    if code[index] == "*", peek(1) == "/" {
                        index = code.index(index, offsetBy: 2)
                        break
                    }
                    index = code.index(after: index)
                }
                continue
            }

            // Double-quoted strings, the only string form the generator emits.
            if character == "\"" {
                index = code.index(after: index)
                var terminated = false
                while index < code.endIndex {
                    let inner = code[index]
                    if inner == "\\" {
                        index = code.index(after: index)
                        guard index < code.endIndex else { break }
                        index = code.index(after: index)
                        continue
                    }
                    if inner == "\n" {
                        return "line \(line): a string literal ran past the end of the line"
                    }
                    if inner == "\"" {
                        terminated = true
                        index = code.index(after: index)
                        break
                    }
                    index = code.index(after: index)
                }
                guard terminated else { return "line \(line): a string literal was never closed" }
                previousSignificant = "\""
                continue
            }

            // mongosh is the only target that writes `/pattern/flags`.
            if language == .mongosh, character == "/",
               let previous = previousSignificant, ":,([=".contains(previous) {
                index = code.index(after: index)
                var terminated = false
                while index < code.endIndex {
                    let inner = code[index]
                    if inner == "\\" {
                        index = code.index(after: index)
                        guard index < code.endIndex else { break }
                        index = code.index(after: index)
                        continue
                    }
                    if inner == "\n" { break }
                    if inner == "/" {
                        terminated = true
                        index = code.index(after: index)
                        break
                    }
                    index = code.index(after: index)
                }
                guard terminated else { return "line \(line): a regular-expression literal was never closed" }
                previousSignificant = "/"
                continue
            }

            switch character {
            case "{", "[", "(":
                stack.append((character, line))
            case "}", "]", ")":
                guard let open = stack.popLast() else {
                    return "line \(line): stray closing \(character)"
                }
                let expected: Character = open.character == "{" ? "}" : (open.character == "[" ? "]" : ")")
                if expected != character {
                    return "line \(line): closing \(character) does not match the "
                        + "\(open.character) opened on line \(open.line)"
                }
            default:
                break
            }

            if !character.isWhitespace { previousSignificant = character }
            index = code.index(after: index)
        }

        if let open = stack.last {
            return "line \(open.line): \(open.character) was never closed"
        }
        return nil
    }
}
