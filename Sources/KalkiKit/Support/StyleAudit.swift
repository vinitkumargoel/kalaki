import Foundation

// The spacing rule, made mechanical.
//
// `Theme.swift` is the only file allowed to write a colour literal, and that rule has held for a
// year because it is short, absolute, and everyone knows it. The spacing rule is neither short nor
// absolute yet: nine raw steps and ~900 call sites accumulated precisely because "use the scale"
// was advice rather than a check. Advice decays; a check that names a file and a line does not.
//
// This audit reads the deprecation list *out of* `Theme.swift` rather than restating it. That is
// the whole point — there is one place that decides which steps are dead and what replaces them,
// and the audit follows it. When the theme deletes the last `spacingN`, this audit reports that
// there is nothing left to enforce and passes, without anyone editing this file.

/// Static analysis of the spacing tokens a view is allowed to name.
///
/// Two entry points, one implementation:
///
/// ```
/// Scripts/style-audit.sh                     # standalone; works even when the tree will not build
/// swift run Kalki --selftest style           # once StyleAuditSelfTests.cases is in Registry
/// ```
///
/// The scan is textual on purpose. During a migration the tree is frequently mid-write and will
/// not compile, which is exactly when a developer most wants to know how many call sites are left.
public enum StyleAudit {

    // MARK: - Rule surface

    /// Subtree the rule is enforced over, relative to the repository root.
    ///
    /// Only `Features/` is a hard failure. Shared components under `UI/` are migrated by the same
    /// wave but are the theme's own neighbours, so the integrator scans them explicitly
    /// (`Scripts/style-audit.sh --root Sources/KalkiKit/UI`) rather than having them gate the build.
    public static let enforcedSubpath = "Sources/KalkiKit/Features"

    /// The file that owns the rule. Parsed, never scanned — it is where the dead steps still live.
    public static let themeSubpath = "Sources/KalkiKit/UI/Theme.swift"

    // MARK: - Allowlist

    /// A single, narrow exemption: one symbol, in one file, with a reason a reviewer can weigh.
    ///
    /// There is deliberately no file-level or directory-level opt-out. A blanket suppression is how
    /// a rule stops being a rule — it lets a whole screen drift while the check stays green.
    public struct Allowance: Sendable, Equatable {
        /// Repository-relative path, e.g. `Sources/KalkiKit/Features/Welcome/WelcomeWindow.swift`.
        public let file: String
        /// Deprecated symbol without the `Theme.` prefix, e.g. `spacing6`.
        public let symbol: String
        /// Why the scale genuinely cannot express this. "Not migrated yet" is not a reason.
        public let reason: String

        public init(file: String, symbol: String, reason: String) {
            self.file = file
            self.symbol = symbol
            self.reason = reason
        }
    }

    /// Every accepted exemption. **Empty, and it should stay that way.**
    ///
    /// The scale reaches from 2 to 64 and the semantic tokens cover every role the app has; a view
    /// that cannot express itself in them is evidence the tokens are wrong, and the fix belongs in
    /// `Theme.swift`, not here. An entry that stops matching anything is reported as stale and
    /// fails the audit, so a migrated file cannot leave a dead exemption behind to be inherited by
    /// the next person who touches it.
    public static let allowances: [Allowance] = []

    // MARK: - Findings

    /// One call site that names a dead step.
    public struct Violation: Sendable, Equatable {
        /// Repository-relative path.
        public let file: String
        /// 1-based line.
        public let line: Int
        /// 1-based column of the `Theme` in `Theme.spacingN`.
        public let column: Int
        /// The symbol without its `Theme.` prefix.
        public let symbol: String
        /// The replacement `Theme.swift` names in its own deprecation message.
        public let replacement: String

        /// Clang-style, so an editor turns it into a jump.
        public var formatted: String {
            "\(file):\(line):\(column): error: Theme.\(symbol) is a deprecated raw spacing step. \(replacement)"
        }
    }

