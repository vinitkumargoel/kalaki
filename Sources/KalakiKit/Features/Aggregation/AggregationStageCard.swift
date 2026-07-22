import MongoKitten
import SwiftUI

// MARK: - Metrics

/// Layout constants for the stage list. Colours and fonts stay in ``Theme``; these are the sizes
/// design 1a's density implies for a card built on the 8 pt-radius row with a mono editor.
enum AggregationMetrics {
    static let stageEditorHeight: CGFloat = 92
    static let rawEditorMinimumHeight: CGFloat = 220
    static let cardSpacing: CGFloat = 10
    static let listPadding: CGFloat = 12
    static let previewRowHeight: CGFloat = 22
    static let headerHeight: CGFloat = 38
    static let stageColumnWidth: CGFloat = 440
    static let pickerWidth: CGFloat = 420
    static let pickerHeight: CGFloat = 440
}

// MARK: - Static-rendering scroll

/// A `ScrollView` in the running app; a plain top-aligned container under
/// `documentsStaticRendering`, because `ImageRenderer` never lays out a scroll view's content —
/// a snapshot of a scrolling list would otherwise be an empty box.
/// See `EnvironmentValues.documentsStaticRendering`.
struct AggregationScroll<Content: View>: View {

    @Environment(\.documentsStaticRendering) private var staticRendering

    @ViewBuilder let content: Content

    var body: some View {
        if staticRendering {
            // `Color.clear` accepts exactly the space the scroll view would have occupied, so the
            // overlaid content is clipped to it instead of stretching its container the way an
            // unconstrained stack would.
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .overlay(alignment: .topLeading) { content }
                .clipped()
        } else {
            ScrollView { content }
        }
    }
}

// MARK: - Stage card

/// One stage in the builder (AGG-1) plus its AGG-2 preview strip.
struct AggregationStageCard: View {

    @ObservedObject var model: AggregationModel
    let stage: AggregationStage
    let position: Int

    @State private var isDropTarget = false

    /// `.draggable` installs an AppKit drag source that `ImageRenderer` paints as a hazard stripe,
    /// so the snapshot harness renders the card without it.
    /// See `EnvironmentValues.documentsStaticRendering`.
    @Environment(\.documentsStaticRendering) private var staticRendering

    private var status: AggregationStageStatus { stage.status }
    private var isExpanded: Bool { model.expandedPreviews.contains(stage.id) }
    private var preview: AggregationStagePreview? { model.previews[stage.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            editor
            if !status.isValid { parseErrorRow }
            if isExpanded { AggregationPreviewStrip(model: model, stage: stage) }
        }
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .fill(stage.isEnabled ? Theme.contentBackground : Theme.tabStripBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(borderColor, lineWidth: Theme.hairline)
        )
        .opacity(stage.isEnabled ? 1 : 0.65)
        .contextMenu { AggregationStageMenu(model: model, stage: stage) }
        .modifier(DragReorder(isEnabled: !staticRendering, stage: stage, model: model, isTargeted: $isDropTarget))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Stage \(position), \(stage.displayOperator)")
        .accessibilityValue(stage.isEnabled ? "Enabled" : "Disabled")
    }

