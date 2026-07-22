import Foundation
import MongoKitten

/// End-to-end proof that schema analysis works against the live dev server (SCHEMA-1..4).
///
///     swift run Kalaki --selftest schema
///
/// Registration: the integrator adds `+ SchemaSelfTests.cases` to `Registry.selfTests`.
///
/// Every case here samples a real collection through the real ``SchemaAnalysisModel``:
/// `shop.orders` (nested `customer.address`, an array of item subdocuments, Decimal128 money)
/// and `playground.mixed_types` (three documents that disagree about the type of `value`).
/// Counts are re-derived independently from the same sample, so a wrong percentage fails here
/// rather than being believed.
enum SchemaSelfTests {

    static let area = "schema"

    // MARK: - Session helper

    private static func target(uri: String = DevServers.standalone) -> MongoTarget {
        MongoTarget(
            name: "schema-selftest",
            uri: uri,
            isReadOnly: false,
            defaultDatabase: "admin",
            connectTimeoutMS: 8_000,
            socketTimeoutMS: 30_000,
            applicationName: "Kalaki selftest",
            maximumReconnectAttempts: 0
        )
    }

    private static func withSession<T>(_ body: (MongoSession) async throws -> T) async throws -> T {
        let session = MongoSession(target: target())
        do {
            try await session.connect()
            let value = try await body(session)
            await session.disconnect()
            return value
        } catch {
            await session.disconnect()
            throw error
        }
    }

    @MainActor
    private static func makeModel(
        session: MongoSession,
        database: String,
        collection: String,
        sampleSize: Int
    ) -> SchemaAnalysisModel {
        let model = SchemaAnalysisModel(
            connectionID: UUID(),
            database: database,
            collection: collection,
            source: session,
            cache: SchemaCache()
        )
        model.sampleSizeText = String(sampleSize)
        return model
    }

    // MARK: - Cases

    static var cases: [SelfTestCase] {
        [
            nestedOrdersCase,
            handVerifiedCountsCase,
            mixedTypesCase,
            clickToQueryCase,
            emptyCollectionCase,
            clampedSampleCase,
            cancelCase,
            autocompleteCase,
            performanceCase,
            defensiveCapsCase,
            moduleRegistrationCase,
        ]
    }

    // MARK: SCHEMA-1/2 — nested documents and arrays of subdocuments

    private static var nestedOrdersCase: SelfTestCase {
        SelfTestCase(area: area, name: "orders-nested-and-array-fields") {
            try await withSession { session in
                let model = await makeModel(session: session, database: "shop", collection: "orders", sampleSize: 300)
                await model.analyzeAndWait()

                let result = try await expectUnwrap(model.result, "analysis result")
                try expectEqual(await model.phase, .loaded, "phase after analysis")
                try expect(result.sampledDocumentCount >= 300, "sampled \(result.sampledDocumentCount) documents")

                let paths = Set(result.allNodes.map(\.displayPath))
                for expected in [
                    "_id", "orderNumber", "status", "total", "customer", "customer.address",
                    "customer.address.city", "items", "items[]", "items[].sku", "items[].qty",
                ] {
                    try expect(paths.contains(expected), "field \(expected) missing; got \(paths.sorted().prefix(24))")
                }

                let sku = try expectUnwrap(result.node(displayPath: "items[].sku"), "items[].sku")
                try expectEqual(sku.queryPath, "items.sku", "array-element query path")
                try expectEqual(sku.kind, .field, "items[].sku kind")

                let elements = try expectUnwrap(result.node(displayPath: "items[]"), "items[] node")
                try expectEqual(elements.kind, .arrayElement, "items[] kind")
                try expect(elements.valueCount > elements.parentCount, "expected more elements than arrays")

                let identifier = try expectUnwrap(result.node(displayPath: "_id"), "_id node")
                try expectEqual(identifier.presenceText, "100%", "_id presence")
                try expectEqual(identifier.types.count, 1, "_id type count")

                let total = try expectUnwrap(result.node(displayPath: "total"), "total node")
                try expectEqual(total.types.first?.typeName, "dec", "total BSON type")
                try expect(total.numericRange != nil, "Decimal128 field must report a min–max range (SCHEMA-3)")
            }
        }
    }

