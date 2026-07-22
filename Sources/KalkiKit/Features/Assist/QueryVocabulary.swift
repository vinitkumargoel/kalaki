import Foundation

// MARK: - Term

/// One thing the completion panel can offer (QRY-5).
///
/// Every entry carries a one-sentence summary and a template body rather than a bare name, for the
/// same reason ``AggregationOperator`` does: a half-written expression that already has the right
/// shape is the difference between "I can see what this wants" and a trip to the manual.
struct QueryTerm: Identifiable, Hashable, Sendable {

    /// What sort of thing this is — shown as the row's kind and used to section the panel.
    /// "Is this a key, is this a keyword" is answered here.
    enum Kind: String, Hashable, Sendable, CaseIterable {
        case queryOperator
        case updateOperator
        case aggregationStage
        case aggregationExpression
        /// `ObjectId(…)`, `ISODate(…)` — the relaxed-JSON constructors ``RelaxedJSONParser`` takes.
        case typeHelper
        /// `true`, `false`, `null`.
        case literal
        /// `1` / `0` in a projection.
        case projectionValue
        /// `1` / `-1` in a sort.
        case sortValue
        case collationKeyword
        case schemaKeyword
        /// `$$ROOT`, `$$NOW`.
        case variable

        /// Two-letter tag shown at the left of a completion row.
        var tag: String {
            switch self {
            case .queryOperator, .aggregationExpression: return "op"
            case .updateOperator: return "up"
            case .aggregationStage: return "st"
            case .typeHelper: return "fn"
            case .literal, .projectionValue, .sortValue: return "val"
            case .collationKeyword, .schemaKeyword: return "key"
            case .variable: return "var"
            }
        }

        /// Spoken form for VoiceOver (NFR-2) — "op" would be read as a word.
        var spokenName: String {
            switch self {
            case .queryOperator: return "query operator"
            case .updateOperator: return "update operator"
            case .aggregationStage: return "aggregation stage"
            case .aggregationExpression: return "aggregation operator"
            case .typeHelper: return "type constructor"
            case .literal: return "literal"
            case .projectionValue: return "projection value"
            case .sortValue: return "sort direction"
            case .collationKeyword: return "collation option"
            case .schemaKeyword: return "schema keyword"
            case .variable: return "variable"
            }
        }
    }

    /// What the operator's argument must be — the basis of the ``QueryLint`` type checks.
    enum ArgumentShape: String, Hashable, Sendable {
        case array
        case document
        case number
        case string
        case boolean
        case regex
        /// An aggregation expression, which may be any of the above.
        case expression
        case any
    }

    /// Including any leading `$`.
    let name: String
    let kind: Kind
    /// Section header in the panel.
    let group: String
    /// One sentence, shown beside the highlighted row.
    let summary: String
    let argument: ArgumentShape
    /// What accepting inserts. ``Snippet/plain`` inserts `name` alone.
    let snippet: Snippet
    /// `$out` / `$merge` write to the server (AGG-5).
    let writes: Bool

    var id: String { name }

    init(
        _ name: String,
        _ kind: Kind,
        group: String,
        summary: String,
        argument: ArgumentShape = .any,
        snippet: Snippet = .plain,
        writes: Bool = false
    ) {
        self.name = name
        self.kind = kind
        self.group = group
        self.summary = summary
        self.argument = argument
        self.snippet = snippet
        self.writes = writes
    }

    /// The text inserted when this term is accepted, with its tab stops.
    func insertion() -> Snippet.Expansion {
        snippet.expanded(fallback: name)
    }
}

// MARK: - Catalogue

/// The one vocabulary every editor draws on.
///
/// Before this there were two disconnected lists: ``AggregationOperator/all`` for the stage picker
/// and ``QuerySyntaxHighlighter/helperKinds`` for colouring. Stages are still *sourced* from
/// `AggregationOperator` rather than copied, so the picker and the completion panel cannot drift
/// apart about what `$lookup` looks like.
enum QueryVocabulary {

    // MARK: Query operators (find filters, `$match`)

