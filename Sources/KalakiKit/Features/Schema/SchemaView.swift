import SwiftUI

/// The Schema tab (SCHEMA-1..4): sample-size control, progress with cancel, the analyzed field
/// tree and the click-to-query actions.
struct SchemaView: View {

    @StateObject private var model: SchemaAnalysisModel
    /// Analyses once when the tab first appears, then never again on its own — re-running is
    /// always the reader's choice (Analyze / ⌘R).
    @State private var hasAutoRun = false
    /// `false` in snapshots, which render a state rather than fetch one.
    private let analysesOnAppear: Bool
    /// Draws the sample-size editor as a label and the field tree in a plain stack.
    /// `ImageRenderer` cannot rasterise AppKit-backed editors (they come out as a hazard bar) and
    /// gives a `ScrollView` no viewport, so its lazy content rasterises as an empty band. Only the
    /// containers differ — every row, chip and bar is the one the app draws.
    private let staticRendering: Bool

    init(model: SchemaAnalysisModel, analysesOnAppear: Bool = true, staticRendering: Bool = false) {
        _model = StateObject(wrappedValue: model)
        self.analysesOnAppear = analysesOnAppear
        self.staticRendering = staticRendering
    }

    init(context: TabContext) {
        self.init(model: SchemaAnalysisModel(context: context))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.borderStrong)

            if model.isRunning { progressStrip }

            if let errorText = model.errorText {
                ErrorBanner(
                    text: errorText,
                    detail: model.errorDetail,
                    retry: { model.analyze() }
                )
                .padding(Theme.spacing10)
            }

            if let note = model.infoNote, !model.isRunning {
                MessageBanner(tone: .warning, text: note)
                    .padding(.horizontal, Theme.spacing10)
                    .padding(.top, Theme.spacing8)
            }

