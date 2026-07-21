import SwiftUI

/// Snapshot coverage for every state the monitoring tab owns (MON-1/2/3, STATE-1/2/3/4).
///
///     swift run Mango --snapshot .artifacts/snapshots
///
/// Registration: the integrator adds `+ MonitoringSnapshots.cases` to `Registry.snapshots`.
///
/// `ImageRenderer` is synchronous, so a snapshot cannot await a server; the states here are
/// built from fixture values fed into ``MonitoringScreen``, which is a pure function of
/// ``MonitoringViewState``. The *app* never constructs these values — the live behaviour is
/// covered by `--selftest monitoring`.
enum MonitoringSnapshots {

    static var cases: [SnapshotCase] {
        screenCases + sectionCases + dialogCases
    }

    private static let screenSize = CGSize(width: 1_180, height: 720)

    // MARK: - Fixtures

    private static let fixedNow = Date(timeIntervalSince1970: 1_784_000_000)

    private static func series(points: Int = 90) -> MonitoringSeries {
        var series = MonitoringSeries()
        for index in 0..<points {
            let wave = sin(Double(index) / 6) * 0.5 + 0.5
            series.append(
                MonitoringSample(
                    sampledAt: fixedNow.addingTimeInterval(Double(index - points) * 2),
                    intervalSeconds: 2,
                    operationsPerSecond: 240 + wave * 620,
                    insertsPerSecond: 4 + wave * 12,
                    queriesPerSecond: 90 + wave * 210,
                    updatesPerSecond: 3 + wave * 9,
                    deletesPerSecond: wave * 2,
                    getMoresPerSecond: 20 + wave * 60,
                    commandsPerSecond: 120 + wave * 330,
                    connectionsCurrent: 12 + (wave * 9).rounded(),
                    connectionsAvailable: 51_186,
                    memoryResidentMB: 396 + (wave * 42).rounded(),
                    memoryVirtualMB: 5_284,
                    networkInKBPerSecond: 14 + wave * 46,
                    networkOutKBPerSecond: 180 + wave * 640
                )
            )
        }
        return series
    }

    private static func operation(
        opid: Int,
        op: String,
        namespace: String,
        seconds: Double,
        client: String,
        appName: String?,
        type: String = "op"
    ) -> MonitoringOpRow {
        MonitoringOpRow(
            CurrentOperation(
                opid: opid,
                type: type,
                namespace: namespace,
                operation: op,
                runningSeconds: seconds,
                client: client,
                appName: appName
            ),
            sampledAt: fixedNow
        )
    }

    private static var rows: [MonitoringOpRow] {
        [
            operation(opid: 141_142, op: "query", namespace: "shop.orders", seconds: 128,
                      client: "127.0.0.1:49496", appName: "mongosh 2.9.2"),
            operation(opid: 141_207, op: "getmore", namespace: "analytics.events", seconds: 42,
                      client: "10.4.2.19:51188", appName: "Mango"),
            operation(opid: 141_301, op: "command", namespace: "shop.reviews", seconds: 12.4,
                      client: "10.4.2.31:44120", appName: "reporting-worker"),
            operation(opid: 141_355, op: "update", namespace: "shop.inventory", seconds: 6.1,
                      client: "10.4.2.44:38210", appName: nil),
            operation(opid: 141_390, op: "insert", namespace: "logs.app", seconds: 2.2,
                      client: "10.4.2.51:38904", appName: "ingest"),
            operation(opid: 141_402, op: "none", namespace: "", seconds: 0,
                      client: "10.4.2.7:52002", appName: "idle-pool", type: "idleSession"),
        ]
    }

    private static func standaloneInfo(uptime: Double = 372_045) -> ServerInfo {
        ServerInfo(
            version: "7.0.28",
            gitVersion: "0d2a9f0d2a9f0d2a9f0d2a9f0d2a9f0d2a9f0d2a",
            topology: .standalone,
            hosts: ["127.0.0.1:27017"],
            uptimeSeconds: uptime
        )
    }

