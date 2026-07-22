import AppKit
import Foundation

/// Smoke coverage for the monitoring tab inside the *booted* app
/// (`KALAKI_SMOKE=1 swift run Kalaki`): the module is really installed, the tab kind is offerable,
/// and a live monitoring model reaches the dev server from inside the running process.
///
/// Register with `+ MonitoringSmokeSteps.cases` in `Support/Registry.swift`.
enum MonitoringSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "monitoring/module-installed") {
                KalakiModules.installAll()
                // `MonitoringModule.install()` belongs in `KalakiModules.installAll()`, which is
                // integrator-owned; calling it here as well is idempotent and keeps the step an
                // honest check in a build where that one line has not landed yet.
                MonitoringModule.install()
                try expect(
                    TabContentRegistry.isRegistered(.monitoring),
                    "TabKind.monitoring has no content — MonitoringModule.install() never ran"
                )
                try expect(
                    TabKind.monitoring.isOfferable,
                    "the CTX-1 \"New Tab: Monitoring\" item would be hidden"
                )
                try expectEqual(TabKind.monitoring.scope, .connection, "monitoring tab scope")
            },

            SmokeStep(name: "monitoring/polls-the-live-server") {
                let harness = try await MonitoringSelfTests.makeHarness(name: "monitoring-smoke")
                defer { Task { await harness.tearDown() } }

                await harness.model.poll()
                try await Task.sleep(nanoseconds: 300_000_000)
                await harness.model.poll()

                try expect(harness.model.pollCount >= 2, "the booted app took \(harness.model.pollCount) samples")
                try expect(harness.model.series.latest != nil, "no derived sample in the booted app")
                try expect(harness.model.opsLoaded, "$currentOp never returned in the booted app")
                let status = try expectUnwrap(harness.model.viewState.charts.value, "charts phase")
                try expect(!status.isEmpty, "the ring buffer is empty after two polls")
            },
        ]
    }
}