    private var borderColor: Color {
        if isDropTarget { return Theme.accent }
        if stage.isEnabled, !status.isValid { return Theme.errorBorder }
        if stage.writes { return Theme.warningBorder }
        return Theme.borderMid
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: Theme.spacing8) {
            Image(systemName: "line.3.horizontal")
                .font(Theme.monoTiny)
                .foregroundColor(Theme.textQuaternary)
                .help("Drag to reorder this stage")
                .accessibilityLabel("Reorder handle for stage \(position)")

            Toggle("", isOn: Binding(
                get: { stage.isEnabled },
                set: { model.setEnabled($0, forStage: stage.id) }
            ))
            .labelsHidden()
            .toggleStyle(.checkbox)
            .help(stage.isEnabled
                  ? "Disable this stage — it stays in the pipeline but is not sent to the server"
                  : "Enable this stage")
            .accessibilityLabel("Stage \(position) enabled")

            Text("\(position)")
                .font(Theme.monoTiny)
                .foregroundColor(Theme.textQuaternary)
                .frame(minWidth: 12, alignment: .trailing)
                .accessibilityHidden(true)

            Text(stage.displayOperator)
                .font(Theme.monoData)
                .foregroundColor(stage.writes ? Theme.warningText : Theme.bsonNumber)

            if stage.writes {
                OutlineBadge(
                    text: "WRITES",
                    accessibilityText: "This stage writes to the server",
                    help: "\(stage.displayOperator) writes the pipeline's output to a collection. "
                        + "Kalaki asks for confirmation before running it."
                )
            }

            Spacer(minLength: Theme.spacing8)

            previewToggle

            Button {
                model.removeStage(id: stage.id)
            } label: {
                Image(systemName: "trash").font(Theme.control)
            }
            .buttonStyle(.kalakiIcon)
            .help("Delete stage \(position)")
            .accessibilityLabel("Delete stage \(position)")
        }
        .padding(.horizontal, Theme.spacing10)
        .frame(height: Theme.headerRowHeight + 4)
    }

    private var previewToggle: some View {
        Button {
            model.togglePreview(stageID: stage.id)
        } label: {
            HStack(spacing: Theme.spacing4) {
                Text("Preview")
                    .font(Theme.caption)
                Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.system(size: 8, weight: .semibold))
            }
            .foregroundColor(previewToneColor)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(previewHelp)
        .accessibilityLabel("Preview after stage \(position)")
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }

    private var previewToneColor: Color {
        if preview?.error != nil { return Theme.errorText }
        return isExpanded ? Theme.textPrimarySoft : Theme.textSecondary
    }

    private var previewHelp: String {
        if !model.livePreviewEnabled {
            return "Live preview is off — turn it back on in the toolbar to sample this stage."
        }
        return isExpanded
            ? "Hide the sample of documents leaving this stage"
            : "Show \(model.sampleSize) documents as they leave this stage"
    }

    // MARK: Editor

    private var editor: some View {
        BSONEditorBox(
            text: model.binding(forStage: stage.id),
            caret: Binding(
                get: { model.caretRequests[stage.id] },
                set: { model.caretRequests[stage.id] = $0 }
            ),
            accessibilityLabel: "Stage \(position) body, \(stage.displayOperator)",
            isEditable: true,
            isInvalid: stage.isEnabled && !status.isValid,
            height: AggregationMetrics.stageEditorHeight
        )
        .padding(.horizontal, Theme.spacing10)
        .padding(.bottom, Theme.spacing8)
    }

    // MARK: Parse error (AGG-1)

    private var parseErrorRow: some View {
        Button {
            model.caretRequests[stage.id] = status.position
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: Theme.spacing6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 9))
                Text(errorText)
                    .font(Theme.monoSmall)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .foregroundColor(Theme.errorText)
            .padding(.horizontal, Theme.spacing10)
            .padding(.bottom, Theme.spacing8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(status.position == nil ? status.message : "Move the caret to the problem")
        .accessibilityLabel("Stage \(position) error: \(errorText)")
    }

    private var errorText: String {
        guard let position = status.position else { return status.message }
        return "\(status.message) (at character \(position + 1))"
    }
}

/// AGG-1 drag handle behaviour, factored out so the snapshot harness can leave it off.
private struct DragReorder: ViewModifier {

    let isEnabled: Bool
    let stage: AggregationStage
    @ObservedObject var model: AggregationModel
    @Binding var isTargeted: Bool

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .draggable(stage.id.uuidString)
                .dropDestination(for: String.self) { items, _ in
                    guard let raw = items.first, let source = UUID(uuidString: raw) else { return false }
                    model.moveStage(id: source, onto: stage.id)
                    return true
                } isTargeted: { isTargeted = $0 }
        } else {
            content
        }
    }
}

// MARK: - Stage context menu

/// CTX menu on a stage card. Every item acts immediately; none is a no-op.
struct AggregationStageMenu: View {

