import AppKit
import Combine
import SwiftUI

/// A modal sheet owned by the workspace window.
enum WorkspaceSheet: Identifiable, Equatable {
    case createDatabase(connectionID: UUID)
    case newCollection(key: DatabaseKey)
    case renameCollection(key: DatabaseKey, collection: String)
    case cloneCollection(key: DatabaseKey, collection: String)

    var id: String {
        switch self {
        case .createDatabase(let id): return "createDatabase:\(id)"
        case .newCollection(let key): return "newCollection:\(key.connectionID):\(key.database)"
        case .renameCollection(let key, let coll): return "rename:\(key.connectionID):\(key.database).\(coll)"
        case .cloneCollection(let key, let coll): return "clone:\(key.connectionID):\(key.database).\(coll)"
        }
    }
}

/// The workspace window's controller: tabs, sidebar, chrome state and every context-menu action
/// (SHELL-1…SHELL-5, NAV-1…NAV-5, CTX-1…CTX-4, STATE-6/7).
///
/// One instance per workspace window (SHELL-4). Sessions are shared through ``SessionHub``, so
/// two windows pointed at the same profile reuse one connection pool.
@MainActor
final class WorkspaceModel: ObservableObject, WorkspaceCoordinating {

    // MARK: Collaborators

    let sidebar: WorkspaceSidebarModel
    let tabActions = TabActionHub()

    private let hub: SessionHub
    private let profilesStore: ProfilesStore
    private let toasts: ToastCenter
    private let confirms: ConfirmCenter
    private let layoutStore: WorkspaceStateStore?

    // MARK: Published state

    @Published private(set) var tabs: [WorkspaceTab] = []
    @Published private(set) var activeTabID: UUID?
    /// Tabs whose content has been built at least once. Keeping them alive in the host is what
    /// preserves query text, page and scroll while a tab is in the background (SHELL-2).
    @Published private(set) var materialisedTabs: Set<UUID> = []

    @Published var sheet: WorkspaceSheet?
    @Published var sidebarHidden = false
    /// Set by ⌘⇧F so the filter field can take focus (NAV-2).
    @Published var filterFocusRequests = 0

    /// Live connection rows, mirrored out of ``SessionHub``.
    @Published private(set) var connectionStates: [UUID: SessionState] = [:]
    @Published private(set) var serverInfos: [UUID: ServerInfo] = [:]

    /// Long-running work started by the shell itself (clone, drop, create…).
    @Published private(set) var busyOperations: Int = 0

    /// The shell operation that has been running longest, once it crosses
    /// ``longRunningThresholdSeconds`` — STATE-8's "long ops get a cancel affordance".
    @Published private(set) var longRunningActivity: String?

    /// Determinate progress for a long shell operation, shown next to the status-bar spinner
    /// (STATE-2/STATE-8) — e.g. `Cloning shop.orders → orders_copy — 412k documents copied`.
    @Published private(set) var progressText: String?

    private var cancellables: Set<AnyCancellable> = []
    private var previousStates: [UUID: SessionState] = [:]
    private var didRestore = false

    /// In-flight shell operations, so one that overstays can be named and cancelled (STATE-8).
    private var runningOperations: [UUID: (description: String, startedAt: Date, task: Task<Void, Never>)] = [:]
    private var activityWatchTask: Task<Void, Never>?

    // MARK: Init

    /// App default: everything wired to the shared app-wide stores.
    convenience init() {
        self.init(
            hub: .shared,
            profiles: .shared,
            toasts: .shared,
            confirms: .shared,
            layoutStore: .shared
        )
    }

    init(
        hub: SessionHub,
        profiles: ProfilesStore,
        toasts: ToastCenter,
        confirms: ConfirmCenter,
        layoutStore: WorkspaceStateStore?
    ) {
        self.hub = hub
        self.profilesStore = profiles
        self.toasts = toasts
        self.confirms = confirms
        self.layoutStore = layoutStore
        self.sidebar = WorkspaceSidebarModel(hub: hub, profiles: profiles)

        observeSessions()
        observeSidebar()
        observeProfiles()
        observeActiveConnection()
    }

    // MARK: - Profiles

    var profiles: [ConnectionProfile] { profilesStore.profiles }

    func profile(_ id: UUID) -> ConnectionProfile? { profilesStore.profile(id: id) }

    /// The connection the chrome describes: the active tab's, else the sidebar selection's.
    var contextConnectionID: UUID? {
        activeTab?.target.connectionID ?? sidebar.selection?.connectionID
    }

