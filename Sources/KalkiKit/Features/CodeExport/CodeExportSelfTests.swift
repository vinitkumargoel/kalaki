import Foundation
import MongoKitten

/// Self-tests for "Export to code", run against the live dev servers.
///
///     swift run Kalki --selftest code-export
///
/// Registration: the integrator adds `+ CodeExportSelfTests.cases` to `Registry.selfTests`.
///
/// The generator itself is pure computation and is held to its unit tests. What these cases prove
/// is the part unit tests cannot: that a pipeline the *server* accepted, and documents the server
/// actually returned — real ObjectIds, real dates, whatever the seeded `shop.orders` holds — come
/// back out as source that balances, keeps its stages in order and carries no password. Nothing
/// here writes to `shop`; the one case that touches the file system uses a temporary directory.
enum CodeExportSelfTests {

    static let area = "code-export"

    static func profile(
        name: String = "code-export",
        uri: String = DevServers.standalone
    ) -> ConnectionProfile {
        var profile = ConnectionProfile(name: name, environment: .dev, uriString: uri)
        profile.advanced.connectTimeoutMS = 8_000
        profile.advanced.socketTimeoutMS = 60_000
        return profile
    }

    /// A pipeline the server can run, so what gets exported is not a hand-written guess.
    static let pipeline: [BSONDocument] = [
        ["$match": ["status": "pending"] as BSONDocument],
        ["$group": ["_id": "$customer.tier", "n": ["$sum": 1] as BSONDocument] as BSONDocument],
        ["$sort": ["n": -1] as BSONDocument],
    ]

    static var cases: [SelfTestCase] {
        [
            livePipelineCase,
            liveDocumentCase,
            passwordCase,
            saveCase,
            determinismCase,
        ]
    }

    // MARK: - Cases

    /// Runs the pipeline for real, then exports it and checks the snippet against the pipeline
    /// that ran.
    private static var livePipelineCase: SelfTestCase {
        SelfTestCase(area: area, name: "live-pipeline-round-trips-to-mongosh") {
            let session = MongoSession(profile: profile(), secret: nil)
            defer { Task { await session.disconnect() } }
            try await session.connect()

            let page = try await session.aggregate(
                db: DevServers.Seeded.shop,
                coll: DevServers.Seeded.ordersCollection,
                pipeline: pipeline,
                page: PageSpec(skip: 0, limit: 10)
            )
            try expect(!page.docs.isEmpty, "the seeded pipeline returned nothing to export")

            let code = CodeExporter.code(
                CodeExportRequest(
                    source: .aggregate(
                        db: DevServers.Seeded.shop,
                        coll: DevServers.Seeded.ordersCollection,
                        pipeline: pipeline
                    ),
                    language: .mongosh,
                    connectionURI: DevServers.standalone
                )
            )

            if let problem = CodeSyntaxCheck.imbalance(in: code, language: .mongosh) {
                throw SelfTestFailure("generated mongosh does not balance — \(problem)")
            }
            try expect(
                code.contains("db.getCollection(\"orders\").aggregate("),
                "the snippet does not call aggregate on the collection"
            )

            // The stages have to appear in the order the pipeline ran them: a reordered pipeline
            // is a different query, and one that would still balance.
            var cursor = code.startIndex
            for stage in ["$match", "$group", "$sort"] {
                let range = try expectUnwrap(
                    code.range(of: stage, range: cursor ..< code.endIndex),
                    "stage \(stage) missing from the snippet, or out of order"
                )
                cursor = range.upperBound
            }
        }
    }