    /// What one run found.
    public struct Report: Sendable {
        /// Every call site, in file then line order.
        public let violations: [Violation]
        /// Allowances that matched nothing — dead exemptions, themselves a failure.
        public let staleAllowances: [Allowance]
        /// Call sites suppressed by a live allowance, for the summary.
        public let allowedCount: Int
        /// `.swift` files read.
        public let filesScanned: Int
        /// Deprecated symbols the theme declared, in declaration order.
        public let deprecatedSymbols: [String]

        public var passed: Bool { violations.isEmpty && staleAllowances.isEmpty }

        /// Violations per symbol, worst first — the migration's own worklist.
        public var countsBySymbol: [(symbol: String, count: Int)] {
            Dictionary(grouping: violations, by: \.symbol)
                .map { (symbol: $0.key, count: $0.value.count) }
                .sorted { ($0.count, $1.symbol) > ($1.count, $0.symbol) }
        }

        /// Violations per file, worst first.
        public var countsByFile: [(file: String, count: Int)] {
            Dictionary(grouping: violations, by: \.file)
                .map { (file: $0.key, count: $0.value.count) }
                .sorted { ($0.count, $1.file) > ($1.count, $0.file) }
        }
    }

    /// Anything that stops the audit from producing a trustworthy answer.
    ///
    /// Every case is fatal rather than warned-through: an audit that cannot read the theme has not
    /// proved the tree is clean, and reporting "0 violations" in that state is worse than reporting
    /// nothing at all.
    public enum Failure: Error, CustomStringConvertible {
        case repositoryRootNotFound(String)
        case themeUnreadable(path: String, underlying: String)
        case subtreeUnreadable(path: String)
        case parserBroke(String)

        public var description: String {
            switch self {
            case .repositoryRootNotFound(let from):
                return "could not find Package.swift above \(from) — run this from inside the repository"
            case .themeUnreadable(let path, let underlying):
                return "could not read \(path): \(underlying)"
            case .subtreeUnreadable(let path):
                return "could not enumerate \(path)"
            case .parserBroke(let detail):
                return detail
            }
        }
    }

    // MARK: - Theme parsing

    /// A dead step and the replacement the theme names for it.
    public struct DeprecatedToken: Sendable, Equatable {
        public let symbol: String
        public let replacement: String
    }

    /// Reads the deprecation list out of `Theme.swift`.
    ///
    /// The theme writes each dead step as an `@available(*, deprecated, message:)` immediately
    /// above (possibly across an `#if`/`#endif`) the `static let` it applies to. Matching that
    /// shape means the audit inherits both the list and the guidance, so the two can never
    /// disagree and a newly retired step is enforced the moment it is annotated.
    public static func deprecatedTokens(themeSource: String) -> [DeprecatedToken] {
        let deprecation = try? NSRegularExpression(
            pattern: #"@available\(\s*\*\s*,\s*deprecated\s*,\s*message:\s*"((?:[^"\\]|\\.)*)"\s*\)"#
        )
        let declaration = try? NSRegularExpression(
            pattern: #"static\s+(?:let|var)\s+([A-Za-z_][A-Za-z0-9_]*)"#
        )
        guard let deprecation, let declaration else { return [] }

        var tokens: [DeprecatedToken] = []
        var pendingMessage: String?

        for line in themeSource.split(separator: "\n", omittingEmptySubsequences: false) {
            let text = String(line)
            let range = NSRange(text.startIndex..<text.endIndex, in: text)

            if let match = deprecation.firstMatch(in: text, range: range),
               let messageRange = Range(match.range(at: 1), in: text) {
                pendingMessage = unescape(String(text[messageRange]))
                continue
            }
            // Only a declaration closes a pending annotation; `#if` / `#endif` lines sit between
            // the two in Theme.swift and must not swallow it.
            if let message = pendingMessage,
               let match = declaration.firstMatch(in: text, range: range),
               let nameRange = Range(match.range(at: 1), in: text) {
                tokens.append(DeprecatedToken(symbol: String(text[nameRange]), replacement: message))
                pendingMessage = nil
            }
        }
        return tokens
    }

