import Foundation
import Logging
import MongoKitten
import XCTest

@testable import KalkiKit

/// T26 — Settings window (SET-1 … SET-9, STATE-4, KEY ⌘,).
///
/// Unit coverage for the pure parts (pane inventory, shortcut generation, crash-report text,
/// log formatting, acknowledgement drift), then the real self-test suite and every snapshot
/// case, so `swift test --filter Settings` proves the same things `--selftest settings` does.
@MainActor
final class SettingsTests: XCTestCase {

    // MARK: - Helpers

    /// In-memory storage, never a named suite: these tests must not read or write the
    /// developer's real preferences, nor litter `~/Library/Preferences`.
    private func makeStore() -> SettingsStore {
        SettingsStore(defaults: InMemoryDefaults())
    }

    private func scratchDirectory(_ label: String) -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalki-tests-\(label)-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: - Pane inventory (SET-1 … SET-10)

    func testEveryPRDSettingsRequirementHasExactlyOnePane() {
        XCTAssertEqual(SettingsPaneID.allCases.count, 10)
        XCTAssertEqual(
            SettingsPaneID.allCases.map(\.requirement),
            ["SET-1", "SET-2", "SET-3", "SET-4", "SET-5", "SET-10", "SET-6", "SET-7", "SET-8", "SET-9"],
            "Safety (SET-10) sits after Connections in the rail; the rest follow SET-1 … SET-9"
        )
        XCTAssertEqual(
            Set(SettingsPaneID.allCases.map(\.symbol)).count,
            10,
            "two panes share a rail icon"
        )
        XCTAssertEqual(Set(SettingsPaneID.allCases.map(\.title)).count, 10)
    }

    func testEverySettingsKeyIsCoveredByResetAndDefaults() {
        let store = makeStore()
        XCTAssertTrue(store.isAtDefaults, "a fresh store must report itself at defaults")

        store.defaultQueryLimit = 200
        store.accentColor = .plum
        store.dataFontSize = 14
        store.logLevel = .trace
        XCTAssertFalse(store.isAtDefaults)

        store.resetAll()
        XCTAssertTrue(store.isAtDefaults, "resetAll must clear every key it writes")
        XCTAssertEqual(store.defaultQueryLimit, SettingsStore.Defaults.defaultQueryLimit)
        XCTAssertEqual(store.accentColor, SettingsStore.Defaults.accentColor)
        XCTAssertEqual(store.dataFontSize, SettingsStore.Defaults.dataFontSize)
        XCTAssertEqual(store.logLevel, SettingsStore.Defaults.logLevel)
    }

    // MARK: - SET-7 generated from the registry

    func testShortcutsPaneIsGeneratedFromTheRegistry() {
        let listed = Shortcuts.grouped.flatMap { $0.shortcuts }
        XCTAssertEqual(listed.count, Shortcuts.all.count, "the pane must list every binding once")
        XCTAssertEqual(Set(listed.map(\.command)).count, Shortcuts.all.count)
        XCTAssertTrue(Shortcuts.collisions.isEmpty, "colliding key equivalents: \(Shortcuts.collisions)")
        XCTAssertEqual(Shortcuts.display(for: .settings), "⌘,")
    }

    // MARK: - SET-4 rendering

    func testDisplaySettingsBridgeMirrorsEverySET4Control() {
        let store = makeStore()
        store.dateDisplay = .relative
        store.objectIDDisplay = .full
        store.binaryDisplay = .hex
        store.extendedJSONFlavor = .canonical
        store.numberPrecision = 9
        store.maxCellPreviewCharacters = 64

        let display = store.displaySettings
        XCTAssertEqual(display.dateStyle, .relative)
        XCTAssertEqual(display.objectIdStyle, .full)
        XCTAssertEqual(display.binaryStyle, .hexadecimal)
        XCTAssertEqual(display.jsonFlavor, .canonical)
        XCTAssertEqual(display.doublePrecision, 9)
        XCTAssertEqual(display.maximumPreviewCharacters, 64)
    }

