import Foundation

// The two rules visual.html §30 states as absolutes, made mechanical.
//
// §30's list of "one thing, one place" rules is longer than this, but most of them are already
// structural: there is one `Theme`, one `BrandMark`, one `EmptyStateView`, and you cannot
// accidentally write a second. The two below are different, because the thing they forbid is the
// path of least resistance. `Image(systemName:)` is one line and compiles; drawing the glyph the
// design system owns takes a lookup. `.easeOut(duration: 0.15)` is one line and compiles; naming
// the motion takes a decision about which motion it is. Both rules decayed once already — the app
// reached ~200 SF Symbol sites and eleven animations at six durations nobody chose together — and
// they decayed silently, because nothing failed.
//
// So: a check that names a file and a line, in the same shape as ``StyleAudit``, sharing its file
// walk and its comment stripping. A migration note that mentions the thing it replaced is not a
// violation; a line of code is.

/// Static analysis of the iconography and motion rules (visual.html §6, §5, §7, §30).
///
/// Runs beside ``StyleAudit`` from the same two entry points:
///
/// ```
/// Scripts/style-audit.sh                     # standalone; works even when the tree will not build
/// swift run Kalki --selftest style
/// ```
public enum DesignAudit {

    // MARK: - Rule surface

    /// Subtree the rules are enforced over. Unlike the spacing rule, which is still finishing a
    /// migration and therefore only gates `Features/`, these two are complete — so they cover the
    /// whole library, shared components included. A rule that has been fully paid for should be
    /// enforced everywhere, or the next drift starts in the files nobody is watching.
    public static let enforcedSubpath = "Sources/KalkiKit"

    /// One forbidden construct, and the thing to write instead.
    public struct Rule: Sendable {
        /// Short identifier used in the summary and in allowances, e.g. `iconography`.
        public let name: String
        /// What the rule is protecting, in one line, for the error message.
        public let message: String
        /// Repository-relative paths that own the construct and are therefore allowed to write it.
        ///
        /// This is not the allowlist. An owner is the one file the construct *belongs* in —
        /// `Motion.swift` is where a curve is chosen, and this file is where the forbidden shapes
        /// are spelled out so the scanner can be proved to still see them. A file that merely
        /// wants an exception goes in ``DesignAudit/allowances`` with a reason.
        public let owners: [String]
        /// Matches the forbidden construct in comment-stripped source.
        public let pattern: String

        public init(name: String, message: String, owners: [String], pattern: String) {
            self.name = name
            self.message = message
            self.owners = owners
            self.pattern = pattern
        }

        var regex: NSRegularExpression? { try? NSRegularExpression(pattern: pattern) }
    }

    /// This file. It spells out the shapes it forbids — in the patterns, in the messages, and in
    /// the planted source the self-test scans — so it is an owner of both rules by construction.
    static let selfPath = "Sources/KalkiKit/Support/DesignAudit.swift"

    /// Both rules. Adding a third belongs here; adding an exemption belongs in ``allowances``.
    public static let rules: [Rule] = [
        Rule(
            name: "iconography",
            message: "SF Symbols are not the app's icon set — §6 draws all 63 glyphs on one 16 pt "
                + "grid at one weight. Use IconView(.case, size: Theme.icon…) or IconButton(.case, help:).",
            owners: [selfPath],
            pattern: #"\bsystemName\s*:"#
        ),
        Rule(
            name: "motion",
            message: "§5 names every animation the app is allowed to run, with its duration and "
                + "curve. Use Motion.animation(_:reduceMotion:), .kalkiAnimation(_:reduceMotion:value:) "
                + "or withKalkiAnimation(_:reduceMotion:_:) so the Reduce Motion rule is applied once.",
            owners: ["Sources/KalkiKit/UI/Motion.swift", selfPath],
            pattern: #"\.\s*(easeInOut|easeOut|easeIn|linear|timingCurve|spring|interpolatingSpring|interactiveSpring|bouncy|smooth|snappy)\s*\(\s*(duration|response|dampingFraction|extraBounce|[0-9.])"#
                + #"|\.\s*repeatForever\s*\("#
                + #"|\bwithAnimation\s*\("#
        ),
    ]

    // MARK: - Allowlist

    /// A single exemption: one rule, in one file, with a reason a reviewer can weigh.
    public struct Allowance: Sendable, Equatable {
        /// Repository-relative path.
        public let file: String
        /// ``Rule/name``.
        public let rule: String
        /// Why this site genuinely cannot go through the design system.
        public let reason: String

