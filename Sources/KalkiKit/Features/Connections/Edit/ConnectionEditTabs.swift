import SwiftUI

// MARK: - Tab container

/// The tab body of the sheet: 130 pt right-aligned label column, 280 pt controls, 12 pt rows
/// (design 2d).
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
        VStack(alignment: .leading, spacing: Theme.spacing12) {
            FormRow(label: "Name") {
                EditTextField(
                    text: model.binding(\.name),
                    placeholder: "acme-staging",
                    label: "Connection name",
                    help: "Shown in the sidebar, the manager and every window title"
                )
            }

            FormRow(label: "Environment") {
                EditPopup(
                    selection: model.binding(\.environment),
                    options: ConnectionEnvironment.allCases.map { (value: $0, title: $0.title) },
                    label: "Environment",
                    help: "Production connections get a PROD badge and heavier destructive confirmations"
                )
            }

            FormRow(label: "Color") {
                EditColorTagPicker(selection: model.binding(\.colorTag))
            }

            FormRow(label: "Group") {
                EditTextField(
                    text: model.binding(\.group),
                    placeholder: "Ungrouped",
                    label: "Group",
                    help: "Groups the connection under this heading in the connection manager"
                )
            }

            FormRow(label: "Options") {
                VStack(alignment: .leading, spacing: Theme.spacing8) {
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

            FormRow(label: "Hosts") {
                VStack(alignment: .leading, spacing: Theme.spacing6) {
                    EditCheckbox(
                        isOn: model.binding(\.isSRV),
                        title: "Use mongodb+srv:// (DNS seed list)",
                        help: "SRV connection strings take a single host and no port"
                    )
                    ForEach(model.form.hostRows) { row in
                        HostRowView(model: model, row: row)
                    }
                    if let error = model.form.hostRows.compactMap(\.error).first {
                        EditInlineError(message: error)
                    }
                    if !model.form.isSRV {
                        Button("＋ Add host") { model.addHost() }
                            .buttonStyle(.kalkiQuiet)
                            .help("Add another seed host to the connection string")
                    }
                }
            }

            FormRow(label: "Default database", note: "Opened when the workspace starts.") {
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

private struct HostRowView: View {

    @ObservedObject var model: ConnectionEditViewModel
    let row: ConnectionHostRow

    @Environment(\.connectionEditorStaticRendering) private var isStatic

    var body: some View {
        HStack(spacing: Theme.spacing6) {
            EditTextField(
                text: model.hostBinding(id: row.id, \.host),
                placeholder: "127.0.0.1",
                mono: true,
                invalid: row.error != nil,
                width: 186,
                label: "Host"
            )
            Text(":")
                .font(Theme.monoData)
                .foregroundColor(Theme.textTertiary)
                .accessibilityHidden(true)
            EditTextField(
                text: model.hostBinding(id: row.id, \.port),
                placeholder: model.form.isSRV ? "n/a" : "27017",
                mono: true,
                invalid: row.error != nil,
                width: 62,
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

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing12) {
            // A profile that already selects a mechanism the bundled driver cannot perform still
            // loads, edits and saves unchanged — it simply will not connect. Saying so here beats
            // an opaque `unsupportedAuthenticationMechanism` halfway through a handshake.
            if let warning = model.authCapabilityWarning {
                ErrorBanner(text: warning)
                    .frame(maxWidth: 424, alignment: .leading)
            }

            FormRow(label: "Method") {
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
                FormRow(label: "Username") {
                    EditTextField(
                        text: model.binding(\.username),
                        placeholder: "app_rw",
                        mono: true,
                        label: "Username"
                    )
                }
            }

            if method.usesPassword {
                FormRow(label: "Password", note: "Stored in the macOS Keychain") {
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
                FormRow(label: "Auth database") {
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
                FormRow(label: "Mechanism") {
                    EditRadioRow(
                        selection: model.binding(\.authMechanism),
                        options: AuthMechanism.allCases.map { (value: $0, title: $0.title) },
                        label: "SCRAM mechanism"
                    )
                }
            }

            if method == .x509 {
                FormRow(label: "Certificate") {
                    Text(
                        "X.509 would take the client certificate from the TLS/SSL tab — the bundled "
                            + "\(DriverCapabilities.driverName) driver loads neither."
                    )
                    .font(Theme.body)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 280, alignment: .leading)
                }
            }
        }

    }
}

// MARK: - TLS/SSL

private struct TLSTab: View {

    @ObservedObject var model: ConnectionEditViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing12) {
            FormRow(label: "TLS") {
                EditCheckbox(
                    isOn: model.binding(\.tlsEnabled),
                    title: "Use TLS/SSL for this connection",
                    help: "Adds tls=true to the connection string"
                )
            }

            if model.form.tlsEnabled {
                // Only fires when the profile actually carries one of the ignored settings, so a
                // plain CA-file connection — which works — is never nagged about.
                if let warning = model.tlsCapabilityWarning {
                    ErrorBanner(text: warning)
                        .frame(maxWidth: 424, alignment: .leading)
                }

                // The one TLS control the driver honours: `tlsCAFile` becomes its trust roots.
                FormRow(label: "CA file", note: "tlsCAFile") {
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

                FormRow(label: "Client certificate", note: "tlsCertificateKeyFile — saved, not sent.") {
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

                FormRow(label: "Client key", note: "Kept beside the profile — a URI has no separate key field.") {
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

                FormRow(label: "Key passphrase", note: "Stored in the macOS Keychain") {
                    EditTextField(
                        text: model.binding(\.keyPassphrase),
                        secure: true,
                        isEnabled: DriverCapabilities.supports(.clientKeyPassphrase),
                        label: "Client key passphrase",
                        help: DriverCapabilities.unavailabilityNote(for: .clientKeyPassphrase)
                    )
                }

                FormRow(label: "Certificates") {
                    VStack(alignment: .leading, spacing: Theme.spacing4) {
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
                                .padding(.horizontal, Theme.spacing8)
                                .padding(.vertical, 3)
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

// MARK: - SSH tunnel

private struct SSHTab: View {

    @ObservedObject var model: ConnectionEditViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing12) {
            FormRow(
                label: "SSH tunnel",
                note: "SSH settings live beside the connection string — a URI cannot express them."
            ) {
                EditCheckbox(
                    isOn: model.binding(\.ssh.isEnabled),
                    title: "Connect through an SSH tunnel",
                    help: "Kalki opens the tunnel before connecting to MongoDB"
                )
            }

            if model.form.ssh.isEnabled {
                FormRow(label: "Host") {
                    EditTextField(
                        text: model.binding(\.ssh.host),
                        placeholder: "bastion.acme.io",
                        mono: true,
                        label: "SSH host"
                    )
                }

                FormRow(label: "Port") {
                    EditTextField(
                        text: Binding(
                            get: { String(model.form.ssh.port) },
                            set: { model.binding(\.ssh.port).wrappedValue = Int($0) ?? 0 }
                        ),
                        placeholder: "22",
                        mono: true,
                        invalid: !(1...65_535).contains(model.form.ssh.port),
                        width: 90,
                        label: "SSH port"
                    )
                }

                FormRow(label: "User") {
                    EditTextField(
                        text: model.binding(\.ssh.user),
                        placeholder: "deploy",
                        mono: true,
                        label: "SSH user"
                    )
                }

                FormRow(label: "Authentication") {
                    EditPopup(
                        selection: model.binding(\.ssh.authKind),
                        options: SSHConfiguration.AuthKind.allCases.map { (value: $0, title: $0.title) },
                        label: "SSH authentication"
                    )
                }

                if model.form.ssh.authKind == .password {
                    FormRow(label: "SSH password", note: "Stored in the macOS Keychain") {
                        EditTextField(
                            text: model.binding(\.sshPassword),
                            secure: true,
                            label: "SSH password"
                        )
                    }
                } else {
                    FormRow(label: "Private key") {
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

                    FormRow(label: "Key passphrase", note: "Stored in the macOS Keychain") {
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

// MARK: - Advanced

private struct AdvancedTab: View {

    @ObservedObject var model: ConnectionEditViewModel

    private var readPreferenceOptions: [(value: ReadPreference?, title: String)] {
        [(value: nil, title: "Server default")]
            + ReadPreference.allCases.map { (value: Optional($0), title: $0.title) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing12) {
            FormRow(label: "Replica set") {
                EditTextField(
                    text: model.binding(\.replicaSet),
                    placeholder: "none",
                    mono: true,
                    label: "Replica set name",
                    help: "replicaSet in the connection string"
                )
            }

            FormRow(label: "Read preference") {
                EditPopup(
                    selection: model.binding(\.readPreference),
                    options: readPreferenceOptions,
                    label: "Read preference",
                    help: "readPreference in the connection string"
                )
            }

            FormRow(label: "Connect timeout", note: "Milliseconds. Blank uses 10000.") {
                EditTextField(
                    text: model.binding(\.connectTimeoutText),
                    placeholder: "10000",
                    mono: true,
                    invalid: !model.form.connectTimeoutText.isEmpty && model.form.connectTimeoutMS == nil,
                    width: 110,
                    label: "Connect timeout in milliseconds"
                )
            }

            FormRow(label: "Socket timeout", note: "Milliseconds. Blank uses 30000.") {
                EditTextField(
                    text: model.binding(\.socketTimeoutText),
                    placeholder: "30000",
                    mono: true,
                    invalid: !model.form.socketTimeoutText.isEmpty && model.form.socketTimeoutMS == nil,
                    width: 110,
                    label: "Socket timeout in milliseconds"
                )
            }

            FormRow(label: "App name", note: "Reported to the server, so currentOp shows who is running what.") {
                EditTextField(
                    text: model.binding(\.appName),
                    placeholder: "Kalki",
                    mono: true,
                    label: "Application name"
                )
            }

            FormRow(label: "Extra parameters", note: "One key=value per line. Everything here round-trips through the string.") {
                VStack(alignment: .leading, spacing: Theme.spacing4) {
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
