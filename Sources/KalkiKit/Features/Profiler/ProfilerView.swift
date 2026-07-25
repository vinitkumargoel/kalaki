import SwiftUI

// MARK: - Layout

/// Column widths and row heights for the profiler table. Colours, fonts and spacing come from
/// ``Theme``; only geometry lives here.
enum ProfilerLayout {
    static let insightColumn: CGFloat = 104
    static let timeColumn: CGFloat = 70
    static let commandColumn: CGFloat = 74
    static let namespaceColumn: CGFloat = 150
    static let countColumn: CGFloat = 52
    static let durationColumn: CGFloat = 72
    static let examinedColumn: CGFloat = 96
    static let ratioColumn: CGFloat = 62
    static let planColumn: CGFloat = 116
    /// Minimum width the shape column gets before it starts truncating.
    static let shapeColumnMinimum: CGFloat = 180
    /// Height of the controls card.
    static let controlsHeight: CGFloat = 74

    /// STATE-2: the loading skeleton is drawn in the shape of the table it is replacing, never as
    /// a centred spinner. `nil` is the flexible shape column.
    static let skeletonColumns: [CGFloat?] = [
        insightColumn, timeColumn, commandColumn, namespaceColumn, nil,
        countColumn, durationColumn, examinedColumn, ratioColumn, planColumn,
    ]
}

// MARK: - Tab

/// The Profiler tab: the per-database profiler switch, the `system.profile` log grouped by query
/// shape, and the index each bad shape is missing.
struct ProfilerView: View {

    @StateObject private var model: ProfilerModel

    /// `ImageRenderer` gives a `ScrollView` no viewport, so nothing inside one is laid out. The
    /// snapshot pass stacks the same sections eagerly and clips — which is what the reader sees
    /// before scrolling. Only the container differs.
    private let staticRendering: Bool

    init(context: TabContext) {
        _model = StateObject(wrappedValue: ProfilerModel(context: context))
        staticRendering = false
    }

    /// Direct initialiser for snapshots, previews and self-tests.
    init(model: ProfilerModel, staticRendering: Bool = false) {
        _model = StateObject(wrappedValue: model)
        self.staticRendering = staticRendering
    }

    var body: some View {
        VStack(spacing: 0) {
            ProfilerHeaderView(model: model)
            Divider().overlay(Theme.borderStrong)
            ProfilerControlsView(model: model, staticRendering: staticRendering)
            Divider().overlay(Theme.borderStrong)
            content
        }
        .background(Theme.contentBackground)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .appAction(.refresh, enabled: !model.phase.isLoading) { model.refresh() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Query profiler for \(model.database)")
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle, .loading:
            VStack(alignment: .leading, spacing: Theme.spacing12) {
                Text("Reading system.profile on \(model.database)…")
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondary)
                SkeletonRows(shape: .table(columns: ProfilerLayout.skeletonColumns), rows: 8, showsHeader: true)
            }
            .padding(Theme.spacing16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

        case .failed(let message):
            VStack(spacing: Theme.spacing12) {
                ErrorBanner(text: message, detail: model.failureDetail) { model.refresh() }
                Spacer(minLength: 0)
            }
            .padding(Theme.spacing16)

        case .loaded:
            if model.rows.isEmpty {
                ProfilerEmptyState(model: model)
            } else {
                ProfilerResultView(model: model, staticRendering: staticRendering)
            }
        }
    }
}

// MARK: - Header

/// Database, live profiler status, staleness and the refresh controls.
private struct ProfilerHeaderView: View {

