import SwiftUI

// MARK: - Metrics

/// Layout constants for the Explain tab. Colours and fonts stay in ``Theme``.
enum ExplainMetricsLayout {
    /// Header card height (the mono metric tiles).
    static let cardHeight: CGFloat = 62
    static let cardMinimumWidth: CGFloat = 132
    /// One nesting level of the plan tree.
    static let indentStep: CGFloat = 18
    /// Plan-tree row height; two lines of text, so taller than a data row.
    static let stageRowHeight: CGFloat = 40
    /// Height the raw-JSON disclosure scrolls inside.
    static let rawHeight: CGFloat = 260
}

// MARK: - Tab

/// The Explain tab: metrics cards, plan tree, COLLSCAN banner and the raw reply (EXPLAIN-1/2).
struct ExplainView: View {

    @StateObject private var model: ExplainModel

    /// `ImageRenderer` gives a `ScrollView` no viewport, so nothing inside one is ever laid out.
    /// The snapshot pass therefore stacks the very same sections eagerly and clips the overflow —
    /// which is exactly what the reader sees before scrolling. Only the container differs.
    private let staticRendering: Bool

    init(context: TabContext) {
        _model = StateObject(wrappedValue: ExplainModel(context: context))
        staticRendering = false
    }

    /// Direct initialiser for snapshots, previews and self-tests.
    init(model: ExplainModel, staticRendering: Bool = false) {
        _model = StateObject(wrappedValue: model)
        self.staticRendering = staticRendering
    }

    var body: some View {
        VStack(spacing: 0) {
            ExplainHeaderView(model: model)
            Divider().overlay(Theme.borderStrong)
            content
        }
        .background(Theme.contentBackground)
        .onAppear { model.start() }
        .onDisappear { model.stop() }
        .appAction(.refresh, enabled: !model.phase.isRunning) { model.rerun() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Execution plan for \(model.namespace)")
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle, .running:
            VStack(alignment: .leading, spacing: Theme.gapRow) {
                Text("Running explain(\"executionStats\") on \(model.namespace)…")
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondary)
                SkeletonRows(shape: .list, rows: 6)
            }
            .padding(Theme.padCard)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

        case .failed(let message):
            VStack(spacing: Theme.gapRow) {
                ErrorBanner(
                    text: message,
                    detail: model.failureDetail,
                    retry: { model.rerun() }
                )
                Spacer(minLength: 0)
            }
            .padding(Theme.padCard)

        case .loaded:
            if let plan = model.plan {
                ExplainResultView(model: model, plan: plan, staticRendering: staticRendering)
            } else {
                EmptyStateView(
                    icon: "scope",
                    title: "No plan yet",
                    message: "Run explain to see how MongoDB would answer this query.",
                    cta: .init("Run Explain") { model.rerun() }
                )
            }
        }
    }
}

// MARK: - Header

/// Namespace, what is being explained, and the ⟳ / copy actions.
private struct ExplainHeaderView: View {

    @ObservedObject var model: ExplainModel

    var body: some View {
        // The mongosh preview line is subordinate to the title row, so it sits a `gapLabel` under
        // it — the same pairing ``ProfilerHeaderView`` uses for its summary line.
        VStack(alignment: .leading, spacing: Theme.gapLabel) {
            HStack(spacing: Theme.gapInline) {
                Text(model.namespace)
                    .font(Theme.title)
                    .foregroundColor(Theme.textPrimary)

                Text(model.source.kindText)
                    .font(Theme.badge)
                    .foregroundColor(Theme.textSecondary)
                    .padding(.horizontal, Theme.stepChip)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusBadge, style: .continuous)
                            .fill(Theme.chipBackground)
                    )

                if let staleness = model.stalenessText {
                    Text("explained \(staleness)")
                        .font(Theme.caption)
                        .foregroundColor(Theme.textTertiary)
                }

                Spacer(minLength: Theme.gapInline)

                Button("Copy command") { model.copyCommand() }
                    .buttonStyle(.kalkiQuiet)
                    .help("Copy the mongosh explain command to the clipboard")

                Button {
                    model.rerun()
                } label: {
                    HStack(spacing: Theme.gapLabel) {
                        Image(systemName: "arrow.clockwise")
                        Text("Re-run explain")
                    }
                }
                .buttonStyle(.kalkiSecondary)
                .disabled(model.phase.isRunning)
                .help(
                    model.phase.isRunning
                        ? "An explain is already running."
                        : "Run explain(\"executionStats\") again (⌘R)"
                )
                .accessibilityLabel("Re-run explain")
            }

