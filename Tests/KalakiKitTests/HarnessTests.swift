import Foundation
import MongoKitten
import SwiftUI
import XCTest

@testable import KalakiKit

/// Tests for the verification harness itself. If these go red, no other task's evidence
/// can be trusted.
final class HarnessTests: XCTestCase {

    // MARK: - Self-test runner

    func testSelfTestRunnerReportsDeliberateFailureAsFAIL() async throws {
        var lines: [String] = []

        let report = await SelfTestRunner.run(
            [
                SelfTestCase(area: "unit", name: "passes") {},
                SelfTestCase(area: "unit", name: "throws-on-purpose") {
                    throw SelfTestFailure("boom, on purpose")
                },
                SelfTestCase(area: "unit", name: "failed-expectation") {
                    try expectEqual(2 + 2, 5, "arithmetic")
                },
            ],
            area: "unit",
            emit: { lines.append($0) }
        )

        XCTAssertEqual(report.total, 3)
        XCTAssertEqual(report.passedCount, 1)
        XCTAssertEqual(report.failedCount, 2)
        XCTAssertFalse(report.allPassed)

        XCTAssertTrue(
            lines.contains { $0.hasPrefix("PASS unit/passes (") },
            "missing PASS line in: \(lines)"
        )
        XCTAssertTrue(
            lines.contains { $0.hasPrefix("FAIL unit/throws-on-purpose (") },
            "missing FAIL line in: \(lines)"
        )
        XCTAssertTrue(
            lines.contains { $0.contains("boom, on purpose") },
            "failure message was swallowed: \(lines)"
        )
        XCTAssertTrue(
            lines.contains { $0.contains("arithmetic: expected 5, got 4") },
            "expectEqual message was not reported: \(lines)"
        )
        XCTAssertTrue(
            lines.contains { $0 == "SELFTEST SUMMARY: 1 passed, 2 failed, 3 total (\(Int(report.milliseconds.rounded())) ms)" },
            "missing summary line in: \(lines)"
        )
    }

    func testSelfTestRunnerFiltersByArea() async {
        let cases = [
            SelfTestCase(area: "alpha", name: "one") {},
            SelfTestCase(area: "beta", name: "two") {},
        ]
        XCTAssertEqual(SelfTestRunner.selected(cases, area: "all").count, 2)
        XCTAssertEqual(SelfTestRunner.selected(cases, area: "beta").map(\.id), ["beta/two"])
        XCTAssertEqual(SelfTestRunner.selected(cases, area: "nope").count, 0)

        var lines: [String] = []
        let report = await SelfTestRunner.run(cases, area: "nope", emit: { lines.append($0) })
        XCTAssertEqual(report.total, 0)
        XCTAssertTrue(lines.contains { $0.contains("no cases match area 'nope'") }, "\(lines)")
    }

    // MARK: - Snapshot renderer

    @MainActor
    func testSnapshotRendererProducesNonBlankPNG() throws {
        let snapshot = SnapshotCase(name: "unit-nonblank", size: CGSize(width: 240, height: 120)) {
            HarnessSelfCheckView()
        }

        try TestEnv.withTemporaryDirectory { directory in
            let url = try SnapshotRunner.write(snapshot, to: directory)

            XCTAssertEqual(url.lastPathComponent, "unit-nonblank.png")
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))

            let data = try Data(contentsOf: url)
            XCTAssertGreaterThan(data.count, 1_000, "PNG is suspiciously small")

