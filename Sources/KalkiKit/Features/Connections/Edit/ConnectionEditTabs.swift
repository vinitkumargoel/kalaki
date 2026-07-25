import SwiftUI

// MARK: - Tab container

/// The tab body of the sheet: a 132 pt left-aligned label track, a field column capped at the
/// 520 pt form measure, `gapRow` between rows and `gapSection` between labelled sections
/// (visual.html §4). Every tab is built from ``EditFormSection`` and ``EditFormRow``, so the rhythm
/// is the same whichever tab you land on.
struct ConnectionEditTabContent: View {

    @ObservedObject var model: ConnectionEditViewModel

    var body: some View {
        Group {
            switch model.tab {
            case .general: GeneralTab(model: model)
            case .authentication: AuthenticationTab(model: model)
            case .tls: TLSTab(model: model)
            case .ssh: SSHTab(model: model)
            case .advanced: AdvancedTab(model: model)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - General

private struct GeneralTab: View {

    @ObservedObject var model: ConnectionEditViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapSection) {
            EditFormSection(title: "IDENTITY") {
                EditFormRow(label: "Name") {
                    EditTextField(
                        text: model.binding(\.name),
                        placeholder: "acme-staging",
                        label: "Connection name",
                        help: "Shown in the sidebar, the manager and every window title"
                    )
                }

                EditFormRow(label: "Environment") {
                    EditPopup(
                        selection: model.binding(\.environment),
                        options: ConnectionEnvironment.allCases.map { (value: $0, title: $0.title) },
                        label: "Environment",
                        help: "Production connections get a PROD badge and heavier destructive confirmations"
                    )
                }

                EditFormRow(label: "Color") {
                    EditColorTagPicker(selection: model.binding(\.colorTag))
                }

                EditFormRow(label: "Group") {
                    EditTextField(
                        text: model.binding(\.group),
                        placeholder: "Ungrouped",
                        label: "Group",
                        help: "Groups the connection under this heading in the connection manager"
                    )
                }
            }

            EditFormSection(title: "SAFETY") {
                EditFormRow(label: "Options") {
                    // The two boxes are one stack at `gapLabel`, not `gapRow`: they answer the same
                    // label, so they have to read as tighter than the gap to the next row.
                    VStack(alignment: .leading, spacing: Theme.gapLabel) {
                        EditCheckbox(
                            isOn: model.binding(\.isFavorite),
                            title: "Favorite",
                            help: "Pins this connection to ★ Favorites in the manager"
                        )
                        EditCheckbox(
                            isOn: model.binding(\.isReadOnly),
                            title: "Read-only",
                            note: "Every insert, edit, delete and schema change is blocked, in the UI and in the driver.",
                            help: "Read-only connections refuse writes in the service layer as well as the UI"
                        )
                    }
                }
            }

            EditFormSection(title: "HOSTS") {
                EditFormRow(label: "Discovery") {
                    EditCheckbox(
                        isOn: model.binding(\.isSRV),
                        title: "Use mongodb+srv:// (DNS seed list)",
                        help: "SRV connection strings take a single host and no port"
                    )
                }

                // The first seed host is labelled and the rest continue under it, so a three-member
                // replica set reads as one list with one heading rather than three identical rows.
                ForEach(Array(model.form.hostRows.enumerated()), id: \.element.id) { index, row in
                    EditFormRow(label: index == 0 ? "Seed hosts" : "") {
                        HostRowView(model: model, row: row)
                    }
                }

                if let error = model.form.hostRows.compactMap(\.error).first {
                    EditFormRow(label: "") { EditInlineError(message: error) }
                }

                if !model.form.isSRV {
                    EditFormRow(label: "") {
                        Button("＋ Add host") { model.addHost() }
                            .buttonStyle(.kalkiQuiet)
                            .help("Add another seed host to the connection string")
                    }
                }

                EditFormRow(label: "Default database", note: "Opened when the workspace starts.") {
                    EditTextField(
                        text: model.binding(\.defaultDatabase),
                        placeholder: "none",
                        mono: true,
                        label: "Default database"
                    )
                }
            }
        }
    }
}

private struct HostRowView: View {

    @ObservedObject var model: ConnectionEditViewModel
    let row: ConnectionHostRow

    @Environment(\.connectionEditorStaticRendering) private var isStatic

    var body: some View {
        HStack(spacing: Theme.gapInline) {
            // Host takes the column, port keeps a fixed short track — so the ports of a three-node
            // seed list form a straight edge no matter how long the hostnames are.
            EditTextField(
                text: model.hostBinding(id: row.id, \.host),
                placeholder: "127.0.0.1",
                mono: true,
                invalid: row.error != nil,
                label: "Host"
            )
            EditTextField(
                text: model.hostBinding(id: row.id, \.port),
                placeholder: model.form.isSRV ? "n/a" : "27017",
                mono: true,
                invalid: row.error != nil,
                width: ConnectionEditMetrics.portField,
                label: "Port"
            )
            if model.form.hostRows.count > 1, !isStatic {
                Button {
                    model.removeHost(id: row.id)
                } label: {
                    Image(systemName: "minus.circle").font(Theme.control)
                }
                .buttonStyle(.plain)
                .foregroundColor(Theme.textTertiary)
                .help("Remove this host")
                .accessibilityLabel("Remove host \(row.host)")
            }
        }
    }
}

// MARK: - Authentication (design 2d)

private struct AuthenticationTab: View {

    @ObservedObject var model: ConnectionEditViewModel

    private var method: AuthMethod { model.form.authMethod }

    /// Says which methods are greyed out and why, so the disabled entries are explained before the
    /// user hovers one. Derived from ``DriverCapabilities`` rather than written out, so it cannot
    /// go stale the day the driver fork lands X.509 (visual.html §4.1).
    private var methodNote: String? {
        let unavailable = AuthMethod.allCases.filter { !DriverCapabilities.supports($0) }
        guard !unavailable.isEmpty else { return nil }
        let names = unavailable.map(\.title)
        let list = names.count == 1
            ? names[0]
            : names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
        let verb = names.count == 1 ? "is listed but disabled, with" : "are listed but disabled, each with"
        return "\(DriverCapabilities.fallbackMethod.title) is available. \(list) \(verb) the reason on hover."
    }

    var body: some View {
        // No section headers here: the tab is one idea — how this connection proves who it is —
        // and visual.html §4.1 draws it as a single run of rows under the capability banner.
        VStack(alignment: .leading, spacing: Theme.gapRow) {
            // A profile that already selects a mechanism the bundled driver cannot perform still
            // loads, edits and saves unchanged — it simply will not connect. Saying so here beats
            // an opaque `unsupportedAuthenticationMechanism` halfway through a handshake.
            if let warning = model.authCapabilityWarning {
                ErrorBanner(text: warning)
                    .frame(maxWidth: ConnectionEditMetrics.bannerWidth, alignment: .leading)
                    .padding(.bottom, Theme.gapLabel)
            }

            EditFormRow(label: "Method", note: methodNote) {
                EditPopup(
                    selection: model.binding(\.authMethod),
                    options: AuthMethod.allCases.map { (value: $0, title: $0.title) },
                    label: "Authentication method",
                    help: DriverCapabilities.unavailabilityNote(for: method)
                        ?? "Sets authMechanism in the connection string. The bundled "
                            + "\(DriverCapabilities.driverName) driver performs SCRAM only.",
                    isOptionEnabled: { DriverCapabilities.supports($0) },
                    optionUnavailableNote: { DriverCapabilities.unavailabilityNote(for: $0) }
                )
            }

            if method.usesUsername {
                EditFormRow(label: "Username") {
                    EditTextField(
                        text: model.binding(\.username),
                        placeholder: "app_rw",
                        mono: true,
                        label: "Username"
                    )
                }
            }

            if method.usesPassword {
                EditFormRow(label: "Password", note: "Stored in the macOS Keychain") {
                    EditTextField(
                        text: model.binding(\.password),
                        placeholder: "",
                        secure: true,
                        label: "Password",
                        help: "Never written to connections.json — only to the Keychain"
                    )
                }
            }

            if method != .none {
                EditFormRow(label: "Auth database") {
                    EditTextField(
                        text: model.binding(\.authDatabase),
                        placeholder: "admin",
                        mono: true,
                        label: "Authentication database",
                        help: "authSource — the database the credentials were created in"
                    )
                }
            }

            // Only SCRAM has a mechanism to choose; showing it for “None” would be a dead control.
            if method == .scramUserPass {
                EditFormRow(label: "Mechanism") {
                    EditRadioRow(
                        selection: model.binding(\.authMechanism),
                        options: AuthMechanism.allCases.map { (value: $0, title: $0.title) },
                        label: "SCRAM mechanism"
                    )
                }
            }

            if method == .x509 {
                EditFormRow(label: "Certificate") {
                    Text(
                        "X.509 would take the client certificate from the TLS/SSL tab — the bundled "
                            + "\(DriverCapabilities.driverName) driver loads neither."
                    )
                    .font(Theme.body)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }
}

// MARK: - TLS/SSL

private struct TLSTab: View {

    @ObservedObject var model: ConnectionEditViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapSection) {
            EditFormSection(title: "TRANSPORT") {
                EditFormRow(label: "TLS") {
                    EditCheckbox(
                        isOn: model.binding(\.tlsEnabled),
                        title: "Use TLS/SSL for this connection",
                        help: "Adds tls=true to the connection string"
                    )
                }

                // Only fires when the profile actually carries one of the ignored settings, so a
                // plain CA-file connection — which works — is never nagged about.
                if model.form.tlsEnabled, let warning = model.tlsCapabilityWarning {
                    ErrorBanner(text: warning)
                        .frame(maxWidth: ConnectionEditMetrics.bannerWidth, alignment: .leading)
                }
            }

            if model.form.tlsEnabled {
                EditFormSection(title: "CERTIFICATES") {
                    // The one TLS control the driver honours: `tlsCAFile` becomes its trust roots.
                    EditFormRow(label: "CA file", note: "tlsCAFile") {
                        EditFilePickerRow(
                            path: model.binding(\.tlsCAPath),
                            placeholder: "system trust store",
                            label: "Certificate authority file"
                        ) {
                            model.pickFile(
                                prompt: "Choose a certificate authority file",
                                message: "The PEM bundle Kalki validates the server certificate against.",
                                into: \.tlsCAPath
                            )
                        }
                    }

                    EditFormRow(label: "Client certificate", note: "tlsCertificateKeyFile — saved, not sent.") {
                        EditFilePickerRow(
                            path: model.binding(\.tlsCertificatePath),
                            placeholder: "none",
                            label: "Client certificate file",
                            isEnabled: DriverCapabilities.supports(.clientCertificate),
                            help: DriverCapabilities.unavailabilityNote(for: .clientCertificate)
                        ) {
                            model.pickFile(
                                prompt: "Choose a client certificate",
                                message: "The PEM file holding the client certificate (and key, if combined).",
                                into: \.tlsCertificatePath
                            )
                        }
                    }

                    EditFormRow(label: "Client key", note: "Kept beside the profile — a URI has no separate key field.") {
                        EditFilePickerRow(
                            path: model.binding(\.tlsKeyPath),
                            placeholder: "none",
                            label: "Client key file",
                            isEnabled: DriverCapabilities.supports(.clientKey),
                            help: DriverCapabilities.unavailabilityNote(for: .clientKey)
                        ) {
                            model.pickFile(
                                prompt: "Choose a client key",
                                message: "The PEM file holding the client private key.",
                                into: \.tlsKeyPath
                            )
                        }
                    }

                    EditFormRow(label: "Key passphrase", note: "Stored in the macOS Keychain") {
                        EditTextField(
                            text: model.binding(\.keyPassphrase),
                            secure: true,
                            isEnabled: DriverCapabilities.supports(.clientKeyPassphrase),
                            label: "Client key passphrase",
                            help: DriverCapabilities.unavailabilityNote(for: .clientKeyPassphrase)
                        )
                    }
                }

                EditFormSection(title: "VALIDATION") {
                    EditFormRow(label: "Certificates") {
                        VStack(alignment: .leading, spacing: Theme.gapLabel) {
                            EditCheckbox(
                                isOn: model.binding(\.tlsAllowInvalidCertificates),
                                title: "Allow invalid certificates",
                                help: DriverCapabilities.unavailabilityNote(for: .allowInvalidCertificates),
                                isEnabled: DriverCapabilities.supports(.allowInvalidCertificates)
                            )
                            // The old copy here warned that validation was off. It never was: the
                            // driver has no code path that turns it off, so the honest note is that
                            // the box is remembered and disregarded.
                            if model.form.tlsAllowInvalidCertificates {
                                Text("Kept with the profile, but validation stays on — the driver never reads it.")
                                    .font(Theme.caption)
                                    .foregroundColor(Theme.errorText)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, Theme.stepChip)
                                    .padding(.vertical, Theme.stepMicro)
                                    .background(
                                        RoundedRectangle(cornerRadius: Theme.radiusBadge, style: .continuous)
                                            .fill(Theme.errorBackground)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: Theme.radiusBadge, style: .continuous)
                                            .strokeBorder(Theme.errorBorder, lineWidth: Theme.hairline)
                                    )
                            }
                        }
                    }
                }
            }
        }
    }

}

// MARK: - SSH tunnel

private struct SSHTab: View {

