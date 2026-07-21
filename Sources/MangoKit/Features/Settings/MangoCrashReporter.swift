import Darwin
import Foundation

// MARK: - Signal handler

/// Pre-allocated frame buffer. A signal handler must not allocate, so the storage is reserved
/// when the reporter is installed and merely filled in when a fatal signal arrives.
private nonisolated(unsafe) var mangoCrashFrames =
    [UnsafeMutableRawPointer?](repeating: nil, count: MangoCrashReporter.maximumFrames)

/// The path the signal handler writes to, rendered to a C string at install time so the handler
/// itself performs no Foundation work.
private nonisolated(unsafe) var mangoCrashSignalPath: [CChar] = []

/// C-convention entry point for fatal signals. Everything it calls is async-signal-safe
/// (`open`/`write`/`close`/`backtrace`/`backtrace_symbols_fd`), then the default disposition is
/// restored and the signal re-raised so the process still dies the way the OS expects.
private func mangoCrashSignalHandler(_ signalNumber: Int32) {
    MangoCrashReporter.writeSignalReport(signalNumber)
    signal(signalNumber, SIG_DFL)
    raise(signalNumber)
}

// MARK: - Reporter

/// SET-6 crash reporting.
///
/// **What this actually does**, so the Privacy pane can say it without lying: when the setting is
/// on, Mango installs an uncaught-exception handler and fatal-signal handlers that write a crash
/// log — reason, thread state and a symbolised backtrace — into `~/Library/Logs/Mango/`. Nothing
/// is transmitted anywhere: Mango has no analytics and no server to send a report to. Turning the
/// setting off uninstalls the handlers immediately.
enum MangoCrashReporter {

    /// Deepest backtrace captured. 128 frames is well past the point of usefulness and keeps the
    /// pre-allocated buffer small.
    static let maximumFrames = 128

    /// Crash logs are named `crash-<stamp>.log`.
    static let filePrefix = "crash-"
    static let fileExtension = "log"

    /// Overrides the destination folder. Tests point this at a scratch directory so a test run
    /// can never scribble in the user's real Logs folder.
    nonisolated(unsafe) static var directoryOverride: URL?

    /// Where reports are written — `~/Library/Logs/Mango` unless overridden.
    static var directory: URL { directoryOverride ?? MangoStorage.logsDirectory }

    private(set) nonisolated(unsafe) static var isInstalled = false

    /// Signals worth catching: everything that means "this process is about to die badly".
    static let handledSignals: [Int32] = [SIGABRT, SIGILL, SIGSEGV, SIGFPE, SIGBUS, SIGTRAP]

    private nonisolated(unsafe) static var previousSignalHandlers: [Int32: sig_t] = [:]

    // MARK: Install / uninstall

    /// Turns crash reporting on or off. Idempotent, so the settings toggle can call it freely.
    static func setEnabled(_ enabled: Bool) {
        enabled ? install() : uninstall()
    }

    /// Applies the stored SET-6 preference. Called at app launch and whenever the toggle moves.
    @MainActor
    static func apply(_ settings: SettingsStore) {
        setEnabled(settings.crashReportsEnabled)
    }

    static func install() {
        guard !isInstalled else { return }

        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        mangoCrashSignalPath = Array(
            signalReportURL().path.utf8CString
        )

        NSSetUncaughtExceptionHandler { exception in
            MangoCrashReporter.writeExceptionReport(exception)
        }

        for signalNumber in handledSignals {
            let previous = signal(signalNumber, mangoCrashSignalHandler)
            previousSignalHandlers[signalNumber] = previous
        }

        isInstalled = true
    }

    static func uninstall() {
        guard isInstalled else { return }

        NSSetUncaughtExceptionHandler(nil)
        for signalNumber in handledSignals {
            signal(signalNumber, previousSignalHandlers[signalNumber] ?? SIG_DFL)
        }
        previousSignalHandlers.removeAll()
        mangoCrashSignalPath = []
        isInstalled = false
    }

    // MARK: Report writing

    /// Destination for a signal report. Fixed at install time because a signal handler cannot
    /// format a date.
    static func signalReportURL(now: Date = Date()) -> URL {
        directory.appendingPathComponent(
            "\(filePrefix)\(stamp(now))-signal.\(fileExtension)"
        )
    }

    /// Writes a crash log for an uncaught Objective-C exception. Runs in a normal (non-signal)
    /// context, so Foundation is fair game.
    @discardableResult
    static func writeExceptionReport(_ exception: NSException) -> URL? {
        writeReport(
            kind: "Uncaught exception",
            reason: "\(exception.name.rawValue): \(exception.reason ?? "no reason given")",
            frames: exception.callStackSymbols
        )
    }

