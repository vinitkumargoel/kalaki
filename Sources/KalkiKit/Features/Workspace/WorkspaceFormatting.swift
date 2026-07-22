import Foundation

/// Short document counts for the sidebar's right-aligned mono column (NAV-1: `12.4k`, `1.2M`).
///
/// Rule taken from the design markup (`4.1k`, `12.4k`, `88.2k`, `210k`, `1.2M`): one decimal
/// while the scaled value is under 100, none above; a trailing `.0` is always dropped.
enum ShortCount {

    private static let units: [(threshold: Double, divisor: Double, suffix: String)] = [
        (1_000_000_000_000, 1_000_000_000_000, "T"),
        (1_000_000_000, 1_000_000_000, "B"),
        (1_000_000, 1_000_000, "M"),
        (1_000, 1_000, "k"),
    ]

    /// `1_248_003` → `1.2M`; `210_000` → `210k`; `842` → `842`.
    static func text(_ value: Int64) -> String {
        if value < 0 { return "—" }
        let magnitude = Double(value)
        guard let unit = units.first(where: { magnitude >= $0.threshold }) else {
            return String(value)
        }
        let scaled = magnitude / unit.divisor
        let digits = scaled < 100 ? 1 : 0
        var text = String(format: "%.\(digits)f", scaled)
        if text.hasSuffix(".0") { text.removeLast(2) }
        return text + unit.suffix
    }

    /// `1,248,003` — the exact number, for tooltips and confirmation dialogs.
    static func exact(_ value: Int64) -> String {
        // Fixed three-digit grouping — see `CountResult.displayText`: a document count must read
        // identically on every machine, so it does not follow the process locale.
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.usesGroupingSeparator = true
        formatter.groupingSeparator = ","
        formatter.groupingSize = 3
        formatter.secondaryGroupingSize = 3
        return formatter.string(from: NSNumber(value: value)) ?? String(value)
    }
}

/// Byte sizes for the status bar (`812 MB`) and the collection tooltip.
enum ByteCount {

    private static let units: [(threshold: Double, divisor: Double, suffix: String)] = [
        (1_099_511_627_776, 1_099_511_627_776, "TB"),
        (1_073_741_824, 1_073_741_824, "GB"),
        (1_048_576, 1_048_576, "MB"),
        (1_024, 1_024, "KB"),
    ]

    /// `851_443_712` → `812 MB`; `1_331_691_520` → `1.24 GB`.
    static func text(_ value: Int64) -> String {
        if value < 0 { return "—" }
        let magnitude = Double(value)
        guard let unit = units.first(where: { magnitude >= $0.threshold }) else {
            return "\(value) B"
        }
        let scaled = magnitude / unit.divisor
        let digits: Int
        if scaled < 10 {
            digits = 2
        } else if scaled < 100 {
            digits = 1
        } else {
            digits = 0
        }
        var text = String(format: "%.\(digits)f", scaled)
        while text.contains("."), text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text + " " + unit.suffix
    }
}

/// "refreshed 4 min ago" copy for STATE-7 staleness indicators.
enum RelativeTime {

    /// `nil` in, `nil` out — a level that has never loaded has no staleness to report.
    static func text(since date: Date?, now: Date = Date()) -> String? {
        guard let date else { return nil }
        let seconds = max(0, now.timeIntervalSince(date))
        switch seconds {
        case ..<10: return "just now"
        case ..<60: return "\(Int(seconds)) s ago"
        case ..<3_600: return "\(Int(seconds / 60)) min ago"
        case ..<86_400: return "\(Int(seconds / 3_600)) h ago"
        default: return "\(Int(seconds / 86_400)) d ago"
        }
    }
}

/// Live fuzzy subsequence matching for the sidebar filter (NAV-2).
///
/// Returns the indices of the matched characters so the row can highlight them; `nil` means the
/// needle is not a subsequence of the haystack. Matching is case-insensitive and prefers the
/// earliest match, which keeps the highlight contiguous for the common prefix case.
enum FuzzyFilter {

    struct Match {
        /// Indices (into the haystack's `Character` view) that matched.
        let indices: [Int]
        /// Higher is better: contiguity and an early start win.
        let score: Int
    }

    static func match(_ needle: String, in haystack: String) -> Match? {
        let pattern = Array(needle.lowercased())
        guard !pattern.isEmpty else { return Match(indices: [], score: 0) }
        let text = Array(haystack.lowercased())
        guard pattern.count <= text.count else { return nil }

        var indices: [Int] = []
        indices.reserveCapacity(pattern.count)
        var textIndex = 0
        for character in pattern {
            var found = false
            while textIndex < text.count {
                if text[textIndex] == character {
                    indices.append(textIndex)
                    textIndex += 1
                    found = true
                    break
                }
                textIndex += 1
            }
            if !found { return nil }
        }

        var score = 100 - (indices.first ?? 0)
        for pair in zip(indices, indices.dropFirst()) where pair.1 == pair.0 + 1 {
            score += 8
        }
        if haystack.lowercased().hasPrefix(needle.lowercased()) { score += 40 }
        return Match(indices: indices, score: score)
    }

    /// `true` when `needle` matches, ignoring the highlight detail.
    static func matches(_ needle: String, in haystack: String) -> Bool {
        match(needle, in: haystack) != nil
    }
}