    @ObservedObject var model: ConnectionEditViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapSection) {
            EditFormSection(title: "TUNNEL") {
                EditFormRow(
                    label: "SSH tunnel",
                    note: "SSH settings live beside the connection string — a URI cannot express them."
                ) {
                    EditCheckbox(
                        isOn: model.binding(\.ssh.isEnabled),
                        title: "Connect through an SSH tunnel",
                        help: "Kalki opens the tunnel before connecting to MongoDB"
                    )
                }
            }

            if model.form.ssh.isEnabled {
                EditFormSection(title: "BASTION") {
                    EditFormRow(label: "Host") {
                        EditTextField(
                            text: model.binding(\.ssh.host),
                            placeholder: "bastion.acme.io",
                            mono: true,
                            label: "SSH host"
                        )
                    }

                    EditFormRow(label: "Port") {
                        EditTextField(
                            text: Binding(
                                get: { String(model.form.ssh.port) },
                                set: { model.binding(\.ssh.port).wrappedValue = Int($0) ?? 0 }
                            ),
                            placeholder: "22",
                            mono: true,
                            invalid: !(1...65_535).contains(model.form.ssh.port),
                            width: ConnectionEditMetrics.portField,
                            label: "SSH port"
                        )
                    }

                    EditFormRow(label: "User") {
                        EditTextField(
                            text: model.binding(\.ssh.user),
                            placeholder: "deploy",
                            mono: true,
                            label: "SSH user"
                        )
                    }
                }

                EditFormSection(title: "CREDENTIALS") {
                    EditFormRow(label: "Authentication") {
                        EditPopup(
                            selection: model.binding(\.ssh.authKind),
                            options: SSHConfiguration.AuthKind.allCases.map { (value: $0, title: $0.title) },
                            label: "SSH authentication"
                        )
                    }

                    if model.form.ssh.authKind == .password {
                        EditFormRow(label: "SSH password", note: "Stored in the macOS Keychain") {
                            EditTextField(
                                text: model.binding(\.sshPassword),
                                secure: true,
                                label: "SSH password"
                            )
                        }
                    } else {
                        EditFormRow(label: "Private key") {
                            EditFilePickerRow(
                                path: Binding(
                                    get: { model.form.ssh.privateKeyPath ?? "" },
                                    set: { model.binding(\.ssh.privateKeyPath).wrappedValue = $0.isEmpty ? nil : $0 }
                                ),
                                placeholder: "~/.ssh/id_ed25519",
                                label: "SSH private key file"
                            ) {
                                model.pickSSHKey()
                            }
                        }

                        EditFormRow(label: "Key passphrase", note: "Stored in the macOS Keychain") {
                            EditTextField(
                                text: model.binding(\.keyPassphrase),
                                secure: true,
                                label: "SSH key passphrase"
                            )
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Advanced

private struct AdvancedTab: View {

    @ObservedObject var model: ConnectionEditViewModel

    private var readPreferenceOptions: [(value: ReadPreference?, title: String)] {
        [(value: nil, title: "Server default")]
            + ReadPreference.allCases.map { (value: Optional($0), title: $0.title) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapSection) {
            EditFormSection(title: "TOPOLOGY") {
                EditFormRow(label: "Replica set") {
                    EditTextField(
                        text: model.binding(\.replicaSet),
                        placeholder: "none",
                        mono: true,
                        label: "Replica set name",
                        help: "replicaSet in the connection string"
                    )
                }

                EditFormRow(label: "Read preference") {
                    EditPopup(
                        selection: model.binding(\.readPreference),
                        options: readPreferenceOptions,
                        label: "Read preference",
                        help: "readPreference in the connection string"
                    )
                }
            }

            EditFormSection(title: "TIMEOUTS") {
                EditFormRow(label: "Connect timeout", note: "Milliseconds. Blank uses 10000.") {
                    EditTextField(
                        text: model.binding(\.connectTimeoutText),
                        placeholder: "10000",
                        mono: true,
                        invalid: !model.form.connectTimeoutText.isEmpty && model.form.connectTimeoutMS == nil,
                        width: ConnectionEditMetrics.shortField,
                        label: "Connect timeout in milliseconds"
                    )
                }

                EditFormRow(label: "Socket timeout", note: "Milliseconds. Blank uses 30000.") {
                    EditTextField(
                        text: model.binding(\.socketTimeoutText),
                        placeholder: "30000",
                        mono: true,
                        invalid: !model.form.socketTimeoutText.isEmpty && model.form.socketTimeoutMS == nil,
                        width: ConnectionEditMetrics.shortField,
                        label: "Socket timeout in milliseconds"
                    )
                }
            }

            EditFormSection(title: "CLIENT") {
                EditFormRow(label: "App name", note: "Reported to the server, so currentOp shows who is running what.") {
                    EditTextField(
                        text: model.binding(\.appName),
                        placeholder: "Kalki",
                        mono: true,
                        label: "Application name"
                    )
                }

                EditFormRow(
                    label: "Extra parameters",
                    note: "One key=value per line. Everything here round-trips through the string."
                ) {
                    VStack(alignment: .leading, spacing: Theme.gapLabel) {
                        EditParameterEditor(
                            text: model.extraOptionsBinding,
                            invalid: model.form.extraOptionsError != nil,
                            label: "Extra connection string parameters"
                        )
                        if let error = model.form.extraOptionsError {
                            EditInlineError(message: error)
                        }
                    }
                }
            }
        }
    }
}
