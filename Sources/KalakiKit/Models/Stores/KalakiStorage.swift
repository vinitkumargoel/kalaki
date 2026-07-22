import Foundation

/// On-disk locations and the atomic-write / corrupt-file-recovery plumbing shared by
/// ``ProfilesStore`` and ``HistoryStore``.
///
/// Layout (PRD §4 Persistence):
/// ```
/// ~/Library/Application Support/Kalaki/connections.json
/// ~/Library/Application Support/Kalaki/history.json
/// ~/Library/Logs/Kalaki/
/// ```
enum KalakiStorage {

    static let folderName = "Kalaki"
    static let connectionsFileName = "connections.json"
    static let historyFileName = "history.json"

    /// `~/Library/Application Support/Kalaki`, created on demand.
    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent(folderName, isDirectory: true)
    }

    /// `~/Library/Logs/Kalaki` — the folder "Open Logs Folder" reveals (SET-8).
    static var logsDirectory: URL {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library")
        return base.appendingPathComponent("Logs/\(folderName)", isDirectory: true)
    }

    /// ISO 8601 with milliseconds — readable in a diff and precise enough that a stored date
    /// survives a write/read cycle unchanged.
    static let dateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plainDateFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    /// JSON encoder used for every file Kalaki writes: stable key order and readable output, so
    /// a diff of `connections.json` is meaningful and an export file is human-inspectable.
    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(dateFormatter.string(from: date))
        }
        return encoder
    }

    static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            if let date = dateFormatter.date(from: text) ?? plainDateFormatter.date(from: text) {
                return date
            }
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "“\(text)” is not an ISO 8601 date."
                )
            )
        }
        return decoder
    }

    /// Creates the containing directory if needed, then writes atomically with owner-only
    /// permissions (these files describe the user's infrastructure).
    static func writeAtomically(_ data: Data, to url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: url, options: [.atomic])
        try? FileManager.default.setAttributes(
            [.posixPermissions: NSNumber(value: Int16(0o600))],
            ofItemAtPath: url.path
        )
    }

    /// Moves an unreadable file aside so the app can start with an empty store instead of
    /// crashing, and so the user can still recover the contents by hand (STATE-3).
    /// Returns the backup URL.
    @discardableResult
    static func quarantineCorruptFile(at url: URL) throws -> URL {
        let stamp = ISO8601DateFormatter.filenameSafe.string(from: Date())
        let backup = url
            .deletingPathExtension()
            .appendingPathExtension("corrupt-\(stamp)")
            .appendingPathExtension(url.pathExtension.isEmpty ? "json" : url.pathExtension)
        if FileManager.default.fileExists(atPath: backup.path) {
            try FileManager.default.removeItem(at: backup)
        }
        try FileManager.default.moveItem(at: url, to: backup)
        return backup
    }
}

extension ISO8601DateFormatter {
    /// `20260721T142233Z` — safe inside a file name.
    static let filenameSafe: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withYear, .withMonth, .withDay, .withTime, .withTimeZone]
        return formatter
    }()
}