    static let queryOperators: [QueryTerm] = [
        // Comparison
        QueryTerm("$eq", .queryOperator, group: "Comparison",
                  summary: "Matches values equal to the given value.",
                  argument: .any, snippet: Snippet("$eq: ${1:value}")),
        QueryTerm("$ne", .queryOperator, group: "Comparison",
                  summary: "Matches values not equal to the given value.",
                  argument: .any, snippet: Snippet("$ne: ${1:value}")),
        QueryTerm("$gt", .queryOperator, group: "Comparison",
                  summary: "Greater than.",
                  argument: .any, snippet: Snippet("$gt: ${1:value}")),
        QueryTerm("$gte", .queryOperator, group: "Comparison",
                  summary: "Greater than or equal to.",
                  argument: .any, snippet: Snippet("$gte: ${1:value}")),
        QueryTerm("$lt", .queryOperator, group: "Comparison",
                  summary: "Less than.",
                  argument: .any, snippet: Snippet("$lt: ${1:value}")),
        QueryTerm("$lte", .queryOperator, group: "Comparison",
                  summary: "Less than or equal to.",
                  argument: .any, snippet: Snippet("$lte: ${1:value}")),
        QueryTerm("$in", .queryOperator, group: "Comparison",
                  summary: "Matches any value in the given array.",
                  argument: .array, snippet: Snippet("$in: [${1:value}]")),
        QueryTerm("$nin", .queryOperator, group: "Comparison",
                  summary: "Matches none of the values in the given array.",
                  argument: .array, snippet: Snippet("$nin: [${1:value}]")),

        // Logical
        QueryTerm("$and", .queryOperator, group: "Logical",
                  summary: "All of the given filters must match.",
                  argument: .array, snippet: Snippet("$and: [{ ${1:field}: ${2:value} }, { ${3:field}: ${4:value} }]")),
        QueryTerm("$or", .queryOperator, group: "Logical",
                  summary: "At least one of the given filters must match.",
                  argument: .array, snippet: Snippet("$or: [{ ${1:field}: ${2:value} }, { ${3:field}: ${4:value} }]")),
        QueryTerm("$nor", .queryOperator, group: "Logical",
                  summary: "None of the given filters may match.",
                  argument: .array, snippet: Snippet("$nor: [{ ${1:field}: ${2:value} }]")),
        QueryTerm("$not", .queryOperator, group: "Logical",
                  summary: "Inverts the operator expression that follows it.",
                  argument: .document, snippet: Snippet("$not: { ${1:$gt}: ${2:value} }")),

        // Element
        QueryTerm("$exists", .queryOperator, group: "Element",
                  summary: "Matches documents that have (or lack) the field — including nulls.",
                  argument: .boolean, snippet: Snippet("$exists: ${1:true}")),
        QueryTerm("$type", .queryOperator, group: "Element",
                  summary: "Matches documents where the field has the given BSON type.",
                  argument: .any, snippet: Snippet("$type: \"${1:string}\"")),

        // Arrays
        QueryTerm("$all", .queryOperator, group: "Arrays",
                  summary: "The array field must contain every one of these values.",
                  argument: .array, snippet: Snippet("$all: [${1:value}]")),
        QueryTerm("$elemMatch", .queryOperator, group: "Arrays",
                  summary: "One single array element must satisfy all of these conditions at once.",
                  argument: .document, snippet: Snippet("$elemMatch: { ${1:field}: ${2:value} }")),
        QueryTerm("$size", .queryOperator, group: "Arrays",
                  summary: "The array field must have exactly this many elements.",
                  argument: .number, snippet: Snippet("$size: ${1:0}")),

        // Evaluation
        QueryTerm("$regex", .queryOperator, group: "Evaluation",
                  summary: "Matches the field against a regular expression.",
                  argument: .regex, snippet: Snippet("$regex: \"${1:pattern}\", $options: \"${2:i}\"")),
        QueryTerm("$options", .queryOperator, group: "Evaluation",
                  summary: "Regex flags — `i` ignore case, `m` multiline, `x` extended, `s` dot-all.",
                  argument: .string, snippet: Snippet("$options: \"${1:i}\"")),
        QueryTerm("$expr", .queryOperator, group: "Evaluation",
                  summary: "Uses an aggregation expression, so one field can be compared to another.",
                  argument: .expression, snippet: Snippet("$expr: { ${1:$gt}: [\"$${2:field}\", \"$${3:other}\"] }")),
        QueryTerm("$mod", .queryOperator, group: "Evaluation",
                  summary: "Matches when the field divided by the divisor leaves the given remainder.",
                  argument: .array, snippet: Snippet("$mod: [${1:divisor}, ${2:remainder}]")),
        QueryTerm("$jsonSchema", .queryOperator, group: "Evaluation",
                  summary: "Matches documents that satisfy the given JSON schema.",
                  argument: .document, snippet: Snippet("$jsonSchema: { ${1:bsonType}: \"object\" }")),
        QueryTerm("$text", .queryOperator, group: "Evaluation",
                  summary: "Full-text search. Requires a text index on the collection.",
                  argument: .document, snippet: Snippet("$text: { $search: \"${1:terms}\" }")),
        QueryTerm("$where", .queryOperator, group: "Evaluation",
                  summary: "Runs JavaScript on the server for every document — slow, and cannot use an index.",
                  argument: .string, snippet: Snippet("$where: \"${1:this.a === this.b}\"")),

        // Geospatial
        QueryTerm("$geoWithin", .queryOperator, group: "Geospatial",
                  summary: "Matches points that fall inside the given shape.",
                  argument: .document,
                  snippet: Snippet("$geoWithin: { $geometry: { type: \"Polygon\", coordinates: [${1:rings}] } }")),
        QueryTerm("$geoIntersects", .queryOperator, group: "Geospatial",
                  summary: "Matches geometry that intersects the given shape.",
                  argument: .document,
                  snippet: Snippet("$geoIntersects: { $geometry: { type: \"${1:Point}\", coordinates: [${2:0}, ${3:0}] } }")),
        QueryTerm("$near", .queryOperator, group: "Geospatial",
                  summary: "Sorts matches by distance from a point. Requires a geospatial index.",
                  argument: .document,
                  snippet: Snippet("$near: { $geometry: { type: \"Point\", coordinates: [${1:0}, ${2:0}] }, $maxDistance: ${3:1000} }")),
    ]

