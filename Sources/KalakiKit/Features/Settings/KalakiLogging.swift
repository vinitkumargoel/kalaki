import Foundation
import Logging

extension LogLevelSetting {
    /// The swift-log level this choice maps to. `MongoSession`'s logger, and every other
    /// `Logger` created after ``KalakiLogging/bootstrapIfNeeded()``, is gated on it.
    var loggerLevel: Logger.Level {
        switch self {
        case .error: return .error
        case .warning: return .warning
        case .info: return .info
        case .debug: return .debug
        case .trace: return .trace
        }
    }

    /// The reverse mapping, used when reading a level back out of the logging system.
    init(loggerLevel: Logger.Level) {
        switch loggerLevel {
        case .trace: self = .trace
        case .debug: self = .debug
        case .info, .notice: self = .info
        case .warning: self = .warning
        case .error, .critical: self = .error
        }
    }
}

/// SET-8 log level, wired to the real logging system.
///
/// swift-log resolves a `Logger`'s effective level through its handler, so a handler whose
/// `logLevel` getter reads a shared box makes the Settings popup live for loggers that already
/// exist — including the `app.kalaki.session` logger `MongoSession` hands to MongoKitten. Log
/// lines go to stderr and are appended to `~/Library/Logs/Kalaki/kalaki.log`, which is the folder
/// SET-8's "Open Logs Folder" button reveals.
enum KalakiLogging {

    static let logFileName = "kalaki.log"

    /// Serialises file appends; `LogHandler.log` can be called from any thread.
    private static let queue = DispatchQueue(label: "app.kalaki.logging")

    private nonisolated(unsafe) static var storedLevel: Logger.Level = SettingsStore.Defaults.logLevel.loggerLevel
    private nonisolated(unsafe) static var didBootstrap = false
    private nonisolated(unsafe) static var directoryOverride: URL?

    private static let lock = NSLock()

    /// The app-wide minimum level. Reading and writing is thread-safe because handlers on
    /// arbitrary threads consult it on every log call.
    static var level: Logger.Level {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedLevel
        }
        set {
            lock.lock()
            storedLevel = newValue
            lock.unlock()
        }
    }

    /// Where `kalaki.log` lives. Tests point this at a scratch directory.
    static var directory: URL {
        get {
            lock.lock()
            defer { lock.unlock() }
            return directoryOverride ?? KalakiStorage.logsDirectory
        }
        set {
            lock.lock()
            directoryOverride = newValue
            lock.unlock()
        }
    }

    static var logFileURL: URL { directory.appendingPathComponent(logFileName) }

    /// Installs Kalaki's log handler. `LoggingSystem.bootstrap` traps if it is called twice, so
    /// this is guarded and idempotent; every entry point that can lead to a log line calls it.
    static func bootstrapIfNeeded() {
        lock.lock()
        let already = didBootstrap
        didBootstrap = true
        lock.unlock()
        guard !already else { return }

        LoggingSystem.bootstrap { label in
            KalakiLogHandler(label: label)
        }
    }

    /// Applies the stored SET-8 preference.
    @MainActor
    static func apply(_ settings: SettingsStore) {
        bootstrapIfNeeded()
        level = settings.logLevel.loggerLevel
    }

    /// Appends one already-formatted line to `kalaki.log`, best effort.
    static func append(_ line: String) {
        queue.async {
            let url = logFileURL
            do {
                try FileManager.default.createDirectory(
                    at: url.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                if !FileManager.default.fileExists(atPath: url.path) {
                    FileManager.default.createFile(atPath: url.path, contents: nil)
                }
                let handle = try FileHandle(forWritingTo: url)
                try handle.seekToEnd()
                try handle.write(contentsOf: Data((line + "\n").utf8))
                try handle.close()
            } catch {
                // The log file is a convenience, never a correctness requirement: if the disk
                // refuses the write, stderr already carried the line.
                FileHandle.standardError.write(Data((line + "\n").utf8))
            }
        }
    }

    /// Blocks until every queued append has landed — used by tests and self-tests.
    static func flush() {
        queue.sync {}
    }

    /// Formats a log line the way `kalaki.log` records it. Pure, so it is unit-testable.
    static func format(
        level: Logger.Level,
        label: String,
        message: String,
        metadata: Logger.Metadata,
        now: Date = Date()
    ) -> String {
        var line = "\(KalakiStorage.dateFormatter.string(from: now)) "
            + "[\(level.rawValue)] \(label): \(message)"
        if !metadata.isEmpty {
            let rendered = metadata
                .sorted { $0.key < $1.key }
                .map { "\($0.key)=\($0.value)" }
                .joined(separator: " ")
            line += " {\(rendered)}"
        }
        return line
    }
}

/// The `LogHandler` every Kalaki and MongoKitten logger gets.
///
/// `logLevel`'s getter falls back to ``KalakiLogging/level`` unless a specific logger explicitly
/// set its own level, which is what makes the Settings popup take effect on already-created
/// loggers with no restart.
struct KalakiLogHandler: LogHandler {

    let label: String
    var metadata: Logger.Metadata = [:]
    var metadataProvider: Logger.MetadataProvider?

    /// `nil` means "follow the app-wide SET-8 level".
    private var explicitLevel: Logger.Level?

    init(label: String) {
        self.label = label
    }

    var logLevel: Logger.Level {
        get { explicitLevel ?? KalakiLogging.level }
        set { explicitLevel = newValue }
    }

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(event: LogEvent) {
        var combined = metadata
        if let provided = event.metadata {
            for (key, value) in provided { combined[key] = value }
        }
        let text = KalakiLogging.format(
            level: event.level,
            label: label,
            message: event.message.description,
            metadata: combined
        )
        FileHandle.standardError.write(Data((text + "\n").utf8))
        KalakiLogging.append(text)
    }
}
