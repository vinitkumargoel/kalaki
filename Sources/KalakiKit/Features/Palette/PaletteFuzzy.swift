import Foundation

/// The palette's matcher: subsequence fuzzy matching over a **pre-tokenized** haystack.
///
/// The palette's budget is 16 ms per keystroke on a 2 000-entry index (T27 acceptance), so the
/// expensive half of matching — case folding, diacritic folding and building the character
/// array — is done once, when an entry enters the index, not once per keystroke. A keystroke
/// then costs one linear scan of a `[UInt8]` per entry.
///
/// The workspace sidebar's `FuzzyFilter` does the same job for a few dozen rows and re-lowercases
/// its haystack every call; that is fine there and far too slow here, which is why this exists
/// separately rather than being shared.
enum PaletteFuzzy {

    /// A tokenized string: folded bytes plus whether the folding stayed 1:1 with the original's
    /// unicode scalars (it does for every ASCII name, i.e. every MongoDB namespace).
    struct Tokens {
        /// Folded, lowercased bytes. Non-ASCII scalars collapse to `0xFF`, which never matches a
        /// typed ASCII character but keeps indices aligned.
        let bytes: [UInt8]
        /// `true` when `bytes[i]` describes the i-th unicode scalar of the source string, so a
        /// match index can be used to highlight the original text.
        let isIndexAligned: Bool
        /// Byte offset where the last path component starts (after the final `.`), so `ord`
        /// scores as a prefix of `orders` inside `shop.orders`.
        let lastComponentStart: Int
        /// `isWordStart[i]` is `true` when offset `i` begins a word: 0, and anything after `.`,
        /// `_`, `-`, `/`, `:` or whitespace. An array rather than a `Set<Int>` because the filter
        /// probes it once per indexed row per keystroke and hashing 2 000 integers is measurable.
        let isWordStart: [Bool]

        var count: Int { bytes.count }

        /// The word-start offsets, for tests and diagnostics.
        var wordStarts: Set<Int> {
            Set(isWordStart.enumerated().compactMap { $0.element ? $0.offset : nil })
        }
    }

    /// Where a needle matched and how well.
    struct Match {
        /// Indices into the haystack's unicode scalars, for bold-highlighting.
        let indices: [Int]
        /// Higher is better.
        let score: Int
    }

    // MARK: - Tokenizing

    /// Folds `text` once, at index-build time.
    static func tokenize(_ text: String) -> Tokens {
        let scalars = Array(fold(text).unicodeScalars)
        var bytes = [UInt8]()
        bytes.reserveCapacity(scalars.count)
        // One slot per offset plus a sentinel for "just past the end", which a trailing separator
        // would otherwise index.
        var isWordStart = [Bool](repeating: false, count: scalars.count + 1)
        if !scalars.isEmpty { isWordStart[0] = true }
        var lastComponentStart = 0

        for (offset, scalar) in scalars.enumerated() {
            bytes.append(scalar.isASCII ? UInt8(scalar.value) : 0xFF)
            if PaletteFuzzy.isSeparator(scalar) {
                isWordStart[offset + 1] = true
                if scalar == "." { lastComponentStart = offset + 1 }
            }
        }

        return Tokens(
            bytes: bytes,
            isIndexAligned: scalars.count == text.unicodeScalars.count,
            lastComponentStart: min(lastComponentStart, bytes.count),
            isWordStart: isWordStart
        )
    }

    /// Tokenizes a needle down to the plain byte array the scan consumes.
    static func needleBytes(_ text: String) -> [UInt8] {
        tokenize(text).bytes
    }

    /// Case- and diacritic-folds `text`, then — only if anything non-ASCII survived — romanises
    /// the remainder.
    ///
    /// `folding(options:)` leaves letters that are not "a base letter plus a mark" alone: `ø`,
    /// `æ`, `ß` and `ł` all stay put, so typing `sorensen` would miss `Sørensen`. ICU's
    /// `Latin-ASCII` transform handles those, but it is an order of magnitude more expensive than
    /// `folding`, so it only runs for the rare row that needs it — every MongoDB namespace in
    /// practice takes the ASCII fast path.
    static func fold(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        guard folded.unicodeScalars.contains(where: { !$0.isASCII }) else { return folded }
        guard let romanised = folded.applyingTransform(StringTransform("Latin-ASCII"), reverse: false)
        else { return folded }
        return romanised
    }

