import Foundation
import SwiftUI
import XCTest

@testable import KalakiKit

/// T25 — server monitoring (MON-1/2/3 · STATE-1/2/3/4).
///
/// Pure logic first (rate derivation, ring-buffer retention, filtering, formatting, the Kill
/// Operation gate), then the registered self-test suite executed for real against the live dev
/// servers, the smoke steps, and a render of every snapshot case.
@MainActor
final class MonitoringTests: XCTestCase {

    // MARK: - Fixtures

    private func snapshot(
        at seconds: TimeInterval,
        uptime: Double,
        query: Int64 = 0,
        command: Int64 = 0,
        bytesIn: Int64 = 0,
        bytesOut: Int64 = 0,
        connections: Int = 10,
        resident: Int = 400
    ) -> ServerStatusSnapshot {
        ServerStatusSnapshot(
            sampledAt: Date(timeIntervalSince1970: seconds),
            uptimeSeconds: uptime,
            opcountersInsert: 0,
            opcountersQuery: query,
            opcountersUpdate: 0,
            opcountersDelete: 0,
            opcountersGetMore: 0,
            opcountersCommand: command,
            connectionsCurrent: connections,
            connectionsAvailable: 51_186,
            memoryResidentMB: resident,
            memoryVirtualMB: 5_120,
            networkBytesIn: bytesIn,
            networkBytesOut: bytesOut
        )
    }

    private func row(
        opid: Int = 1,
        type: String = "op",
        op: String = "query",
        namespace: String = "shop.orders",
        seconds: Double = 5,
        client: String? = "127.0.0.1:49496",
        appName: String? = "mongosh 2.9.2",
        sampledAt: Date = Date(timeIntervalSince1970: 1_784_000_000)
    ) -> MonitoringOpRow {
        MonitoringOpRow(
            CurrentOperation(
                opid: opid,
                type: type,
                namespace: namespace,
                operation: op,
                runningSeconds: seconds,
                client: client,
                appName: appName
            ),
            sampledAt: sampledAt
        )
    }

    // MARK: - MON-2 rate derivation

    func testRatesAreDerivedFromTheDeltaOfMonotonicCounters() throws {
        let first = snapshot(at: 1_000, uptime: 500, query: 100, command: 200,
                             bytesIn: 10_240, bytesOut: 20_480)
        let second = snapshot(at: 1_002, uptime: 502, query: 140, command: 260,
                              bytesIn: 30_720, bytesOut: 122_880, connections: 12, resident: 412)

        let sample = try XCTUnwrap(MonitoringSample.between(first, second))
        XCTAssertEqual(sample.intervalSeconds, 2, accuracy: 0.001)
        XCTAssertEqual(sample.queriesPerSecond, 20, accuracy: 0.001)
        XCTAssertEqual(sample.commandsPerSecond, 30, accuracy: 0.001)
        XCTAssertEqual(sample.operationsPerSecond, 50, accuracy: 0.001)
        // (30720 - 10240) / 2 / 1024 = 10 KB/s in; (122880 - 20480) / 2 / 1024 = 50 KB/s out.
        XCTAssertEqual(sample.networkInKBPerSecond, 10, accuracy: 0.001)
        XCTAssertEqual(sample.networkOutKBPerSecond, 50, accuracy: 0.001)
        // Gauges pass straight through.
        XCTAssertEqual(sample.connectionsCurrent, 12)
        XCTAssertEqual(sample.memoryResidentMB, 412)
    }

    func testASingleSnapshotCannotProduceARate() {
        let only = snapshot(at: 1_000, uptime: 500, query: 100)
        XCTAssertNil(MonitoringSample.between(only, only), "a zero-length interval is not a rate")
    }

    func testARestartedServerDoesNotProduceASpike() {
        let before = snapshot(at: 1_000, uptime: 90_000, query: 5_000_000)
        let after = snapshot(at: 1_002, uptime: 3, query: 12)
        XCTAssertNil(
            MonitoringSample.between(before, after),
            "counters going backwards means a restart, not five million ops per second"
        )
    }

    // MARK: - MON-2 ring buffer

