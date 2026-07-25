import SwiftUI

// MARK: - Syntax

/// Lexical colouring for a connection string (design 2d: username purple, password grey dots,
/// option values umber, everything else plain).
///
/// Deliberately lexical rather than parse-driven: a string the user is halfway through typing
/// still colours correctly, and a string that does not parse simply comes back plain.
enum ConnectionStringSyntax {

    enum Token: Equatable {
        case plain
        case username
        case password
        case optionValue
    }

    struct Segment: Equatable {
        var text: String
        var token: Token
    }

    /// Splits `text` into coloured runs. Concatenating `segments(text).map(\.text)` always
    /// reproduces `text` exactly.
    static func segments(_ text: String) -> [Segment] {
        guard !text.isEmpty else { return [] }
        let characters = Array(text)

        guard let schemeRange = text.range(of: "://") else {
            return [Segment(text: text, token: .plain)]
        }
        let bodyStart = text.distance(from: text.startIndex, to: schemeRange.upperBound)

        // Authority ends at the first '/' or '?' after the scheme.
        var authorityEnd = characters.count
        var index = bodyStart
        while index < characters.count {
            if characters[index] == "/" || characters[index] == "?" {
                authorityEnd = index
                break
            }
            index += 1
        }

        var result: [Segment] = [Segment(text: String(characters[0..<bodyStart]), token: .plain)]

        // User info.
        var hostStart = bodyStart
        if let at = characters[bodyStart..<authorityEnd].lastIndex(of: "@") {
            let userInfo = Array(characters[bodyStart..<at])
            if let colon = userInfo.firstIndex(of: ":") {
                append(&result, String(userInfo[0..<colon]), .username)
                append(&result, ":", .plain)
                append(&result, String(userInfo[(colon + 1)...]), .password)
            } else {
                append(&result, String(userInfo), .username)
            }
            append(&result, "@", .plain)
            hostStart = at + 1
        }

        // Hosts and path.
        var queryStart: Int?
        var scan = hostStart
        while scan < characters.count {
            if characters[scan] == "?" {
                queryStart = scan + 1
                break
            }
            scan += 1
        }
        let plainEnd = queryStart.map { $0 - 1 } ?? characters.count
        append(&result, String(characters[hostStart..<plainEnd]), .plain)

        guard let queryStart else { return merged(result) }
        append(&result, "?", .plain)

        // Query: keys and separators plain, values umber.
        var cursor = queryStart
        while cursor <= characters.count {
            var end = cursor
            while end < characters.count, characters[end] != "&" { end += 1 }
            let segment = Array(characters[cursor..<end])
            if let equals = segment.firstIndex(of: "=") {
                append(&result, String(segment[0...equals]), .plain)
                append(&result, String(segment[(equals + 1)...]), .optionValue)
            } else {
                append(&result, String(segment), .plain)
            }
            if end >= characters.count { break }
            append(&result, "&", .plain)
            cursor = end + 1
        }
        return merged(result)
    }

    private static func append(_ segments: inout [Segment], _ text: String, _ token: Token) {
        guard !text.isEmpty else { return }
        segments.append(Segment(text: text, token: token))
    }

    /// Collapses adjacent runs of the same token so the rendered `Text` stays small.
    private static func merged(_ segments: [Segment]) -> [Segment] {
        var result: [Segment] = []
        for segment in segments {
            if var last = result.last, last.token == segment.token {
                last.text += segment.text
                result[result.count - 1] = last
            } else {
                result.append(segment)
            }
        }
        return result
    }

    /// The Theme colour for a token. Values come from PRD §3.1's BSON palette, which is where
    /// the design took them.
    static func color(for token: Token) -> Color {
        switch token {
        case .plain: return Theme.textPrimarySoft
        case .username: return Theme.bsonObjectID
        case .password: return Theme.textTertiary
        case .optionValue: return Theme.bsonString
        }
    }
}

// MARK: - Field

/// The connection-string row of 2d: caption, tinted mono field, inline parse error.
///
/// While the field has focus it is a plain editor (AppKit gives no rich-text editing here);
/// the moment focus leaves, the same string is redrawn with its syntax tint. Both states share
/// one chrome, so the row does not move.
struct ConnectionStringField: View {

    @Binding var text: String
    var errorMessage: String?
    var caretOffset: Int?

    @Environment(\.connectionEditorStaticRendering) private var isStatic
    @FocusState private var isFocused: Bool

    private var isInvalid: Bool { errorMessage != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapLabel) {
            SectionLabel("CONNECTION STRING", trailingNote: "— stays in sync with the form below")

            ZStack(alignment: .leading) {
                if isStatic || !isFocused {
                    tinted
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !isStatic {
                    TextField("mongodb://host:27017", text: $text)
                        .textFieldStyle(.plain)
                        .font(Theme.monoData)
                        .foregroundColor(isFocused ? Theme.textPrimarySoft : .clear)
                        .focused($isFocused)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .accessibilityLabel("Connection string")
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Theme.contentBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(
                        isInvalid ? Theme.errorText : Theme.inputBorder,
                        lineWidth: isInvalid ? 1.5 : Theme.hairline
                    )
            )
            .help("Editing this string updates every field below, and vice versa.")

            if let errorMessage {
                EditInlineError(message: errorMessage, caretOffset: caretOffset)
                    .padding(.leading, 10)
            }
        }
    }

    private var tinted: some View {
        ConnectionStringSyntax.segments(text)
            .reduce(Text("")) { partial, segment in
                partial + Text(segment.text).foregroundColor(ConnectionStringSyntax.color(for: segment.token))
            }
            .font(Theme.monoData)
            .lineLimit(1)
            .truncationMode(.tail)
    }
}
