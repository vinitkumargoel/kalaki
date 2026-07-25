import AppKit
import Combine
import Foundation
import SwiftUI

// MARK: - Presentation request

/// What the sheet was opened for. Any screen (welcome, manager, workspace) presents the editor
/// by publishing one of these through ``ConnectionEditorPresenter``.
struct ConnectionEditRequest: Identifiable {

    let id = UUID()

    /// The profile being edited, or `nil` for a brand-new connection.
    var profile: ConnectionProfile?

    /// A connection string to pre-fill (CONN-2 "Paste connection string").
    var prefilledURI: String?

    /// Group the new connection lands in, when opened from a group in the manager.
    var group: String?

    /// Called with the saved profile after a successful save.
    var onSaved: ((ConnectionProfile) -> Void)?

    var isNew: Bool { profile == nil }
}

/// The one entry point other screens use to open the edit sheet (＋ New / Edit everywhere).
///
/// Attach `.connectionEditSheet()` once per window root; call ``newConnection(prefilledURI:group:onSaved:)``
/// or ``edit(_:onSaved:)`` from anywhere.
@MainActor
final class ConnectionEditorPresenter: ObservableObject {

    static let shared = ConnectionEditorPresenter()

    @Published var request: ConnectionEditRequest?

    /// The window host that owns the current presentation. Every window attaches
    /// `.connectionEditSheet()`, so without this the one shared request would open a sheet in
    /// every open window at once.
    @Published private(set) var presentingHost: UUID?

    /// Hosts currently on screen, in attachment order — the fallback owner when no window is key
    /// (headless rendering, or a request raised while the app is in the background).
    private var hosts: [UUID] = []

    init() {}

    // MARK: Host arbitration

    func registerHost(_ id: UUID) {
        guard !hosts.contains(id) else { return }
        hosts.append(id)
    }

    func unregisterHost(_ id: UUID) {
        hosts.removeAll { $0 == id }
        if presentingHost == id {
            presentingHost = nil
            request = nil
        }
    }

    /// A host offers to present. The key window wins; if none is key, the first attached host
    /// takes it on the next run-loop turn.
    func claim(host id: UUID, isKeyWindow: Bool) {
        guard request != nil else {
            presentingHost = nil
            return
        }
        if isKeyWindow {
            presentingHost = id
            return
        }
        guard presentingHost == nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.request != nil, self.presentingHost == nil else { return }
            self.presentingHost = self.hosts.first
        }
    }

    func newConnection(
        prefilledURI: String? = nil,
        group: String? = nil,
        onSaved: ((ConnectionProfile) -> Void)? = nil
    ) {
        request = ConnectionEditRequest(
            profile: nil,
            prefilledURI: prefilledURI,
            group: group,
            onSaved: onSaved
        )
    }

    func edit(_ profile: ConnectionProfile, onSaved: ((ConnectionProfile) -> Void)? = nil) {
        request = ConnectionEditRequest(profile: profile, onSaved: onSaved)
    }

    func dismiss() {
        request = nil
        presentingHost = nil
    }
}

// MARK: - View model

/// Drives the edit sheet: two-way string ⇄ form sync, live connection test, validation,
/// dirty tracking and the save that writes the profile and its Keychain secrets
/// (CONN-4, CONN-5, CONN-6, STATE-3, STATE-9).
@MainActor
final class ConnectionEditViewModel: ObservableObject {

    // MARK: Published state

    @Published private(set) var form: ConnectionForm

    /// Exactly what is in the connection-string field, including text that does not parse.
    @Published private(set) var connectionStringDraft: String

    /// Parse failure for ``connectionStringDraft``. The form keeps its last good state.
    @Published private(set) var connectionStringError: MongoURIError?

    @Published var tab: ConnectionEditTab

    @Published private(set) var test: ConnectionTestState = .idle

    /// True once a save has been performed and the sheet may close.
    @Published private(set) var didSave = false

    // MARK: Collaborators

    private let profiles: ProfilesStore
    private let secrets: SecretsStore
    private let toasts: ToastCenter
    private let confirms: ConfirmCenter
    private let onSaved: ((ConnectionProfile) -> Void)?

    let isNew: Bool

    private var original: ConnectionForm
    private var testTask: Task<Void, Never>?

    // MARK: Init

