import Foundation
import MongoKitten

// The three targets that have to satisfy a compiler rather than an interpreter. They share this
// file because they share the problem: an import that is missing, unused or misspelled is a build
// error, not a warning, so each one computes its preamble from what the literals turned out to
// need instead of shipping a fixed block and hoping.

extension CodeExporter {

    // MARK: - Java

    static func javaLines(
        _ request: CodeExportRequest,
        uri: String,
        writer: CodeLiteralWriter
    ) -> [String] {
        // Inside `class` → `main` → try-with-resources.
        let indent = request.includeBoilerplate ? 3 : 0
        let step = writer.indentation(indent)
        // Java's continuation indent is two levels, which keeps a method chain visually distinct
        // from the `.append(…)` lines of the document literal it is chained onto.
        let chain = writer.indentation(indent + 2)

        var imports: Set<String> = []
        var body: [String] = []

        switch request.source {
        case .find(let spec):
            let plan = CodeFindPlan(spec)
            guard request.includeBoilerplate else {
                return header(request, uri: uri) + [writer.value(plan.filter, indent: 0)]
            }

            // Hoisted rather than inlined: a multi-line `new Document(…).append(…)` sitting inside
            // `collection.find(…)` reads as one run-on expression.
            body.append("Document filter = \(writer.value(plan.filter, indent: indent));")
            if let projection = plan.projection {
                body.append("Document projection = \(writer.value(projection, indent: indent));")
            }
            if let sort = plan.sort {
                body.append("Document sort = \(writer.value(sort, indent: indent));")
            }
            body.append("")

            var statement = "FindIterable<Document> results = collection.find(filter)"
            if plan.projection != nil { statement += "\n\(chain).projection(projection)" }
            if plan.sort != nil { statement += "\n\(chain).sort(sort)" }
            if plan.skip > 0 { statement += "\n\(chain).skip(\(plan.skip))" }
            if plan.limit > 0 { statement += "\n\(chain).limit(\(plan.limit))" }
            if let collation = plan.collation {
                statement += "\n\(chain).collation("
                    + javaCollation(collation, writer: writer, imports: &imports) + ")"
            }
            if let budget = plan.maxTimeMS {
                imports.insert("java.util.concurrent.TimeUnit")
                statement += "\n\(chain).maxTime(\(budget), TimeUnit.MILLISECONDS)"
            }
            body.append(statement + ";")
            imports.insert("com.mongodb.client.FindIterable")

        case .aggregate(_, _, let pipeline):
            let literal = pipelineLiteral(pipeline, indent: indent, writer: writer)
            guard request.includeBoilerplate else {
                return header(request, uri: uri) + [pipelineLiteral(pipeline, indent: 0, writer: writer)]
            }
            body.append("AggregateIterable<Document> results = collection.aggregate(\(literal));")
            imports.insert("com.mongodb.client.AggregateIterable")
        }

        body.append("")
        body.append("for (Document document : results) {")
        body.append(writer.indentation(1) + "System.out.println(document.toJson());")
        body.append("}")

        var lines = header(request, uri: uri)
        lines.append("")
        lines.append(contentsOf: javaImports(writer, body: body, extra: imports).map { "import \($0);" })
        lines.append("")
        lines.append("public final class KalkiQuery {")
        lines.append("")
        lines.append(writer.indentation(1) + "public static void main(String[] args) {")
        lines.append(writer.indentation(2) + "String uri = \(writer.stringLiteral(uri));")
        lines.append("")
        lines.append(writer.indentation(2)
                     + "try (MongoClient client = MongoClients.create(new ConnectionString(uri))) {")
        lines.append(step + "MongoDatabase database = client.getDatabase("
                     + writer.stringLiteral(request.source.database) + ");")
        lines.append(step + "MongoCollection<Document> collection = database.getCollection("
                     + writer.stringLiteral(request.source.collection) + ");")
        lines.append("")
        lines.append(contentsOf: body.map { $0.isEmpty ? "" : step + $0 })
        lines.append(writer.indentation(2) + "}")
        lines.append(writer.indentation(1) + "}")
        lines.append("}")
        return lines
    }