    // MARK: SCHEMA-2/3 — percentages re-derived from the same sample

    private static var handVerifiedCountsCase: SelfTestCase {
        SelfTestCase(area: area, name: "percentages-match-recounted-sample") {
            try await withSession { session in
                let documents = try await session.sampleDocuments(db: "shop", coll: "orders", n: 400)
                let result = try SchemaAnalyzer.analyse(
                    documents: documents,
                    namespace: "shop.orders",
                    requestedSampleSize: 400
                )

                // Presence of every top-level field, recounted straight from the documents.
                var expectedPresence: [String: Int] = [:]
                for document in documents {
                    for (key, _) in document { expectedPresence[key, default: 0] += 1 }
                }
                for node in result.fields {
                    let expected = expectedPresence[node.name] ?? 0
                    try expectEqual(node.valueCount, expected, "presence count of \(node.name)")
                    try expectEqual(node.parentCount, documents.count, "denominator of \(node.name)")
                }

                // Type split of `status`, recounted.
                var statusValues: [String: Int] = [:]
                for document in documents {
                    if let status = document["status"] as? String { statusValues[status, default: 0] += 1 }
                }
                let status = try expectUnwrap(result.node(displayPath: "status"), "status node")
                try expectEqual(status.types.count, 1, "status type count")
                try expectEqual(status.types.first?.count, statusValues.values.reduce(0, +), "status value count")
                try expect(
                    status.topValues.count == statusValues.count,
                    "SCHEMA-3 top values: expected \(statusValues.count) distinct, got \(status.topValues.count)"
                )
                for entry in status.topValues {
                    try expectEqual(entry.count, statusValues[entry.value.exactDisplay] ?? -1, "count of \(entry.value.exactDisplay)")
                }

                // Element-wise array analysis, recounted.
                var arrays = 0
                var elements = 0
                for document in documents {
                    guard let items = document["items"] as? Document, items.isArray else { continue }
                    arrays += 1
                    elements += items.values.count
                }
                let itemsNode = try expectUnwrap(result.node(displayPath: "items[]"), "items[] node")
                try expectEqual(itemsNode.parentCount, arrays, "arrays observed")
                try expectEqual(itemsNode.valueCount, elements, "elements observed")
            }
        }
    }

    // MARK: SCHEMA-2 — the deliberate type conflict

    private static var mixedTypesCase: SelfTestCase {
        SelfTestCase(area: area, name: "mixed-types-conflict-is-flagged") {
            try await withSession { session in
                let model = await makeModel(
                    session: session,
                    database: "playground",
                    collection: "mixed_types",
                    sampleSize: 1_000
                )
                await model.analyzeAndWait()
                let result = try await expectUnwrap(model.result, "analysis result")

                let value = try expectUnwrap(result.node(displayPath: "value"), "value node")
                try expect(value.isMixedType, "value must be flagged as mixed-type")
                try expectEqual(Set(value.types.map(\.typeName)), ["str", "int", "date"], "types on value")
                for share in value.types {
                    try expectEqual(share.count, 1, "share count for \(share.typeName)")
                    try expectEqual(share.percentText, "33.3%", "share percentage for \(share.typeName)")
                }
                try expectEqual(value.valueCount, 3, "documents carrying value")
                try expectEqual(value.parentCount, result.sampledDocumentCount, "denominator")
                try expectEqual(value.presenceText, "50%", "presence of value across 6 documents")
                try expect(value.mixedTypeWarning != nil, "mixed-type tooltip")

                // `_id` is a string in every document of this collection, so it must not be flagged.
                let identifier = try expectUnwrap(result.node(displayPath: "_id"), "_id node")
                try expect(!identifier.isMixedType, "_id must not be flagged as mixed")

                // Nested documents still recurse under a mixed-type sibling.
                let deepest = result.node(displayPath: "obj.nested.deeper.deepest")
                try expect(deepest != nil, "nested recursion stopped early: \(result.allNodes.map(\.displayPath))")
            }
        }
    }

