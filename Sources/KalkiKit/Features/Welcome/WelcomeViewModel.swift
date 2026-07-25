import AppKit
import Combine
import Foundation

// MARK: - Relative time

/// The compact "2 d ago" stamp on a recent-connection row (design 2a).
///
/// `RelativeDateTimeFormatter` spells this "2 days ago", which is wider than the column the
/// design allows, so the short form is produced here — pure, and unit-tested.
enum WelcomeRelativeTime {

    static func text(for date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        guard seconds >= 0 else { return "just now" }

        let minute = 60.0
        let hour = 60 * minute
        let day = 24 * hour
        let week = 7 * day
        let month = 30 * day
        let year = 365 * day

        switch seconds {
        case ..<minute: return "just now"
        case ..<hour: return "\(Int(seconds / minute)) min ago"
        case ..<day: return "\(Int(seconds / hour)) h ago"
        case ..<week: return "\(Int(seconds / day)) d ago"
        case ..<month: return "\(Int(seconds / week)) w ago"
        case ..<year: return "\(Int(seconds / month)) mo ago"
        default: return "\(Int(seconds / year)) y ago"
        }
    }

    /// Spoken form for VoiceOver, which should not have to decode "2 d ago".
    static func spoken(for date: Date, now: Date = Date()) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        return formatter.localizedString(for: date, relativeTo: now)
    }
}

// MARK: - View model

/// Everything the welcome window does (CONN-2, STATE-1, STATE-3, STATE-5).
///
/// Holds no sample data: the rows come from ``ProfilesStore``, the connection comes from
/// ``SessionHub`` and the failure text comes from the classified ``KalkiError`` the service layer
/// threw. The side-effecting edges (open a window, close this window, show a file panel, read the
/// pasteboard) are injected closures so the whole flow is exercisable from a self-test.
@MainActor
final class WelcomeViewModel: ObservableObject {

    /// Per-row connection state (STATE-2 / STATE-3).
    enum RowPhase: Equatable {
        case idle
        case connecting
        case failed(KalkiError)

        var isConnecting: Bool { self == .connecting }

        var error: KalkiError? {
            if case .failed(let error) = self { return error }
            return nil
        }
    }

    /// CONN-2: "top 5 by lastUsedAt".
    nonisolated static let recentLimit = 5

    // MARK: Published state

    @Published private(set) var recents: [ConnectionProfile] = []
    @Published var selectedID: UUID?
    @Published private(set) var phases: [UUID: RowPhase] = [:]

    /// Inline error under the "Paste connection string" button (STATE-3).
    @Published private(set) var pasteError: String?
    /// Bumped every time the paste button must shake (design 2b behaviour spec).
    @Published private(set) var shakeToken: Int = 0

    // MARK: Collaborators

    let profiles: ProfilesStore
    let secrets: SecretsStore
    let hub: SessionHub
    private let toasts: ToastCenter

    /// Reads the system pasteboard. Injected so the paste flow is testable headlessly.
    var pasteboardText: () -> String? = { NSPasteboard.general.string(forType: .string) }

    /// Chooses a file to import. Returns `nil` when the user cancels.
    var chooseImportFile: () -> URL? = { WelcomeViewModel.runImportPanel() }

    /// Opens the workspace window for a connected session.
    var openWorkspace: (UUID) -> Void = { id in WorkspaceLaunch.open(connectionID: id) }

    /// Closes the welcome window once the workspace has taken over.
    var dismissWelcome: () -> Void = { WelcomeWindow.close() }

    private var cancellables: Set<AnyCancellable> = []
    private var connectTasks: [UUID: Task<Void, Never>] = [:]

    /// Profiles that really do have a password in the Keychain, so their row can mask it.
    ///
    /// `@Published` because it is filled in one main-actor turn *after* ``recents`` — see
    /// ``resolveStoredSecrets(for:)`` for why the Keychain is not consulted inline.
    @Published private var storedSecretIDs: Set<UUID> = []

    // MARK: Init

    /// `nil` collaborators mean "the app's own" — resolved inside the initialiser, which is
    /// main-actor isolated, because a default argument would be evaluated by the caller.
    init(
        profiles: ProfilesStore? = nil,
        secrets: SecretsStore? = nil,
        hub: SessionHub? = nil,
        toasts: ToastCenter? = nil
    ) {
        let profiles = profiles ?? .shared
        self.profiles = profiles
        self.secrets = secrets ?? .shared
        self.hub = hub ?? .shared
        self.toasts = toasts ?? .shared

        apply(profiles.profiles)
        profiles.$profiles
            .dropFirst()
            .sink { [weak self] list in self?.apply(list) }
            .store(in: &cancellables)
    }

