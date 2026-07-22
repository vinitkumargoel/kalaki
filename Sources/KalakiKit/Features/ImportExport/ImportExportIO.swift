import Foundation
import MongoKitten

// MARK: - Buffered file sink

/// Append-only, buffered UTF-8 writer used by every export (IMPEX-3).
///
/// Documents are converted one batch at a time and pushed straight through here, so peak memory
/// is a batch plus this buffer no matter how large the collection is. ``discard()`` deletes the
/// partial file, which is what a cancelled export leaves behind — nothing.
final class ExportFileSink {

    /// Bytes buffered before a `write(2)`.
    static let bufferLimit = 256 * 1024

    private let url: URL
    private var handle: FileHandle?
    private var buffer = Data(capacity: ExportFileSink.bufferLimit + 8 * 1024)
    private(set) var bytesWritten: Int64 = 0

    init(url: URL) throws {
        self.url = url
        let manager = FileManager.default
        if manager.fileExists(atPath: url.path) {
            try manager.removeItem(at: url)
        }
        guard manager.createFile(atPath: url.path, contents: nil) else {
            throw KalakiError.network("Could not create \(url.lastPathComponent).")
        }
        handle = try FileHandle(forWritingTo: url)
    }

    func write(_ text: String) throws {
        buffer.append(contentsOf: Array(text.utf8))
        if buffer.count >= Self.bufferLimit { try flush() }
    }

    func flush() throws {
        guard !buffer.isEmpty, let handle else { return }
        try handle.write(contentsOf: buffer)
        bytesWritten += Int64(buffer.count)
        buffer.removeAll(keepingCapacity: true)
    }

    /// Flushes and closes. The file stays on disk.
    func close() throws {
        try flush()
        try handle?.close()
        handle = nil
    }

    /// Closes and removes the partial file — the cancel path.
    func discard() {
        buffer.removeAll(keepingCapacity: false)
        try? handle?.close()
        handle = nil
        try? FileManager.default.removeItem(at: url)
    }
}

// MARK: - Chunked reader

/// Reads a file in fixed-size chunks and hands back UTF-8 text, carrying incomplete multi-byte
/// sequences across chunk boundaries.
///
/// This is the only way import touches a file: a 1 GB NDJSON file is walked with a 512 KB window
/// (IMPEX-3), never `Data(contentsOf:)`.
final class ChunkedTextReader {

    static let chunkSize = 512 * 1024

    private let handle: FileHandle
    /// Bytes of a partially decoded scalar, prepended to the next chunk.
    private var carry: [UInt8] = []
    private(set) var bytesRead: Int64 = 0
    let totalBytes: Int64

    init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        totalBytes = (attributes[.size] as? NSNumber)?.int64Value ?? 0
    }

    deinit { try? handle.close() }

    /// The next chunk of text, or `nil` at end of file.
    func next() throws -> String? {
        guard let data = try handle.read(upToCount: Self.chunkSize), !data.isEmpty else {
            if !carry.isEmpty {
                let text = String(decoding: carry, as: UTF8.self)
                carry.removeAll()
                return text
            }
            return nil
        }
        bytesRead += Int64(data.count)
        var bytes = carry
        bytes.append(contentsOf: data)
        carry.removeAll(keepingCapacity: true)

        // Hold back a trailing partial scalar so it is not decoded as U+FFFD.
        let tail = Self.incompleteSuffixLength(bytes)
        if tail > 0 {
            carry = Array(bytes.suffix(tail))
            bytes.removeLast(tail)
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    func close() {
        try? handle.close()
    }

    /// Number of trailing bytes that begin a UTF-8 sequence the chunk does not finish.
    static func incompleteSuffixLength(_ bytes: [UInt8]) -> Int {
        var index = bytes.count - 1
        var trailing = 0
        while index >= 0, trailing < 3 {
            let byte = bytes[index]
            if byte & 0b1100_0000 == 0b1000_0000 {
                trailing += 1
                index -= 1
                continue
            }
            let needed: Int
            switch byte {
            case 0x00 ... 0x7F: needed = 0
            case 0xC0 ... 0xDF: needed = 1
            case 0xE0 ... 0xEF: needed = 2
            case 0xF0 ... 0xF7: needed = 3
            default: needed = 0
            }
            return trailing < needed ? trailing + 1 : 0
        }
        return 0
    }

    /// First `limit` bytes of a file as text — the wizard's format sniff and raw preview.
    static func head(of url: URL, limit: Int = 64 * 1024) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit) ?? Data()
        var bytes = Array(data)
        let tail = incompleteSuffixLength(bytes)
        if tail > 0 { bytes.removeLast(tail) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

// MARK: - Dot-path flattening (IMPEX-1 CSV)

/// Flattens BSON into the dot paths a CSV export uses for columns.
///
/// Nested documents recurse (`customer.address.city`); arrays stay whole and are written as
/// extended JSON, because their length varies per document and exploding them would make the
/// header depend on which rows happened to be sampled.
enum BSONFlatten {

    /// Depth guard so `playground.deep_nesting` (40 levels) cannot make a 40-deep header.
    static let maximumDepth = 8

    /// Leaf dot paths of one document, in document order.
    static func leafPaths(of document: BSONDocument, prefix: String = "", depth: Int = 0) -> [String] {
        var paths: [String] = []
        for pair in document.pairs {
            let path = prefix.isEmpty ? pair.key : prefix + "." + pair.key
            if let child = pair.value as? BSONDocument, !child.isArray, !child.isEmpty,
               depth + 1 < maximumDepth {
                paths.append(contentsOf: leafPaths(of: child, prefix: path, depth: depth + 1))
            } else {
                paths.append(path)
            }
        }
        return paths
    }

    /// Union of the leaf paths of `documents`, first-seen order preserved.
    static func unionOfLeafPaths(_ documents: [BSONDocument]) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for document in documents {
            for path in leafPaths(of: document) where seen.insert(path).inserted {
                ordered.append(path)
            }
        }
        return ordered
    }

    /// The value at a dot path, or `nil` when the document does not carry it.
    static func value(at path: String, in document: BSONDocument) -> Primitive? {
        var current: Primitive? = document
        for component in path.split(separator: ".") {
            guard let child = current as? BSONDocument else { return nil }
            current = child[String(component)]
        }
        return current
    }

    /// CSV cell text for one BSON value.
    ///
    /// Scalars are written in their round-trippable literal form (ObjectId hex, ISO 8601 date,
    /// full decimal128 digits); containers fall back to extended JSON so nothing is lost.
    static func csvText(for value: Primitive?, flavor: JSONFlavor) -> String {
        guard let value else { return "" }
        switch value {
        case is Null:
            return ""
        case let text as String:
            return text
        case let objectId as ObjectId:
            return objectId.hexString
        case let date as Date:
            return KalakiFormatters.iso8601.string(from: date)
        case let flag as Bool:
            return flag ? "true" : "false"
        case let number as Int32:
            return String(number)
        case let number as Int:
            return String(number)
        case let number as Double:
            return BSONBridge.describeDouble(number, precision: nil)
        case let binary as Binary:
            if let payload = RawBSON.sentinelPayload(binary), let decimal = KalakiDecimal128(rawLittleEndian: payload) {
                return decimal.description
            }
            return binary.data.base64EncodedString()
        case let document as BSONDocument:
            return BSONBridge.extendedJSON(value: document, flavor: flavor, pretty: false)
        default:
            return BSONBridge.extendedJSON(value: value, flavor: flavor, pretty: false)
        }
    }
}
