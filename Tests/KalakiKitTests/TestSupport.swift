import Foundation
import MongoKitten
import XCTest

@testable import KalakiKit

/// Shared helpers for every `Tests/KalakiKitTests/<Area>Tests.swift` file.
///
/// Rules these encode (from ORCHESTRATION §5):
/// - Integration tests hit the **live** dev servers; there are no mocks.
/// - `shop` / `analytics` / `logs` are never mutated structurally — read only.
/// - Mutation tests run in a scratch database named `kalaki_test_<area>` that is dropped after.
enum TestEnv {

    /// Seeded standalone dev server, no target database.
    static let liveURI = DevServers.standalone

    /// Seeded standalone dev server with an explicit target database.
    static func liveURI(database: String) -> String { DevServers.standalone(database: database) }

    /// Scratch database name for an area's mutation tests.
    static func scratchName(_ area: String) -> String { DevServers.scratchDatabase(forTask: area) }

    // MARK: - Heavy suites

    /// Gate for suites whose cost is measured in minutes rather than milliseconds: the resilience
    /// drills start, freeze and `kill -9` a real mongod per test, and the performance budgets page
    /// through the 1.2M-document `shop.orders` and spawn the built binary several times over.
    ///
    /// They are real tests and they must keep passing, but paying for them on every `swift test`
    /// makes the edit → test loop unusable, so they are opt-in:
    ///
    ///     Scripts/test.sh          # fast suites only (the default loop)
    ///     Scripts/test.sh heavy    # resilience + performance
    ///     Scripts/test.sh all      # everything
    ///
    /// Equivalent to `KALAKI_HEAVY_TESTS=1 swift test --filter <Suite>`.
    static func skipUnlessHeavySuitesEnabled(_ suite: String) throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["KALAKI_HEAVY_TESTS"] == "1",
            """
            \(suite) is a heavy suite and is skipped by default. \
            Run it with `KALAKI_HEAVY_TESTS=1 swift test --filter \(suite)` or `Scripts/test.sh heavy`.
            """
        )
    }

    // MARK: - Connections

    /// Opens a connection to `database` on the live dev server, runs `body`, then always
    /// disconnects the cluster so the test process does not leak NIO threads.
    static func withLiveDatabase<T>(
        _ database: String,
        _ body: (MongoDatabase) async throws -> T
    ) async throws -> T {
        let db = try await MongoDatabase.connect(to: liveURI(database: database))
        do {
            let value = try await body(db)
            await HarnessProbe.disconnect(db)
            return value
        } catch {
            await HarnessProbe.disconnect(db)
            throw error
        }
    }

    /// Creates a scratch database (`kalaki_test_<area>`), runs `body` against it, and **always**
    /// drops it afterwards — including when `body` throws.
    ///
    /// MongoDB creates databases lazily, so the scratch DB only materialises once `body` writes
    /// something; the drop is harmless either way.
    static func withScratchDatabase<T>(
        area: String,
        _ body: (MongoDatabase) async throws -> T
    ) async throws -> T {
        let name = scratchName(area)
        let db = try await MongoDatabase.connect(to: DevServers.standalone(database: name))
        do {
            let value = try await body(db)
            try? await db.drop()
            await HarnessProbe.disconnect(db)
            return value
        } catch {
            try? await db.drop()
            await HarnessProbe.disconnect(db)
            throw error
        }
    }

    // MARK: - Filesystem

    /// A unique empty directory under the system temp dir, removed when `body` returns.
    static func withTemporaryDirectory<T>(_ body: (URL) throws -> T) rethrows -> T {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: url) }
        return try body(url)
    }

    // MARK: - Assertions

    /// Fails the test if `expression` does **not** throw.
    static func assertThrows<T>(
        _ expression: () async throws -> T,
        _ message: String = "expected an error",
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            _ = try await expression()
            XCTFail(message, file: file, line: line)
        } catch {
            // expected
        }
    }
}