    @ObservedObject var model: AggregationModel
    let stage: AggregationStage

    var body: some View {
        Button(stage.isEnabled ? "Disable Stage" : "Enable Stage") {
            model.setEnabled(!stage.isEnabled, forStage: stage.id)
        }

        Button("Move Up") { model.moveStage(id: stage.id, by: -1) }
            .disabled(!model.canMoveStage(id: stage.id, by: -1))
            .help(model.canMoveStage(id: stage.id, by: -1)
                  ? "Run this stage one place earlier"
                  : "This is already the first stage")

        Button("Move Down") { model.moveStage(id: stage.id, by: 1) }
            .disabled(!model.canMoveStage(id: stage.id, by: 1))
            .help(model.canMoveStage(id: stage.id, by: 1)
                  ? "Run this stage one place later"
                  : "This is already the last stage")

        Divider()

        Button("Add Stage Below…") { model.picker = AggregationPickerRequest(afterStageID: stage.id) }
        Button("Duplicate Stage") { model.duplicateStage(id: stage.id) }
        Button("Copy Stage") { Pasteboard.copy(stage.text) }

        Divider()

        Button("Delete Stage") { model.removeStage(id: stage.id) }
    }
}

// MARK: - Preview strip (AGG-2)

/// The collapsed-by-default sample under a stage: N documents as they leave that stage, with an
/// inline spinner while it runs and the error inline when it fails.
struct AggregationPreviewStrip: View {

    @ObservedObject var model: AggregationModel
    let stage: AggregationStage

    private var preview: AggregationStagePreview? { model.previews[stage.id] }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing6) {
            header
            content
        }
        .padding(.horizontal, Theme.spacing10)
        .padding(.vertical, Theme.spacing8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.contentBackgroundAlt)
        .overlay(alignment: .top) {
            Rectangle().fill(Theme.borderHairlineWarm).frame(height: Theme.hairline)
        }
    }

    private var header: some View {
        HStack(spacing: Theme.spacing6) {
            Text("AFTER THIS STAGE")
                .font(Theme.uiFixed(9, .semibold))
                .kerning(0.4)
                .foregroundColor(Theme.textSecondarySoft)

            if preview?.isLoading == true {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.6)
                    .frame(width: 12, height: 12)
                    .accessibilityLabel("Sampling this stage")
            }

            Spacer(minLength: 0)

            if let preview, preview.hasResult, preview.error == nil {
                Text("\(preview.documents.count) of \(model.sampleSize) sampled · "
                     + "\(Int(preview.elapsedMS.rounded())) ms")
                    .font(Theme.monoTiny)
                    .foregroundColor(Theme.textSecondary)
                    .monospacedDigit()
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if !model.livePreviewEnabled {
            note("Live preview is off. Turn it on in the toolbar to sample this stage.")
        } else if let error = preview?.error {
            Text(error.localizedDescription)
                .font(Theme.monoSmall)
                .foregroundColor(Theme.errorText)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        } else if stage.writes {
            note("\(stage.displayOperator) writes to the server, so Kalaki never samples it. "
                 + "Use Run to perform the write.")
        } else if !stage.status.isValid {
            note("Fix this stage to sample it.")
        } else if let preview, preview.hasResult {
            if preview.documents.isEmpty {
                note("No documents reach this stage.")
            } else {
                documentRows(preview.documents)
            }
        } else if preview?.isLoading == true {
            SkeletonRows(shape: .list, rows: 3)
                .frame(height: AggregationMetrics.previewRowHeight * 3)
        } else {
            note("Waiting for the sample…")
        }
    }

    private func documentRows(_ documents: [BSONDocument]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(Array(documents.enumerated()), id: \.offset) { entry in
                Text(BSONBridge.extendedJSON(entry.element, flavor: .shell, pretty: false))
                    .font(Theme.monoSmall)
                    .foregroundColor(Theme.textPrimarySoft)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(documents.count) sampled documents")
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(Theme.caption)
            .foregroundColor(Theme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