    var contextProfile: ConnectionProfile? { contextConnectionID.flatMap(profile) }

    func state(of id: UUID) -> SessionState { connectionStates[id] ?? .disconnected }

    // MARK: - Session observation (STATE-6)

    private func observeSessions() {
        hub.$connections
            .receive(on: RunLoop.main)
            .sink { [weak self] connections in
                self?.applyConnections(connections)
            }
            .store(in: &cancellables)
        applyConnections(hub.connections)
    }

    private func applyConnections(_ connections: [SessionHub.Connection]) {
        var states: [UUID: SessionState] = [:]
        var infos: [UUID: ServerInfo] = [:]
        var names: [UUID: String] = [:]
        for connection in connections {
            states[connection.id] = connection.state
            names[connection.id] = connection.name
            if let info = connection.serverInfo { infos[connection.id] = info }
        }
        applyStates(states, names: names, serverInfos: infos)
    }

    /// Publishes a new set of session states and announces any reconnect that just succeeded
    /// (STATE-6: the banner clears and a "Reconnected" toast says so once).
    private func applyStates(
        _ states: [UUID: SessionState],
        names: [UUID: String],
        serverInfos infos: [UUID: ServerInfo]
    ) {
        for (id, state) in states {
            if case .reconnecting = previousStates[id] ?? .disconnected, state.isConnected {
                toasts.success("Reconnected to \(names[id] ?? profile(id)?.name ?? "the server").")
            }
            previousStates[id] = state
        }
        connectionStates = states
        serverInfos = infos
    }

    /// SHELL-4: the welcome window, the connection manager and the command palette all hand a
    /// connection to the workspace the same way — by setting ``SessionHub/activeConnectionID``
    /// just before the window is opened or focused. Without this observer the window opened on an
    /// empty tree with nothing selected, so "Connect" appeared to do nothing.
    private func observeActiveConnection() {
        hub.$activeConnectionID
            .receive(on: RunLoop.main)
            .compactMap { $0 }
            .sink { [weak self] id in self?.focusConnection(id) }
            .store(in: &cancellables)
        // `@Published` only fires on change, and the id is set *before* this window exists.
        if let id = hub.activeConnectionID { focusConnection(id) }
    }

    /// Reveals a connection in this window: selects it and expands it, loading its databases
    /// (connecting on demand) so the window lands inside the connection (NAV-1).
    func focusConnection(_ id: UUID) {
        guard let profile = profilesStore.profile(id: id) else { return }
        sidebar.expand(profile: profile)
        if sidebar.selection?.connectionID != id {
            sidebar.selection = .connection(id)
        }
    }

