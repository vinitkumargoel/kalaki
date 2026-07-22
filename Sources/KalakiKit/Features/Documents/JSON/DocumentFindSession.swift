import Foundation

/// One hit of the find bar inside the current page.
struct DocumentFindMatch: Hashable, Sendable {
    let key: DocumentKey
    /// 1-based position of the owning block, used by the "in document 3" accessibility label.
    let blockOrdinal: Int
    let lineID: Int
    /// Character offset inside the logical line's text.
    let start: Int
    let length: Int
}

/// A highlight to paint on one line: a character range plus whether it is the current match.
struct DocumentFindHighlight: Hashable, Sendable {
    let start: Int
    let length: Int
    /// The current match is drawn on the stronger amber; the rest on the soft amber.
    let isCurrent: Bool
    var end: Int { start + length }
}

/// The ⌘F find-in-results session (VIEW-3, KEY ⌘F).
///
/// Matching is deliberately **literal and case-insensitive**: users type `$gt`, `.*`, `[0]` and
/// `/^sample.*$/` as text they can see on screen, so treating the query as a regular expression
/// would silently change what "3 of 41" means. `String.range(of:options:)` with `.literal` is
/// exactly that guarantee.
struct DocumentFindSession: Equatable, Sendable {

    var isPresented = false
    var query = ""
    private(set) var matches: [DocumentFindMatch] = []
    /// Index into ``matches``; kept valid whenever the list is non-empty.
    private(set) var currentIndex = 0

    var currentMatch: DocumentFindMatch? {
        guard matches.indices.contains(currentIndex) else { return nil }
        return matches[currentIndex]
    }

    /// `3 of 41`, `No results`, or `nil` when nothing has been typed yet.
    var countText: String? {
        guard !query.isEmpty else { return nil }
        guard !matches.isEmpty else { return "No results" }
        return "\(currentIndex + 1) of \(matches.count)"
    }

    var hasMatches: Bool { !matches.isEmpty }

    /// Replaces the match list, keeping the caret on the nearest surviving hit.
    mutating func apply(matches newMatches: [DocumentFindMatch]) {
        let previous = currentMatch
        matches = newMatches
        guard !newMatches.isEmpty else {
            currentIndex = 0
            return
        }
        if let previous, let index = newMatches.firstIndex(of: previous) {
            currentIndex = index
        } else {
            currentIndex = min(currentIndex, newMatches.count - 1)
        }
    }

    /// ↩ / ⇧↩ and the ‹ › buttons. Wraps around, like Safari and Xcode.
    mutating func step(by offset: Int) {
        guard !matches.isEmpty else { return }
        let count = matches.count
        currentIndex = ((currentIndex + offset) % count + count) % count
    }

    mutating func reset() {
        matches = []
        currentIndex = 0
    }

    // MARK: - Matching

    /// Every literal, case-insensitive occurrence of `needle` in `haystack`, as character offsets.
    ///
    /// Written as a single forward walk rather than repeated `distance(from:to:)` calls so a
    /// 100 KB line with hundreds of hits costs O(n) instead of O(n²).
    static func ranges(of needle: String, in haystack: String) -> [(location: Int, length: Int)] {
        guard !needle.isEmpty, !haystack.isEmpty else { return [] }
        var results: [(location: Int, length: Int)] = []
        var searchStart = haystack.startIndex
        var offset = 0
        while searchStart < haystack.endIndex,
              let found = haystack.range(
                of: needle,
                options: [.caseInsensitive, .literal],
                range: searchStart ..< haystack.endIndex
              ) {
            offset += haystack.distance(from: searchStart, to: found.lowerBound)
            let length = haystack.distance(from: found.lowerBound, to: found.upperBound)
            results.append((location: offset, length: length))
            offset += length
            searchStart = found.upperBound
            // A zero-width match is impossible for a literal, non-empty needle, but guard anyway
            // so a pathological locale folding cannot spin here.
            if found.lowerBound == found.upperBound { break }
        }
        return results
    }
}
