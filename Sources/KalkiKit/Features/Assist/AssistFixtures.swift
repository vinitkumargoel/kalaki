import Foundation
import MongoKitten

/// Deterministic completion state for previews, snapshots and self-tests (QRY-5).
///
/// Sample data lives here and in `#Preview` blocks only — never on a path the running app can
/// reach. Everything below is built by running the real engine over hand-written sources, so a
/// snapshot cannot show a list the engine would not actually produce.
enum AssistFixtures {

    /// A `shop.orders`-shaped field list: two indexed fields, several sampled ones.
    static func orderFields() -> [FieldCandidate] {
        CompletionSources.merge(
            schema: [
                SchemaCache.Field(path: "_id", typeSummary: "oid", presenceFraction: 1, isMixedType: false),
                SchemaCache.Field(path: "status", typeSummary: "str", presenceFraction: 1, isMixedType: false),
                SchemaCache.Field(path: "placedAt", typeSummary: "date", presenceFraction: 1, isMixedType: false),
                SchemaCache.Field(path: "total", typeSummary: "dec", presenceFraction: 0.98, isMixedType: false),
                SchemaCache.Field(path: "customer.email", typeSummary: "str", presenceFraction: 0.94, isMixedType: false),
                SchemaCache.Field(path: "customer.tier", typeSummary: "str", presenceFraction: 0.41, isMixedType: false),
                SchemaCache.Field(path: "items.sku", typeSummary: "str", presenceFraction: 0.99, isMixedType: false),
                SchemaCache.Field(path: "shippedAt", typeSummary: "date · null", presenceFraction: 0.62, isMixedType: true),
            ],
            indexes: [
                IndexKeyPath(path: "_id", indexName: "_id_", position: 0, isUnique: true, isHidden: false),
                IndexKeyPath(path: "status", indexName: "status_1_placedAt_-1", position: 0,
                             isUnique: false, isHidden: false),
                IndexKeyPath(path: "placedAt", indexName: "status_1_placedAt_-1", position: 1,
                             isUnique: false, isHidden: false),
            ]
        )
    }

    static func orderSources(dialect: QueryDialect = .findFilter, hasSchemaSample: Bool = true) -> CompletionSources {
        CompletionSources(
            dialect: dialect,
            fields: orderFields(),
            hasSchemaSample: hasSchemaSample,
            namespace: "shop.orders"
        )
    }

    /// A collection nobody has analysed yet: field names come only from the documents on screen.
    static func pageOnlySources() -> CompletionSources {
        let documents: [BSONDocument] = [
            ["_id": 1, "status": "paid", "total": 120, "customer": ["email": "a@b.c"] as BSONDocument],
            ["_id": 2, "status": "pending", "total": 8],
        ]
        return CompletionSources(
            dialect: .findFilter,
            fields: CompletionSources.merge(
                pageFrequencies: FieldHarvest.frequencies(in: documents),
                pageOrder: FieldHarvest.paths(in: documents),
                pageDocumentCount: documents.count
            ),
            hasSchemaSample: false,
            namespace: "shop.orders"
        )
    }

    /// Runs the real engine at the caret marked by `⌶`.
    static func list(
        _ marked: String,
        dialect: QueryDialect = .findFilter,
        sources: CompletionSources? = nil
    ) -> CompletionList {
        guard let caret = marked.firstIndex(of: "⌶") else { return .none }
        let offset = marked.distance(from: marked.startIndex, to: caret)
        let text = marked.replacingOccurrences(of: "⌶", with: "")
        let context = QueryContext.resolve(text: text, caret: offset, dialect: dialect)
        return CompletionEngine.completions(
            for: context,
            sources: sources ?? orderSources(dialect: dialect)
        )
    }

    /// The state the `#Preview` and the default snapshot show: a half-typed field name.
    static func previewList() -> CompletionList {
        list("{ st⌶ }")
    }

    // MARK: - Scan warning

    /// `shop.orders` loaded, with index hints published and a filter on a field none of them
    /// covers — the state the "this reads the whole collection" line exists for.
    ///
    /// Publishes into the shared ``IndexHintCache`` because that is the only way the model reads
    /// them, exactly as the Indexes tab does. The namespace is the preview fixture's, so it can
    /// never collide with a real connection.
    @MainActor
    static func unindexedFilterModel(
        filter: String = "{ \"customer.email\": \"ana@example.com\" }"
    ) -> DocumentsModel {
        let model = DocumentsPreviewFixtures.loadedModel()
        model.draft.filterText = filter

        IndexHintCache.shared.store(
            [
                IndexInfo(name: "_id_", key: ["_id": 1], isUnique: true,
                          isSparse: false, isHidden: false),
                IndexInfo(name: "status_1_placedAt_-1", key: ["status": 1, "placedAt": -1],
                          isUnique: false, isSparse: false, isHidden: false),
            ],
            connectionID: DocumentsPreviewFixtures.connectionID,
            namespace: "shop.orders"
        )
        return model
    }
}