    // MARK: SCHEMA-4 — the seeded filters really match documents

    private static var clickToQueryCase: SelfTestCase {
        SelfTestCase(area: area, name: "click-to-query-filters-match-live-documents") {
            try await withSession { session in
                await MainActor.run { SchemaQueryHandoff.reset() }
                let model = await makeModel(session: session, database: "shop", collection: "orders", sampleSize: 200)
                await model.analyzeAndWait()
                let result = try await expectUnwrap(model.result, "analysis result")

                let status = try expectUnwrap(result.node(displayPath: "status"), "status node")
                let sample = try expectUnwrap(status.sampleValues.first, "a sampled status value")
                let equals = try expectUnwrap(SchemaQueryAction.equals(path: status.queryPath, value: sample), "equals action")

                await MainActor.run { model.run(equals) }
                let request = try await expectUnwrap(MainActor.run { SchemaQueryHandoff.lastRequest }, "handoff request")
                try expectEqual(request.namespace, "shop.orders", "handoff namespace")
                try expectEqual(request.filterText, equals.filterText, "handoff filter text")

                // The filter is not decoration: run it.
                let matched = try await session.countDocuments(
                    db: "shop", coll: "orders", filter: request.filter, timeoutMS: 15_000
                )
                try expect(matched.value > 0, "{ status: … } matched nothing: \(request.filterText)")

                // And it round-trips through the query bar's own parser (QRY-3).
                let reparsed = try BSONBridge.parseRelaxed(request.filterText)
                try expectEqual(reparsed, request.filter, "filter text does not re-parse to the same filter")

                // `coupon` is seeded as a string on some orders and an explicit null on others:
                // a real mixed-type field, and the sharpest test of the $type filter.
                let coupon = try expectUnwrap(result.node(displayPath: "coupon"), "coupon node")
                try expectEqual(Set(coupon.types.map(\.typeName)), ["str", "null"], "coupon types")
                try expect(
                    !coupon.isMixedType,
                    "a nullable string is not a type conflict — null is excluded from the mixed-type flag"
                )
                let exists = SchemaQueryAction.exists(path: coupon.queryPath)
                let existsCount = try await session.countDocuments(
                    db: "shop", coll: "orders", filter: exists.filter, timeoutMS: 20_000
                )
                try expect(existsCount.value > 0, "$exists filter matched nothing")

                let stringShare = try expectUnwrap(
                    coupon.types.first { $0.typeName == "str" },
                    "coupon string share"
                )
                let typeAction = SchemaQueryAction.type(path: coupon.queryPath, share: stringShare)
                try expectEqual(typeAction.filterText, "{\"coupon\":{\"$type\":\"string\"}}", "$type filter text")
                let typeCount = try await session.countDocuments(
                    db: "shop", coll: "orders", filter: typeAction.filter, timeoutMS: 20_000
                )
                try expect(typeCount.value > 0, "$type filter matched nothing: \(typeAction.filterText)")
                try expect(
                    typeCount.value < existsCount.value,
                    "$type: string should match fewer orders than $exists (got \(typeCount.value) vs \(existsCount.value))"
                )

                // `{ field: { $exists: false } }` against a field that really is absent.
                let playground = try await session.sampleDocuments(db: "playground", coll: "mixed_types", n: 100)
                let playgroundSchema = try SchemaAnalyzer.analyse(
                    documents: playground,
                    namespace: "playground.mixed_types",
                    requestedSampleSize: 100
                )
                let valueNode = try expectUnwrap(playgroundSchema.node(displayPath: "value"), "value node")
                let missing = SchemaQueryAction.missing(path: valueNode.queryPath)
                let missingCount = try await session.countDocuments(
                    db: "playground", coll: "mixed_types", filter: missing.filter, timeoutMS: 20_000
                )
                try expectEqual(
                    Int(missingCount.value),
                    playgroundSchema.sampledDocumentCount - valueNode.valueCount,
                    "$exists:false count must match the sampled absence count"
                )

                // A queued request survives for the Documents tab that opens next.
                let pending = await MainActor.run {
                    SchemaQueryHandoff.takePending(connectionID: request.connectionID, database: "shop", collection: "orders")
                }
                try expect(pending != nil, "the request was not queued for the Documents tab")
                await MainActor.run { SchemaQueryHandoff.reset() }
            }
        }
    }

