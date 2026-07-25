import MongoKitten
import SwiftUI

/// Snapshot coverage for the code-export sheet.
///
///     swift run Kalki --snapshot .artifacts/snapshots
///
/// Registration: the integrator adds `+ CodeExportSnapshots.cases` to `Registry.snapshots`.
///
/// One frame per language, because the whole point of the feature is that the six outputs differ
/// — a regression that made Java render like JavaScript would pass every "does it balance" test
/// and be obvious here. The remaining frames cover the states that are not a happy path: an
/// aggregation with nothing in it, an export the driver cannot express in full, and the
/// expression-only mode.
enum CodeExportSnapshots {

    static var cases: [SnapshotCase] {
        languageCases + stateCases
    }

    private static let sheetSize = CGSize(width: 700, height: 560)

    private static func frame<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.sheetScrim)
            .environment(\.documentsStaticRendering, true)
    }

    // MARK: - Fixtures

    /// A filter shaped like one the query bar really produces against `shop.orders`, carrying the
    /// BSON types whose spelling differs most between targets.
    private static var filter: BSONDocument {
        var document = Document()
        document["status"] = "pending"
        document["customer.tier"] = "gold"
        document["placedAt"] = ["$gte": Date(timeIntervalSince1970: 1_704_067_200)] as Document
        document["total"] = ["$gt": Double(49.5)] as Document
        document["shipments"] = ["$size": Int32(2)] as Document
        document["sku"] = RegularExpression(pattern: "^KLK-", options: "i")
        return document
    }

    private static var spec: QuerySpec {
        QuerySpec(
            db: "shop",
            coll: "orders",
            filter: filter,
            projection: ["_id": Int32(1), "total": Int32(1), "placedAt": Int32(1)],
            sort: ["placedAt": Int32(-1)],
            skip: 40,
            limit: 20
        )
    }

    /// The same query with a collation and a time budget — the two things a driver is most likely
    /// to be unable to carry, which is what puts the warning banners on screen.
    private static var lossySpec: QuerySpec {
        var spec = Self.spec
        spec.collation = ["locale": "en", "strength": Int32(2), "caseFirst": "sideways"]
        spec.maxTimeMS = 3_000
        return spec
    }

    private static let pipeline: [BSONDocument] = [
        ["$match": ["status": "pending"] as BSONDocument],
        ["$group": ["_id": "$customer.tier", "n": ["$sum": Int32(1)] as BSONDocument] as BSONDocument],
        ["$sort": ["n": Int32(-1)] as BSONDocument],
    ]

    /// A URI with a password in it, so every frame also shows the redaction working.
    private static let uri = "mongodb://kalki:kalki-pw@127.0.0.1:27021/?authSource=admin"

    @MainActor
    private static func model(
        source: CodeExportSource,
        language: CodeLanguage,
        includeBoilerplate: Bool = true
    ) -> CodeExportModel {
        CodeExportModel(
            source: source,
            connectionURI: uri,
            language: language,
            includeBoilerplate: includeBoilerplate,
            toasts: ToastCenter()
        )
    }

    // MARK: - Languages

    private static var languageCases: [SnapshotCase] {
        CodeLanguage.allCases.map { language in
            SnapshotCase(name: "code-export-\(language.rawValue)", size: sheetSize) {
                frame {
                    CodeExportSheet(model: model(source: .find(spec), language: language)) {}
                }
            }
        }
    }

    // MARK: - States

    private static var stateCases: [SnapshotCase] {
        [
            SnapshotCase(name: "code-export-aggregate", size: sheetSize) {
                frame {
                    CodeExportSheet(
                        model: model(
                            source: .aggregate(db: "shop", coll: "orders", pipeline: pipeline),
                            language: .node
                        )
                    ) {}
                }
            },

            // Nothing compiled yet: the sheet says so instead of offering a snippet that reads
            // the whole collection.
            SnapshotCase(name: "code-export-empty-pipeline", size: sheetSize) {
                frame {
                    CodeExportSheet(
                        model: model(
                            source: .aggregate(db: "shop", coll: "orders", pipeline: []),
                            language: .mongosh
                        )
                    ) {}
                }
            },

            // Two driver gaps at once — an unsupported collation option and a time budget
            // MongoKitten has no field for.
            SnapshotCase(name: "code-export-lossy", size: sheetSize) {
                frame {
                    CodeExportSheet(model: model(source: .find(lossySpec), language: .swift)) {}
                }
            },

            SnapshotCase(name: "code-export-expression-only", size: sheetSize) {
                frame {
                    CodeExportSheet(
                        model: model(source: .find(spec), language: .go, includeBoilerplate: false)
                    ) {}
                }
            },
        ]
    }
}
