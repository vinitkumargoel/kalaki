import AppKit
import Foundation

// MARK: - Step

/// One check run against the *real, booted* app in smoke mode (`KALAKI_SMOKE=1 swift run Kalaki`).
///
/// Steps run on the main actor after the window group has appeared, so they may reach into
/// live view models and inspect `NSApp.windows`. Throwing fails the whole smoke run.
public struct SmokeStep {

    /// Short identifier, e.g. `workspace/window-visible`.
    public let name: String

    /// The check. Throwing (or an unmet `expect`) fails the run.
    public let run: @MainActor () async throws -> Void

    public init(name: String, run: @escaping @MainActor () async throws -> Void) {
        self.name = name
        self.run = run
    }
}

// MARK: - Watchdog

/// A dead-man's switch on a plain background thread.
///
/// Deliberately not a `Task`: an AppKit main thread wedged inside a modal run loop would starve
/// the cooperative pool, and the whole point is that an unattended run can never hang forever.
enum Watchdog {

    /// Kills the process with exit code 1 after `seconds`, printing `message`. Not cancellable.
    static func arm(seconds: TimeInterval, message: String) {
        let thread = Thread {
            Thread.sleep(forTimeInterval: seconds)
            print("\(message) (watchdog expired after \(Int(seconds)) s)")
            fflush(stdout)
            exit(1)
        }
        thread.name = "kalaki.watchdog"
        thread.start()
    }
}

// MARK: - Runner

/// Drives smoke steps inside the running app and terminates the process with the verdict.
public enum SmokeRunner {

    /// Hard cap on a smoke run. The watchdog fires independently of the run loop, so a hung
    /// AppKit main thread still terminates the process.
    public static let watchdogSeconds: TimeInterval = 120

    /// How long to wait for the app to put a window on screen before declaring failure.
    static let windowWaitSeconds: TimeInterval = 30

    /// Arms the smoke-run dead-man's switch.
    static func armWatchdog(seconds: TimeInterval = watchdogSeconds) {
        Watchdog.arm(seconds: seconds, message: "SMOKE FAIL: timed out")
    }

    /// Waits for the app to show a window, runs every registered step, prints the verdict and
    /// exits the process (0 = `SMOKE OK`, 1 = `SMOKE FAIL: …`). Never returns.
    @MainActor
    static func runAndExit(steps: [SmokeStep]) async -> Never {
        var runningStep: String?
        do {
            try await waitForWindow()

            for step in steps {
                runningStep = step.name
                try await step.run()
                runningStep = nil
                print("SMOKE STEP OK \(step.name)")
                fflush(stdout)
            }

            print("SMOKE OK")
            fflush(stdout)
            exit(0)
        } catch {
            var reason: String
            if let failure = error as? SelfTestFailure {
                reason = failure.message
            } else {
                reason = String(describing: error)
            }
            // Name the step that threw: without it a failure on an unreachable server reads as
            // an unattributed driver string and says nothing about where to look.
            if let runningStep { reason = "\(runningStep): \(reason)" }
            // stdout only — orchestrators capture merged output and a duplicate line reads
            // like two distinct failures.
            print("SMOKE FAIL: \(reason)")
            fflush(stdout)
            exit(1)
        }
    }

    /// Polls until AppKit reports a visible window, or fails after ``windowWaitSeconds``.
    @MainActor
    private static func waitForWindow() async throws {
        let deadline = Date().addingTimeInterval(windowWaitSeconds)
        while Date() < deadline {
            if NSApp?.windows.contains(where: { $0.isVisible }) == true { return }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        throw SelfTestFailure("no visible window after \(Int(windowWaitSeconds)) s")
    }

    /// Number of visible AppKit windows — the primitive smoke steps assert on.
    @MainActor
    public static var visibleWindowCount: Int {
        NSApp?.windows.filter(\.isVisible).count ?? 0
    }
}
