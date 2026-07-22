import AppKit
import Foundation
import SwiftUI

/// The MON-1/2/3 view model: one live `serverStatus` + `$currentOp` poll loop per monitoring tab.
///
/// Energy contract (PRD §4 "no polling loop faster than 2 s", NFR energy): the loop runs **only**
/// while the tab is the visible tab of a key window and the user has not paused it. Every other
/// state stops the loop outright rather than throttling it — ``pollCount`` is the observable
/// proof, and the self-tests assert on it.
@MainActor
final class MonitoringModel: ObservableObject, TabActions {

    /// The floor the PRD sets on any polling loop. The UI cannot go below it.
    static var minimumPollInterval: TimeInterval { MonitoringPolling.minimumInterval }

    // MARK: Dependencies

    private let session: MongoSession
    private let profile: ConnectionProfile
    private let toasts: ToastCenter
    private let confirms: ConfirmCenter
    private weak var tabHub: TabActionHub?
    private let tabID: UUID?

    /// Server poll cadence. Clamped to ``minimumPollInterval`` so no caller can make it faster.
    let pollInterval: TimeInterval

    // MARK: Published state

    /// MON-1 card.
    @Published private(set) var info: ServerInfo?
    @Published private(set) var infoError: KalakiError?

    /// MON-2 ring buffer and its independent failure.
    @Published private(set) var series = MonitoringSeries()
    @Published private(set) var chartsError: KalakiError?

    /// MON-3 rows and their independent failure.
    @Published private(set) var opRows: [MonitoringOpRow] = []
    @Published private(set) var opsError: KalakiError?
    @Published private(set) var opsLoaded = false
    @Published private(set) var opsSampledAt = Date()

    /// MON-3 filter field and "only active > 1 s" toggle.
    @Published var opsFilter = "" { didSet { publishStatus() } }
    @Published var onlyActiveOverOneSecond = true { didSet { publishStatus() } }

    /// MON-2 pause/resume.
    @Published private(set) var isPaused = false
    @Published private(set) var isTabVisible = true
    @Published private(set) var isWindowActive = true

    /// Completed `serverStatus` polls since ``start()``. The energy proof.
    @Published private(set) var pollCount = 0
    @Published private(set) var lastPollAt: Date?

    /// Opids with a kill in flight (row spinner + disabled action).
    @Published private(set) var killingOpIDs: Set<Int> = []

    /// Clock for the live running-seconds column, advanced by the 1 s ticker.
    @Published private(set) var now = Date()

    // MARK: Private

    private var previousStatus: ServerStatusSnapshot?
    private var isStarted = false
    private var pollTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var infoTask: Task<Void, Never>?

    // MARK: Init

    init(
        session: MongoSession,
        profile: ConnectionProfile,
        toasts: ToastCenter? = nil,
        confirms: ConfirmCenter? = nil,
        tabHub: TabActionHub? = nil,
        tabID: UUID? = nil,
        pollInterval: TimeInterval = MonitoringPolling.minimumInterval
    ) {
        self.session = session
        self.profile = profile
        self.toasts = toasts ?? .shared
        self.confirms = confirms ?? .shared
        self.tabHub = tabHub
        self.tabID = tabID
        self.pollInterval = max(MonitoringPolling.minimumInterval, pollInterval)
    }

    convenience init(context: TabContext) {
        self.init(
            session: context.session,
            profile: context.profile,
            tabHub: context.actions,
            tabID: context.tabID
        )
    }

    deinit {
        pollTask?.cancel()
        tickTask?.cancel()
        infoTask?.cancel()
    }

    // MARK: - Lifecycle

