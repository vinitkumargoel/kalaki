import SwiftUI

// MARK: - Column geometry

/// Fixed column widths for the MON-3 table, shared by the header and the rows so they cannot
/// drift apart.
enum MonitoringOpsColumns {
    static let opid: CGFloat = 72
    static let type: CGFloat = 82
    static let running: CGFloat = 78
    static let origin: CGFloat = 190
    static let action: CGFloat = 26
    static let namespaceMinimum: CGFloat = 150
    static let summaryMinimum: CGFloat = 140
}

// MARK: - Type chip

/// The MON-3 operation-type chip. Active work is tinted with the accent; idle sessions and
/// cursors stay neutral so a busy server reads at a glance.
struct MonitoringOpTypeChip: View {
    let row: MonitoringOpRow

    var body: some View {
        Text(row.typeChip)
            .font(Theme.badgeSmall)
            .foregroundColor(row.isActive ? Theme.accentDark : Theme.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusChip, style: .continuous)
                    .fill(row.isActive ? Theme.accentTint : Theme.chipBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusChip, style: .continuous)
                    .strokeBorder(
                        row.isActive ? Theme.accentRowBorder : Theme.borderStrong,
                        lineWidth: Theme.hairline
                    )
            )
            .accessibilityLabel("Operation type \(row.typeChip.lowercased())")
    }
}

// MARK: - Row

/// One 28 px operation row (PRD §3.1 density).
struct MonitoringOpRowView: View {

    let row: MonitoringOpRow
    let now: Date
    let isKilling: Bool
    /// `nil` when Kill Operation is available; otherwise the tooltip explaining why not.
    let killBlockedReason: String?
    let kill: () -> Void
    let copyNamespace: () -> Void
    let copySummary: () -> Void

    var body: some View {
        HStack(spacing: Theme.gapInline) {
            MonoText(String(row.opid), color: Theme.textSecondary)
                .frame(width: MonitoringOpsColumns.opid, alignment: .leading)

            MonitoringOpTypeChip(row: row)
                .frame(width: MonitoringOpsColumns.type, alignment: .leading)

            MonoText(row.namespace.isEmpty ? "—" : row.namespace, color: Theme.textPrimary)
                .frame(
                    minWidth: MonitoringOpsColumns.namespaceMinimum,
                    maxWidth: .infinity,
                    alignment: .leading
                )

            MonoText(
                MonitoringFormat.runningTime(row.liveSeconds(now: now)),
                color: row.liveSeconds(now: now) >= 10 ? Theme.warningText : Theme.textSecondary
            )
            .frame(width: MonitoringOpsColumns.running, alignment: .trailing)

            MonoText(row.origin, color: Theme.textSecondary)
                .frame(width: MonitoringOpsColumns.origin, alignment: .leading)

            MonoText(MonoText.truncated(row.summary, limit: 64), color: Theme.textSecondary)
                .frame(
                    minWidth: MonitoringOpsColumns.summaryMinimum,
                    maxWidth: .infinity,
                    alignment: .leading
                )

            killControl
                .frame(width: MonitoringOpsColumns.action, alignment: .trailing)
        }
        .padding(.horizontal, Theme.gutterTight)
        .frame(height: Theme.dataRowHeight)
        .contentShape(Rectangle())
        .help(row.detail(now: now))
        .contextMenu {
            Button("Kill Operation…", role: .destructive, action: kill)
                .disabled(killBlockedReason != nil)
                .help(killBlockedReason ?? "Kill operation \(row.opid), with a confirmation")
            Divider()
            Button("Copy Namespace", action: copyNamespace)
            Button("Copy Operation Details", action: copySummary)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            "Operation \(row.opid), \(row.typeChip.lowercased()), "
                + "\(row.namespace.isEmpty ? "no namespace" : row.namespace), running "
                + MonitoringFormat.runningTime(row.liveSeconds(now: now))
        )
    }

    @ViewBuilder
    private var killControl: some View {
        if isKilling {
            ProgressView()
                .controlSize(.small)
                .help("Kill sent — waiting for the next poll")
                .accessibilityLabel("Kill in progress")
        } else {
            Button(action: kill) {
                Image(systemName: "xmark.octagon")
                    .font(Theme.control)
                    .foregroundColor(killBlockedReason == nil ? Theme.destructive : Theme.textQuaternary)
            }
            .buttonStyle(.plain)
            .disabled(killBlockedReason != nil)
            .help(killBlockedReason ?? "Kill operation \(row.opid)")
            .accessibilityLabel("Kill operation \(row.opid)")
        }
    }
}

