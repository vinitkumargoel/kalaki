import Foundation
import MongoKitten

// MARK: - Why this file exists
//
// The BSON package MongoKitten 7.9 depends on (OpenKitten/BSON 8.x) ships `Decimal128` as an
// explicit stub: "provides no API … a point for future implementation". It has no public
// initialiser, no accessors, no string form, and three separate defects (all verified against the
// checked-out source and asserted in `MongoDecimal128Tests`):
//
//   * `Document+Mutations.swift` reads `low` at `offset` and `high` at `offset + 8` — correct
//     offsets, but with NIO's default *big*-endian order over little-endian wire bytes, so both
//     halves come back byte-reversed.
//   * `Document+Cache.swift` reads **both** halves at `offset`. Values decoded through that path
//     have `high == low` and the sign and exponent are gone for good.
//   * `Document+Dictionary.swift` writes both halves big-endian, and no code outside the package
//     can build a `Decimal128` to write in the first place.
//
// Mirror-based extraction (`KalakiDecimal128.fromLibraryValue(_:)`, which the task brief asks for)
// therefore recovers the exact value from the first path — byte-swap both halves — and honestly
// reports `nil` for the second. It is wired into `BSONBridge` as the fallback path and covered by
// `testDriverStubBitsAreRecoverableByMirror`.
//
// It cannot be the *primary* path, because which decoder runs depends on how a `Document` was
// built, and because writing is impossible in either case.
//
// The fix used here works one level below the broken code: Kalaki rewrites raw BSON bytes.
// Every document arriving from the server has its `0x13` (decimal128) elements replaced by a
// **sentinel binary** — subtype 0x80 (user-defined), payload `"MDEC"` + the 16 original
// little-endian wire bytes — before it becomes a `Document` the rest of the app sees. Every
// document leaving for the server has the reverse rewrite applied. The sentinel survives
// subscripting, iteration, equality and re-serialisation untouched, because to BSON it is just
// a `Binary`.
//
// Consequence for other agents: **never test `doc["x"] is Decimal128`.** Ask `BSONBridge`
// (`typeName`, `display`, `decimal128(_:)`) instead — that is the contract anyway.

/// Failures raised while walking raw BSON bytes.
enum RawBSONError: Error, CustomStringConvertible {
    case truncated(at: Int)
    case unknownElementType(UInt8, at: Int)

    var description: String {
        switch self {
        case .truncated(let offset): return "raw BSON truncated at byte \(offset)"
        case .unknownElementType(let type, let offset):
            return "unknown BSON element type 0x\(String(type, radix: 16)) at byte \(offset)"
        }
    }
}

/// Byte-level BSON surgery. Only used for the Decimal128 shim described above.
enum RawBSON {

    /// Binary subtype used for the sentinel. 0x80–0xFF is the user-defined range, so no server
    /// or driver will ever produce a colliding value on its own.
    static let sentinelSubtype: UInt8 = 0x80

    /// Payload prefix identifying a Kalaki decimal sentinel.
    static let sentinelMagic: [UInt8] = Array("MDEC".utf8)

    /// Total sentinel payload size: 4 magic bytes + 16 decimal128 bytes.
    static let sentinelPayloadCount = 20

    enum Mode {
        /// `0x13` decimal128 elements → sentinel binaries (server → app).
        case decode
        /// Sentinel binaries → `0x13` decimal128 elements (app → server).
        case encode
    }

    // MARK: - Document entry points

    /// Replaces every decimal128 element in `document` (recursively) with a Kalaki sentinel.
    /// Returns the input unchanged when it contains none, so the common case allocates nothing.
    static func decodingDecimal128(_ document: Document) -> Document {
        rewrite(document, mode: .decode)
    }

    /// Replaces every Kalaki sentinel in `document` (recursively) with a real decimal128 element.
    static func encodingDecimal128(_ document: Document) -> Document {
        rewrite(document, mode: .encode)
    }

    private static func rewrite(_ document: Document, mode: Mode) -> Document {
        let bytes = Array(document.makeData())
        // `try?` flattens the optional: nil means either "nothing to rewrite" or "not valid
        // BSON", and both answers are "hand back what we were given".
        guard let rewritten = try? rewrite(bytes, mode: mode) else { return document }
        return Document(bytes: rewritten, isArray: document.isArray)
    }

