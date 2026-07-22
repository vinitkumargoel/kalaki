import Foundation

// MARK: - Polling budget

/// The PRD's polling floor (§4: "no polling loop faster than 2 s"), kept outside the
/// main-actor-isolated view model so it can be referenced from default arguments and from
/// nonisolated code without an isolation hop.
enum MonitoringPolling {
    /// Seconds between `serverStatus` / `$currentOp` polls.
    static let minimumInterval: TimeInterval = 2
}

// MARK: - Sample

/// One point on the MON-2 sparklines: the *rates* derived from two consecutive
/// ``ServerStatusSnapshot`` values.
///
/// `serverStatus` reports monotonic counters (`opcounters`, `network.bytesIn/Out`), so a single
/// sample says nothing useful — the first poll after a tab opens produces no sample at all, and
/// every later poll produces one by differencing against its predecessor. Gauges
/// (`connections`, `mem.resident`) are carried through unchanged.
struct MonitoringSample: Hashable, Sendable {

    /// When the *later* of the two snapshots was taken.
    var sampledAt: Date
    /// Seconds between the two snapshots the rates were derived from.
    var intervalSeconds: Double

    /// Total operations per second across all six `opcounters`.
    var operationsPerSecond: Double
    /// Per-counter breakdown, used by the card's tooltip.
    var insertsPerSecond: Double
    var queriesPerSecond: Double
    var updatesPerSecond: Double
    var deletesPerSecond: Double
    var getMoresPerSecond: Double
    var commandsPerSecond: Double

    /// `connections.current` gauge.
    var connectionsCurrent: Double
    /// `connections.available` gauge.
    var connectionsAvailable: Double

    /// `mem.resident`, megabytes.
    var memoryResidentMB: Double
    /// `mem.virtual`, megabytes.
    var memoryVirtualMB: Double

    /// `network.bytesIn` rate in kilobytes per second.
    var networkInKBPerSecond: Double
    /// `network.bytesOut` rate in kilobytes per second.
    var networkOutKBPerSecond: Double

    /// Differences two snapshots into one sample.
    ///
    /// Returns `nil` when the two snapshots are not usable as a pair: same instant (or clock
    /// skew), or a counter that went backwards, which means the server restarted between polls
    /// and the delta would be a nonsense spike.
    static func between(
        _ previous: ServerStatusSnapshot,
        _ current: ServerStatusSnapshot
    ) -> MonitoringSample? {
        let interval = current.sampledAt.timeIntervalSince(previous.sampledAt)
        guard interval > 0.05 else { return nil }
        guard current.uptimeSeconds >= previous.uptimeSeconds else { return nil }
        guard current.opcountersTotal >= previous.opcountersTotal,
              current.networkBytesIn >= previous.networkBytesIn,
              current.networkBytesOut >= previous.networkBytesOut
        else { return nil }

        func rate(_ later: Int64, _ earlier: Int64) -> Double {
            max(0, Double(later - earlier)) / interval
        }

        return MonitoringSample(
            sampledAt: current.sampledAt,
            intervalSeconds: interval,
            operationsPerSecond: rate(current.opcountersTotal, previous.opcountersTotal),
            insertsPerSecond: rate(current.opcountersInsert, previous.opcountersInsert),
            queriesPerSecond: rate(current.opcountersQuery, previous.opcountersQuery),
            updatesPerSecond: rate(current.opcountersUpdate, previous.opcountersUpdate),
            deletesPerSecond: rate(current.opcountersDelete, previous.opcountersDelete),
            getMoresPerSecond: rate(current.opcountersGetMore, previous.opcountersGetMore),
            commandsPerSecond: rate(current.opcountersCommand, previous.opcountersCommand),
            connectionsCurrent: Double(current.connectionsCurrent),
            connectionsAvailable: Double(current.connectionsAvailable),
            memoryResidentMB: Double(current.memoryResidentMB),
            memoryVirtualMB: Double(current.memoryVirtualMB),
            networkInKBPerSecond: rate(current.networkBytesIn, previous.networkBytesIn) / 1024,
            networkOutKBPerSecond: rate(current.networkBytesOut, previous.networkBytesOut) / 1024
        )
    }
}

// MARK: - Series

/// Fixed-window ring buffer of ``MonitoringSample`` values (MON-2: "5-minute ring buffer").
///
/// A value type so the view state can be diffed cheaply; trimming is by wall-clock age *and* a
/// hard capacity so a pathological clock cannot make it grow without bound.
struct MonitoringSeries: Hashable, Sendable {

    /// Five minutes, per the task's ring-buffer requirement.
    static let retentionSeconds: TimeInterval = 300

    /// 5 min ÷ 2 s poll = 150 points; the headroom absorbs a faster manual refresh.
    static let capacity = 180

    private(set) var samples: [MonitoringSample] = []

    var isEmpty: Bool { samples.isEmpty }
    var count: Int { samples.count }
    var latest: MonitoringSample? { samples.last }

    /// Wall-clock span the buffer currently covers.
    var windowSeconds: Double {
        guard let first = samples.first, let last = samples.last else { return 0 }
        return last.sampledAt.timeIntervalSince(first.sampledAt)
    }

    init(samples: [MonitoringSample] = []) {
        self.samples = samples
        trim(now: samples.last?.sampledAt ?? Date())
    }

    mutating func append(_ sample: MonitoringSample) {
        samples.append(sample)
        trim(now: sample.sampledAt)
    }

    mutating func removeAll() { samples.removeAll() }

