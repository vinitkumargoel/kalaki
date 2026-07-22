import Foundation
import MongoKitten

/// Deterministic documents shaped exactly like the seeded live collections, used by the snapshot
/// cases, the unit tests and `#Preview` — never by the running app, which analyses whatever
/// `$sample` returns from the real server.
///
/// The snapshots run the **real** ``SchemaAnalyzer`` over these documents, so a rendered bar is
/// the analyzer's genuine output; only the transport is replaced, because `ImageRenderer` cannot
/// await a server.
enum SchemaFixtures {

    // MARK: - Deterministic randomness

    /// Tiny LCG: fixture documents must be byte-identical on every run or snapshots flap.
    private struct Generator {
        private var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next(_ bound: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((state >> 33) % UInt64(max(bound, 1)))
        }
    }

    // MARK: - shop.orders

    static let orderStatuses = ["pending", "paid", "shipped", "delivered", "cancelled"]
    private static let categories = ["coffee", "brewers", "grinders", "accessories"]
    private static let tiers = ["bronze", "silver", "gold"]
    private static let countries = ["KE", "US", "DE", "JP"]

    /// `shop.orders`-shaped documents: nested `customer.address`, an array of item subdocuments,
    /// Decimal128 money, a field that is only present on some documents (`coupon`).
    static func orders(count: Int = 240, seed: UInt64 = 42) -> [BSONDocument] {
        var generator = Generator(seed: seed)
        var documents: [BSONDocument] = []
        documents.reserveCapacity(count)

        for index in 0 ..< count {
            let itemCount = 1 + generator.next(3)
            var items: [BSONDocument] = []
            for item in 0 ..< itemCount {
                items.append([
                    "sku": "SKU-\(100_000 + generator.next(9_000))",
                    "name": ["Pour-Over Kettle", "Brazil Cerrado", "Burr Grinder", "Paper Filters"][generator.next(4)],
                    "category": categories[generator.next(categories.count)],
                    "qty": Int32(1 + item % 3),
                    "price": decimal("\(10 + generator.next(180)).\(String(format: "%02d", generator.next(100)))"),
                ])
            }

            var document: BSONDocument = [
                "_id": ObjectId(),
                "orderNumber": Int32(100_000 + index),
                "status": orderStatuses[generator.next(orderStatuses.count)],
                "total": decimal("\(20 + generator.next(400)).\(String(format: "%02d", generator.next(100)))"),
                "items": Document.array(items),
                "customer": [
                    "name": ["Hiro Ivanov", "Ada Okafor", "Lena Sørensen", "Marco Pineda"][generator.next(4)],
                    "email": "customer\(index)@example.com",
                    "tier": tiers[generator.next(tiers.count)],
                    "address": [
                        "line1": "\(10 + generator.next(900)) Kaiser St",
                        "city": ["Nairobi", "Portland", "Bremen", "Osaka"][generator.next(4)],
                        "region": ["North", "South", "East", "West"][generator.next(4)],
                        "postal": String(format: "%05d", generator.next(99_999)),
                        "country": countries[generator.next(countries.count)],
                    ] as BSONDocument,
                ] as BSONDocument,
                "placedAt": Date(timeIntervalSince1970: 1_690_000_000 + Double(generator.next(30_000_000))),
                "paid": generator.next(2) == 0,
                "shipping": [
                    "method": ["standard", "express"][generator.next(2)],
                    "cost": decimal("\(generator.next(20)).\(String(format: "%02d", generator.next(100)))"),
                ] as BSONDocument,
            ]

            // Present on roughly half the documents, so presence % is visibly below 100.
            if index % 2 == 0 {
                document["coupon"] = ["LOYAL20", "WELCOME10", "FREESHIP"][generator.next(3)]
            }
            documents.append(document)
        }
        return documents
    }

    // MARK: - playground.mixed_types

    /// The deliberate type conflict from the seeded `playground.mixed_types`: `value` is a
    /// string, an int and a date across three documents, and two documents omit it entirely.
    static func mixedTypes() -> [BSONDocument] {
        [
            [
                "_id": "all-types",
                "str": "hello",
                "int32": Int32(42),
                "dbl": 3.14159,
                "bool": true,
                "nil": Null(),
                "date": Date(timeIntervalSince1970: 1_717_245_296.789),
                "oid": ObjectId(),
                "arr": Document.array([Int32(1), "two", ["three": Int32(3)] as BSONDocument]),
                "obj": ["nested": ["deeper": ["deepest": "bottom"] as BSONDocument] as BSONDocument] as BSONDocument,
            ],
            ["_id": "sparse-1", "str": "only a string here"],
            ["_id": "sparse-2", "int32": Int32(7), "extra": ["a": Int32(1)] as BSONDocument],
            ["_id": "conflict-type", "value": "string here"],
            ["_id": "conflict-type-2", "value": Int32(12_345)],
            ["_id": "conflict-type-3", "value": Date(timeIntervalSince1970: 1_735_689_600)],
        ]
    }

