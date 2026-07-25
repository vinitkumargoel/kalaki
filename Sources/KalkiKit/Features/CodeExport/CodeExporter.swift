import Foundation
import MongoKitten

// MARK: - Normalised find

/// A ``QuerySpec`` with the "unset" spellings collapsed, so six builders do not each have to
/// decide whether an empty projection document means "project nothing" or "no projection".
struct CodeFindPlan: Equatable {

    var filter: BSONDocument
    var projection: BSONDocument?
    var sort: BSONDocument?
    var skip: Int
    var limit: Int
    var collation: BSONDocument?
    var maxTimeMS: Int?

    init(_ spec: QuerySpec) {
        filter = spec.filter ?? Document()
        projection = CodeFindPlan.present(spec.projection)
        sort = CodeFindPlan.present(spec.sort)
        skip = max(0, spec.skip)
        limit = max(0, spec.limit)
        collation = CodeFindPlan.present(spec.collation)
        maxTimeMS = spec.maxTimeMS.flatMap { $0 > 0 ? $0 : nil }
    }

    /// An empty document and a missing one mean the same thing for every modifier, and emitting
    /// `.sort({})` would be noise the user has to delete by hand.
    private static func present(_ document: BSONDocument?) -> BSONDocument? {
        guard let document, !document.isEmpty else { return nil }
        return document
    }
}

// MARK: - Exporter

/// Turns a query or a pipeline into source a developer can paste into a real project.
///
/// The whole feature is pure computation over BSON: no session, no server, no main actor. That is
/// deliberate — it is the only way the six language back ends can be held to the standard this
/// feature needs, which is that every snippet parses *and* still means what the user selected.
enum CodeExporter {

    // MARK: Entry points

    static func render(_ request: CodeExportRequest) -> CodeExportResult {
        guard !request.source.isEmpty else {
            // An aggregation with no compiled stages. Emitting `aggregate([])` would be a valid
            // program that quietly means "read the whole collection", which is not what the user
            // has in front of them.
            let comment = request.language.lineComment
            return CodeExportResult(
                code: comment + " Nothing to export yet: this pipeline has no stages.\n",
                notes: ["Add at least one stage to the pipeline, then export it."]
            )
        }

        let writer = CodeLiteralWriter(language: request.language)
        let uri = redactedURI(request.connectionURI)

        // The body is rendered before the header on purpose: which driver symbols and standard
        // library packages the import block needs is not knowable until the literals have been
        // written, and Go refuses to compile with an unused import.
        let lines: [String]
        switch request.language {
        case .mongosh: lines = mongoshLines(request, uri: uri, writer: writer)
        case .node: lines = nodeLines(request, uri: uri, writer: writer)
        case .python: lines = pythonLines(request, uri: uri, writer: writer)
        case .java: lines = javaLines(request, uri: uri, writer: writer)
        case .go: lines = goLines(request, uri: uri, writer: writer)
        case .swift: lines = swiftLines(request, uri: uri, writer: writer)
        }

        return CodeExportResult(code: lines.joined(separator: "\n") + "\n", notes: writer.notes)
    }

    /// The snippet on its own, for callers that have already decided to ignore the notes — the
    /// self-tests and the clipboard, mostly.
    static func code(_ request: CodeExportRequest) -> String { render(request).code }

    /// What the save panel should propose. Java and Swift are not free choices: `javac` requires
    /// the file to be named after its public class, and `@main` is illegal in a `main.swift`.
    static func suggestedFileName(for request: CodeExportRequest) -> String {
        switch request.language {
        case .java, .swift:
            return "KalkiQuery." + request.language.fileExtension
        case .go:
            return "main.go"
        case .mongosh, .node, .python:
            let stem = request.source.collection.isEmpty ? "query" : identifierStem(request.source.collection)
            return stem + "-" + request.source.kindWord + "." + request.language.fileExtension
        }
    }

    /// A collection name reduced to something a file system and a human both accept.
    private static func identifierStem(_ text: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        let mapped = text.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" }
        let squashed = String(mapped).split(separator: "-", omittingEmptySubsequences: true).joined(separator: "-")
        return squashed.isEmpty ? "query" : squashed
    }