        public init(file: String, rule: String, reason: String) {
            self.file = file
            self.rule = rule
            self.reason = reason
        }
    }

    /// Every accepted exemption. **Empty, and it should stay that way.**
    ///
    /// An entry that stops matching anything is reported as stale and fails the audit, so a
    /// cleaned-up file cannot leave a dead exemption behind for the next person to inherit.
    public static let allowances: [Allowance] = []

    // MARK: - Findings

    /// One line of code that breaks a rule.
    public struct Violation: Sendable, Equatable {
        public let file: String
        public let line: Int
        public let column: Int
        public let rule: String
        public let message: String

        /// Clang-style, so an editor turns it into a jump.
        public var formatted: String {
            "\(file):\(line):\(column): error: [\(rule)] \(message)"
        }
    }

    /// What one run found.
    public struct Report: Sendable {
        public let violations: [Violation]
        public let staleAllowances: [Allowance]
        public let allowedCount: Int
        public let filesScanned: Int

        public var passed: Bool { violations.isEmpty && staleAllowances.isEmpty }

        /// Violations per rule, worst first.
        public var countsByRule: [(rule: String, count: Int)] {
            Dictionary(grouping: violations, by: \.rule)
                .map { (rule: $0.key, count: $0.value.count) }
                .sorted { ($0.count, $1.rule) > ($1.count, $0.rule) }
        }

        /// Violations per file, worst first.
        public var countsByFile: [(file: String, count: Int)] {
            Dictionary(grouping: violations, by: \.file)
                .map { (file: $0.key, count: $0.value.count) }
                .sorted { ($0.count, $1.file) > ($1.count, $0.file) }
        }
    }

    // MARK: - Scanning

    /// Scans `subpath` under `root` and reports every line that breaks a rule.
    ///
    /// - Parameters:
    ///   - rules: Injectable so the self-test can prove the scanner still sees a planted violation
    ///     without the committed rule set having to match anything.
    ///   - allowances: Injectable for the same reason.
    public static func scan(
        root: URL,
        subpath: String = enforcedSubpath,
        rules: [Rule] = DesignAudit.rules,
        allowances: [Allowance] = DesignAudit.allowances
    ) throws -> Report {
        // A rule whose pattern stopped compiling would silently stop enforcing, and every "clean"
        // result after that point would be a lie — the same failure `StyleAudit` guards against
        // when the theme parses to zero dead steps.
        let compiled: [(Rule, NSRegularExpression)] = try rules.map { rule in
            guard let regex = rule.regex else {
                throw StyleAudit.Failure.parserBroke(
                    "DesignAudit rule '\(rule.name)' has an invalid pattern — it would match nothing "
                    + "and report every file as clean."
                )
            }
            return (rule, regex)
        }

        let files = try StyleAudit.swiftFiles(under: root.appendingPathComponent(subpath), root: root)
        var violations: [Violation] = []
        var usedAllowances: Set<String> = []
        var allowedCount = 0

        for (relativePath, url) in files {
            guard let source = try? String(contentsOf: url, encoding: .utf8) else { continue }
            for (rule, regex) in compiled {
                guard !rule.owners.contains(relativePath) else { continue }
                let hits = matches(in: source, regex: regex)
                guard !hits.isEmpty else { continue }
                let key = "\(relativePath)#\(rule.name)"
                if allowances.contains(where: { $0.file == relativePath && $0.rule == rule.name }) {
                    usedAllowances.insert(key)
                    allowedCount += hits.count
                    continue
                }
                for hit in hits {
                    violations.append(
                        Violation(
                            file: relativePath,
                            line: hit.line,
                            column: hit.column,
                            rule: rule.name,
                            message: rule.message
                        )
                    )
                }
            }
        }

        let stale = allowances.filter { !usedAllowances.contains("\($0.file)#\($0.rule)") }

        return Report(
            violations: violations.sorted { ($0.file, $0.line, $0.column) < ($1.file, $1.line, $1.column) },
            staleAllowances: stale,
            allowedCount: allowedCount,
            filesScanned: files.count
        )
    }