    /// Drops everything older than the retention window and anything over capacity.
    private mutating func trim(now: Date) {
        let cutoff = now.addingTimeInterval(-Self.retentionSeconds)
        if let index = samples.firstIndex(where: { $0.sampledAt >= cutoff }), index > 0 {
            samples.removeFirst(index)
        }
        if samples.count > Self.capacity {
            samples.removeFirst(samples.count - Self.capacity)
        }
    }

    /// The plotted values for one metric line.
    func values(_ line: MonitoringMetric.Line) -> [Double] {
        samples.map(line.value)
    }
}

// MARK: - Metrics

/// The four MON-2 cards. Each owns its title, unit, lines and the way its headline number reads.
enum MonitoringMetric: String, CaseIterable, Identifiable, Sendable {
    case operations
    case connections
    case memory
    case network

    var id: String { rawValue }

    /// One plotted line inside a card.
    struct Line: Sendable {
        let label: String
        let value: @Sendable (MonitoringSample) -> Double
        /// `false` draws the muted second line (network out).
        let isPrimary: Bool
    }

    var title: String {
        switch self {
        case .operations: return "Operations"
        case .connections: return "Connections"
        case .memory: return "Resident memory"
        case .network: return "Network"
        }
    }

    var unit: String {
        switch self {
        case .operations: return "ops/s"
        case .connections: return "current"
        case .memory: return "MB"
        case .network: return "KB/s"
        }
    }

    var symbol: String {
        switch self {
        case .operations: return "bolt"
        case .connections: return "point.3.connected.trianglepath.dotted"
        case .memory: return "memorychip"
        case .network: return "arrow.up.arrow.down"
        }
    }

    /// `serverStatus` fields the card is derived from — shown in the card tooltip so the number
    /// can be cross-checked against `db.serverStatus()`.
    var sourceDescription: String {
        switch self {
        case .operations: return "Delta of serverStatus().opcounters across the poll interval."
        case .connections: return "serverStatus().connections.current and .available."
        case .memory: return "serverStatus().mem.resident (MB)."
        case .network: return "Delta of serverStatus().network.bytesIn / bytesOut."
        }
    }

    var lines: [Line] {
        switch self {
        case .operations:
            return [Line(label: "ops/s", value: { $0.operationsPerSecond }, isPrimary: true)]
        case .connections:
            return [Line(label: "current", value: { $0.connectionsCurrent }, isPrimary: true)]
        case .memory:
            return [Line(label: "resident", value: { $0.memoryResidentMB }, isPrimary: true)]
        case .network:
            return [
                Line(label: "in", value: { $0.networkInKBPerSecond }, isPrimary: true),
                Line(label: "out", value: { $0.networkOutKBPerSecond }, isPrimary: false),
            ]
        }
    }

    /// The large mono headline.
    func headline(_ sample: MonitoringSample) -> String {
        switch self {
        case .operations:
            return MonitoringFormat.rate(sample.operationsPerSecond)
        case .connections:
            return MonitoringFormat.count(sample.connectionsCurrent)
        case .memory:
            return MonitoringFormat.count(sample.memoryResidentMB)
        case .network:
            return MonitoringFormat.rate(sample.networkInKBPerSecond)
                + " / " + MonitoringFormat.rate(sample.networkOutKBPerSecond)
        }
    }

    /// The small grey line under the headline.
    func caption(_ sample: MonitoringSample) -> String {
        switch self {
        case .operations:
            return "q \(MonitoringFormat.rate(sample.queriesPerSecond))"
                + " · c \(MonitoringFormat.rate(sample.commandsPerSecond))"
                + " · w \(MonitoringFormat.rate(sample.insertsPerSecond + sample.updatesPerSecond + sample.deletesPerSecond))"
        case .connections:
            return "\(MonitoringFormat.count(sample.connectionsAvailable)) available"
        case .memory:
            return "\(MonitoringFormat.count(sample.memoryVirtualMB)) MB virtual"
        case .network:
            return "in / out"
        }
    }

    /// Spoken description for VoiceOver (NFR-2).
    func accessibilityText(_ sample: MonitoringSample?) -> String {
        guard let sample else { return "\(title): waiting for the first sample." }
        return "\(title): \(headline(sample)) \(unit). \(caption(sample))."
    }
}

// MARK: - Formatting

/// Number and duration formatting for the monitoring tab. Mono digits everywhere, per PRD §3.1.
enum MonitoringFormat {

    /// `1,284` · `12.4` · `0.8` — a rate, kept to three significant-ish digits.
    static func rate(_ value: Double) -> String {
        if value >= 1_000 { return integer(value.rounded()) }
        if value >= 100 { return String(format: "%.0f", value) }
        if value >= 10 { return String(format: "%.1f", value) }
        return String(format: "%.2f", value)
    }

    /// Whole-number gauge with thousands separators.
    static func count(_ value: Double) -> String { integer(value.rounded()) }

    static func integer(_ value: Double) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.maximumFractionDigits = 0
        return formatter.string(from: NSNumber(value: value)) ?? String(Int(value))
    }

    /// `3 d 4 h 12 m` · `18 m 04 s` — humanised `serverStatus().uptime` (MON-1).
    static func uptime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int(seconds.rounded())
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        let secs = total % 60
        if days > 0 { return "\(days) d \(hours) h \(minutes) m" }
        if hours > 0 { return "\(hours) h \(minutes) m" }
        if minutes > 0 { return String(format: "%d m %02d s", minutes, secs) }
        return "\(secs) s"
    }

    /// `12.4 s` · `1 m 04 s` — how long an operation in the MON-3 table has been running.
    static func runningTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0.0 s" }
        if seconds < 60 { return String(format: "%.1f s", seconds) }
        let total = Int(seconds)
        return String(format: "%d m %02d s", total / 60, total % 60)
    }
}
