import Combine
import Foundation

// MARK: - Rail

/// A row in the manager's left rail (design 2c): the two fixed scopes plus one per group.
enum ConnectionRailItem: Hashable, Identifiable, Sendable {
    case all
    case favorites
    case group(String)

    var id: String {
        switch self {
        case .all: return "rail.all"
        case .favorites: return "rail.favorites"
        case .group(let name): return "rail.group.\(name)"
        }
    }

    var title: String {
        switch self {
        case .all: return "All"
        case .favorites: return "Favorites"
        case .group(let name): return name
        }
    }

    /// The group this scope pins new connections to (`nil` for All / Favorites).
    var groupName: String? {
        if case .group(let name) = self { return name }
        return nil
    }
}

// MARK: - Row status

/// What the row's status area shows. Derived from the live ``SessionHub`` for the running app;
/// passed explicitly by snapshots so every state is renderable.
enum ConnectionRowStatus: Equatable, Sendable {
    /// No session for this profile.
    case idle
    /// The user pressed Open and the connect is in flight (CONN-7 `.connecting`).
    case connecting
    /// A live, open session exists.
    case connected
    /// The session dropped and is retrying with backoff.
    case reconnecting(attempt: Int)
    /// The last open attempt failed; `headline` is the CONN-5 classification.
    case failed(headline: String, detail: String)

    var isBusy: Bool {
        switch self {
        case .connecting, .reconnecting: return true
        default: return false
        }
    }

    var isConnected: Bool { self == .connected }

    /// Row label next to the dot ("connected" in the design).
    var label: String? {
        switch self {
        case .idle: return nil
        case .connecting: return "connecting…"
        case .connected: return "connected"
        case .reconnecting(let attempt): return "reconnecting \(attempt)"
        case .failed: return nil
        }
    }
}

// MARK: - Model

/// Everything the connection manager window (design 2c, CONN-3/9, IMPEX-4/5, CTX-8) does.
///
/// The model owns no data of its own: profiles come from ``ProfilesStore``, live session state
/// from ``SessionHub``, secrets from ``SecretsStore``. It republishes both stores so a single
/// `@StateObject` in the view repaints on any of them (a favourite toggled in another window, a
/// session dropping, an import completing).
@MainActor
final class ConnectionManagerModel: ObservableObject {

    // MARK: Dependencies

    let store: ProfilesStore
    let hub: SessionHub
    let secrets: SecretsStore
    let toasts: ToastCenter
    let confirms: ConfirmCenter

    /// Called with a profile id once its session is open, so the window can bring up the
    /// workspace. Set by the view (it is the only place `openWindow` is reachable).
    var onConnected: ((UUID) -> Void)?

    // MARK: Published state

    /// Toolbar search (⌘F). Filters name / URI / group / env badge live (CONN-3).
    @Published var searchText: String = ""

    /// Selected rail scope.
    @Published var rail: ConnectionRailItem = .all

    /// Selected row, which is also the ↩ / ⌫ keyboard target.
    @Published var selectedID: UUID?

    /// Profiles whose Open is in flight, so the row can show a spinner and a Cancel.
    @Published private(set) var connectingIDs: Set<UUID> = []

    /// Last classified failure per row (CONN-5), cleared on the next attempt.
    @Published private(set) var rowFailures: [UUID: RowFailure] = [:]

    /// Non-nil while the "New Group…" prompt is on screen.
    @Published var groupPrompt: GroupPrompt?

    /// One classified connect failure, ready for the row's error chip.
    struct RowFailure: Equatable, Sendable {
        var headline: String
        var detail: String
    }

    /// The "New Group…" prompt's state: the typed name plus what to do with it.
    struct GroupPrompt: Identifiable, Equatable {
        let id = UUID()
        /// Profile to move into the new group, or `nil` when creating an empty group from the rail.
        var profileID: UUID?
        var name: String = ""

        static func == (lhs: GroupPrompt, rhs: GroupPrompt) -> Bool { lhs.id == rhs.id }
    }

    // MARK: Internals

    private var connectTasks: [UUID: Task<Void, Never>] = [:]
    /// Rows whose error chip the user dismissed while the hub still holds the failed record.
    /// Cleared as soon as that record is closed, and on the next Open.
    private var dismissedFailureIDs: Set<UUID> = []
    private var cancellables: Set<AnyCancellable> = []

