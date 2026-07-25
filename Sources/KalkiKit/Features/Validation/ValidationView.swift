import SwiftUI

// MARK: - Layout

/// Layout constants for the Validation tab. Colours and fonts stay in ``Theme``.
enum ValidationLayout {
    /// Editor height inside the tab.
    static let editorHeight: CGFloat = 320
    /// Width the level/action segmented controls are laid out against.
    static let controlColumnWidth: CGFloat = 260
}

// MARK: - Tab

/// The Validation tab: JSON-schema editor, level/action controls, Save, and the VALID-2
/// sample-check buttons.
struct ValidationView: View {

    @StateObject private var model: ValidationModel

    /// Draws the validator editor as a static text box and stacks the sections eagerly.
    /// `ImageRenderer` cannot rasterise AppKit-backed editors and gives a `ScrollView` no
    /// viewport, so its content rasterises as an empty band. Only the containers differ — every
    /// banner, control and line is the one the app draws.
    private let staticRendering: Bool

    init(context: TabContext) {
        _model = StateObject(wrappedValue: ValidationModel(context: context))
        staticRendering = false
    }

    /// Direct initialiser for snapshots, previews and self-tests.
    init(model: ValidationModel, staticRendering: Bool = false) {
        _model = StateObject(wrappedValue: model)
        self.staticRendering = staticRendering
    }

    var body: some View {
        VStack(spacing: 0) {
            ValidationHeaderView(model: model)
            Divider().overlay(Theme.borderStrong)
            content
        }
        .background(Theme.contentBackground)
        .onAppear { model.start() }
        .onDisappear { model.handleClose() }
        .onChange(of: model.draft) { model.park() }
        .appAction(.save, enabled: model.canSave) { model.requestSave() }
        .appAction(.refresh) { model.refresh() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Validation rules for \(model.namespace)")
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .idle, .loading:
            VStack(alignment: .leading, spacing: Theme.gapRow) {
                Text("Reading the validator on \(model.namespace)…")
                    .font(Theme.footnote)
                    .foregroundColor(Theme.textSecondary)
                SkeletonRows(shape: .list, rows: 6)
            }
            .padding(Theme.padCard)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

        case .failed(let message):
            VStack(spacing: Theme.gapRow) {
                ErrorBanner(text: message, retry: { model.refresh() })
                Spacer(minLength: 0)
            }
            .padding(Theme.padCard)

        case .noValidator:
            EmptyStateView(
                icon: "checkmark.shield",
                title: "No validation rules",
                message: "\(model.namespace) accepts any document. Add a $jsonSchema to require "
                    + "fields and constrain their types.",
                cta: model.canMutate ? .init("Add validation") { model.seedStarterTemplate() } : nil,
                footnote: model.canMutate
                    ? "The starter schema is drafted from \(ValidationModel.templateSampleSize) sampled documents."
                    : model.readOnlyHelp
            )

        case .loaded:
            ValidationEditorView(model: model, staticRendering: staticRendering)
        }
    }
}

// MARK: - Header

private struct ValidationHeaderView: View {

    @ObservedObject var model: ValidationModel

    var body: some View {
        HStack(spacing: Theme.gapInline) {
            Text(model.namespace)
                .font(Theme.title)
                .foregroundColor(Theme.textPrimary)

            if model.isDirty {
                Text("UNSAVED")
                    .font(Theme.badgeSmall)
                    .foregroundColor(Theme.warningText)
                    .padding(.horizontal, Theme.stepChip)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusBadgeSmall, style: .continuous)
                            .fill(Theme.warningBackground)
                    )
                    .accessibilityLabel("Unsaved changes")
            }