    /// Turns the two escapes a Swift string literal can carry back into their characters, so the
    /// message reads the way it was written in the theme.
    private static func unescape(_ literal: String) -> String {
        literal
            .replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    // MARK: - Scanning

    /// Scans `subpath` under `root` and reports every reference to a dead step.
    ///
    /// - Parameters:
    ///   - root: Repository root — the directory holding `Package.swift`.
    ///   - subpath: Subtree to scan, repository-relative. Defaults to ``enforcedSubpath``.
    ///   - allowances: Exemptions to honour. Injectable so the self-test can prove that suppression
    ///     and stale-entry detection both work without the committed list having to be non-empty.
    public static func scan(
        root: URL,
        subpath: String = enforcedSubpath,
        allowances: [Allowance] = StyleAudit.allowances
    ) throws -> Report {
        let themeURL = root.appendingPathComponent(themeSubpath)
        let themeSource: String
        do {
            themeSource = try String(contentsOf: themeURL, encoding: .utf8)
        } catch {
            throw Failure.themeUnreadable(path: themeSubpath, underlying: error.localizedDescription)
        }

        let tokens = deprecatedTokens(themeSource: themeSource)

        // A silent zero is the one outcome this audit must never produce by accident. If the theme
        // still declares raw steps but the parser found none, the parser has drifted from the
        // theme's shape and every "clean" result after this point would be a lie.
        if tokens.isEmpty, themeSource.contains("static let spacing") {
            throw Failure.parserBroke(
                "\(themeSubpath) still declares raw `spacing…` steps but none carry a parsable "
                + "@available(*, deprecated, message:) annotation — StyleAudit cannot tell which "
                + "steps are dead. Re-annotate them, or update StyleAudit.deprecatedTokens."
            )
        }

        let replacements = Dictionary(
            tokens.map { ($0.symbol, $0.replacement) },
            uniquingKeysWith: { first, _ in first }
        )
        guard let matcher = referenceRegex(for: tokens.map(\.symbol)) else {
            return Report(
                violations: [],
                staleAllowances: allowances,
                allowedCount: 0,
                filesScanned: 0,
                deprecatedSymbols: []
            )
        }

        let files = try swiftFiles(under: root.appendingPathComponent(subpath), root: root)
        var violations: [Violation] = []
        var usedAllowances: Set<String> = []
        var allowedCount = 0

        for (relativePath, url) in files {
            guard let source = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for hit in references(in: source, matching: matcher) {
                let key = "\(relativePath)#\(hit.symbol)"
                if allowances.contains(where: { $0.file == relativePath && $0.symbol == hit.symbol }) {
                    usedAllowances.insert(key)
                    allowedCount += 1
                    continue
                }
                violations.append(
                    Violation(
                        file: relativePath,
                        line: hit.line,
                        column: hit.column,
                        symbol: hit.symbol,
                        replacement: replacements[hit.symbol] ?? "Use a semantic token from Theme."
                    )
                )
            }
        }

        let stale = allowances.filter { !usedAllowances.contains("\($0.file)#\($0.symbol)") }

        return Report(
            violations: violations.sorted { ($0.file, $0.line, $0.column) < ($1.file, $1.line, $1.column) },
            staleAllowances: stale,
            allowedCount: allowedCount,
            filesScanned: files.count,
            deprecatedSymbols: tokens.map(\.symbol)
        )
    }

    /// One reference found in a source file.
    struct Reference: Equatable {
        let symbol: String
        let line: Int
        let column: Int
    }

    /// Matches `Theme.spacingN` for exactly the symbols the theme retired.
    ///
    /// Alternatives are sorted longest-first and closed with a negative lookahead so `spacing1`
    /// could never shadow `spacing16`.
    static func referenceRegex(for symbols: [String]) -> NSRegularExpression? {
        guard !symbols.isEmpty else { return nil }
        let alternatives = symbols
            .sorted { ($0.count, $0) > ($1.count, $1) }
            .map { NSRegularExpression.escapedPattern(for: $0) }
            .joined(separator: "|")
        return try? NSRegularExpression(
            pattern: #"\bTheme\s*\.\s*(\#(alternatives))(?![A-Za-z0-9_])"#
        )
    }

    /// Finds every live reference in `source`, ignoring comments.
    ///
    /// Comments are skipped because migration notes legitimately name the token they are replacing
    /// ("was Theme.spacing12"), and a check that punishes an accurate comment teaches people to
    /// delete the comment.
    static func references(in source: String, matching regex: NSRegularExpression) -> [Reference] {
        var found: [Reference] = []
        var inBlockComment = false

        for (index, raw) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let (code, blockOpen) = strippingComments(String(raw), inBlockComment: inBlockComment)
            inBlockComment = blockOpen
            guard code.contains("Theme") else { continue }

            let range = NSRange(code.startIndex..<code.endIndex, in: code)
            for match in regex.matches(in: code, range: range) {
                guard let symbolRange = Range(match.range(at: 1), in: code),
                      let wholeRange = Range(match.range, in: code) else { continue }
                found.append(
                    Reference(
                        symbol: String(code[symbolRange]),
                        line: index + 1,
                        column: code.distance(from: code.startIndex, to: wholeRange.lowerBound) + 1
                    )
                )
            }
        }
        return found
    }