    // MARK: Init

    /// Collaborators default to the app-wide singletons. They are passed as optionals rather than
    /// as `= .shared` defaults because a default argument is evaluated in the *caller's* isolation,
    /// which is not the main actor.
    init(
        store: ProfilesStore? = nil,
        hub: SessionHub? = nil,
        secrets: SecretsStore? = nil,
        toasts: ToastCenter? = nil,
        confirms: ConfirmCenter? = nil
    ) {
        let store = store ?? .shared
        let hub = hub ?? .shared
        self.store = store
        self.hub = hub
        self.secrets = secrets ?? .shared
        self.toasts = toasts ?? .shared
        self.confirms = confirms ?? .shared

        // One observable object for the view: fold both stores' changes into ours.
        store.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        hub.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        selectedID = store.profiles.first?.id
    }

    /// Cancels every in-flight Open — called when the window goes away.
    func cancelAllConnects() {
        for (id, task) in connectTasks {
            task.cancel()
            connectingIDs.remove(id)
        }
        connectTasks.removeAll()
    }

    // MARK: - Rail

    /// `All`, `★ Favorites`, then one row per group, alphabetically (design 2c).
    var railItems: [ConnectionRailItem] {
        [.all, .favorites] + store.allGroups.map { ConnectionRailItem.group($0) }
    }

    /// Profiles in a rail scope, before the search filter — this is what the rail's counts show.
    func profiles(in item: ConnectionRailItem) -> [ConnectionProfile] {
        switch item {
        case .all: return store.profiles
        case .favorites: return store.profiles.filter(\.isFavorite)
        case .group(let name): return store.profiles.filter { $0.group == name }
        }
    }

    func count(for item: ConnectionRailItem) -> Int { profiles(in: item).count }

    // MARK: - List contents

    var trimmedSearch: String { searchText.trimmingCharacters(in: .whitespacesAndNewlines) }

    var isSearching: Bool { !trimmedSearch.isEmpty }

    /// The rows on screen: rail scope ∩ search. Search semantics live in `ProfilesStore.search`
    /// so the manager and the palette can never disagree about what "matches" means.
    var visibleProfiles: [ConnectionProfile] {
        let scoped = profiles(in: rail)
        guard isSearching else { return scoped }
        let matched = Set(store.search(trimmedSearch).map(\.id))
        return scoped.filter { matched.contains($0.id) }
    }

    /// True when the whole app has no saved connections — the STATE-1 empty state.
    var hasNoProfiles: Bool { store.profiles.isEmpty }

    /// True when the rail scope has rows but the search hid all of them.
    var searchFoundNothing: Bool { isSearching && visibleProfiles.isEmpty && !hasNoProfiles }

    /// True when the selected rail scope itself is empty (an empty group, or no favourites).
    var scopeIsEmpty: Bool { !hasNoProfiles && !isSearching && visibleProfiles.isEmpty }

    /// Copy for the empty scope, so the message names what the user is actually looking at.
    var scopeEmptyMessage: String {
        switch rail {
        case .all:
            return "No connections yet."
        case .favorites:
            return "No favorites yet. Click a connection's star to keep it here."
        case .group(let name):
            return "The group “\(name)” has no connections. Move one into it from a row's context menu."
        }
    }

    func clearSearch() { searchText = "" }

    // MARK: - Selection & keyboard (CONN-3 ↑↓ ↩ ⌫)

    func select(_ id: UUID?) { selectedID = id }

    var selectedProfile: ConnectionProfile? {
        guard let selectedID else { return nil }
        return store.profile(id: selectedID)
    }

    /// Moves the selection by `offset` rows, clamped, selecting the first row when nothing is
    /// selected yet. Returns `true` when it consumed the key.
    @discardableResult
    func moveSelection(by offset: Int) -> Bool {
        let rows = visibleProfiles
        guard !rows.isEmpty else { return false }
        guard let current = selectedID, let index = rows.firstIndex(where: { $0.id == current }) else {
            selectedID = offset >= 0 ? rows.first?.id : rows.last?.id
            return true
        }
        let target = min(max(index + offset, 0), rows.count - 1)
        selectedID = rows[target].id
        return true
    }

    /// Keeps the selection pointing at a row that still exists and is still visible.
    func reconcileSelection() {
        let rows = visibleProfiles
        if let selectedID, rows.contains(where: { $0.id == selectedID }) { return }
        selectedID = rows.first?.id
    }

