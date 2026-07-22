import Foundation
import MongoKitten

/// The CTX-5 / VIEW-5 copy actions shared by the JSON and tree views.
///
/// Every one of them goes through ``BSONBridge`` and ``Pasteboard`` so the JSON block, the tree
/// node and the clipboard can never disagree about how a value is spelled, and so each copy
/// produces exactly one confirming toast.
///
/// `toasts` is an optional rather than a defaulted `.shared`, because a default argument is
/// evaluated in a nonisolated context and `ToastCenter.shared` is main-actor state.
@MainActor
enum JSONTreeCopy {

    // MARK: - Documents

    /// CTX-5 "Copy Document" — the SET-4 flavor the user picked, pretty-printed.
    static func copyDocument(
        _ document: BSONDocument,
        settings: DisplaySettings,
        toasts: ToastCenter? = nil
    ) {
        Pasteboard.copy(BSONBridge.extendedJSON(document, flavor: settings.jsonFlavor, pretty: true))
        (toasts ?? .shared).success("Copied the document as \(settings.jsonFlavor.copyLabel) extended JSON.")
    }

    /// CTX-5 multi-selection "Copy N Documents" — a JSON array.
    static func copyDocuments(
        _ documents: [BSONDocument],
        settings: DisplaySettings,
        toasts: ToastCenter? = nil
    ) {
        guard !documents.isEmpty else { return }
        guard documents.count > 1 else {
            copyDocument(documents[0], settings: settings, toasts: toasts)
            return
        }
        let body = documents
            .map { BSONBridge.extendedJSON($0, flavor: settings.jsonFlavor, pretty: true) }
            .joined(separator: ",\n")
        Pasteboard.copy("[\n" + body + "\n]")
        (toasts ?? .shared)
            .success("Copied \(documents.count) documents as \(settings.jsonFlavor.copyLabel) extended JSON.")
    }

    /// CTX-5 "Copy as Canonical Extended JSON" — always canonical, whatever SET-4 says.
    static func copyCanonical(_ document: BSONDocument, toasts: ToastCenter? = nil) {
        Pasteboard.copy(BSONBridge.extendedJSON(document, flavor: .canonical, pretty: true))
        (toasts ?? .shared).success("Copied the document as canonical extended JSON.")
    }

    /// CTX-5 "Copy _id". Copies the identifier the way the shell spells it, so it can be pasted
    /// straight back into the query bar.
    static func copyIdentifier(_ document: BSONDocument, toasts: ToastCenter? = nil) {
        guard let identifier = document["_id"] else {
            (toasts ?? .shared).warning("This document has no _id field.")
            return
        }
        Pasteboard.copy(BSONBridge.extendedJSON(value: identifier, flavor: .shell, pretty: false))
        (toasts ?? .shared).success("Copied _id.")
    }

    // MARK: - Values

    /// CTX-5 "Copy Value" — the value as text, uncapped (the SET-4 preview cap is a display rule,
    /// not a clipboard rule).
    static func copyValue(
        _ value: Primitive,
        settings: DisplaySettings,
        toasts: ToastCenter? = nil
    ) {
        let text: String
        if value is Document {
            text = BSONBridge.extendedJSON(value: value, flavor: settings.jsonFlavor, pretty: true)
        } else {
            text = BSONBridge.rawDisplay(value, settings: settings)
        }
        Pasteboard.copy(text)
        (toasts ?? .shared).success("Copied the value.")
    }

    /// CTX-5 "Copy Subtree as JSON" — this node and everything under it.
    static func copySubtree(
        _ value: Primitive,
        settings: DisplaySettings,
        toasts: ToastCenter? = nil
    ) {
        Pasteboard.copy(BSONBridge.extendedJSON(value: value, flavor: settings.jsonFlavor, pretty: true))
        (toasts ?? .shared).success("Copied the subtree as \(settings.jsonFlavor.copyLabel) extended JSON.")
    }

    /// CTX-5 "Copy Field Path".
    static func copyFieldPath(_ path: BSONFieldPath, toasts: ToastCenter? = nil) {
        guard !path.isEmpty else {
            (toasts ?? .shared).warning("The document root has no field path.")
            return
        }
        Pasteboard.copy(path.text)
        (toasts ?? .shared).success("Copied the field path \(path.text).")
    }
}

extension JSONFlavor {
    /// Word used in the copy confirmation toast.
    var copyLabel: String {
        switch self {
        case .relaxed: return "relaxed"
        case .canonical: return "canonical"
        case .shell: return "shell"
        }
    }
}