    private static var replicaSetInfo: ServerInfo {
        ServerInfo(
            version: "7.0.28",
            topology: .replicaSet,
            setName: "rs0",
            primary: "127.0.0.1:27018",
            hosts: ["127.0.0.1:27018", "127.0.0.1:27019", "127.0.0.1:27020"],
            members: [
                .init(host: "127.0.0.1:27018", state: "PRIMARY"),
                .init(host: "127.0.0.1:27019", state: "SECONDARY"),
                .init(host: "127.0.0.1:27020", state: "ARBITER"),
            ],
            uptimeSeconds: 6_402
        )
    }

    private static func state(
        info: MonitoringPhase<ServerInfo> = .loaded(standaloneInfo()),
        charts: MonitoringPhase<MonitoringSeries> = .loaded(series()),
        ops: MonitoringPhase<MonitoringOpsState> = .loaded(
            MonitoringOpsState(rows: rows, totalCount: rows.count, sampledAt: fixedNow)
        ),
        isPaused: Bool = false,
        isPolling: Bool = true,
        pauseReason: MonitoringPauseReason? = nil,
        pollCount: Int = 148,
        killing: Set<Int> = [],
        readOnly: Bool = false,
        environment: String? = ConnectionEnvironment.dev.rawValue,
        name: String = "local-dev"
    ) -> MonitoringViewState {
        MonitoringViewState(
            connectionName: name,
            environmentRaw: environment,
            isReadOnly: readOnly,
            uri: "mongodb://127.0.0.1:27017",
            hostsFallback: "127.0.0.1:27017",
            info: info,
            charts: charts,
            ops: ops,
            isPaused: isPaused,
            isPolling: isPolling,
            pauseReason: pauseReason,
            lastPollAt: fixedNow,
            pollCount: pollCount,
            killingOpIDs: killing,
            now: fixedNow,
            pollIntervalSeconds: MonitoringPolling.minimumInterval
        )
    }

    private static func screen(
        _ state: MonitoringViewState,
        filter: String = "",
        onlyActive: Bool = true,
        killBlockedReason: @escaping (MonitoringOpRow) -> String? = { _ in nil }
    ) -> some View {
        MonitoringScreen(
            state: state,
            filterText: .constant(filter),
            onlyActive: .constant(onlyActive),
            actions: MonitoringActions(),
            staticRendering: true,
            killBlockedReason: killBlockedReason
        )
        .frame(width: screenSize.width, height: screenSize.height)
        .background(Theme.contentBackground)
    }

    // MARK: - Whole-tab states

    private static var screenCases: [SnapshotCase] {
        [
            SnapshotCase(name: "monitoring-loading", size: screenSize) {
                screen(state(info: .loading, charts: .loading, ops: .loading, pollCount: 0))
            },

            SnapshotCase(name: "monitoring-loaded", size: screenSize) {
                screen(state())
            },

            SnapshotCase(name: "monitoring-replica-set", size: screenSize) {
                screen(state(info: .loaded(replicaSetInfo), name: "rs0"))
            },

            SnapshotCase(name: "monitoring-paused", size: screenSize) {
                screen(state(isPaused: true, isPolling: false, pauseReason: .paused))
            },

            SnapshotCase(name: "monitoring-tab-hidden", size: screenSize) {
                screen(state(isPolling: false, pauseReason: .tabHidden))
            },

            SnapshotCase(name: "monitoring-empty-ops", size: screenSize) {
                screen(
                    state(
                        ops: .loaded(MonitoringOpsState(rows: [], totalCount: 0, sampledAt: fixedNow))
                    )
                )
            },

            SnapshotCase(name: "monitoring-ops-filtered-empty", size: screenSize) {
                screen(
                    state(
                        ops: .loaded(
                            MonitoringOpsState(rows: [], totalCount: rows.count, sampledAt: fixedNow)
                        )
                    ),
                    filter: "payments"
                )
            },

            SnapshotCase(name: "monitoring-permission-denied", size: screenSize) {
                screen(
                    state(
                        charts: .failed(.permissionDenied(
                            "not authorized on admin to execute command { serverStatus: 1 }"
                        )),
                        ops: .failed(.permissionDenied(
                            "not authorized on admin to execute command { aggregate: 1, pipeline: [ { $currentOp: {} } ] }"
                        )),
                        name: "reporting-reader"
                    )
                )
            },

            SnapshotCase(name: "monitoring-error", size: screenSize) {
                screen(
                    state(
                        info: .failed(.network("Connection reset by peer")),
                        charts: .failed(.server(code: 96, message: "operation exceeded time limit")),
                        ops: .failed(.server(code: 96, message: "operation exceeded time limit"))
                    )
                )
            },

            SnapshotCase(name: "monitoring-read-only", size: screenSize) {
                screen(
                    state(readOnly: true, environment: ConnectionEnvironment.prod.rawValue, name: "acme-prod"),
                    killBlockedReason: { _ in
                        "This connection is read-only. Killing an operation is a server mutation and is disabled."
                    }
                )
            },

            SnapshotCase(name: "monitoring-kill-in-flight", size: screenSize) {
                screen(state(killing: [141_142]))
            },
        ]
    }