    func testNumberPrecisionChangesRenderedDoubles() {
        let store = makeStore()
        store.numberPrecision = 3
        XCTAssertEqual(BSONBridge.display(1248.7512345678, settings: store.displaySettings), "1.25e+03")
        store.numberPrecision = 12
        XCTAssertEqual(BSONBridge.display(1248.7512345678, settings: store.displaySettings), "1248.75123457")
    }

    func testBinaryDisplayStylesDiffer() throws {
        let store = makeStore()
        var buffer = ByteBufferAllocator().buffer(capacity: 4)
        buffer.writeBytes([0xDE, 0xAD, 0xBE, 0xEF] as [UInt8])
        let binary = Binary(subType: .generic, buffer: buffer)

        store.binaryDisplay = .base64
        let base64 = BSONBridge.display(binary, settings: store.displaySettings)
        store.binaryDisplay = .hex
        let hex = BSONBridge.display(binary, settings: store.displaySettings)
        store.binaryDisplay = .sizeOnly
        let size = BSONBridge.display(binary, settings: store.displaySettings)

        XCTAssertNotEqual(base64, hex)
        XCTAssertNotEqual(hex, size)
        XCTAssertTrue(hex.lowercased().contains("deadbeef"), "hex rendering was \(hex)")
        XCTAssertTrue(size.contains("4"), "size-only rendering was \(size)")
    }

    // MARK: - SET-6 crash reporter

    func testCrashReportTextIsCompleteAndHonest() {
        let directory = scratchDirectory("crash")
        let previous = KalkiCrashReporter.directoryOverride
        KalkiCrashReporter.directoryOverride = directory
        addTeardownBlock { KalkiCrashReporter.directoryOverride = previous }

        let text = KalkiCrashReporter.reportText(
            kind: "Signal SIGSEGV",
            reason: "segmentation fault",
            frames: ["0   Kalki  0x1  frameOne + 4", "1   Kalki  0x2  frameTwo + 8"],
            now: Date(timeIntervalSince1970: 1_760_000_000)
        )
        XCTAssertTrue(text.contains("Kalki crash report"))
        XCTAssertTrue(text.contains("Signal SIGSEGV"))
        XCTAssertTrue(text.contains("segmentation fault"))
        XCTAssertTrue(text.contains("frameOne"))
        XCTAssertTrue(text.contains("frameTwo"))
        XCTAssertTrue(
            text.contains("has not been sent anywhere"),
            "the report must say plainly that nothing was transmitted"
        )
    }

    func testCrashReporterToggleInstallsAndUninstalls() {
        let directory = scratchDirectory("crash-toggle")
        let wasInstalled = KalkiCrashReporter.isInstalled
        let previous = KalkiCrashReporter.directoryOverride
        KalkiCrashReporter.directoryOverride = directory
        addTeardownBlock {
            KalkiCrashReporter.setEnabled(wasInstalled)
            KalkiCrashReporter.directoryOverride = previous
        }

        KalkiCrashReporter.setEnabled(false)
        XCTAssertFalse(KalkiCrashReporter.isInstalled)
        KalkiCrashReporter.setEnabled(true)
        XCTAssertTrue(KalkiCrashReporter.isInstalled)

        let url = KalkiCrashReporter.writeReport(kind: "Test", reason: "unit test", frames: [])
        let written = try? XCTUnwrap(url)
        XCTAssertNotNil(written)
        XCTAssertEqual(KalkiCrashReporter.existingReports().count, 1)

        KalkiCrashReporter.setEnabled(false)
        XCTAssertFalse(KalkiCrashReporter.isInstalled)
    }