            Text(model.source.mongoshText)
                .font(Theme.monoSmall)
                .foregroundColor(Theme.textSecondarySoft)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.vertical, Theme.gapInline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.toolbarBackground)
    }
}

// MARK: - Result

/// Everything below the header once a plan is on screen.
private struct ExplainResultView: View {

    @ObservedObject var model: ExplainModel
    let plan: ExplainPlan
    let staticRendering: Bool

    var body: some View {
        if staticRendering {
            // The sections hang off a flexible `Color.clear` rather than sitting in the stack
            // directly: a plain `VStack` reports the whole plan as its minimum height, which
            // shoves the header off the top of the render. The overlay takes its size from the
            // base, draws from the top and clips the overflow.
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .top) { sections }
                .clipped()
        } else {
            ScrollView { sections }
        }
    }

    private var sections: some View {
        // Each block below (banner aside) carries its own `SectionLabel` and card, so the gap
        // between them is the between-sections role, not the within-a-section one — the same
        // 12-vs-32 split `EditFormSection` documents.
        VStack(alignment: .leading, spacing: Theme.gapSection) {
            if plan.hasCollectionScan {
                CollectionScanBanner(model: model)
            }
            if !plan.metrics.executionSucceeded {
                MessageBanner(
                    tone: .warning,
                    text: "The server stopped executing this plan before it finished, so the "
                        + "counters below are partial.",
                    detail: plan.metrics.executionFailureMessage
                )
            }
            ExplainMetricsRow(model: model, plan: plan)
            ExplainPlanTree(plan: plan)
            if !plan.rejectedPlans.isEmpty {
                ExplainRejectedPlansView(plans: plan.rejectedPlans)
            }
            ExplainRawJSONView(model: model, staticRendering: staticRendering)
            // Without a flexible tail the eager stack hands its slack to the plan card, which
            // then stretches to the bottom of the render. A `ScrollView` never has slack.
            if staticRendering { Spacer(minLength: 0) }
        }
        .padding(Theme.padCard)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - COLLSCAN banner (EXPLAIN-2)

/// The prominent burnt-orange banner a collection scan gets, with its way out.
private struct CollectionScanBanner: View {

    @ObservedObject var model: ExplainModel

    var body: some View {
        HStack(alignment: .top, spacing: Theme.gapInline) {
            Image(systemName: "exclamationmark.octagon.fill")
                .font(Theme.heading)
                .foregroundColor(Theme.errorText)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: Theme.gapLabel) {
                Text(model.collectionScanMessage)
                    .font(Theme.bodyStrong)
                    .foregroundColor(Theme.errorText)
                Text(model.collectionScanDetail)
                    .font(Theme.footnote)
                    .foregroundColor(Theme.errorTextSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: Theme.gapInline)

            Button("Open Indexes") { model.openIndexes() }
                .buttonStyle(.kalkiSecondary)
                .disabled(!model.canOpenIndexes)
                .help(model.openIndexesHelp)
        }
        .padding(Theme.gutterTight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .fill(Theme.errorBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.errorBorder, lineWidth: Theme.hairline)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Warning: \(model.collectionScanMessage) \(model.collectionScanDetail)")
    }
}

// MARK: - Metrics cards (EXPLAIN-2)

/// One mono metric tile.
private struct ExplainMetricCard: View {

    let label: String
    let value: String
    var caption: String?
    var tone: MessageTone = .neutral
    var help: String
    /// Rendered as a quiet accent link under the value (the index name → Indexes tab).
    var link: (title: String, enabled: Bool, help: String, run: () -> Void)?

    private var valueColor: Color {
        switch tone {
        case .neutral: return Theme.textPrimary
        case .warning: return Theme.warningText
        case .error: return Theme.errorText
        case .success: return Theme.successText
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.stepMicro) {
            Text(label.uppercased())
                .font(Theme.sectionLabel)
                .foregroundColor(Theme.textTertiary)
                .tracking(0.4)

            Text(value)
                .font(Theme.mono(15, .semibold))
                .foregroundColor(valueColor)
                .lineLimit(1)
                .truncationMode(.middle)

            if let link {
                Button(link.title) { link.run() }
                    .buttonStyle(.kalkiQuiet)
                    .disabled(!link.enabled)
                    .help(link.help)
                    .lineLimit(1)
            } else if let caption {
                Text(caption)
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, Theme.padCard)
        .padding(.vertical, Theme.step2)
        .frame(minWidth: ExplainMetricsLayout.cardMinimumWidth, alignment: .leading)
        .frame(height: ExplainMetricsLayout.cardHeight, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .fill(tone == .neutral ? Theme.tableHeaderBackground : tone.background)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(tone == .neutral ? Theme.borderMid : tone.border, lineWidth: Theme.hairline)
        )
        .help(help)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(label): \(value)\(caption.map { ", \($0)" } ?? "")")
    }
}

/// The row of header cards: returned, examined, keys, time, index.
private struct ExplainMetricsRow: View {

    @ObservedObject var model: ExplainModel
    let plan: ExplainPlan

    private var metrics: ExplainMetrics { plan.metrics }

    private var ratioTone: MessageTone {
        guard let ratio = metrics.examinedToReturnedRatio else { return .neutral }
        return ratio >= ExplainMetrics.concerningRatio ? .warning : .success
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            SectionLabel("KEY METRICS")

            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: ExplainMetricsLayout.cardMinimumWidth), spacing: Theme.gapInline)],
                alignment: .leading,
                spacing: Theme.gapInline
            ) {
                ExplainMetricCard(
                    label: "Returned",
                    value: metrics.nReturned.map(ExplainFormat.count) ?? "—",
                    caption: "documents",
                    help: "Documents this plan returned (executionStats.nReturned)."
                )
                ExplainMetricCard(
                    label: "Docs examined",
                    value: metrics.docsExamined.map(ExplainFormat.count) ?? "—",
                    caption: "read from disk or cache",
                    help: "Documents MongoDB had to look at (executionStats.totalDocsExamined)."
                )
                ExplainMetricCard(
                    label: "Examined : returned",
                    value: metrics.ratioText,
                    caption: ratioTone == .warning
                        ? "reads far more than it returns"
                        : "1.0× is a perfectly targeted query",
                    tone: ratioTone,
                    help: "Documents examined per document returned. A well-indexed equality query "
                        + "sits at 1.0×."
                )
                ExplainMetricCard(
                    label: "Keys examined",
                    value: metrics.keysExamined.map(ExplainFormat.count) ?? "—",
                    caption: "index entries",
                    help: "Index keys scanned (executionStats.totalKeysExamined). Zero means no "
                        + "index was used."
                )
                ExplainMetricCard(
                    label: "Execution",
                    value: metrics.executionMS.map(ExplainFormat.milliseconds) ?? "—",
                    caption: "server-side",
                    help: "Time the server spent running the plan (executionStats.executionTimeMillis)."
                )
                ExplainMetricCard(
                    label: "Index used",
                    value: plan.primaryIndexName ?? "none",
                    tone: plan.primaryIndexName == nil ? .warning : .neutral,
                    help: plan.primaryIndexName.map { "The winning plan scans \($0)." }
                        ?? "No index supported this query.",
                    link: plan.primaryIndexName.map { name in
                        (
                            title: "Open Indexes",
                            enabled: model.canOpenIndexes,
                            help: model.canOpenIndexes
                                ? "Open the Indexes tab and inspect \(name)"
                                : model.openIndexesHelp,
                            run: { model.openIndexes() }
                        )
                    }
                )
            }
        }
    }
}