            // PNG magic number — proves the encoder actually wrote a PNG.
            XCTAssertEqual(Array(data.prefix(8)), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

            // Assert on pixels, not file existence.
            let pixels = try SnapshotRunner.inspect(imageData: data)
            XCTAssertEqual(pixels.width, 480, "scale 2 should double the point width")
            XCTAssertEqual(pixels.height, 240, "scale 2 should double the point height")
            XCTAssertFalse(pixels.isBlank, "rendered image is blank: \(pixels)")
            XCTAssertGreaterThan(
                pixels.distinctColors, 16,
                "expected a gradient with many colours, got \(pixels.distinctColors)"
            )
            XCTAssertGreaterThan(pixels.opaqueFraction, 0.9, "expected an opaque render")
        }
    }

    @MainActor
    func testSnapshotInspectorRecognisesABlankImage() throws {
        let blank = SnapshotCase(name: "unit-blank", size: CGSize(width: 60, height: 60)) {
            Color.clear
        }
        let data = try SnapshotRunner.renderPNG(blank)
        let pixels = try SnapshotRunner.inspect(imageData: data)
        XCTAssertTrue(pixels.isBlank, "a fully transparent render should read as blank: \(pixels)")
    }

    @MainActor
    func testWriteAllRendersEveryRegisteredSnapshot() throws {
        // Duplicates `swift run Kalaki --snapshot`, which the release gate runs: rendering every
        // registered snapshot through ImageRenderer costs ~12 s. The cheap harness tests above
        // still prove the renderer produces non-blank output on every run.
        try TestEnv.skipUnlessHeavySuitesEnabled("full snapshot render")
        try TestEnv.withTemporaryDirectory { directory in
            let result = SnapshotRunner.writeAll(Registry.snapshots, to: directory, emit: { _ in })
            XCTAssertTrue(result.failures.isEmpty, "snapshot failures: \(result.failures)")
            XCTAssertEqual(result.written.count, Registry.snapshots.count)
            for url in result.written {
                let pixels = try SnapshotRunner.inspect(imageData: try Data(contentsOf: url))
                XCTAssertFalse(pixels.isBlank, "\(url.lastPathComponent) rendered blank")
            }
        }
    }

    // MARK: - Live MongoDB

    func testMongoKittenCanCountShopOrdersOnTheLiveServer() async throws {
        let count = try await HarnessProbe.countShopOrders()
        XCTAssertGreaterThan(
            count, 1_000_000,
            "shop.orders has \(count) documents — the seeded dev server at \(DevServers.standalone) "
            + "is not reachable or not seeded"
        )
    }

    func testScratchDatabaseHelperCreatesAndDropsCleanly() async throws {
        let name = TestEnv.scratchName("harness")
        XCTAssertEqual(name, "kalaki_test_harness")

        let inserted = try await TestEnv.withScratchDatabase(area: "harness") { db -> Int in
            _ = try await db["probe"].insert(["_id": "harness-row", "ok": true])
            return try await db["probe"].count()
        }
        XCTAssertEqual(inserted, 1)

        // After the helper returns, the scratch database must be gone.
        let db = try await MongoDatabase.connect(to: DevServers.standalone(database: "admin"))
        let names = try await db.pool.listDatabases().map(\.name)
        await HarnessProbe.disconnect(db)
        XCTAssertFalse(names.contains(name), "scratch database \(name) was not dropped; saw \(names)")
    }

    // MARK: - Launcher argument parsing

    func testLauncherParsesEveryMode() {
        XCTAssertEqual(KalakiLauncher.parse([], environment: [:]), .app(smoke: false))
        XCTAssertEqual(KalakiLauncher.parse([], environment: ["KALAKI_SMOKE": "1"]), .app(smoke: true))
        XCTAssertEqual(KalakiLauncher.parse([], environment: ["KALAKI_SMOKE": "0"]), .app(smoke: false))
        XCTAssertEqual(KalakiLauncher.parse(["--selftest"], environment: [:]), .selfTest(area: "all"))
        XCTAssertEqual(KalakiLauncher.parse(["--selftest", "harness"], environment: [:]), .selfTest(area: "harness"))
        XCTAssertEqual(
            KalakiLauncher.parse(["--snapshot", "out"], environment: [:]),
            .snapshot(directory: "out")
        )
        XCTAssertEqual(
            KalakiLauncher.parse(["--snapshot"], environment: [:]),
            .snapshot(directory: KalakiLauncher.defaultSnapshotDirectory)
        )
        XCTAssertEqual(KalakiLauncher.parse(["--version"], environment: [:]), .version)
        XCTAssertEqual(KalakiLauncher.parse(["-h"], environment: [:]), .help)

        guard case .usageError = KalakiLauncher.parse(["--wat"], environment: [:]) else {
            return XCTFail("unknown flags must be a usage error")
        }
        guard case .usageError = KalakiLauncher.parse(["--selftest", "a", "b"], environment: [:]) else {
            return XCTFail("extra selftest arguments must be a usage error")
        }
    }

    func testWatchdogDeadlineHonoursTheEnvironmentOverride() {
        XCTAssertEqual(KalakiLauncher.watchdogSeconds(default: 600, environment: [:]), 600)
        XCTAssertEqual(
            KalakiLauncher.watchdogSeconds(default: 600, environment: ["KALAKI_WATCHDOG_SECONDS": "5"]),
            5
        )
        XCTAssertEqual(
            KalakiLauncher.watchdogSeconds(default: 600, environment: ["KALAKI_WATCHDOG_SECONDS": "0"]),
            0
        )
        // Garbage and negative values fall back rather than disabling the cap.
        XCTAssertEqual(
            KalakiLauncher.watchdogSeconds(default: 600, environment: ["KALAKI_WATCHDOG_SECONDS": "soon"]),
            600
        )
        XCTAssertEqual(
            KalakiLauncher.watchdogSeconds(default: 600, environment: ["KALAKI_WATCHDOG_SECONDS": "-3"]),
            600
        )
    }

    func testHelpTextListsRegisteredAreas() {
        let help = KalakiLauncher.helpText()
        XCTAssertTrue(help.contains("--selftest"))
        XCTAssertTrue(help.contains("KALAKI_SMOKE=1"))
        for area in Registry.knownAreas {
            XCTAssertTrue(help.contains(area), "help does not mention self-test area '\(area)'")
        }
    }

    // MARK: - Registry

    func testRegistryIsPopulatedAndUnique() {
        XCTAssertFalse(Registry.selfTests.isEmpty)
        XCTAssertFalse(Registry.snapshots.isEmpty)
        XCTAssertFalse(Registry.smokeSteps.isEmpty)

        let selfTestIDs = Registry.selfTests.map(\.id)
        XCTAssertEqual(Set(selfTestIDs).count, selfTestIDs.count, "duplicate self-test ids: \(selfTestIDs)")

        let snapshotNames = Registry.snapshots.map(\.name)
        XCTAssertEqual(Set(snapshotNames).count, snapshotNames.count, "duplicate snapshot names: \(snapshotNames)")

        let smokeNames = Registry.smokeSteps.map(\.name)
        XCTAssertEqual(Set(smokeNames).count, smokeNames.count, "duplicate smoke names: \(smokeNames)")

        XCTAssertTrue(Registry.knownAreas.contains("harness"))
    }

    /// The harness's own self-test list must pass when driven from unit tests too — this is the
    /// same list `swift run Kalaki --selftest harness` executes.
    func testHarnessSelfTestsAllPass() async {
        var lines: [String] = []
        let report = await SelfTestRunner.run(HarnessSelfTests.cases, area: "harness", emit: { lines.append($0) })
        XCTAssertTrue(report.allPassed, "harness self-tests failed:\n" + lines.joined(separator: "\n"))
        XCTAssertGreaterThanOrEqual(report.total, 4)
    }
}
