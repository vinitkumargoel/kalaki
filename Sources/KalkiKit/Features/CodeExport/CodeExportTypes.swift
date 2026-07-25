import Foundation
import MongoKitten

// MARK: - Language

/// The six targets "Export to language" emits (GAPS §3).
///
/// Compass and Studio 3T both stop at the mainstream drivers; Swift is here because nobody else
/// emits it and Kalki is a Swift app talking to a Swift driver — the one snippet its author can
/// vouch for line by line.
enum CodeLanguage: String, CaseIterable, Identifiable, Sendable {
    case mongosh
    case node
    case python
    case java
    case go
    case swift

    var id: String { rawValue }

    /// Segmented-picker label. Short, because six of them share one row.
    var title: String {
        switch self {
        case .mongosh: return "mongosh"
        case .node: return "Node.js"
        case .python: return "Python"
        case .java: return "Java"
        case .go: return "Go"
        case .swift: return "Swift"
        }
    }

    /// Which driver and dialect the snippet is written against — the user has to know this
    /// before pasting, so it is stated under the picker rather than buried in a comment.
    var driverNote: String {
        switch self {
        case .mongosh: return "mongosh 2.x shell syntax"
        case .node: return "Node driver 6.x · ESM, top-level await"
        case .python: return "PyMongo 4.x"
        case .java: return "Java driver 5.x · synchronous"
        case .go: return "mongo-driver v2"
        case .swift: return "MongoKitten 7 · async/await"
        }
    }

    var fileExtension: String {
        switch self {
        case .mongosh: return "js"
        case .node: return "mjs"
        case .python: return "py"
        case .java: return "java"
        case .go: return "go"
        case .swift: return "swift"
        }
    }

    /// One level of indentation in this language's house style.
    var indentUnit: String {
        switch self {
        case .mongosh, .node: return "  "
        case .python, .java, .swift: return "    "
        case .go: return "\t"
        }
    }

    /// Line-comment marker, used for the header the snippet opens with.
    var lineComment: String {
        switch self {
        case .python: return "#"
        default: return "//"
        }
    }
}

// MARK: - Source

/// What is being exported: a find as the query bar composed it, or a pipeline as the aggregation
/// builder compiled it.
///
/// Shaped like ``ExplainSource`` on purpose — the two features take the same two hand-offs, and a
/// caller that can open Explain can open this with the same value.
enum CodeExportSource: Hashable, Sendable {
    case find(QuerySpec)
    case aggregate(db: String, coll: String, pipeline: [BSONDocument])

    var database: String {
        switch self {
        case .find(let spec): return spec.db
        case .aggregate(let db, _, _): return db
        }
    }

    var collection: String {
        switch self {
        case .find(let spec): return spec.coll
        case .aggregate(_, let coll, _): return coll
        }
    }

    var namespace: String { database + "." + collection }

    /// `find` / `aggregate · 3 stages` — the kind label in the sheet header.
    var kindText: String {
        switch self {
        case .find: return "find"
        case .aggregate(_, _, let pipeline):
            return "aggregate · \(pipeline.count) stage\(pipeline.count == 1 ? "" : "s")"
        }
    }

    /// True when there is nothing to export — an aggregation with no compiled stages. A find is
    /// never empty: `{ }` is a real query.
    var isEmpty: Bool {
        switch self {
        case .find: return false
        case .aggregate(_, _, let pipeline): return pipeline.isEmpty
        }
    }
}

// MARK: - Request

/// Everything ``CodeExporter`` needs. A value type with no server access, so the generator is
/// exercised entirely by unit tests.
struct CodeExportRequest: Hashable, Sendable {

    var source: CodeExportSource
    var language: CodeLanguage

    /// Imports, the driver connection line and the surrounding `main` when true; just the query
    /// expression when false.
    var includeBoilerplate: Bool

    /// The connection string to put in the snippet. **Always** passed through
    /// ``CodeExporter/redactedURI(_:)`` before it reaches the output, so a password can never
    /// land in code the user pastes into a ticket (NFR-4).
    var connectionURI: String

    init(
        source: CodeExportSource,
        language: CodeLanguage,
        includeBoilerplate: Bool = true,
        connectionURI: String
    ) {
        self.source = source
        self.language = language
        self.includeBoilerplate = includeBoilerplate
        self.connectionURI = connectionURI
    }
}

// MARK: - Result

/// The generated snippet plus anything the target could not express.
///
/// `notes` exists because a driver gap must not be silent: MongoKitten 7's `FindCommand` has no
/// `maxTimeMS` field, so a Swift export of a query that sets one is a *lossy* export, and the
/// sheet says so in a warning banner rather than handing over code that quietly drops the budget.
struct CodeExportResult: Equatable, Sendable {

    var code: String

    /// User-facing sentences. Empty for the overwhelming majority of exports.
    var notes: [String]

    init(code: String, notes: [String] = []) {
        self.code = code
        self.notes = notes
    }
}