    /// Called when the tab's view appears. Loads the info card once and arms the loop.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        loadInfo()
        updateLoops()
        if let tabID, let tabHub { tabHub.attach(self, to: tabID) }
    }

    /// Called when the tab's view goes away for good. Cancels every server call.
    func stop() {
        isStarted = false
        infoTask?.cancel()
        infoTask = nil
        updateLoops()
    }

    func setTabVisible(_ visible: Bool) {
        guard isTabVisible != visible else { return }
        isTabVisible = visible
        updateLoops()
    }

    func setWindowActive(_ active: Bool) {
        guard isWindowActive != active else { return }
        isWindowActive = active
        updateLoops()
    }

    func togglePause() {
        isPaused.toggle()
        updateLoops()
    }

    /// `true` when the 2 s loop is allowed to run right now.
    var shouldPoll: Bool { isStarted && isTabVisible && isWindowActive && !isPaused }

    /// `nil` while polling; otherwise why it stopped, in priority order.
    var pauseReason: MonitoringPauseReason? {
        if isPaused { return .paused }
        if !isTabVisible { return .tabHidden }
        if !isWindowActive { return .windowInactive }
        return nil
    }

    /// `true` while a loop task exists — what the self-tests observe.
    var isPollLoopRunning: Bool { pollTask != nil }

    private func updateLoops() {
        if shouldPoll {
            if pollTask == nil {
                pollTask = Task { [weak self] in await self?.runPollLoop() }
            }
            if tickTask == nil {
                tickTask = Task { [weak self] in await self?.runTickLoop() }
            }
        } else {
            pollTask?.cancel()
            pollTask = nil
            tickTask?.cancel()
            tickTask = nil
        }
        publishStatus()
    }

    // MARK: - Loops

    private func runPollLoop() async {
        // The counters need two samples before a rate exists, so the first iteration is
        // deliberately immediate rather than waiting out a full interval.
        while !Task.isCancelled {
            await poll()
            if Task.isCancelled { return }
            try? await Task.sleep(nanoseconds: UInt64(pollInterval * 1_000_000_000))
        }
    }

    /// UI-only clock so the MON-3 seconds column reads live between server polls. Never touches
    /// the network, and stops with the poll loop.
    private func runTickLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if Task.isCancelled { return }
            now = Date()
        }
    }

    // MARK: - Polling

    /// One round: `serverStatus` for the charts, `$currentOp` for the table. Each half owns its
    /// own error so a permission failure in one does not blank the other.
    func poll() async {
        await pollServerStatus()
        if Task.isCancelled { return }
        await pollCurrentOps()
        if Task.isCancelled { return }
        now = Date()
        lastPollAt = now
        publishStatus()
    }

    private func pollServerStatus() async {
        do {
            let snapshot = try await session.serverStatus()
            guard !Task.isCancelled else { return }
            if let previous = previousStatus,
               let sample = MonitoringSample.between(previous, snapshot) {
                series.append(sample)
            }
            previousStatus = snapshot
            pollCount += 1
            chartsError = nil
            // Uptime is the one MON-1 field that ages; refresh it from the sample already in
            // hand instead of re-running `hello`/`buildInfo` every 2 s.
            info?.uptimeSeconds = snapshot.uptimeSeconds
        } catch {
            guard !Task.isCancelled else { return }
            let kalaki = asKalakiError(error)
            if case .cancelled = kalaki { return }
            chartsError = kalaki
            previousStatus = nil
        }
    }

    private func pollCurrentOps() async {
        do {
            let operations = try await session.currentOps()
            guard !Task.isCancelled else { return }
            let sampledAt = Date()
            opsSampledAt = sampledAt
            opRows = operations
                .map { MonitoringOpRow($0, sampledAt: sampledAt) }
                .sorted { lhs, rhs in
                    if lhs.runningSeconds != rhs.runningSeconds { return lhs.runningSeconds > rhs.runningSeconds }
                    return lhs.opid < rhs.opid
                }
            killingOpIDs.formIntersection(Set(operations.map(\.opid)))
            opsLoaded = true
            opsError = nil
        } catch {
            guard !Task.isCancelled else { return }
            let kalaki = asKalakiError(error)
            if case .cancelled = kalaki { return }
            opsError = kalaki
            opsLoaded = true
        }
    }

    /// MON-1: `hello` + `buildInfo` + `serverStatus`, once per tab (plus manual refresh).
    func loadInfo() {
        infoTask?.cancel()
        infoTask = Task { [weak self] in
            guard let self else { return }
            do {
                let loaded = try await self.session.serverInfo()
                guard !Task.isCancelled else { return }
                self.info = loaded
                self.infoError = nil
            } catch {
                guard !Task.isCancelled else { return }
                let kalaki = self.asKalakiError(error)
                if case .cancelled = kalaki { return }
                self.infoError = kalaki
            }
            self.publishStatus()
        }
    }

    /// ⌘R / toolbar ⟳ / the tab's refresh button: reload the card and take a sample immediately.
    func refresh() {
        loadInfo()
        Task { [weak self] in await self?.poll() }
    }

    private func asKalakiError(_ error: Error) -> KalakiError {
        if error is CancellationError { return .cancelled }
        if let kalaki = error as? KalakiError { return kalaki }
        return MongoErrorClassifier.classify(error)
    }

    // MARK: - Derived state

    /// Rows after the filter field and the "only active > 1 s" toggle (MON-3).
    var filteredOps: [MonitoringOpRow] {
        opRows.filter { row in
            if onlyActiveOverOneSecond {
                guard row.isActive, row.liveSeconds(now: now) > 1 else { return false }
            }
            return row.matches(filter: opsFilter)
        }
    }

    var infoPhase: MonitoringPhase<ServerInfo> {
        if let info { return .loaded(info) }
        if let infoError { return .failed(infoError) }
        return .loading
    }

    var chartsPhase: MonitoringPhase<MonitoringSeries> {
        if let chartsError { return .failed(chartsError) }
        if series.isEmpty { return .loading }
        return .loaded(series)
    }

    var opsPhase: MonitoringPhase<MonitoringOpsState> {
        if let opsError { return .failed(opsError) }
        guard opsLoaded else { return .loading }
        return .loaded(
            MonitoringOpsState(rows: filteredOps, totalCount: opRows.count, sampledAt: opsSampledAt)
        )
    }

    var viewState: MonitoringViewState {
        MonitoringViewState(
            connectionName: profile.name,
            environmentRaw: profile.environment.rawValue,
            isReadOnly: profile.isReadOnly,
            uri: profile.uriString,
            hostsFallback: profile.parsedURI?.hostsOnlyString ?? profile.uriString,
            info: infoPhase,
            charts: chartsPhase,
            ops: opsPhase,
            isPaused: isPaused,
            isPolling: shouldPoll,
            pauseReason: pauseReason,
            lastPollAt: lastPollAt,
            pollCount: pollCount,
            killingOpIDs: killingOpIDs,
            now: now,
            pollIntervalSeconds: pollInterval
        )
    }

    var actions: MonitoringActions {
        MonitoringActions(
            refresh: { [weak self] in self?.refresh() },
            togglePause: { [weak self] in self?.togglePause() },
            kill: { [weak self] row in self?.kill(row) },
            copyNamespace: { [weak self] row in self?.copyNamespace(row) },
            copySummary: { [weak self] row in self?.copySummary(row) },
            clearFilter: { [weak self] in self?.opsFilter = "" },
            retryInfo: { [weak self] in self?.loadInfo() }
        )
    }

    // MARK: - Kill Operation (MON-3, STATE-4)

    /// `nil` when the row may be killed; otherwise the tooltip explaining why not.
    func killBlockedReason(_ row: MonitoringOpRow) -> String? {
        if profile.isReadOnly {
            return "This connection is read-only. Killing an operation is a server mutation and is disabled."
        }
        if killingOpIDs.contains(row.opid) {
            return "Kill already sent for opid \(row.opid); the row disappears on the next poll."
        }
        if !row.isActive {
            return "Only an active operation can be killed. This entry is \(row.type)."
        }
        return nil
    }

    func kill(_ row: MonitoringOpRow) {
        guard killBlockedReason(row) == nil else { return }
        Task { [weak self] in await self?.performKill(row) }
    }

    private func performKill(_ row: MonitoringOpRow) async {
        let confirmed = await confirms.destructive(
            title: "Kill operation \(row.opid)?",
            message: "The client running this operation receives an interrupt error and loses "
                + "any results it had not yet read. This cannot be undone.",
            confirmLabel: "Kill \(row.opid)",
            countText: "opid \(row.opid) · \(row.summary) · running "
                + MonitoringFormat.runningTime(row.liveSeconds(now: Date())),
            prodWeight: profile.environment.needsExtraConfirmationWeight
        )
        guard confirmed else { return }

        killingOpIDs.insert(row.opid)
        do {
            try await session.killOp(row.opid)
            toasts.success("Killed operation \(row.opid)")
            await poll()
        } catch {
            killingOpIDs.remove(row.opid)
            let kalaki = asKalakiError(error)
            if case .cancelled = kalaki { return }
            toasts.error("Could not kill operation \(row.opid) — \(kalaki.localizedDescription)")
        }
    }

    // MARK: - Clipboard (row context menu)

    private func copyNamespace(_ row: MonitoringOpRow) {
        let text = row.namespace.isEmpty ? String(row.opid) : row.namespace
        copyToPasteboard(text)
        toasts.success("Copied \(text)")
    }

    private func copySummary(_ row: MonitoringOpRow) {
        copyToPasteboard(row.detail(now: now))
        toasts.success("Copied operation \(row.opid)")
    }

    /// Overridable so a self-test can assert on what a context-menu item copied without
    /// clobbering the developer's real pasteboard.
    var copyToPasteboard: (String) -> Void = { text in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: - TabActions (SHELL-1 / SHELL-3)

    var tabStatusText: String? {
        var parts: [String] = []
        if let info { parts.append("MongoDB \(info.version) · \(topologyLabel(info))") }
        if opsError != nil {
            parts.append("operations unavailable")
        } else if opsLoaded {
            let shown = filteredOps.count
            parts.append(shown == opRows.count ? "\(shown) ops" : "\(shown) of \(opRows.count) ops")
        }
        parts.append(shouldPoll ? "polling \(Int(pollInterval)) s" : (pauseReason?.label ?? "Paused"))
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    func supportedTabActions() -> Set<TabAction> { [.refresh] }

    func performTabAction(_ action: TabAction) {
        guard action == .refresh else { return }
        refresh()
    }

    private func publishStatus() {
        guard let tabID, let tabHub else { return }
        tabHub.synchronize(tab: tabID)
    }

    private func topologyLabel(_ info: ServerInfo) -> String {
        switch info.topology {
        case .standalone: return "standalone"
        case .replicaSet: return info.setName ?? "replica set"
        case .sharded: return "sharded"
        case .unknown: return "unknown topology"
        }
    }
}
