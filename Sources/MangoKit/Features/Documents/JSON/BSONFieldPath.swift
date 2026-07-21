import Foundation
import MongoKitten

/// A path to a value inside a document, rendered the way MongoDB users write it (VIEW-5, CTX-5).
///
/// `customer.address.geo[1]` — dots between field names, brackets around array indices, and
/// bracketed quoting for keys that are not legal identifiers (`items[0]["unit price"]`). Building
/// it from components rather than concatenating strings is what keeps
/// "Copy Field Path" correct for arrays nested in arrays and for keys containing dots.
struct BSONFieldPath: Hashable, Sendable, CustomStringConvertible {

    enum Component: Hashable, Sendable {
        case key(String)
        case index(Int)
    }

    private(set) var components: [Component]

    init(_ components: [Component] = []) {
        self.components = components
    }

    static let root = BSONFieldPath()

    var isEmpty: Bool { components.isEmpty }

    func appending(key: String) -> BSONFieldPath {
        BSONFieldPath(components + [.key(key)])
    }

    func appending(index: Int) -> BSONFieldPath {
        BSONFieldPath(components + [.index(index)])
    }

    /// `customer.address.geo[1]`.
    var text: String {
        var output = ""
        for (position, component) in components.enumerated() {
            switch component {
            case .index(let index):
                output += "[\(index)]"
            case .key(let key):
                if BSONFieldPath.isIdentifier(key) {
                    output += position == 0 ? key : "." + key
                } else {
                    output += "[\"\(BSONFieldPath.escaped(key))\"]"
                }
            }
        }
        return output
    }

    var description: String { text }

    /// The dot-notation form MongoDB's own update/projection syntax accepts — array indices become
    /// plain path components (`items.0.sku`). Used when a path is handed to `DocumentActions`,
    /// which passes it straight to the server.
    var dotNotation: String {
        components.map { component in
            switch component {
            case .key(let key): return key
            case .index(let index): return String(index)
            }
        }
        .joined(separator: ".")
    }

    /// The value this path addresses inside `document`, or `nil` when it does not exist.
    func value(in document: BSONDocument) -> Primitive? {
        var current: Primitive? = document
        for component in components {
            guard let container = current as? Document else { return nil }
            switch component {
            case .key(let key):
                current = container[key]
            case .index(let index):
                guard index >= 0, index < container.count else { return nil }
                current = container[String(index)]
            }
        }
        return current
    }

    // MARK: - Spelling

    /// `orderNumber` is written bare; `unit price` and `2fast` have to be bracketed.
    static func isIdentifier(_ key: String) -> Bool {
        guard let first = key.first else { return false }
        guard first.isLetter || first == "_" || first == "$" else { return false }
        return key.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "$" }
    }

    private static func escaped(_ key: String) -> String {
        key.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