    // MARK: - Row status (live)

    /// Row statuses pinned for rendering. Always empty in the running app — the snapshot cases
    /// use it to capture states a still image cannot otherwise reach (a live session's green dot,
    /// a connect in flight, a classified failure). Same idea as `ConfirmDialogView`'s
    /// `initialInput` / `prodUnlocked` seeds.
    var renderedStatusOverrides: [UUID: ConnectionRowStatus] = [:]

    /// Live status for a row, folding the in-flight Open, the hub's session state and the last
    /// classified failure into one value.
    func status(for id: UUID) -> ConnectionRowStatus {
        if let forced = renderedStatusOverrides[id] { return forced }
        if let failure = rowFailures[id], !connectingIDs.contains(id) {
            return .failed(headline: failure.headline, detail: failure.detail)
        }
        if connectingIDs.contains(id) { return .connecting }
        switch hub.state(id: id) {
        case .connected: return .connected
        case .connecting: return .connecting
        case .reconnecting(let attempt): return .reconnecting(attempt: attempt)
        case .error(let error):
            // A dismissed chip must not come straight back from the hub's retained record; the
            // record is being closed asynchronously right now.
            if dismissedFailureIDs.contains(id) { return .idle }
            return .failed(headline: error.headline, detail: error.errorDescription ?? error.headline)
        case .disconnected: return .idle
        }
    }

    /// Mono summary line for a row: `redactedURI · replicaSet · authMethod`, only the parts that
    /// exist (CONN-3). Masks the password when one is actually held for this profile.
    func summary(for profile: ConnectionProfile) -> String {
        var parts: [String] = [profile.displayURI(hasStoredPassword: secrets.hasSecret(profileID: profile.id))]
        if let replicaSet = profile.advanced.replicaSet, !replicaSet.isEmpty {
            parts.append(replicaSet)
        }
        if profile.ssh.isEnabled { parts.append("SSH tunnel") }
        parts.append(profile.authMethod.shortLabel)
        return parts.joined(separator: " · ")
    }

    // MARK: - Open (CONN-3 / CONN-7)

