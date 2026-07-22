import Foundation
import MongoKitten

/// Serialises BSON into MongoDB Extended JSON v2 (relaxed or canonical) or `mongosh` literal
/// syntax. Used by the JSON result view, every copy action, and export (VIEW-3/5, IMPEX-1).
struct ExtendedJSONWriter {

    let flavor: JSONFlavor
    let pretty: Bool

    private var indentUnit: String { "  " }

    func write(document: Document, into output: inout String, depth: Int) {
        write(value: document, into: &output, depth: depth)
    }

    func write(value: Primitive, into output: inout String, depth: Int) {
        switch value {
        case let document as Document:
            document.isArray
                ? writeArray(document, into: &output, depth: depth)
                : writeObject(document, into: &output, depth: depth)

        case let text as String:
            output += quote(text)

        case let objectId as ObjectId:
            switch flavor {
            case .shell: output += "ObjectId(\"\(objectId.hexString)\")"
            case .relaxed, .canonical: output += "{\"$oid\":\(spacer)\(quote(objectId.hexString))}"
            }

        case let binary as Binary:
            writeBinary(binary, into: &output)

        case let date as Date:
            writeDate(date, into: &output)

        case let flag as Bool:
            output += flag ? "true" : "false"

        case let number as Int32:
            switch flavor {
            case .canonical: output += "{\"$numberInt\":\(spacer)\"\(number)\"}"
            case .relaxed, .shell: output += String(number)
            }

        case let number as Int:
            switch flavor {
            case .canonical: output += "{\"$numberLong\":\(spacer)\"\(number)\"}"
            case .relaxed: output += String(number)
            case .shell:
                output += abs(number) > Int(Int32.max) ? "NumberLong(\"\(number)\")" : String(number)
            }

        case let number as Double:
            writeDouble(number, into: &output)

        case let decimal as Decimal128:
            // Not produced by the sentinel path; recovered where the library kept the bits.
            let text = KalakiDecimal128.fromLibraryValue(decimal)?.description ?? "NaN"
            switch flavor {
            case .shell: output += "NumberDecimal(\"\(text)\")"
            case .relaxed, .canonical: output += "{\"$numberDecimal\":\(spacer)\"\(text)\"}"
            }

        case is Null:
            output += "null"

        case let regex as RegularExpression:
            switch flavor {
            case .shell: output += "/\(regex.pattern)/\(regex.options)"
            case .relaxed, .canonical:
                output += "{\"$regularExpression\":\(spacer){\"pattern\":\(spacer)\(quote(regex.pattern)),"
                output += "\(spacer)\"options\":\(spacer)\(quote(regex.options))}}"
            }

        case let stamp as Timestamp:
            switch flavor {
            case .shell: output += "Timestamp(\(stamp.timestamp), \(stamp.increment))"
            case .relaxed, .canonical:
                output += "{\"$timestamp\":\(spacer){\"t\":\(spacer)\(stamp.timestamp),"
                output += "\(spacer)\"i\":\(spacer)\(stamp.increment)}}"
            }

        case let code as JavaScriptCode:
            output += flavor == .shell ? "Code(\(quote(code.code)))" : "{\"$code\":\(spacer)\(quote(code.code))}"

        case let code as JavaScriptCodeWithScope:
            output += "{\"$code\":\(spacer)\(quote(code.code)),\(spacer)\"$scope\":\(spacer)"
            write(value: code.scope, into: &output, depth: depth)
            output += "}"

        case is MinKey:
            output += flavor == .shell ? "MinKey" : "{\"$minKey\":\(spacer)1}"

        case is MaxKey:
            output += flavor == .shell ? "MaxKey" : "{\"$maxKey\":\(spacer)1}"

        default:
            output += quote(String(describing: value))
        }
    }

    // MARK: - Containers

