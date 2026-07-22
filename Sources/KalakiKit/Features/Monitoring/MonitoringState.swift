import Foundation

// MARK: - Section phase

/// Load state of one monitoring section (STATE-1 / STATE-2 / STATE-3).
///
/// The three sections fail independently: a user with `read` on one database but no
/// `clusterMonitor` gets a working info card and two permission panels, which is exactly what
/// the task asks for ("rest of the tab still works").
enum MonitoringPhase<Value>: Sendable where Value: Sendable {
    /// Nothing has arrived yet — skeleton, never a spinner (STATE-2).
    case loading
    case loaded(Value)
    case failed(KalakiError)

    var value: Value? {
        if case .loaded(let value) = self { return value }
        return nil
    }

    var error: KalakiError? {
        if case .failed(let error) = self { return error }
        return nil
    }

    var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }

    /// `true` for the one failure that needs a role explanation rather than a retry button.
    var isPermissionDenied: Bool {
        if case .failed(.permissionDenied) = self { return true }
        return false
    }
}

// MARK: - Operation row

/// One MON-3 row: a ``CurrentOperation`` plus the display strings the table needs.
struct MonitoringOpRow: Identifiable, Hashable, Sendable {

    var opid: Int
    /// `currentOp.type` — `op`, `idleSession`, `idleCursor`.
    var type: String
    /// `currentOp.ns`, e.g. `shop.orders`. Empty for server-internal threads.
    var namespace: String
    /// `currentOp.op` — `query`, `getmore`, `command`, `insert`, `update`, `remove`, `none`.
    var operation: String
    /// `secs_running` at the moment the poll returned.
    var runningSeconds: Double
    var client: String?
    var appName: String?
    /// When the poll that produced this row landed, so the seconds column can tick between polls.
    var sampledAt: Date

    var id: Int { opid }

    init(_ operation: CurrentOperation, sampledAt: Date) {
        self.opid = operation.opid
        self.type = operation.type
        self.namespace = operation.namespace
        self.operation = operation.operation
        self.runningSeconds = operation.runningSeconds
        self.client = operation.client
        self.appName = operation.appName
        self.sampledAt = sampledAt
    }

    /// Seconds running as of `now`, interpolated past the last poll so the column reads live.
    func liveSeconds(now: Date) -> Double {
        max(0, runningSeconds + max(0, now.timeIntervalSince(sampledAt)))
    }

    /// The type chip's text — uppercase, short.
    var typeChip: String {
        switch type {
        case "op": return operation.isEmpty ? "OP" : operation.uppercased()
        case "idleSession": return "IDLE"
        case "idleCursor": return "CURSOR"
        default: return type.uppercased()
        }
    }

    /// `true` for a chip that should read as activity rather than idle.
    var isActive: Bool { type == "op" && operation != "none" }

    /// Who is running it: app name preferred, client address as the fallback.
    var origin: String {
        switch (appName, client) {
        case let (app?, client?) where !app.isEmpty && !client.isEmpty: return "\(app) · \(client)"
        case let (app?, _) where !app.isEmpty: return app
        case let (_, client?) where !client.isEmpty: return client
        default: return "server thread"
        }
    }

    /// The truncated operation summary shown in the table's last column.
    ///
    /// Built from what `$currentOp` gives Kalaki's service layer today (`op`, `ns`, `type`).
    /// The full form goes in the row tooltip.
    var summary: String {
        var parts: [String] = []
        if !operation.isEmpty && operation != "none" { parts.append(operation) }
        if !namespace.isEmpty { parts.append(namespace) }
        if parts.isEmpty { parts.append(type) }
        return parts.joined(separator: " ")
    }

    /// Untruncated multi-line detail for the row tooltip.
    func detail(now: Date) -> String {
        [
            "opid \(opid)",
            "type \(type)\(operation.isEmpty ? "" : " · \(operation)")",
            "ns \(namespace.isEmpty ? "—" : namespace)",
            "running \(MonitoringFormat.runningTime(liveSeconds(now: now)))",
            "origin \(origin)",
        ].joined(separator: "\n")
    }