    /// Exports a filter built from a document the server returned, in every language.
    private static var liveDocumentCase: SelfTestCase {
        SelfTestCase(area: area, name: "live-document-exports-in-every-language") {
            let session = MongoSession(profile: profile(), secret: nil)
            defer { Task { await session.disconnect() } }
            try await session.connect()

            let page = try await session.runQuery(
                QuerySpec(
                    db: DevServers.Seeded.shop,
                    coll: DevServers.Seeded.ordersCollection,
                    limit: 1
                )
            )
            let document = try expectUnwrap(page.docs.first, "shop.orders returned no documents")
            let identifier = try expectUnwrap(
                document["_id"] as? ObjectId,
                "shop.orders._id is not an ObjectId"
            )

            var filter = Document()
            filter["_id"] = identifier
            // Every scalar the seeded document happens to hold rides along, so the languages are
            // exercised against real BSON rather than a curated sample.
            for pair in document.pairs where pair.key != "_id" {
                if pair.value is Document { continue }
                filter[pair.key] = pair.value
            }

            let spec = QuerySpec(
                db: DevServers.Seeded.shop,
                coll: DevServers.Seeded.ordersCollection,
                filter: filter,
                sort: ["placedAt": -1],
                limit: 20
            )

            for language in CodeLanguage.allCases {
                let result = CodeExporter.render(
                    CodeExportRequest(
                        source: .find(spec),
                        language: language,
                        connectionURI: DevServers.standalone
                    )
                )
                if let problem = CodeSyntaxCheck.imbalance(in: result.code, language: language) {
                    throw SelfTestFailure("generated \(language.title) does not balance — \(problem)")
                }
                try expect(
                    result.code.contains(identifier.hexString),
                    "\(language.title): the live _id is missing from the snippet"
                )
                try expect(
                    result.code.contains("orders"),
                    "\(language.title): the collection name is missing from the snippet"
                )
                for note in result.notes {
                    try expect(!note.isEmpty, "\(language.title): an empty note reached the banner")
                }
            }
        }
    }

    /// The security requirement, checked against a URI that really does authenticate.
    private static var passwordCase: SelfTestCase {
        SelfTestCase(area: area, name: "password-never-reaches-generated-code") {
            let session = MongoSession(profile: profile(name: "auth", uri: DevServers.authRoot), secret: nil)
            defer { Task { await session.disconnect() } }
            // Proves the URI is a live credential rather than a string that looks like one.
            try await session.connect()

            for language in CodeLanguage.allCases {
                let code = CodeExporter.code(
                    CodeExportRequest(
                        source: .aggregate(
                            db: DevServers.Seeded.shop,
                            coll: DevServers.Seeded.ordersCollection,
                            pipeline: pipeline
                        ),
                        language: language,
                        connectionURI: DevServers.authRoot
                    )
                )
                try expect(
                    !code.contains("kalki-pw"),
                    "\(language.title): the real password reached the generated code"
                )
                try expect(
                    code.contains("<password>"),
                    "\(language.title): the password placeholder is missing, so the URI is unusable"
                )
            }
        }
    }

    /// "Save to file…" without the modal.
    private static var saveCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "save-writes-the-snippet") {
            let toasts = ToastCenter()
            toasts.autoDismissSeconds = 3_600
            let model = CodeExportModel(
                source: .aggregate(
                    db: DevServers.Seeded.shop,
                    coll: DevServers.Seeded.ordersCollection,
                    pipeline: pipeline
                ),
                connectionURI: DevServers.standalone,
                language: .python,
                toasts: toasts
            )

            let directory = URL(fileURLWithPath: NSTemporaryDirectory())
                .appendingPathComponent("kalki-code-export-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }

            let destination = directory.appendingPathComponent(model.suggestedFileName)
            model.save(to: destination)

            let written = try String(contentsOf: destination, encoding: .utf8)
            try expectEqual(written, model.code, "the file does not match the preview")
            try expect(
                toasts.toasts.contains { $0.tone == .success },
                "saving produced no success toast"
            )
        }
    }

    /// Byte-identical output for identical input, which is what makes the snapshots meaningful
    /// and what stops a re-export from producing a spurious diff in a ticket.
    private static var determinismCase: SelfTestCase {
        SelfTestCase(area: area, name: "identical-input-gives-identical-bytes") {
            let session = MongoSession(profile: profile(), secret: nil)
            defer { Task { await session.disconnect() } }
            try await session.connect()

            let page = try await session.runQuery(
                QuerySpec(
                    db: DevServers.Seeded.shop,
                    coll: DevServers.Seeded.ordersCollection,
                    limit: 1
                )
            )
            let document = try expectUnwrap(page.docs.first, "shop.orders returned no documents")

            for language in CodeLanguage.allCases {
                let request = CodeExportRequest(
                    source: .find(
                        QuerySpec(
                            db: DevServers.Seeded.shop,
                            coll: DevServers.Seeded.ordersCollection,
                            filter: document
                        )
                    ),
                    language: language,
                    connectionURI: DevServers.standalone
                )
                try expectEqual(
                    CodeExporter.code(request),
                    CodeExporter.code(request),
                    "\(language.title): two renders of one query disagreed"
                )
            }
        }
    }
}
