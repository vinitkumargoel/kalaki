import Foundation

/// Which vocabulary an editor speaks (QRY-5).
///
/// One completion engine serves every BSON editor in the app; the only thing that differs between
/// them is *which terms are legal here*. `$set` typed into a find filter is a field literally named
/// `$set` — almost always a mistake — and `$match` in an update document means nothing at all.
/// Encoding that in one enum is what keeps the engine from having to know which feature is asking.
enum QueryDialect: String, CaseIterable, Sendable {

    /// The `FILTER` bar (QRY-1), and the body of a `$match` stage.
    case findFilter

    /// The Options panel's projection field (QRY-2).
    case projection

    /// The Options panel's sort field (QRY-2).
    case sort

    /// The Options panel's collation field (QRY-2).
    case collation

    /// Update Many's update document (CRUD-5) — the `$set` / `$inc` / `$push` side.
    case updateDocument

    /// Insert and Edit (CRUD-1/2): a whole document. Field names and type helpers, no operators.
    case documentLiteral

    /// One aggregation stage card (AGG-1).
    case aggregationStage

    /// The whole `[ … ]` pipeline editor.
    case aggregationPipeline

    /// The Validation tab's `$jsonSchema` rule editor.
    case jsonSchema

    // MARK: - What this dialect offers

    /// `true` where a bare key position should suggest the collection's field paths.
    ///
    /// False for `collation` and `jsonSchema`, whose keys come from a fixed spec rather than from
    /// the data — offering `customer.email` as a collation key would be nonsense.
    var suggestsFieldNames: Bool {
        switch self {
        case .findFilter, .projection, .sort, .updateDocument, .documentLiteral,
             .aggregationStage, .aggregationPipeline:
            return true
        case .collation, .jsonSchema:
            return false
        }
    }

    /// `true` where `ObjectId("…")` / `ISODate("…")` and friends belong in a value position.
    var suggestsTypeHelpers: Bool {
        switch self {
        case .findFilter, .updateDocument, .documentLiteral, .aggregationStage, .aggregationPipeline:
            return true
        case .projection, .sort, .collation, .jsonSchema:
            return false
        }
    }

    /// The term kinds this dialect draws on, in the order their sections appear.
    var termKinds: [QueryTerm.Kind] {
        switch self {
        case .findFilter:
            return [.queryOperator, .typeHelper, .literal]
        case .projection:
            return [.projectionValue, .literal]
        case .sort:
            return [.sortValue, .literal]
        case .collation:
            return [.collationKeyword, .literal]
        case .updateDocument:
            return [.updateOperator, .typeHelper, .literal]
        case .documentLiteral:
            return [.typeHelper, .literal]
        case .aggregationStage, .aggregationPipeline:
            return [.aggregationStage, .aggregationExpression, .variable, .typeHelper, .literal]
        case .jsonSchema:
            return [.schemaKeyword, .literal]
        }
    }

    /// Human name, used in the completion panel's footer and in accessibility labels.
    var label: String {
        switch self {
        case .findFilter: return "filter"
        case .projection: return "projection"
        case .sort: return "sort"
        case .collation: return "collation"
        case .updateDocument: return "update"
        case .documentLiteral: return "document"
        case .aggregationStage: return "stage"
        case .aggregationPipeline: return "pipeline"
        case .jsonSchema: return "schema rule"
        }
    }

    /// `true` when the editor holds a pipeline — the outermost container is `[ … ]`, not `{ … }`,
    /// so an empty document at the top level means "a stage", not "a field".
    var isPipeline: Bool { self == .aggregationPipeline }
}
