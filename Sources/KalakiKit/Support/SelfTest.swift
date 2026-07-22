import Foundation

// MARK: - Case

/// One end-to-end self-test: a named async closure that throws on failure.
///
/// Self-tests run inside the real app process (`swift run Kalaki --selftest <area>`), against
/// the live dev servers, through the real view models — they are the unattended proof that a
/// feature actually works, not just that it compiles.
///
/// Two flavours of body are supported:
/// ```swift
/// SelfTestCase(area: "mongo", name: "count-orders") { try await probe() }          // nonisolated
/// SelfTestCase.mainActor(area: "welcome", name: "loads") { await vm.load() }        // @MainActor
/// ```
public struct SelfTestCase {

    /// Feature bucket, matched by `--selftest <area>`. Lowercase, no spaces.
    public let area: String

    /// Case name, unique within the area. Lowercase, hyphenated.
    public let name: String

    /// The body. Throwing (or an unmet `SelfTestExpectation`) means FAIL.
    public let run: () async throws -> Void

    /// `area/name`, the identifier printed in the report.
    public var id: String { "\(area)/\(name)" }

    public init(area: String, name: String, run: @escaping () async throws -> Void) {
        self.area = area
        self.name = name
        self.run = run
    }

    /// Convenience for bodies that must run on the main actor (view models, SwiftUI state).
    public init(area: String, name: String, mainActor body: @escaping @MainActor () async throws -> Void) {
        self.init(area: area, name: name, run: { try await body() })
    }

    /// Factory form of the main-actor initialiser, so trailing-closure syntax stays readable.
    public static func mainActor(
        area: String,
        name: String,
        _ body: @escaping @MainActor () async throws -> Void
    ) -> SelfTestCase {
        SelfTestCase(area: area, name: name, mainActor: body)
    }
}

// MARK: - Assertions

/// Failure thrown by ``expect(_:_:)`` and friends; carries the message shown under a FAIL line.
public struct SelfTestFailure: Error, CustomStringConvertible {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
    public var localizedDescription: String { message }
}

/// Throws ``SelfTestFailure`` unless `condition` holds.
public func expect(_ condition: Bool, _ message: @autoclosure () -> String) throws {
    if !condition { throw SelfTestFailure(message()) }
}

/// Throws ``SelfTestFailure`` unless the two values are equal.
public func expectEqual<T: Equatable>(_ lhs: T, _ rhs: T, _ label: String) throws {
    if lhs != rhs { throw SelfTestFailure("\(label): expected \(rhs), got \(lhs)") }
}

/// Unwraps an optional or fails with a readable message.
public func expectUnwrap<T>(_ value: T?, _ label: String) throws -> T {
    guard let value else { throw SelfTestFailure("\(label): unexpectedly nil") }
    return value
}

// MARK: - Results

/// Outcome of a single case.
public struct SelfTestOutcome {
    public let area: String
    public let name: String
    public let passed: Bool
    public let milliseconds: Double
    public let failureText: String?

    public var id: String { "\(area)/\(name)" }
}

/// Aggregate outcome of a run.
public struct SelfTestReport {
    public let outcomes: [SelfTestOutcome]
    public let milliseconds: Double

    public var total: Int { outcomes.count }
    public var passedCount: Int { outcomes.filter(\.passed).count }
    public var failedCount: Int { outcomes.filter { !$0.passed }.count }
    public var allPassed: Bool { failedCount == 0 }
    public var failures: [SelfTestOutcome] { outcomes.filter { !$0.passed } }
}

// MARK: - Runner

/// Executes ``SelfTestCase`` values, timing each one and reporting PASS/FAIL per line.
public enum SelfTestRunner {

    /// Filters `cases` by `area` (`"all"` keeps everything), runs them in declaration order and
    /// prints one `PASS|FAIL area/name (12 ms)` line each plus a summary.
    ///
    /// - Parameter emit: Line sink. Defaults to stdout; the harness self-check swaps in a buffer.
    @discardableResult
    public static func run(
        _ cases: [SelfTestCase],
        area: String = "all",
        emit: @escaping (String) -> Void = { line in print(line); fflush(stdout) }
    ) async -> SelfTestReport {

        let wanted = selected(cases, area: area)

        if wanted.isEmpty {
            let known = Set(cases.map(\.area)).sorted().joined(separator: ", ")
            emit("SELFTEST: no cases match area '\(area)'. Known areas: \(known.isEmpty ? "(none)" : known)")
            return SelfTestReport(outcomes: [], milliseconds: 0)
        }

        emit("SELFTEST: running \(wanted.count) case(s) for area '\(area)'")

        let runStart = DispatchTime.now().uptimeNanoseconds
        var outcomes: [SelfTestOutcome] = []
        outcomes.reserveCapacity(wanted.count)

        for testCase in wanted {
            let start = DispatchTime.now().uptimeNanoseconds
            var failureText: String?
            do {
                try await testCase.run()
            } catch let failure as SelfTestFailure {
                failureText = failure.message
            } catch {
                failureText = String(describing: error)
            }
            let ms = elapsedMilliseconds(since: start)

            emit("\(failureText == nil ? "PASS" : "FAIL") \(testCase.id) (\(Int(ms.rounded())) ms)")
            if let failureText {
                for line in failureText.split(separator: "\n", omittingEmptySubsequences: false) {
                    emit("     \(line)")
                }
            }

            outcomes.append(
                SelfTestOutcome(
                    area: testCase.area,
                    name: testCase.name,
                    passed: failureText == nil,
                    milliseconds: ms,
                    failureText: failureText
                )
            )
        }

        let report = SelfTestReport(outcomes: outcomes, milliseconds: elapsedMilliseconds(since: runStart))
        emit(
            "SELFTEST SUMMARY: \(report.passedCount) passed, \(report.failedCount) failed, "
            + "\(report.total) total (\(Int(report.milliseconds.rounded())) ms)"
        )
        for failure in report.failures {
            emit("SELFTEST FAILED: \(failure.id) — \(failure.failureText ?? "unknown")")
        }
        return report
    }

    /// The cases an `--selftest <area>` invocation would run.
    static func selected(_ cases: [SelfTestCase], area: String) -> [SelfTestCase] {
        let key = area.lowercased()
        guard key != "all" else { return cases }
        return cases.filter { $0.area.lowercased() == key }
    }

    private static func elapsedMilliseconds(since start: UInt64) -> Double {
        Double(DispatchTime.now().uptimeNanoseconds &- start) / 1_000_000
    }
}
