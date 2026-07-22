import Foundation
import SwiftUI

/// Every state the Settings window (T26) can be in, as a PNG.
///
/// The stores are built per case on throwaway `UserDefaults` suites so a snapshot run never
/// reads or writes the developer's real preferences, and so each case can pose the window in a
/// specific state (non-default accent, exact counting on, crash reports on, settings dirty…).
///
/// Register with `+ SettingsSnapshots.cases` in `Support/Registry.swift`.
enum SettingsSnapshots {

    /// The real window content size (`KalakiSettingsWindow.contentSize`).
    static let windowSize = CGSize(width: 780, height: 580)

    /// Pane-only size: window width minus the 186 pt rail and its hairline, tall enough that the
    /// pane's `ScrollView` shows the whole column rather than a clipped top.
    static let paneSize = CGSize(width: 593, height: 760)
    static let tallPaneSize = CGSize(width: 593, height: 980)
    static let dialogSize = CGSize(width: 420, height: 260)

    // MARK: - Fixtures

    /// A settings store on throwaway in-memory storage, mutated by `pose`.
    ///
    /// `--snapshot` runs inside the real app, so the standard defaults are the developer's own
    /// settings: `InMemoryDefaults` keeps a snapshot run from reading or writing them, and from
    /// leaving preference files behind.
    @MainActor
    static func store(_ name: String, pose: (SettingsStore) -> Void = { _ in }) -> SettingsStore {
        let store = SettingsStore(defaults: InMemoryDefaults())
        pose(store)
        return store
    }