    // MARK: STATE-1 — empty collection

    private static var emptyCollectionCase: SelfTestCase {
        SelfTestCase(area: area, name: "empty-collection-reports-nothing-to-sample") {
            try await withSession { session in
                let model = await makeModel(
                    session: session,
                    database: "playground",
                    collection: "empty_collection",
                    sampleSize: 1_000
                )
                await model.analyzeAndWait()
                try expectEqual(await model.phase, .empty, "phase for an empty collection")
                try expect(await model.result == nil, "empty collection must not produce a result")
                try expect(await model.errorText == nil, "an empty collection is not an error")
            }
        }
    }

    // MARK: SCHEMA-1 — clamping

    private static var clampedSampleCase: SelfTestCase {
        SelfTestCase(area: area, name: "sample-larger-than-collection-clamps-with-a-note") {
            try await withSession { session in
                let model = await makeModel(
                    session: session,
                    database: "playground",
                    collection: "mixed_types",
                    sampleSize: 1_000
                )
                await model.analyzeAndWait()
                let result = try await expectUnwrap(model.result, "analysis result")
                try expectEqual(result.requestedSampleSize, 1_000, "requested sample size")
                try expect(result.effectiveSampleSize < 1_000, "sample was not clamped")
                try expectEqual(result.sampledDocumentCount, result.effectiveSampleSize, "sampled document count")

                let note = try await expectUnwrap(model.infoNote, "clamp note")
                try expect(note.contains("sampled all of them"), "clamp note wording: \(note)")
                try expect(
                    result.confidenceText.contains("exact"),
                    "a full-collection sample must report exact percentages, got: \(result.confidenceText)"
                )
            }
        }
    }

    // MARK: STATE-2 — cancel

    private static var cancelCase: SelfTestCase {
        SelfTestCase(area: area, name: "cancel-stops-a-running-analysis") {
            try await withSession { session in
                let model = await makeModel(session: session, database: "shop", collection: "orders", sampleSize: 20_000)
                await MainActor.run { model.analyze() }
                try expect(await model.isRunning, "analysis did not start")
                try await Task.sleep(nanoseconds: 30_000_000)
                await MainActor.run { model.cancel() }
                try expect(!(await model.isRunning), "still running after cancel")
                try expectEqual(await model.phase, .idle, "phase after cancelling a first run")
                try expect(await model.result == nil, "cancelled run must not publish a result")
            }
        }
    }

    // MARK: QRY-5 — autocomplete feed

    private static var autocompleteCase: SelfTestCase {
        SelfTestCase(area: area, name: "analysis-feeds-the-query-bar-autocomplete") {
            try await withSession { session in
                let cache = await SchemaCache()
                let connectionID = UUID()
                let model = await MainActor.run {
                    let model = SchemaAnalysisModel(
                        connectionID: connectionID,
                        database: "shop",
                        collection: "orders",
                        source: session,
                        cache: cache
                    )
                    model.sampleSizeText = "150"
                    return model
                }
                await model.analyzeAndWait()

                let paths = await cache.fieldPaths(connectionID: connectionID, namespace: "shop.orders")
                try expect(paths.contains("customer.address.city"), "cached paths: \(paths.prefix(20))")
                try expect(paths.contains("items.sku"), "array element paths must be query-shaped: \(paths.prefix(20))")

                let completions = await cache.completions(connectionID: connectionID, namespace: "shop.orders", prefix: "cust")
                try expect(!completions.isEmpty, "no completions for prefix 'cust'")
                try expect(
                    completions.allSatisfy { $0.path.lowercased().contains("cust") },
                    "completions leaked unrelated fields: \(completions.map(\.path))"
                )
                let first = try expectUnwrap(completions.first, "first completion")
                try expect(!first.typeSummary.isEmpty, "completion detail must name the types")
            }
        }
    }