    private static func decimal(_ text: String) -> Primitive {
        (try? BSONBridge.makeDecimal128(text)) ?? text
    }

    // MARK: - Analyzed results

    static func ordersResult(count: Int = 240) -> SchemaAnalysisResult {
        analyse(
            documents: orders(count: count),
            namespace: "shop.orders",
            requested: 1_000,
            total: 1_248_003,
            samplingMS: 214
        )
    }

    static func mixedTypesResult() -> SchemaAnalysisResult {
        analyse(
            documents: mixedTypes(),
            namespace: "playground.mixed_types",
            requested: 1_000,
            total: 6,
            samplingMS: 3
        )
    }

    private static func analyse(
        documents: [BSONDocument],
        namespace: String,
        requested: Int,
        total: Int64,
        samplingMS: Double
    ) -> SchemaAnalysisResult {
        // The analyzer never throws outside cancellation, and nothing cancels a fixture build.
        (try? SchemaAnalyzer.analyse(
            documents: documents,
            namespace: namespace,
            requestedSampleSize: requested,
            effectiveSampleSize: min(requested, Int(total)),
            collectionDocumentCount: total,
            samplingMilliseconds: samplingMS,
            analysedAt: Date(timeIntervalSince1970: 1_760_000_000)
        )) ?? SchemaAnalysisResult(
            namespace: namespace,
            requestedSampleSize: requested,
            effectiveSampleSize: 0,
            sampledDocumentCount: 0,
            collectionDocumentCount: total,
            samplingMilliseconds: samplingMS,
            analysisMilliseconds: 0,
            fields: [],
            truncated: false,
            analysedAt: Date(timeIntervalSince1970: 1_760_000_000)
        )
    }

    // MARK: - A data source that does not need a server

    /// Feeds ``SchemaAnalysisModel`` from memory. Used by the unit tests (which assert on the
    /// model's real state machine) and never by the app.
    struct Source: SchemaDataSource {
        var documents: [BSONDocument]
        var totalCount: Int64
        var sampleError: KalakiError?
        var countError: KalakiError?
        /// Artificial latency, so a test can observe the sampling phase and cancel it.
        var delayNanoseconds: UInt64 = 0

        init(
            documents: [BSONDocument],
            totalCount: Int64? = nil,
            sampleError: KalakiError? = nil,
            countError: KalakiError? = nil,
            delayNanoseconds: UInt64 = 0
        ) {
            self.documents = documents
            self.totalCount = totalCount ?? Int64(documents.count)
            self.sampleError = sampleError
            self.countError = countError
            self.delayNanoseconds = delayNanoseconds
        }

        func sampleDocuments(db: String, coll: String, n: Int) async throws -> [BSONDocument] {
            if delayNanoseconds > 0 { try await Task.sleep(nanoseconds: delayNanoseconds) }
            if let sampleError { throw sampleError }
            return Array(documents.prefix(n))
        }

        func schemaDocumentCount(db: String, coll: String) async throws -> Int64 {
            if let countError { throw countError }
            return totalCount
        }
    }

    // MARK: - Models for snapshots and previews

    static let connectionID = UUID(uuidString: "5C000000-0000-0000-0000-00000000A121") ?? UUID()

    @MainActor
    static func model(
        database: String = "shop",
        collection: String = "orders",
        documents: [BSONDocument] = []
    ) -> SchemaAnalysisModel {
        SchemaAnalysisModel(
            connectionID: connectionID,
            database: database,
            collection: collection,
            source: Source(documents: documents),
            cache: SchemaCache()
        )
    }

    @MainActor
    static func loadedModel() -> SchemaAnalysisModel {
        let model = model()
        let result = ordersResult()
        model.installHarnessState(result: result, phase: .loaded, selectedPath: "status")
        return model
    }

    @MainActor
    static func mixedTypesModel() -> SchemaAnalysisModel {
        let model = model(database: "playground", collection: "mixed_types")
        let result = mixedTypesResult()
        model.installHarnessState(result: result, phase: .loaded, selectedPath: "value", expandAll: true)
        return model
    }
}