    private static func isSeparator(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case ".", "_", "-", "/", ":", " ", "\t": return true
        default: return false
        }
    }

    // MARK: - Matching

    /// Score only — no highlight, and no allocation at all.
    ///
    /// This is the hot path: the palette scores its whole index on every keystroke and only asks
    /// for highlight indices for the handful of rows that survive into the top of a section.
    ///
    /// An empty needle matches everything with score 0, which is what makes the palette's "just
    /// opened, nothing typed" state fall through to pure MRU ranking.
    static func score(needle: [UInt8], in tokens: borrowing Tokens) -> Int? {
        needle.withUnsafeBufferPointer { pin in score(needle: pin, in: tokens) }
    }

    /// Hot-loop form: the caller pins the needle once and reuses it for the whole index, so a
    /// keystroke pays for `withUnsafeBufferPointer` once rather than 2 000 times.
    static func score(needle: UnsafeBufferPointer<UInt8>, in tokens: borrowing Tokens) -> Int? {
        guard needle.count > 0 else { return 0 }
        guard needle.count <= tokens.bytes.count else { return nil }

        let lastComponentStart = tokens.lastComponentStart
        return tokens.bytes.withUnsafeBufferPointer { hay in
            guard let end = forwardEnd(needle: needle, hay: hay) else { return nil as Int? }
            let walk = tighten(needle: needle, hay: hay, end: end, indices: nil)
            var score = rank(
                needle: needle,
                hay: hay,
                lastComponentStart: lastComponentStart,
                first: walk.first,
                contiguous: walk.contiguous
            )
            if walk.first < tokens.isWordStart.count, tokens.isWordStart[walk.first] { score += 140 }
            return score
        }
    }

    /// Full match: the same tightened subsequence, plus the indices a row draws in bold.
    static func match(needle: [UInt8], in tokens: Tokens) -> Match? {
        guard !needle.isEmpty else { return Match(indices: [], score: 0) }
        guard needle.count <= tokens.bytes.count else { return nil }

        var indices = [Int](repeating: 0, count: needle.count)
        let outcome: (first: Int, contiguous: Int)? = needle.withUnsafeBufferPointer { pin in
            tokens.bytes.withUnsafeBufferPointer { hay in
                guard let end = forwardEnd(needle: pin, hay: hay) else { return nil }
                return indices.withUnsafeMutableBufferPointer { slots in
                    tighten(needle: pin, hay: hay, end: end, indices: slots)
                }
            }
        }
        guard let outcome else { return nil }

        var score = needle.withUnsafeBufferPointer { pin in
            tokens.bytes.withUnsafeBufferPointer { hay in
                rank(
                    needle: pin,
                    hay: hay,
                    lastComponentStart: tokens.lastComponentStart,
                    first: outcome.first,
                    contiguous: outcome.contiguous
                )
            }
        }
        if outcome.first < tokens.isWordStart.count, tokens.isWordStart[outcome.first] { score += 140 }
        return Match(indices: indices, score: score)
    }

    /// Convenience for call sites holding a `String` needle (tests, self-tests).
    static func match(_ needle: String, in text: String) -> Match? {
        match(needle: needleBytes(needle), in: tokenize(text))
    }

    /// Earliest index at which the whole needle can be consumed left to right, or `nil` when it
    /// is not a subsequence of the haystack at all.
    private static func forwardEnd(
        needle: UnsafeBufferPointer<UInt8>,
        hay: UnsafeBufferPointer<UInt8>
    ) -> Int? {
        var hayIndex = 0
        for cursor in 0..<needle.count {
            let wanted = needle[cursor]
            var found = false
            while hayIndex < hay.count {
                if hay[hayIndex] == wanted {
                    hayIndex += 1
                    found = true
                    break
                }
                hayIndex += 1
            }
            if !found { return nil }
        }
        return hayIndex - 1
    }

    /// Walks back from the earliest feasible end, which pulls the match as far right and as tight
    /// as it will go: `ord` lands on shop.**ord**ers, not sh**o**p.o**rd**ers.
    ///
    /// Fills `indices` when one is supplied; otherwise it only counts, which is the allocation-free
    /// path the per-keystroke scan takes.
    private static func tighten(
        needle: UnsafeBufferPointer<UInt8>,
        hay: UnsafeBufferPointer<UInt8>,
        end: Int,
        indices: UnsafeMutableBufferPointer<Int>?
    ) -> (first: Int, contiguous: Int) {
        var position = end
        var next = -1
        var first = end
        var contiguous = 0
        var cursor = needle.count - 1
        while cursor >= 0 {
            while hay[position] != needle[cursor] { position -= 1 }
            indices?[cursor] = position
            if next == position + 1 { contiguous += 1 }
            next = position
            first = position
            position -= 1
            cursor -= 1
        }
        return (first, contiguous)
    }

    // MARK: - Scoring

    /// Ranking rules, highest first:
    /// - the needle is a literal prefix of the last namespace component (`ord` → `shop.**ord**ers`)
    /// - the needle is a literal prefix of the whole string
    /// - the match starts on a word boundary
    /// - the match is contiguous
    /// - the match starts early, and the haystack is short
    private static func rank(
        needle: UnsafeBufferPointer<UInt8>,
        hay: UnsafeBufferPointer<UInt8>,
        lastComponentStart: Int,
        first: Int,
        contiguous: Int
    ) -> Int {
        var score = 0

        if hasPrefix(needle, in: hay, at: lastComponentStart) { score += 420 }
        if hasPrefix(needle, in: hay, at: 0) { score += 260 }

        score += contiguous * 26
        // A fully contiguous match (a real substring) beats a scattered one of the same length.
        if contiguous == needle.count - 1 { score += 90 }

        score += max(0, 80 - first * 3)
        score += max(0, 60 - max(0, hay.count - needle.count))

        return score
    }

    private static func hasPrefix(
        _ needle: UnsafeBufferPointer<UInt8>,
        in hay: UnsafeBufferPointer<UInt8>,
        at offset: Int
    ) -> Bool {
        guard offset >= 0, offset + needle.count <= hay.count else { return false }
        for index in 0..<needle.count where hay[offset + index] != needle[index] {
            return false
        }
        return true
    }
}