    deinit {
        for task in connectTasks.values { task.cancel() }
    }

    // MARK: - Recents

    /// The rows the window shows, newest first (CONN-2). Pure, so it can be tested directly.
    /// The ordering itself belongs to the store — see ``ProfilesStore/recency(of:)`` for why a
    /// never-used profile still ranks.
    nonisolated static func recents(
        from profiles: [ConnectionProfile],
        limit: Int = WelcomeViewModel.recentLimit
    ) -> [ConnectionProfile] {
        ProfilesStore.recents(from: profiles, limit: limit)
    }

    /// True when the window renders the empty state (design 2b, STATE-1).
    var isEmpty: Bool { recents.isEmpty }

    /// Re-reads the store. Called on appear so a profile saved in another window shows up.
    func refresh() { apply(profiles.profiles) }

    private func apply(_ list: [ConnectionProfile]) {
        let rows = Self.recents(from: list, limit: Self.recentLimit)
        recents = rows

        let liveIDs = Set(rows.map(\.id))
        phases = phases.filter { liveIDs.contains($0.key) }
        storedSecretIDs.formIntersection(liveIDs)

        // A selection that survived the refresh stays where the user put it; anything else falls
        // back to the top row.
        if selectedID.map(liveIDs.contains) != true {
            selectedID = rows.first?.id
        }

        Task { [weak self] in self?.resolveStoredSecrets(for: rows) }
    }

    /// Asks the Keychain which of `rows` has a stored password, once per refresh rather than once
    /// per render — a row body must never call `SecItemCopyMatching`.
    ///
    /// Deliberately reached through a `Task` instead of inline in ``apply(_:)``. That call is a
    /// synchronous round trip to `securityd` which can block indefinitely when the process cannot
    /// be granted Keychain authorisation, and running it inline put that wait on the path that
    /// builds the window's very first frame: the whole welcome window was gated on the Keychain
    /// answering. It also hung `--snapshot`, whose render loop is synchronous, at `shell-welcome`.
    ///
    /// Scheduling it as a follow-up main-actor turn means the rows reach the screen first and the
    /// masks arrive a turn later — imperceptible in the app, and a headless render simply never
    /// takes that turn, so it draws the unmasked URI instead of waiting forever for an answer.
    private func resolveStoredSecrets(for rows: [ConnectionProfile]) {
        storedSecretIDs = Set(rows.map(\.id).filter { secrets.hasSecret(profileID: $0) })
    }

    func phase(for id: UUID) -> RowPhase { phases[id] ?? .idle }

    /// True when this profile has a password in the Keychain, so its row renders the mask.
    func hasStoredPassword(_ id: UUID) -> Bool { storedSecretIDs.contains(id) }

    var selectedProfile: ConnectionProfile? {
        guard let selectedID else { return nil }
        return recents.first { $0.id == selectedID }
    }

    /// True when a connection attempt is in flight anywhere in the list.
    var isConnecting: Bool { phases.values.contains { $0.isConnecting } }

    // MARK: - Keyboard selection (KEY: ↑↓ then ↩)

    /// Moves the selection by `offset` rows, clamped to the list.
    func moveSelection(by offset: Int) {
        guard !recents.isEmpty else { return }
        let current = recents.firstIndex { $0.id == selectedID } ?? 0
        let next = min(max(current + offset, 0), recents.count - 1)
        selectedID = recents[next].id
    }

    func select(_ id: UUID) { selectedID = id }

    // MARK: - Connecting (CONN-2 → CONN-5 / CONN-7)

    /// The target handed to the service layer: the saved profile's form fields re-applied to its
    /// stored, password-free URI. The Keychain secret travels separately (CONN-6).
    static func target(for profile: ConnectionProfile) -> MongoTarget {
        var target = profile.mongoTarget
        target.uri = profile.resolvedURIString(password: nil)
        return target
    }

    /// ↩ on the selected row.
    func connectSelected() {
        guard let profile = selectedProfile else { return }
        connect(profile)
    }

    /// Sets a row's phase. The connect flow drives this; the snapshot harness uses it to render
    /// the connecting and failed states without waiting on a socket.
    func setPhase(_ phase: RowPhase, for id: UUID) { phases[id] = phase }

    /// Starts (or restarts) a connection attempt for one row.
    func connect(_ profile: ConnectionProfile) {
        connectTasks[profile.id]?.cancel()
        setPhase(.connecting, for: profile.id)
        connectTasks[profile.id] = Task { [weak self] in
            await self?.performConnect(profile)
        }
    }