    // MARK: Update operators (Update Many, Edit)

    static let updateOperators: [QueryTerm] = [
        QueryTerm("$set", .updateOperator, group: "Field updates",
                  summary: "Sets the value of the listed fields, leaving the rest of the document alone.",
                  argument: .document, snippet: Snippet("$set: { ${1:field}: ${2:value} }"), writes: true),
        QueryTerm("$unset", .updateOperator, group: "Field updates",
                  summary: "Removes the listed fields from the document.",
                  argument: .document, snippet: Snippet("$unset: { ${1:field}: \"\" }"), writes: true),
        QueryTerm("$inc", .updateOperator, group: "Field updates",
                  summary: "Adds the given amount to a numeric field — negative to subtract.",
                  argument: .document, snippet: Snippet("$inc: { ${1:field}: ${2:1} }"), writes: true),
        QueryTerm("$mul", .updateOperator, group: "Field updates",
                  summary: "Multiplies a numeric field by the given amount.",
                  argument: .document, snippet: Snippet("$mul: { ${1:field}: ${2:2} }"), writes: true),
        QueryTerm("$rename", .updateOperator, group: "Field updates",
                  summary: "Renames a field, keeping its value.",
                  argument: .document, snippet: Snippet("$rename: { ${1:oldName}: \"${2:newName}\" }"), writes: true),
        QueryTerm("$min", .updateOperator, group: "Field updates",
                  summary: "Sets the field only if the given value is smaller than what is there.",
                  argument: .document, snippet: Snippet("$min: { ${1:field}: ${2:value} }"), writes: true),
        QueryTerm("$max", .updateOperator, group: "Field updates",
                  summary: "Sets the field only if the given value is larger than what is there.",
                  argument: .document, snippet: Snippet("$max: { ${1:field}: ${2:value} }"), writes: true),
        QueryTerm("$currentDate", .updateOperator, group: "Field updates",
                  summary: "Sets the field to the server's current date.",
                  argument: .document, snippet: Snippet("$currentDate: { ${1:updatedAt}: true }"), writes: true),
        QueryTerm("$setOnInsert", .updateOperator, group: "Field updates",
                  summary: "Sets the field only when an upsert actually creates the document.",
                  argument: .document, snippet: Snippet("$setOnInsert: { ${1:field}: ${2:value} }"), writes: true),

        QueryTerm("$push", .updateOperator, group: "Arrays",
                  summary: "Appends a value to an array field.",
                  argument: .document, snippet: Snippet("$push: { ${1:field}: ${2:value} }"), writes: true),
        QueryTerm("$addToSet", .updateOperator, group: "Arrays",
                  summary: "Appends a value only if the array does not already contain it.",
                  argument: .document, snippet: Snippet("$addToSet: { ${1:field}: ${2:value} }"), writes: true),
        QueryTerm("$pull", .updateOperator, group: "Arrays",
                  summary: "Removes every array element matching the given condition.",
                  argument: .document, snippet: Snippet("$pull: { ${1:field}: ${2:value} }"), writes: true),
        QueryTerm("$pullAll", .updateOperator, group: "Arrays",
                  summary: "Removes every listed value from the array.",
                  argument: .document, snippet: Snippet("$pullAll: { ${1:field}: [${2:value}] }"), writes: true),
        QueryTerm("$pop", .updateOperator, group: "Arrays",
                  summary: "Removes the first (-1) or last (1) element of an array.",
                  argument: .document, snippet: Snippet("$pop: { ${1:field}: ${2:1} }"), writes: true),
        QueryTerm("$each", .updateOperator, group: "Arrays",
                  summary: "Used inside $push or $addToSet to add several values at once.",
                  argument: .array, snippet: Snippet("$each: [${1:value}]"), writes: true),
    ]