    @MainActor
    static func history(_ name: String, entries: Int = 0) -> HistoryStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-snapshot-history-\(name)", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        let store = HistoryStore(directory: directory, fileName: "history.json")
        for index in 0..<entries {
            store.record(
                QueryHistoryEntry(
                    namespace: CollectionNamespace(database: "shop", collection: "orders"),
                    filterText: "{ status: \"shipped\", n: \(index) }",
                    durationMS: Double(12 + index),
                    resultCount: 50
                )
            )
        }
        return store
    }

    @MainActor
    static func profiles(_ name: String) -> ProfilesStore {
        ProfilesStore(
            directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("kalaki-snapshot-profiles-\(name)", isDirectory: true),
            fileName: "connections.json",
            purgesKeychainOnRemove: false
        )
    }

    // MARK: - Cases

    /// Every case renders with ``EnvironmentValues/settingsStaticRendering`` on: `ImageRenderer`
    /// draws nothing inside a `ScrollView`, so without it a pane snapshot is just its header on
    /// an empty page.
    static var cases: [SnapshotCase] {
        (windowCases + paneCases + confirmCases + controlCases).map { original in
            SnapshotCase(name: original.name, size: original.size) {
                original.view().settingsStaticRendering()
            }
        }
    }

    // MARK: Whole window

    private static var windowCases: [SnapshotCase] {
        [
            SnapshotCase(name: "settings-window-general", size: windowSize) {
                KalakiSettingsView(
                    settings: store("window"),
                    history: history("window", entries: 6),
                    profiles: profiles("window"),
                    selection: .general
                )
            },

            SnapshotCase(name: "settings-window-shortcuts-rail", size: windowSize) {
                KalakiSettingsView(
                    settings: store("window-shortcuts"),
                    history: history("window-shortcuts"),
                    profiles: profiles("window-shortcuts"),
                    selection: .shortcuts
                )
            },
        ]
    }

    // MARK: Panes

    private static var paneCases: [SnapshotCase] {
        [
            // SET-1
            SnapshotCase(name: "settings-general", size: paneSize) {
                GeneralSettingsPane(settings: store("general"))
            },
            SnapshotCase(name: "settings-general-modified", size: paneSize) {
                GeneralSettingsPane(
                    settings: store("general-modified") { settings in
                        settings.defaultQueryLimit = 200
                        settings.defaultSort = .idDescending
                        settings.rowDoubleClickAction = .expandInline
                        settings.restoresWindowsAtLaunch = false
                        settings.confirmsQuitWithActiveConnections = false
                    }
                )
            },

            // SET-2
            SnapshotCase(name: "settings-appearance", size: tallPaneSize) {
                AppearanceSettingsPane(settings: store("appearance"))
            },
            SnapshotCase(name: "settings-appearance-plum-compact", size: tallPaneSize) {
                AppearanceSettingsPane(
                    settings: store("appearance-plum") { settings in
                        settings.accentColor = .plum
                        settings.rowDensity = .compact
                        settings.uiTextSize = .large
                        settings.dataFont = .menlo
                        settings.dataFontSize = 14
                    }
                )
            },

            // SET-3
            SnapshotCase(name: "settings-query", size: paneSize) {
                QuerySettingsPane(settings: store("query"), history: history("query", entries: 8))
            },
            SnapshotCase(name: "settings-query-estimate-only", size: paneSize) {
                QuerySettingsPane(
                    settings: store("query-estimate") { settings in
                        settings.countStrategy = .alwaysEstimate
                        settings.defaultMaxTimeMS = 5_000
                        settings.autocompleteEnabled = false
                        settings.historyRetention = .unlimited
                    },
                    history: history("query-estimate", entries: 14)
                )
            },
            SnapshotCase(name: "settings-query-empty-history", size: paneSize) {
                QuerySettingsPane(
                    settings: store("query-empty"),
                    history: history("query-empty")
                )
            },

            // SET-4
            SnapshotCase(name: "settings-data-display", size: tallPaneSize) {
                DataDisplaySettingsPane(settings: store("display"))
            },
            SnapshotCase(name: "settings-data-display-canonical", size: tallPaneSize) {
                DataDisplaySettingsPane(
                    settings: store("display-canonical") { settings in
                        settings.dateDisplay = .relative
                        settings.objectIDDisplay = .full
                        settings.extendedJSONFlavor = .canonical
                        settings.binaryDisplay = .hex
                        settings.numberPrecision = 4
                        settings.maxCellPreviewCharacters = 40
                        settings.maxAutoExpandedTreeDepth = 4
                    }
                )
            },

            // SET-5
            SnapshotCase(name: "settings-connections", size: paneSize) {
                ConnectionsSettingsPane(
                    settings: store("connections"),
                    profiles: profiles("connections")
                )
            },
            SnapshotCase(name: "settings-connections-no-reconnect", size: paneSize) {
                ConnectionsSettingsPane(
                    settings: store("connections-off") { settings in
                        settings.autoReconnectEnabled = false
                        settings.defaultConnectTimeoutMS = 20_000
                        settings.defaultSocketTimeoutMS = 120_000
                        settings.defaultReadPreference = .secondaryPreferred
                    },
                    profiles: profiles("connections-off")
                )
            },

            // SET-6
            SnapshotCase(name: "settings-privacy-off", size: paneSize) {
                PrivacySettingsPane(settings: store("privacy-off"))
            },
            SnapshotCase(name: "settings-privacy-on", size: paneSize) {
                PrivacySettingsPane(
                    settings: store("privacy-on") { $0.crashReportsEnabled = true }
                )
            },

            // SET-7
            SnapshotCase(name: "settings-shortcuts", size: CGSize(width: 593, height: 1_400)) {
                ShortcutsSettingsPane()
            },

            // SET-8
            SnapshotCase(name: "settings-advanced", size: paneSize) {
                AdvancedSettingsPane(settings: store("advanced"))
            },
            SnapshotCase(name: "settings-advanced-dirty", size: paneSize) {
                AdvancedSettingsPane(
                    settings: store("advanced-dirty") { settings in
                        settings.logLevel = .trace
                        settings.accentColor = .ember
                    }
                )
            },

            // SET-9
            SnapshotCase(name: "settings-about", size: CGSize(width: 593, height: 1_560)) {
                AboutSettingsPane()
            },
        ]
    }

    // MARK: Destructive confirmations (STATE-4)

    private static var confirmCases: [SnapshotCase] {
        [
            SnapshotCase(name: "settings-confirm-clear-history", size: dialogSize) {
                ConfirmDialogView(
                    request: ConfirmRequest(
                        style: .destructive,
                        title: "Clear query history?",
                        message: "Every recorded query is removed from this Mac. Saved queries are kept.",
                        confirmLabel: "Clear History",
                        countText: "1,284 entries will be removed",
                        resolve: { _ in }
                    ),
                    resolve: { _ in }
                )
            },

            SnapshotCase(name: "settings-confirm-forget-secrets", size: CGSize(width: 420, height: 340)) {
                ConfirmDialogView(
                    request: forgetSecretsRequest,
                    resolve: { _ in }
                )
            },

            SnapshotCase(name: "settings-confirm-forget-secrets-typed", size: CGSize(width: 420, height: 340)) {
                ConfirmDialogView(
                    request: forgetSecretsRequest,
                    resolve: { _ in },
                    initialInput: "forget"
                )
            },

            SnapshotCase(name: "settings-confirm-reset-all", size: CGSize(width: 420, height: 320)) {
                ConfirmDialogView(
                    request: resetRequest,
                    resolve: { _ in }
                )
            },

            SnapshotCase(name: "settings-confirm-reset-all-typed", size: CGSize(width: 420, height: 320)) {
                ConfirmDialogView(
                    request: resetRequest,
                    resolve: { _ in },
                    initialInput: "reset"
                )
            },
        ]
    }

    @MainActor
    private static var forgetSecretsRequest: ConfirmRequest {
        ConfirmRequest(
            style: .destructive,
            title: "Forget all Keychain secrets?",
            message: "Kalaki deletes every password, SSH password and key passphrase it stored. "
                + "Connections keep working, but you will be asked for the password the next "
                + "time you connect.",
            confirmLabel: "Forget Secrets",
            countText: "4 stored secrets",
            typeToConfirm: "forget",
            resolve: { _ in }
        )
    }

    @MainActor
    private static var resetRequest: ConfirmRequest {
        ConfirmRequest(
            style: .destructive,
            title: "Reset all settings?",
            message: "Every preference returns to the value Kalaki ships with. Connections, "
                + "Keychain secrets and query history are not touched.",
            confirmLabel: "Reset Settings",
            typeToConfirm: "reset",
            resolve: { _ in }
        )
    }

    // MARK: Control gallery

    private static var controlCases: [SnapshotCase] {
        [
            SnapshotCase(name: "settings-controls", size: CGSize(width: 420, height: 560)) {
                SettingsControlGallery()
            },
        ]
    }
}