    /// Writes a crash log. Exposed so the unit tests and the `settings/crash-reporter-writes-log`
    /// self-test can prove a real file lands on disk without killing the process.
    @discardableResult
    static func writeReport(
        kind: String,
        reason: String,
        frames: [String],
        now: Date = Date()
    ) -> URL? {
        let url = directory.appendingPathComponent(
            "\(filePrefix)\(stamp(now))-\(slug(kind)).\(fileExtension)"
        )
        let text = reportText(kind: kind, reason: reason, frames: frames, now: now)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url, options: [.atomic])
            try? FileManager.default.setAttributes(
                [.posixPermissions: NSNumber(value: Int16(0o600))],
                ofItemAtPath: url.path
            )
            return url
        } catch {
            return nil
        }
    }

    /// The body of a crash log. Pure, so its shape is unit-testable.
    static func reportText(kind: String, reason: String, frames: [String], now: Date = Date()) -> String {
        var lines: [String] = []
        lines.append("Mango crash report")
        lines.append("kind:     \(kind)")
        lines.append("reason:   \(reason)")
        lines.append("when:     \(MangoStorage.dateFormatter.string(from: now))")
        lines.append("version:  Mango \(MangoVersions.appVersion) (\(MangoVersions.build))")
        lines.append("driver:   MongoKitten \(MangoVersions.mongoKitten)")
        lines.append("os:       \(ProcessInfo.processInfo.operatingSystemVersionString)")
        lines.append("")
        lines.append("backtrace:")
        lines.append(contentsOf: frames.prefix(maximumFrames))
        lines.append("")
        lines.append("This report was written locally and has not been sent anywhere.")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Async-signal-safe report writer used by ``mangoCrashSignalHandler``.
    ///
    /// Only `open`, `write`, `close`, `backtrace` and `backtrace_symbols_fd` are used; no
    /// allocation, no Foundation, no locks.
    static func writeSignalReport(_ signalNumber: Int32) {
        guard !mangoCrashSignalPath.isEmpty else { return }

        let descriptor = mangoCrashSignalPath.withUnsafeBufferPointer { buffer -> Int32 in
            guard let base = buffer.baseAddress else { return -1 }
            return open(base, O_WRONLY | O_CREAT | O_APPEND, 0o600)
        }
        guard descriptor >= 0 else { return }

        writeCString("Mango crash report\nkind:     fatal signal ", to: descriptor)
        writeCString(signalName(signalNumber), to: descriptor)
        writeCString("\n\nbacktrace:\n", to: descriptor)

        let count = mangoCrashFrames.withUnsafeMutableBufferPointer { buffer -> Int32 in
            guard let base = buffer.baseAddress else { return 0 }
            return backtrace(base, Int32(buffer.count))
        }
        if count > 0 {
            mangoCrashFrames.withUnsafeMutableBufferPointer { buffer in
                if let base = buffer.baseAddress {
                    backtrace_symbols_fd(base, count, descriptor)
                }
            }
        }
        writeCString("\nThis report was written locally and has not been sent anywhere.\n", to: descriptor)
        close(descriptor)
    }

    /// Signal name as a static string — no allocation, so it is safe inside a handler.
    static func signalName(_ signalNumber: Int32) -> StaticString {
        switch signalNumber {
        case SIGABRT: return "SIGABRT"
        case SIGILL: return "SIGILL"
        case SIGSEGV: return "SIGSEGV"
        case SIGFPE: return "SIGFPE"
        case SIGBUS: return "SIGBUS"
        case SIGTRAP: return "SIGTRAP"
        default: return "unknown"
        }
    }

    private static func writeCString(_ text: StaticString, to descriptor: Int32) {
        _ = text.withUTF8Buffer { buffer -> Int in
            guard let base = buffer.baseAddress else { return 0 }
            return write(descriptor, base, buffer.count)
        }
    }

    // MARK: Existing reports

    /// Crash logs currently on disk, newest first — the Privacy pane shows the count and can
    /// reveal them.
    static func existingReports() -> [URL] {
        let contents = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return contents
            .filter { $0.lastPathComponent.hasPrefix(filePrefix) && $0.pathExtension == fileExtension }
            .sorted { left, right in
                modificationDate(of: left) > modificationDate(of: right)
            }
    }

    private static func modificationDate(of url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            ?? .distantPast
    }

    // MARK: Naming

    private static func stamp(_ date: Date) -> String {
        ISO8601DateFormatter.filenameSafe.string(from: date)
            .replacingOccurrences(of: ":", with: "")
    }

    private static func slug(_ text: String) -> String {
        let allowed = text.lowercased().map { character -> Character in
            character.isLetter || character.isNumber ? character : "-"
        }
        return String(allowed)
    }
}