    // MARK: Aggregation

    /// Sourced from ``AggregationOperator/all`` so the stage picker (AGG-1) and the completion
    /// panel insert byte-identical text. The picker's templates have no placeholders, so these
    /// arrive as literal insertions rather than tab-stop snippets.
    static var aggregationStages: [QueryTerm] {
        AggregationOperator.all.map { operation in
            QueryTerm(
                operation.name,
                .aggregationStage,
                group: operation.category.rawValue,
                summary: operation.summary,
                argument: .any,
                snippet: Snippet(operation.template),
                writes: operation.writes
            )
        }
    }

    static let aggregationExpressions: [QueryTerm] = [
        QueryTerm("$sum", .aggregationExpression, group: "Accumulators",
                  summary: "Adds up the values. `{ $sum: 1 }` counts documents.",
                  argument: .expression, snippet: Snippet("$sum: ${1:1}")),
        QueryTerm("$avg", .aggregationExpression, group: "Accumulators",
                  summary: "Mean of the values, ignoring non-numeric ones.",
                  argument: .expression, snippet: Snippet("$avg: \"$${1:field}\"")),
        QueryTerm("$count", .aggregationExpression, group: "Accumulators",
                  summary: "Number of documents in the group.",
                  argument: .document, snippet: Snippet("$count: { }")),
        QueryTerm("$first", .aggregationExpression, group: "Accumulators",
                  summary: "Value from the first document in the group — meaningful only after a $sort.",
                  argument: .expression, snippet: Snippet("$first: \"$${1:field}\"")),
        QueryTerm("$last", .aggregationExpression, group: "Accumulators",
                  summary: "Value from the last document in the group.",
                  argument: .expression, snippet: Snippet("$last: \"$${1:field}\"")),

        QueryTerm("$cond", .aggregationExpression, group: "Conditionals",
                  summary: "If / then / else in an expression.",
                  argument: .document,
                  snippet: Snippet("$cond: { if: ${1:condition}, then: ${2:value}, else: ${3:other} }")),
        QueryTerm("$ifNull", .aggregationExpression, group: "Conditionals",
                  summary: "Falls back to the second value when the first is null or missing.",
                  argument: .array, snippet: Snippet("$ifNull: [\"$${1:field}\", ${2:fallback}]")),
        QueryTerm("$switch", .aggregationExpression, group: "Conditionals",
                  summary: "The first matching branch wins.",
                  argument: .document,
                  snippet: Snippet("$switch: { branches: [{ case: ${1:condition}, then: ${2:value} }], default: ${3:other} }")),

        QueryTerm("$concat", .aggregationExpression, group: "Strings",
                  summary: "Joins strings together.",
                  argument: .array, snippet: Snippet("$concat: [\"$${1:field}\", \"${2: }\"]")),
        QueryTerm("$toUpper", .aggregationExpression, group: "Strings",
                  summary: "Upper-cases a string.",
                  argument: .expression, snippet: Snippet("$toUpper: \"$${1:field}\"")),
        QueryTerm("$toLower", .aggregationExpression, group: "Strings",
                  summary: "Lower-cases a string.",
                  argument: .expression, snippet: Snippet("$toLower: \"$${1:field}\"")),
        QueryTerm("$split", .aggregationExpression, group: "Strings",
                  summary: "Splits a string into an array on a delimiter.",
                  argument: .array, snippet: Snippet("$split: [\"$${1:field}\", \"${2:,}\"]")),
        QueryTerm("$regexMatch", .aggregationExpression, group: "Strings",
                  summary: "True when the string matches the pattern.",
                  argument: .document,
                  snippet: Snippet("$regexMatch: { input: \"$${1:field}\", regex: \"${2:pattern}\" }")),

        QueryTerm("$dateToString", .aggregationExpression, group: "Dates",
                  summary: "Formats a date as a string.",
                  argument: .document,
                  snippet: Snippet("$dateToString: { format: \"${1:%Y-%m-%d}\", date: \"$${2:field}\" }")),
        QueryTerm("$dateTrunc", .aggregationExpression, group: "Dates",
                  summary: "Rounds a date down to the start of a unit — the usual way to bucket by day or month.",
                  argument: .document,
                  snippet: Snippet("$dateTrunc: { date: \"$${1:field}\", unit: \"${2:day}\" }")),
        QueryTerm("$year", .aggregationExpression, group: "Dates",
                  summary: "Year component of a date.",
                  argument: .expression, snippet: Snippet("$year: \"$${1:field}\"")),
        QueryTerm("$month", .aggregationExpression, group: "Dates",
                  summary: "Month component of a date, 1 through 12.",
                  argument: .expression, snippet: Snippet("$month: \"$${1:field}\"")),

        QueryTerm("$add", .aggregationExpression, group: "Arithmetic",
                  summary: "Adds numbers, or adds milliseconds to a date.",
                  argument: .array, snippet: Snippet("$add: [\"$${1:field}\", ${2:1}]")),
        QueryTerm("$subtract", .aggregationExpression, group: "Arithmetic",
                  summary: "Subtracts the second value from the first.",
                  argument: .array, snippet: Snippet("$subtract: [\"$${1:field}\", ${2:1}]")),
        QueryTerm("$multiply", .aggregationExpression, group: "Arithmetic",
                  summary: "Multiplies the values together.",
                  argument: .array, snippet: Snippet("$multiply: [\"$${1:field}\", ${2:1}]")),
        QueryTerm("$divide", .aggregationExpression, group: "Arithmetic",
                  summary: "Divides the first value by the second.",
                  argument: .array, snippet: Snippet("$divide: [\"$${1:field}\", ${2:1}]")),
        QueryTerm("$round", .aggregationExpression, group: "Arithmetic",
                  summary: "Rounds a number to the given number of decimal places.",
                  argument: .array, snippet: Snippet("$round: [\"$${1:field}\", ${2:2}]")),

        QueryTerm("$size", .aggregationExpression, group: "Arrays",
                  summary: "Number of elements in an array.",
                  argument: .expression, snippet: Snippet("$size: \"$${1:field}\"")),
        QueryTerm("$arrayElemAt", .aggregationExpression, group: "Arrays",
                  summary: "Element at the given index; negative counts from the end.",
                  argument: .array, snippet: Snippet("$arrayElemAt: [\"$${1:field}\", ${2:0}]")),
        QueryTerm("$filter", .aggregationExpression, group: "Arrays",
                  summary: "Keeps only the array elements matching a condition.",
                  argument: .document,
                  snippet: Snippet("$filter: { input: \"$${1:field}\", as: \"${2:item}\", cond: ${3:condition} }")),
        QueryTerm("$map", .aggregationExpression, group: "Arrays",
                  summary: "Applies an expression to every element of an array.",
                  argument: .document,
                  snippet: Snippet("$map: { input: \"$${1:field}\", as: \"${2:item}\", in: ${3:expression} }")),
        QueryTerm("$reduce", .aggregationExpression, group: "Arrays",
                  summary: "Folds an array down to a single value.",
                  argument: .document,
                  snippet: Snippet("$reduce: { input: \"$${1:field}\", initialValue: ${2:0}, in: ${3:expression} }")),

        QueryTerm("$toString", .aggregationExpression, group: "Conversion",
                  summary: "Converts a value to a string.",
                  argument: .expression, snippet: Snippet("$toString: \"$${1:field}\"")),
        QueryTerm("$toInt", .aggregationExpression, group: "Conversion",
                  summary: "Converts a value to a 32-bit integer.",
                  argument: .expression, snippet: Snippet("$toInt: \"$${1:field}\"")),
        QueryTerm("$toDouble", .aggregationExpression, group: "Conversion",
                  summary: "Converts a value to a double.",
                  argument: .expression, snippet: Snippet("$toDouble: \"$${1:field}\"")),
        QueryTerm("$toDate", .aggregationExpression, group: "Conversion",
                  summary: "Converts a value to a date.",
                  argument: .expression, snippet: Snippet("$toDate: \"$${1:field}\"")),
        QueryTerm("$toObjectId", .aggregationExpression, group: "Conversion",
                  summary: "Converts a 24-character hex string to an ObjectId.",
                  argument: .expression, snippet: Snippet("$toObjectId: \"$${1:field}\"")),
        QueryTerm("$literal", .aggregationExpression, group: "Conversion",
                  summary: "Returns the value as-is, without treating a leading $ as a field path.",
                  argument: .any, snippet: Snippet("$literal: ${1:value}")),
    ]