    // MARK: - Password redaction

    /// Replaces the password in a connection string with the literal `<password>` (NFR-4).
    ///
    /// Generated code is pasted into tickets, chats and gists — that is the entire point of the
    /// button — so a real secret must never reach the output. Every URI the exporter sees goes
    /// through here, including one a caller hands over with a live password already in it, so the
    /// guarantee does not depend on the call site getting it right.
    ///
    /// A URI that carries a username but no password comes back with `:<password>` appended, which
    /// turns the profile's stripped URI into a fill-in-the-blank template rather than a string
    /// that authenticates as nobody.
    static func redactedURI(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty URI would render as `MongoClient("")`, which fails with a confusing parse error
        // rather than an obvious "fill this in".
        guard !trimmed.isEmpty else { return "mongodb://localhost:27017" }

        guard let scheme = trimmed.range(of: "://") else { return trimmed }
        let authorityStart = scheme.upperBound
        let authorityEnd = trimmed[authorityStart...].firstIndex(where: { $0 == "/" || $0 == "?" })
            ?? trimmed.endIndex
        let authority = trimmed[authorityStart ..< authorityEnd]

        // The last `@` wins: a password may legally contain one, a host may not.
        guard let separator = authority.lastIndex(of: "@") else { return trimmed }
        let userInfo = authority[authority.startIndex ..< separator]
        guard !userInfo.isEmpty else { return trimmed }

        let user = userInfo.firstIndex(of: ":").map { userInfo[userInfo.startIndex ..< $0] } ?? userInfo
        return String(trimmed[trimmed.startIndex ..< authorityStart])
            + user + ":<password>"
            + String(authority[separator...])
            + String(trimmed[authorityEnd...])
    }

    /// Rewrites the URI so its path names `database`, keeping the query string.
    ///
    /// Only MongoKitten needs this — `MongoDatabase.connect(to:)` takes the database from the URI
    /// rather than from a separate call — but it is written here because it has to run *after*
    /// redaction: re-rendering through `MongoURI` would percent-encode `<password>` into
    /// `%3Cpassword%3E` and hand the user a snippet that authenticates with the literal text.
    static func uriNaming(_ redacted: String, database: String) -> String {
        guard !database.isEmpty, let scheme = redacted.range(of: "://") else { return redacted }
        let authorityEnd = redacted[scheme.upperBound...].firstIndex(where: { $0 == "/" || $0 == "?" })
            ?? redacted.endIndex

        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        let encoded = database.addingPercentEncoding(withAllowedCharacters: allowed) ?? database

        let head = String(redacted[redacted.startIndex ..< authorityEnd]) + "/" + encoded
        guard authorityEnd < redacted.endIndex else { return head }
        if redacted[authorityEnd] == "?" { return head + String(redacted[authorityEnd...]) }

        // There is already a path; drop it and keep any query string that followed.
        let afterSlash = redacted.index(after: authorityEnd)
        guard let question = redacted[afterSlash...].firstIndex(of: "?") else { return head }
        return head + String(redacted[question...])
    }

    // MARK: - Shared shaping

    /// The two comment lines every snippet opens with, plus the reminder that the URI is a
    /// template rather than a working credential.
    static func header(_ request: CodeExportRequest, uri: String) -> [String] {
        let comment = request.language.lineComment
        var lines = [
            "\(comment) \(request.source.namespace) · \(request.source.kindText)",
            "\(comment) Generated by Kalki · \(request.language.driverNote)",
        ]
        if request.includeBoilerplate, uri.contains("<password>") {
            lines.append("\(comment) Replace <password> before running — Kalki never writes a secret into generated code.")
        }
        return lines
    }