    init(
        request: ConnectionEditRequest,
        profiles: ProfilesStore? = nil,
        secrets: SecretsStore? = nil,
        toasts: ToastCenter? = nil,
        confirms: ConfirmCenter? = nil,
        tab: ConnectionEditTab = .general
    ) {
        // Resolved inside the initialiser rather than as default arguments: a default argument
        // expression is evaluated in a nonisolated context, and these singletons are @MainActor.
        let profiles = profiles ?? ProfilesStore.shared
        let secrets = secrets ?? SecretsStore.shared
        self.profiles = profiles
        self.secrets = secrets
        self.toasts = toasts ?? ToastCenter.shared
        self.confirms = confirms ?? ConfirmCenter.shared
        self.onSaved = request.onSaved
        self.isNew = request.isNew

        var initial: ConnectionForm
        if let profile = request.profile {
            initial = ConnectionForm(
                profile: profile,
                password: secrets.secret(profileID: profile.id, field: .password) ?? "",
                sshPassword: secrets.secret(profileID: profile.id, field: .sshPassword) ?? "",
                keyPassphrase: secrets.secret(profileID: profile.id, field: .keyPassphrase) ?? ""
            )
        } else {
            initial = ConnectionForm()
            if let group = request.group { initial.group = group }
        }

        var pendingError: MongoURIError?
        if let pasted = request.prefilledURI?.trimmingCharacters(in: .whitespacesAndNewlines),
           !pasted.isEmpty {
            do {
                try initial.apply(connectionString: pasted)
                if initial.name.isEmpty {
                    initial.name = initial.hostRows.first?.host ?? "New connection"
                }
            } catch let error as MongoURIError {
                pendingError = error
            } catch {
                pendingError = MongoURIError(.empty)
            }
        }

        self.form = initial
        self.original = initial
        self.connectionStringDraft = pendingError == nil
            ? initial.displayConnectionString
            : (request.prefilledURI ?? initial.displayConnectionString)
        self.connectionStringError = pendingError
        self.tab = tab
    }

    deinit { testTask?.cancel() }

    // MARK: - Derived

    var title: String { isNew ? "New Connection" : "Edit Connection" }

    /// Name used by toasts and the unsaved-changes dialog.
    var displayName: String {
        let trimmed = form.name.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? "this connection" : trimmed
    }

    var isDirty: Bool { form != original }

    /// The first reason Save is unavailable, or `nil` when it is enabled.
    var saveBlockedReason: String? {
        if connectionStringError != nil { return "Fix the connection string first." }
        if let error = form.validationError { return error }
        if !isDirty { return "Nothing has changed yet." }
        return nil
    }

    var canSave: Bool { saveBlockedReason == nil }

    // MARK: - Duplicate endpoint (CONN-1)

    /// An already-saved connection pointing at the same server, database and user as this form.
    ///
    /// Advisory, never blocking: two entries for one server are legitimate — a read-only profile
    /// beside a read-write one, prod credentials beside staging. Saving the same server twice by
    /// accident is the far more common case though, so it is worth saying out loud before the
    /// list quietly fills with rows that look identical.
    var duplicateOfExistingProfile: ConnectionProfile? {
        guard connectionStringError == nil, form.validationError == nil else { return nil }
        return profiles.profileWithSameEndpoint(as: form.makeProfile())
    }

    /// The name this form will actually be saved under, after collision-resolution.
    /// Shown to the user *before* they hit Save, so a silent rename is never a surprise.
    var resolvedName: String {
        profiles.uniqueName(form.name, excluding: form.id)
    }

    /// Set when ``resolvedName`` differs from what was typed.
    var nameCollisionNotice: String? {
        let typed = form.name.trimmingCharacters(in: .whitespaces)
        let resolved = resolvedName
        guard !typed.isEmpty, resolved != typed else { return nil }
        return "A connection named “\(typed)” already exists — this one will be saved as “\(resolved)”."
    }

    // MARK: - Driver capability (GAPS.md §1.2 / §1.3)

    /// Banner text for the Authentication tab when the selected method cannot be performed.
    ///
    /// Deliberately advisory: an unsupported method never blocks Save. The persisted profile is
    /// the user's, the driver fork that will honour it is planned, and refusing to store what
    /// they chose would lose data to make a point.
    var authCapabilityWarning: String? { DriverCapabilities.selectionWarning(for: form.authMethod) }

    /// TLS settings this form carries that the driver silently drops.
    var ignoredTLSSettings: [DriverCapabilities.TLSFeature] {
        DriverCapabilities.ignoredTLSSettings(in: form)
    }

    /// Banner text for the TLS tab, or `nil` when nothing on it is being ignored.
    var tlsCapabilityWarning: String? { DriverCapabilities.warning(forIgnored: ignoredTLSSettings) }

    /// Tooltip for the Test Connection button — it works even on an unsaved, undirty form.
    var testBlockedReason: String? {
        if connectionStringError != nil { return "Fix the connection string first." }
        if form.hostRows.compactMap(\.entry).isEmpty { return "Add at least one host to test." }
        return nil
    }

    var canTest: Bool { testBlockedReason == nil && !test.isRunning }

    // MARK: - Form → string

