import SwiftUI

/// The monitoring tab, rendered as a pure function of ``MonitoringViewState``.
///
/// Keeping the screen stateless is what lets the snapshot harness capture states a live server
/// will not produce to order — a `serverStatus` permission failure, an empty ops table on a busy
/// box, a read-only profile — without any view ever holding a session.
struct MonitoringScreen: View {

    let state: MonitoringViewState
    @Binding var filterText: String
    @Binding var onlyActive: Bool
    let actions: MonitoringActions
    /// Snapshot mode: text fields render as labels (`ImageRenderer` cannot rasterise editors).
    var staticRendering = false
    /// Per-row Kill Operation gate; `nil` means the row may be killed.
    var killBlockedReason: (MonitoringOpRow) -> String? = { _ in nil }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)

            VStack(spacing: Theme.spacing12) {
                MonitoringInfoCard(
                    phase: state.info,
                    hostsFallback: state.hostsFallback,
                    retry: actions.retryInfo
                )
                charts
                MonitoringOpsTable(
                    state: state.ops,
                    now: state.now,
                    killingOpIDs: state.killingOpIDs,
                    isReadOnly: state.isReadOnly,
                    filterText: $filterText,
                    onlyActive: $onlyActive,
                    actions: actions,
                    staticRendering: staticRendering,
                    killBlockedReason: killBlockedReason
                )
                .frame(maxHeight: .infinity)
            }
            .padding(Theme.spacing12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Theme.contentBackground)
    }

    // MARK: Header

    private var headerBar: some View {
        HStack(spacing: Theme.spacing8) {
            Image(systemName: "waveform.path.ecg")
                .font(Theme.control)
                .foregroundColor(Theme.accent)
                .accessibilityHidden(true)

            Text(state.connectionName)
                .font(Theme.title)
                .foregroundColor(Theme.textPrimary)
                .lineLimit(1)

            if let badge = EnvBadge(rawEnvironment: state.environmentRaw) { badge }
            if state.isReadOnly { ReadOnlyBadge() }

            MonoText(state.uri, color: Theme.textSecondarySoft, size: 10.5)
                .frame(maxWidth: 320, alignment: .leading)

            Spacer(minLength: Theme.spacing12)

            pollStatus

            SecondaryButton(
                state.isPaused ? "Resume" : "Pause",
                help: state.isPaused
                    ? "Resume the 2 second serverStatus and currentOp poll."
                    : "Stop polling the server. The charts hold their last 5 minutes.",
                action: actions.togglePause
            )

            SecondaryButton(
                "Refresh",
                command: .refresh,
                help: "Re-read server information and take a sample now.",
                action: actions.refresh
            )
        }
        .padding(.horizontal, Theme.spacing12)
        .frame(height: Theme.toolbarHeight)
        .background(Theme.toolbarBackground)
    }

    private var pollStatus: some View {
        HStack(spacing: Theme.spacing6) {
            Circle()
                .fill(state.isPolling ? Theme.statusConnected : Theme.statusIdle)
                .frame(width: Theme.statusDotSizeSmall, height: Theme.statusDotSizeSmall)
                .accessibilityHidden(true)
            Text(pollStatusText)
                .font(Theme.caption)
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
        }
        .help(pollStatusHelp)
        .accessibilityLabel(pollStatusText)
    }

    private var pollStatusText: String {
        if let reason = state.pauseReason { return reason.label }
        return "Polling every \(Int(state.pollIntervalSeconds)) s · \(state.pollCount) samples"
    }

    private var pollStatusHelp: String {
        state.pauseReason?.help
            ?? "Kalaki polls serverStatus and $currentOp every "
                + "\(Int(state.pollIntervalSeconds)) seconds while this tab is visible in the key window."
    }

    // MARK: Charts

    @ViewBuilder
    private var charts: some View {
        if case .failed(let error) = state.charts {
            MonitoringPermissionPanel(error: error, section: .charts, retry: actions.refresh)
                .frame(minHeight: 104)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                        .fill(Theme.contentBackgroundAlt)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                        .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
                )
        } else {
            HStack(alignment: .top, spacing: Theme.spacing10) {
                ForEach(MonitoringMetric.allCases) { metric in
                    MonitoringChartCard(
                        metric: metric,
                        phase: state.charts,
                        isPolling: state.isPolling
                    )
                }
            }
        }
    }
}