    static let variables: [QueryTerm] = [
        QueryTerm("$$ROOT", .variable, group: "Variables",
                  summary: "The whole document entering this stage."),
        QueryTerm("$$NOW", .variable, group: "Variables",
                  summary: "The server's current time, identical for every document in the query."),
        QueryTerm("$$CURRENT", .variable, group: "Variables",
                  summary: "The document as it stands at this point in the pipeline."),
        QueryTerm("$$REMOVE", .variable, group: "Variables",
                  summary: "Assigning this to a field in $project drops the field conditionally."),
    ]

    // MARK: Type helpers

    /// The relaxed-JSON constructors ``RelaxedJSONParser`` accepts. Kept in step with
    /// ``QuerySyntaxHighlighter/helperKinds`` — anything coloured as a helper is offered here, so
    /// the panel can never suggest something the parser would reject.
    static let typeHelpers: [QueryTerm] = [
        QueryTerm("ObjectId", .typeHelper, group: "Types",
                  summary: "A 24-character hex document identifier.",
                  argument: .string, snippet: Snippet("ObjectId(\"${1:507f1f77bcf86cd799439011}\")")),
        QueryTerm("ISODate", .typeHelper, group: "Types",
                  summary: "A date, written in ISO-8601.",
                  argument: .string, snippet: Snippet("ISODate(\"${1:2024-01-01}\")")),
        QueryTerm("Date", .typeHelper, group: "Types",
                  summary: "A date. Same as ISODate.",
                  argument: .string, snippet: Snippet("Date(\"${1:2024-01-01}\")")),
        QueryTerm("NumberDecimal", .typeHelper, group: "Types",
                  summary: "An exact 128-bit decimal — what money should be stored as.",
                  argument: .string, snippet: Snippet("NumberDecimal(\"${1:0.00}\")")),
        QueryTerm("NumberLong", .typeHelper, group: "Types",
                  summary: "A 64-bit integer.",
                  argument: .any, snippet: Snippet("NumberLong(\"${1:0}\")")),
        QueryTerm("NumberInt", .typeHelper, group: "Types",
                  summary: "A 32-bit integer.",
                  argument: .any, snippet: Snippet("NumberInt(${1:0})")),
        QueryTerm("UUID", .typeHelper, group: "Types",
                  summary: "A UUID, stored as binary subtype 4.",
                  argument: .string, snippet: Snippet("UUID(\"${1:00000000-0000-0000-0000-000000000000}\")")),
        QueryTerm("BinData", .typeHelper, group: "Types",
                  summary: "Binary data with a subtype and base64 payload.",
                  argument: .any, snippet: Snippet("BinData(${1:0}, \"${2:}\")")),
        QueryTerm("Timestamp", .typeHelper, group: "Types",
                  summary: "An internal replication timestamp — not a date.",
                  argument: .any, snippet: Snippet("Timestamp(${1:0}, ${2:0})")),
        QueryTerm("MinKey", .typeHelper, group: "Types",
                  summary: "Sorts below every other BSON value."),
        QueryTerm("MaxKey", .typeHelper, group: "Types",
                  summary: "Sorts above every other BSON value."),
    ]