// MARK: - Table

/// MON-3: the current-operations table with its filter field, "only active > 1 s" toggle and
/// every state it can be in (loading, empty, filtered-empty, permission denied, error).
struct MonitoringOpsTable: View {

    let state: MonitoringPhase<MonitoringOpsState>
    let now: Date
    let killingOpIDs: Set<Int>
    let isReadOnly: Bool
    @Binding var filterText: String
    @Binding var onlyActive: Bool
    let actions: MonitoringActions
    /// Snapshot mode: draw the filter field as a label (`ImageRenderer` cannot rasterise editors).
    var staticRendering = false
    /// Supplies the per-row block reason, so the table does not have to know the rules.
    var killBlockedReason: (MonitoringOpRow) -> String?

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            header
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
            content(for: state)
        }
        .background(Theme.contentBackground)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
        )
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous))
    }

    // MARK: Toolbar

    private var toolbar: some View {
        HStack(spacing: Theme.gapInline) {
            SectionLabel("CURRENT OPERATIONS", trailingNote: countNote)

            Spacer(minLength: Theme.gapRow)

            Toggle(isOn: $onlyActive) {
                Text("Only active > 1 s")
                    .font(Theme.control)
                    .foregroundColor(Theme.textSecondary)
            }
            .toggleStyle(.checkbox)
            .help("Hide idle sessions, idle cursors and operations that have run for less than a second.")

            SearchField(
                text: $filterText,
                placeholder: "Filter namespace or type",
                command: .findInResults,
                staticRendering: staticRendering
            )
            .frame(width: 220)
        }
        .padding(.horizontal, Theme.gutterTight)
        .frame(height: Theme.toolbarHeight - 12)
        .background(Theme.tableHeaderBackground)
    }

    private var countNote: String? {
        guard let loaded = state.value else { return nil }
        return loaded.isFiltered
            ? "\(loaded.rows.count) of \(loaded.totalCount)"
            : "\(loaded.totalCount)"
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: Theme.gapInline) {
            headerCell("OPID", width: MonitoringOpsColumns.opid)
            headerCell("TYPE", width: MonitoringOpsColumns.type)
            flexibleHeaderCell("NAMESPACE", minWidth: MonitoringOpsColumns.namespaceMinimum)
            headerCell("RUNNING", width: MonitoringOpsColumns.running, alignment: .trailing)
            headerCell("CLIENT / APP", width: MonitoringOpsColumns.origin)
            flexibleHeaderCell("OPERATION", minWidth: MonitoringOpsColumns.summaryMinimum)
            Spacer().frame(width: MonitoringOpsColumns.action)
        }
        .padding(.horizontal, Theme.gutterTight)
        .frame(height: Theme.headerRowHeight)
        .background(Theme.tableHeaderBackground)
    }

    private func headerLabel(_ title: String) -> some View {
        Text(title)
            .font(Theme.sectionLabel)
            .kerning(0.5)
            .foregroundColor(Theme.textTertiary)
            .lineLimit(1)
            .accessibilityAddTraits(.isHeader)
    }

    private func headerCell(
        _ title: String,
        width: CGFloat,
        alignment: Alignment = .leading
    ) -> some View {
        headerLabel(title).frame(width: width, alignment: alignment)
    }

    private func flexibleHeaderCell(_ title: String, minWidth: CGFloat) -> some View {
        headerLabel(title).frame(minWidth: minWidth, maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Body

    @ViewBuilder
    private func content(for phase: MonitoringPhase<MonitoringOpsState>) -> some View {
        switch phase {
        case .loading:
            SkeletonRows(
                shape: .table(columns: [
                    MonitoringOpsColumns.opid,
                    MonitoringOpsColumns.type,
                    nil,
                    MonitoringOpsColumns.running,
                    MonitoringOpsColumns.origin,
                ]),
                rows: 5
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

        case .failed(let error):
            MonitoringPermissionPanel(
                error: error,
                section: .currentOperations,
                retry: actions.refresh
            )

        case .loaded(let loaded) where loaded.rows.isEmpty:
            emptyState(loaded)

        case .loaded(let loaded):
            rows(loaded)
        }
    }

    /// The row list. `ImageRenderer` rasterises a `ScrollView` as empty, so the snapshot harness
    /// draws the same rows in a plain stack — only the container differs.
    @ViewBuilder
    private func rows(_ loaded: MonitoringOpsState) -> some View {
        if staticRendering {
            VStack(spacing: 0) { rowStack(loaded) }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .clipped()
        } else {
            ScrollView(.vertical) {
                VStack(spacing: 0) { rowStack(loaded) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    @ViewBuilder
    private func rowStack(_ loaded: MonitoringOpsState) -> some View {
        ForEach(loaded.rows) { row in
            MonitoringOpRowView(
                row: row,
                now: now,
                isKilling: killingOpIDs.contains(row.opid),
                killBlockedReason: killBlockedReason(row),
                kill: { actions.kill(row) },
                copyNamespace: { actions.copyNamespace(row) },
                copySummary: { actions.copySummary(row) }
            )
            Rectangle().fill(Theme.borderHairline).frame(height: Theme.hairline)
        }
    }

    /// STATE-1: no running operations — different copy when a filter is what emptied it.
    @ViewBuilder
    private func emptyState(_ loaded: MonitoringOpsState) -> some View {
        if loaded.totalCount > 0 {
            EmptyStateView(
                icon: "line.3.horizontal.decrease.circle",
                title: "No operations match",
                message: "\(loaded.totalCount) operation\(loaded.totalCount == 1 ? " is" : "s are") "
                    + "running, but none match the current filter.",
                cta: .init("Clear Filter") { actions.clearFilter() },
                footnote: filterFootnote
            )
        } else {
            EmptyStateView(
                icon: "moon.zzz",
                title: "No running operations",
                message: "The server is idle. Long-running queries, index builds and cursors "
                    + "appear here within \(Int(MonitoringPolling.minimumInterval)) seconds of starting.",
                footnote: isReadOnly ? "Read-only connection — Kill Operation is disabled." : nil
            )
        }
    }

    private var filterFootnote: String? {
        var parts: [String] = []
        if !filterText.isEmpty { parts.append("filter: \(filterText)") }
        if onlyActive { parts.append("only active > 1 s") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - Permission panel (STATE-3)

/// STATE-3 permission panel: names the exact role the section needs, and keeps the rest of the
/// tab working.
struct MonitoringPermissionPanel: View {

    /// Which MON section is blocked — each needs a different role explanation.
    enum Kind {
        case charts
        case currentOperations

        var title: String {
            switch self {
            case .charts: return "Live charts need the clusterMonitor role"
            case .currentOperations: return "Current operations need the clusterMonitor role"
            }
        }

        var message: String {
            switch self {
            case .charts:
                return "This user may not run serverStatus on the admin database. Grant "
                    + "clusterMonitor (or the serverStatus privilege) to see opcounters, "
                    + "connections, memory and network."
            case .currentOperations:
                return "This user may not run $currentOp on the admin database. Grant "
                    + "clusterMonitor (or the inprog privilege) to list and kill running "
                    + "operations."
            }
        }

        var grantCommand: String {
            switch self {
            case .charts, .currentOperations:
                return "db.grantRolesToUser(\"<user>\", [{ role: \"clusterMonitor\", db: \"admin\" }])"
            }
        }
    }

    let error: KalkiError
    let section: Kind
    let retry: () -> Void

    private var isPermissionProblem: Bool {
        if case .permissionDenied = error { return true }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            if isPermissionProblem {
                MessageBanner(
                    tone: .error,
                    text: section.title,
                    detail: error.localizedDescription,
                    retryTitle: "Retry",
                    retry: retry
                )
                Text(section.message)
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                MonoText(section.grantCommand, color: Theme.textSecondarySoft, size: 10.5)
            } else {
                MessageBanner(
                    tone: .error,
                    text: "Could not read current operations — \(error.headline.lowercased()).",
                    detail: error.localizedDescription,
                    retryTitle: "Retry",
                    retry: error.isRetryable ? retry : nil
                )
            }
            Spacer(minLength: 0)
        }
        .padding(Theme.gutterTight)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