    @ObservedObject var model: ProfilerModel

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing6) {
            HStack(spacing: Theme.spacing8) {
                Text(model.database)
                    .font(Theme.title)
                    .foregroundColor(Theme.textPrimary)

                Text("Profiler")
                    .font(Theme.badge)
                    .foregroundColor(Theme.textSecondary)
                    .padding(.horizontal, Theme.spacing6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusBadge, style: .continuous)
                            .fill(Theme.chipBackground)
                    )

                if let badge = EnvBadge(rawEnvironment: model.profile.environment.rawValue) {
                    badge
                }
                if model.profile.isReadOnly { ReadOnlyBadge() }

                if let staleness = model.stalenessText {
                    Text("read \(staleness)")
                        .font(Theme.caption)
                        .foregroundColor(Theme.textTertiary)
                }

                Spacer(minLength: Theme.spacing8)

                Button {
                    model.toggleAutoRefresh()
                } label: {
                    HStack(spacing: Theme.spacing4) {
                        Image(systemName: model.isAutoRefreshing ? "pause.fill" : "play.fill")
                        Text(model.isAutoRefreshing ? "Auto \(Int(model.refreshIntervalSeconds)) s" : "Auto refresh")
                    }
                }
                .buttonStyle(.kalkiSecondary)
                .help(
                    model.isAutoRefreshing
                        ? "Stop re-reading system.profile every \(Int(model.refreshIntervalSeconds)) seconds"
                        : "Re-read system.profile every \(Int(model.refreshIntervalSeconds)) seconds"
                )

                Button {
                    model.refresh()
                } label: {
                    HStack(spacing: Theme.spacing4) {
                        Image(systemName: "arrow.clockwise")
                        Text("Refresh")
                    }
                }
                .buttonStyle(.kalkiSecondary)
                .disabled(model.phase.isLoading)
                .help("Re-read the profiler status and system.profile (⌘R)")
                .accessibilityLabel("Refresh the profiler")
            }

            Text(summaryLine)
                .font(Theme.monoSmall)
                .foregroundColor(Theme.textSecondarySoft)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, Theme.spacing16)
        .padding(.vertical, Theme.spacing10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.toolbarBackground)
    }

    private var summaryLine: String {
        var parts: [String] = [model.status?.summary ?? "profiler status unknown"]
        if model.hasEntries {
            parts.append("\(ProfilerFormat.count(model.entries.count)) operations")
            parts.append("\(ProfilerFormat.count(model.groups.count)) shapes")
            if model.flaggedCount > 0 { parts.append("\(model.flaggedCount) worth fixing") }
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Controls

/// The profiler switch, the server-wide thresholds, and the warning a recording profiler earns.
private struct ProfilerControlsView: View {

    @ObservedObject var model: ProfilerModel
    /// See ``SearchField/staticRendering`` — `ImageRenderer` rasterises AppKit-backed editors as a
    /// hazard bar, so snapshots draw the chrome around static text instead.
    var staticRendering: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing8) {
            HStack(alignment: .center, spacing: Theme.spacing12) {
                ProfilerLevelPicker(model: model)

                Divider().frame(height: 20).overlay(Theme.borderMid)

                thresholdFields

                Spacer(minLength: Theme.spacing8)

                if model.canRestoreOriginalLevel, let original = model.originalLevel {
                    Button("Set back to \(original.label.lowercased())") {
                        model.restoreOriginalLevel()
                    }
                    .buttonStyle(.kalkiQuiet)
                    .help("Restore the profiler to what it was when this tab opened")
                }
            }

            if let error = model.thresholdError {
                Text(error)
                    .font(Theme.footnote)
                    .foregroundColor(Theme.errorText)
            }

            if let warning = model.levelWarning {
                MessageBanner(tone: .warning, text: warning)
            }

            if let blocked = model.levelChangeBlockedReason, model.profile.isReadOnly {
                Text(blocked)
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondary)
            }
        }
        .padding(.horizontal, Theme.spacing16)
        .padding(.vertical, Theme.spacing10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.tableHeaderBackground)
    }

    private var thresholdFields: some View {
        HStack(spacing: Theme.spacing8) {
            Text("SLOW OVER")
                .font(Theme.sectionLabel)
                .foregroundColor(Theme.textTertiary)
            numberField(
                text: $model.slowMSText,
                width: 56,
                label: "Slow operation threshold in milliseconds"
            )
            Text("ms")
                .font(Theme.footnote)
                .foregroundColor(Theme.textSecondary)

            Text("SAMPLE")
                .font(Theme.sectionLabel)
                .foregroundColor(Theme.textTertiary)
                .padding(.leading, Theme.spacing6)
            numberField(
                text: $model.sampleRatePercentText,
                width: 48,
                label: "Sample rate percentage"
            )
            Text("%")
                .font(Theme.footnote)
                .foregroundColor(Theme.textSecondary)

            Button("Apply") { model.applyThresholds() }
                .buttonStyle(.kalkiSecondary)
                .disabled(!model.canChangeLevel)
                .help(
                    model.thresholdChangeBlockedReason
                        ?? "slowms and sampleRate are server-wide settings — this asks before applying them."
                )
        }
    }

    @ViewBuilder
    private func numberField(text: Binding<String>, width: CGFloat, label: String) -> some View {
        if staticRendering {
            Text(text.wrappedValue.isEmpty ? "100" : text.wrappedValue)
                .font(Theme.monoData)
                .foregroundColor(Theme.textPrimary)
                .frame(width: width, alignment: .leading)
                .kalkiField(mono: true)
                .accessibilityLabel(label)
        } else {
            TextField("100", text: text)
                .kalkiField(mono: true)
                .frame(width: width)
                .disabled(!model.canChangeLevel)
                .accessibilityLabel(label)
        }
    }
}