    static let literals: [QueryTerm] = [
        QueryTerm("true", .literal, group: "Literals", summary: "Boolean true.", argument: .boolean),
        QueryTerm("false", .literal, group: "Literals", summary: "Boolean false.", argument: .boolean),
        QueryTerm("null", .literal, group: "Literals",
                  summary: "Null. Note that a filter of null also matches documents missing the field."),
    ]

    // MARK: Small fixed vocabularies

    static let projectionValues: [QueryTerm] = [
        QueryTerm("1", .projectionValue, group: "Include or exclude", summary: "Include this field."),
        QueryTerm("0", .projectionValue, group: "Include or exclude", summary: "Exclude this field."),
        QueryTerm("$slice", .projectionValue, group: "Array slice",
                  summary: "Returns only part of an array field.",
                  argument: .any, snippet: Snippet("$slice: ${1:10}")),
        QueryTerm("$elemMatch", .projectionValue, group: "Array slice",
                  summary: "Returns only the first array element that matches.",
                  argument: .document, snippet: Snippet("$elemMatch: { ${1:field}: ${2:value} }")),
    ]

    static let sortValues: [QueryTerm] = [
        QueryTerm("1", .sortValue, group: "Direction", summary: "Ascending — smallest first."),
        QueryTerm("-1", .sortValue, group: "Direction", summary: "Descending — largest first."),
    ]

