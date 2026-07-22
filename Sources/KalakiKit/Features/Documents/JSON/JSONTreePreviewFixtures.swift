import Foundation
import MongoKitten

/// Fixture documents for `#Preview` blocks and the snapshot harness **only**.
///
/// `ImageRenderer` is synchronous and cannot await a server, so the pictures are rendered from
/// these values through ``DocumentsModel/installPreviewState(page:count:phase:stats:)`` — a seam
/// the running app never touches. Everything these images stand for is proven against the live
/// server by `swift run Kalaki --selftest json-tree`.
///
/// The shapes mirror the seeded playground collections on purpose: an order with nested documents
/// and an array of sub-documents, one value of every BSON type (`playground.mixed_types`), a
/// 40-level chain (`playground.deep_nesting`), a 200-field document (`playground.wide_docs`) and
/// an oversized blob document (`playground.monster`).
@MainActor
enum JSONTreePreviewFixtures {

    static let connectionID = UUID(uuidString: "16000000-0000-0000-0000-0000000000AA") ?? UUID()
    static let tabID = UUID(uuidString: "16000000-0000-0000-0000-0000000000BB") ?? UUID()

    // MARK: - Model

    static func profile(readOnly: Bool = false) -> ConnectionProfile {
        var profile = ConnectionProfile(
            id: connectionID,
            name: "acme-staging",
            environment: .staging,
            uriString: "mongodb://acme-staging.internal:27017"
        )
        profile.isReadOnly = readOnly
        profile.advanced.defaultDatabase = "shop"
        return profile
    }

    static func model(
        database: String = "shop",
        collection: String = "orders",
        readOnly: Bool = false
    ) -> DocumentsModel {
        let profile = profile(readOnly: readOnly)
        return DocumentsModel(
            tabID: tabID,
            target: TabTarget(connectionID: connectionID, database: database, collection: collection),
            database: database,
            collection: collection,
            session: MongoSession(target: profile.mongoTarget),
            profile: profile,
            settings: SettingsStore.shared,
            history: HistoryStore.shared,
            toasts: ToastCenter.shared
        )
    }

    /// A page of orders, loaded.
    static func loadedModel(readOnly: Bool = false) -> DocumentsModel {
        let model = model(readOnly: readOnly)
        model.installPreviewState(
            page: QueryPage(docs: orders(), executionMS: 24, page: PageSpec(skip: 0, limit: 50)),
            count: CountResult(value: 1_248_003, isEstimate: true, strategy: .capped, elapsedMS: 61),
            phase: .loaded
        )
        return model
    }

    /// A one-document page, for the type / depth / width / size fixtures.
    static func singleDocumentModel(
        _ document: BSONDocument,
        collection: String,
        readOnly: Bool = false
    ) -> DocumentsModel {
        let model = model(database: "playground", collection: collection, readOnly: readOnly)
        model.installPreviewState(
            page: QueryPage(docs: [document], executionMS: 8, page: PageSpec(skip: 0, limit: 50)),
            count: CountResult(value: 1, isEstimate: false, strategy: .exact, elapsedMS: 2),
            phase: .loaded
        )
        return model
    }

    // MARK: - Documents

    /// Three orders shaped like `shop.orders`.
    static func orders() -> [BSONDocument] {
        let base = Date(timeIntervalSince1970: 1_716_000_000)
        let statuses = ["pending", "paid", "shipped"]
        return (0 ..< 3).map { index in
            var document: BSONDocument = [:]
            document["_id"] = ObjectId()
            document["orderNumber"] = 100_000 + index
            document["status"] = statuses[index % statuses.count]
            document["total"] = (try? BSONBridge.makeDecimal128("206.45")) ?? 206.45
            document["items"] = BSONDocument.array(
                (0 ... index).map { item in
                    [
                        "sku": "SKU-10\(index)\(item)",
                        "name": "Pour-Over Kettle",
                        "qty": item + 1,
                        "price": (try? BSONBridge.makeDecimal128("31.09")) ?? 31.09,
                    ] as BSONDocument
                }
            )
            document["customer"] = [
                "name": "Hiro Ivanov",
                "email": "hiro.ivanov@example.com",
                "tier": "bronze",
                "address": [
                    "line1": "218 Kaiser St",
                    "city": "Nairobi",
                    "country": "KE",
                ] as BSONDocument,
            ] as BSONDocument
            document["placedAt"] = base.addingTimeInterval(Double(index) * 3_600)
            document["paid"] = index % 2 == 0
            document["coupon"] = index == 1 ? Null() : "LOYAL20" as Primitive
            return document
        }
    }

    /// One value of every BSON type Kalaki renders — the `playground.mixed_types` shape.
    static func mixedTypes() -> BSONDocument {
        var document: BSONDocument = [:]
        document["_id"] = "all-types"
        document["str"] = "hello"
        document["int32"] = Int32(42)
        document["int64"] = 9_007_199_254_740_993
        document["dbl"] = 3.14159
        document["dec"] = (try? BSONBridge.makeDecimal128("1234.56789012345678901234")) ?? "dec"
        document["bool"] = true
        document["nil"] = Null()
        document["date"] = Date(timeIntervalSince1970: 1_717_245_296.789)
        document["oid"] = ObjectId()
        document["arr"] = BSONDocument.array([1, "two", ["three": 3] as BSONDocument])
        document["obj"] = ["nested": ["deeper": "bottom"] as BSONDocument] as BSONDocument
        document["bin"] = Binary(subType: .generic, buffer: .init(data: Data("hello sample".utf8)))
        document["rex"] = RegularExpression(pattern: "^sample.*$", options: "i")
        document["ts"] = Timestamp(increment: 1, timestamp: 1_700_000_000)
        document["code"] = JavaScriptCode("function () { return 1; }")
        document["minK"] = MinKey()
        document["maxK"] = MaxKey()
        return document
    }

    /// A 40-level chain — the `playground.deep_nesting` shape.
    static func deepNesting(levels: Int = 40) -> BSONDocument {
        var current: BSONDocument = ["leaf": "bottom"]
        for level in 0 ..< levels {
            current = ["level_\(level)": current]
        }
        current["_id"] = "deep-\(levels)"
        return current
    }

    /// A 200-field document — the `playground.wide_docs` shape, wide enough to trip the tree's
    /// "Show N more" batching.
    static func wideDocument(fields: Int = 200) -> BSONDocument {
        var document: BSONDocument = ["_id": "wide-1"]
        for index in 0 ..< fields {
            document["field_\(String(format: "%03d", index))"] = "value \(index)"
        }
        return document
    }

    /// A document big enough to trip the VIEW-6 chunk gate without costing a snapshot 5 MB.
    static func oversizedDocument(blobs: Int = 8, blobLength: Int = 4_000) -> BSONDocument {
        var document: BSONDocument = ["_id": "monster-1"]
        document["note"] = "single oversized document for JSON/tree rendering stress"
        document["blobs"] = BSONDocument.array(
            (0 ..< blobs).map { index in
                [
                    "i": index,
                    "data": String(repeating: "x", count: blobLength),
                ] as BSONDocument
            }
        )
        return document
    }
}