    /// Blanks out comment text on one line, preserving column positions.
    ///
    /// The scan tracks string literals so a `"mongodb://…"` URI is not mistaken for a comment, and
    /// carries block-comment state across lines. Comment bodies are replaced with spaces rather
    /// than removed so a reported column still points at the right character in the original line.
    ///
    /// String state is not carried across lines, so the interior of a `"""` literal is read as
    /// code. That errs towards reporting a reference that turns out to be prose, which is the safe
    /// direction: a false positive is one line of review, a false negative is a rule that lapsed.
    static func strippingComments(_ line: String, inBlockComment: Bool) -> (code: String, inBlockComment: Bool) {
        var result = ""
        var block = inBlockComment
        var inString = false
        var escaped = false

        let characters = Array(line)
        var index = 0
        while index < characters.count {
            let character = characters[index]
            let next: Character? = index + 1 < characters.count ? characters[index + 1] : nil

            if block {
                if character == "*", next == "/" {
                    block = false
                    result.append("  ")
                    index += 2
                    continue
                }
                result.append(" ")
                index += 1
                continue
            }

            if inString {
                result.append(character)
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
                index += 1
                continue
            }

            if character == "\"" {
                inString = true
                result.append(character)
                index += 1
                continue
            }
            if character == "/", next == "/" {
                result.append(String(repeating: " ", count: characters.count - index))
                return (result, false)
            }
            if character == "/", next == "*" {
                block = true
                result.append("  ")
                index += 2
                continue
            }
            result.append(character)
            index += 1
        }
        return (result, block)
    }

    // MARK: - Filesystem

    /// Every `.swift` file under `directory`, paired with its repository-relative path.
    static func swiftFiles(under directory: URL, root: URL) throws -> [(String, URL)] {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            throw Failure.subtreeUnreadable(path: directory.path)
        }

        let prefix = root.standardizedFileURL.path.hasSuffix("/")
            ? root.standardizedFileURL.path
            : root.standardizedFileURL.path + "/"

