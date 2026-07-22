import Foundation
import MongoKitten

// MARK: - Cell address

/// A cell inside the current page: which document (by ``DocumentKey``) and which top-level field.
///
/// Keyed by the document rather than by row index so a focused cell survives a re-query that
/// returns the same documents in a different order.
struct TableCellAddress: Hashable {
    let key: DocumentKey
    let field: String
}

// MARK: - Change Type ▸ (CRUD-3)

/// The target types offered by the cell context menu's **Change Type ▸** submenu.
///
/// Declared here rather than in the CRUD module so the table can build the menu before the
/// module that performs the conversion exists; the item is disabled until it registers.
enum BSONTypeChoice: String, CaseIterable, Identifiable, Sendable {
    case string
    case int32
    case int64
    case double
    case decimal128
    case bool
    case date
    case objectId
    case null

    var id: String { rawValue }

    /// Menu title — matches the names the CRUD-3 requirement lists.
    var title: String {
        switch self {
        case .string: return "String"
        case .int32: return "Int32"
        case .int64: return "Int64"
        case .double: return "Double"
        case .decimal128: return "Decimal128"
        case .bool: return "Boolean"
        case .date: return "Date"
        case .objectId: return "ObjectId"
        case .null: return "Null"
        }
    }
}

// MARK: - Request

/// Everything a document-mutating action needs: the tab it happens in, the documents it targets
/// and — for cell-scoped actions — the dotted field path.
struct DocumentActionRequest {

    /// The tab whose page the documents came from. The implementer refreshes it afterwards
    /// through ``DocumentsModel/refreshAfterMutation()``.
    let model: DocumentsModel

    /// Targets, in page order. Never empty for the document-scoped actions.
    let documents: [BSONDocument]

    /// Dot-notation path of the focused cell, when the action is cell-scoped (inline edit,
    /// change type). `nil` for whole-document actions.
    let fieldPath: String?

    init(model: DocumentsModel, documents: [BSONDocument], fieldPath: String? = nil) {
        self.model = model
        self.documents = documents
        self.fieldPath = fieldPath
    }
}

// MARK: - Protocol

/// The seam between the result views (T15 table, T16 JSON/tree) and the document-editing module
/// (T17).
///
/// The result views own selection, cell focus and the CTX-5 menu; they never mutate documents
/// themselves. Everything that writes is posted through this protocol, so the menus can be built
/// — and honestly disabled — in a build where the editing module is not installed.
@MainActor
protocol DocumentActions: AnyObject {

    /// Opens the read-only document inspector (CTX-5 "View Document…").
    func viewDocument(_ request: DocumentActionRequest)

    /// Opens the edit sheet for the first target (CRUD-2).
    func editDocument(_ request: DocumentActionRequest)

    /// Opens the insert sheet seeded from the first target, `_id` stripped (CRUD-4).
    func cloneDocument(_ request: DocumentActionRequest)

    /// Confirms and deletes every target (CRUD-4).
    func deleteDocuments(_ request: DocumentActionRequest)

    /// Starts the in-place editor on the addressed cell (CRUD-3). The table has already checked
    /// that the value is a scalar.
    func beginInlineEdit(_ request: DocumentActionRequest)

    /// Converts the addressed cell to `type` and `$set`s it (CRUD-3).
    func changeType(_ request: DocumentActionRequest, to type: BSONTypeChoice)
}

// MARK: - Registry

/// Where the editing module plugs itself in, and where the result views ask whether it is there.
///
/// ```swift
/// // T17, from its own module file:
/// DocumentActionsRegistry.register(DocumentCRUDActions.shared)
/// ```
///
/// Until something registers, every mutating menu item renders `.disabled(true)` with
/// ``notInstalledHelp`` as its tooltip — never hidden, never a no-op.
@MainActor
enum DocumentActionsRegistry {

    private(set) static var provider: (any DocumentActions)?

    static var isInstalled: Bool { provider != nil }

    static func register(_ actions: any DocumentActions) {
        provider = actions
    }

    /// Test / self-test isolation.
    static func reset() { provider = nil }

    /// Tooltip for every mutating item while the editing module is absent.
    static let notInstalledHelp =
        "Document editing is not installed in this build of Kalaki."

    /// Tooltip for every mutating item on a read-only connection (CONN-8).
    static let readOnlyHelp =
        "This connection is read-only. Turn off read-only mode in its settings to edit documents."

    /// Why `action` cannot run right now, or `nil` when it can.
    static func unavailableReason(readOnly: Bool) -> String? {
        if readOnly { return readOnlyHelp }
        if !isInstalled { return notInstalledHelp }
        return nil
    }
}
