import Foundation
import MongoKitten

/// Live-server probes shared by the harness self-tests, smoke steps and unit tests.
enum HarnessProbe {

    /// Connects to the seeded standalone dev server and counts `shop.orders`.
    /// Proves both that MongoKitten works from this process and that the seed is present.
    static func countShopOrders() async throws -> Int {
        let db = try await MongoDatabase.connect(to: DevServers.standalone(database: DevServers.Seeded.shop))
        do {
            let count = try await db[DevServers.Seeded.ordersCollection].count()
            await disconnect(db)
            return count
        } catch {
            await disconnect(db)
            throw error
        }
    }

    /// Releases the cluster's NIO resources so short-lived processes exit cleanly.
    static func disconnect(_ db: MongoDatabase) async {
        if let cluster = db.pool as? MongoCluster {
            await cluster.disconnect()
        }
    }
}

/// The harness verifying itself. Every other agent declares an equivalent file for its feature;
/// these exist so `--selftest`, `--snapshot` and smoke mode are proven green on an empty app.
enum HarnessSelfTests {

    static let area = "harness"

    static var cases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "selftest-runner-reports-failure") {
                var lines: [String] = []
                let report = await SelfTestRunner.run(
                    [
                        SelfTestCase(area: "harness-inner", name: "deliberate-pass") {},
                        SelfTestCase(area: "harness-inner", name: "deliberate-failure") {
                            throw SelfTestFailure("this failure is intentional")
                        },
                    ],
                    area: "harness-inner",
                    emit: { lines.append($0) }
                )
                try expectEqual(report.total, 2, "case count")
                try expectEqual(report.passedCount, 1, "passed count")
                try expectEqual(report.failedCount, 1, "failed count")
                try expect(
                    lines.contains { $0.hasPrefix("PASS harness-inner/deliberate-pass (") },
                    "runner did not print a PASS line, got: \(lines)"
                )
                try expect(
                    lines.contains { $0.hasPrefix("FAIL harness-inner/deliberate-failure (") },
                    "runner did not print a FAIL line, got: \(lines)"
                )
                try expect(
                    lines.contains { $0.contains("this failure is intentional") },
                    "runner swallowed the failure message"
                )
            },

            SelfTestCase.mainActor(area: area, name: "snapshot-renderer-produces-pixels") {
                let data = try SnapshotRunner.renderPNG(SnapshotRunner.selfCheckCase)
                try expect(data.count > 1_000, "PNG suspiciously small: \(data.count) bytes")
                let pixels = try SnapshotRunner.inspect(imageData: data)
                try expectEqual(pixels.width, 640, "pixel width at scale 2")
                try expectEqual(pixels.height, 360, "pixel height at scale 2")
                try expect(!pixels.isBlank, "rendered image is blank (\(pixels.distinctColors) colours)")
                try expect(
                    pixels.distinctColors > 8,
                    "expected a rich image, got \(pixels.distinctColors) distinct colours"
                )
            },

            SelfTestCase(area: area, name: "registry-is-consistent") {
                try expect(!Registry.selfTests.isEmpty, "Registry.selfTests is empty")
                try expect(!Registry.snapshots.isEmpty, "Registry.snapshots is empty")
                try expect(!Registry.smokeSteps.isEmpty, "Registry.smokeSteps is empty")

                let selfTestIDs = Registry.selfTests.map(\.id)
                try expectEqual(
                    Set(selfTestIDs).count, selfTestIDs.count,
                    "duplicate self-test ids: \(duplicates(in: selfTestIDs))"
                )
                let snapshotNames = Registry.snapshots.map(\.name)
                try expectEqual(
                    Set(snapshotNames).count, snapshotNames.count,
                    "duplicate snapshot names: \(duplicates(in: snapshotNames))"
                )
                let smokeNames = Registry.smokeSteps.map(\.name)
                try expectEqual(
                    Set(smokeNames).count, smokeNames.count,
                    "duplicate smoke step names: \(duplicates(in: smokeNames))"
                )
            },

            SelfTestCase(area: area, name: "live-mongo-shop-orders-seeded") {
                let count = try await HarnessProbe.countShopOrders()
                try expect(
                    count > DevServers.Seeded.ordersMinimumCount,
                    "shop.orders has \(count) documents, expected more than \(DevServers.Seeded.ordersMinimumCount)"
                )
            },
        ]
    }

    private static func duplicates(in values: [String]) -> [String] {
        var seen = Set<String>()
        var dupes: [String] = []
        for value in values where !seen.insert(value).inserted {
            dupes.append(value)
        }
        return dupes
    }
}

/// Snapshot coverage for the harness itself.
enum HarnessSnapshots {
    static var cases: [SnapshotCase] { [SnapshotRunner.selfCheckCase] }
}

/// Smoke coverage for the harness itself: the app really opened a window, and the live
/// server really answers from inside the booted GUI process.
enum HarnessSmokeSteps {
    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "harness/window-visible") {
                let count = SmokeRunner.visibleWindowCount
                try expect(count >= 1, "expected at least one visible window, found \(count)")
            },
            SmokeStep(name: "harness/live-mongo-reachable") {
                let count = try await HarnessProbe.countShopOrders()
                try expect(
                    count > DevServers.Seeded.ordersMinimumCount,
                    "shop.orders has \(count) documents, expected more than \(DevServers.Seeded.ordersMinimumCount)"
                )
            },
        ]
    }
}