            if !model.canMutate {
                Text("READ-ONLY")
                    .font(Theme.badgeSmall)
                    .foregroundColor(Theme.textSecondary)
                    .padding(.horizontal, Theme.stepChip)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusBadgeSmall, style: .continuous)
                            .fill(Theme.chipBackground)
                    )
                    .help(model.readOnlyHelp)
                    .accessibilityLabel("Read-only connection")
            }

            if let staleness = model.stalenessText {
                Text("read \(staleness)")
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
            }

            Spacer(minLength: Theme.gapInline)

            Button("Revert") { model.requestRevert() }
                .buttonStyle(.kalkiQuiet)
                .disabled(!model.isDirty)
                .help(
                    model.isDirty
                        ? "Discard the edits and go back to what the server stores"
                        : "The editor already matches the server."
                )

            Button {
                model.requestSave()
            } label: {
                // `stepChip` is reserved for a chip's own interior padding, not the gap between
                // adjacent elements — the label and its key hint are adjacent controls, so this
                // is `gapInline` even though the hint itself reads as a small pill.
                HStack(spacing: Theme.gapInline) {
                    Text("Save")
                    KeyHint(.save, onAccent: true)
                }
            }
            .buttonStyle(.kalkiAccent)
            .disabled(!model.canSave)
            .help(model.saveBlockedReason ?? "Apply these rules with collMod (⌘S)")
            .accessibilityLabel("Save validation rules")
        }
        .padding(.horizontal, Theme.gutter)
        .padding(.vertical, Theme.gapInline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.toolbarBackground)
    }
}

// MARK: - Editor

private struct ValidationEditorView: View {

    @ObservedObject var model: ValidationModel
    let staticRendering: Bool