        var files: [(String, URL)] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let absolute = url.standardizedFileURL.path
            files.append((absolute.hasPrefix(prefix) ? String(absolute.dropFirst(prefix.count)) : absolute, url))
        }
        return files.sorted { $0.0 < $1.0 }
    }

    /// Walks up from `path` to the directory holding `Package.swift`.
    ///
    /// Defaults to this file's own location so the self-test finds the checkout it was built from
    /// no matter what the working directory is.
    public static func repositoryRoot(from path: String = #filePath) throws -> URL {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
        var directory = URL(fileURLWithPath: path, isDirectory: exists && isDirectory.boolValue)
            .standardizedFileURL
        if !(exists && isDirectory.boolValue) { directory.deleteLastPathComponent() }
        while directory.path != "/" {
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent("Package.swift").path) {
                return directory
            }
            directory.deleteLastPathComponent()
        }
        throw Failure.repositoryRootNotFound(path)
    }

    // MARK: - Reporting

    /// The human-readable run, as the script and the self-test both print it.
    ///
    /// - Parameter listLimit: Call sites to print in full before collapsing to the per-file tally.
    ///   The migration list runs to hundreds of lines; a wall of them buries the counts that tell
    ///   a developer whether they are making progress.
    public static func summary(_ report: Report, subpath: String, listLimit: Int = 40) -> String {
        var lines: [String] = []

        if report.deprecatedSymbols.isEmpty {
            return "STYLE AUDIT: \(themeSubpath) declares no deprecated spacing steps — "
                + "the scale is fully migrated and there is nothing left to enforce."
        }

        for violation in report.violations.prefix(listLimit) {
            lines.append(violation.formatted)
        }
        if listLimit > 0, report.violations.count > listLimit {
            lines.append("… and \(report.violations.count - listLimit) more (per-file tally below).")
        }

        for allowance in report.staleAllowances {
            lines.append(
                "\(allowance.file): error: stale StyleAudit allowance for Theme.\(allowance.symbol) "
                + "— nothing in this file references it any more. Delete the entry from "
                + "StyleAudit.allowances."
            )
        }

        if !lines.isEmpty { lines.append("") }
        lines.append(
            "STYLE AUDIT: \(report.violations.count) violation(s) in "
            + "\(report.countsByFile.count) of \(report.filesScanned) file(s) under \(subpath)"
        )

        if !report.countsBySymbol.isEmpty {
            lines.append("  by token:")
            for entry in report.countsBySymbol {
                lines.append("    Theme.\(entry.symbol.padding(toLength: 12, withPad: " ", startingAt: 0)) \(entry.count)")
            }
            lines.append("  worst files:")
            for entry in report.countsByFile.prefix(12) {
                lines.append("    \(entry.count)\t\(entry.file)")
            }
        }
        if report.allowedCount > 0 {
            lines.append("  \(report.allowedCount) reference(s) suppressed by StyleAudit.allowances")
        }
        lines.append(report.passed ? "STYLE AUDIT PASSED" : "STYLE AUDIT FAILED")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Self-test cases

/// Registration: `+ StyleAuditSelfTests.cases` in `Registry.selfTests` (integrator-owned).
///
///     swift run Kalki --selftest style
///
/// These cases are pure text analysis, so unlike the rest of the suite they need no dev server.
public enum StyleAuditSelfTests {

    public static let area = "style"

    public static var cases: [SelfTestCase] {
        [scannerWorksCase, allowlistIsNarrowCase, themeIsParsableCase, featuresAreMigratedCase]
    }

    /// Proves the scanner can still see a violation before any case trusts it not to.
    ///
    /// A regex that silently stops matching would turn this whole audit into a rubber stamp, and
    /// the failure mode is invisible: everything goes green on the day enforcement disappears.
    private static var scannerWorksCase: SelfTestCase {
        SelfTestCase(area: area, name: "scanner-detects-a-planted-violation") {
            let theme = """
                #if KALKI_STRICT_SPACING
                @available(*, deprecated, message: "Use Theme.gutter (16).")
                #endif
                static let spacing14: CGFloat = 14
                """
            let tokens = StyleAudit.deprecatedTokens(themeSource: theme)
            try expectEqual(tokens.map(\.symbol), ["spacing14"], "tokens parsed out of a theme stub")
            try expectEqual(tokens.first?.replacement, "Use Theme.gutter (16).", "replacement guidance")

            let regex = try expectUnwrap(
                StyleAudit.referenceRegex(for: ["spacing14", "spacing1"]),
                "reference regex"
            )
            let source = """
                .padding(Theme.spacing14)
                // historical note: was Theme.spacing14 before the migration
                let s = "Theme.spacing14 in a string is still a reference"
                """
            let hits = StyleAudit.references(in: source, matching: regex)
            try expectEqual(hits.count, 2, "live references found (the comment must be ignored)")
            try expectEqual(hits.first?.line, 1, "first hit line")
            try expectEqual(hits.first?.column, 10, "first hit column")
            try expectEqual(hits.last?.line, 3, "second hit line")

            // Longest-first alternation: spacing1 must not shadow spacing14.
            try expectEqual(Set(hits.map(\.symbol)), ["spacing14"], "symbol resolution")
        }
    }

    /// Exercises both halves of the exemption contract against a scratch tree.
    ///
    /// The committed allowlist is empty, so without a planted case neither the suppression nor the
    /// staleness rule would ever execute — and an escape hatch nobody tests is an escape hatch that
    /// quietly stops closing.
    private static var allowlistIsNarrowCase: SelfTestCase {
        SelfTestCase(area: area, name: "allowlist-suppresses-one-symbol-and-rots-loudly") {
            let root = FileManager.default.temporaryDirectory
                .appendingPathComponent("kalki-style-audit-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: root) }

            let theme = root.appendingPathComponent(StyleAudit.themeSubpath)
            let view = root
                .appendingPathComponent(StyleAudit.enforcedSubpath, isDirectory: true)
                .appendingPathComponent("Scratch/ScratchView.swift")
            for url in [theme, view] {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
            }
            try Data("Package".utf8).write(to: root.appendingPathComponent("Package.swift"))
            try """
                @available(*, deprecated, message: "Use Theme.gapInline (8).")
                static let spacing6: CGFloat = 6
                @available(*, deprecated, message: "Use Theme.gutter (16).")
                static let spacing14: CGFloat = 14
                """.write(to: theme, atomically: true, encoding: .utf8)
            try """
                .padding(Theme.spacing6)
                .padding(Theme.spacing14)
                """.write(to: view, atomically: true, encoding: .utf8)

            let relative = "\(StyleAudit.enforcedSubpath)/Scratch/ScratchView.swift"

            // Live allowance: it silences its own symbol and nothing else.
            let narrowed = try StyleAudit.scan(
                root: root,
                allowances: [.init(file: relative, symbol: "spacing6", reason: "self-test fixture")]
            )
            try expectEqual(narrowed.allowedCount, 1, "references suppressed by the allowance")
            try expectEqual(narrowed.violations.map(\.symbol), ["spacing14"], "what stayed a violation")
            try expect(narrowed.staleAllowances.isEmpty, "a matching allowance must not read as stale")

            // Dead allowance: nothing references it, so the entry itself fails the audit.
            let rotted = try StyleAudit.scan(
                root: root,
                allowances: [.init(file: relative, symbol: "spacing2", reason: "self-test fixture")]
            )
            try expectEqual(rotted.staleAllowances.map(\.symbol), ["spacing2"], "stale allowance detected")
            try expect(!rotted.passed, "a stale allowance has to fail the audit on its own")
        }
    }

    /// The audit is only as good as its reading of the theme, so read the real one.
    private static var themeIsParsableCase: SelfTestCase {
        SelfTestCase(area: area, name: "theme-declares-its-dead-steps-parsably") {
            let root = try StyleAudit.repositoryRoot()
            let themeURL = root.appendingPathComponent(StyleAudit.themeSubpath)
            let source = try expectUnwrap(
                try? String(contentsOf: themeURL, encoding: .utf8),
                "reading \(StyleAudit.themeSubpath)"
            )
            guard source.contains("static let spacing") else { return }  // fully migrated: nothing to parse
            let tokens = StyleAudit.deprecatedTokens(themeSource: source)
            try expect(
                !tokens.isEmpty,
                "Theme.swift still declares raw `spacing…` steps but StyleAudit could parse no "
                + "@available(*, deprecated, message:) annotation from it — enforcement is off"
            )
            for token in tokens {
                try expect(
                    !token.replacement.isEmpty,
                    "Theme.\(token.symbol) is deprecated without naming a replacement"
                )
            }
        }
    }

    /// The rule itself. Expected to fail loudly until the feature tree is migrated.
    private static var featuresAreMigratedCase: SelfTestCase {
        SelfTestCase(area: area, name: "features-name-semantic-spacing-tokens-only") {
            let root = try StyleAudit.repositoryRoot()
            let report = try StyleAudit.scan(root: root)
            guard !report.passed else { return }
            throw SelfTestFailure(StyleAudit.summary(report, subpath: StyleAudit.enforcedSubpath, listLimit: 15))
        }
    }
}

// MARK: - Standalone entry point

// Compiled only by `Scripts/style-audit.sh`, which builds this file on its own with
// `-D KALKI_STYLE_AUDIT_CLI`. Keeping the entry point out of the library build means the audit
// stays runnable while `Features/` is mid-write and `swift build` is red — which is precisely when
// the migration wants to count what is left.
#if KALKI_STYLE_AUDIT_CLI
@main
enum StyleAuditCLI {

    static func main() async {
        var spacingSubpath = StyleAudit.enforcedSubpath
        var designSubpath = DesignAudit.enforcedSubpath
        var summaryOnly = false
        var only: String?
        var arguments = Array(CommandLine.arguments.dropFirst())

        while let argument = arguments.first {
            arguments.removeFirst()
            switch argument {
            case "--root":
                guard let value = arguments.first else { fail("--root needs a repository-relative path") }
                arguments.removeFirst()
                spacingSubpath = value
                designSubpath = value
            case "--summary":
                summaryOnly = true
            case "--spacing", "--design":
                only = String(argument.dropFirst(2))
            case "--selftest":
                // The same cases `--selftest style` will run once they are in Registry. Offered
                // here too so the audit's own correctness is checkable before that wiring lands,
                // and without a full app build.
                let report = await SelfTestRunner.run(
                    StyleAuditSelfTests.cases + DesignAuditSelfTests.cases,
                    area: StyleAuditSelfTests.area
                )
                exit(report.allPassed ? 0 : 1)
            case "--help", "-h":
                print(usage)
                exit(0)
            default:
                fail("unknown argument '\(argument)'")
            }
        }

        let listLimit = summaryOnly ? 0 : 10_000
        do {
            let root = try StyleAudit.repositoryRoot(from: FileManager.default.currentDirectoryPath)
            var passed = true

            if only != "design" {
                let report = try StyleAudit.scan(root: root, subpath: spacingSubpath)
                print(StyleAudit.summary(report, subpath: spacingSubpath, listLimit: listLimit))
                passed = passed && report.passed
            }
            if only != "spacing" {
                if only == nil { print("") }
                let report = try DesignAudit.scan(root: root, subpath: designSubpath)
                print(DesignAudit.summary(report, subpath: designSubpath, listLimit: listLimit))
                passed = passed && report.passed
            }

            exit(passed ? 0 : 1)
        } catch {
            FileHandle.standardError.write(Data("style-audit: \(error)\n".utf8))
            exit(2)
        }
    }

    static let usage = """
        Kalki style audit — the design system's three mechanical rules.

          spacing   No deprecated raw spacing step may be named outside Theme.swift.
                    Enforced over \(StyleAudit.enforcedSubpath).
          design    No SF Symbol, and no hand-rolled animation, anywhere in the library.
                    Enforced over \(DesignAudit.enforcedSubpath).

          Scripts/style-audit.sh                  Run both; exit 1 on any violation.
          Scripts/style-audit.sh --spacing        The spacing rule only.
          Scripts/style-audit.sh --design         The iconography and motion rules only.
          Scripts/style-audit.sh --summary        Counts only, no per-call-site lines.
          Scripts/style-audit.sh --root <path>    Scan another subtree, repository-relative.
          Scripts/style-audit.sh --selftest       Check the audits themselves (the same cases as
                                                  `swift run Kalki --selftest style`).
          Scripts/style-audit.sh --help           This text.

        The dead spacing steps and their replacements are read from \(StyleAudit.themeSubpath);
        that audit never restates them. Exemptions go in StyleAudit.allowances or
        DesignAudit.allowances, one file and one rule at a time, with a reason.
        """

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("style-audit: \(message)\n".utf8))
        print(usage)
        exit(2)
    }
}
#endif
