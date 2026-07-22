import Foundation
import MongoKitten

// MARK: - Stage status

/// The result of parsing one stage's editor text (AGG-1 per-stage parse errors).
struct AggregationStageStatus: Equatable {

    /// `nil` while the text does not parse into a single-operator stage document.
    let document: BSONDocument?
    /// `$match`, `$group`, … taken from the parsed document.
    let operatorName: String?
    /// One user-facing line.
    let message: String
    /// 0-based character offset the parser stopped at, for the caret jump.
    let position: Int?

    var isValid: Bool { document != nil }

    static func valid(_ document: BSONDocument, operatorName: String) -> AggregationStageStatus {
        AggregationStageStatus(
            document: document,
            operatorName: operatorName,
            message: "\(operatorName) parsed",
            position: nil
        )
    }

    static func invalid(_ message: String, position: Int?, operatorName: String? = nil) -> AggregationStageStatus {
        AggregationStageStatus(
            document: nil,
            operatorName: operatorName,
            message: message,
            position: position
        )
    }
}

// MARK: - Stage

/// One card in the stage list: an enable checkbox, a mono body and whatever the parser makes
/// of it (AGG-1).
///
/// The text is the source of truth — never a parsed document — so a half-typed stage survives a
/// reorder, a disable, a raw-mode round trip and a window resize exactly as the user left it.
struct AggregationStage: Identifiable, Equatable {

    let id: UUID
    var isEnabled: Bool
    var text: String

    init(id: UUID = UUID(), text: String, isEnabled: Bool = true) {
        self.id = id
        self.text = text
        self.isEnabled = isEnabled
    }

    init(operator operatorValue: AggregationOperator) {
        self.init(text: operatorValue.template)
    }

    /// Parses the body. Cheap enough to call from a view body: a stage is a handful of tokens.
    var status: AggregationStageStatus { AggregationStage.status(of: text) }

    /// The label shown on the card. Falls back to a lexical scan so a stage whose body is still
    /// being typed is still called `$group` rather than "invalid".
    var displayOperator: String {
        status.operatorName ?? AggregationStage.scanOperatorName(text) ?? "stage"
    }

    /// `true` when this stage writes to the server ($out / $merge, AGG-5).
    var writes: Bool { AggregationOperator.writeOperators.contains(displayOperator) }

    // MARK: Parsing

    static func status(of text: String) -> AggregationStageStatus {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .invalid("A stage cannot be empty — write { $match: { … } }", position: 0)
        }
        let document: BSONDocument
        do {
            document = try BSONBridge.parseRelaxed(text)
        } catch {
            let issue = QueryFieldIssue(error)
            return .invalid(issue.message, position: issue.position, operatorName: scanOperatorName(text))
        }
        let keys = document.keys
        guard keys.count == 1 else {
            return .invalid(
                keys.isEmpty
                    ? "A stage needs exactly one operator, for example { $match: { … } }"
                    : "A stage must hold exactly one operator, found \(keys.count): \(keys.joined(separator: ", "))",
                position: nil,
                operatorName: scanOperatorName(text)
            )
        }
        guard let key = keys.first else {
            return .invalid("A stage needs exactly one operator.", position: nil)
        }
        guard key.hasPrefix("$") else {
            return .invalid("“\(key)” is not a stage operator — stage keys start with $.", position: nil)
        }
        return .valid(document, operatorName: key)
    }

    /// First `$identifier` in the text, used for the card label while the body is unparseable.
    static func scanOperatorName(_ text: String) -> String? {
        guard let dollar = text.firstIndex(of: "$") else { return nil }
        var name = "$"
        var index = text.index(after: dollar)
        while index < text.endIndex, text[index].isLetter || text[index].isNumber {
            name.append(text[index])
            index = text.index(after: index)
        }
        return name.count > 1 ? name : nil
    }
}

// MARK: - Write target

/// Where a `$out` / `$merge` stage sends its output — the namespace named in the AGG-5 warning.
struct AggregationWriteTarget: Equatable, Hashable {
    /// `$out` or `$merge`.
    let stage: String
    let database: String
    let collection: String

    var namespace: String { "\(database).\(collection)" }
}

// MARK: - Pipeline

/// The whole builder document: an ordered list of stages plus everything derived from it.
///
/// Deliberately a value type with no server access, so the compile / round-trip / write-detection
/// rules can be unit-tested without a connection.
struct AggregationPipeline: Equatable {

    var stages: [AggregationStage]

    init(stages: [AggregationStage] = []) {
        self.stages = stages
    }

    // MARK: Enabled subset

    var enabledStages: [AggregationStage] { stages.filter(\.isEnabled) }

    var isEmpty: Bool { enabledStages.isEmpty }