    /// `Collation.builder()…build()`, because `FindIterable.collation` takes a `Collation` object
    /// and will not accept the raw document the query bar holds.
    private static func javaCollation(
        _ document: BSONDocument,
        writer: CodeLiteralWriter,
        imports: inout Set<String>
    ) -> String {
        imports.insert("com.mongodb.client.model.Collation")
        var calls: [String] = []

        for pair in document.pairs {
            switch pair.key {
            case "locale":
                guard let text = pair.value as? String else { break }
                calls.append(".locale(\(writer.stringLiteral(text)))")
            case "caseLevel":
                guard let flag = boolValue(pair.value) else { break }
                calls.append(".caseLevel(\(flag))")
            case "numericOrdering":
                guard let flag = boolValue(pair.value) else { break }
                calls.append(".numericOrdering(\(flag))")
            case "normalization":
                guard let flag = boolValue(pair.value) else { break }
                calls.append(".normalization(\(flag))")
            case "backwards":
                guard let flag = boolValue(pair.value) else { break }
                calls.append(".backwards(\(flag))")
            case "strength":
                guard let number = intValue(pair.value) else { break }
                imports.insert("com.mongodb.client.model.CollationStrength")
                calls.append(".collationStrength(CollationStrength.fromInt(\(number)))")
            case "caseFirst":
                guard let text = pair.value as? String else { break }
                imports.insert("com.mongodb.client.model.CollationCaseFirst")
                calls.append(".collationCaseFirst(CollationCaseFirst.fromString(\(writer.stringLiteral(text))))")
            case "alternate":
                guard let text = pair.value as? String else { break }
                imports.insert("com.mongodb.client.model.CollationAlternate")
                calls.append(".collationAlternate(CollationAlternate.fromString(\(writer.stringLiteral(text))))")
            case "maxVariable":
                guard let text = pair.value as? String else { break }
                imports.insert("com.mongodb.client.model.CollationMaxVariable")
                calls.append(".collationMaxVariable(CollationMaxVariable.fromString(\(writer.stringLiteral(text))))")
            default:
                noteUnsupportedCollation(pair.key, writer: writer)
            }
        }

        return "Collation.builder()" + calls.joined() + ".build()"
    }

    private static func javaImports(
        _ writer: CodeLiteralWriter,
        body: [String],
        extra: Set<String>
    ) -> [String] {
        var names: Set<String> = extra
        names.formUnion([
            "com.mongodb.ConnectionString",
            "com.mongodb.client.MongoClient",
            "com.mongodb.client.MongoClients",
            "com.mongodb.client.MongoCollection",
            "com.mongodb.client.MongoDatabase",
            "org.bson.Document",
        ])

        // `Arrays.asList` shows up for BSON arrays anywhere in the payload, which is easier to
        // read off the rendered text than to thread back through the writer.
        if body.contains(where: { $0.contains("Arrays.asList") }) { names.insert("java.util.Arrays") }

        if writer.uses(.objectID) { names.insert("org.bson.types.ObjectId") }
        if writer.uses(.decimal128) { names.insert("org.bson.types.Decimal128") }
        if writer.uses(.binary) { names.formUnion(["org.bson.types.Binary", "java.util.Base64"]) }
        if writer.uses(.date) { names.insert("java.util.Date") }
        if writer.uses(.regex) { names.insert("org.bson.BsonRegularExpression") }
        if writer.uses(.timestamp) { names.insert("org.bson.BsonTimestamp") }
        if writer.uses(.minMaxKey) { names.formUnion(["org.bson.types.MinKey", "org.bson.types.MaxKey"]) }
        if writer.uses(.javaScript) {
            names.formUnion([
                "org.bson.BsonDocument",
                "org.bson.BsonJavaScript",
                "org.bson.BsonJavaScriptWithScope",
            ])
        }
        return names.sorted()
    }

    // MARK: - Go