    /// A binding that writes a form field and rebuilds the connection string (CONN-4).
    func binding<Value>(_ keyPath: WritableKeyPath<ConnectionForm, Value>) -> Binding<Value> {
        Binding(
            get: { self.form[keyPath: keyPath] },
            set: { newValue in
                self.form[keyPath: keyPath] = newValue
                self.rebuildConnectionString()
            }
        )
    }

    /// Binding for a host row field, addressed by identity so reordering cannot corrupt it.
    func hostBinding(id: UUID, _ keyPath: WritableKeyPath<ConnectionHostRow, String>) -> Binding<String> {
        Binding(
            get: { self.form.hostRows.first { $0.id == id }?[keyPath: keyPath] ?? "" },
            set: { newValue in
                guard let index = self.form.hostRows.firstIndex(where: { $0.id == id }) else { return }
                self.form.hostRows[index][keyPath: keyPath] = newValue
                self.rebuildConnectionString()
            }
        )
    }

    /// Binding for the Advanced tab's raw parameter editor: applies each edit to the URI.
    var extraOptionsBinding: Binding<String> {
        Binding(
            get: { self.form.extraOptionsDraft },
            set: { newValue in
                self.form.extraOptionsDraft = newValue
                self.form.applyExtraOptionsDraft()
                self.rebuildConnectionString()
            }
        )
    }

    func addHost() {
        form.addHostRow()
        rebuildConnectionString()
    }

    func removeHost(id: UUID) {
        form.removeHostRow(id: id)
        rebuildConnectionString()
    }

    /// Re-renders the connection string from the form and clears any stale parse error.
    func rebuildConnectionString() {
        connectionStringDraft = form.displayConnectionString
        connectionStringError = nil
        invalidateTest()
    }

    // MARK: - String → form

    var connectionStringBinding: Binding<String> {
        Binding(
            get: { self.connectionStringDraft },
            set: { self.applyConnectionString($0) }
        )
    }

    /// Parses an edited connection string into the form. A failure leaves every form field at its
    /// last good value and shows a positioned inline message (CONN-4 / STATE-3).
    func applyConnectionString(_ text: String) {
        connectionStringDraft = text
        do {
            try form.apply(connectionString: text)
            connectionStringError = nil
            invalidateTest()
        } catch let error as MongoURIError {
            connectionStringError = error
        } catch {
            connectionStringError = MongoURIError(.empty)
        }
    }

    /// Caret offset of the parse error inside the field, if it has one.
    var connectionStringErrorPosition: Int? { connectionStringError?.position }

    // MARK: - Test connection (CONN-5)

    /// A result stops describing the form as soon as the form changes.
    private func invalidateTest() {
        if case .idle = test { return }
        if test.isRunning { return }
        test = .idle
    }

    func runTest() {
        guard canTest else { return }
        testTask?.cancel()

        // Refuse before the driver does. MongoKitten answers an unimplemented mechanism with
        // `unsupportedAuthenticationMechanism` only after DNS, TCP and a full hello round trip,
        // and the panel would then read as though the *server* rejected the user (GAPS.md §1.2).
        if let blocked = DriverCapabilities.connectionFailure(for: form.authMethod) {
            test = .failure(
                ConnectionTestFailure.unsupportedMechanism(
                    form.authMethod,
                    error: blocked,
                    hostsSummary: form.hostsSummary
                )
            )
            return
        }

        let target = form.testTarget
        let secret = form.password.isEmpty ? nil : form.password
        // Mirrors the Keychain field `MongoSession` would otherwise fall back to
        // (`.sshPassword` vs `.keyPassphrase`, MongoSession.swift ~294) — but taken from the
        // form so a tunnel secret the user just typed, and has not saved yet, is actually used.
        let sshSecret: String? = {
            guard target.ssh != nil else { return nil }
            switch form.ssh.authKind {
            case .password: return form.sshPassword.isEmpty ? nil : form.sshPassword
            case .privateKey: return form.keyPassphrase.isEmpty ? nil : form.keyPassphrase
            }
        }()
        let hosts = form.hostRows.compactMap(\.entry)
        let isSRV = form.isSRV
        let hostsSummary = form.hostsSummary
        let username = form.username
        let mechanismLabel = form.mechanismLabel
        let connectTimeoutMS = target.connectTimeoutMS

        let firstHost = hosts.first.map { entry in
            entry.port.map { "\(entry.host):\($0)" } ?? entry.host
        } ?? hostsSummary
        test = .testing(ConnectionTestProgress(phase: .resolving, target: firstHost, isSRV: isSRV))

        // Captured strongly and immutably: a weak capture would be a mutable binding, which
        // Swift 6 refuses inside a concurrently-executing closure. The model is a @MainActor
        // class (so implicitly Sendable) and the extra retain lasts only until the probe returns.
        testTask = Task { [self] in
            let result = await ConnectionTestRunner.run(
                target: target,
                secret: secret,
                sshSecret: sshSecret,
                hosts: hosts,
                isSRV: isSRV,
                onPhase: { progress in
                    Task { @MainActor in
                        guard self.test.isRunning else { return }
                        self.test = .testing(progress)
                    }
                }
            )
            await MainActor.run {
                guard !Task.isCancelled else { return }
                self.apply(
                    result: result,
                    hostsSummary: hostsSummary,
                    username: username,
                    mechanismLabel: mechanismLabel,
                    connectTimeoutMS: connectTimeoutMS
                )
            }
        }
    }

