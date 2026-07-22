import AppKit
import SwiftUI

// MARK: - Inline cell editor (CRUD-3)

/// The one-line mono field that edits a single scalar cell.
///
/// Sized to the column the cell is drawn at, painted like a table cell with the accent focus ring
/// the table uses, and driven entirely from the keyboard: ↩ commits, Esc cancels.
struct InlineCellEditorView: View {

    @ObservedObject var model: InlineCellEditModel
    var commit: () -> Void
    var cancel: () -> Void

    @Environment(\.documentsStaticRendering) private var staticRendering
    @FocusState private var fieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing4) {
            HStack(spacing: Theme.spacing6) {
                Text(model.fieldLabel)
                    .font(Theme.ui(11, .semibold))
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)

                Text(model.typeName)
                    .font(Theme.monoTiny)
                    .foregroundColor(Theme.textQuaternary)

                Spacer(minLength: Theme.spacing8)

                KeyHint("↩")
                Text("save")
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                KeyHint("esc")
                Text("cancel")
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
            }

            field

            if let message = model.errorMessage {
                Text(message)
                    .font(Theme.caption)
                    .foregroundColor(Theme.errorText)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Theme.spacing8)
        .frame(width: model.cellWidth + Theme.spacing16 * 2, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .fill(Theme.contentBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.accent, lineWidth: 1.5)
        )
        .shadow(
            color: Theme.floatingShadow.color,
            radius: Theme.floatingShadow.radius,
            y: Theme.floatingShadow.y
        )
        .help(model.help)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Editing \(model.fieldLabel) in \(model.namespaceText)")
    }

    @ViewBuilder
    private var field: some View {
        if staticRendering {
            Text(model.text.isEmpty ? " " : model.text)
                .font(Theme.dataFont())
                .foregroundColor(Theme.textPrimary)
                .lineLimit(1)
                .padding(.horizontal, Theme.spacing8)
                .frame(width: model.cellWidth, height: Theme.dataRowHeight, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                        .fill(Theme.contentBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                        .strokeBorder(
                            model.errorMessage == nil ? Theme.inputBorder : Theme.errorBorder,
                            lineWidth: Theme.hairline
                        )
                )
        } else {
            TextField("", text: $model.text)
                .textFieldStyle(.plain)
                .font(Theme.dataFont())
                .foregroundColor(Theme.textPrimary)
                .focused($fieldFocused)
                .onSubmit(commit)
                .onChange(of: model.text) { _, _ in model.validate() }
                .onExitCommand(perform: cancel)
                .padding(.horizontal, Theme.spacing8)
                .frame(width: model.cellWidth, height: Theme.dataRowHeight)
                .background(
                    RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                        .fill(Theme.contentBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusField, style: .continuous)
                        .strokeBorder(
                            model.errorMessage == nil ? Theme.inputBorder : Theme.errorBorder,
                            lineWidth: Theme.hairline
                        )
                )
                .onAppear { fieldFocused = true }
                .accessibilityLabel("Value of \(model.fieldLabel)")
        }
    }
}