    static func goLines(
        _ request: CodeExportRequest,
        uri: String,
        writer: CodeLiteralWriter
    ) -> [String] {
        let indent = request.includeBoilerplate ? 1 : 0
        let step = writer.indentation(indent)
        var needsTime = false
        var body: [String] = []

        switch request.source {
        case .find(let spec):
            let plan = CodeFindPlan(spec)
            guard request.includeBoilerplate else {
                return header(request, uri: uri) + [writer.value(plan.filter, indent: 0)]
            }

            if let budget = plan.maxTimeMS {
                needsTime = true
                body.append("ctx, cancel := context.WithTimeout(context.Background(), "
                            + "\(budget)*time.Millisecond)")
                body.append("defer cancel()")
                writer.note("mongo-driver v2 removed SetMaxTime, so the \(budget) ms time budget "
                            + "is applied as a context deadline instead.")
            } else {
                body.append("ctx := context.Background()")
            }
            body.append("")
            body.append("filter := \(writer.value(plan.filter, indent: indent))")

            var setters: [String] = []
            if let projection = plan.projection {
                setters.append("SetProjection(\(writer.value(projection, indent: indent + 1)))")
            }
            if let sort = plan.sort {
                setters.append("SetSort(\(writer.value(sort, indent: indent + 1)))")
            }
            if plan.skip > 0 { setters.append("SetSkip(\(plan.skip))") }
            if plan.limit > 0 { setters.append("SetLimit(\(plan.limit))") }
            if let collation = plan.collation {
                setters.append("SetCollation(\(goCollation(collation, indent: indent + 1, writer: writer)))")
            }

            if setters.isEmpty {
                body.append("")
                body.append("cursor, err := collection.Find(ctx, filter)")
            } else {
                let inner = writer.indentation(indent + 1)
                body.append("opts := options.Find()." + "\n"
                            + setters.map { inner + $0 }.joined(separator: ".\n"))
                body.append("")
                body.append("cursor, err := collection.Find(ctx, filter, opts)")
            }

        case .aggregate(_, _, let pipeline):
            guard request.includeBoilerplate else {
                return header(request, uri: uri) + [pipelineLiteral(pipeline, indent: 0, writer: writer)]
            }
            body.append("ctx := context.Background()")
            body.append("")
            body.append("pipeline := \(pipelineLiteral(pipeline, indent: indent, writer: writer))")
            body.append("")
            body.append("cursor, err := collection.Aggregate(ctx, pipeline)")
        }

        body.append(contentsOf: goFatal(writer))
        body.append("defer cursor.Close(ctx)")
        body.append("")
        body.append("for cursor.Next(ctx) {")
        body.append(writer.indentation(1) + "fmt.Println(cursor.Current)")
        body.append("}")
        body.append("if err := cursor.Err(); err != nil {")
        body.append(writer.indentation(1) + "log.Fatal(err)")
        body.append("}")

        var lines = header(request, uri: uri)
        lines.append("")
        lines.append("package main")
        lines.append("")
        lines.append(contentsOf: goImports(writer, needsTime: needsTime))
        lines.append("")
        lines.append(contentsOf: goHelpers(writer))
        lines.append("func main() {")
        lines.append(step + "uri := \(writer.stringLiteral(uri))")
        lines.append("")
        lines.append(step + "client, err := mongo.Connect(options.Client().ApplyURI(uri))")
        lines.append(contentsOf: goFatal(writer).map { step + $0 })
        lines.append(step + "defer func() {")
        lines.append(writer.indentation(2) + "if err := client.Disconnect(context.Background()); err != nil {")
        lines.append(writer.indentation(3) + "log.Fatal(err)")
        lines.append(writer.indentation(2) + "}")
        lines.append(step + "}()")
        lines.append("")
        lines.append(step + "collection := client.Database(\(writer.stringLiteral(request.source.database)))"
                     + ".Collection(\(writer.stringLiteral(request.source.collection)))")
        lines.append("")
        lines.append(contentsOf: body.map { $0.isEmpty ? "" : step + $0 })
        lines.append("}")
        return lines
    }

    private static func goFatal(_ writer: CodeLiteralWriter) -> [String] {
        ["if err != nil {", writer.indentation(1) + "log.Fatal(err)", "}"]
    }

