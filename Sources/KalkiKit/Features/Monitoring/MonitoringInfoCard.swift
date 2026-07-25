import SwiftUI

// MARK: - Member state chip

/// A replica-set member's state (MON-1): PRIMARY green-tinted, SECONDARY neutral, anything else
/// amber — the reader should be able to spot a degraded set without reading the words.
struct MemberStateChip: View {

    let state: String

    private var tone: (foreground: Color, background: Color, border: Color) {
        switch state.uppercased() {
        case "PRIMARY":
            return (Theme.successText, Theme.successBackground, Theme.successBorder)
        case "SECONDARY":
            return (Theme.textSecondary, Theme.chipBackground, Theme.borderStrong)
        default:
            return (Theme.warningText, Theme.warningBackground, Theme.warningBorder)
        }
    }

    var body: some View {
        Text(state.uppercased())
            .font(Theme.badgeSmall)
            .foregroundColor(tone.foreground)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusBadgeSmall, style: .continuous)
                    .fill(tone.background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusBadgeSmall, style: .continuous)
                    .strokeBorder(tone.border, lineWidth: Theme.hairline)
            )
            .accessibilityLabel("Member state \(state.lowercased())")
    }
}

// MARK: - Info card

/// MON-1: version, hosts, topology and uptime, straight out of `hello` + `buildInfo` +
/// `serverStatus`.
struct MonitoringInfoCard: View {

    let phase: MonitoringPhase<ServerInfo>
    /// Hosts from the connection URI, used when `hello` reports none (standalone servers).
    var hostsFallback: String = ""
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            HStack(spacing: Theme.gapInline) {
                Image(systemName: "server.rack")
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                    .accessibilityHidden(true)
                SectionLabel("SERVER")
                Spacer(minLength: 0)
            }

            content
        }
        .padding(Theme.gutterTight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .fill(Theme.contentBackgroundAlt)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
        )
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            SkeletonRows(shape: .list, rows: 3)
                .frame(height: Theme.dataRowHeight * 3)

        case .failed(let error):
            ErrorBanner(
                text: errorText(error),
                detail: error.localizedDescription,
                retry: error.isRetryable ? retry : nil
            )

        case .loaded(let info):
            loaded(info)
        }
    }

    private func errorText(_ error: KalkiError) -> String {
        if case .permissionDenied = error {
            return "Server information is unavailable — this user may not run hello/buildInfo on admin."
        }
        return "Could not read server information — \(error.headline.lowercased())."
    }

    @ViewBuilder
    private func loaded(_ info: ServerInfo) -> some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            HStack(alignment: .top, spacing: Theme.gapRow) {
                field("Version", value: "MongoDB \(info.version)")
                field("Topology", value: topologyText(info))
                field("Uptime", value: info.uptimeSeconds.map(MonitoringFormat.uptime) ?? "—",
                      note: info.uptimeSeconds == nil ? "needs clusterMonitor" : nil)
                field("Hosts", value: hostsText(info))
                Spacer(minLength: 0)
            }

            if info.topology == .replicaSet, !info.members.isEmpty {
                Rectangle()
                    .fill(Theme.borderHairline)
                    .frame(height: Theme.hairline)

                VStack(alignment: .leading, spacing: Theme.gapLabel) {
                    SectionLabel(
                        "MEMBERS",
                        trailingNote: info.setName.map { "replica set \($0)" }
                    )
                    ForEach(info.members, id: \.host) { member in
                        HStack(spacing: Theme.gapInline) {
                            MonoText(member.host, color: Theme.textPrimarySoft)
                                .frame(width: 220, alignment: .leading)
                            MemberStateChip(state: member.state)
                            Spacer(minLength: 0)
                        }
                        .frame(height: Theme.sidebarRowHeight)
                    }
                }
            }
        }
    }

    private func topologyText(_ info: ServerInfo) -> String {
        switch info.topology {
        case .standalone: return "Standalone"
        case .replicaSet:
            let count = max(info.members.count, info.hosts.count)
            return "\(info.setName ?? "replica set") · \(count) member\(count == 1 ? "" : "s")"
        case .sharded: return "Sharded cluster (mongos)"
        case .unknown: return "Unknown"
        }
    }

    /// `hello` only carries a `hosts` array on a replica-set member, so a standalone server
    /// falls back to the hosts the connection was made to.
    private func hostsText(_ info: ServerInfo) -> String {
        if !info.hosts.isEmpty { return info.hosts.joined(separator: ", ") }
        return hostsFallback.isEmpty ? "—" : hostsFallback
    }

    private func field(_ label: String, value: String, note: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(Theme.sectionLabel)
                .kerning(0.5)
                .foregroundColor(Theme.textTertiary)
            MonoText(value, color: Theme.textPrimary)
            if let note {
                Text(note)
                    .font(Theme.caption)
                    .foregroundColor(Theme.warningText)
            }
        }
        .frame(minWidth: 120, alignment: .leading)
    }
}

#Preview("Monitoring info card") {
    VStack(spacing: 12) {
        MonitoringInfoCard(
            phase: .loaded(
                ServerInfo(
                    version: "7.0.28",
                    topology: .standalone,
                    hosts: ["127.0.0.1:27017"],
                    uptimeSeconds: 372_045
                )
            ),
            hostsFallback: "127.0.0.1:27017",
            retry: {}
        )
        MonitoringInfoCard(
            phase: .loaded(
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
            ),
            retry: {}
        )
    }
    .padding(12)
    .frame(width: 860)
    .background(Theme.contentBackground)
}