    func testRingBufferKeepsFiveMinutesAndDropsTheRest() {
        var series = MonitoringSeries()
        let start = Date(timeIntervalSince1970: 1_784_000_000)
        for index in 0..<500 {
            series.append(
                MonitoringSample(
                    sampledAt: start.addingTimeInterval(Double(index) * 2),
                    intervalSeconds: 2,
                    operationsPerSecond: Double(index),
                    insertsPerSecond: 0, queriesPerSecond: 0, updatesPerSecond: 0,
                    deletesPerSecond: 0, getMoresPerSecond: 0, commandsPerSecond: 0,
                    connectionsCurrent: 1, connectionsAvailable: 1,
                    memoryResidentMB: 1, memoryVirtualMB: 1,
                    networkInKBPerSecond: 0, networkOutKBPerSecond: 0
                )
            )
        }
        XCTAssertLessThanOrEqual(series.count, MonitoringSeries.capacity)
        XCTAssertLessThanOrEqual(series.windowSeconds, MonitoringSeries.retentionSeconds)
        XCTAssertEqual(series.latest?.operationsPerSecond, 499)
        XCTAssertEqual(
            series.values(MonitoringMetric.operations.lines[0]).count,
            series.count,
            "every retained sample must plot exactly one point"
        )
    }

    // MARK: - MON-3 rows

    func testOperationRowsDeriveTheirChipOriginAndSummary() {
        let query = row()
        XCTAssertEqual(query.typeChip, "QUERY")
        XCTAssertTrue(query.isActive)
        XCTAssertEqual(query.origin, "mongosh 2.9.2 · 127.0.0.1:49496")
        XCTAssertEqual(query.summary, "query shop.orders")
        XCTAssertTrue(query.detail(now: query.sampledAt).contains("opid 1"))

        let idle = row(opid: 2, type: "idleSession", op: "none", namespace: "", appName: nil)
        XCTAssertEqual(idle.typeChip, "IDLE")
        XCTAssertFalse(idle.isActive)
        XCTAssertEqual(idle.origin, "127.0.0.1:49496")
        XCTAssertEqual(idle.summary, "idleSession")

        let anonymous = row(opid: 3, client: nil, appName: nil)
        XCTAssertEqual(anonymous.origin, "server thread")
    }

    func testRunningSecondsTickPastTheLastPoll() {
        let sampledAt = Date(timeIntervalSince1970: 1_784_000_000)
        let operation = row(seconds: 12, sampledAt: sampledAt)
        XCTAssertEqual(operation.liveSeconds(now: sampledAt), 12, accuracy: 0.001)
        XCTAssertEqual(
            operation.liveSeconds(now: sampledAt.addingTimeInterval(3)), 15, accuracy: 0.001,
            "the seconds column must keep moving between 2 s polls"
        )
    }

    func testFilterMatchesNamespaceOperationTypeOriginAndOpid() {
        let operation = row(opid: 141_142)
        XCTAssertTrue(operation.matches(filter: ""))
        XCTAssertTrue(operation.matches(filter: "shop.ord"))
        XCTAssertTrue(operation.matches(filter: "QUERY"))
        XCTAssertTrue(operation.matches(filter: "mongosh"))
        XCTAssertTrue(operation.matches(filter: "141142"))
        XCTAssertFalse(operation.matches(filter: "analytics"))
    }

    // MARK: - Formatting

    func testUptimeAndRunningTimeAreHumanised() {
        XCTAssertEqual(MonitoringFormat.uptime(372_045), "4 d 7 h 20 m")
        XCTAssertEqual(MonitoringFormat.uptime(6_402), "1 h 46 m")
        XCTAssertEqual(MonitoringFormat.uptime(125), "2 m 05 s")
        XCTAssertEqual(MonitoringFormat.uptime(9), "9 s")

        XCTAssertEqual(MonitoringFormat.runningTime(12.44), "12.4 s")
        XCTAssertEqual(MonitoringFormat.runningTime(128), "2 m 08 s")
        XCTAssertEqual(MonitoringFormat.rate(1_284.4), "1,284")
        XCTAssertEqual(MonitoringFormat.rate(12.44), "12.4")
        XCTAssertEqual(MonitoringFormat.rate(0.4), "0.40")
    }

    // MARK: - The 2 s floor (PRD §4)

    func testPollIntervalCanNeverGoBelowTwoSeconds() async throws {
        let harness = try await MonitoringSelfTests.makeHarness(name: "monitoring-unit-interval")
        defer { Task { await harness.tearDown() } }
        XCTAssertEqual(harness.model.pollInterval, 2, accuracy: 0.001)

        let fast = MonitoringModel(
            session: harness.session,
            profile: MonitoringSelfTests.profile(name: "fast", uri: DevServers.standalone),
            pollInterval: 0.05
        )
        XCTAssertEqual(fast.pollInterval, MonitoringPolling.minimumInterval, accuracy: 0.001)
    }