    var body: some View {
        if staticRendering {
            // The sections hang off a flexible `Color.clear` rather than sitting in the stack
            // directly: a plain `VStack` reports the whole editor as its minimum height, which
            // shoves the toolbar off the top of the render. The overlay takes its size from the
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
        VStack(alignment: .leading, spacing: Theme.gapRow) {
            if let error = model.saveError {
                ErrorBanner(
                    text: error,
                    detail: model.saveErrorDetail,
                    retry: model.canSave ? { model.requestSave() } : nil,
                    dismiss: { model.dismissSaveError() }
                )
            }

            if !model.canMutate {
                MessageBanner(tone: .neutral, text: model.readOnlyHelp)
            }

            SectionLabel("VALIDATOR", trailingNote: "— applied to future writes only")

            editor

            BSONParseStatusLine(status: model.parseStatus) { position in
                model.caretRequest = position
            }

            ValidationControlsView(model: model, staticRendering: staticRendering)

            ValidationSampleCheckView(model: model)

            HStack(spacing: Theme.gapInline) {
                Text(model.collModText)
                    .font(Theme.monoTiny)
                    .foregroundColor(Theme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Button("Copy") { model.copyCollModCommand() }
                    .buttonStyle(.kalkiQuiet)
                    .help("Copy the collMod command Save would run")
            }
            // Without a flexible tail the eager stack hands its slack to the editor box, which
            // then stretches past its own height. A `ScrollView` never has slack.
            if staticRendering { Spacer(minLength: 0) }
        }
        .padding(Theme.padCard)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var editor: some View {
        if staticRendering {
            Text(model.draft.isEmptyValidator ? "{ }" : model.draft.text)
                .font(Theme.monoSmall)
                .foregroundColor(Theme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(Theme.padCard)
                .frame(height: ValidationLayout.editorHeight, alignment: .topLeading)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                        .fill(Theme.contentBackgroundAlt)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                        .strokeBorder(
                            model.parseStatus.isValid ? Theme.borderMid : Theme.errorBorder,
                            lineWidth: Theme.hairline
                        )
                )
                .clipped()
        } else {
            BSONEditorBox(
                text: $model.draft.text,
                caret: $model.caretRequest,
                accessibilityLabel: "Validator document for \(model.namespace)",
                isEditable: model.canMutate && !model.isSaving,
                isInvalid: !model.parseStatus.isValid,
                height: ValidationLayout.editorHeight
            )
        }
    }
}

// MARK: - Level / action controls (VALID-1)

private struct ValidationControlsView: View {

    @ObservedObject var model: ValidationModel
    let staticRendering: Bool

    var body: some View {
        // Level and Action are two distinct labelled sections sitting side by side rather than
        // stacked, so the gap between them is the same between-sections role `gapSection` plays
        // vertically elsewhere; the gap from each label to its own controls is `gapRow`, same as
        // `EditFormSection`.
        HStack(alignment: .top, spacing: Theme.gapSection) {
            VStack(alignment: .leading, spacing: Theme.gapRow) {
                SectionLabel("VALIDATION LEVEL")
                if staticRendering {
                    ValidationSegments(
                        titles: ValidationLevel.allCases.map(\.title),
                        selected: model.draft.level.title
                    )
                } else {
                    Picker("Validation level", selection: $model.draft.level) {
                        ForEach(ValidationLevel.allCases) { level in
                            Text(level.title).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(!model.canMutate || model.isSaving)
                    .frame(width: ValidationLayout.controlColumnWidth)
                    .help(model.canMutate ? model.draft.level.help : model.readOnlyHelp)
                    .accessibilityLabel("Validation level")
                }

                Text(model.draft.level.help)
                    .font(Theme.caption)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: ValidationLayout.controlColumnWidth, alignment: .leading)
            }

            VStack(alignment: .leading, spacing: Theme.gapRow) {
                SectionLabel("VALIDATION ACTION")
                if staticRendering {
                    ValidationSegments(
                        titles: ValidationAction.allCases.map(\.title),
                        selected: model.draft.action.title
                    )
                } else {
                    Picker("Validation action", selection: $model.draft.action) {
                        ForEach(ValidationAction.allCases) { action in
                            Text(action.title).tag(action)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(!model.canMutate || model.isSaving)
                    .frame(width: ValidationLayout.controlColumnWidth)
                    .help(model.canMutate ? model.draft.action.help : model.readOnlyHelp)
                    .accessibilityLabel("Validation action")
                }

                Text(model.draft.action.help)
                    .font(Theme.caption)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: ValidationLayout.controlColumnWidth, alignment: .leading)
            }

            Spacer(minLength: 0)
        }
    }
}

/// Snapshot stand-in for a `.segmented` `Picker`, which is AppKit-backed and rasterises as a
/// hazard bar. Same options, same selection, drawn in SwiftUI primitives.
private struct ValidationSegments: View {

    let titles: [String]
    let selected: String

    var body: some View {
        HStack(spacing: 0) {
            ForEach(titles, id: \.self) { title in
                Text(title)
                    .font(Theme.body)
                    .foregroundColor(title == selected ? Theme.textPrimary : Theme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, Theme.step1)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.radiusBadge, style: .continuous)
                            .fill(title == selected ? Theme.contentBackground : Color.clear)
                    )
                    .padding(2)
            }
        }
        .frame(width: ValidationLayout.controlColumnWidth)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .fill(Theme.segmentedBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.borderMid, lineWidth: Theme.hairline)
        )
    }
}

// MARK: - Sample check (VALID-2)

private struct ValidationSampleCheckView: View {

    @ObservedObject var model: ValidationModel

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.gapRow) {
            SectionLabel("SAMPLE CHECK", trailingNote: "— run these rules as a filter over the stored documents")

            HStack(spacing: Theme.gapInline) {
                Button(ValidationQueryHandoff.Request.Kind.matching.buttonTitle) {
                    model.showDocuments(.matching)
                }
                .buttonStyle(.kalkiSecondary)
                .disabled(!model.canRunSampleCheck)
                .help(
                    model.sampleCheckBlockedReason
                        ?? "Count and open the documents that satisfy these rules"
                )

                Button(ValidationQueryHandoff.Request.Kind.failing.buttonTitle) {
                    model.showDocuments(.failing)
                }
                .buttonStyle(.kalkiSecondary)
                .disabled(!model.canRunSampleCheck)
                .help(
                    model.sampleCheckBlockedReason
                        ?? "Count and open the documents that would fail these rules"
                )

                if model.isCheckingSample {
                    ProgressView()
                        .controlSize(.small)
                        .help("Counting matching documents on the server")
                }

                Spacer(minLength: 0)
            }

            if let check = model.sampleCheck {
                HStack(spacing: Theme.gapInline) {
                    Image(systemName: check.kind == .failing && check.count > 0
                        ? "exclamationmark.triangle.fill"
                        : "info.circle.fill")
                        .font(Theme.caption)
                        .foregroundColor(check.kind == .failing && check.count > 0
                            ? Theme.warningText
                            : Theme.textSecondary)
                        .accessibilityHidden(true)
                    Text(check.summary)
                        .font(Theme.footnote)
                        .foregroundColor(check.kind == .failing && check.count > 0
                            ? Theme.warningText
                            : Theme.textSecondary)
                    Text(check.filterText)
                        .font(Theme.monoTiny)
                        .foregroundColor(Theme.textTertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                    Spacer(minLength: 0)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(check.kind.bannerText). \(check.summary)")
            }
        }
    }
}