    static let collationKeywords: [QueryTerm] = [
        QueryTerm("locale", .collationKeyword, group: "Collation",
                  summary: "Language the comparison follows, such as \"en\" or \"de\".",
                  argument: .string, snippet: Snippet("locale: \"${1:en}\"")),
        QueryTerm("strength", .collationKeyword, group: "Collation",
                  summary: "1 ignores case and accents, 2 ignores case, 3 compares everything.",
                  argument: .number, snippet: Snippet("strength: ${1:2}")),
        QueryTerm("caseLevel", .collationKeyword, group: "Collation",
                  summary: "Whether case is considered at strength 1 or 2.",
                  argument: .boolean, snippet: Snippet("caseLevel: ${1:false}")),
        QueryTerm("caseFirst", .collationKeyword, group: "Collation",
                  summary: "Whether upper or lower case sorts first.",
                  argument: .string, snippet: Snippet("caseFirst: \"${1:off}\"")),
        QueryTerm("numericOrdering", .collationKeyword, group: "Collation",
                  summary: "Compares digit runs as numbers, so \"10\" sorts after \"9\".",
                  argument: .boolean, snippet: Snippet("numericOrdering: ${1:true}")),
        QueryTerm("alternate", .collationKeyword, group: "Collation",
                  summary: "Whether spaces and punctuation are significant.",
                  argument: .string, snippet: Snippet("alternate: \"${1:non-ignorable}\"")),
        QueryTerm("backwards", .collationKeyword, group: "Collation",
                  summary: "Compares accents from the end of the string, as French requires.",
                  argument: .boolean, snippet: Snippet("backwards: ${1:false}")),
    ]