    // MARK: - Individual sections

    private static var sectionCases: [SnapshotCase] {
        [
            SnapshotCase(name: "monitoring-info-card-standalone", size: CGSize(width: 900, height: 130)) {
                sectionPage {
                    MonitoringInfoCard(
                        phase: .loaded(standaloneInfo()),
                        hostsFallback: "127.0.0.1:27017",
                        retry: {}
                    )
                }
            },

            SnapshotCase(name: "monitoring-info-card-replica-set", size: CGSize(width: 900, height: 250)) {
                sectionPage {
                    MonitoringInfoCard(phase: .loaded(replicaSetInfo), retry: {})
                }
            },

            SnapshotCase(name: "monitoring-info-card-loading", size: CGSize(width: 900, height: 160)) {
                sectionPage {
                    MonitoringInfoCard(phase: .loading, retry: {})
                }
            },

            SnapshotCase(name: "monitoring-charts", size: CGSize(width: 1_060, height: 140)) {
                sectionPage {
                    HStack(alignment: .top, spacing: Theme.spacing10) {
                        ForEach(MonitoringMetric.allCases) { metric in
                            MonitoringChartCard(
                                metric: metric,
                                phase: .loaded(series()),
                                isPolling: true
                            )
                        }
                    }
                }
            },

            SnapshotCase(name: "monitoring-charts-waiting", size: CGSize(width: 1_060, height: 140)) {
                sectionPage {
                    HStack(alignment: .top, spacing: Theme.spacing10) {
                        ForEach(MonitoringMetric.allCases) { metric in
                            MonitoringChartCard(metric: metric, phase: .loading, isPolling: true)
                        }
                    }
                }
            },

            SnapshotCase(name: "monitoring-permission-panel", size: CGSize(width: 720, height: 200)) {
                sectionPage {
                    MonitoringPermissionPanel(
                        error: .permissionDenied(
                            "not authorized on admin to execute command { serverStatus: 1 }"
                        ),
                        section: .charts,
                        retry: {}
                    )
                }
            },
        ]
    }

    private static func sectionPage<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(Theme.spacing12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Theme.contentBackground)
    }

    // MARK: - STATE-4 kill confirmation

    private static var dialogCases: [SnapshotCase] {
        [
            SnapshotCase(name: "monitoring-confirm-kill-op", size: CGSize(width: 520, height: 320)) {
                sheetPage {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .destructive,
                            title: "Kill operation 141142?",
                            message: "The client running this operation receives an interrupt error and "
                                + "loses any results it had not yet read. This cannot be undone.",
                            confirmLabel: "Kill Operation",
                            countText: "opid 141142 · query shop.orders · running 2 m 08 s"
                        ) { _ in },
                        resolve: { _ in }
                    )
                }
            },

            SnapshotCase(name: "monitoring-confirm-kill-op-prod", size: CGSize(width: 520, height: 360)) {
                sheetPage {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .destructive,
                            title: "Kill operation 141142?",
                            message: "The client running this operation receives an interrupt error and "
                                + "loses any results it had not yet read. This cannot be undone.",
                            confirmLabel: "Kill Operation",
                            countText: "opid 141142 · query shop.orders · running 2 m 08 s",
                            prodWeight: true
                        ) { _ in },
                        resolve: { _ in },
                        prodUnlocked: false
                    )
                }
            },
        ]
    }

    private static func sheetPage<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(Theme.spacing20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.sheetScrim)
    }
}