/// Off / slow-only / all, as a segmented row of buttons.
private struct ProfilerLevelPicker: View {

    @ObservedObject var model: ProfilerModel

    var body: some View {
        HStack(spacing: Theme.spacing4) {
            Text("PROFILER")
                .font(Theme.sectionLabel)
                .foregroundColor(Theme.textTertiary)
                .padding(.trailing, Theme.spacing2)

            HStack(spacing: 0) {
                ForEach(ProfilingStatus.Level.allCases, id: \.self) { level in
                    segment(level)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                    .fill(Theme.segmentedBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                    .strokeBorder(Theme.inputBorder, lineWidth: Theme.hairline)
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Profiling level")
    }

    private func segment(_ level: ProfilingStatus.Level) -> some View {
        let isSelected = model.status?.level == level
        return Button {
            model.requestLevel(level)
        } label: {
            Text(shortLabel(level))
                .font(isSelected ? Theme.controlStrong : Theme.control)
                .foregroundColor(isSelected ? Theme.accentDark : Theme.textSecondary)
                .padding(.horizontal, Theme.spacing10)
                .padding(.vertical, Theme.spacing4)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                        .fill(isSelected ? Theme.accentTint : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .disabled(!model.canChangeLevel)
        .help(help(level))
        .accessibilityLabel(level.label)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func shortLabel(_ level: ProfilingStatus.Level) -> String {
        switch level {
        case .off: return "Off"
        case .slow: return "Slow only"
        case .all: return "All operations"
        }
    }

    private func help(_ level: ProfilingStatus.Level) -> String {
        if let blocked = model.levelChangeBlockedReason { return blocked }
        switch level {
        case .off:
            return "Stop writing to system.profile. The existing entries stay until the capped "
                + "collection wraps."
        case .slow:
            return "Record operations slower than the threshold. This is the setting to leave on."
        case .all:
            return "Record every operation on \(model.database). Expensive — asks for "
                + "confirmation first."
        }
    }
}

// MARK: - Empty state (STATE-1)

private struct ProfilerEmptyState: View {

    @ObservedObject var model: ProfilerModel

    var body: some View {
        EmptyStateView(
            icon: model.isProfilingOff ? "gauge.with.dots.needle.0percent" : "clock.arrow.circlepath",
            title: model.emptyStateTitle,
            message: model.emptyStateMessage,
            cta: model.isProfilingOff && model.canChangeLevel
                ? .init("Record slow operations") { model.requestLevel(.slow) }
                : nil,
            secondary: .init("Refresh") { model.refresh() },
            footnote: footnote
        )
    }

    private var footnote: String? {
        if model.profile.isReadOnly {
            return "This connection is read-only, so Kalki cannot switch the profiler on. "
                + "db.setProfilingLevel(1) in mongosh does it server-side."
        }
        if !model.filterText.isEmpty {
            return "Filter “\(model.filterText)” matched nothing in \(model.entries.count) recorded operations."
        }
        return model.isProfilingOff
            ? "Equivalent to db.setProfilingLevel(1) on \(model.database)."
            : nil
    }
}

// MARK: - Results

private struct ProfilerResultView: View {

    @ObservedObject var model: ProfilerModel
    let staticRendering: Bool

    var body: some View {
        VStack(spacing: 0) {
            ProfilerToolbar(model: model, staticRendering: staticRendering)
            Divider().overlay(Theme.borderHairline)
            ProfilerTableHeader()
            Divider().overlay(Theme.borderMid)
            rowsContainer
            if let selected = model.selectedGroup {
                Divider().overlay(Theme.borderStrong)
                ProfilerDetailCard(model: model, group: selected)
            }
        }
    }

    @ViewBuilder
    private var rowsContainer: some View {
        if staticRendering {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) { rows }
                .clipped()
        } else {
            ScrollView { rows }
        }
    }

    private var rows: some View {
        LazyVStack(spacing: 0) {
            ForEach(model.rows) { group in
                ProfilerRow(
                    group: group,
                    insight: model.insight(for: group),
                    isSelected: model.selectedGroupID == group.id,
                    showsCount: model.isGrouped
                ) {
                    model.select(group)
                }
                Rectangle()
                    .fill(Theme.borderHairline)
                    .frame(height: Theme.hairline)
            }
        }
    }
}

/// Sort order, grouping toggle and the free-text filter.
private struct ProfilerToolbar: View {

    @ObservedObject var model: ProfilerModel
    var staticRendering: Bool = false

    var body: some View {
        HStack(spacing: Theme.spacing8) {
            Text("SORT")
                .font(Theme.sectionLabel)
                .foregroundColor(Theme.textTertiary)

            ForEach(ProfilerSort.allCases) { option in
                Button(option.label) { model.sort = option }
                    .buttonStyle(.kalkiQuiet(tone: model.sort == option ? Theme.accentDark : Theme.textSecondary))
                    .help(option.help)
                    .accessibilityAddTraits(model.sort == option ? [.isSelected] : [])
            }

            Divider().frame(height: 16).overlay(Theme.borderMid)

            Toggle("Group by shape", isOn: $model.isGrouped)
                .toggleStyle(.checkbox)
                .font(Theme.control)
                .foregroundColor(Theme.textSecondary)
                .help(
                    "One row per query shape with a count, instead of one row per recorded "
                        + "operation. A thousand runs of one bad query are one problem."
                )

            Spacer(minLength: Theme.spacing8)

            SearchField(
                text: $model.filterText,
                placeholder: "Filter namespace, shape or plan…",
                staticRendering: staticRendering
            )
            .frame(width: 260)
        }
        .padding(.horizontal, Theme.spacing16)
        .padding(.vertical, Theme.spacing6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.contentBackgroundAlt)
    }
}

private struct ProfilerTableHeader: View {

    var body: some View {
        HStack(spacing: Theme.spacing8) {
            headerCell("INSIGHT", width: ProfilerLayout.insightColumn)
            headerCell("LAST RUN", width: ProfilerLayout.timeColumn)
            headerCell("OP", width: ProfilerLayout.commandColumn)
            headerCell("NAMESPACE", width: ProfilerLayout.namespaceColumn)
            headerCell("SHAPE", width: nil)
            headerCell("N", width: ProfilerLayout.countColumn, alignment: .trailing)
            headerCell("SLOWEST", width: ProfilerLayout.durationColumn, alignment: .trailing)
            headerCell("EXAMINED", width: ProfilerLayout.examinedColumn, alignment: .trailing)
            headerCell("RATIO", width: ProfilerLayout.ratioColumn, alignment: .trailing)
            headerCell("PLAN", width: ProfilerLayout.planColumn)
        }
        .padding(.horizontal, Theme.spacing16)
        .frame(height: Theme.headerRowHeight)
        .background(Theme.tableHeaderBackground)
    }

    private func headerCell(
        _ title: String,
        width: CGFloat?,
        alignment: Alignment = .leading
    ) -> some View {
        Text(title)
            .font(Theme.sectionLabel)
            .foregroundColor(Theme.textTertiary)
            .lineLimit(1)
            .frame(width: width, alignment: alignment)
            .frame(minWidth: width == nil ? ProfilerLayout.shapeColumnMinimum : nil, alignment: alignment)
            .frame(maxWidth: width == nil ? .infinity : nil, alignment: alignment)
    }
}

/// One shape (or one operation), with the insight badge that makes the table worth reading.
private struct ProfilerRow: View {

    let group: ProfilerGroup
    let insight: ProfilerInsight
    let isSelected: Bool
    let showsCount: Bool
    let select: () -> Void

    var body: some View {
        Button(action: select) {
            HStack(spacing: Theme.spacing8) {
                ProfilerInsightBadge(insight: insight)
                    .frame(width: ProfilerLayout.insightColumn, alignment: .leading)

                MonoText(ProfilerFormat.time(group.lastSeen), color: Theme.textSecondary)
                    .frame(width: ProfilerLayout.timeColumn, alignment: .leading)

                MonoText(group.shape.command, color: Theme.textSecondary)
                    .frame(width: ProfilerLayout.commandColumn, alignment: .leading)

                MonoText(group.shape.namespace, color: Theme.textPrimarySoft)
                    .frame(width: ProfilerLayout.namespaceColumn, alignment: .leading)

                MonoText(shapeText, color: Theme.textPrimary)
                    .frame(minWidth: ProfilerLayout.shapeColumnMinimum, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)

                MonoText(showsCount ? "×\(group.count)" : "—", color: Theme.textSecondary, alignment: .trailing)
                    .frame(width: ProfilerLayout.countColumn, alignment: .trailing)

                MonoText(
                    ProfilerFormat.milliseconds(group.maxMillis),
                    color: durationColor,
                    alignment: .trailing
                )
                .frame(width: ProfilerLayout.durationColumn, alignment: .trailing)

                MonoText(
                    ProfilerFormat.count(group.efficiency.docsExamined),
                    color: Theme.textSecondary,
                    alignment: .trailing
                )
                .frame(width: ProfilerLayout.examinedColumn, alignment: .trailing)

                MonoText(
                    ProfilerFormat.ratio(group.efficiency.documentsPerReturn),
                    color: ratioColor,
                    alignment: .trailing
                )
                .frame(width: ProfilerLayout.ratioColumn, alignment: .trailing)

                MonoText(group.planSummaryText, color: planColor)
                    .frame(width: ProfilerLayout.planColumn, alignment: .leading)
            }
            .padding(.horizontal, Theme.spacing16)
            .frame(height: Theme.dataRowHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Theme.accentRowTint : Color.clear)
        }
        .buttonStyle(.plain)
        .help(insight.detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private var durationColor: Color {
        group.maxMillis >= 1_000 ? Theme.errorText : Theme.textPrimarySoft
    }

    private var ratioColor: Color {
        switch group.efficiency.verdict {
        case .severe: return Theme.errorText
        case .wasteful: return Theme.warningText
        case .ideal, .acceptable: return Theme.successText
        case .unknown: return Theme.textTertiary
        }
    }

    private var planColor: Color {
        group.planSummaryText.uppercased().contains("COLLSCAN") ? Theme.errorText : Theme.textSecondary
    }

    /// The op and the namespace already have columns of their own, so the shape cell carries only
    /// what is left — the predicate, the pipeline and the sort.
    private var shapeText: String {
        let detail = group.shape.detailText
        return detail.isEmpty ? "—" : detail
    }

    private var accessibilityText: String {
        "\(insight.label). \(group.shape.command) on \(group.shape.namespace), "
            + "\(group.shape.text), ran \(group.count) times, slowest "
            + "\(ProfilerFormat.milliseconds(group.maxMillis)), "
            + ProfilerFormat.examined(group.efficiency)
            + ", plan \(group.planSummaryText)"
    }
}

/// The insight column: the one cell that turns a log into advice.
private struct ProfilerInsightBadge: View {

    let insight: ProfilerInsight

    var body: some View {
        Text(insight.label)
            .font(Theme.badge)
            .foregroundColor(foreground)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusBadge, style: .continuous)
                    .fill(background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusBadge, style: .continuous)
                    .strokeBorder(border, lineWidth: insight == .healthy ? 0 : Theme.hairline)
            )
            .accessibilityLabel(insight.label)
    }

    /// Burnt orange for the things that are wrong, amber for the things worth watching, green for
    /// the things that are fine. Red never appears — nothing here destroys anything.
    private var tone: MessageTone {
        switch insight {
        case .missingIndex, .inefficientIndex: return .error
        case .unusedIndex, .collectionScan, .slow: return .warning
        case .healthy: return .success
        case .unmeasured: return .neutral
        }
    }

    private var foreground: Color { insight == .unmeasured ? Theme.textTertiary : tone.foreground }
    private var background: Color { insight == .unmeasured ? Color.clear : tone.background }
    private var border: Color { insight == .unmeasured ? Color.clear : tone.border }
}

// MARK: - Detail card

/// The selected shape in full: what it did, why it is flagged, and the index it wants.
private struct ProfilerDetailCard: View {

    @ObservedObject var model: ProfilerModel
    let group: ProfilerGroup

    private var insight: ProfilerInsight { model.insight(for: group) }
    private var suggestion: ProfilerIndexSuggestion? { model.suggestion(for: group) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing10) {
            HStack(alignment: .top, spacing: Theme.spacing10) {
                VStack(alignment: .leading, spacing: Theme.spacing4) {
                    HStack(spacing: Theme.spacing6) {
                        ProfilerInsightBadge(insight: insight)
                        Text(group.shape.namespace)
                            .font(Theme.bodyStrong)
                            .foregroundColor(Theme.textPrimary)
                    }
                    Text(insight.detail)
                        .font(Theme.footnote)
                        .foregroundColor(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: Theme.spacing8)

                Button("Copy shape") { model.copyShape(group) }
                    .buttonStyle(.kalkiQuiet)
                    .help("Copy the normalised query shape")

                Button("Copy command") { model.copyEntry(group) }
                    .buttonStyle(.kalkiQuiet)
                    .help("Copy the slowest recorded run exactly as the server logged it")

                Button("Open Explain") { model.explain(group) }
                    .buttonStyle(.kalkiSecondary)
                    .disabled(!model.canExplain(group))
                    .help(model.explainHelp(group))
            }

            statsRow

            if let suggestion {
                suggestionCard(suggestion)
            }
        }
        .padding(Theme.spacing14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.tableHeaderBackground)
    }

    private var statsRow: some View {
        HStack(spacing: Theme.spacing16) {
            stat("Runs", "×\(group.count)")
            stat("Slowest", ProfilerFormat.milliseconds(group.maxMillis))
            stat("Average", ProfilerFormat.milliseconds(Int(group.averageMillis.rounded())))
            stat("Examined", ProfilerFormat.count(group.efficiency.docsExamined))
            stat("Keys", ProfilerFormat.count(group.efficiency.keysExamined))
            stat("Returned", ProfilerFormat.count(group.efficiency.returned))
            stat("Ratio", ProfilerFormat.ratio(group.efficiency.documentsPerReturn))
            stat("Plan", group.planSummaryText)
            Spacer(minLength: 0)
        }
    }

    private func stat(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label.uppercased())
                .font(Theme.sectionLabel)
                .foregroundColor(Theme.textTertiary)
            MonoText(value, color: Theme.textPrimary, size: 12, weight: .semibold)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(value)")
    }

    private func suggestionCard(_ suggestion: ProfilerIndexSuggestion) -> some View {
        VStack(alignment: .leading, spacing: Theme.spacing6) {
            SectionLabel("SUGGESTED INDEX", trailingNote: "— from the query shape, not from a sample")

            HStack(spacing: Theme.spacing8) {
                MonoText(suggestion.mongoshText, color: Theme.textPrimary, size: 12)
                    .textSelection(.enabled)
                Spacer(minLength: Theme.spacing8)
                Button("Copy") { model.copyCreateIndex(group) }
                    .buttonStyle(.kalkiQuiet)
                    .help("Copy the createIndex command to the clipboard")
            }

            Text(suggestion.rationale)
                .font(Theme.caption)
                .foregroundColor(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(Theme.spacing10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .fill(Theme.successBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.successBorder, lineWidth: Theme.hairline)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Suggested index \(suggestion.keyText). \(suggestion.rationale)")
    }
}
