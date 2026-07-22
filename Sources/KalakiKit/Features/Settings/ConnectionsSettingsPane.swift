import SwiftUI

/// SET-5 Connections.
struct ConnectionsSettingsPane: View {

    @ObservedObject var settings: SettingsStore
    @ObservedObject var profiles: ProfilesStore

    /// Stores are injected rather than defaulted to `.shared`: a default argument is evaluated
    /// in the caller's isolation, and `ProfilesStore.shared` is main-actor isolated.
    init(settings: SettingsStore, profiles: ProfilesStore) {
        self.settings = settings
        self.profiles = profiles
    }

    static let connectTimeoutRange = 1_000...60_000
    static let socketTimeoutRange = 1_000...300_000
    static let retryRange = 0...20

    /// Keychain contents are read on appear and after a change rather than on every body pass —
    /// a `SecItemCopyMatching` per render would be rude.
    @State private var storedSecretCount = 0

    var body: some View {
        SettingsPage(
            title: "Connections",
            subtitle: "Defaults applied to new connections, and the secrets and profiles Kalaki "
                + "keeps on this Mac."
        ) {
            defaultsGroup
            reconnectGroup
            secretsGroup
            profilesGroup
        }
        .onAppear { refreshSecretCount() }
    }

    // MARK: Defaults

    private var defaultsGroup: some View {
        SettingsGroup(title: "Defaults for new connections") {
            SettingsRow(
                label: "Connect timeout",
                caption: "How long Kalaki waits for a server to answer the initial handshake.",
                separated: false
            ) {
                KalakiStepper(
                    value: $settings.defaultConnectTimeoutMS,
                    range: Self.connectTimeoutRange,
                    step: 500,
                    format: { "\(SettingsActions.formatted($0)) ms" },
                    accessibilityName: "Default connect timeout"
                )
            }

            SettingsRow(
                label: "Socket timeout",
                caption: "How long a single operation may occupy the socket before it is torn down."
            ) {
                KalakiStepper(
                    value: $settings.defaultSocketTimeoutMS,
                    range: Self.socketTimeoutRange,
                    step: 1_000,
                    format: { "\(SettingsActions.formatted($0)) ms" },
                    accessibilityName: "Default socket timeout"
                )
            }

            SettingsRow(
                label: "Read preference",
                caption: "Written into the connection string as "
                    + "`readPreference=\(settings.defaultReadPreference.uriValue)`."
            ) {
                KalakiPopup(
                    options: ReadPreference.allCases,
                    selection: $settings.defaultReadPreference,
                    title: \.title,
                    width: 220,
                    accessibilityName: "Default read preference"
                )
            }
        }
    }

    // MARK: Reconnect

    private var reconnectGroup: some View {
        SettingsGroup(title: "Reconnect") {
            SettingsRow(
                label: "On connection loss",
                caption: settings.autoReconnectEnabled
                    ? "Kalaki retries with backoff and shows the amber reconnect banner while it does."
                    : "A dropped connection stays dropped until you reconnect by hand.",
                separated: false
            ) {
                KalakiSwitch(
                    isOn: $settings.autoReconnectEnabled,
                    label: "Reconnect automatically",
                    help: "Retry a dropped connection with exponential backoff"
                )
            }

            SettingsRow(
                label: "Maximum retries",
                caption: settings.autoReconnectEnabled
                    ? "After this many failed attempts Kalaki stops and shows the error banner."
                    : "Only used while automatic reconnection is on."
            ) {
                KalakiStepper(
                    value: $settings.maxReconnectAttempts,
                    range: Self.retryRange,
                    accessibilityName: "Maximum reconnect attempts"
                )
                .disabled(!settings.autoReconnectEnabled)
                .opacity(settings.autoReconnectEnabled ? 1 : 0.45)
                .help(
                    settings.autoReconnectEnabled
                        ? "How many times Kalaki retries before giving up"
                        : "Turn on automatic reconnection to set a retry limit"
                )
            }
        }
    }

    // MARK: Secrets

    private var secretsGroup: some View {
        SettingsGroup(title: "Keychain") {
            SettingsBlock(separated: false) {
                VStack(alignment: .leading, spacing: Theme.spacing8) {
                    Text(secretStatement)
                        .font(Theme.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: Theme.spacing12) {
                        SettingsDangerButton(
                            title: "Forget all Keychain secrets…",
                            help: storedSecretCount == 0
                                ? "Kalaki has no secrets in the Keychain to forget"
                                : "Delete every password and passphrase Kalaki stored in the Keychain",
                            isEnabled: storedSecretCount > 0
                        ) {
                            Task {
                                await SettingsActions.forgetSecretsFlow(
                                    confirm: ConfirmCenter.shared,
                                    toasts: ToastCenter.shared
                                )
                                refreshSecretCount()
                            }
                        }

                        Button("Recheck") { refreshSecretCount() }
                            .buttonStyle(.kalakiQuiet)
                            .help("Read the Keychain again and update the count")

                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private var secretStatement: String {
        switch storedSecretCount {
        case 0:
            return "Kalaki has no secrets in your Keychain right now. Passwords, SSH passwords and "
                + "key passphrases are stored there — never in connections.json, never in an export."
        case 1:
            return "1 secret is stored in your login Keychain under the service app.kalaki.secrets. "
                + "Forgetting it means the next connection that needs it will ask for it again."
        default:
            return "\(storedSecretCount) secrets are stored in your login Keychain under the "
                + "service app.kalaki.secrets. Forgetting them means the next connection that "
                + "needs one will ask for it again."
        }
    }

    private func refreshSecretCount() {
        storedSecretCount = KeychainVault.storedKeys().count
    }

    // MARK: Profiles

    private var profilesGroup: some View {
        SettingsGroup(title: "Connection profiles") {
            SettingsBlock(separated: false) {
                VStack(alignment: .leading, spacing: Theme.spacing8) {
                    Text(profileStatement)
                        .font(Theme.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: Theme.spacing8) {
                        SecondaryButton(
                            "Import…",
                            help: "Import connections from a Kalaki export or a Compass favorites file"
                        ) {
                            SettingsActions.importConnectionsFlow(profiles: profiles)
                        }

                        SecondaryButton(
                            "Export…",
                            help: profiles.profiles.isEmpty
                                ? "There are no saved connections to export"
                                : "Write every saved connection to a JSON file, secrets stripped"
                        ) {
                            SettingsActions.exportConnectionsFlow(profiles: profiles)
                        }
                        .disabled(profiles.profiles.isEmpty)

                        Spacer(minLength: 0)
                    }
                }
            }
        }
    }

    private var profileStatement: String {
        let count = profiles.profiles.count
        let stored = count == 1 ? "1 connection is saved" : "\(count) connections are saved"
        return "\(stored) in ~/Library/Application Support/Kalaki/connections.json. "
            + "Exports never contain secrets."
    }
}

#Preview("Connections") {
    ConnectionsSettingsPane(
        settings: SettingsStore(defaults: UserDefaults(suiteName: "app.kalaki.preview") ?? .standard),
        profiles: ProfilesStore(
            directory: FileManager.default.temporaryDirectory,
            fileName: "preview-connections.json",
            purgesKeychainOnRemove: false
        )
    )
    .frame(width: 640, height: 700)
}
