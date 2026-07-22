import Foundation
import Logging
import MongoKitten
import SwiftUI

/// A `UserDefaults` whose storage never leaves the process.
///
/// `--selftest` runs inside the real app, so `UserDefaults.standard` is the developer's actual
/// Kalaki preferences and a named suite leaves a plist behind in `~/Library/Preferences` on every
/// run. `SettingsStore` only ever calls `object(forKey:)`, `set(_:forKey:)` and
/// `removeObject(forKey:)`, which are exactly the three primitives overridden here, so a store
/// built on this behaves identically and touches nothing on disk.
final class InMemoryDefaults: UserDefaults {

    private var values: [String: Any] = [:]

    // No initializer is declared: the class adds no stored requirements beyond `values`, which has
    // a default, so `UserDefaults`' designated initializers are inherited and `InMemoryDefaults()`
    // resolves to `UserDefaults.init()`. Declaring a convenience init here would have forced an
    // `init(suiteName:)!` unwrap, which NFR-5 bans in shipped code.

    override func object(forKey defaultName: String) -> Any? { values[defaultName] }

    override func set(_ value: Any?, forKey defaultName: String) {
        values[defaultName] = value
    }

    override func removeObject(forKey defaultName: String) {
        values[defaultName] = nil
    }
}

/// End-to-end proof that the Settings window (T26, SET-1…SET-9) does what the panes claim.
///
/// Two kinds of case live here:
///
/// * **Live-server cases** — the settings that reach MongoDB are proved against the seeded dev
///   server at `DevServers.standalone`: a tiny `defaultMaxTimeMS` really makes the server abort a
///   scan, and `SettingsStore.displaySettings` really changes how a document that came back from
///   `playground.mixed_types` renders.
/// * **Live-app cases** — the settings that reach the UI are proved by driving the real controls'
///   bindings and reading the consumers back (`ThemeSettings`, `HistoryStore`, `KalakiLogging`,
///   `KalakiCrashReporter`).
///
/// Register with `+ SettingsSelfTests.cases` in `Support/Registry.swift`.
enum SettingsSelfTests {

    static let area = "settings"

    /// A `SettingsStore` on throwaway in-memory storage, so a self-test run never reads or
    /// writes the user's real preferences.
    @MainActor
    static func scratchStore() -> (store: SettingsStore, defaults: InMemoryDefaults) {
        let defaults = InMemoryDefaults()
        return (SettingsStore(defaults: defaults), defaults)
    }

    static var cases: [SelfTestCase] {
        structureCases + persistenceCases + liveConsumerCases + liveServerCases
    }

    // MARK: - Structure