    // MARK: - Byte walker

    /// Rewrites a complete top-level document. Returns `nil` when nothing needed changing.
    static func rewrite(_ bytes: [UInt8], mode: Mode) throws -> [UInt8]? {
        var cursor = 0
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count + 16)
        let changed = try rewriteDocument(bytes, &cursor, &output, mode)
        return changed ? output : nil
    }

    /// Walks one document starting at `cursor`, appending the (possibly rewritten) document to
    /// `output`. Returns whether any element was rewritten.
    private static func rewriteDocument(
        _ bytes: [UInt8],
        _ cursor: inout Int,
        _ output: inout [UInt8],
        _ mode: Mode
    ) throws -> Bool {

        let documentStart = cursor
        guard let declaredLength = readInt32(bytes, at: documentStart) else {
            throw RawBSONError.truncated(at: documentStart)
        }
        let length = Int(declaredLength)
        guard length >= 5, documentStart + length <= bytes.count else {
            throw RawBSONError.truncated(at: documentStart)
        }

        let terminator = documentStart + length - 1
        cursor = documentStart + 4

        let lengthSlot = output.count
        output.append(contentsOf: [0, 0, 0, 0])
        var changed = false

        while cursor < terminator {
            let elementType = bytes[cursor]
            let keyStart = cursor + 1
            guard let keyTerminator = indexOfZero(bytes, from: keyStart, before: terminator + 1) else {
                throw RawBSONError.truncated(at: keyStart)
            }
            let valueStart = keyTerminator + 1
            let keyBytes = bytes[keyStart...keyTerminator]

            switch elementType {
            case 0x13 where mode == .decode:
                guard valueStart + 16 <= bytes.count else { throw RawBSONError.truncated(at: valueStart) }
                output.append(0x05)
                output.append(contentsOf: keyBytes)
                appendInt32(&output, Int32(sentinelPayloadCount))
                output.append(sentinelSubtype)
                output.append(contentsOf: sentinelMagic)
                output.append(contentsOf: bytes[valueStart ..< valueStart + 16])
                cursor = valueStart + 16
                changed = true

            case 0x05 where mode == .encode && isSentinel(bytes, at: valueStart):
                let payloadStart = valueStart + 5 + sentinelMagic.count
                output.append(0x13)
                output.append(contentsOf: keyBytes)
                output.append(contentsOf: bytes[payloadStart ..< payloadStart + 16])
                cursor = valueStart + 5 + sentinelPayloadCount
                changed = true

            case 0x03, 0x04:
                output.append(elementType)
                output.append(contentsOf: keyBytes)
                cursor = valueStart
                let nested = try rewriteDocument(bytes, &cursor, &output, mode)
                changed = changed || nested

            default:
                let valueLength = try valueLength(of: elementType, in: bytes, at: valueStart)
                guard valueStart + valueLength <= bytes.count else {
                    throw RawBSONError.truncated(at: valueStart)
                }
                output.append(elementType)
                output.append(contentsOf: keyBytes)
                output.append(contentsOf: bytes[valueStart ..< valueStart + valueLength])
                cursor = valueStart + valueLength
            }
        }

        output.append(0x00)
        cursor = terminator + 1

        let writtenLength = output.count - lengthSlot
        setInt32(&output, Int32(writtenLength), at: lengthSlot)
        return changed
    }

    /// True when the binary element whose value starts at `offset` is a Kalaki decimal sentinel.
    private static func isSentinel(_ bytes: [UInt8], at offset: Int) -> Bool {
        guard let length = readInt32(bytes, at: offset), Int(length) == sentinelPayloadCount else { return false }
        let subtypeIndex = offset + 4
        guard subtypeIndex < bytes.count, bytes[subtypeIndex] == sentinelSubtype else { return false }
        let magicStart = subtypeIndex + 1
        guard magicStart + sentinelPayloadCount <= bytes.count else { return false }
        return Array(bytes[magicStart ..< magicStart + sentinelMagic.count]) == sentinelMagic
    }

    /// Byte length of a BSON element value of `type`, given its first value byte.
    static func valueLength(of type: UInt8, in bytes: [UInt8], at offset: Int) throws -> Int {
        switch type {
        case 0x01: return 8                             // double
        case 0x02, 0x0D, 0x0E:                          // string, javascript, symbol
            guard let n = readInt32(bytes, at: offset) else { throw RawBSONError.truncated(at: offset) }
            return 4 + Int(n)
        case 0x03, 0x04, 0x0F:                          // document, array, code-with-scope
            guard let n = readInt32(bytes, at: offset) else { throw RawBSONError.truncated(at: offset) }
            return Int(n)
        case 0x05:                                      // binary
            guard let n = readInt32(bytes, at: offset) else { throw RawBSONError.truncated(at: offset) }
            return 5 + Int(n)
        case 0x06, 0x0A, 0x7F, 0xFF: return 0           // undefined, null, maxKey, minKey
        case 0x07: return 12                            // objectId
        case 0x08: return 1                             // bool
        case 0x09, 0x11, 0x12: return 8                 // datetime, timestamp, int64
        case 0x0B:                                      // regex: two cstrings
            guard let patternEnd = indexOfZero(bytes, from: offset, before: bytes.count),
                  let optionsEnd = indexOfZero(bytes, from: patternEnd + 1, before: bytes.count) else {
                throw RawBSONError.truncated(at: offset)
            }
            return optionsEnd - offset + 1
        case 0x0C:                                      // dbPointer: string + objectId
            guard let n = readInt32(bytes, at: offset) else { throw RawBSONError.truncated(at: offset) }
            return 4 + Int(n) + 12
        case 0x10: return 4                             // int32
        case 0x13: return 16                            // decimal128
        default: throw RawBSONError.unknownElementType(type, at: offset - 1)
        }
    }

    // MARK: - Primitive byte helpers

    static func readInt32(_ bytes: [UInt8], at offset: Int) -> Int32? {
        guard offset >= 0, offset + 4 <= bytes.count else { return nil }
        let value = UInt32(bytes[offset])
            | UInt32(bytes[offset + 1]) << 8
            | UInt32(bytes[offset + 2]) << 16
            | UInt32(bytes[offset + 3]) << 24
        return Int32(bitPattern: value)
    }

    static func appendInt32(_ output: inout [UInt8], _ value: Int32) {
        let bits = UInt32(bitPattern: value)
        output.append(UInt8(truncatingIfNeeded: bits))
        output.append(UInt8(truncatingIfNeeded: bits >> 8))
        output.append(UInt8(truncatingIfNeeded: bits >> 16))
        output.append(UInt8(truncatingIfNeeded: bits >> 24))
    }

    static func setInt32(_ output: inout [UInt8], _ value: Int32, at offset: Int) {
        let bits = UInt32(bitPattern: value)
        output[offset] = UInt8(truncatingIfNeeded: bits)
        output[offset + 1] = UInt8(truncatingIfNeeded: bits >> 8)
        output[offset + 2] = UInt8(truncatingIfNeeded: bits >> 16)
        output[offset + 3] = UInt8(truncatingIfNeeded: bits >> 24)
    }

    private static func indexOfZero(_ bytes: [UInt8], from start: Int, before limit: Int) -> Int? {
        var index = start
        let end = min(limit, bytes.count)
        while index < end {
            if bytes[index] == 0 { return index }
            index += 1
        }
        return nil
    }

    // MARK: - Sentinel construction / inspection

    /// Wraps 16 little-endian decimal128 wire bytes in the sentinel `Binary` this app uses.
    static func sentinelBinary(from rawLittleEndian: [UInt8]) -> Binary {
        precondition(rawLittleEndian.count == 16, "decimal128 wire form is exactly 16 bytes")
        var buffer = ByteBufferAllocator().buffer(capacity: sentinelPayloadCount)
        buffer.writeBytes(sentinelMagic)
        buffer.writeBytes(rawLittleEndian)
        return Binary(subType: .userDefined(sentinelSubtype), buffer: buffer)
    }

    /// The 16 decimal128 wire bytes carried by a sentinel binary, or `nil` for ordinary binaries.
    static func sentinelPayload(_ binary: Binary) -> [UInt8]? {
        guard case .userDefined(let code) = binary.subType, code == sentinelSubtype else { return nil }
        let bytes = Array(binary.data)
        guard bytes.count == sentinelPayloadCount,
              Array(bytes[0 ..< sentinelMagic.count]) == sentinelMagic else { return nil }
        return Array(bytes[sentinelMagic.count ..< sentinelPayloadCount])
    }
}