    func testCrashReporterFollowsTheSetting() {
        let directory = scratchDirectory("crash-apply")
        let wasInstalled = KalkiCrashReporter.isInstalled
        let previous = KalkiCrashReporter.directoryOverride
        KalkiCrashReporter.directoryOverride = directory
        addTeardownBlock {
            KalkiCrashReporter.setEnabled(wasInstalled)
            KalkiCrashReporter.directoryOverride = previous
        }

        let store = makeStore()
        store.crashReportsEnabled = true
        KalkiCrashReporter.apply(store)
        XCTAssertTrue(KalkiCrashReporter.isInstalled)

        store.crashReportsEnabled = false
        KalkiCrashReporter.apply(store)
        XCTAssertFalse(KalkiCrashReporter.isInstalled)
    }

    // MARK: - SET-8 logging

    func testLogLevelMappingRoundTrips() {
        for setting in LogLevelSetting.allCases {
            XCTAssertEqual(LogLevelSetting(loggerLevel: setting.loggerLevel), setting)
        }
        XCTAssertEqual(LogLevelSetting(loggerLevel: .notice), .info)
        XCTAssertEqual(LogLevelSetting(loggerLevel: .critical), .error)
    }

    func testLogLineFormatIncludesLevelLabelAndMetadata() {
        let line = KalkiLogging.format(
            level: .warning,
            label: "com.kalkidb.session",
            message: "slow query",
            metadata: ["ms": "412", "ns": "shop.orders"],
            now: Date(timeIntervalSince1970: 0)
        )
        XCTAssertTrue(line.contains("[warning]"))
        XCTAssertTrue(line.contains("com.kalkidb.session: slow query"))
        XCTAssertTrue(line.contains("ms=412"))
        XCTAssertTrue(line.contains("ns=shop.orders"), "metadata must be sorted and complete")
    }

    func testHandlerFollowsTheAppWideLevelUnlessOverridden() {
        let previous = KalkiLogging.level
        addTeardownBlock { KalkiLogging.level = previous }

        KalkiLogging.level = .trace
        XCTAssertEqual(KalkiLogHandler(label: "a").logLevel, .trace)

        KalkiLogging.level = .error
        XCTAssertEqual(KalkiLogHandler(label: "a").logLevel, .error)

        var explicit = KalkiLogHandler(label: "b")
        explicit.logLevel = .debug
        KalkiLogging.level = .error
        XCTAssertEqual(explicit.logLevel, .debug, "an explicit level must win over the app default")
    }

    func testLogAppendWritesToTheConfiguredFile() throws {
        let directory = scratchDirectory("logs")
        let previous = KalkiLogging.directory
        KalkiLogging.directory = directory
        addTeardownBlock { KalkiLogging.directory = previous }

        KalkiLogging.append("hello from the unit tests")
        KalkiLogging.flush()

        let text = try String(contentsOf: KalkiLogging.logFileURL, encoding: .utf8)
        XCTAssertTrue(text.contains("hello from the unit tests"))
        XCTAssertEqual(KalkiLogging.logFileURL.lastPathComponent, KalkiLogging.logFileName)
    }

    // MARK: - SET-2 appearance propagation

    func testAppearanceSettingsReachTheThemeTokens() {
        addTeardownBlock { Task { @MainActor in ThemeSettings.resetToDefaults() } }
        let store = makeStore()

        store.accentColor = .ember
        store.rowDensity = .compact
        store.uiTextSize = .small
        store.dataFont = .sfMono
        store.dataFontSize = 11
        AppearanceBridge.apply(store)

        XCTAssertEqual(ThemeSettings.accent, .ember)
        XCTAssertEqual(Theme.rowHeight, 24)
        XCTAssertEqual(ThemeSettings.textSize, .small)
        XCTAssertEqual(ThemeSettings.dataFontSize, 11)

        store.rowDensity = .standard
        AppearanceBridge.apply(store)
        XCTAssertEqual(Theme.rowHeight, 28, "the default density is the PRD's 28 pt row")
    }

