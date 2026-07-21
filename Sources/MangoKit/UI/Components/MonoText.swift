import SwiftUI

/// Monospaced data text that middle-truncates and never wraps.
///
/// PRD §3.1: "ObjectIds and long values middle-truncate (`68a1f0c2…3b9e4d1a`), never wrap".
/// SwiftUI's `.truncationMode(.middle)` gives the visual behaviour; `truncated(_:limit:)` gives
/// the same string for clipboard/tooltip use and for surfaces that must budget characters
/// (VIEW-6 cell preview caps).
struct MonoText: View {

    let text: String
    var color: Color = Theme.textPrimarySoft
    var size: CGFloat = 11.5
    var weight: Font.Weight = .regular
    var italic: Bool = false
    var alignment: TextAlignment = .leading

    init(
        _ text: String,
        color: Color = Theme.textPrimarySoft,
        size: CGFloat = 11.5,
        weight: Font.Weight = .regular,
        italic: Bool = false,
        alignment: TextAlignment = .leading
    ) {
        self.text = text
        self.color = color
        self.size = size
        self.weight = weight
        self.italic = italic
        self.alignment = alignment
    }

    /// Colours the value by its BSON type token (PRD §3.1).
    init(_ text: String, token: BSONColorToken, size: CGFloat = 11.5) {
        self.init(
            text,
            color: Theme.color(for: token),
            size: size,
            italic: token.isItalic
        )
    }

    var body: some View {
        Text(text)
            .font(Theme.mono(size, weight))
            .italic(italic)
            .foregroundColor(color)
            .lineLimit(1)
            .truncationMode(.middle)
            .multilineTextAlignment(alignment)
            .help(text)
    }

    // MARK: - String truncation

    /// Middle-truncates `value` to at most `limit` characters using `…`.
    /// Returns `value` untouched when it already fits.
    static func truncated(_ value: String, limit: Int) -> String {
        guard limit > 1, value.count > limit else { return value }
        let keep = limit - 1
        let head = keep - keep / 2
        let tail = keep / 2
        let prefix = value.prefix(head)
        let suffix = tail > 0 ? value.suffix(tail) : ""
        return "\(prefix)…\(suffix)"
    }
}

#Preview("Mono text") {
    VStack(alignment: .leading, spacing: 6) {
        MonoText("68a1f0c2b4e9d7a1f03b9e4d1a", token: .objectId)
        MonoText("\"pending\"", token: .string)
        MonoText("1248.75", token: .number)
        MonoText("2026-07-21T09:14:02Z", token: .date)
        MonoText("true", token: .boolean)
        MonoText("null", token: .null)
        MonoText("mongodb+srv://db-stg.acme.io/?replicaSet=rs0&readPreference=secondaryPreferred")
            .frame(width: 240)
    }
    .padding(20)
    .background(Theme.contentBackground)
}