            content
        }
        .background(Theme.contentBackground)
        .onAppear {
            model.attachToShell()
            guard analysesOnAppear, !hasAutoRun, model.canAnalyze else { return }
            hasAutoRun = true
            model.analyze()
        }
    }

    // MARK: - Header (SCHEMA-1)

    private var header: some View {
        HStack(spacing: Theme.spacing10) {
            Text("Sample")
                .font(Theme.control)
                .foregroundColor(Theme.textSecondary)

            sampleSizeField

            Text("documents")
                .font(Theme.control)
                .foregroundColor(Theme.textSecondary)

            if model.isRunning {
                SecondaryButton("Cancel", help: "Stop sampling and analyzing") { model.cancel() }
            } else {
                AccentButton(
                    "Analyze",
                    command: .refresh,
                    help: model.analyzeHelp
                ) { model.analyze() }
                .disabled(!model.canAnalyze)
            }

            if let error = model.sampleSizeError {
                Text(error)
                    .font(Theme.caption)
                    .foregroundColor(Theme.errorText)
                    .lineLimit(1)
            }

            Spacer(minLength: Theme.spacing8)

            if model.result != nil {
                IconButton(systemName: "chevron.down.square", help: "Expand every field") {
                    model.expandAll()
                }
                .disabled(!model.canExpandAll)

                IconButton(systemName: "chevron.right.square", help: "Collapse every field") {
                    model.collapseAll()
                }
                .disabled(!model.canCollapseAll)
            }
        }
        .padding(.horizontal, Theme.spacing12)
        .frame(height: Theme.toolbarHeight)
        .background(Theme.toolbarBackground)
    }

    @ViewBuilder
    private var sampleSizeField: some View {
        let help = model.sampleSizeError ?? "How many documents $sample reads (SCHEMA-1)"
        if staticRendering {
            Text(model.sampleSizeText.isEmpty ? "1000" : model.sampleSizeText)
                .font(Theme.monoData)
                .foregroundColor(model.sampleSizeText.isEmpty ? Theme.textTertiary : Theme.textPrimary)
                .multilineTextAlignment(.trailing)
                .frame(width: 62, alignment: .trailing)
                .kalakiField(mono: true, invalid: model.sampleSizeError != nil)
                .help(help)
                .accessibilityLabel("Sample size in documents")
        } else {
            TextField("1000", text: $model.sampleSizeText)
                .textFieldStyle(.plain)
                .font(Theme.monoData)
                .multilineTextAlignment(.trailing)
                .frame(width: 62)
                .kalakiField(mono: true, invalid: model.sampleSizeError != nil)
                .help(help)
                .accessibilityLabel("Sample size in documents")
                .onSubmit { if model.canAnalyze { model.analyze() } }
        }
    }

    // MARK: - Progress (STATE-2)

    private var progressStrip: some View {
        VStack(spacing: Theme.spacing6) {
            HStack(spacing: Theme.spacing8) {
                if model.progressFraction == nil {
                    // `InlineSpinner`, not `ProgressView`: AppKit draws the stock spinner and
                    // `ImageRenderer` turns it into a hazard glyph, which would leave the sampling
                    // state unverifiable in the snapshot pass.
                    InlineSpinner(size: 11)
                }
                Text(model.progressLabel)
                    .font(Theme.control)
                    .foregroundColor(Theme.textSecondary)
                Spacer()
                Button("Cancel") { model.cancel() }
                    .buttonStyle(.kalakiQuiet)
                    .help("Stop the analysis")
            }

            if let fraction = model.progressFraction {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Theme.borderMid)
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(Theme.accent)
                            .frame(width: max(2, proxy.size.width * fraction))
                    }
                }
                .frame(height: 4)
                .accessibilityLabel("Analysis progress \(SchemaFormat.percent(fraction))")
            }
        }
        .padding(.horizontal, Theme.spacing12)
        .padding(.vertical, Theme.spacing8)
        .background(Theme.contentBackgroundAlt)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderHairline).frame(height: Theme.hairline)
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle:
            EmptyStateView(
                icon: "chart.bar.doc.horizontal",
                title: "Schema not analyzed yet",
                // The typed text only reads well once it parses — "samples lots documents" does
                // not. An unusable field falls back to the number Analyze would actually use.
                message: "Kalaki samples \(ShortCount.exact(Int64(model.sampleSize ?? SchemaAnalysisModel.defaultSampleSize))) documents with $sample and infers the field tree from what it finds.",
                cta: model.canAnalyze ? .init("Analyze", command: .refresh) { model.analyze() } : nil,
                footnote: "Namespace \(model.namespace)"
            )

        case .empty:
            EmptyStateView(
                icon: "tray",
                title: "Nothing to sample",
                message: "\(model.namespace) holds no documents, so there is no schema to infer yet.",
                cta: model.canAnalyze ? .init("Analyze again", command: .refresh) { model.analyze() } : nil
            )

        case .failed:
            EmptyStateView(
                icon: "exclamationmark.triangle",
                title: "Analysis failed",
                message: model.errorText ?? "The server refused the sample.",
                cta: model.canAnalyze ? .init("Try again", command: .refresh) { model.analyze() } : nil
            )

        case .sampling, .analysing:
            if model.result == nil {
                // Same containment as the static tree: fourteen placeholder rows are taller than a
                // short tab, and a stack that reports that height would push the toolbar out of
                // the pane instead of being clipped by it.
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        SkeletonRows(shape: .table(columns: [nil, 96, 120, 54]), rows: 14, showsHeader: true)
                            .padding(.horizontal, Theme.spacing12)
                            .padding(.top, Theme.spacing8)
                    }
                    .clipped()
            } else {
                loadedTree
            }

        case .loaded:
            loadedTree
        }
    }

    private var loadedTree: some View {
        VStack(spacing: 0) {
            summaryLine
            columnHeader
            if staticRendering {
                // The rows hang off a flexible `Color.clear` rather than sitting in the stack
                // directly: a plain `VStack` of fixed-height rows reports the whole tree as its
                // minimum height, which shoves the toolbar off the top of the render. The overlay
                // takes its size from the base, draws from the top and clips the overflow —
                // exactly what the `ScrollView` shows before the reader scrolls.
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .top) { VStack(spacing: 0) { treeRows } }
                    .clipped()
            } else {
                // NFR-2: the outline takes focus so ↑/↓ move the selection and ←/→ fold it —
                // without this the field detail panel is mouse-only.
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 0) { treeRows }
                    }
                    .focusable()
                    .focusEffectDisabled()
                    .onMoveCommand { direction in
                        switch direction {
                        case .up: model.moveSelection(by: -1)
                        case .down: model.moveSelection(by: 1)
                        case .left: model.moveDisclosure(expanding: false)
                        case .right: model.moveDisclosure(expanding: true)
                        @unknown default: break
                        }
                        if let path = model.selectedPath { proxy.scrollTo(path) }
                    }
                    .accessibilityLabel("Schema fields")
                }
            }
        }
    }

    private var treeRows: some View {
        ForEach(model.visibleRows) { node in
            VStack(spacing: 0) {
                SchemaFieldRow(
                    node: node,
                    isExpanded: model.isExpanded(node),
                    isSelected: model.selectedPath == node.displayPath,
                    toggle: { model.toggleExpansion(node) },
                    select: { model.select(node) },
                    run: { model.run($0) },
                    copy: { model.copy($0) }
                )
                if model.selectedPath == node.displayPath {
                    SchemaFieldDetail(
                        node: node,
                        run: { model.run($0) },
                        copy: { model.copy($0) }
                    )
                }
            }
        }
    }

    @ViewBuilder
    private var summaryLine: some View {
        if let result = model.result {
            HStack(spacing: Theme.spacing8) {
                Text(result.summaryText)
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.textSecondary)

                if result.mixedTypeFieldCount > 0 {
                    HStack(spacing: 3) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 8.5))
                            .foregroundColor(Theme.warningDot)
                            // Decorative: the count beside it already says the same thing, so
                            // VoiceOver must not read a second, wordless element (NFR-2).
                            .accessibilityHidden(true)
                        Text("\(result.mixedTypeFieldCount) mixed-type field\(result.mixedTypeFieldCount == 1 ? "" : "s")")
                            .font(Theme.caption)
                            .foregroundColor(Theme.warningText)
                    }
                    .padding(.horizontal, Theme.spacing6)
                    .padding(.vertical, 1)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusBadge, style: .continuous)
                            .fill(Theme.warningBackground)
                    )
                    .help("Fields where the sample contained more than one BSON type")
                }

                Spacer(minLength: Theme.spacing8)

                Text(result.confidenceText)
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(result.confidenceText)
            }
            .padding(.horizontal, Theme.spacing12)
            .frame(height: Theme.headerRowHeight)
            .background(Theme.contentBackgroundAlt)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(result.summaryText). \(result.confidenceText)")
        }
    }

    private var columnHeader: some View {
        HStack(spacing: Theme.spacing6) {
            Text("FIELD")
            Spacer()
            Text("TYPES").frame(width: 96, alignment: .trailing)
            Text("DISTRIBUTION").frame(width: 120, alignment: .leading)
            Text("PRESENCE").frame(width: 54, alignment: .trailing)
        }
        .font(Theme.sectionLabel)
        .foregroundColor(Theme.textTertiary)
        .padding(.leading, Theme.spacing8 + 16)
        .padding(.trailing, Theme.spacing12)
        .frame(height: Theme.headerRowHeight)
        .background(Theme.tableHeaderBackground)
        .overlay(alignment: .bottom) {
            Rectangle().fill(Theme.borderMid).frame(height: Theme.hairline)
        }
    }
}

// MARK: - Previews

#Preview("Schema — loaded") {
    SchemaView(model: SchemaFixtures.loadedModel(), analysesOnAppear: false)
        .frame(width: 900, height: 560)
}

#Preview("Schema — mixed types") {
    SchemaView(model: SchemaFixtures.mixedTypesModel(), analysesOnAppear: false)
        .frame(width: 900, height: 420)
}