    /// Opens (or focuses) the connection: connects through ``SessionHub`` with the Keychain
    /// secret, records the use, and hands the id to the window so it can show the workspace.
    func open(_ profile: ConnectionProfile) {
        guard connectTasks[profile.id] == nil else { return }

        selectedID = profile.id
        rowFailures[profile.id] = nil
        dismissedFailureIDs.remove(profile.id)
        connectingIDs.insert(profile.id)

        let secret = secrets.secret(profileID: profile.id)
        // Honours the Settings › Connections auto-reconnect preference (CONN-7/STATE-6).
        let target = profile.mongoTarget(applying: SettingsStore.shared)

        connectTasks[profile.id] = Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.hub.connect(target, secret: secret)
                self.finishConnect(id: profile.id, failure: nil)
                self.store.touch(id: profile.id)
                self.onConnected?(profile.id)
            } catch {
                let classified = MongoErrorClassifier.classify(error)
                if case .cancelled = classified {
                    self.finishConnect(id: profile.id, failure: nil)
                } else {
                    self.finishConnect(
                        id: profile.id,
                        failure: RowFailure(
                            headline: classified.headline,
                            detail: classified.errorDescription ?? classified.headline
                        )
                    )
                }
            }
        }
    }

    private func finishConnect(id: UUID, failure: RowFailure?) {
        connectingIDs.remove(id)
        connectTasks[id] = nil
        rowFailures[id] = failure
    }

    /// Cancels an in-flight Open (the Cancel affordance on the connecting row).
    func cancelOpen(id: UUID) {
        connectTasks[id]?.cancel()
        connectTasks[id] = nil
        connectingIDs.remove(id)
        Task { await hub.close(id: id) }
    }

    /// Clears the row's error chip and forgets the hub's failed record, so the row goes back to
    /// idle immediately and a later Open starts from a clean session.
    func dismissFailure(id: UUID) {
        rowFailures[id] = nil
        guard case .error = hub.state(id: id) else { return }
        dismissedFailureIDs.insert(id)
        let hub = self.hub
        Task { @MainActor [weak self] in
            await hub.close(id: id)
            self?.dismissedFailureIDs.remove(id)
        }
    }

    /// Opens the row the keyboard is on (↩).
    func openSelected() {
        guard let profile = selectedProfile else { return }
        open(profile)
    }

    // MARK: - Favourites, duplicate, groups (CONN-9)

    func toggleFavorite(_ profile: ConnectionProfile) {
        store.toggleFavorite(id: profile.id)
    }

    func duplicate(_ profile: ConnectionProfile) {
        guard let copy = store.duplicate(id: profile.id) else { return }
        selectedID = copy.id
        toasts.success("Duplicated \(profile.name) as \(copy.name).")
    }

    /// Moves a profile into `group` (`nil` = ungrouped).
    func move(_ profile: ConnectionProfile, toGroup group: String?) {
        var updated = profile
        updated.group = group
        store.upsert(updated)
        if let group {
            toasts.success("Moved \(profile.name) to \(group).")
        } else {
            toasts.success("Removed \(profile.name) from its group.")
        }
    }

    /// Starts the "New Group…" prompt. `profile` is moved into the group once it is created.
    func beginNewGroup(for profile: ConnectionProfile?) {
        groupPrompt = GroupPrompt(profileID: profile?.id)
    }

    /// Validation for the prompt's Create button: non-empty and not already taken.
    func groupNameProblem(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Give the group a name." }
        if store.allGroups.contains(trimmed) { return "A group called “\(trimmed)” already exists." }
        return nil
    }

    /// Commits the prompt. Returns `false` (and leaves the prompt up) when the name is unusable.
    @discardableResult
    func commitGroupPrompt() -> Bool {
        guard let prompt = groupPrompt else { return false }
        let trimmed = prompt.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard groupNameProblem(trimmed) == nil else { return false }

        store.createGroup(trimmed)
        if let profileID = prompt.profileID, let profile = store.profile(id: profileID) {
            move(profile, toGroup: trimmed)
        } else {
            toasts.success("Created the group \(trimmed).")
        }
        groupPrompt = nil
        rail = .group(trimmed)
        return true
    }

    func cancelGroupPrompt() { groupPrompt = nil }

    // MARK: - Remove (CONN-9 / CONN-6 / STATE-4)

    /// Destructive removal, always confirmed, PROD-weighted for production profiles. Closes any
    /// live session, purges the Keychain items and forgets session-only secrets.
    func remove(_ profile: ConnectionProfile) async {
        let confirmed = await confirms.destructive(
            title: "Remove “\(profile.name)”?",
            message: removalMessage(for: profile),
            confirmLabel: "Remove “\(ConfirmRequest.truncatedObjectName(profile.name))”",
            countText: summary(for: profile),
            prodWeight: profile.environment.needsExtraConfirmationWeight
        )
        guard confirmed else { return }

        cancelOpen(id: profile.id)
        await hub.close(id: profile.id)
        secrets.forgetAll(profileID: profile.id)
        store.remove(id: profile.id)
        rowFailures[profile.id] = nil
        reconcileSelection()
        toasts.success("Removed \(profile.name). Its Keychain secrets were deleted.")
    }

    /// The confirmation body: says exactly what is destroyed and what is not.
    func removalMessage(for profile: ConnectionProfile) -> String {
        var message = "This deletes the saved connection from this Mac"
        if secrets.hasSecret(profileID: profile.id) {
            message += " and removes its password from the macOS Keychain"
        }
        message += ". The database itself is not touched."
        if hub.connection(id: profile.id) != nil {
            message += " Its open session will be disconnected first."
        }
        return message
    }

    /// ⌫ on the selected row.
    func removeSelected() {
        guard let profile = selectedProfile else { return }
        Task { await remove(profile) }
    }

    // MARK: - Import / export (IMPEX-4 / IMPEX-5)

    /// Imports from a Kalaki export, a `connections.json`, or a Compass favourites file, and
    /// reports the exact counts (STATE-5).
    func importProfiles(from url: URL) {
        do {
            let summary = try store.importSummary(from: url)
            reconcileSelection()
            toasts.success(Self.importMessage(summary))
        } catch {
            toasts.error("Import failed. \(error.localizedDescription)")
        }
    }

    /// Toast copy for an import: count, source format and anything skipped.
    static func importMessage(_ summary: ProfilesStore.ImportSummary) -> String {
        var text = "Imported \(ConnectionRelativeTime.plural(summary.imported, "connection"))"
        text += " from a \(summary.format.title)."
        if summary.skipped > 0 {
            text += " \(ConnectionRelativeTime.plural(summary.skipped, "entry")) skipped —"
            text += " no usable connection string."
        }
        if summary.reidentified > 0 {
            text += " \(ConnectionRelativeTime.plural(summary.reidentified, "duplicate id")) re-issued."
        }
        return text
    }

    /// Writes `ids` (empty = every profile) to `url` as secret-free Kalaki JSON.
    func export(ids: [UUID], to url: URL) {
        do {
            try store.export(ids: ids, to: url)
            let count = ids.isEmpty ? store.profiles.count : ids.count
            toasts.success(
                "Exported \(ConnectionRelativeTime.plural(count, "connection")) to "
                + "\(url.lastPathComponent). Passwords were not written to the file."
            )
        } catch {
            toasts.error("Export failed. \(error.localizedDescription)")
        }
    }

    /// Default file name for an export, so the save panel is never blank.
    func suggestedExportName(ids: [UUID]) -> String {
        if ids.count == 1, let profile = store.profile(id: ids[0]) {
            let safe = profile.name
                .components(separatedBy: CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ ")).inverted)
                .joined()
                .trimmingCharacters(in: .whitespaces)
            return (safe.isEmpty ? "connection" : safe) + ".kalaki-connections.json"
        }
        return "kalaki-connections.json"
    }

    // MARK: - Import / export commands (the rail's Import / Export… menu)

    /// `Import…` — open panel, then merge.
    func runImport() {
        guard let url = ConnectionFilePanels.chooseImportFile() else { return }
        importProfiles(from: url)
    }

    /// `Export All…` — every saved connection.
    func runExportAll() {
        guard !store.profiles.isEmpty else {
            toasts.warning("There are no connections to export yet.")
            return
        }
        guard let url = ConnectionFilePanels.chooseExportDestination(
            suggestedName: suggestedExportName(ids: []),
            message: "Passwords and private keys are never written to the file."
        ) else { return }
        export(ids: [], to: url)
    }

    /// `Export Selected…` — the rows currently in view for the chosen rail scope and search.
    func runExportVisible() {
        let ids = visibleProfiles.map(\.id)
        guard !ids.isEmpty else {
            toasts.warning("There are no connections in view to export.")
            return
        }
        guard let url = ConnectionFilePanels.chooseExportDestination(
            suggestedName: suggestedExportName(ids: ids),
            message: "Exporting \(ConnectionRelativeTime.plural(ids.count, "connection")). "
                + "Passwords and private keys are never written to the file."
        ) else { return }
        export(ids: ids, to: url)
    }

    /// `Export This Connection…` from the row context menu (CTX-8).
    func exportSingle(_ profile: ConnectionProfile) {
        guard let url = ConnectionFilePanels.chooseExportDestination(
            suggestedName: suggestedExportName(ids: [profile.id]),
            message: "Exporting “\(profile.name)”. Its password is never written to the file."
        ) else { return }
        export(ids: [profile.id], to: url)
    }

    // MARK: - Editor seam

    /// Both "＋ New" and "Edit…" route through the shared ``ConnectionEditorLaunch`` seam that the
    /// entry screens agree on, so there is exactly one door into the edit sheet (design 2d).

    /// Forces the editor affordances into a known state for rendering. `nil` in the running app,
    /// where availability is whatever the editor module registered.
    var renderedEditorAvailability: Bool?

    /// Whether "＋ New" can do anything at all.
    var canCreateConnection: Bool {
        renderedEditorAvailability ?? ConnectionEditorLaunch.isAvailable
    }

    /// `Edit…` needs a real editor: the `.newConnection` command fallback cannot carry a profile.
    var canEditConnection: Bool {
        renderedEditorAvailability ?? (ConnectionEditorLaunch.provider != nil)
    }

    /// Tooltip for the disabled New / Edit affordances.
    var editorUnavailableHelp: String { ConnectionEditorLaunch.unavailableHelp }

    /// "＋ New".
    func newConnection() {
        ConnectionEditorLaunch.present(.new(prefilledURI: nil))
    }

    /// "Edit…" on a row.
    func edit(_ profile: ConnectionProfile) {
        ConnectionEditorLaunch.present(.edit(profileID: profile.id))
    }
}