    /// Esc — abandons an in-flight attempt without leaving the row spinning.
    func cancelConnect(_ id: UUID) {
        connectTasks[id]?.cancel()
        connectTasks[id] = nil
        if phases[id]?.isConnecting == true { phases[id] = .idle }
    }

    func cancelAllConnects() {
        for id in Array(connectTasks.keys) { cancelConnect(id) }
    }

    /// The whole connect flow, awaitable — this is what the self-tests drive.
    @discardableResult
    func performConnect(_ profile: ConnectionProfile) async -> Bool {
        phases[profile.id] = .connecting
        let secret = secrets.secret(profileID: profile.id)
        do {
            _ = try await hub.connect(Self.target(for: profile), secret: secret)
            guard !Task.isCancelled else {
                await hub.close(id: profile.id)
                phases[profile.id] = .idle
                return false
            }
            phases[profile.id] = .idle
            profiles.touch(id: profile.id)
            openWorkspace(profile.id)
            dismissWelcome()
            return true
        } catch {
            let classified = MongoErrorClassifier.classify(error)
            if classified == .cancelled || Task.isCancelled {
                phases[profile.id] = .idle
                return false
            }
            phases[profile.id] = .failed(classified)
            return false
        }
    }

    /// Clears a row's error chip — the popover's "Dismiss".
    func clearError(_ id: UUID) {
        if phases[id]?.error != nil { phases[id] = .idle }
    }

    /// "Retry" inside the error popover.
    func retry(_ id: UUID) {
        guard let profile = recents.first(where: { $0.id == id }) else { return }
        connect(profile)
    }

    // MARK: - Empty state actions (design 2b)

    /// `＋ New Connection` / `Add Connection`.
    func newConnection() {
        guard ConnectionEditorLaunch.present(.new(prefilledURI: nil)) else {
            toasts.error(ConnectionEditorLaunch.unavailableHelp)
            return
        }
    }

    /// "Paste connection string": accepts a URI from the pasteboard and pre-fills the edit sheet.
    /// Returns `true` when the pasteboard held a usable connection string.
    @discardableResult
    func pasteConnectionString() -> Bool {
        handlePasted(pasteboardText())
    }

    /// The testable half of the paste flow.
    @discardableResult
    func handlePasted(_ text: String?) -> Bool {
        let trimmed = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return failPaste("The clipboard is empty.") }

        do {
            let uri = try MongoURI(parsing: trimmed)
            guard !uri.hosts.isEmpty else {
                return failPaste("That connection string has no host.")
            }
            pasteError = nil
            guard ConnectionEditorLaunch.present(.new(prefilledURI: uri.string)) else {
                return failPaste(ConnectionEditorLaunch.unavailableHelp)
            }
            return true
        } catch let error as MongoURIError {
            return failPaste(error.message)
        } catch {
            return failPaste(error.localizedDescription)
        }
    }

    private func failPaste(_ message: String) -> Bool {
        pasteError = message
        shakeToken += 1
        return false
    }

    func clearPasteError() { pasteError = nil }

    /// "or Import… from Compass, Studio 3T, or a Kalki export" (IMPEX-4).
    func beginImport() {
        guard let url = chooseImportFile() else { return }
        importProfiles(from: url)
    }

    /// The testable half of the import flow; reports through a toast either way (STATE-5).
    @discardableResult
    func importProfiles(from url: URL) -> Int {
        do {
            let summary = try profiles.importSummary(from: url)
            refresh()
            let noun = summary.imported == 1 ? "connection" : "connections"
            var message = "Imported \(summary.imported) \(noun) from a \(summary.format.title)."
            if summary.skipped > 0 {
                message += " \(summary.skipped) entry(s) were skipped."
                toasts.warning(message)
            } else {
                toasts.success(message)
            }
            return summary.imported
        } catch {
            toasts.error("Import failed. \(error.localizedDescription)")
            return 0
        }
    }

    /// `All connections… ⌘⇧O`.
    func openConnectionManager() {
        AppActions.shared.perform(.connectionManager)
    }

    var canOpenConnectionManager: Bool {
        AppActions.shared.canPerform(.connectionManager)
    }

    // MARK: - Panels

    /// The Import… open panel. Static because it must be reachable from the default closure.
    static func runImportPanel() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Import connections"
        panel.message = "Choose a Kalki export, a Compass favorites file, or a JSON connection list."
        panel.prompt = "Import"
        panel.allowedContentTypes = [.json]
        panel.allowsOtherFileTypes = true
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}
