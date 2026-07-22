import AppKit
import Foundation
import SwiftUI

/// The one public entry point of KalakiKit. `Sources/Kalaki/main.swift` forwards argv here and
/// does nothing else, so every mode of the binary is library code and therefore testable.
///
/// Modes:
/// ```
/// Kalaki                        launch the SwiftUI app
/// Kalaki --selftest [area|all]  headless self-test run, exit 1 on any failure
/// Kalaki --snapshot <dir>       render every registered SnapshotCase to <dir>/<name>.png
/// Kalaki --idle-footprint       connect once, idle, print IDLE_FOOTPRINT_MB <n> (PRD §4)
/// Kalaki --version | --help
/// KALAKI_SMOKE=1 Kalaki          boot the real app, run smoke steps, print SMOKE OK, exit
/// ```
public enum KalakiLauncher {

    /// Marketing version reported by `--version`.
    public static let version = "0.1.0"

    /// Ceiling for headless modes, so an unattended CI-style run can never wedge.
    static let headlessWatchdogSeconds: TimeInterval = 600

    /// Default output directory for `--snapshot` when none is given.
    static let defaultSnapshotDirectory = ".artifacts/snapshots"

    /// Environment override for every watchdog deadline, in seconds. Lets a CI runner tighten
    /// the cap (and lets the harness prove the watchdog really fires).
    static let watchdogOverrideKey = "KALAKI_WATCHDOG_SECONDS"

