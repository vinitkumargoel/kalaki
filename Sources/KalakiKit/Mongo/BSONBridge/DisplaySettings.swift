import Foundation
import MongoKitten

/// Extended-JSON dialects Kalaki can emit (SET-4, VIEW-5).
public enum JSONFlavor: String, Sendable, CaseIterable {
    /// MongoDB Relaxed Extended JSON v2 — numbers stay JSON numbers where lossless.
    case relaxed
    /// MongoDB Canonical Extended JSON v2 — every type is wrapped and round-trips exactly.
    case canonical
    /// `mongosh` literal syntax: `ObjectId("…")`, `ISODate("…")`, `NumberDecimal("…")`.
    /// Used by QRY-7 and by the JSON result view (VIEW-3).
    case shell
}

/// BSON type colour buckets from PRD §3.1. ``Theme`` (T01) resolves these to actual colours;
/// the service layer must not know about `Color`.
public enum BSONColorToken: String, Sendable, CaseIterable {
    case objectId
    case string
    case number
    case date
    case boolean
    case null
    /// Structural values (documents, arrays) and everything without a dedicated colour.
    case neutral
}

/// How values are rendered (SET-4 "Data display"). The service layer owns the formatting rules
/// so Table, JSON, Tree, export and copy all agree.
public struct DisplaySettings: Sendable, Hashable {

    public enum DateStyle: String, Sendable, CaseIterable {
        case isoUTC
        case local
        case relative
    }

    public enum ObjectIdStyle: String, Sendable, CaseIterable {
        case middleTruncated
        case full
    }

    public enum BinaryStyle: String, Sendable, CaseIterable {
        case base64
        case hexadecimal
        case sizeOnly
    }

    public var dateStyle: DateStyle
    public var objectIdStyle: ObjectIdStyle
    public var binaryStyle: BinaryStyle
    /// Longest cell preview before middle-truncation kicks in (VIEW-2, VIEW-6).
    public var maximumPreviewCharacters: Int
    /// Significant digits for `Double`. `nil` keeps Swift's shortest round-trip form.
    public var doublePrecision: Int?
    /// Flavor used by Copy Document and the JSON view.
    public var jsonFlavor: JSONFlavor

    public static let `default` = DisplaySettings()

    public init(
        dateStyle: DateStyle = .isoUTC,
        objectIdStyle: ObjectIdStyle = .middleTruncated,
        binaryStyle: BinaryStyle = .base64,
        maximumPreviewCharacters: Int = 200,
        doublePrecision: Int? = nil,
        jsonFlavor: JSONFlavor = .relaxed
    ) {
        self.dateStyle = dateStyle
        self.objectIdStyle = objectIdStyle
        self.binaryStyle = binaryStyle
        self.maximumPreviewCharacters = maximumPreviewCharacters
        self.doublePrecision = doublePrecision
        self.jsonFlavor = jsonFlavor
    }
}

/// Shared formatters. `DateFormatter` is expensive to build, so these are created once.
enum KalakiFormatters {

    static let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    /// Parser that accepts ISO 8601 with or without fractional seconds.
    static func parseISO8601(_ text: String) -> Date? {
        if let date = iso8601.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        plain.timeZone = TimeZone(secondsFromGMT: 0)
        if let date = plain.date(from: text) { return date }
        let dateOnly = ISO8601DateFormatter()
        dateOnly.formatOptions = [.withFullDate]
        dateOnly.timeZone = TimeZone(secondsFromGMT: 0)
        return dateOnly.date(from: text)
    }

    static let localDateTime: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .medium
        return formatter
    }()

    static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter
    }()
}