    static let schemaKeywords: [QueryTerm] = [
        QueryTerm("bsonType", .schemaKeyword, group: "Type",
                  summary: "The BSON type this value must have.",
                  argument: .any, snippet: Snippet("bsonType: \"${1:string}\"")),
        QueryTerm("required", .schemaKeyword, group: "Objects",
                  summary: "Field names that must be present.",
                  argument: .array, snippet: Snippet("required: [\"${1:field}\"]")),
        QueryTerm("properties", .schemaKeyword, group: "Objects",
                  summary: "Rules for each named field.",
                  argument: .document, snippet: Snippet("properties: { ${1:field}: { bsonType: \"${2:string}\" } }")),
        QueryTerm("additionalProperties", .schemaKeyword, group: "Objects",
                  summary: "Whether fields not listed in properties are allowed.",
                  argument: .boolean, snippet: Snippet("additionalProperties: ${1:false}")),
        QueryTerm("items", .schemaKeyword, group: "Arrays",
                  summary: "Rules every array element must satisfy.",
                  argument: .document, snippet: Snippet("items: { bsonType: \"${1:string}\" }")),
        QueryTerm("minItems", .schemaKeyword, group: "Arrays",
                  summary: "Fewest elements the array may have.",
                  argument: .number, snippet: Snippet("minItems: ${1:1}")),
        QueryTerm("maxItems", .schemaKeyword, group: "Arrays",
                  summary: "Most elements the array may have.",
                  argument: .number, snippet: Snippet("maxItems: ${1:10}")),
        QueryTerm("uniqueItems", .schemaKeyword, group: "Arrays",
                  summary: "Whether array elements must all differ.",
                  argument: .boolean, snippet: Snippet("uniqueItems: ${1:true}")),
        QueryTerm("minimum", .schemaKeyword, group: "Numbers",
                  summary: "Smallest allowed value.",
                  argument: .number, snippet: Snippet("minimum: ${1:0}")),
        QueryTerm("maximum", .schemaKeyword, group: "Numbers",
                  summary: "Largest allowed value.",
                  argument: .number, snippet: Snippet("maximum: ${1:100}")),
        QueryTerm("minLength", .schemaKeyword, group: "Strings",
                  summary: "Shortest allowed string.",
                  argument: .number, snippet: Snippet("minLength: ${1:1}")),
        QueryTerm("maxLength", .schemaKeyword, group: "Strings",
                  summary: "Longest allowed string.",
                  argument: .number, snippet: Snippet("maxLength: ${1:255}")),
        QueryTerm("pattern", .schemaKeyword, group: "Strings",
                  summary: "Regular expression the string must match.",
                  argument: .string, snippet: Snippet("pattern: \"${1:^.+$}\"")),
        QueryTerm("enum", .schemaKeyword, group: "Values",
                  summary: "The complete set of values allowed.",
                  argument: .array, snippet: Snippet("enum: [\"${1:value}\"]")),
        QueryTerm("description", .schemaKeyword, group: "Values",
                  summary: "Text shown in the validation error when this rule fails.",
                  argument: .string, snippet: Snippet("description: \"${1:must be …}\"")),
    ]

    // MARK: - Lookup

    /// Every term a dialect offers, in section order.
    ///
    /// Deduplicated by name, earliest kind winning. A handful of names are legal as more than one
    /// thing — `$count` is both a pipeline stage and an accumulator — and two rows with the same
    /// name and different summaries is a worse answer than one row describing the common use.
    /// ``QueryDialect/termKinds`` therefore lists kinds in the order they should win.
    static func terms(for dialect: QueryDialect) -> [QueryTerm] {
        var seen = Set<String>()
        return dialect.termKinds
            .flatMap { terms(ofKind: $0) }
            .filter { seen.insert($0.name).inserted }
    }

    static func terms(ofKind kind: QueryTerm.Kind) -> [QueryTerm] {
        switch kind {
        case .queryOperator: return queryOperators
        case .updateOperator: return updateOperators
        case .aggregationStage: return aggregationStages
        case .aggregationExpression: return aggregationExpressions
        case .typeHelper: return typeHelpers
        case .literal: return literals
        case .projectionValue: return projectionValues
        case .sortValue: return sortValues
        case .collationKeyword: return collationKeywords
        case .schemaKeyword: return schemaKeywords
        case .variable: return variables
        }
    }

    /// Looks a term up by exact name within a dialect — the basis of ``QueryLint``'s
    /// "unknown operator" and argument-shape checks.
    static func term(named name: String, in dialect: QueryDialect) -> QueryTerm? {
        terms(for: dialect).first { $0.name == name }
    }

    /// Every `$`-prefixed name that is legal *somewhere*, used to tell "unknown operator" apart
    /// from "operator that does not belong in this dialect".
    static let allOperatorNames: Set<String> = {
        var names = Set<String>()
        for kind in QueryTerm.Kind.allCases {
            for term in terms(ofKind: kind) where term.name.hasPrefix("$") {
                names.insert(term.name)
            }
        }
        return names
    }()
}