    /// `head(a, b)` when that fits on one line, otherwise one argument per line.
    ///
    /// Arguments must already have been rendered at `indent + 1`, which costs nothing in the
    /// one-line case: a value that fits inline is a single line at any indentation.
    static func call(
        _ head: String,
        _ arguments: [String],
        indent: Int,
        writer: CodeLiteralWriter
    ) -> String {
        guard !arguments.isEmpty else { return head + "()" }

        let oneLine = head + "(" + arguments.joined(separator: ", ") + ")"
        if !oneLine.contains("\n"), oneLine.count + writer.indentation(indent).count <= 96 {
            return oneLine
        }

        // Python and Go both want the trailing comma; Java forbids it and Swift 5.10 does not
        // accept it either.
        let tail: String
        switch writer.language {
        case .python, .go: tail = ",\n"
        case .mongosh, .node, .java, .swift: tail = "\n"
        }
        return head + "(\n"
            + arguments.map { writer.indentation(indent + 1) + $0 }.joined(separator: ",\n")
            + tail + writer.indentation(indent) + ")"
    }

    /// The pipeline as this language spells an array of documents.
    static func pipelineLiteral(
        _ stages: [BSONDocument],
        indent: Int,
        writer: CodeLiteralWriter
    ) -> String {
        let inner = writer.indentation(indent + 1)
        let outer = writer.indentation(indent)
        let elements = stages.map { inner + writer.value($0, indent: indent + 1) }

        switch writer.language {
        case .mongosh, .node, .python, .swift:
            return "[\n" + elements.joined(separator: ",\n") + ",\n" + outer + "]"
        case .java:
            return "Arrays.asList(\n" + elements.joined(separator: ",\n") + "\n" + outer + ")"
        case .go:
            return "mongo.Pipeline{\n" + elements.joined(separator: ",\n") + ",\n" + outer + "}"
        }
    }

    /// Best-effort numeric read of a collation option, which the server accepts as int32, int64 or
    /// double depending on how it was written.
    static func intValue(_ value: Primitive?) -> Int? {
        switch value {
        case let number as Int: return number
        case let number as Int32: return Int(number)
        case let number as Double: return Int(number)
        default: return nil
        }
    }

    static func boolValue(_ value: Primitive?) -> Bool? {
        switch value {
        case let flag as Bool: return flag
        case let number as Int: return number != 0
        case let number as Int32: return number != 0
        default: return nil
        }
    }

    /// The one sentence every back end uses when a collation option does not survive the trip.
    static func noteUnsupportedCollation(_ key: String, writer: CodeLiteralWriter) {
        writer.note("The \(writer.language.title) driver has no setting for the collation option "
                    + "\"\(key)\", so it was left out of the snippet.")
    }

    // MARK: - mongosh

    private static func mongoshLines(
        _ request: CodeExportRequest,
        uri: String,
        writer: CodeLiteralWriter
    ) -> [String] {
        let accessor = "db.getCollection(\(writer.stringLiteral(request.source.collection)))"
        var statement: String

        switch request.source {
        case .find(let spec):
            let plan = CodeFindPlan(spec)
            var arguments = [writer.value(plan.filter, indent: 1)]
            if let projection = plan.projection {
                arguments.append(writer.value(projection, indent: 1))
            }
            statement = call(accessor + ".find", arguments, indent: 0, writer: writer)

            let step = writer.indentation(1)
            if let sort = plan.sort { statement += "\n\(step).sort(\(writer.value(sort, indent: 1)))" }
            if plan.skip > 0 { statement += "\n\(step).skip(\(plan.skip))" }
            if plan.limit > 0 { statement += "\n\(step).limit(\(plan.limit))" }
            if let collation = plan.collation {
                statement += "\n\(step).collation(\(writer.value(collation, indent: 1)))"
            }
            if let budget = plan.maxTimeMS { statement += "\n\(step).maxTimeMS(\(budget))" }

        case .aggregate(_, _, let pipeline):
            statement = accessor + ".aggregate(" + pipelineLiteral(pipeline, indent: 0, writer: writer) + ")"
        }

        var lines = header(request, uri: uri)
        if request.includeBoilerplate {
            lines.append("\(request.language.lineComment) Run with: mongosh \(writer.stringLiteral(uri))")
            lines.append("")
            lines.append("use(\(writer.stringLiteral(request.source.database)));")
            lines.append("")
        }
        lines.append(statement + ";")
        return lines
    }

    // MARK: - Node.js