    // MARK: - STATE-4 / CONN-8 gates

    func testKillIsBlockedOnReadOnlyProfilesAndOnNonOperations() async throws {
        let readOnly = try await MonitoringSelfTests.makeHarness(
            name: "monitoring-unit-readonly",
            readOnly: true
        )
        defer { Task { await readOnly.tearDown() } }
        let blocked = try XCTUnwrap(readOnly.model.killBlockedReason(row()))
        XCTAssertTrue(blocked.lowercased().contains("read-only"))

        let writable = try await MonitoringSelfTests.makeHarness(name: "monitoring-unit-writable")
        defer { Task { await writable.tearDown() } }
        XCTAssertNil(writable.model.killBlockedReason(row()))
        let idle = row(opid: 9, type: "idleSession", op: "none")
        XCTAssertNotNil(
            writable.model.killBlockedReason(idle),
            "an idle session is not a killable operation"
        )
    }

    // MARK: - STATE-3 copy

    func testPermissionPanelsNameTheRoleTheyNeed() {
        XCTAssertTrue(MonitoringPermissionPanel.Kind.charts.title.contains("clusterMonitor"))
        XCTAssertTrue(MonitoringPermissionPanel.Kind.charts.message.contains("serverStatus"))
        XCTAssertTrue(MonitoringPermissionPanel.Kind.currentOperations.message.contains("$currentOp"))
        XCTAssertTrue(MonitoringPermissionPanel.Kind.currentOperations.message.contains("inprog"))
        XCTAssertTrue(MonitoringPermissionPanel.Kind.charts.grantCommand.contains("grantRolesToUser"))
    }

    // MARK: - Tab wiring

    func testInstallingTheModuleMakesTheMonitoringTabOfferable() {
        MonitoringModule.install()
        XCTAssertTrue(TabContentRegistry.isRegistered(.monitoring))
        XCTAssertTrue(TabKind.monitoring.isOfferable)
        XCTAssertEqual(TabKind.monitoring.scope, .connection)
        XCTAssertEqual(TabKind.monitoring.menuTitle, "New Tab: Monitoring")
    }

    // MARK: - The registered self-test suite, run for real

    func testMonitoringSelfTestsPassAgainstTheLiveServers() async throws {
        // Duplicates `swift run Kalaki --selftest monitoring`. These cases wait on real polling
        // intervals (MON-1 forbids polling faster than 2 s) and on a deliberately slow operation
        // being killed, so the suite cannot be made fast without making it fake. Opt-in.
        try TestEnv.skipUnlessHeavySuitesEnabled("Monitoring self-test suite")
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            MonitoringSelfTests.cases,
            area: MonitoringSelfTests.area,
            emit: { lines.append($0) }
        )
        for line in lines { print(line) }
        XCTAssertEqual(report.total, MonitoringSelfTests.cases.count)
        XCTAssertTrue(report.allPassed, lines.joined(separator: "\n"))
    }

    // MARK: - Smoke steps

    func testMonitoringSmokeStepsPass() async throws {
        for step in MonitoringSmokeSteps.cases {
            try await step.run()
        }
        XCTAssertTrue(TabContentRegistry.isRegistered(.monitoring))
    }

    // MARK: - Snapshots

    func testEverySnapshotCaseRendersRealPixels() throws {
        XCTAssertEqual(
            Set(MonitoringSnapshots.cases.map(\.name)).count,
            MonitoringSnapshots.cases.count,
            "snapshot names must be unique"
        )
        let directory = KalakiVersions.sourceRoot
            .appendingPathComponent(".artifacts/snapshots", isDirectory: true)
        for snapshot in MonitoringSnapshots.cases {
            let data = try SnapshotRunner.renderPNG(snapshot)
            let pixels = try SnapshotRunner.inspect(imageData: data)
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name) rendered blank")
            XCTAssertGreaterThan(pixels.distinctColors, 16, "\(snapshot.name) looks empty")
            XCTAssertEqual(pixels.width, Int(snapshot.size.width * SnapshotRunner.defaultScale))
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? data.write(
                to: directory.appendingPathComponent(snapshot.name).appendingPathExtension("png")
            )
        }
    }
}
