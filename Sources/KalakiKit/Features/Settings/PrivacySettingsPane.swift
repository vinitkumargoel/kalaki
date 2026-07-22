import SwiftUI

/// SET-6 Privacy.
///
/// The crash-report toggle drives a real handler: `KalakiCrashReporter` installs an
/// uncaught-exception handler and fatal-signal handlers that write a symbolised report into
/// `~/Library/Logs/Kalaki/`. Nothing is uploaded — Kalaki has no server — and the caption says
/// exactly that rather than promising a future update.
struct PrivacySettingsPane: View {

    @ObservedObject var settings: SettingsStore

    @State private var reportCount = 0

    var body: some View {
        SettingsPage(
            title: "Privacy",
            subtitle: "What Kalaki stores, and what it does not."
        ) {
            statementGroup
            crashGroup
        }
        .onAppear { refreshReports() }
    }

    // MARK: Statement

    private var statementGroup: some View {
        SettingsGroup(title: "Where your data lives") {
            SettingsBlock(separated: false) {
                VStack(alignment: .leading, spacing: Theme.spacing10) {
                    ForEach(Self.statements, id: \.self) { line in
                        HStack(alignment: .firstTextBaseline, spacing: Theme.spacing8) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(Theme.control)
                                .foregroundColor(Theme.successText)
                                .accessibilityHidden(true)
                            Text(line)
                                .font(Theme.footnote)
                                .foregroundColor(Theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private static let statements: [String] = [
        "Everything Kalaki knows stays on this Mac: connection profiles in Application Support, "
            + "secrets in the macOS Keychain, preferences in UserDefaults, query history in a "
            + "local JSON file.",
        "Kalaki has no analytics, no telemetry, no usage reporting and no account. It opens "
            + "network connections to the MongoDB servers you configure, and to nothing else.",
        "Connection exports are written with every secret stripped out, so a file you share "
            + "cannot leak a password.",
    ]

    // MARK: Crash reports

    private var crashGroup: some View {
        SettingsGroup(title: "Crash reports") {
            SettingsRow(
                label: "Crash reports",
                caption: crashCaption,
                separated: false
            ) {
                KalakiSwitch(
                    isOn: crashBinding,
                    label: "Write a crash log when Kalaki crashes",
                    help: "Install a local crash handler that writes to ~/Library/Logs/Kalaki"
                )
            }

            SettingsBlock {
                VStack(alignment: .leading, spacing: Theme.spacing8) {
                    Text(reportStatus)
                        .font(Theme.caption)
                        .foregroundColor(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: Theme.spacing8) {
                        SecondaryButton(
                            "Show crash logs",
                            help: reportCount == 0
                                ? "Open ~/Library/Logs/Kalaki, where crash logs would be written"
                                : "Reveal the newest crash log in the Finder"
                        ) {
                            SettingsActions.revealCrashReports()
                        }
                        Button("Recheck") { refreshReports() }
                            .buttonStyle(.kalakiQuiet)
                            .help("Look in the logs folder again")
                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private var crashCaption: String {
        if settings.crashReportsEnabled {
            return "On. Kalaki has installed an uncaught-exception handler and fatal-signal "
                + "handlers; if it crashes, a report with the reason and a symbolised backtrace "
                + "is written to ~/Library/Logs/Kalaki. Nothing is transmitted — Kalaki has no "
                + "server to send a report to, so reading and sending it is your call."
        }
        return "Off (the shipped default). No handlers are installed and no crash log is written. "
            + "Turning this on only writes files to ~/Library/Logs/Kalaki on this Mac; nothing is "
            + "ever uploaded."
    }

    private var reportStatus: String {
        switch reportCount {
        case 0: return "No crash logs in \(KalakiCrashReporter.directory.path)."
        case 1: return "1 crash log in \(KalakiCrashReporter.directory.path)."
        default: return "\(reportCount) crash logs in \(KalakiCrashReporter.directory.path)."
        }
    }

    /// Flipping the switch installs or uninstalls the handlers there and then, so the state of
    /// the toggle is always the state of the process.
    private var crashBinding: Binding<Bool> {
        Binding(
            get: { settings.crashReportsEnabled },
            set: { enabled in
                settings.crashReportsEnabled = enabled
                KalakiCrashReporter.setEnabled(enabled)
                refreshReports()
            }
        )
    }

    private func refreshReports() {
        reportCount = KalakiCrashReporter.existingReports().count
    }
}

#Preview("Privacy") {
    PrivacySettingsPane(
        settings: SettingsStore(defaults: UserDefaults(suiteName: "app.kalaki.preview") ?? .standard)
    )
    .frame(width: 640, height: 600)
}