    private static func nodeLines(
        _ request: CodeExportRequest,
        uri: String,
        writer: CodeLiteralWriter
    ) -> [String] {
        let indent = request.includeBoilerplate ? 1 : 0
        var body: [String] = []

        if request.includeBoilerplate {
            body.append("await client.connect();")
            body.append("const collection = client"
                        + ".db(\(writer.stringLiteral(request.source.database)))"
                        + ".collection(\(writer.stringLiteral(request.source.collection)));")
            body.append("")
        }

        switch request.source {
        case .find(let spec):
            let plan = CodeFindPlan(spec)
            var options: [String] = []
            if let projection = plan.projection {
                options.append("projection: \(writer.value(projection, indent: indent + 1))")
            }
            if let sort = plan.sort { options.append("sort: \(writer.value(sort, indent: indent + 1))") }
            if plan.skip > 0 { options.append("skip: \(plan.skip)") }
            if plan.limit > 0 { options.append("limit: \(plan.limit)") }
            if let collation = plan.collation {
                options.append("collation: \(writer.value(collation, indent: indent + 1))")
            }
            if let budget = plan.maxTimeMS { options.append("maxTimeMS: \(budget)") }

            var arguments = [writer.value(plan.filter, indent: indent + 1)]
            if !options.isEmpty {
                // The options object is the second argument, so it lives one level in from the
                // call itself — the same level its own values were rendered at.
                arguments.append(objectLiteral(options, indent: indent + 1, writer: writer))
            }
            let expression = call("collection.find", arguments, indent: indent, writer: writer)
            body.append(request.includeBoilerplate ? "const cursor = \(expression);" : expression)

        case .aggregate(_, _, let pipeline):
            let expression = "collection.aggregate("
                + pipelineLiteral(pipeline, indent: indent, writer: writer) + ")"
            body.append(request.includeBoilerplate ? "const cursor = \(expression);" : expression)
        }

        guard request.includeBoilerplate else {
            return header(request, uri: uri) + body
        }

        body.append("")
        body.append("for await (const document of cursor) {")
        body.append(writer.indentation(1) + "console.log(document);")
        body.append("}")

        var lines = header(request, uri: uri)
        lines.append("import { \(nodeSymbols(writer).joined(separator: ", ")) } from \"mongodb\";")
        lines.append("")
        lines.append("const uri = \(writer.stringLiteral(uri));")
        lines.append("const client = new MongoClient(uri);")
        lines.append("")
        lines.append("try {")
        lines.append(contentsOf: body.map { $0.isEmpty ? "" : writer.indentation(1) + $0 })
        lines.append("} finally {")
        lines.append(writer.indentation(1) + "await client.close();")
        lines.append("}")
        return lines
    }

    /// The named imports the rendered literals actually reached for, sorted so the same query
    /// always produces the same first line.
    private static func nodeSymbols(_ writer: CodeLiteralWriter) -> [String] {
        var symbols: Set<String> = ["MongoClient"]
        if writer.uses(.objectID) { symbols.insert("ObjectId") }
        if writer.uses(.decimal128) { symbols.insert("Decimal128") }
        if writer.uses(.binary) { symbols.insert("Binary") }
        if writer.uses(.regex) { symbols.insert("BSONRegExp") }
        if writer.uses(.timestamp) { symbols.insert("Timestamp") }
        if writer.uses(.minMaxKey) { symbols.formUnion(["MinKey", "MaxKey"]) }
        if writer.uses(.javaScript) { symbols.insert("Code") }
        if writer.uses(.int64) { symbols.insert("Long") }
        if writer.uses(.double) { symbols.insert("Double") }
        return symbols.sorted()
    }

    /// `{ a: 1, b: 2 }`, broken across lines when it gets long.
    private static func objectLiteral(
        _ parts: [String],
        indent: Int,
        writer: CodeLiteralWriter
    ) -> String {
        let oneLine = "{ " + parts.joined(separator: ", ") + " }"
        if !oneLine.contains("\n"), oneLine.count + writer.indentation(indent).count <= 96 {
            return oneLine
        }
        return "{\n"
            + parts.map { writer.indentation(indent + 1) + $0 }.joined(separator: ",\n")
            + ",\n" + writer.indentation(indent) + "}"
    }

    // MARK: - Python

