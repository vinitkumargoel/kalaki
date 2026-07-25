import Foundation
import MongoKitten

/// Fixture pages for the snapshot harness and `#Preview` blocks **only**.
///
/// `ImageRenderer` is synchronous and cannot await a server, so the pictures that prove each
/// table state exists are rendered from these documents. The running app never reaches this file:
/// its pages arrive through `MongoSession` and are installed by
/// ``DocumentsModel/installPreviewState(page:count:phase:stats:)``. The live behaviour these
/// images stand for is proven by `swift run Kalki --selftest table`.
///
/// The orders page reproduces design 1a's own twelve rows value for value, so a snapshot diff
/// against the mock is meaningful.
@MainActor
enum DocumentsTablePreviewFixtures {

    static let connectionID = UUID(uuidString: "15000000-0000-0000-0000-0000000000AA") ?? UUID()
    static let tabID = UUID(uuidString: "15000000-0000-0000-0000-0000000000BB") ?? UUID()

    // MARK: Model

    static func profile(readOnly: Bool = false) -> ConnectionProfile {
        var profile = ConnectionProfile(
            id: connectionID,
            name: "acme-staging",
            environment: .staging,
            uriString: "mongodb://acme-staging.internal:27017"
        )
        profile.isReadOnly = readOnly
        return profile
    }

    /// An isolated defaults suite, so a rendered snapshot can hide or resize columns without
    /// writing into the developer's real preferences.
    static func layoutStore() -> TableLayoutStore {
        let suite = "kalki.snapshot.table.\(UUID().uuidString)"
        return TableLayoutStore(defaults: UserDefaults(suiteName: suite) ?? .standard)
    }