    /// `&options.Collation{…}`. Unknown keys are reported rather than dropped, because a collation
    /// the driver ignores is a query that sorts differently than the one the user ran.
    private static func goCollation(
        _ document: BSONDocument,
        indent: Int,
        writer: CodeLiteralWriter
    ) -> String {
        var fields: [String] = []
        for pair in document.pairs {
            switch pair.key {
            case "locale":
                guard let text = pair.value as? String else { break }
                fields.append("Locale: \(writer.stringLiteral(text))")
            case "caseLevel":
                guard let flag = boolValue(pair.value) else { break }
                fields.append("CaseLevel: \(flag)")
            case "caseFirst":
                guard let text = pair.value as? String else { break }
                fields.append("CaseFirst: \(writer.stringLiteral(text))")
            case "strength":
                guard let number = intValue(pair.value) else { break }
                fields.append("Strength: \(number)")
            case "numericOrdering":
                guard let flag = boolValue(pair.value) else { break }
                fields.append("NumericOrdering: \(flag)")
            case "alternate":
                guard let text = pair.value as? String else { break }
                fields.append("Alternate: \(writer.stringLiteral(text))")
            case "maxVariable":
                guard let text = pair.value as? String else { break }
                fields.append("MaxVariable: \(writer.stringLiteral(text))")
            case "normalization":
                guard let flag = boolValue(pair.value) else { break }
                fields.append("Normalization: \(flag)")
            case "backwards":
                guard let flag = boolValue(pair.value) else { break }
                fields.append("Backwards: \(flag)")
            default:
                noteUnsupportedCollation(pair.key, writer: writer)
            }
        }

        guard !fields.isEmpty else { return "&options.Collation{}" }
        let oneLine = "&options.Collation{" + fields.joined(separator: ", ") + "}"
        if oneLine.count + writer.indentation(indent).count <= 96 { return oneLine }
        return "&options.Collation{\n"
            + fields.map { writer.indentation(indent + 1) + $0 }.joined(separator: ",\n")
            + ",\n" + writer.indentation(indent) + "}"
    }

    private static func goImports(_ writer: CodeLiteralWriter, needsTime: Bool) -> [String] {
        var standard = ["\"context\"", "\"fmt\"", "\"log\""]
        if writer.uses(.nonFiniteDouble) { standard.append("\"math\"") }
        if needsTime || writer.uses(.date) { standard.append("\"time\"") }

        let driver = [
            "\"go.mongodb.org/mongo-driver/v2/bson\"",
            "\"go.mongodb.org/mongo-driver/v2/mongo\"",
            "\"go.mongodb.org/mongo-driver/v2/mongo/options\"",
        ]

        var lines = ["import ("]
        lines.append(contentsOf: standard.sorted().map { writer.indentation(1) + $0 })
        lines.append("")
        lines.append(contentsOf: driver.map { writer.indentation(1) + $0 })
        lines.append(")")
        return lines
    }

    /// `bson.ObjectIDFromHex` and `bson.ParseDecimal128` both return an error, and Go has no
    /// expression form that can unwrap one, so the values that need them get a helper.
    private static func goHelpers(_ writer: CodeLiteralWriter) -> [String] {
        var lines: [String] = []
        if writer.uses(.objectID) {
            lines.append("func mustObjectID(hex string) bson.ObjectID {")
            lines.append(writer.indentation(1) + "id, err := bson.ObjectIDFromHex(hex)")
            lines.append(writer.indentation(1) + "if err != nil {")
            lines.append(writer.indentation(2) + "log.Fatalf(\"invalid ObjectID %q: %v\", hex, err)")
            lines.append(writer.indentation(1) + "}")
            lines.append(writer.indentation(1) + "return id")
            lines.append("}")
            lines.append("")
        }
        if writer.uses(.decimal128) {
            lines.append("func mustDecimal128(text string) bson.Decimal128 {")
            lines.append(writer.indentation(1) + "value, err := bson.ParseDecimal128(text)")
            lines.append(writer.indentation(1) + "if err != nil {")
            lines.append(writer.indentation(2) + "log.Fatalf(\"invalid Decimal128 %q: %v\", text, err)")
            lines.append(writer.indentation(1) + "}")
            lines.append(writer.indentation(1) + "return value")
            lines.append("}")
            lines.append("")
        }
        return lines
    }

    // MARK: - Swift