    private func writeObject(_ document: Document, into output: inout String, depth: Int) {
        if document.isEmpty { output += "{}"; return }
        output += "{"
        var isFirst = true
        for pair in document.pairs {
            if !isFirst { output += "," }
            isFirst = false
            newline(&output, depth: depth + 1)
            output += quote(pair.key) + ":" + spacer
            write(value: pair.value, into: &output, depth: depth + 1)
        }
        newline(&output, depth: depth)
        output += "}"
    }

    private func writeArray(_ document: Document, into output: inout String, depth: Int) {
        if document.isEmpty { output += "[]"; return }
        output += "["
        var isFirst = true
        for value in document.values {
            if !isFirst { output += "," }
            isFirst = false
            newline(&output, depth: depth + 1)
            write(value: value, into: &output, depth: depth + 1)
        }
        newline(&output, depth: depth)
        output += "]"
    }

    // MARK: - Scalars

    private func writeBinary(_ binary: Binary, into output: inout String) {
        if let payload = RawBSON.sentinelPayload(binary),
           let decimal = KalakiDecimal128(rawLittleEndian: payload) {
            switch flavor {
            case .shell: output += "NumberDecimal(\"\(decimal.description)\")"
            case .relaxed, .canonical: output += "{\"$numberDecimal\":\(spacer)\"\(decimal.description)\"}"
            }
            return
        }
        let subtype = String(format: "%02x", binary.subType.identifierByte)
        let base64 = binary.data.base64EncodedString()
        switch flavor {
        case .shell: output += "BinData(\(binary.subType.identifierByte), \"\(base64)\")"
        case .relaxed, .canonical:
            output += "{\"$binary\":\(spacer){\"base64\":\(spacer)\"\(base64)\","
            output += "\(spacer)\"subType\":\(spacer)\"\(subtype)\"}}"
        }
    }

    private func writeDate(_ date: Date, into output: inout String) {
        let milliseconds = Int((date.timeIntervalSince1970 * 1000).rounded())
        switch flavor {
        case .shell:
            output += "ISODate(\"\(KalakiFormatters.iso8601.string(from: date))\")"
        case .relaxed:
            // Relaxed uses the ISO form only inside the representable range.
            if milliseconds >= 0 && milliseconds < 253_402_300_800_000 {
                output += "{\"$date\":\(spacer)\"\(KalakiFormatters.iso8601.string(from: date))\"}"
            } else {
                output += "{\"$date\":\(spacer){\"$numberLong\":\(spacer)\"\(milliseconds)\"}}"
            }
        case .canonical:
            output += "{\"$date\":\(spacer){\"$numberLong\":\(spacer)\"\(milliseconds)\"}}"
        }
    }

    private func writeDouble(_ value: Double, into output: inout String) {
        if value.isNaN || value.isInfinite {
            let text = value.isNaN ? "NaN" : (value < 0 ? "-Infinity" : "Infinity")
            switch flavor {
            case .shell: output += text
            case .relaxed, .canonical: output += "{\"$numberDouble\":\(spacer)\"\(text)\"}"
            }
            return
        }
        let text = BSONBridge.describeDouble(value, precision: nil)
        switch flavor {
        case .canonical: output += "{\"$numberDouble\":\(spacer)\"\(text)\"}"
        case .relaxed, .shell: output += text
        }
    }

    // MARK: - Layout

    private var spacer: String { pretty ? " " : "" }

    private func newline(_ output: inout String, depth: Int) {
        guard pretty else { return }
        output += "\n" + String(repeating: indentUnit, count: depth)
    }

    private func quote(_ text: String) -> String {
        var output = "\""
        for character in text.unicodeScalars {
            switch character {
            case "\"": output += "\\\""
            case "\\": output += "\\\\"
            case "\n": output += "\\n"
            case "\r": output += "\\r"
            case "\t": output += "\\t"
            case let scalar where scalar.value < 0x20:
                output += String(format: "\\u%04x", scalar.value)
            default:
                output.unicodeScalars.append(character)
            }
        }
        return output + "\""
    }
}