    /// A model with a page already installed and no session traffic — it is never started.
    static func model(
        database: String = "shop",
        collection: String = "orders",
        documents: [BSONDocument],
        readOnly: Bool = false,
        filter: String = "{ status: \"pending\", total: { $gt: 100 } }"
    ) -> DocumentsModel {
        let profile = profile(readOnly: readOnly)
        let model = DocumentsModel(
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
        model.draft.filterText = filter
        model.installPreviewState(
            page: QueryPage(docs: documents, executionMS: 24, page: PageSpec(skip: 0, limit: 50)),
            count: CountResult(value: 1_248_003, isEstimate: true, strategy: .capped, elapsedMS: 61),
            phase: .loaded
        )
        return model
    }

    /// Model + attached table model, ready to render.
    static func table(
        database: String = "shop",
        collection: String = "orders",
        documents: [BSONDocument],
        readOnly: Bool = false
    ) -> (DocumentsModel, DocumentsTableModel) {
        let model = model(
            database: database,
            collection: collection,
            documents: documents,
            readOnly: readOnly
        )
        let table = DocumentsTableModel(model: model, store: layoutStore())
        table.attach()
        table.apply(page: model.page)
        return (model, table)
    }

    // MARK: - Design 1a's orders page

    /// `n · _id · status · total · items · customer · placedAt · paid · coupon` — the twelve rows
    /// drawn in design 1a, with the same values.
    static func orders() -> [BSONDocument] {
        let rows: [(String, String, String, Int, String, String, Bool, String?)] = [
            ("68a1f0c2000000003b9e4d1a", "fulfilled", "249.90", 3, "A. Sørensen", "2026-07-19T14:02:11Z", true, "SUMMER26"),
            ("68a1ee0700000000c2418b90", "pending", "1180.00", 12, "M. Okafor", "2026-07-19T13:47:53Z", false, nil),
            ("68a1ed110000000077f0a2c4", "shipped", "64.05", 1, "J. Tanaka", "2026-07-19T13:12:30Z", true, nil),
            ("68a1e9b800000000105c77de", "pending", "312.40", 4, "P. Gutiérrez", "2026-07-19T12:58:02Z", false, "VIP-10"),
            ("68a1e77a000000008d21c3f9", "refunded", "89.99", 2, "L. Novak", "2026-07-19T12:31:44Z", true, nil),
            ("68a1e55800000000f4b09a12", "fulfilled", "1420.65", 9, "R. Mehta", "2026-07-19T11:59:37Z", true, "B2B-NET30"),
            ("68a1e21c000000006a83d5e0", "shipped", "27.50", 1, "S. Kim", "2026-07-19T11:20:15Z", true, nil),
            ("68a1df9000000000b7c4e816", "pending", "530.20", 6, "T. Ericsson", "2026-07-19T10:44:58Z", false, nil),
            ("68a1dd450000000092e1f7ab", "cancelled", "210.00", 2, "C. Duarte", "2026-07-19T10:02:26Z", false, nil),
            ("68a1db02000000004f7a8c33", "fulfilled", "76.30", 2, "N. Haddad", "2026-07-19T09:38:49Z", true, "SUMMER26"),
            ("68a1d8ce00000000d90b12e7", "fulfilled", "999.00", 1, "E. Volkov", "2026-07-19T09:05:12Z", true, nil),
            ("68a1d69a0000000031c5da48", "shipped", "158.75", 5, "I. Bakke", "2026-07-19T08:41:07Z", true, nil),
        ]

        return rows.map { row in
            var document: BSONDocument = [:]
            document["_id"] = ObjectId(row.0) ?? ObjectId()
            document["status"] = row.1
            document["total"] = decimal(row.2)
            document["items"] = BSONDocument.array(
                (0 ..< row.3).map { index in
                    ["sku": "SKU-\(1000 + index)", "qty": index + 1] as BSONDocument
                }
            )
            document["customer"] = [
                "name": row.4,
                "email": "\(row.4.lowercased().replacingOccurrences(of: " ", with: "."))@example.com",
                "tier": "gold",
            ] as BSONDocument
            document["placedAt"] = KalkiFormatters.parseISO8601(row.5) ?? Date()
            document["paid"] = row.6
            document["coupon"] = row.7 ?? Null()
            return document
        }
    }

    // MARK: - Playground shapes

    /// Every BSON type on one row, plus the sparse rows that produce blank cells and a column
    /// whose type disagrees across the page.
    static func mixedTypes() -> [BSONDocument] {
        var full: BSONDocument = [:]
        full["_id"] = "all-types"
        full["str"] = "hello"
        full["int32"] = Int32(42)
        full["int64"] = Int(9_007_199_254_740_993)
        full["dbl"] = 3.14159
        full["dec"] = decimal("1234.56789012345678901234")
        full["bool"] = true
        full["nil"] = Null()
        full["date"] = KalkiFormatters.parseISO8601("2026-07-19T14:02:11Z") ?? Date()
        full["oid"] = ObjectId("68a1f0c2000000003b9e4d1a") ?? ObjectId()
        full["arr"] = BSONDocument.array([1, 2, 3])
        full["obj"] = ["name": "nested", "n": 2] as BSONDocument
        full["bin"] = Binary(subType: .generic, buffer: .init(data: Data([0xDE, 0xAD, 0xBE, 0xEF])))
        full["rex"] = RegularExpression(pattern: "^ann.*", options: "i")
        full["ts"] = Timestamp(increment: 1, timestamp: 1_700_000_000)
        full["code"] = JavaScriptCode("function () { return 1 }")
        full["minK"] = MinKey()
        full["maxK"] = MaxKey()

        var sparse: BSONDocument = [:]
        sparse["_id"] = "sparse-1"
        sparse["str"] = "only a string here"

        var conflict: BSONDocument = [:]
        conflict["_id"] = "conflict-1"
        conflict["str"] = Int32(7)
        conflict["nil"] = Null()

        return [full, sparse, conflict]
    }

    /// The shapes the §3.1 truncation rules exist for, on one page.
    ///
    /// `note` is far wider than any column may be and proves the 320 pt clamp is the *only* place
    /// a value is allowed to be cut. `shipTo` leads with an `_id` and then a counter, and `slot`
    /// is an array-shaped sub-document — between them they are the `{…} 0` / `{…} 1` bug and its
    /// `{…} ObjectId(…)` twin. `ref` is a full-length ObjectId, the one type that must keep both
    /// ends.
    static func awkwardShapes() -> [BSONDocument] {
        let rows: [(String, Int32, String, String, String)] = [
            ("Customer asked for the parcel to be left with the concierge on the third floor, not at the front desk", 0, "A. Sørensen", "alpha", "2026-07-19T14:02:11Z"),
            ("Damaged in transit; replacement dispatched the same afternoon", 1, "M. Okafor", "beta", "2026-07-19T13:47:53Z"),
            ("Gift wrap requested", 2, "J. Tanaka", "gamma", "2026-07-19T13:12:30Z"),
            ("Address corrected by the courier after a failed first attempt on Tuesday morning", 3, "P. Gutiérrez", "delta", "2026-07-19T12:58:02Z"),
            ("Signature waived", 4, "L. Novak", "epsilon", "2026-07-19T12:31:44Z"),
        ]

        return rows.enumerated().map { index, row in
            var document: BSONDocument = [:]
            document["_id"] = ObjectId()
            document["ref"] = ObjectId()
            document["note"] = row.0
            // The stored / `$lookup`-ed shape: `_id` first, then a counter, and only then the
            // name. Both leading fields are traps — the old rule drew `{…} 0`, `{…} 1`, `{…} 2`
            // off `seq`, and a first-match-wins rule would draw the raw ObjectId off `_id`.
            document["shipTo"] = [
                "_id": ObjectId(),
                "seq": row.1,
                "name": row.2,
                "city": "Oslo",
            ] as BSONDocument
            // Array-shaped, so the keys are positions and only the values mean anything.
            document["slot"] = ["0": row.3, "1": "spare"] as BSONDocument
            document["placedAt"] = KalkiFormatters.parseISO8601(row.4) ?? Date()
            document["amount"] = decimal(["12.50", "1240.00", "7.05", "318.40", "96.99"][index])
            return document
        }
    }

    /// A 200-field document, the horizontal-virtualisation case.
    static func wideDocument(fields: Int = 200) -> [BSONDocument] {
        var document: BSONDocument = [:]
        document["_id"] = ObjectId("68a1f0c2000000003b9e4d1a") ?? ObjectId()
        for index in 1 ... fields {
            document[String(format: "field_%03d", index)] = "value \(index)"
        }
        return [document]
    }

    // MARK: - Helpers

    private static func decimal(_ text: String) -> Primitive {
        (try? BSONBridge.makeDecimal128(text)) ?? (Double(text) ?? 0)
    }
}