    /// Turns a finished ``TestResult`` into the state the row renders. Also used by the
    /// self-tests and snapshots so the rendered copy is produced by exactly this code path.
    func apply(
        result: TestResult,
        hostsSummary: String,
        username: String,
        mechanismLabel: String,
        connectTimeoutMS: Int
    ) {
        test = ConnectionEditViewModel.state(
            for: result,
            hostsSummary: hostsSummary,
            username: username,
            mechanismLabel: mechanismLabel,
            connectTimeoutMS: connectTimeoutMS
        )
    }

    /// Pure mapping from a probe result to a rendered state (CONN-5).
    nonisolated static func state(
        for result: TestResult,
        hostsSummary: String,
        username: String,
        mechanismLabel: String,
        connectTimeoutMS: Int
    ) -> ConnectionTestState {
        if result.succeeded, let info = result.serverInfo {
            return .success(ConnectionTestSuccess(info: info, elapsedMS: result.elapsedMS))
        }
        let error = result.error ?? .server(code: nil, message: "The probe finished without a result.")
        if error == .cancelled { return .idle }
        return .failure(
            ConnectionTestFailure.make(
                error: error,
                phase: result.phaseReached,
                elapsedMS: result.elapsedMS,
                hostsSummary: hostsSummary,
                username: username,
                mechanismLabel: mechanismLabel,
                connectTimeoutMS: connectTimeoutMS
            )
        )
    }

    func cancelTest() {
        testTask?.cancel()
        testTask = nil
        test = .idle
    }

    // MARK: - File pickers (CONN-4)

    /// Opens an `NSOpenPanel` and returns the chosen path. Returns `nil` when cancelled.
    func chooseFile(prompt: String, message: String) -> String? {
        let panel = NSOpenPanel()
        panel.title = prompt
        panel.message = message
        panel.prompt = "Choose"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url.path
    }

    func pickFile(prompt: String, message: String, into keyPath: WritableKeyPath<ConnectionForm, String>) {
        guard let path = chooseFile(prompt: prompt, message: message) else { return }
        form[keyPath: keyPath] = path
        rebuildConnectionString()
    }

    func pickSSHKey() {
        guard let path = chooseFile(
            prompt: "Choose an SSH private key",
            message: "Kalki stores the path; the key itself never leaves your disk."
        ) else { return }
        form.ssh.privateKeyPath = path
        rebuildConnectionString()
    }

    // MARK: - Save (CONN-6)

    /// Writes the profile and its secrets. Returns `false` when the form is not saveable.
    @discardableResult
    func save() -> Bool {
        guard form.isValid, connectionStringError == nil else { return false }

        // Names are labels, not keys, so a collision is resolved rather than refused — but two
        // identically named rows are indistinguishable in the sidebar, so it is resolved here
        // rather than left to the user to notice. `nameCollisionNotice` has already told them.
        var profile = form.makeProfile()
        profile.name = profiles.uniqueName(profile.name, excluding: profile.id)
        profiles.upsert(profile)

        secrets.set(form.password, profileID: profile.id, field: .password)
        secrets.set(form.ssh.authKind == .password ? form.sshPassword : "", profileID: profile.id, field: .sshPassword)
        secrets.set(form.keyPassphrase, profileID: profile.id, field: .keyPassphrase)

        original = form
        didSave = true

        if let warning = secrets.lastWarning {
            toasts.warning(warning)
            secrets.clearWarning()
        } else if let storeError = profiles.lastError {
            toasts.error(storeError)
        } else {
            toasts.success("Connection “\(profile.name)” saved.")
        }
        onSaved?(profile)
        return true
    }

    // MARK: - Close guard (STATE-9)

    /// Returns `true` when the sheet may close. A dirty sheet asks first.
    func requestClose() async -> Bool {
        guard isDirty else {
            cancelTest()
            return true
        }
        switch await confirms.unsavedChanges(itemName: displayName) {
        case .save:
            guard save() else { return false }
            cancelTest()
            return true
        case .discard:
            cancelTest()
            return true
        case .cancel:
            return false
        }
    }
}