    /// Resolves a watchdog deadline, honouring ``watchdogOverrideKey`` when it parses to a
    /// non-negative number.
    static func watchdogSeconds(
        default fallback: TimeInterval,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> TimeInterval {
        guard let raw = environment[watchdogOverrideKey],
              let seconds = TimeInterval(raw),
              seconds >= 0 else { return fallback }
        return seconds
    }

    // MARK: - Entry

    /// Dispatches on argv. `arguments` is the full `CommandLine.arguments`, program name included.
    /// Every branch either terminates the process or hands control to the AppKit run loop, so
    /// this function does not meaningfully return.
    @MainActor
    public static func run(arguments: [String]) async {
        let mode = parse(
            Array(arguments.dropFirst()),
            environment: ProcessInfo.processInfo.environment
        )

        switch mode {
        case .app(let smoke):
            launchApp(smoke: smoke)

        case .selfTest(let area):
            await runSelfTests(area: area)

        case .snapshot(let directory):
            await renderSnapshots(directory: directory)

        case .idleFootprint:
            await reportIdleFootprint()

        case .version:
            print("Kalaki \(version)")
            exit(0)

        case .help:
            print(helpText())
            exit(0)

        case .usageError(let message):
            FileHandle.standardError.write(Data("Kalaki: \(message)\n".utf8))
            print(helpText())
            exit(2)
        }
    }

    // MARK: - Argument parsing

    /// What an invocation resolved to. Pure data so parsing is unit-testable.
    enum Mode: Equatable {
        case app(smoke: Bool)
        case selfTest(area: String)
        case snapshot(directory: String)
        case idleFootprint
        case version
        case help
        case usageError(String)
    }

    /// Parses arguments *without* the program name.
    static func parse(_ arguments: [String], environment: [String: String]) -> Mode {
        guard let first = arguments.first else {
            return .app(smoke: environment["KALAKI_SMOKE"] == "1")
        }
        let rest = Array(arguments.dropFirst())

        switch first {
        case "--selftest":
            if rest.count > 1 { return .usageError("--selftest takes at most one area, got \(rest.count)") }
            return .selfTest(area: rest.first ?? "all")

        case "--snapshot":
            if rest.count > 1 { return .usageError("--snapshot takes at most one directory, got \(rest.count)") }
            return .snapshot(directory: rest.first ?? defaultSnapshotDirectory)

        case "--idle-footprint":
            if !rest.isEmpty { return .usageError("--idle-footprint takes no arguments, got \(rest.count)") }
            return .idleFootprint

        case "--version", "-v":
            return .version

        case "--help", "-h":
            return .help

        default:
            return .usageError("unknown argument '\(first)'")
        }
    }

    // MARK: - Modes

    /// Boots the real SwiftUI app. In smoke mode, arms a watchdog and queues the smoke steps to
    /// run once the run loop is up and a window is on screen.
    @MainActor
    private static func launchApp(smoke: Bool) -> Never {
        if smoke {
            SmokeRunner.armWatchdog(
                seconds: watchdogSeconds(default: SmokeRunner.watchdogSeconds)
            )
            // Queued rather than started now: it must not run until NSApp is pumping.
            DispatchQueue.main.async {
                Task { @MainActor in
                    await SmokeRunner.runAndExit(steps: Registry.smokeSteps)
                }
            }
        }
        KalakiApp.main()
        // App.main() hands control to AppKit and does not come back; belt and braces.
        exit(0)
    }

    @MainActor
    private static func runSelfTests(area: String) async -> Never {
        Watchdog.arm(
            seconds: watchdogSeconds(default: headlessWatchdogSeconds),
            message: "SELFTEST FAILED: timed out"
        )
        SnapshotRunner.prepareHeadlessAppKit()
        KalakiModules.installAll()

        let report = await SelfTestRunner.run(Registry.selfTests, area: area)
        exit(report.total > 0 && report.allPassed ? 0 : 1)
    }

    @MainActor
    private static func renderSnapshots(directory: String) async -> Never {
        Watchdog.arm(
            seconds: watchdogSeconds(default: headlessWatchdogSeconds),
            message: "SNAPSHOT FAILED: timed out"
        )
        SnapshotRunner.prepareHeadlessAppKit()
        KalakiModules.installAll()

        let url = URL(fileURLWithPath: directory, isDirectory: true)
        let result = SnapshotRunner.writeAll(Registry.snapshots, to: url)

        print(
            "SNAPSHOT SUMMARY: \(result.written.count) written, \(result.failures.count) failed "
            + "→ \(url.standardizedFileURL.path)"
        )
        fflush(stdout)
        exit(result.failures.isEmpty ? 0 : 1)
    }

    /// Reports this process's resident footprint after doing the work a freshly connected
    /// workspace does, then idling — the state PRD §4 budgets at < 150 MB.
    ///
    /// This exists as a *mode of the app* rather than a test helper on purpose. Measuring
    /// `phys_footprint` from inside the XCTest host measures the host: every suite that ran
    /// earlier in that process is still counted, so the number is whatever the test order
    /// happened to leave behind (it read 8 MB alone and 189 MB after 70 other tests). A budget
    /// on the shipped app has to be read from a process that only ever ran the shipped app.
    @MainActor
    private static func reportIdleFootprint() async -> Never {
        Watchdog.arm(
            seconds: watchdogSeconds(default: headlessWatchdogSeconds),
            message: "IDLE FOOTPRINT FAILED: timed out"
        )
        SnapshotRunner.prepareHeadlessAppKit()
        KalakiModules.installAll()

        var profile = ConnectionProfile(
            name: "idle-footprint",
            environment: .dev,
            uriString: DevServers.standalone(database: DevServers.Seeded.shop)
        )
        profile.advanced.connectTimeoutMS = 8_000
        profile.advanced.socketTimeoutMS = 60_000

        let session = MongoSession(profile: profile, secret: nil)
        do {
            try await session.connect()
            _ = try await session.listDatabases()
            _ = try await session.listCollections(db: DevServers.Seeded.shop)
        } catch {
            FileHandle.standardError.write(
                Data("IDLE FOOTPRINT FAILED: \(error.localizedDescription)\n".utf8)
            )
            exit(1)
        }

        // Idle: nothing in flight, caches warm.
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let megabytes = Double(physFootprintBytes()) / 1_048_576
        await session.disconnect()

        print(String(format: "IDLE_FOOTPRINT_MB %.2f", megabytes))
        fflush(stdout)
        exit(0)
    }

    /// `phys_footprint` from `TASK_VM_INFO` — the number Activity Monitor shows as "Memory".
    private static func physFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { rebound in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), rebound, &count)
            }
        }
        return status == KERN_SUCCESS ? info.phys_footprint : 0
    }

    // MARK: - Help

    static func helpText() -> String {
        let areas = Registry.knownAreas
        return """
        Kalaki \(version) — native macOS MongoDB explorer.

        USAGE
          Kalaki                          Launch the app.
          Kalaki --selftest [area|all]    Run registered self-tests headlessly against the live
                                         dev servers. Prints PASS/FAIL per case; exits 1 if any
                                         case failed or the area matched nothing.
          Kalaki --snapshot [dir]         Render every registered snapshot case to
                                         <dir>/<name>.png (default \(defaultSnapshotDirectory)).
          Kalaki --version                Print the version.
          Kalaki --help                   Print this help.

        ENVIRONMENT
          KALAKI_SMOKE=1                  With no arguments: boot the real app windows, run the
                                         registered smoke steps against the live server, print
                                         SMOKE OK and exit 0 (or SMOKE FAIL: <reason>, exit 1).
                                         Hard capped at \(Int(SmokeRunner.watchdogSeconds)) s.
          \(watchdogOverrideKey)=<n>   Override every watchdog deadline, in seconds.

        SELF-TEST AREAS
          all, \(areas.joined(separator: ", "))
        """
    }
}