// MARK: - Plan tree (EXPLAIN-2)

/// The indented stage hierarchy.
private struct ExplainPlanTree: View {

    let plan: ExplainPlan

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            HStack(spacing: Theme.gapInline) {
                SectionLabel("WINNING PLAN")
                Text(plan.summary)
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.textSecondarySoft)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 0)
            }

            VStack(spacing: 0) {
                ForEach(plan.stages) { stage in
                    ExplainStageRow(stage: stage)
                    if stage.id != plan.stages.last?.id {
                        Rectangle()
                            .fill(Theme.borderHairline)
                            .frame(height: Theme.hairline)
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                    .fill(Theme.contentBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                    .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
            )
        }
    }
}

/// One stage row: name badge, detail line, mono metrics tail.
private struct ExplainStageRow: View {

    let stage: ExplainStage

    private var nameColor: Color {
        if stage.isCollectionScan { return Theme.errorText }
        if stage.isBlockingSort { return Theme.warningText }
        if stage.isPipelineStage { return Theme.textSecondary }
        return Theme.accentDark
    }

    private var nameBackground: Color {
        if stage.isCollectionScan { return Theme.errorBackground }
        if stage.isBlockingSort { return Theme.warningBackground }
        return Theme.chipBackground
    }

    var body: some View {
        HStack(alignment: .top, spacing: Theme.gapInline) {
            if stage.depth > 0 {
                Rectangle()
                    .fill(Theme.borderStrong)
                    .frame(width: Theme.hairline)
                    .frame(maxHeight: .infinity)
                    .padding(.leading, CGFloat(stage.depth - 1) * ExplainMetricsLayout.indentStep)
                    .padding(.trailing, Theme.gapInline)
                    .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: Theme.gapInline) {
                    Text(stage.name)
                        .font(Theme.mono(11, .semibold))
                        .foregroundColor(nameColor)
                        .padding(.horizontal, Theme.stepChip)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: Theme.radiusBadge, style: .continuous)
                                .fill(nameBackground)
                        )

                    if let detail = stage.detailText {
                        Text(detail)
                            .font(Theme.monoSmall)
                            .foregroundColor(Theme.textPrimarySoft)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }

                if !stage.metricsText.isEmpty {
                    Text(stage.metricsText)
                        .font(Theme.monoTiny)
                        .foregroundColor(Theme.textTertiary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)
        }
        // A repeating dense row inside the plan tree's own bordered box — the `gutterTight` /
        // `gapInline` pairing `ConnectionRowView` uses for its list rows.
        .padding(.horizontal, Theme.gutterTight)
        .padding(.vertical, Theme.gapInline)
        .frame(minHeight: ExplainMetricsLayout.stageRowHeight, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Stage \(stage.name), depth \(stage.depth)"
            + (stage.detailText.map { ", \($0)" } ?? "")
            + (stage.metricsText.isEmpty ? "" : ", \(stage.metricsText)")
        )
    }
}