    static func swiftLines(
        _ request: CodeExportRequest,
        uri: String,
        writer: CodeLiteralWriter
    ) -> [String] {
        // Inside `@main struct` → `static func main`.
        let indent = request.includeBoilerplate ? 2 : 0
        let step = writer.indentation(indent)
        let chain = writer.indentation(indent + 1)
        var body: [String] = []
        var needsRawStage = false

        switch request.source {
        case .find(let spec):
            let plan = CodeFindPlan(spec)
            guard request.includeBoilerplate else {
                return header(request, uri: uri) + [writer.value(plan.filter, indent: 0)]
            }

            var statement = "let query = collection.find(\(writer.value(plan.filter, indent: indent)))"
            if let projection = plan.projection {
                statement += "\n\(chain).project(\(writer.value(projection, indent: indent + 1)))"
            }
            if let sort = plan.sort {
                statement += "\n\(chain).sort(\(writer.value(sort, indent: indent + 1)))"
            }
            if plan.skip > 0 { statement += "\n\(chain).skip(\(plan.skip))" }
            if plan.limit > 0 { statement += "\n\(chain).limit(\(plan.limit))" }
            body.append(statement)

            if let collation = plan.collation {
                body.append("")
                body.append(contentsOf: swiftCollation(collation, writer: writer))
                body.append("query.command.collation = collation")
            }
            if let budget = plan.maxTimeMS {
                writer.note("MongoKitten 7's FindCommand has no maxTimeMS field, so the \(budget) ms "
                            + "time budget is missing from the Swift snippet.")
            }

            body.append("")
            body.append("for try await document in query {")
            body.append(writer.indentation(1) + "print(document)")
            body.append("}")

        case .aggregate(_, _, let pipeline):
            guard request.includeBoilerplate else {
                return header(request, uri: uri) + [pipelineLiteral(pipeline, indent: 0, writer: writer)]
            }
            needsRawStage = true
            body.append("let pipeline = collection.buildAggregate {")
            for stage in pipeline {
                body.append(writer.indentation(1)
                            + "RawStage(stage: \(writer.value(stage, indent: indent + 1)))")
            }
            body.append("}")
            body.append("")
            body.append("for try await document in pipeline {")
            body.append(writer.indentation(1) + "print(document)")
            body.append("}")
        }

        var lines = header(request, uri: uri)
        lines.append("// Save as KalkiQuery.swift — @main is not allowed in a file called main.swift.")
        lines.append("// Package.swift needs both products of the MongoKitten package:")
        lines.append("//   .product(name: \"MongoKitten\", package: \"MongoKitten\"),")
        lines.append("//   .product(name: \"MongoCore\", package: \"MongoKitten\"),")
        lines.append("")
        lines.append("import Foundation")
        lines.append("import MongoCore")
        lines.append("import MongoKitten")
        lines.append("")
        lines.append(contentsOf: swiftHelpers(writer, needsRawStage: needsRawStage))
        lines.append("@main")
        lines.append("struct KalkiQuery {")
        lines.append("")
        lines.append(writer.indentation(1) + "static func main() async throws {")
        // MongoKitten takes the database from the URI's path rather than from a separate call.
        lines.append(step + "let database = try await MongoDatabase.connect(to: "
                     + writer.stringLiteral(uriNaming(uri, database: request.source.database)) + ")")
        lines.append(step + "let collection = database["
                     + writer.stringLiteral(request.source.collection) + "]")
        lines.append("")
        lines.append(contentsOf: body.map { $0.isEmpty ? "" : step + $0 })
        lines.append(writer.indentation(1) + "}")
        lines.append("}")
        return lines
    }

    private static func swiftCollation(
        _ document: BSONDocument,
        writer: CodeLiteralWriter
    ) -> [String] {
        let locale = document["locale"] as? String
        var lines = ["var collation = Collation(locale: \(writer.stringLiteral(locale ?? "simple")))"]

        for pair in document.pairs {
            switch pair.key {
            case "locale":
                break
            case "caseLevel":
                guard let flag = boolValue(pair.value) else { break }
                lines.append("collation.caseLevel = \(flag)")
            case "caseFirst":
                guard let text = pair.value as? String else { break }
                // `CaseFirstOptions` is a closed enum, so an unknown spelling has to be reported
                // rather than guessed at.
                guard ["off", "lower", "upper"].contains(text) else {
                    writer.note("MongoKitten's Collation.CaseFirstOptions has no case "
                                + "\"\(text)\", so caseFirst was left out of the snippet.")
                    break
                }
                lines.append("collation.caseFirst = .\(text)")
            case "strength":
                guard let number = intValue(pair.value) else { break }
                lines.append("collation.strength = \(number)")
            case "numericOrdering":
                guard let flag = boolValue(pair.value) else { break }
                lines.append("collation.numericOrdering = \(flag)")
            case "alternate":
                guard let text = pair.value as? String else { break }
                lines.append("collation.alternate = \(writer.stringLiteral(text))")
            case "maxVariable":
                guard let text = pair.value as? String else { break }
                lines.append("collation.maxVariable = \(writer.stringLiteral(text))")
            case "normalization":
                guard let flag = boolValue(pair.value) else { break }
                lines.append("collation.normalization = \(flag)")
            case "backwards":
                guard let flag = boolValue(pair.value) else { break }
                lines.append("collation.backwards = \(flag)")
            default:
                noteUnsupportedCollation(pair.key, writer: writer)
            }
        }
        return lines
    }

