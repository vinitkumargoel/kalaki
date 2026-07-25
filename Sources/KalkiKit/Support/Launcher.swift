import AppKit
import Foundation
import SwiftUI

/// The one public entry point of KalkiKit. `Sources/Kalki/main.swift` forwards argv here and
/// does nothing else, so every mode of the binary is library code and therefore testable.
///
/// Modes:
/// ```
/// Kalki                        launch the SwiftUI app
/// Kalki --selftest [area|all]  headless self-test run, exit 1 on any failure
/// Kalki --snapshot <dir>       render every registered SnapshotCase to <dir>/<name>.png
/// Kalki --idle-footprint       connect once, idle, print IDLE_FOOTPRINT_MB <n> (PRD §4)
/// Kalki --write-iconset <dir>  render the app icon as an .iconset for `iconutil` (bundle.sh)
/// Kalki --version | --help
/// KALKI_SMOKE=1 Kalki          boot the real app, run smoke steps, print SMOKE OK, exit
/// ```
public enum KalkiLauncher {

    /// Marketing version reported by `--version`.
    public static let version = "0.1.0"

    /// Ceiling for headless modes, so an unattended CI-style run can never wedge.
    static let headlessWatchdogSeconds: TimeInterval = 600

    /// Default output directory for `--snapshot` when none is given.
    static let defaultSnapshotDirectory = ".artifacts/snapshots"

    /// Environment override for every watchdog deadline, in seconds. Lets a CI runner tighten
    /// the cap (and lets the harness prove the watchdog really fires).
    static let watchdogOverrideKey = "KALKI_WATCHDOG_SECONDS"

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
            runHeadless { await runSelfTests(area: area) }

        case .snapshot(let directory):
            runHeadless { await renderSnapshots(directory: directory) }

        case .idleFootprint:
            runHeadless { await reportIdleFootprint() }

        case .writeIconset(let directory):
            writeIconset(directory: directory)

        case .version:
            print("Kalki \(version)")
            exit(0)

        case .help:
            print(helpText())
            exit(0)

        case .usageError(let message):
            FileHandle.standardError.write(Data("Kalki: \(message)\n".utf8))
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
        case writeIconset(directory: String)
        case version
        case help
        case usageError(String)
    }

    /// Parses arguments *without* the program name.
    static func parse(_ arguments: [String], environment: [String: String]) -> Mode {
        guard let first = arguments.first else {
            return .app(smoke: environment["KALKI_SMOKE"] == "1")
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

        case "--write-iconset":
            guard rest.count == 1 else {
                return .usageError("--write-iconset takes exactly one directory, got \(rest.count)")
            }
            return .writeIconset(directory: rest[0])

        case "--version", "-v":
            return .version

        case "--help", "-h":
            return .help

        default:
            return .usageError("unknown argument '\(first)'")
        }
    }

    // MARK: - Modes

    /// Runs a headless mode without letting Swift's async `main` decide the program is over.
    ///
    /// `swift_task_asyncMainDrainQueue` calls `exit(0)` once the top-level task suspends and the
    /// main queue drains. A long headless run suspends off the main actor constantly — every
    /// self-test case that awaits the server does — so eventually the queue is momentarily empty
    /// while cases are still running and the process vanishes with a *success* status and no
    /// summary. That is how `--selftest all` came to report ~397 of 461 cases and exit 0, losing
    /// the verdict entirely. Confirmed by breaking on `exit`:
    /// `_swift_exit ← swift_task_asyncMainDrainQueue ← Kalki_main`.
    ///
    /// The work therefore moves off the top-level task and the main thread parks on the run loop.
    /// `RunLoop.main.run()` rather than `dispatchMain()`: the main queue has to keep draining
    /// *and* CFRunLoop has to keep turning, because `ImageRenderer` and the rest of headless
    /// AppKit are driven by the run loop. `dispatchMain()` supplies only the first and stalls the
    /// first snapshot case. Every mode still ends in its own `exit()`, so that stays the only way
    /// out and the verdict is still the process's exit code.
    @MainActor
    private static func runHeadless(_ body: @escaping @MainActor () async -> Never) -> Never {
        Task { @MainActor in await body() }
        RunLoop.main.run()
        // `RunLoop.main.run()` only returns if every input source is gone, which cannot happen
        // before a mode calls `exit()`. Never silently fall out of a harness with status 0.
        FileHandle.standardError.write(Data("Kalki: headless run loop ended unexpectedly\n".utf8))
        exit(70)
    }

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
        KalkiApp.main()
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
        KalkiModules.installAll()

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
        KalkiModules.installAll()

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
        KalkiModules.installAll()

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

    /// Renders the app icon into an `.iconset` directory for `iconutil`.
    ///
    /// This is a mode of the binary rather than a helper script so that `Scripts/bundle.sh` and the
    /// running app draw the *same* icon. They used to be two implementations, and the copy in
    /// bundle.sh was never updated when the mark changed — every `.app` shipped a stale glyph while
    /// the Dock showed the current one, and nothing caught it because neither had a test.
    @MainActor
    private static func writeIconset(directory: String) -> Never {
        SnapshotRunner.prepareHeadlessAppKit()
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        do {
            try AppIcon.writeIconset(to: url)
        } catch {
            FileHandle.standardError.write(
                Data("Kalki --write-iconset: \(error.localizedDescription)\n".utf8)
            )
            exit(1)
        }
        print("ICONSET WRITTEN: \(AppIcon.iconsetVariants.count) files → \(url.standardizedFileURL.path)")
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
        Kalki \(version) — native macOS MongoDB explorer.

        USAGE
          Kalki                          Launch the app.
          Kalki --selftest [area|all]    Run registered self-tests headlessly against the live
                                         dev servers. Prints PASS/FAIL per case; exits 1 if any
                                         case failed or the area matched nothing.
          Kalki --snapshot [dir]         Render every registered snapshot case to
                                         <dir>/<name>.png (default \(defaultSnapshotDirectory)).
          Kalki --write-iconset <dir>    Render the app icon into <dir> as a macOS .iconset,
                                         ready for `iconutil --convert icns`. Used by
                                         Scripts/bundle.sh.
          Kalki --version                Print the version.
          Kalki --help                   Print this help.

        ENVIRONMENT
          KALKI_SMOKE=1                  With no arguments: boot the real app windows, run the
                                         registered smoke steps against the live server, print
                                         SMOKE OK and exit 0 (or SMOKE FAIL: <reason>, exit 1).
                                         Hard capped at \(Int(SmokeRunner.watchdogSeconds)) s.
          \(watchdogOverrideKey)=<n>   Override every watchdog deadline, in seconds.

        SELF-TEST AREAS
          all, \(areas.joined(separator: ", "))
        """
    }
}