    func testMonospacedFontChoicesAlwaysIncludeTheBuiltins() {
        let choices = MonospacedFonts.choices(installed: ["Fira Code", "IBM Plex Mono"])
        // `.custom` is the mode a chosen family puts the store in, not a menu entry of its own.
        for builtin in DataFontSetting.allCases where builtin != .custom {
            XCTAssertTrue(
                choices.contains(.builtin(builtin)),
                "\(builtin.rawValue) missing from the font popup"
            )
        }
        XCTAssertFalse(
            choices.contains(.builtin(.custom)),
            "'custom' must never appear as a font name in the popup"
        )
        XCTAssertTrue(choices.contains(.family("Fira Code")))
        XCTAssertEqual(Set(choices).count, choices.count, "the font popup lists a family twice")
    }

    // MARK: - SET-9 about

    /// The acknowledgements list is hand-written but must never drift from the resolved graph.
    func testAcknowledgementsMatchPackageResolved() throws {
        let resolved = KalkiVersions.sourceRoot.appendingPathComponent("Package.resolved")
        try XCTSkipUnless(
            FileManager.default.fileExists(atPath: resolved.path),
            "Package.resolved is not reachable from this build (\(resolved.path))"
        )

        let data = try Data(contentsOf: resolved)
        let json = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        let pins = try XCTUnwrap(json["pins"] as? [[String: Any]])

        var resolvedVersions: [String: String] = [:]
        for pin in pins {
            guard
                let identity = pin["identity"] as? String,
                let state = pin["state"] as? [String: Any],
                let version = state["version"] as? String
            else { continue }
            resolvedVersions[identity] = version
        }
        XCTAssertFalse(resolvedVersions.isEmpty, "Package.resolved had no versioned pins")

        for package in KalkiVersions.acknowledgements {
            let identity = package.url
                .replacingOccurrences(of: "https://github.com/", with: "")
                .replacingOccurrences(of: ".git", with: "")
                .split(separator: "/")
                .last
                .map(String.init)?
                .lowercased()
            let key = try XCTUnwrap(identity, "\(package.name) has an unusable URL \(package.url)")
            let actual = try XCTUnwrap(
                resolvedVersions[key],
                "\(package.name) (identity '\(key)') is listed in About but not in Package.resolved"
            )
            XCTAssertEqual(
                package.version,
                actual,
                "About shows \(package.name) \(package.version) but Package.resolved pins \(actual)"
            )
        }

        XCTAssertEqual(
            KalkiVersions.acknowledgements.count,
            resolvedVersions.count,
            "About lists \(KalkiVersions.acknowledgements.count) packages but Package.resolved "
                + "pins \(resolvedVersions.count) — the list has drifted"
        )
        XCTAssertEqual(KalkiVersions.mongoKitten, resolvedVersions["mongokitten"])
    }

    // MARK: - SET-3 history retention + destructive flows

    func testClearHistoryFlowRemovesEveryEntryAfterConfirmation() async {
        let store = HistoryStore(directory: scratchDirectory("history"), fileName: "history.json")
        for index in 0..<5 {
            store.record(
                QueryHistoryEntry(
                    namespace: CollectionNamespace(database: "shop", collection: "orders"),
                    filterText: "{ n: \(index) }",
                    durationMS: 4,
                    resultCount: 1
                )
            )
        }
        XCTAssertEqual(store.entries.count, 5)

        let confirm = ConfirmCenter()
        confirm.prodDelaySeconds = 0
        let toasts = ToastCenter()
        async let flow: Void = SettingsActions.clearHistoryFlow(
            history: store,
            confirm: confirm,
            toasts: toasts
        )
        await confirmNext(confirm)
        await flow

        XCTAssertEqual(store.entries.count, 0)
        XCTAssertTrue(
            toasts.toasts.contains { $0.message.contains("Cleared 5") },
            "no success toast; toasts were \(toasts.toasts.map(\.message))"
        )
    }

