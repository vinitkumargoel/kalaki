import SwiftUI

// MARK: - Save pipeline (AGG-5)

/// Names a pipeline before storing it against the namespace.
struct SavePipelinePrompt: View {

    @Binding var name: String
    let namespaceText: String
    let stageSummary: String
    let save: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.documentsStaticRendering) private var staticRendering

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing12) {
            Text("Save pipeline")
                .font(Theme.sheetTitle)
                .foregroundColor(Theme.textPrimary)

            Text("Saved pipelines appear in the Load menu for \(namespaceText).")
                .font(Theme.footnote)
                .foregroundColor(Theme.textSecondary)

            if staticRendering {
                // See `EnvironmentValues.documentsStaticRendering`.
                Text(name)
                    .frame(width: 300, alignment: .leading)
                    .kalakiField()
                    .accessibilityLabel("Pipeline name")
            } else {
                TextField("Revenue by day", text: $name)
                    .kalakiField()
                    .frame(width: 300)
                    .onSubmit(commit)
                    .accessibilityLabel("Pipeline name")
            }

            Text(stageSummary)
                .font(Theme.monoSmall)
                .foregroundColor(Theme.textSecondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: Theme.spacing8) {
                Spacer()
                SecondaryButton("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                AccentButton(
                    "Save",
                    command: .save,
                    help: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? "Type a name before saving this pipeline"
                        : "Save this pipeline as “\(name)”",
                    action: commit
                )
                .keyboardShortcut("s", modifiers: .command)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Theme.spacing20)
        .frame(width: 400)
        .background(Theme.sheetBackground)
    }

    private func commit() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        save(trimmed)
        name = ""
        dismiss()
    }
}

// MARK: - Create view (AGG-5)

/// Names the MongoDB view the current pipeline will become.
struct CreateViewPrompt: View {

    @Binding var name: String
    let database: String
    let viewOn: String
    let mongoshCommand: String
    let create: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.documentsStaticRendering) private var staticRendering

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing12) {
            Text("Create view")
                .font(Theme.sheetTitle)
                .foregroundColor(Theme.textPrimary)

            Text("A view stores this pipeline on the server and reads like a collection. "
                 + "It is created in \(database) over \(viewOn) and cannot be written to.")
                .font(Theme.footnote)
                .foregroundColor(Theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            if staticRendering {
                Text(name)
                    .frame(width: 300, alignment: .leading)
                    .kalakiField()
                    .accessibilityLabel("View name")
            } else {
                TextField("daily_totals", text: $name)
                    .kalakiField()
                    .frame(width: 300)
                    .onSubmit(commit)
                    .accessibilityLabel("View name")
            }

            Text(mongoshCommand)
                .font(Theme.monoSmall)
                .foregroundColor(Theme.textSecondary)
                .lineLimit(3)
                .truncationMode(.middle)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)

            HStack(spacing: Theme.spacing8) {
                Spacer()
                SecondaryButton("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                // Title-cased to match the CTX menu item ("Create View…") that opens this sheet;
                // the app's primary buttons are Title Case, its quiet ones sentence case.
                AccentButton(
                    "Create View",
                    help: isNameValid
                        ? "Create the server-side view “\(name)”"
                        : "Type a valid collection name for the view first",
                    action: commit
                )
                .disabled(!isNameValid)
            }
        }
        .padding(Theme.spacing20)
        .frame(width: 440)
        .background(Theme.sheetBackground)
    }

    private var isNameValid: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && !trimmed.hasPrefix("system.") && !trimmed.contains("$")
    }

    private func commit() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isNameValid else { return }
        create(trimmed)
        name = ""
        dismiss()
    }
}