    /// The first enabled stage that does not parse, with its position in ``stages``.
    var firstInvalidEnabled: (index: Int, stage: AggregationStage, status: AggregationStageStatus)? {
        for (index, stage) in stages.enumerated() where stage.isEnabled {
            let status = stage.status
            if !status.isValid { return (index, stage, status) }
        }
        return nil
    }

    /// Compiled documents for every enabled stage, or `nil` when one of them is broken.
    var compiled: [BSONDocument]? {
        var documents: [BSONDocument] = []
        for stage in stages where stage.isEnabled {
            guard let document = stage.status.document else { return nil }
            documents.append(document)
        }
        return documents
    }

    /// Compiled documents for every enabled stage **up to and including** `stageID` — the AGG-2
    /// per-stage preview pipeline. `nil` when any stage in that prefix is broken, or when the
    /// stage is disabled or unknown.
    func compiledPrefix(through stageID: UUID) -> [BSONDocument]? {
        var documents: [BSONDocument] = []
        var found = false
        for stage in stages {
            if stage.id == stageID {
                guard stage.isEnabled, let document = stage.status.document else { return nil }
                documents.append(document)
                found = true
                break
            }
            guard stage.isEnabled else { continue }
            guard let document = stage.status.document else { return nil }
            documents.append(document)
        }
        return found ? documents : nil
    }

    // MARK: Writes (AGG-5)

    /// Every `$out` / `$merge` target among the enabled stages, resolved against `database`.
    func writeTargets(defaultDatabase database: String) -> [AggregationWriteTarget] {
        stages.compactMap { stage in
            guard stage.isEnabled, let document = stage.status.document else { return nil }
            return AggregationPipeline.writeTarget(in: document, defaultDatabase: database)
        }
    }

    var writesToServer: Bool {
        stages.contains { $0.isEnabled && $0.writes }
    }

    /// Resolves a single stage document into its write target, or `nil` for a read stage.
    static func writeTarget(in document: BSONDocument, defaultDatabase database: String) -> AggregationWriteTarget? {
        guard let key = document.keys.first, AggregationOperator.writeOperators.contains(key) else { return nil }
        let value = document[key]

        if let name = value as? String {
            return AggregationWriteTarget(stage: key, database: database, collection: name)
        }
        guard let spec = value as? Document else { return nil }

        if key == "$out" {
            let collection = spec.string(atPath: "coll") ?? ""
            let db = spec.string(atPath: "db") ?? database
            guard !collection.isEmpty else { return nil }
            return AggregationWriteTarget(stage: key, database: db, collection: collection)
        }

        // $merge: `into` is either a name or `{ db, coll }`.
        if let name = spec["into"] as? String {
            return AggregationWriteTarget(stage: key, database: database, collection: name)
        }
        if let into = spec["into"] as? Document {
            let collection = into.string(atPath: "coll") ?? ""
            let db = into.string(atPath: "db") ?? database
            guard !collection.isEmpty else { return nil }
            return AggregationWriteTarget(stage: key, database: db, collection: collection)
        }
        return nil
    }

    /// MongoDB requires a write stage to be last. Returns the offending stage index when an
    /// enabled `$out`/`$merge` has enabled stages after it, so the UI can say so before the
    /// server does.
    var misplacedWriteStageIndex: Int? {
        let enabled = stages.enumerated().filter { $0.element.isEnabled }
        guard let position = enabled.firstIndex(where: { $0.element.writes }) else { return nil }
        guard position < enabled.count - 1 else { return nil }
        return enabled[position].offset
    }

    // MARK: Raw mode (AGG-3)

    /// The whole pipeline as one array literal, preserving each stage's own formatting.
    ///
    /// Disabled stages are included: raw mode is "the pipeline document", and dropping them would
    /// silently destroy work on every mode switch. Their enabled flags are restored on the way
    /// back by ``stages(fromRawText:preserving:)``.
    var rawText: String {
        guard !stages.isEmpty else { return "[\n\n]" }
        let bodies = stages.map { stage -> String in
            stage.text
                .split(separator: "\n", omittingEmptySubsequences: false)
                .map { $0.isEmpty ? "" : "  " + $0 }
                .joined(separator: "\n")
        }
        return "[\n" + bodies.joined(separator: ",\n") + "\n]"
    }

