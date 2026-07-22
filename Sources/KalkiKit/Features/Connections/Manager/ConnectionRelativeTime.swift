import Foundation

/// The compact "last used" copy from design 2c — `6 h ago`, `2 d ago`, `3 w ago`, `2 mo ago`.
///
/// `RelativeDateTimeFormatter` writes "2 days ago" / "3 weeks ago", which is both wider than the
/// design's right-hand column and locale-variable enough to make snapshots flap. This is a pure
/// function of two dates so the unit tests pin every boundary exactly.
enum ConnectionRelativeTime {

    /// Right-aligned row text. `nil` means the connection has never been opened.
    static func text(for date: Date?, now: Date = Date()) -> String {
        guard let date else { return "never opened" }

        let seconds = now.timeIntervalSince(date)
        guard seconds >= 60 else { return "just now" }

        let minutes = Int(seconds / 60)
        if minutes < 60 { return "\(minutes) min ago" }

        let hours = minutes / 60
        if hours < 24 { return "\(hours) h ago" }

        let days = hours / 24
        if days < 7 { return "\(days) d ago" }
        if days < 30 { return "\(days / 7) w ago" }
        if days < 365 { return "\(days / 30) mo ago" }

        return "\(max(1, days / 365)) y ago"
    }

    /// Spoken form, so VoiceOver does not read "2 d ago" as two letters.
    static func spoken(for date: Date?, now: Date = Date()) -> String {
        guard let date else { return "Never opened" }

        let seconds = now.timeIntervalSince(date)
        guard seconds >= 60 else { return "Last opened just now" }

        let minutes = Int(seconds / 60)
        if minutes < 60 { return "Last opened \(plural(minutes, "minute")) ago" }

        let hours = minutes / 60
        if hours < 24 { return "Last opened \(plural(hours, "hour")) ago" }

        let days = hours / 24
        if days < 7 { return "Last opened \(plural(days, "day")) ago" }
        if days < 30 { return "Last opened \(plural(days / 7, "week")) ago" }
        if days < 365 { return "Last opened \(plural(days / 30, "month")) ago" }

        return "Last opened \(plural(max(1, days / 365), "year")) ago"
    }

    /// `1 day` / `4 days` — used by the spoken form and the removal confirmation copy.
    static func plural(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }
}