    private static func pythonLines(
        _ request: CodeExportRequest,
        uri: String,
        writer: CodeLiteralWriter
    ) -> [String] {
        let indent = request.includeBoilerplate ? 1 : 0
        var body: [String] = []

        if request.includeBoilerplate {
            body.append("collection = client[\(writer.stringLiteral(request.source.database))]"
                        + "[\(writer.stringLiteral(request.source.collection))]")
            body.append("")
        }

        switch request.source {
        case .find(let spec):
            let plan = CodeFindPlan(spec)
            var arguments = ["filter=\(writer.value(plan.filter, indent: indent + 1))"]
            if let projection = plan.projection {
                arguments.append("projection=\(writer.value(projection, indent: indent + 1))")
            }
            if let sort = plan.sort {
                arguments.append("sort=\(pythonSort(sort, indent: indent + 1, writer: writer))")
            }
            if plan.skip > 0 { arguments.append("skip=\(plan.skip)") }
            if plan.limit > 0 { arguments.append("limit=\(plan.limit)") }
            if let collation = plan.collation {
                arguments.append("collation=\(writer.value(collation, indent: indent + 1))")
            }
            if let budget = plan.maxTimeMS { arguments.append("max_time_ms=\(budget)") }

            let expression = call("collection.find", arguments, indent: indent, writer: writer)
            body.append(request.includeBoilerplate ? "cursor = \(expression)" : expression)

        case .aggregate(_, _, let pipeline):
            let expression = "collection.aggregate("
                + pipelineLiteral(pipeline, indent: indent, writer: writer) + ")"
            body.append(request.includeBoilerplate ? "cursor = \(expression)" : expression)
        }

        guard request.includeBoilerplate else {
            return header(request, uri: uri) + body
        }

        body.append("")
        body.append("for document in cursor:")
        body.append(writer.indentation(1) + "print(document)")

        var lines = header(request, uri: uri)
        lines.append("")
        lines.append(contentsOf: pythonImports(writer))
        lines.append("")
        lines.append("uri = \(writer.stringLiteral(uri))")
        lines.append("client = MongoClient(uri)")
        lines.append("try:")
        lines.append(contentsOf: body.map { $0.isEmpty ? "" : writer.indentation(1) + $0 })
        lines.append("finally:")
        lines.append(writer.indentation(1) + "client.close()")
        return lines
    }

    /// PyMongo takes a sort as a list of `(key, direction)` pairs; a dict would lose the ordering
    /// on older interpreters and reads as a mistake on newer ones.
    private static func pythonSort(
        _ sort: BSONDocument,
        indent: Int,
        writer: CodeLiteralWriter
    ) -> String {
        let entries = sort.pairs.map { pair in
            "(\(writer.stringLiteral(pair.key)), \(writer.value(pair.value, indent: indent + 1)))"
        }
        return "[" + entries.joined(separator: ", ") + "]"
    }

    private static func pythonImports(_ writer: CodeLiteralWriter) -> [String] {
        var lines: [String] = []
        if writer.uses(.binary) { lines.append("from base64 import b64decode") }

        var bson: Set<String> = []
        if writer.uses(.objectID) { bson.insert("ObjectId") }
        if writer.uses(.decimal128) { bson.insert("Decimal128") }
        if writer.uses(.binary) { bson.insert("Binary") }
        if writer.uses(.regex) { bson.insert("Regex") }
        if writer.uses(.timestamp) { bson.insert("Timestamp") }
        if writer.uses(.minMaxKey) { bson.formUnion(["MinKey", "MaxKey"]) }
        if writer.uses(.javaScript) { bson.insert("Code") }
        if writer.uses(.int64) { bson.insert("Int64") }
        if !bson.isEmpty { lines.append("from bson import " + bson.sorted().joined(separator: ", ")) }

        if writer.uses(.date) { lines.append("from datetime import datetime, timezone") }
        lines.append("from pymongo import MongoClient")
        return lines
    }
}

// MARK: - Naming

extension CodeExportSource {
    /// `find` / `aggregate`, without the stage count — for file names.
    var kindWord: String {
        switch self {
        case .find: return "find"
        case .aggregate: return "aggregate"
        }
    }
}