    /// Parses a raw array literal back into stages, keeping each element's verbatim source.
    ///
    /// `preserving` supplies the stages currently on screen: an element whose text is unchanged
    /// keeps its identity and its enable flag, which is what makes a raw ⇄ stage round trip
    /// lossless (AGG-3).
    static func stages(
        fromRawText text: String,
        preserving previous: [AggregationStage] = []
    ) throws -> [AggregationStage] {
        // Validates the array as a whole first, so the reported error is the parser's own.
        _ = try BSONBridge.parseRelaxedPipeline(text)
        let sources = try AggregationRawSplitter.elements(of: text)

        var remaining = previous
        return sources.map { source in
            // `rawText` indents every stage by two spaces to sit inside the array. Undoing that
            // here is what makes the round trip byte-for-byte lossless for multi-line stages, and
            // therefore what lets an unchanged stage keep its id (and its open preview).
            let normalised = AggregationRawSplitter.dedented(source)
            if let index = remaining.firstIndex(where: {
                AggregationRawSplitter.dedented($0.text) == normalised
            }) {
                let old = remaining.remove(at: index)
                return AggregationStage(id: old.id, text: normalised, isEnabled: old.isEnabled)
            }
            return AggregationStage(text: normalised)
        }
    }

    // MARK: Editing

    mutating func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        stages.move(fromOffsets: source, toOffset: destination)
    }

    mutating func remove(id: UUID) {
        stages.removeAll { $0.id == id }
    }

    mutating func insert(_ stage: AggregationStage, after id: UUID?) {
        guard let id, let index = stages.firstIndex(where: { $0.id == id }) else {
            stages.append(stage)
            return
        }
        stages.insert(stage, at: index + 1)
    }

    func index(of id: UUID) -> Int? { stages.firstIndex { $0.id == id } }
}

// MARK: - Raw splitter

/// Splits an array literal into the verbatim source of each top-level element.
///
/// `BSONBridge.parseRelaxedPipeline` gives the *values*; re-serialising those would reformat the
/// user's text on every mode switch. This keeps the characters they typed, which is what AGG-3's
/// round-trip requirement actually means.
enum AggregationRawSplitter {

    /// Trims the element and removes the indentation the array literal added to its continuation
    /// lines, without touching relative indentation inside the stage.
    static func dedented(_ source: String) -> String {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = trimmed.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard lines.count > 1 else { return trimmed }

        let tail = lines.dropFirst()
        let indents = tail
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { $0.prefix { $0 == " " || $0 == "\t" }.count }
        guard let common = indents.min(), common > 0 else { return trimmed }

        let rebuilt = [lines[0]] + tail.map { line -> String in
            line.count >= common ? String(line.dropFirst(common)) : line.trimmingCharacters(in: .whitespaces)
        }
        return rebuilt.joined(separator: "\n")
    }

    static func elements(of text: String) throws -> [String] {
        let characters = Array(text)
        var index = 0

        func skipTrivia() {
            while index < characters.count {
                let character = characters[index]
                if character.isWhitespace {
                    index += 1
                } else if character == "/", index + 1 < characters.count, characters[index + 1] == "/" {
                    while index < characters.count, characters[index] != "\n" { index += 1 }
                } else if character == "/", index + 1 < characters.count, characters[index + 1] == "*" {
                    index += 2
                    while index + 1 < characters.count, !(characters[index] == "*" && characters[index + 1] == "/") {
                        index += 1
                    }
                    index = min(index + 2, characters.count)
                } else {
                    return
                }
            }
        }

        skipTrivia()
        guard index < characters.count, characters[index] == "[" else {
            throw KalakiError.parse("Expected an array, for example [ ]", position: index)
        }
        index += 1

        var elements: [String] = []
        var depth = 0
        var start = index
        var quote: Character?
        var escaped = false

        func append(from lower: Int, to upper: Int) {
            let slice = String(characters[lower ..< max(lower, upper)])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !slice.isEmpty { elements.append(slice) }
        }

        while index < characters.count {
            let character = characters[index]

            if let open = quote {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == open {
                    quote = nil
                }
                index += 1
                continue
            }

            switch character {
            case "\"", "'":
                quote = character
                index += 1
            case "{", "[", "(":
                depth += 1
                index += 1
            case "}", ")":
                depth -= 1
                index += 1
            case "]":
                if depth == 0 {
                    append(from: start, to: index)
                    return elements
                }
                depth -= 1
                index += 1
            case ",":
                if depth == 0 {
                    append(from: start, to: index)
                    index += 1
                    start = index
                } else {
                    index += 1
                }
            case "/":
                if index + 1 < characters.count, characters[index + 1] == "/" {
                    while index < characters.count, characters[index] != "\n" { index += 1 }
                } else if index + 1 < characters.count, characters[index + 1] == "*" {
                    index += 2
                    while index + 1 < characters.count, !(characters[index] == "*" && characters[index + 1] == "/") {
                        index += 1
                    }
                    index = min(index + 2, characters.count)
                } else {
                    index += 1
                }
            default:
                index += 1
            }
        }

        throw KalakiError.parse("The pipeline array is not closed — add a ]", position: characters.count)
    }
}