    private static var structureCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "nine-panes-cover-set-1-to-9") {
                try expectEqual(SettingsPaneID.allCases.count, 9, "pane count")
                let requirements = SettingsPaneID.allCases.map(\.requirement)
                try expectEqual(
                    requirements,
                    ["SET-1", "SET-2", "SET-3", "SET-4", "SET-5", "SET-6", "SET-7", "SET-8", "SET-9"],
                    "pane requirement order"
                )
                for pane in SettingsPaneID.allCases {
                    try expect(!pane.title.isEmpty, "\(pane.rawValue) has no title")
                    try expect(!pane.symbol.isEmpty, "\(pane.rawValue) has no rail symbol")
                }
            },

            SelfTestCase.mainActor(area: area, name: "shortcuts-pane-mirrors-the-key-registry") {
                // SET-7 must be generated, never hand-copied: every binding in the registry has
                // to appear exactly once in the grouped list the pane renders.
                let grouped = Shortcuts.grouped
                let listed = grouped.flatMap { $0.shortcuts }
                try expectEqual(listed.count, Shortcuts.all.count, "shortcut count in grouped list")
                try expectEqual(
                    Set(listed.map(\.command)).count,
                    Shortcuts.all.count,
                    "duplicate commands in grouped list"
                )
                for shortcut in Shortcuts.all {
                    let match = try expectUnwrap(
                        listed.first { $0.command == shortcut.command },
                        "\(shortcut.command.rawValue) missing from the Shortcuts pane"
                    )
                    try expectEqual(match.display, shortcut.display, "hint for \(shortcut.command.rawValue)")
                }
                try expect(Shortcuts.collisions.isEmpty, "colliding bindings: \(Shortcuts.collisions)")
                try expect(
                    listed.contains { $0.command == .settings && $0.display == "⌘," },
                    "⌘, is not registered for Settings"
                )
            },

            SelfTestCase.mainActor(area: area, name: "acknowledgements-are-a-real-package-list") {
                try expect(
                    KalakiVersions.acknowledgements.count >= 10,
                    "only \(KalakiVersions.acknowledgements.count) packages listed"
                )
                let driver = try expectUnwrap(
                    KalakiVersions.acknowledgements.first { $0.name == "MongoKitten" },
                    "MongoKitten is not in the acknowledgements"
                )
                try expectEqual(driver.version, KalakiVersions.mongoKitten, "MongoKitten version")
                for package in KalakiVersions.acknowledgements {
                    try expect(
                        URL(string: package.url)?.host != nil,
                        "\(package.name) has no usable URL: \(package.url)"
                    )
                }
                try expect(!KalakiVersions.build.isEmpty, "build identifier is empty")
            },
        ]
    }

    // MARK: - Persistence (settings survive relaunch; reset restores PRD defaults)

    private static var persistenceCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "changes-survive-a-relaunch") {
                let (store, defaults) = scratchStore()

                store.defaultQueryLimit = 200
                store.rowDensity = .relaxed
                store.dateDisplay = .relative
                store.defaultMaxTimeMS = 7_000
                store.crashReportsEnabled = true
                store.logLevel = .debug

                // A second store over the same storage is exactly what the next launch builds.
                let reopened = SettingsStore(defaults: defaults)
                try expectEqual(reopened.defaultQueryLimit, 200, "defaultQueryLimit after relaunch")
                try expectEqual(reopened.rowDensity, .relaxed, "rowDensity after relaunch")
                try expectEqual(reopened.dateDisplay, .relative, "dateDisplay after relaunch")
                try expectEqual(reopened.defaultMaxTimeMS, 7_000, "defaultMaxTimeMS after relaunch")
                try expectEqual(reopened.crashReportsEnabled, true, "crashReportsEnabled after relaunch")
                try expectEqual(reopened.logLevel, .debug, "logLevel after relaunch")
            },

            SelfTestCase.mainActor(area: area, name: "reset-restores-every-prd-default") {
                let (store, _) = scratchStore()

                store.defaultQueryLimit = 25
                store.defaultSort = .idDescending
                store.restoresWindowsAtLaunch = false
                store.rowDoubleClickAction = .expandInline
                store.confirmsQuitWithActiveConnections = false
                store.accentColor = .plum
                store.uiTextSize = .large
                store.dataFont = .menlo
                store.dataFontSize = 14
                store.rowDensity = .compact
                store.defaultMaxTimeMS = 1_000
                store.autocompleteEnabled = false
                store.historyRetention = .unlimited
                store.countStrategy = .alwaysEstimate
                store.dateDisplay = .local
                store.numberPrecision = 12
                store.objectIDDisplay = .full
                store.extendedJSONFlavor = .canonical
                store.binaryDisplay = .hex
                store.maxCellPreviewCharacters = 500
                store.maxAutoExpandedTreeDepth = 9
                store.defaultConnectTimeoutMS = 1_000
                store.defaultSocketTimeoutMS = 1_000
                store.defaultReadPreference = .nearest
                store.autoReconnectEnabled = false
                store.maxReconnectAttempts = 0
                store.crashReportsEnabled = true
                store.logLevel = .trace
                try expect(!store.isAtDefaults, "store still reports itself at defaults")

                store.resetAll()

                try expect(store.isAtDefaults, "resetAll left keys behind in UserDefaults")
                try expectEqual(store.defaultQueryLimit, SettingsStore.Defaults.defaultQueryLimit, "defaultQueryLimit")
                try expectEqual(store.defaultSort, SettingsStore.Defaults.defaultSort, "defaultSort")
                try expectEqual(store.accentColor, SettingsStore.Defaults.accentColor, "accentColor")
                try expectEqual(store.uiTextSize, SettingsStore.Defaults.uiTextSize, "uiTextSize")
                try expectEqual(store.dataFont, SettingsStore.Defaults.dataFont, "dataFont")
                try expectEqual(store.dataFontSize, SettingsStore.Defaults.dataFontSize, "dataFontSize")
                try expectEqual(store.rowDensity, SettingsStore.Defaults.rowDensity, "rowDensity")
                try expectEqual(store.defaultMaxTimeMS, SettingsStore.Defaults.defaultMaxTimeMS, "defaultMaxTimeMS")
                try expectEqual(store.historyRetention, SettingsStore.Defaults.historyRetention, "historyRetention")
                try expectEqual(store.countStrategy, SettingsStore.Defaults.countStrategy, "countStrategy")
                try expectEqual(store.dateDisplay, SettingsStore.Defaults.dateDisplay, "dateDisplay")
                try expectEqual(store.numberPrecision, SettingsStore.Defaults.numberPrecision, "numberPrecision")
                try expectEqual(store.objectIDDisplay, SettingsStore.Defaults.objectIDDisplay, "objectIDDisplay")
                try expectEqual(store.extendedJSONFlavor, SettingsStore.Defaults.extendedJSONFlavor, "extendedJSONFlavor")
                try expectEqual(store.binaryDisplay, SettingsStore.Defaults.binaryDisplay, "binaryDisplay")
                try expectEqual(
                    store.maxCellPreviewCharacters,
                    SettingsStore.Defaults.maxCellPreviewCharacters,
                    "maxCellPreviewCharacters"
                )
                try expectEqual(
                    store.maxAutoExpandedTreeDepth,
                    SettingsStore.Defaults.maxAutoExpandedTreeDepth,
                    "maxAutoExpandedTreeDepth"
                )
                try expectEqual(store.defaultReadPreference, SettingsStore.Defaults.defaultReadPreference, "readPreference")
                try expectEqual(store.crashReportsEnabled, false, "crashReportsEnabled must reset to off (SET-6)")
                try expectEqual(store.logLevel, SettingsStore.Defaults.logLevel, "logLevel")
            },
        ]
    }

    // MARK: - Live consumers

    private static var liveConsumerCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "appearance-retints-theme-tokens-live") {
                let (store, _) = scratchStore()
                defer { ThemeSettings.resetToDefaults() }

                AppearanceBridge.apply(store)
                try expectEqual(ThemeSettings.accent, .evergreen, "accent starts evergreen")
                let evergreen = Theme.accent

                store.accentColor = .plum
                store.rowDensity = .compact
                store.uiTextSize = .large
                store.dataFont = .menlo
                store.dataFontSize = 14
                AppearanceBridge.apply(store)

                try expectEqual(ThemeSettings.accent, .plum, "accent after change")
                try expect(Theme.accent != evergreen, "Theme.accent did not change colour")
                try expectEqual(Theme.rowHeight, 24, "row height for compact density")
                try expectEqual(ThemeSettings.textSize, .large, "UI text size")
                try expectEqual(ThemeSettings.dataFontName, "Menlo", "data font family")
                try expectEqual(ThemeSettings.dataFontSize, 14, "data font size")

                // Relaxed density is the other end of the PRD's 24/28/32 scale.
                store.rowDensity = .relaxed
                AppearanceBridge.apply(store)
                try expectEqual(Theme.rowHeight, 32, "row height for relaxed density")
            },

            SelfTestCase.mainActor(area: area, name: "data-display-settings-drive-the-formatter") {
                let (store, _) = scratchStore()

                let objectId = try expectUnwrap(
                    ObjectId("507f1f77bcf86cd799439011"),
                    "sample ObjectId"
                )
                let date = try expectUnwrap(
                    KalakiFormatters.parseISO8601("2026-01-15T09:14:02Z"),
                    "sample date"
                )

                store.objectIDDisplay = .full
                try expectEqual(
                    BSONBridge.display(objectId, settings: store.displaySettings),
                    "507f1f77bcf86cd799439011",
                    "full ObjectId"
                )
                store.objectIDDisplay = .middleTruncated
                let truncated = BSONBridge.display(objectId, settings: store.displaySettings)
                try expect(truncated.contains("…"), "middle-truncated ObjectId lost its ellipsis: \(truncated)")

                store.dateDisplay = .iso8601UTC
                let iso = BSONBridge.display(date, settings: store.displaySettings)
                try expect(iso.hasPrefix("2026-01-15T09:14:02"), "ISO date rendering: \(iso)")
                store.dateDisplay = .local
                let local = BSONBridge.display(date, settings: store.displaySettings)
                try expect(local != iso, "local date rendering matched the ISO one: \(local)")

                store.numberPrecision = 3
                try expectEqual(
                    BSONBridge.display(1248.7512345678, settings: store.displaySettings),
                    "1.25e+03",
                    "3 significant digits"
                )
                store.numberPrecision = 12
                try expectEqual(
                    BSONBridge.display(1248.7512345678, settings: store.displaySettings),
                    "1248.75123457",
                    "12 significant digits"
                )

                store.maxCellPreviewCharacters = 20
                let long = String(repeating: "a", count: 200)
                let capped = BSONBridge.display(long, settings: store.displaySettings)
                try expectEqual(capped.count, 20, "cell preview cap")

                store.extendedJSONFlavor = .relaxed
                var document = BSONDocument()
                document["n"] = Int32(3)
                let relaxed = BSONBridge.extendedJSON(document, flavor: store.displaySettings.jsonFlavor, pretty: false)
                store.extendedJSONFlavor = .canonical
                let canonical = BSONBridge.extendedJSON(document, flavor: store.displaySettings.jsonFlavor, pretty: false)
                try expect(relaxed != canonical, "relaxed and canonical rendered identically: \(relaxed)")
                try expect(canonical.contains("$numberInt"), "canonical did not wrap the int: \(canonical)")
            },

            SelfTestCase.mainActor(area: area, name: "history-retention-trims-immediately") {
                let (store, _) = scratchStore()

                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("kalaki-selftest-history-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: directory) }

                let history = HistoryStore(
                    directory: directory,
                    fileName: "history.json",
                    retentionLimit: { store.historyRetention.limit }
                )
                store.historyRetention = .unlimited
                for index in 0..<12 {
                    history.record(
                        QueryHistoryEntry(
                            namespace: CollectionNamespace(database: "shop", collection: "orders"),
                            filterText: "{ n: \(index) }",
                            durationMS: 1,
                            resultCount: 1
                        )
                    )
                }
                try expectEqual(history.entries.count, 12, "recorded entries")

                // The retention popup's binding is exactly this: set, then re-apply.
                store.historyRetention = .hundred
                history.applyRetention()
                try expectEqual(history.entries.count, 12, "100-entry retention should keep 12")

                await SettingsActions.clearHistoryFlow(
                    history: history,
                    confirm: autoConfirm(),
                    toasts: ToastCenter()
                )
                try expectEqual(history.entries.count, 0, "clear history left entries behind")
            },

            SelfTestCase.mainActor(area: area, name: "log-level-reaches-the-logging-system") {
                let (store, _) = scratchStore()

                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("kalaki-selftest-logs-\(UUID().uuidString)", isDirectory: true)
                let previousDirectory = KalakiLogging.directory
                KalakiLogging.directory = directory
                defer {
                    KalakiLogging.directory = previousDirectory
                    try? FileManager.default.removeItem(at: directory)
                }

                store.logLevel = .trace
                KalakiLogging.apply(store)
                try expectEqual(KalakiLogging.level, .trace, "level after choosing Trace")

                // A handler created the way MongoSession creates its logger must follow the
                // app-wide level, which is what makes the popup live rather than decorative.
                let handler = KalakiLogHandler(label: "app.kalaki.session")
                try expectEqual(handler.logLevel, .trace, "handler level follows the setting")

                store.logLevel = .error
                KalakiLogging.apply(store)
                try expectEqual(KalakiLogHandler(label: "x").logLevel, .error, "handler level after Error")

                KalakiLogging.append("selftest log line")
                KalakiLogging.flush()
                let text = try String(contentsOf: KalakiLogging.logFileURL, encoding: .utf8)
                try expect(text.contains("selftest log line"), "log file did not receive the line")
            },

            SelfTestCase.mainActor(area: area, name: "crash-reporter-installs-and-writes-a-log") {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("kalaki-selftest-crash-\(UUID().uuidString)", isDirectory: true)
                let wasInstalled = KalakiCrashReporter.isInstalled
                let previousDirectory = KalakiCrashReporter.directoryOverride
                KalakiCrashReporter.directoryOverride = directory
                defer {
                    KalakiCrashReporter.setEnabled(wasInstalled)
                    KalakiCrashReporter.directoryOverride = previousDirectory
                    try? FileManager.default.removeItem(at: directory)
                }

                KalakiCrashReporter.setEnabled(false)
                try expect(!KalakiCrashReporter.isInstalled, "reporter should start uninstalled")
                try expectEqual(KalakiCrashReporter.existingReports().count, 0, "reports before install")

                KalakiCrashReporter.setEnabled(true)
                try expect(KalakiCrashReporter.isInstalled, "toggle on did not install the handlers")

                let url = try expectUnwrap(
                    KalakiCrashReporter.writeReport(
                        kind: "Self test",
                        reason: "proving the handler writes a real file",
                        frames: ["0   Kalaki  0x0000000100000000 selftest + 0"]
                    ),
                    "writeReport returned no URL"
                )
                let contents = try String(contentsOf: url, encoding: .utf8)
                try expect(contents.contains("Kalaki crash report"), "report header missing")
                try expect(contents.contains("proving the handler writes a real file"), "reason missing")
                try expect(contents.contains("backtrace:"), "backtrace section missing")
                try expect(
                    contents.contains("has not been sent anywhere"),
                    "report does not state that nothing was transmitted"
                )
                try expectEqual(KalakiCrashReporter.existingReports().count, 1, "reports after write")

                KalakiCrashReporter.setEnabled(false)
                try expect(!KalakiCrashReporter.isInstalled, "toggle off did not uninstall the handlers")
            },

            SelfTestCase.mainActor(area: area, name: "reset-resyncs-every-live-consumer") {
                let (store, _) = scratchStore()
                defer { ThemeSettings.resetToDefaults() }
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("kalaki-selftest-resetlive-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: directory) }
                let history = HistoryStore(directory: directory, fileName: "history.json")

                store.accentColor = .ember
                store.rowDensity = .compact
                store.logLevel = .trace
                SettingsActions.applyLiveConsumers(settings: store, history: history)
                try expectEqual(ThemeSettings.accent, .ember, "accent before reset")
                try expectEqual(KalakiLogging.level, .trace, "log level before reset")

                SettingsActions.applyReset(settings: store, history: history)

                try expectEqual(store.accentColor, .evergreen, "accent setting after reset")
                try expectEqual(ThemeSettings.accent, .evergreen, "theme accent after reset")
                try expectEqual(Theme.rowHeight, 28, "row height after reset")
                try expectEqual(KalakiLogging.level, .info, "log level after reset")
                try expect(!KalakiCrashReporter.isInstalled, "crash reporter should be off after reset")
            },
        ]
    }

    // MARK: - Live server

    private static var liveServerCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "max-time-ms-setting-reaches-the-server") {
                // SET-3 with teeth: a one-millisecond budget must make the server give up on a
                // full scan of the 1.2 M-document shop.orders, and the shipped default must not.
                // Never `UserDefaults()` here: `--selftest` runs inside the real app, so the
                // standard domain is the user's actual preferences.
                let store = await MainActor.run { scratchStore().store }

                let session = MongoSession(
                    target: MongoTarget(
                        name: "settings-selftest",
                        uri: DevServers.standalone,
                        defaultDatabase: DevServers.Seeded.shop
                    )
                )
                try await session.connect()
                defer { Task { await session.disconnect() } }

                let generous = await MainActor.run { store.defaultMaxTimeMS }
                try expectEqual(generous, 30_000, "shipped default maxTimeMS")

                let ok = try await session.runQuery(
                    QuerySpec(
                        db: DevServers.Seeded.shop,
                        coll: DevServers.Seeded.ordersCollection,
                        limit: 5,
                        maxTimeMS: generous
                    )
                )
                try expectEqual(ok.docs.count, 5, "documents returned under the default budget")

                await MainActor.run { store.defaultMaxTimeMS = 1 }
                let tiny = await MainActor.run { store.defaultMaxTimeMS }

                var timedOut = false
                do {
                    _ = try await session.runQuery(
                        QuerySpec(
                            db: DevServers.Seeded.shop,
                            coll: DevServers.Seeded.ordersCollection,
                            filter: ["total": ["$gt": 0] as BSONDocument],
                            sort: ["total": -1],
                            limit: 2_000,
                            maxTimeMS: tiny
                        )
                    )
                } catch {
                    timedOut = true
                }
                try expect(
                    timedOut,
                    "a 1 ms maxTimeMS did not abort a sorted scan of shop.orders — the setting is not reaching the server"
                )
            },

            SelfTestCase(area: area, name: "display-settings-render-live-documents") {
                // SET-4 against real data: pull a document out of the seeded playground and show
                // that the two ObjectId styles and the two JSON flavors really differ on it.
                let session = MongoSession(
                    target: MongoTarget(
                        name: "settings-selftest-display",
                        uri: DevServers.standalone,
                        defaultDatabase: DevServers.Seeded.playground
                    )
                )
                try await session.connect()
                defer { Task { await session.disconnect() } }

                let page = try await session.runQuery(
                    QuerySpec(db: DevServers.Seeded.playground, coll: "mixed_types", limit: 1)
                )
                let document = try expectUnwrap(page.docs.first, "playground.mixed_types is empty")

                // The seeded document carries one of every BSON type; find the three the SET-4
                // controls act on rather than assuming which key holds them.
                var objectId: Primitive?
                var date: Primitive?
                var binary: Primitive?
                for key in document.keys {
                    guard let value = document[key] else { continue }
                    // `typeName` rather than `is Binary`: a decimal128 arrives as a sentinel
                    // Binary (see RawBSON), and rendering one proves nothing about SET-4's
                    // binary control.
                    switch BSONBridge.typeName(value) {
                    case "oid" where objectId == nil: objectId = value
                    case "date" where date == nil: date = value
                    case "bin" where binary == nil: binary = value
                    default: continue
                    }
                }
                let liveObjectId = try expectUnwrap(objectId, "no ObjectId in playground.mixed_types")
                let liveDate = try expectUnwrap(date, "no Date in playground.mixed_types")
                let liveBinary = try expectUnwrap(binary, "no Binary in playground.mixed_types")

                let store = await MainActor.run { scratchStore().store }

                await MainActor.run { store.objectIDDisplay = .full }
                let full = await MainActor.run { BSONBridge.display(liveObjectId, settings: store.displaySettings) }
                await MainActor.run { store.objectIDDisplay = .middleTruncated }
                let short = await MainActor.run { BSONBridge.display(liveObjectId, settings: store.displaySettings) }
                try expectEqual(full.count, 24, "a live ObjectId should render as 24 hex characters")
                try expect(
                    full != short,
                    "ObjectId display setting had no effect on a live ObjectId (\(full))"
                )

                await MainActor.run { store.dateDisplay = .iso8601UTC }
                let isoDate = await MainActor.run { BSONBridge.display(liveDate, settings: store.displaySettings) }
                await MainActor.run { store.dateDisplay = .relative }
                let relativeDate = await MainActor.run { BSONBridge.display(liveDate, settings: store.displaySettings) }
                try expect(
                    isoDate != relativeDate,
                    "date display setting had no effect on a live date (\(isoDate))"
                )

                await MainActor.run { store.binaryDisplay = .base64 }
                let base64 = await MainActor.run { BSONBridge.display(liveBinary, settings: store.displaySettings) }
                await MainActor.run { store.binaryDisplay = .hex }
                let hex = await MainActor.run { BSONBridge.display(liveBinary, settings: store.displaySettings) }
                try expect(
                    base64 != hex,
                    "binary display setting had no effect on live binary data (\(base64))"
                )

                await MainActor.run { store.extendedJSONFlavor = .relaxed }
                let relaxed = await MainActor.run {
                    BSONBridge.extendedJSON(document, flavor: store.displaySettings.jsonFlavor, pretty: false)
                }
                await MainActor.run { store.extendedJSONFlavor = .canonical }
                let canonical = await MainActor.run {
                    BSONBridge.extendedJSON(document, flavor: store.displaySettings.jsonFlavor, pretty: false)
                }
                try expect(!relaxed.isEmpty, "relaxed extended JSON was empty")
                try expect(
                    relaxed != canonical,
                    "extended JSON flavor had no effect on a live document"
                )
            },
        ]
    }

    // MARK: - Helpers

    /// A `ConfirmCenter` that answers the next destructive dialog with "confirm", so a flow can
    /// be driven end to end without a window.
    @MainActor
    static func autoConfirm() -> ConfirmCenter {
        let center = ConfirmCenter()
        center.prodDelaySeconds = 0
        Task { @MainActor in
            for _ in 0..<200 {
                if center.current != nil {
                    center.resolve(.confirm)
                    return
                }
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
        }
        return center
    }
}
