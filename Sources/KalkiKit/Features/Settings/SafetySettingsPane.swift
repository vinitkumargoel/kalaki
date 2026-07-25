import SwiftUI

/// SET-10 Safety — the pane behind Safe Mode.
///
/// Everything here ships **on**. The write-impact preview is not a setting at all: it always runs
/// before a bulk update or delete, because a client that will not tell you how many rows you are
/// about to change is the thing this app exists not to be. What is configurable is how hard the
/// confirmation is (the threshold and the PROD rule) and whether the audit log is kept.
///
/// The privacy statement at the bottom is the same promise ``WriteAuditLog`` makes in its doc
/// comment. If one changes, both change.
struct SafetySettingsPane: View {

    @ObservedObject var settings: SettingsStore
    @ObservedObject var audit: WriteAuditLog

    /// Snapshot seam: `ImageRenderer` never runs `.task`, so the pictures are handed the status
    /// a real reading would produce. The app always leaves this `nil` and reads the file.
    var previewStatus: WriteAuditStatus?

    @State private var status: WriteAuditStatus = .empty

    /// Stores are injected rather than defaulted to `.shared`: a default argument is evaluated in
    /// the caller's isolation, and both singletons are main-actor isolated.
    init(settings: SettingsStore, audit: WriteAuditLog, previewStatus: WriteAuditStatus? = nil) {
        self.settings = settings
        self.audit = audit
        self.previewStatus = previewStatus
        _status = State(initialValue: previewStatus ?? .empty)
    }

    var body: some View {
        SettingsPage(
            title: "Safety",
            subtitle: "What Kalki does before it lets you change data."
        ) {
            impactGroup
            auditGroup
        }
        .task {
            guard previewStatus == nil else { return }
            status = await audit.status()
        }
    }

    // MARK: Write impact

