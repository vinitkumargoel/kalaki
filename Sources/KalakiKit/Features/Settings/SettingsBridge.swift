import AppKit
import Foundation

// MARK: - SET-4 → DisplaySettings

extension DateDisplaySetting {
    var displayStyle: DisplaySettings.DateStyle {
        switch self {
        case .iso8601UTC: return .isoUTC
        case .local: return .local
        case .relative: return .relative
        }
    }
}

extension ObjectIDDisplaySetting {
    var displayStyle: DisplaySettings.ObjectIdStyle {
        switch self {
        case .middleTruncated: return .middleTruncated
        case .full: return .full
        }
    }
}

extension BinaryDisplaySetting {
    var displayStyle: DisplaySettings.BinaryStyle {
        switch self {
        case .base64: return .base64
        case .hex: return .hexadecimal
        case .sizeOnly: return .sizeOnly
        }
    }
}

extension ExtendedJSONFlavorSetting {
    var flavor: JSONFlavor {
        switch self {
        case .relaxed: return .relaxed
        case .canonical: return .canonical
        }
    }
}

extension SettingsStore {

    /// The live SET-4 rendering rules, in the shape `BSONBridge` and every value-rendering
    /// surface (table cells, JSON view, tree, copy, export) consumes.
    ///
    /// This is the bridge between the UI-free preference store and the UI-free service layer:
    /// read it fresh at render time (or observe `SettingsStore` and re-read) and a change in
    /// Settings ▸ Data display shows up with no restart. The Data display pane renders its own
    /// live examples through exactly this value, so the pane cannot drift from the app.
    var displaySettings: DisplaySettings {
        DisplaySettings(
            dateStyle: dateDisplay.displayStyle,
            objectIdStyle: objectIDDisplay.displayStyle,
            binaryStyle: binaryDisplay.displayStyle,
            maximumPreviewCharacters: maxCellPreviewCharacters,
            doublePrecision: numberPrecision,
            jsonFlavor: extendedJSONFlavor.flavor
        )
    }
}

// MARK: - Installed monospaced fonts (SET-2)

/// The data-font choices offered by Settings ▸ Appearance.
enum MonospacedFonts {

    /// Families the system reports as fixed-pitch, sorted, with the two shipped defaults removed
    /// (they are offered as their own entries so the stored setting stays a stable enum).
    static func installedFamilies(
        manager: NSFontManager = .shared,
        excluding excluded: Set<String> = ["SF Mono", "Menlo"]
    ) -> [String] {
        let names = manager.availableFontNames(with: .fixedPitchFontMask) ?? []
        var families: Set<String> = []
        for name in names {
            guard let family = NSFont(name: name, size: 12)?.familyName else { continue }
            guard !excluded.contains(family) else { continue }
            families.insert(family)
        }
        return families.sorted()
    }

    /// A choice in the data-font pop-up: either one of the two shipped families, or an installed
    /// monospaced family that maps to `DataFontSetting.custom`.
    enum Choice: Hashable {
        case builtin(DataFontSetting)
        case family(String)

        var title: String {
            switch self {
            case .builtin(let setting): return setting.title
            case .family(let name): return name
            }
        }
    }

    /// The full pop-up list: SF Mono, Menlo, then every other installed monospaced family.
    static func choices(installed: [String]? = nil) -> [Choice] {
        let families = installed ?? installedFamilies()
        return [.builtin(.sfMono), .builtin(.menlo)] + families.map { Choice.family($0) }
    }

    /// The choice matching the current settings values.
    static func choice(for setting: DataFontSetting, customName: String) -> Choice {
        switch setting {
        case .sfMono: return .builtin(.sfMono)
        case .menlo: return .builtin(.menlo)
        case .custom: return customName.isEmpty ? .builtin(.sfMono) : .family(customName)
        }
    }

    /// Applies a pop-up choice to the store (both properties move together).
    @MainActor
    static func apply(_ choice: Choice, to settings: SettingsStore) {
        switch choice {
        case .builtin(let setting):
            settings.dataFont = setting
            settings.customDataFontName = ""
        case .family(let name):
            settings.dataFont = .custom
            settings.customDataFontName = name
        }
    }
}

// MARK: - Versions and acknowledgements (SET-9)