// MARK: - Rejected plans

private struct ExplainRejectedPlansView: View {

    let plans: [ExplainRejectedPlan]

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            SectionLabel("REJECTED PLANS", trailingNote: "— \(plans.count) considered and discarded")

            VStack(alignment: .leading, spacing: Theme.gapLabel) {
                ForEach(plans) { plan in
                    HStack(spacing: Theme.gapInline) {
                        Text(plan.summary)
                            .font(Theme.monoSmall)
                            .foregroundColor(Theme.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        if let index = plan.indexNames.first {
                            Text(index)
                                .font(Theme.monoTiny)
                                .foregroundColor(Theme.textTertiary)
                        }
                    }
                    .padding(.horizontal, Theme.gutterTight)
                    .frame(height: Theme.dataRowHeight)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                    .fill(Theme.tableHeaderBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                    .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
            )
        }
    }
}

// MARK: - Raw JSON (EXPLAIN-2)

/// The collapsible raw explain reply, painted by the JSON view's own renderer.
private struct ExplainRawJSONView: View {

    @ObservedObject var model: ExplainModel
    let staticRendering: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            HStack(spacing: Theme.gapInline) {
                Button {
                    model.toggleRaw()
                } label: {
                    HStack(spacing: Theme.gapLabel) {
                        Image(systemName: model.rawExpanded ? "chevron.down" : "chevron.right")
                            .font(Theme.monoTiny)
                            .accessibilityHidden(true)
                        Text("Raw explain output")
                    }
                }
                .buttonStyle(.kalkiQuiet)
                .help(model.rawExpanded ? "Hide the raw explain reply" : "Show the raw explain reply")

                Spacer(minLength: 0)

                Button("Copy") { model.copyRawJSON() }
                    .buttonStyle(.kalkiQuiet)
                    .help("Copy the whole explain reply as extended JSON")
            }

            if model.rawExpanded {
                let rendered = model.rawJSON()
                Group {
                    if staticRendering {
                        Color.clear
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .overlay(alignment: .topLeading) { rawLines(rendered) }
                            .clipped()
                    } else {
                        ScrollView([.vertical, .horizontal]) { rawLines(rendered) }
                    }
                }
                .frame(height: ExplainMetricsLayout.rawHeight)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                        .fill(Theme.tableHeaderBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                        .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
                )
                .textSelection(.enabled)
            }
        }
    }

    private func rawLines(_ rendered: RenderedJSON) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rendered.lines) { line in
                JSONLineView(line: line, highlights: [])
            }
            if rendered.isTruncated {
                Text("Output truncated at \(ExplainModel.rawCharacterBudget) characters — use Copy for the whole reply.")
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                    .padding(.top, Theme.gapInline)
            }
        }
        .padding(Theme.padCard)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