    private var impactGroup: some View {
        SettingsGroup(title: "Write impact") {
            SettingsBlock(separated: false) {
                VStack(alignment: .leading, spacing: Theme.spacing10) {
                    ForEach(Self.alwaysOn, id: \.self) { line in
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

            SettingsRow(
                label: "Type the name above",
                caption: thresholdCaption
            ) {
                KalkiPopup(
                    options: WriteImpactThresholdSetting.allCases,
                    selection: $settings.writeImpactThreshold,
                    title: \.title,
                    width: 220,
                    accessibilityName: "Typed confirmation threshold"
                )
            }

            SettingsRow(
                label: "Production connections",
                caption: productionCaption
            ) {
                KalkiSwitch(
                    isOn: $settings.requiresTypedConfirmationOnProduction,
                    label: "Always type the collection name on PROD",
                    help: "Demand the collection name for every bulk write on a production connection"
                )
            }
        }
    }

    /// These sentences quote the dialog verbatim, so they have to be changed whenever
    /// ``WriteImpact/impactLine`` is. Written without markdown: they are plain `String`s handed to
    /// `Text` as values, so a backticked span would render as literal backticks on screen.
    private static let alwaysOn: [String] = [
        "Before every Update Many and Delete Many, Kalki counts the matching documents and the "
            + "collection total on the server and shows you both — “Will delete 48,213 of 60,000 "
            + "documents (80%)”.",
        "If that count cannot be taken, Kalki says so and still demands the collection name. It "
            + "never proceeds quietly on a blast radius it could not measure.",
        "An empty filter always demands the collection name, however small the collection is. "
            + "A filter of { } means everything, and a blank filter box parses to { }.",
    ]

    private var thresholdCaption: String {
        switch settings.writeImpactThreshold {
        case .always:
            return "Every bulk update and delete asks you to type the collection name, whatever "
                + "the count."
        default:
            let count = SettingsActions.formatted(Int(settings.writeImpactThreshold.threshold))
            return "A bulk write that touches more than \(count) documents cannot be confirmed "
                + "until you type the collection name. Smaller writes still show the impact "
                + "preview and still need a confirmation, just not a typed one."
        }
    }

    private var productionCaption: String {
        settings.requiresTypedConfirmationOnProduction
            ? "On (the shipped default). On a connection marked PROD, every bulk update and "
                + "delete demands the collection name even when it touches a single document — "
                + "on top of the PROD banner and the 1.5 s delay every destructive dialog carries."
            : "Off. A PROD connection is treated like any other: the count threshold above is "
                + "the only typed-confirmation rule. The PROD banner and delay still apply."
    }

    // MARK: Audit log

    private var auditGroup: some View {
        SettingsGroup(title: "Write audit log") {
            SettingsRow(
                label: "Audit log",
                caption: auditCaption,
                separated: false
            ) {
                KalkiSwitch(
                    isOn: $settings.writeAuditLogEnabled,
                    label: "Record every write to a local file",
                    help: "Append one line per write to ~/Library/Application Support/Kalki/"
                        + KalkiStorage.writeAuditFileName
                )
            }

            SettingsBlock {
                VStack(alignment: .leading, spacing: Theme.spacing8) {
                    Text(statusText)
                        .font(Theme.caption)
                        .foregroundColor(Theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let error = audit.lastError {
                        Text(error)
                            .font(Theme.caption)
                            .foregroundColor(Theme.errorText)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: Theme.spacing8) {
                        SecondaryButton(
                            "Reveal in Finder",
                            help: status.exists
                                ? "Select \(KalkiStorage.writeAuditFileName) in the Finder"
                                : "Open the folder the audit log will be written to"
                        ) {
                            SettingsActions.revealWriteAuditLog(audit)
                        }
                        Button("Recheck") {
                            Task { status = await audit.status() }
                        }
                        .buttonStyle(.kalkiQuiet)
                        .help("Read the audit file's size and line count again")
                        Spacer(minLength: 0)
                    }
                }
            }

            SettingsBlock {
                VStack(alignment: .leading, spacing: Theme.spacing10) {
                    Text("What a line contains")
                        .font(Theme.controlStrong)
                        .foregroundColor(Theme.textPrimarySoft)

                    ForEach(Self.recorded, id: \.self) { line in
                        statement(line, symbol: "checkmark.circle.fill", color: Theme.successText)
                    }

                    Text("What a line never contains")
                        .font(Theme.controlStrong)
                        .foregroundColor(Theme.textPrimarySoft)
                        .padding(.top, Theme.spacing4)

                    ForEach(Self.notRecorded, id: \.self) { line in
                        statement(line, symbol: "xmark.circle.fill", color: Theme.errorText)
                    }

                    SettingsExample(
                        text: "{ status: <str>, total: { $gt: <int> } }",
                        label: "Filter, as recorded"
                    )
                }
            }
        }
    }

    private func statement(_ text: String, symbol: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.spacing8) {
            Image(systemName: symbol)
                .font(Theme.control)
                .foregroundColor(color)
                .accessibilityHidden(true)
            Text(text)
                .font(Theme.footnote)
                .foregroundColor(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private static let recorded: [String] = [
        "The time, the connection's name and environment, and the namespace it wrote to.",
        "Which operation ran, whether you had to type the collection name, and whether it "
            + "succeeded, failed or was cancelled.",
        "The shape of the filter and update — field names and operators only, with every value "
            + "replaced by its BSON type.",
        "The counts — how many documents the preview promised, how many the collection held, and "
            + "how many the server actually changed.",
    ]

    private static let notRecorded: [String] = [
        "No document contents. Not one field value, not one _id.",
        "No credentials: no connection URI, username, password or key passphrase.",
        "No server error text — a failure is recorded as a category, because a server message can "
            + "quote the value that upset it.",
    ]

    private var auditCaption: String {
        if settings.writeAuditLogEnabled {
            return "On (the shipped default). Every write Kalki performs is appended to "
                + "~/Library/Application Support/Kalki/\(KalkiStorage.writeAuditFileName). The file "
                + "is append-only, stays on this Mac, and is capped at "
                + "\(ByteCountFormatter.string(fromByteCount: Int64(audit.maxBytes), countStyle: .file)) "
                + "before it rolls over to a single kept generation — so it cannot grow without limit."
        }
        return "Off. Kalki records nothing about the writes you perform. Turning this on only "
            + "writes a file to this Mac; nothing is ever uploaded — Kalki has no server."
    }

    private var statusText: String {
        guard settings.writeAuditLogEnabled || status.exists else {
            return "No audit file at \(audit.fileURL.path)."
        }
        guard status.exists else {
            return "No audit file yet. The first write creates \(audit.fileURL.path)."
        }
        let entries = status.entryCount == 1 ? "1 write recorded" : "\(SettingsActions.formatted(status.entryCount)) writes recorded"
        let size = ByteCountFormatter.string(fromByteCount: Int64(status.totalByteCount), countStyle: .file)
        var text = "\(entries) · \(size) on disk · ceiling "
            + "\(ByteCountFormatter.string(fromByteCount: Int64(status.ceilingBytes), countStyle: .file))"
        if status.unreadableLines > 0 {
            text += " · \(status.unreadableLines) unreadable "
                + (status.unreadableLines == 1 ? "line" : "lines")
        }
        return text
    }
}

#Preview("Safety") {
    SafetySettingsPane(
        settings: SettingsStore(defaults: UserDefaults(suiteName: "com.kalkidb.preview") ?? .standard),
        audit: WriteAuditLog(
            directory: FileManager.default.temporaryDirectory,
            fileName: "preview-write-audit.jsonl",
            isEnabled: { true }
        )
    )
    .frame(width: 620, height: 900)
}
