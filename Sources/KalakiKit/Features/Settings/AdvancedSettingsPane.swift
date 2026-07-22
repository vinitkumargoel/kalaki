import Logging
import SwiftUI

/// SET-8 Advanced.
struct AdvancedSettingsPane: View {

    @ObservedObject var settings: SettingsStore

    @State private var logFileSize: Int64 = 0

    var body: some View {
        SettingsPage(
            title: "Advanced",
            subtitle: "Diagnostics, and the way back to a clean slate."
        ) {
            loggingGroup
            resetGroup
        }
        .onAppear {
            // The popup must never be a control that does nothing: bootstrapping the logging
            // system here guarantees Kalaki's handler is installed before the level can change.
            KalakiLogging.apply(settings)
            refreshLogSize()
        }
    }

    // MARK: Logging

    private var loggingGroup: some View {
        SettingsGroup(title: "Logging") {
            SettingsRow(
                label: "Log level",
                caption: "Applies to Kalaki and to the MongoKitten driver logger "
                    + "(`app.kalaki.session`) immediately — no restart. "
                    + "Currently \(settings.logLevel.loggerLevel.rawValue).",
                separated: false
            ) {
                KalakiPopup(
                    options: LogLevelSetting.allCases,
                    selection: logLevelBinding,
                    title: \.title,
                    width: 180,
                    accessibilityName: "Log level"
                )
            }

            SettingsBlock {
                VStack(alignment: .leading, spacing: Theme.spacing8) {
                    Text(logStatus)
                        .font(Theme.caption)
                        .foregroundColor(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: Theme.spacing8) {
                        SecondaryButton(
                            "Open Logs Folder",
                            help: "Open \(KalakiStorage.logsDirectory.path) in the Finder"
                        ) {
                            SettingsActions.openLogsFolder()
                        }
                        Button("Recheck") {
                            KalakiLogging.flush()
                            refreshLogSize()
                        }
                        .buttonStyle(.kalakiQuiet)
                        .help("Flush pending log writes and re-measure the log file")
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private var logStatus: String {
        let path = KalakiLogging.logFileURL.path
        guard logFileSize > 0 else {
            return "Log lines go to \(path) and to stderr. The file is empty or not created yet."
        }
        return "Log lines go to \(path) and to stderr. The file is currently "
            + "\(ByteCountFormatter.string(fromByteCount: logFileSize, countStyle: .file))."
    }

    private var logLevelBinding: Binding<LogLevelSetting> {
        Binding(
            get: { settings.logLevel },
            set: { level in
                settings.logLevel = level
                KalakiLogging.apply(settings)
            }
        )
    }

    private func refreshLogSize() {
        let attributes = try? FileManager.default.attributesOfItem(atPath: KalakiLogging.logFileURL.path)
        logFileSize = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    // MARK: Reset

    private var resetGroup: some View {
        SettingsGroup(title: "Reset") {
            SettingsBlock(separated: false) {
                VStack(alignment: .leading, spacing: Theme.spacing8) {
                    Text(
                        "Every preference on these nine panes returns to the value Kalaki ships "
                        + "with. Connections, Keychain secrets and query history are left alone — "
                        + "each has its own control."
                    )
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: Theme.spacing12) {
                        SettingsDangerButton(
                            title: "Reset All Settings…",
                            help: settings.isAtDefaults
                                ? "Every setting is already at its shipped default"
                                : "Restore every preference to its shipped default",
                            isEnabled: !settings.isAtDefaults
                        ) {
                            Task { await SettingsActions.resetAllFlow(settings: settings) }
                        }
                        Text(
                            settings.isAtDefaults
                                ? "Everything is at its default."
                                : "Some settings differ from the defaults."
                        )
                        .font(Theme.caption)
                        .foregroundColor(Theme.textTertiary)
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }
}

#Preview("Advanced") {
    AdvancedSettingsPane(
        settings: SettingsStore(defaults: UserDefaults(suiteName: "app.kalaki.preview") ?? .standard)
    )
    .frame(width: 640, height: 560)
}