    // MARK: Performance budget

    private static var performanceCase: SelfTestCase {
        SelfTestCase(area: area, name: "thousand-document-sample-under-two-seconds") {
            try await withSession { session in
                let model = await makeModel(session: session, database: "shop", collection: "orders", sampleSize: 1_000)

                // Warm the pool and the server's plan cache first. SCHEMA-1's budget is about the
                // sample-and-walk path, and timing a cold connect would measure the TCP handshake
                // and `shop.orders`' first `$sample` plan instead — which on a loaded machine is
                // seconds of noise that has nothing to do with the analyzer.
                _ = try await session.sampleDocuments(db: "shop", coll: "orders", n: 1)

                let clock = ContinuousClock()
                let start = clock.now
                await model.analyzeAndWait()
                let elapsed = clock.now - start
                let milliseconds = Double(elapsed.components.seconds) * 1_000
                    + Double(elapsed.components.attoseconds) / 1e15

                let result = try await expectUnwrap(model.result, "analysis result")
                try expectEqual(result.sampledDocumentCount, 1_000, "sampled documents")
                try expect(
                    milliseconds < 2_000,
                    "1 000-document analysis took \(Int(milliseconds)) ms (budget 2 000 ms)"
                )
                try expect(
                    result.analysisMilliseconds < 500,
                    "the walk alone took \(Int(result.analysisMilliseconds)) ms"
                )
            }
        }
    }

    // MARK: VIEW-6 spirit — defensive caps

    private static var defensiveCapsCase: SelfTestCase {
        SelfTestCase(area: area, name: "deep-and-wide-documents-stay-bounded") {
            try await withSession { session in
                let deep = try await session.sampleDocuments(db: "playground", coll: "deep_nesting", n: 5)
                try expect(!deep.isEmpty, "playground.deep_nesting returned nothing")
                let deepResult = try SchemaAnalyzer.analyse(
                    documents: deep,
                    namespace: "playground.deep_nesting",
                    requestedSampleSize: 5
                )
                try expect(deepResult.truncated, "40-level nesting must report truncation")
                let deepest = deepResult.allNodes.map(\.depth).max() ?? 0
                try expect(
                    deepest < SchemaAnalysisOptions.default.maximumDepth + 2,
                    "walked to depth \(deepest), cap is \(SchemaAnalysisOptions.default.maximumDepth)"
                )

                let wide = try await session.sampleDocuments(db: "playground", coll: "wide_docs", n: 5)
                let wideResult = try SchemaAnalyzer.analyse(
                    documents: wide,
                    namespace: "playground.wide_docs",
                    requestedSampleSize: 5
                )
                try expect(wideResult.fields.count > 100, "wide_docs should expose its many fields")
                try expect(
                    wideResult.fields.count <= SchemaAnalysisOptions.default.maximumFieldsPerLevel,
                    "width cap breached: \(wideResult.fields.count) fields"
                )
            }
        }
    }

    // MARK: SHELL-2 — the tab really exists

    private static var moduleRegistrationCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "module-registers-the-schema-tab") {
            SchemaModule.install()
            try expect(TabContentRegistry.isRegistered(.schema), "schema tab content is not registered")
            try expect(TabKind.schema.isOfferable, "schema does not appear in the sidebar menus")
        }
    }
}