    /// Every match in `source`, ignoring comments.
    ///
    /// Comments are skipped for the reason ``StyleAudit/references(in:matching:)`` skips them: a
    /// migration note legitimately names the construct it replaced ("was `.easeOut(duration: 0.7)`"),
    /// and a check that punishes an accurate comment teaches people to delete the comment.
    static func matches(in source: String, regex: NSRegularExpression) -> [(line: Int, column: Int)] {
        var found: [(line: Int, column: Int)] = []
        var inBlockComment = false

        for (index, raw) in source.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let (code, blockOpen) = StyleAudit.strippingComments(String(raw), inBlockComment: inBlockComment)
            inBlockComment = blockOpen
            guard !code.isEmpty else { continue }
            let ns = code as NSString
            for match in regex.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
                found.append((line: index + 1, column: match.range.location + 1))
            }
        }
        return found
    }

    // MARK: - Reporting

    /// The human-readable run, as the script and the self-test both print it.
    public static func summary(_ report: Report, subpath: String, listLimit: Int = 40) -> String {
        var lines: [String] = []

        for violation in report.violations.prefix(listLimit) {
            lines.append(violation.formatted)
        }
        if listLimit > 0, report.violations.count > listLimit {
            lines.append("… and \(report.violations.count - listLimit) more (per-file tally below).")
        }

        for allowance in report.staleAllowances {
            lines.append(
                "\(allowance.file): error: stale DesignAudit allowance for rule '\(allowance.rule)' "
                + "— nothing in this file breaks it any more. Delete the entry from "
                + "DesignAudit.allowances."
            )
        }

        if !lines.isEmpty { lines.append("") }
        lines.append(
            "DESIGN AUDIT: \(report.violations.count) violation(s) in "
            + "\(report.countsByFile.count) of \(report.filesScanned) file(s) under \(subpath)"
        )

        if !report.countsByRule.isEmpty {
            lines.append("  by rule:")
            for entry in report.countsByRule {
                lines.append("    \(entry.rule.padding(toLength: 12, withPad: " ", startingAt: 0)) \(entry.count)")
            }
            lines.append("  worst files:")
            for entry in report.countsByFile.prefix(12) {
                lines.append("    \(entry.count)\t\(entry.file)")
            }
        }
        if report.allowedCount > 0 {
            lines.append("  \(report.allowedCount) site(s) suppressed by DesignAudit.allowances")
        }
        lines.append(report.passed ? "DESIGN AUDIT PASSED" : "DESIGN AUDIT FAILED")
        return lines.joined(separator: "\n")
    }
}

// MARK: - Self-test cases

/// Runs under the same `style` area as ``StyleAuditSelfTests`` — one command covers every rule the
/// design system enforces mechanically.
public enum DesignAuditSelfTests {

    public static let area = StyleAuditSelfTests.area

    public static var cases: [SelfTestCase] {
        [scannerWorksCase, rulePatternsCompileCase, treeIsCleanCase]
    }

    /// Proves the scanner can still see a violation before any case trusts it not to.
    ///
    /// The failure mode this guards is invisible: a pattern that stops matching turns the whole
    /// audit into a rubber stamp, and everything goes green on the day enforcement disappears.
    private static var scannerWorksCase: SelfTestCase {
        SelfTestCase(area: area, name: "design-scanner-detects-planted-violations") {
            let planted = """
                struct Bad: View {
                    var body: some View {
                        Image(systemName: "gear")
                            .animation(.easeOut(duration: 0.15), value: flag)
                    }
                    // A comment naming Image(systemName:) and .easeOut(duration: 0.7) is fine.
                }
                """
            for rule in DesignAudit.rules {
                guard let regex = rule.regex else {
                    throw SelfTestFailure("DesignAudit rule '\(rule.name)' has an invalid pattern")
                }
                let hits = DesignAudit.matches(in: planted, regex: regex)
                try expectEqual(hits.count, 1, "rule '\(rule.name)' found \(hits.count) hits, expected exactly 1 (the comment must not count)")
            }
        }
    }

    /// Every committed pattern compiles. An invalid one silently matches nothing.
    private static var rulePatternsCompileCase: SelfTestCase {
        SelfTestCase(area: area, name: "design-rule-patterns-compile") {
            for rule in DesignAudit.rules {
                try expect(rule.regex != nil, "rule '\(rule.name)' has an invalid pattern")
                try expect(!rule.message.isEmpty, "rule '\(rule.name)' has no message to print")
            }
        }
    }

    /// The rule itself: no SF Symbol and no hand-rolled animation anywhere in the library.
    private static var treeIsCleanCase: SelfTestCase {
        SelfTestCase(area: area, name: "library-names-no-sf-symbol-and-no-raw-animation") {
            let root = try StyleAudit.repositoryRoot()
            let report = try DesignAudit.scan(root: root)
            guard !report.passed else { return }
            throw SelfTestFailure(DesignAudit.summary(report, subpath: DesignAudit.enforcedSubpath, listLimit: 15))
        }
    }
}