/// Each shared settings control in both of its states, so a regression in the hand-drawn
/// switch/segment/radio/popup/stepper shows up as a pixel diff rather than nine pane diffs.
private struct SettingsControlGallery: View {

    @State private var onSwitch = true
    @State private var offSwitch = false
    @State private var segment = 100
    @State private var radio = CountStrategySetting.exactThenEstimate
    @State private var popup = DateDisplaySetting.iso8601UTC
    @State private var stepper = 30_000

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing16) {
            KalakiSwitch(isOn: $onSwitch, label: "Switch, on", help: "on")
            KalakiSwitch(isOn: $offSwitch, label: "Switch, off", help: "off")

            KalakiSegmented(
                options: SettingsStore.queryLimitChoices,
                selection: $segment,
                title: { "\($0)" },
                help: { "Limit \($0)" }
            )

            KalakiRadioGroup(
                options: CountStrategySetting.allCases,
                selection: $radio,
                title: \.title,
                detail: { strategy in
                    switch strategy {
                    case .exactThenEstimate: return "countDocuments, then the metadata estimate."
                    case .alwaysEstimate: return "Never run countDocuments."
                    }
                }
            )

            KalakiPopup(
                options: DateDisplaySetting.allCases,
                selection: $popup,
                title: \.title,
                width: 220,
                accessibilityName: "Dates",
                staticRendering: true
            )

            KalakiStepper(
                value: $stepper,
                range: 1_000...300_000,
                step: 1_000,
                format: { "\(SettingsActions.formatted($0)) ms" },
                accessibilityName: "Time budget"
            )

            HStack(spacing: Theme.spacing8) {
                ForEach(AccentOption.allCases, id: \.self) { option in
                    AccentSwatch(option: option, isSelected: option == .evergreen) {}
                }
            }

            SettingsDangerButton(title: "Danger…", help: "destructive", isEnabled: true) {}
            SettingsDangerButton(title: "Danger, disabled…", help: "nothing to do", isEnabled: false) {}
        }
        .padding(Theme.spacing20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.sheetBackground)
    }
}