    func testClearHistoryFlowIsANoOpWhenHistoryIsEmpty() async {
        let store = HistoryStore(directory: scratchDirectory("history-empty"), fileName: "history.json")
        let confirm = ConfirmCenter()
        let toasts = ToastCenter()

        await SettingsActions.clearHistoryFlow(history: store, confirm: confirm, toasts: toasts)

        XCTAssertNil(confirm.current, "an empty history must not raise a destructive dialog")
        XCTAssertTrue(toasts.toasts.contains { $0.message.contains("already empty") })
    }

    /// Cancelling must leave the Keychain exactly as it was — this is the one flow that could
    /// destroy something the developer cares about, so the test never confirms it.
    func testForgetSecretsFlowDeletesNothingWhenCancelled() async {
        let before = KeychainVault.storedKeys().count
        let confirm = ConfirmCenter()
        confirm.prodDelaySeconds = 0
        let toasts = ToastCenter()

        async let flow: Void = SettingsActions.forgetSecretsFlow(confirm: confirm, toasts: toasts)
        if before > 0 {
            for _ in 0..<400 where confirm.current == nil {
                try? await Task.sleep(nanoseconds: 2_000_000)
            }
            XCTAssertEqual(confirm.current?.typeToConfirm, "forget", "the dialog must gate on a typed word")
            confirm.resolve(.cancel)
        }
        await flow

        XCTAssertEqual(KeychainVault.storedKeys().count, before, "a cancelled flow deleted secrets")
        XCTAssertFalse(
            toasts.toasts.contains { $0.message.contains("Forgot") },
            "a cancelled flow claimed it forgot something"
        )
        if before == 0 {
            XCTAssertNil(confirm.current, "an empty Keychain must not raise a destructive dialog")
        }
    }

    func testDestructiveFlowsGateOnTheTypedWord() {
        let forget = ConfirmRequest(
            style: .destructive,
            title: "Forget all Keychain secrets?",
            message: "…",
            confirmLabel: "Forget Secrets",
            typeToConfirm: "forget",
            resolve: { _ in }
        )
        XCTAssertFalse(forget.confirmEnabled(typed: "", prodUnlocked: true))
        XCTAssertFalse(forget.confirmEnabled(typed: "Forget", prodUnlocked: true))
        XCTAssertTrue(forget.confirmEnabled(typed: "forget", prodUnlocked: true))
    }

    func testResetFlowRestoresDefaultsAndResyncsConsumers() {
        addTeardownBlock { Task { @MainActor in ThemeSettings.resetToDefaults() } }
        let directory = scratchDirectory("reset")
        let history = HistoryStore(directory: directory, fileName: "history.json")
        let store = makeStore()

        store.accentColor = .plum
        store.rowDensity = .compact
        store.logLevel = .trace
        SettingsActions.applyLiveConsumers(settings: store, history: history)
        XCTAssertEqual(ThemeSettings.accent, .plum)
        XCTAssertEqual(KalkiLogging.level, .trace)

        SettingsActions.applyReset(settings: store, history: history)

        XCTAssertTrue(store.isAtDefaults)
        XCTAssertEqual(ThemeSettings.accent, .evergreen)
        XCTAssertEqual(Theme.rowHeight, 28)
        XCTAssertEqual(KalkiLogging.level, SettingsStore.Defaults.logLevel.loggerLevel)
    }

    // MARK: - Persistence

    func testSettingsSurviveRelaunch() throws {
        let defaults = InMemoryDefaults()

        let first = SettingsStore(defaults: defaults)
        first.defaultQueryLimit = 200
        first.dataFont = .menlo
        first.maxAutoExpandedTreeDepth = 5
        first.defaultReadPreference = .secondaryPreferred

        // A second store over the same storage is what the next launch builds.
        let second = SettingsStore(defaults: defaults)
        XCTAssertEqual(second.defaultQueryLimit, 200)
        XCTAssertEqual(second.dataFont, .menlo)
        XCTAssertEqual(second.maxAutoExpandedTreeDepth, 5)
        XCTAssertEqual(second.defaultReadPreference, .secondaryPreferred)
    }

    // MARK: - Self-tests against the live servers