/// One package Kalaki links against, as recorded in `Package.resolved`.
struct KalakiDependency: Identifiable, Hashable, Sendable {
    let name: String
    let version: String
    let url: String

    var id: String { name }
}

/// Build identity shown by Settings ▸ About.
///
/// The dependency versions are compiled-in constants, not decoration: `SettingsTests`
/// (`testAcknowledgementsMatchPackageResolved`) parses the repository's `Package.resolved` and
/// fails if any entry here drifts, so this list is checked against the real resolution on every
/// test run.
enum KalakiVersions {

    static let appVersion = KalakiLauncher.version

    /// `CFBundleVersion` when Kalaki is running from a bundle; otherwise the build stamp of the
    /// executable actually running, which is the only truthful answer for a `swift run` binary.
    static var build: String {
        if let bundled = Bundle.main.infoDictionary?["CFBundleVersion"] as? String, !bundled.isEmpty {
            return bundled
        }
        let executable = URL(fileURLWithPath: CommandLine.arguments.first ?? "")
        if let date = try? FileManager.default
            .attributesOfItem(atPath: executable.path)[.modificationDate] as? Date {
            return "dev \(buildStampFormatter.string(from: date))"
        }
        return "dev"
    }

    private static let buildStampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd.HHmm"
        return formatter
    }()

    /// The driver version, called out on its own because PRD §4 pins it.
    static let mongoKitten = "7.16.3"

    /// Every resolved package, in `Package.resolved` order.
    static let acknowledgements: [KalakiDependency] = [
        KalakiDependency(name: "BSON", version: "8.2.2", url: "https://github.com/orlandos-nl/BSON.git"),
        KalakiDependency(name: "DNSClient", version: "2.7.0", url: "https://github.com/orlandos-nl/DNSClient.git"),
        KalakiDependency(name: "MongoKitten", version: mongoKitten, url: "https://github.com/orlandos-nl/MongoKitten.git"),
        KalakiDependency(name: "swift-atomics", version: "1.3.1", url: "https://github.com/apple/swift-atomics.git"),
        KalakiDependency(name: "swift-collections", version: "1.6.0", url: "https://github.com/apple/swift-collections.git"),
        KalakiDependency(name: "swift-distributed-tracing", version: "1.4.1", url: "https://github.com/apple/swift-distributed-tracing.git"),
        KalakiDependency(name: "swift-log", version: "1.14.0", url: "https://github.com/apple/swift-log.git"),
        KalakiDependency(name: "swift-metrics", version: "2.11.0", url: "https://github.com/apple/swift-metrics.git"),
        KalakiDependency(name: "swift-nio", version: "2.101.3", url: "https://github.com/apple/swift-nio.git"),
        KalakiDependency(name: "swift-nio-ssl", version: "2.37.2", url: "https://github.com/apple/swift-nio-ssl.git"),
        KalakiDependency(name: "swift-nio-transport-services", version: "1.28.0", url: "https://github.com/apple/swift-nio-transport-services.git"),
        KalakiDependency(name: "swift-service-context", version: "1.3.0", url: "https://github.com/apple/swift-service-context.git"),
        KalakiDependency(name: "swift-system", version: "1.7.4", url: "https://github.com/apple/swift-system.git"),
    ]

    /// The checkout this binary was compiled from. `#filePath` is the compiler's own record of
    /// where the source lives, so this is a fact about the build rather than a guess.
    ///
    /// Kalaki has no published repository URL yet, so About links to the source it was built from
    /// instead of inventing a remote.
    static var sourceRoot: URL {
        URL(fileURLWithPath: #filePath)      // …/Sources/KalakiKit/Features/Settings/SettingsBridge.swift
            .deletingLastPathComponent()     // …/Features/Settings
            .deletingLastPathComponent()     // …/Features
            .deletingLastPathComponent()     // …/KalakiKit
            .deletingLastPathComponent()     // …/Sources
            .deletingLastPathComponent()     // repo root
    }

    /// `true` when the checkout the binary was built from is still on this machine, which is what
    /// decides whether About's "Show in Finder" button is live or disabled.
    static var sourceRootExists: Bool {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: sourceRoot.path, isDirectory: &isDirectory)
        return exists && isDirectory.boolValue
    }
}