    /// Matches the MON-3 filter field against namespace, op type and origin.
    func matches(filter: String) -> Bool {
        let needle = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return true }
        let haystacks = [namespace, operation, type, origin, String(opid)]
        return haystacks.contains { $0.lowercased().contains(needle) }
    }
}

// MARK: - Ops table state

/// Everything the MON-3 table renders, including the filter outcome.
struct MonitoringOpsState: Sendable {
    /// Rows after the filter field and the "only active > 1 s" toggle.
    var rows: [MonitoringOpRow]
    /// How many rows the server returned before filtering.
    var totalCount: Int
    /// When the poll landed, so the seconds column can interpolate.
    var sampledAt: Date

    var isFiltered: Bool { rows.count != totalCount }
}

// MARK: - Whole-tab view state

/// The immutable snapshot the monitoring UI renders.
///
/// Keeping the screen a pure function of this value is what lets the snapshot harness render
/// every state — including ones a live server will not produce on demand, such as a
/// permission-denied `serverStatus` — without the views ever knowing about a session.
struct MonitoringViewState: Sendable {

    var connectionName: String
    var environmentRaw: String?
    var isReadOnly: Bool
    /// `mongodb://127.0.0.1:27017`, secret-stripped — the tab's subtitle.
    var uri: String
    /// Hosts from the profile's URI, shown when a standalone `hello` reports no `hosts` array
    /// (it only carries one for replica-set members) so the card never has to print a dash.
    var hostsFallback: String

    var info: MonitoringPhase<ServerInfo>
    var charts: MonitoringPhase<MonitoringSeries>
    var ops: MonitoringPhase<MonitoringOpsState>

    /// MON-2 pause button.
    var isPaused: Bool
    /// `true` while the 2 s loop is actually running (visible + window key + not paused).
    var isPolling: Bool
    /// Why the loop is asleep, shown next to the pause button so the pause is never a mystery.
    var pauseReason: MonitoringPauseReason?
    var lastPollAt: Date?
    /// Number of completed `serverStatus` polls — the counter the self-test asserts against to
    /// prove the loop stops when the tab is hidden.
    var pollCount: Int
    /// Opids with a kill in flight.
    var killingOpIDs: Set<Int>
    /// Clock used for the live seconds column; advanced by the model's 1 s ticker.
    var now: Date

    /// The poll interval, surfaced in the UI so the 2 s NFR budget is visible, not implied.
    var pollIntervalSeconds: Double
}

/// Why the MON-2 poll loop is not running right now.
enum MonitoringPauseReason: String, Sendable {
    case paused
    case tabHidden
    case windowInactive

    var label: String {
        switch self {
        case .paused: return "Paused"
        case .tabHidden: return "Paused — tab not visible"
        case .windowInactive: return "Paused — window not active"
        }
    }

    var help: String {
        switch self {
        case .paused:
            return "Polling is paused. Charts and operations resume on Resume."
        case .tabHidden:
            return "Kalaki only polls the server while the monitoring tab is on screen (energy budget)."
        case .windowInactive:
            return "Kalaki only polls the server while this window is the key window (energy budget)."
        }
    }
}

// MARK: - Actions

/// The closures the monitoring screen calls. A struct rather than a delegate so the snapshot
/// harness can render the screen with no live session behind it.
struct MonitoringActions {
    var refresh: () -> Void = {}
    var togglePause: () -> Void = {}
    var kill: (MonitoringOpRow) -> Void = { _ in }
    var copyNamespace: (MonitoringOpRow) -> Void = { _ in }
    var copySummary: (MonitoringOpRow) -> Void = { _ in }
    var clearFilter: () -> Void = {}
    var retryInfo: () -> Void = {}
}