    func testSettingsSelfTestsPassAgainstTheLiveServers() async {
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            SettingsSelfTests.cases,
            area: SettingsSelfTests.area,
            // Printed as well as captured: until the integrator adds
            // `+ SettingsSelfTests.cases` to `Registry.selfTests`, this is the only place the
            // real PASS/FAIL lines for area 'settings' can be read.
            emit: { line in
                lines.append(line)
                print(line)
                fflush(stdout)
            }
        )
        XCTAssertEqual(report.total, SettingsSelfTests.cases.count)
        XCTAssertTrue(report.allPassed, lines.joined(separator: "\n"))
    }

    // MARK: - Smoke steps

    /// Runs the smoke steps here too.
    ///
    /// `KALKI_SMOKE=1 swift run Kalki` only runs what `Registry.smokeSteps` aggregates, and that
    /// file belongs to the integrator; this keeps the steps from being unverified code until
    /// `+ SettingsSmokeSteps.cases` lands there. Every step is written to be idempotent and to
    /// restore what it changes, which is why running them twice (here and in the booted app) is
    /// safe.
    func testSettingsSmokeStepsPass() async throws {
        for step in SettingsSmokeSteps.cases {
            do {
                try await step.run()
            } catch {
                XCTFail("SMOKE STEP FAILED \(step.name): \(error)")
            }
        }
    }

    // MARK: - Snapshots

    func testEverySnapshotCaseRendersRealPixels() throws {
        XCTAssertEqual(
            Set(SettingsSnapshots.cases.map(\.name)).count,
            SettingsSnapshots.cases.count,
            "snapshot names must be unique"
        )
        for snapshot in SettingsSnapshots.cases {
            let data = try SnapshotRunner.renderPNG(snapshot)
            let pixels = try SnapshotRunner.inspect(imageData: data)
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name) rendered blank")
            XCTAssertGreaterThan(pixels.distinctColors, 16, "\(snapshot.name) looks empty")
            XCTAssertEqual(pixels.width, Int(snapshot.size.width * SnapshotRunner.defaultScale))
        }
    }

    /// Writes the PNGs to `.artifacts/snapshots` when asked.
    ///
    /// `swift run Kalki --snapshot` only renders what `Registry.snapshots` aggregates, and that
    /// file belongs to the integrator, so this is how a Settings snapshot run produces files on
    /// disk until `+ SettingsSnapshots.cases` lands there.
    func testWriteSnapshotArtifactsWhenAsked() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["KALKI_WRITE_SNAPSHOTS"] == "1",
            "set KALKI_WRITE_SNAPSHOTS=1 to write PNGs"
        )
        let directory = URL(fileURLWithPath: ".artifacts/snapshots", isDirectory: true)
        let result = SnapshotRunner.writeAll(SettingsSnapshots.cases, to: directory)
        XCTAssertEqual(result.written.count, SettingsSnapshots.cases.count)
        XCTAssertTrue(
            result.failures.isEmpty,
            result.failures.map { "\($0.name): \($0.reason)" }.joined(separator: "\n")
        )
    }

    func testSnapshotsCoverEveryPane() {
        let names = SettingsSnapshots.cases.map(\.name).joined(separator: " ")
        for pane in SettingsPaneID.allCases {
            let stem = pane == .dataDisplay ? "settings-data-display" : "settings-\(pane.rawValue)"
            XCTAssertTrue(
                names.contains(stem),
                "\(pane.requirement) \(pane.title) has no snapshot (looked for '\(stem)')"
            )
        }
    }

    // MARK: - Helpers

    /// Waits for a dialog to appear on `center` and confirms it.
    private func confirmNext(_ center: ConfirmCenter) async {
        for _ in 0..<400 {
            if center.current != nil {
                center.resolve(.confirm)
                return
            }
            try? await Task.sleep(nanoseconds: 2_000_000)
        }
        XCTFail("no confirmation dialog appeared")
    }
}