    /// The preamble the generated Swift needs because BSON 8 keeps several initialisers internal.
    ///
    /// `Decimal128` in particular ships as a stub with no public initialiser, and emitting a
    /// `Double` in its place would silently change what the query matches — so the value is
    /// rebuilt from its own wire bytes, which is the one route the driver leaves open.
    private static func swiftHelpers(
        _ writer: CodeLiteralWriter,
        needsRawStage: Bool
    ) -> [String] {
        var lines: [String] = []

        if needsRawStage {
            lines.append("/// A pipeline stage written out verbatim, so the snippet matches the")
            lines.append("/// pipeline Kalki ran rather than a re-typed approximation of it.")
            lines.append("private struct RawStage: AggregateBuilderStage {")
            lines.append(writer.indentation(1) + "let stage: Document")
            lines.append(writer.indentation(1) + "var minimalVersionRequired: WireVersion? { nil }")
            lines.append("}")
            lines.append("")
        }

        if writer.uses(.objectID) {
            lines.append("private func objectID(_ hex: String) -> ObjectId {")
            lines.append(writer.indentation(1) + "guard let value = ObjectId(hex) else {")
            lines.append(writer.indentation(2) + "fatalError(\"not a valid ObjectId: \\(hex)\")")
            lines.append(writer.indentation(1) + "}")
            lines.append(writer.indentation(1) + "return value")
            lines.append("}")
            lines.append("")
        }

        if writer.uses(.decimal128) || writer.uses(.binary) {
            lines.append("/// Rebuilds a BSON value from its wire bytes — the only public route to the")
            lines.append("/// types whose initialisers the BSON package keeps internal.")
            lines.append("private func bsonValue(_ type: UInt8, _ payload: [UInt8]) -> Primitive {")
            lines.append(writer.indentation(1) + "var bytes: [UInt8] = [0, 0, 0, 0, type]")
            lines.append(writer.indentation(1) + "bytes.append(contentsOf: Array(\"v\".utf8))")
            lines.append(writer.indentation(1) + "bytes.append(0)")
            lines.append(writer.indentation(1) + "bytes.append(contentsOf: payload)")
            lines.append(writer.indentation(1) + "bytes.append(0)")
            lines.append(writer.indentation(1) + "let length = Int32(bytes.count)")
            lines.append(writer.indentation(1) + "for index in 0 ..< 4 {")
            lines.append(writer.indentation(2)
                         + "bytes[index] = UInt8(truncatingIfNeeded: length >> (8 * index))")
            lines.append(writer.indentation(1) + "}")
            lines.append(writer.indentation(1) + "guard let value = Document(bytes: bytes)[\"v\"] else {")
            lines.append(writer.indentation(2) + "fatalError(\"malformed BSON literal\")")
            lines.append(writer.indentation(1) + "}")
            lines.append(writer.indentation(1) + "return value")
            lines.append("}")
            lines.append("")
        }

        if writer.uses(.decimal128) {
            lines.append("private func decimal128(_ bytes: [UInt8]) -> Primitive { bsonValue(0x13, bytes) }")
            lines.append("")
        }

        if writer.uses(.binary) {
            lines.append("private func binary(_ bytes: [UInt8], subType: UInt8) -> Primitive {")
            lines.append(writer.indentation(1) + "var payload: [UInt8] = []")
            lines.append(writer.indentation(1) + "let length = Int32(bytes.count)")
            lines.append(writer.indentation(1) + "for index in 0 ..< 4 {")
            lines.append(writer.indentation(2)
                         + "payload.append(UInt8(truncatingIfNeeded: length >> (8 * index)))")
            lines.append(writer.indentation(1) + "}")
            lines.append(writer.indentation(1) + "payload.append(subType)")
            lines.append(writer.indentation(1) + "payload.append(contentsOf: bytes)")
            lines.append(writer.indentation(1) + "return bsonValue(0x05, payload)")
            lines.append("}")
            lines.append("")
        }

        return lines
    }
}