    private func observeSidebar() {
        sidebar.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    /// The sidebar draws its roots from ``profiles``, so a profile added, renamed or removed
    /// anywhere in the app has to redraw this window.
    private func observeProfiles() {
        profilesStore.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
    }

    /// The connection whose loss should raise the banner, if any (STATE-6).
    var reconnecting: (name: String, attempt: Int)? {
        guard let id = contextConnectionID,
              case .reconnecting(let attempt) = state(of: id),
              let profile = profile(id) else { return nil }
        return (profile.name, attempt)
    }

    /// STATE-3: the active connection failed and the shell should say so under the toolbar.
    var connectionError: (message: String, retryable: Bool, id: UUID)? {
        guard let id = contextConnectionID, case .error(let error) = state(of: id) else { return nil }
        return (error.errorDescription ?? error.headline, error.isRetryable, id)
    }

    // MARK: - Activity (STATE-8)

    var isBusy: Bool { busyOperations > 0 || sidebar.activeLoads > 0 }

    /// How long a shell operation may run before the status bar offers to cancel it (STATE-8).
    /// Per-instance so a self-test can watch the affordance appear without sleeping ten seconds.
    var longRunningThresholdSeconds: Double = 10

    /// Wraps a shell-owned server call: counts it as activity and routes any failure to a
    /// STATE-3 surface instead of swallowing it.
    @discardableResult
    func run(_ description: String, _ body: @escaping () async throws -> Void) -> Task<Void, Never> {
        busyOperations += 1
        let operationID = UUID()
        let task = Task { [weak self] in
            defer {
                self?.busyOperations = max(0, (self?.busyOperations ?? 1) - 1)
                self?.finishOperation(operationID)
            }
            do {
                try await body()
            } catch let error as KalkiError {
                if case .cancelled = error { return }
                self?.toasts.error("\(description) failed — \(error.errorDescription ?? error.headline)")
            } catch is CancellationError {
                // The user asked for this — STATE-5 must not report it as a failure.
            } catch {
                if Task.isCancelled { return }
                self?.toasts.error("\(description) failed — \(error.localizedDescription)")
            }
        }
        runningOperations[operationID] = (description, Date(), task)
        startActivityWatch()
        return task
    }

    private func finishOperation(_ id: UUID) {
        runningOperations.removeValue(forKey: id)
        if runningOperations.isEmpty {
            activityWatchTask?.cancel()
            activityWatchTask = nil
            longRunningActivity = nil
        } else {
            refreshLongRunningActivity()
        }
    }

    /// Polls once a second while shell work is in flight, so the Cancel affordance appears on
    /// time without a timer running in an idle window.
    private func startActivityWatch() {
        guard activityWatchTask == nil else { return }
        activityWatchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                if self.runningOperations.isEmpty { return }
                self.refreshLongRunningActivity()
            }
        }
    }

    private func refreshLongRunningActivity() {
        let now = Date()
        let overdue = runningOperations.values
            .filter { now.timeIntervalSince($0.startedAt) >= longRunningThresholdSeconds }
            .sorted { $0.startedAt < $1.startedAt }
        longRunningActivity = overdue.first?.description
    }

    /// STATE-8: cancels every shell operation that has outstayed the threshold.
    func cancelLongRunningActivity() {
        let now = Date()
        for (id, operation) in runningOperations
        where now.timeIntervalSince(operation.startedAt) >= longRunningThresholdSeconds {
            operation.task.cancel()
            runningOperations[id]?.task.cancel()
        }
        longRunningActivity = nil
    }

    // MARK: - Tabs (SHELL-2)

    var activeTab: WorkspaceTab? { tabs.first { $0.id == activeTabID } }

    var activeIndex: Int? { tabs.firstIndex { $0.id == activeTabID } }

    /// Opens the tab for `kind`/`target`, or focuses the one already showing it (NAV-3).
    func openTab(kind: TabKind, target: TabTarget, inNewTab: Bool = false) {
        guard kind.isOfferable, target.isComplete(for: kind) else { return }
        let normalised = target.normalised(for: kind)

        if !inNewTab, let existing = tabs.first(where: { $0.matches(kind: kind, target: normalised) }) {
            focus(tabID: existing.id)
            return
        }

        let isView: Bool
        if let database = normalised.database, let collection = normalised.collection {
            let key = DatabaseKey(connectionID: normalised.connectionID, database: database)
            isView = sidebar.collection(key, collection)?.isView ?? false
        } else {
            isView = false
        }

        let tab = WorkspaceTab(kind: kind, target: normalised, isView: isView)
        let insertAt = activeIndex.map { $0 + 1 } ?? tabs.count
        tabs.insert(tab, at: min(insertAt, tabs.count))
        focus(tabID: tab.id)
        persistLayout()
    }

    /// Switches the active tab to another module of the *same* collection (visual.html §9's
    /// module band).
    ///
    /// This changes the tab in place rather than opening a second one, which is the whole point
    /// of the band: §9's tab strip is one tab per collection, and the band chooses what that tab
    /// is currently showing. `openTab` is the other door — a menu item that says "Open Schema"
    /// asked for a tab, so it gets one.
    ///
    /// If some *other* tab is already showing this module for this collection, focus wins over
    /// duplication: you get taken to the tab you already have.
    func switchActiveTab(to kind: TabKind) {
        guard let index = activeIndex else { return }
        let tab = tabs[index]
        guard tab.kind != kind, kind.isOfferable else { return }
        guard kind.scope == .collection, tab.kind.scope == .collection else { return }

        let target = tab.target.normalised(for: kind)
        guard target.isComplete(for: kind) else { return }

        if let existing = tabs.first(where: { $0.id != tab.id && $0.matches(kind: kind, target: target) }) {
            focus(tabID: existing.id)
            return
        }

        tabs[index].kind = kind
        tabs[index].target = target
        // The tab keeps its identity, so it is already materialised and already focused — but the
        // chrome seam is keyed on *what the tab does*, and that just changed underneath it.
        tabActions.synchronize(tab: tab.id)
        persistLayout()
    }

    func focus(tabID: UUID) {
        guard tabs.contains(where: { $0.id == tabID }) else { return }
        activeTabID = tabID
        materialisedTabs.insert(tabID)
        tabActions.synchronize(tab: tabID)
        syncSelection(to: tabID)
        persistLayout()
    }

    /// Moves the sidebar highlight to the tab's namespace, so the two panes never disagree.
    private func syncSelection(to tabID: UUID) {
        guard let tab = tabs.first(where: { $0.id == tabID }) else { return }
        let target = tab.target
        switch (target.database, target.collection) {
        case let (database?, collection?):
            sidebar.selection = .collection(
                DatabaseKey(connectionID: target.connectionID, database: database),
                collection
            )
        case let (database?, nil):
            sidebar.selection = .database(DatabaseKey(connectionID: target.connectionID, database: database))
        default:
            sidebar.selection = .connection(target.connectionID)
        }
    }

    /// CTX-4 / ⌘W. STATE-9: a tab whose content registered a close guard gets the
    /// "Save changes to …?" dialog before it is removed, and Cancel leaves the tab open.
    func closeTab(id: UUID) {
        guard tabs.contains(where: { $0.id == id }) else { return }
        switch tabActions.closeGuardOutcome(for: id) {
        case .close:
            removeTab(id: id)
        case .confirm(let itemName, let save):
            Task { @MainActor in
                switch await self.confirms.unsavedChanges(itemName: itemName) {
                case .save:
                    if save() { self.removeTab(id: id) }
                case .discard:
                    self.removeTab(id: id)
                case .cancel:
                    break
                }
            }
        }
    }

    /// The unconditional removal `closeTab(id:)` and the bulk close commands share.
    private func removeTab(id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs.remove(at: index)
        materialisedTabs.remove(id)
        tabActions.detach(tab: id)
        if activeTabID == id {
            let next = tabs.indices.contains(index) ? tabs[index] : tabs.last
            if let next {
                // Focus rather than assign, so the sidebar highlight follows the tab that took over.
                focus(tabID: next.id)
            } else {
                activeTabID = nil
            }
        }
        persistLayout()
    }

    /// CTX-4 Close Others.
    func closeOtherTabs(keeping id: UUID) {
        for tab in tabs where tab.id != id { tabActions.detach(tab: tab.id) }
        tabs.removeAll { $0.id != id }
        materialisedTabs = materialisedTabs.intersection([id])
        if let survivor = tabs.first?.id { focus(tabID: survivor) } else { activeTabID = nil }
        persistLayout()
    }

    /// CTX-4 Close Tabs to the Right.
    func closeTabsToTheRight(of id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let doomed = tabs[(index + 1)...]
        for tab in doomed { tabActions.detach(tab: tab.id) }
        materialisedTabs.subtract(doomed.map(\.id))
        tabs.removeSubrange((index + 1)...)
        if let active = activeTabID, !tabs.contains(where: { $0.id == active }) {
            if let survivor = tabs.last?.id { focus(tabID: survivor) } else { activeTabID = nil }
        }
        persistLayout()
    }

    var hasTabsToTheRight: Bool {
        guard let index = activeIndex else { return false }
        return index < tabs.count - 1
    }

    func hasTabsToTheRight(of id: UUID) -> Bool {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return false }
        return index < tabs.count - 1
    }

    /// CTX-4 / ⌘T Duplicate Tab.
    func duplicateTab(id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        let source = tabs[index]
        let copy = WorkspaceTab(kind: source.kind, target: source.target, isView: source.isView)
        tabs.insert(copy, at: index + 1)
        focus(tabID: copy.id)
    }

    /// ⌘T: duplicate the active tab, or open one for the current sidebar selection.
    func newTab() {
        if let active = activeTabID {
            duplicateTab(id: active)
        } else if let selection = sidebar.selection {
            openTab(for: selection, inNewTab: true)
        }
    }

    var canOpenNewTab: Bool { activeTabID != nil || sidebar.selection != nil }

    func nextTab() {
        guard !tabs.isEmpty else { return }
        let index = activeIndex ?? -1
        focus(tabID: tabs[(index + 1) % tabs.count].id)
    }

    func previousTab() {
        guard !tabs.isEmpty else { return }
        let index = activeIndex ?? 0
        focus(tabID: tabs[(index - 1 + tabs.count) % tabs.count].id)
    }

    /// Drag-reorder in the tab strip.
    func moveTab(id: UUID, before targetID: UUID) {
        guard id != targetID,
              let from = tabs.firstIndex(where: { $0.id == id }),
              let to = tabs.firstIndex(where: { $0.id == targetID }) else { return }
        let tab = tabs.remove(at: from)
        tabs.insert(tab, at: from < to ? to : to)
        persistLayout()
    }

    /// Opens the natural tab for a sidebar selection (NAV-3).
    func openTab(for selection: SidebarSelection, inNewTab: Bool = false) {
        switch selection {
        case .connection(let id):
            openTab(kind: .monitoring, target: TabTarget(connectionID: id), inNewTab: inNewTab)
        case .database(let key):
            openTab(
                kind: .overview,
                target: TabTarget(connectionID: key.connectionID, database: key.database),
                inNewTab: inNewTab
            )
        case .collection(let key, let name):
            openTab(
                kind: .documents,
                target: TabTarget(connectionID: key.connectionID, database: key.database, collection: name),
                inNewTab: inNewTab
            )
        }
    }

    // MARK: - Layout persistence (SET-1)

    func layoutSnapshot() -> WorkspaceLayout {
        var layout = WorkspaceLayout()
        layout.tabs = tabs
        layout.activeTabID = activeTabID
        layout.expandedConnections = Array(sidebar.expandedConnections)
        layout.expandedDatabases = Array(sidebar.expandedDatabases)
        layout.sidebarHidden = sidebarHidden
        return layout
    }

    func persistLayout() {
        guard SettingsStore.shared.restoresWindowsAtLaunch else { return }
        layoutStore?.save(layoutSnapshot())
    }

    /// Restores tabs and expansion, then reconnects and reloads every level that was open.
    func restoreLayout(_ layout: WorkspaceLayout? = nil) {
        guard !didRestore else { return }
        didRestore = true

        let known = Set(profilesStore.profiles.map(\.id))
        let stored = (layout ?? layoutStore?.load() ?? .empty).pruned(toKnownProfiles: known)
        guard SettingsStore.shared.restoresWindowsAtLaunch || layout != nil else { return }

        tabs = stored.tabs.filter { $0.kind.isOfferable }
        activeTabID = stored.activeTabID.flatMap { id in tabs.contains { $0.id == id } ? id : nil } ?? tabs.last?.id
        if let activeTabID { materialisedTabs.insert(activeTabID) }
        sidebarHidden = stored.sidebarHidden
        sidebar.expandedConnections = Set(stored.expandedConnections)
        sidebar.expandedDatabases = Set(stored.expandedDatabases)
        if let activeTabID { syncSelection(to: activeTabID) }

        // Re-open what was open: connect, list databases, and refill every expanded database.
        for id in stored.expandedConnections {
            guard let profile = profilesStore.profile(id: id) else { continue }
            sidebar.loadDatabases(profile: profile)
        }
    }

    // MARK: - Refresh (NAV-5)

    /// Refreshes whatever the chrome currently points at, plus the active tab's own content.
    func refreshCurrent() {
        if let tab = activeTab, tabActions.canPerform(.refresh, tab: tab.id) {
            tabActions.perform(.refresh, tab: tab.id)
        }
        if let selection = sidebar.selection {
            switch selection {
            case .connection(let id):
                if let profile = profile(id) { sidebar.refresh(connection: profile) }
            case .database(let key), .collection(let key, _):
                sidebar.refresh(db: key)
            }
        } else if let id = contextConnectionID, let profile = profile(id) {
            sidebar.refresh(connection: profile)
        }
    }

    func refreshCollections(connectionID: UUID, database: String) {
        sidebar.refresh(db: DatabaseKey(connectionID: connectionID, database: database))
    }

    // MARK: - Status bar (SHELL-3)

    /// Left half: dot, `Connected · name`, env badge, RO badge.
    var statusConnectionState: StatusState {
        guard let id = contextConnectionID else { return .idle }
        switch state(of: id) {
        case .connected: return .connected
        case .connecting: return .connecting
        case .reconnecting: return .reconnecting
        case .disconnected: return .idle
        case .error: return .error
        }
    }

    var statusConnectionText: String {
        guard let profile = contextProfile else { return "No connection" }
        let state = state(of: profile.id)
        switch state {
        case .connected: return "Connected · \(profile.name)"
        case .connecting: return "Connecting · \(profile.name)"
        case .reconnecting(let attempt): return "Reconnecting (attempt \(attempt)) · \(profile.name)"
        case .disconnected: return "Disconnected · \(profile.name)"
        case .error: return "\(state.label) · \(profile.name)"
        }
    }

    /// Right half: the active tab's own status line, else a live description of the selection.
    var statusContextText: String? {
        if let text = tabActions.statusText(for: activeTabID) { return text }
        return selectionStatusText
    }

    /// Built from real `$collStats` / `listDatabases` numbers — never a placeholder.
    var selectionStatusText: String? {
        guard let selection = sidebar.selection else {
            guard let id = contextConnectionID, let info = serverInfos[id] else { return nil }
            return info.summary
        }
        switch selection {
        case .connection(let id):
            return serverInfos[id]?.summary

        case .database(let key):
            guard let database = sidebar.database(key) else { return nil }
            return Self.databaseSummary(database)

        case .collection(let key, let name):
            guard let info = sidebar.collection(key, name) else { return nil }
            if info.isView { return "\(info.name) · view" }
            guard let stats = info.stats else { return "\(info.name) · stats unavailable" }
            return "\(info.name) · \(ShortCount.text(stats.documentCount)) docs · "
                + "\(stats.indexCount) index\(stats.indexCount == 1 ? "" : "es") · "
                + ByteCount.text(stats.dataSize)
        }
    }

    /// `shop · 6 collections · 1 view · 1.57M docs · 1.24 GB data` (design 2f header).
    static func databaseSummary(_ database: SidebarDatabase) -> String {
        let collections = database.collections.filter { !$0.isView }
        let views = database.collections.filter(\.isView)
        var parts = ["\(database.name)"]
        parts.append("\(collections.count) collection\(collections.count == 1 ? "" : "s")")
        if !views.isEmpty { parts.append("\(views.count) view\(views.count == 1 ? "" : "s")") }
        let documents = collections.compactMap { $0.stats?.documentCount }.reduce(Int64(0), +)
        if !collections.isEmpty { parts.append("\(ShortCount.text(documents)) docs") }
        let data = collections.compactMap { $0.stats?.dataSize }.reduce(Int64(0), +)
        if data > 0 { parts.append("\(ByteCount.text(data)) data") }
        return parts.joined(separator: " · ")
    }

    /// Breadcrumb for the toolbar: `shop › orders` (SHELL-1).
    var breadcrumb: [String] {
        guard let context = activeTab?.target ?? sidebar.selection.map(Self.target(for:)) else { return [] }
        return [context.database, context.collection].compactMap { $0 }
    }

    static func target(for selection: SidebarSelection) -> TabTarget {
        TabTarget(
            connectionID: selection.connectionID,
            database: selection.database,
            collection: selection.collection
        )
    }

    // MARK: - Clipboard

    func copyToPasteboard(_ text: String, describedAs label: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        toasts.success("\(label) copied.")
    }

    // MARK: - CTX-1: connection actions

    func connect(_ profile: ConnectionProfile) {
        sidebar.expand(profile: profile, reload: true)
        profilesStore.touch(id: profile.id)
    }

    func disconnect(_ profile: ConnectionProfile) {
        // Close the tabs that belonged to the connection: their session is going away.
        for tab in tabs where tab.target.connectionID == profile.id { closeTab(id: tab.id) }
        run("Disconnecting from \(profile.name)") { [sidebar] in
            await sidebar.disconnect(profileID: profile.id)
        }
    }

    func copyRedactedURI(_ profile: ConnectionProfile) {
        copyToPasteboard(MongoURIRewriter.redacted(profile.uriString), describedAs: "Connection string")
    }

    func duplicate(_ profile: ConnectionProfile) {
        guard let copy = profilesStore.duplicate(id: profile.id) else {
            toasts.error("Could not duplicate \(profile.name).")
            return
        }
        toasts.success("Duplicated as “\(copy.name)”.")
    }

    func toggleFavorite(_ profile: ConnectionProfile) {
        profilesStore.toggleFavorite(id: profile.id)
        let isFavorite = profilesStore.profile(id: profile.id)?.isFavorite ?? false
        toasts.success(isFavorite ? "\(profile.name) added to favorites." : "\(profile.name) removed from favorites.")
    }

    func removeConnection(_ profile: ConnectionProfile) {
        run("Removing \(profile.name)") { [weak self] in
            guard let self else { return }
            let confirmed = await self.confirms.destructive(
                title: "Remove “\(profile.name)”?",
                message: "The saved connection and its Keychain secrets are deleted from this Mac. "
                    + "Nothing on the server is changed.",
                confirmLabel: "Remove “\(ConfirmRequest.truncatedObjectName(profile.name))”",
                prodWeight: profile.environment.needsExtraConfirmationWeight
            )
            guard confirmed else { return }
            for tab in self.tabs where tab.target.connectionID == profile.id { self.closeTab(id: tab.id) }
            await self.sidebar.disconnect(profileID: profile.id)
            self.sidebar.forget(profileID: profile.id)
            SecretsStore.shared.forgetAll(profileID: profile.id)
            self.profilesStore.remove(id: profile.id)
            self.toasts.success("Removed “\(profile.name)”.")
        }
    }

    /// CTX-1 Create Database… — MongoDB creates the database with its first collection.
    func createDatabase(profile: ConnectionProfile, name: String, firstCollection: String) {
        run("Creating database \(name)") { [weak self] in
            guard let self else { return }
            let session = try await self.sidebar.connectedSession(for: profile)
            try await session.createDatabase(name: name, firstCollection: firstCollection)
            self.sidebar.refresh(connection: profile)
            let key = DatabaseKey(connectionID: profile.id, database: name)
            self.sidebar.expand(database: key)
            self.sidebar.selection = .database(key)
            self.toasts.success("Created database “\(name)” with collection “\(firstCollection)”.")
        }
    }

    // MARK: - CTX-2: database actions

    func newCollection(key: DatabaseKey, name: String, options: CreateCollectionOptions) {
        guard let profile = profile(key.connectionID) else { return }
        run("Creating collection \(name)") { [weak self] in
            guard let self else { return }
            let session = try await self.sidebar.connectedSession(for: profile)
            try await session.createCollection(db: key.database, name: name, options: options)
            self.sidebar.refresh(db: key)
            self.sidebar.expand(database: key)
            self.sidebar.selection = .collection(key, name)
            self.toasts.success("Created collection “\(key.database).\(name)”.")
        }
    }

    /// CTX-2 Drop Database… — type-to-confirm (STATE-4).
    func dropDatabase(key: DatabaseKey) {
        guard let profile = profile(key.connectionID) else { return }
        let collectionCount = sidebar.database(key)?.collections.count ?? 0
        run("Dropping database \(key.database)") { [weak self] in
            guard let self else { return }
            let confirmed = await self.confirms.destructive(
                title: "Drop database “\(key.database)”?",
                message: "Every collection, document and index in this database is permanently deleted "
                    + "from \(profile.name). This cannot be undone.",
                confirmLabel: ConfirmRequest.dropLabel(key.database),
                countText: collectionCount > 0
                    ? "\(collectionCount) collection\(collectionCount == 1 ? "" : "s") will be deleted"
                    : nil,
                typeToConfirm: key.database,
                prodWeight: profile.environment.needsExtraConfirmationWeight
            )
            guard confirmed else { return }
            let session = try await self.sidebar.connectedSession(for: profile)
            try await session.dropDatabase(name: key.database)
            for tab in self.tabs
            where tab.target.connectionID == key.connectionID && tab.target.database == key.database {
                self.closeTab(id: tab.id)
            }
            self.sidebar.removeDatabase(key)
            self.sidebar.refresh(connection: profile)
            self.toasts.success("Dropped database “\(key.database)”.")
        }
    }

    // MARK: - CTX-3: collection actions

    func renameCollection(key: DatabaseKey, from oldName: String, to newName: String) {
        guard let profile = profile(key.connectionID) else { return }
        run("Renaming \(key.database).\(oldName)") { [weak self] in
            guard let self else { return }
            let session = try await self.sidebar.connectedSession(for: profile)
            try await session.renameCollection(db: key.database, coll: oldName, toName: newName)
            for index in self.tabs.indices
            where self.tabs[index].target.connectionID == key.connectionID
                && self.tabs[index].target.database == key.database
                && self.tabs[index].target.collection == oldName {
                self.tabs[index].target.collection = newName
            }
            self.sidebar.refresh(db: key)
            self.sidebar.selection = .collection(key, newName)
            self.toasts.success("Renamed to “\(key.database).\(newName)”.")
            self.persistLayout()
        }
    }

    /// CTX-3 Clone Collection… — server-side `$out` with a live progress toast.
    func cloneCollection(key: DatabaseKey, from source: String, to destination: String) {
        guard let profile = profile(key.connectionID) else { return }
        run("Cloning \(key.database).\(source)") { [weak self] in
            guard let self else { return }
            let session = try await self.sidebar.connectedSession(for: profile)
            let label = "Cloning \(key.database).\(source) → \(destination)"
            self.progressText = label + "…"
            defer { self.progressText = nil }
            try await session.cloneCollection(db: key.database, coll: source, toName: destination) { copied in
                Task { @MainActor [weak self] in
                    self?.progressText = "\(label) — \(ShortCount.text(copied)) documents copied"
                }
            }
            self.sidebar.refresh(db: key)
            self.sidebar.selection = .collection(key, destination)
            self.toasts.success("Cloned “\(source)” to “\(destination)”.")
        }
    }

    /// CTX-3 Delete All Documents… — the exact live count goes in the dialog (STATE-4).
    func deleteAllDocuments(key: DatabaseKey, collection: String) {
        guard let profile = profile(key.connectionID) else { return }
        run("Deleting documents in \(key.database).\(collection)") { [weak self] in
            guard let self else { return }
            let session = try await self.sidebar.connectedSession(for: profile)
            let count = try await session.countDocuments(
                db: key.database,
                coll: collection,
                filter: nil,
                timeoutMS: 5_000
            )
            let confirmed = await self.confirms.destructive(
                title: "Delete every document in “\(collection)”?",
                message: "The collection and its indexes stay; every document in it is permanently deleted "
                    + "from \(profile.name).",
                confirmLabel: count.value == 1
                    ? "Delete 1 Document"
                    : "Delete \(count.displayText) Documents",
                countText: "\(count.displayText) document\(count.value == 1 ? "" : "s") will be deleted",
                prodWeight: profile.environment.needsExtraConfirmationWeight
            )
            guard confirmed else { return }
            let result = try await session.deleteMany(db: key.database, coll: collection, filter: [:])
            self.sidebar.refresh(db: key)
            let deleted = ShortCount.exact(Int64(result.deleted))
            self.toasts.success("Deleted \(deleted) document\(result.deleted == 1 ? "" : "s").")
        }
    }

    func dropCollection(key: DatabaseKey, collection: String, isView: Bool) {
        guard let profile = profile(key.connectionID) else { return }
        let cachedCount = sidebar.collection(key, collection)?.stats?.documentCount
        run("Dropping \(key.database).\(collection)") { [weak self] in
            guard let self else { return }
            let session = try await self.sidebar.connectedSession(for: profile)
            let noun = isView ? "view" : "collection"

            // DBOV-5 / STATE-4: above the threshold the user types the collection name. The
            // sidebar has to apply the same gate as the overview table — it is the same object,
            // and the sidebar's cached stats can be stale or absent, so the count is taken live
            // whenever the cache cannot answer.
            var documentCount: Int64? = cachedCount
            if !isView, documentCount == nil {
                documentCount = try? await session.countDocuments(
                    db: key.database,
                    coll: collection,
                    filter: nil,
                    timeoutMS: 5_000
                ).value
            }
            let requiresTyping = (documentCount ?? 0) > DatabaseOverviewModel.typeToConfirmThreshold

            let confirmed = await self.confirms.destructive(
                title: "Drop \(noun) “\(collection)”?",
                message: isView
                    ? "The view definition is deleted from \(profile.name). The underlying collection is untouched."
                    : "Every document and index in this collection is permanently deleted from \(profile.name). "
                        + "This cannot be undone.",
                confirmLabel: ConfirmRequest.dropLabel(collection),
                countText: documentCount.map { "\(ShortCount.exact($0)) documents will be deleted" },
                typeToConfirm: requiresTyping ? collection : nil,
                prodWeight: profile.environment.needsExtraConfirmationWeight
            )
            guard confirmed else { return }
            try await session.dropCollection(db: key.database, coll: collection)
            for tab in self.tabs
            where tab.target.connectionID == key.connectionID
                && tab.target.database == key.database
                && tab.target.collection == collection {
                self.closeTab(id: tab.id)
            }
            self.sidebar.refresh(db: key)
            if self.sidebar.selection == .collection(key, collection) {
                self.sidebar.selection = .database(key)
            }
            self.toasts.success("Dropped \(noun) “\(collection)”.")
        }
    }

    // MARK: - Teardown

    func windowWillClose() {
        persistLayout()
        sidebar.cancelAll()
    }

    // MARK: - Harness seam

    /// Verification-harness seam: seeds the published chrome state so a snapshot case can render
    /// every status-bar / banner variant without a live server. Never called from app code.
    ///
    /// Goes through the same ``applyStates(_:names:serverInfos:)`` path the live hub uses, so a
    /// harness that steps `reconnecting → connected` sees the real STATE-6 behaviour.
    func installFixtureChrome(
        states: [UUID: SessionState],
        serverInfos: [UUID: ServerInfo] = [:],
        progressText: String? = nil,
        busyOperations: Int = 0,
        longRunningActivity: String? = nil
    ) {
        let names = Dictionary(
            uniqueKeysWithValues: states.keys.compactMap { id in profile(id).map { (id, $0.name) } }
        )
        applyStates(states, names: names, serverInfos: serverInfos)
        self.progressText = progressText
        self.busyOperations = busyOperations
        self.longRunningActivity = longRunningActivity
    }
}
