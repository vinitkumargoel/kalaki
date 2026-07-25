import SwiftUI

/// The `New Group…` prompt reached from `Move to Group ▸` (CTX-8) and from the rail.
///
/// A plain sheet rather than a `ConfirmCenter` dialog: this is a creation prompt, not a
/// destructive confirmation, so it must not borrow the destructive chrome.
struct ConnectionGroupPromptSheet: View {

    @ObservedObject var model: ConnectionManagerModel

    /// Draws the field as a label instead of an editor, for `ImageRenderer` snapshots.
    var staticRendering: Bool = false

    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: Theme.gapRow) {
                Text("New group")
                    .font(Theme.sheetTitle)
                    .foregroundColor(Theme.textPrimary)

                Text(subtitle)
                    .font(Theme.body)
                    .foregroundColor(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if staticRendering {
                    Text(name.isEmpty ? "Group name" : name)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .kalkiField(invalid: problem != nil && !name.isEmpty)
                } else {
                    TextField("Group name", text: nameBinding)
                        .kalkiField(invalid: problem != nil && !name.isEmpty)
                        .frame(maxWidth: .infinity)
                        .focused($focused)
                        .onSubmit { model.commitGroupPrompt() }
                        .accessibilityLabel("Group name")
                }

                if let problem, !name.isEmpty {
                    Text(problem)
                        .font(Theme.caption)
                        .foregroundColor(Theme.errorText)
                }
            }
            .padding(Theme.padSheet)
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: Theme.gapInline) {
                Spacer()
                Button("Cancel") { model.cancelGroupPrompt() }
                    .buttonStyle(.kalkiSecondary)
                    .keyboardShortcut(.cancelAction)
                    .help("Leave the groups as they are")
                Button("Create Group") { model.commitGroupPrompt() }
                    .buttonStyle(.kalkiAccentProminent)
                    .disabled(problem != nil)
                    .help(problem ?? "Create the group")
            }
            .padding(.horizontal, Theme.padSheet)
            .padding(.vertical, Theme.gapRow)
            .frame(maxWidth: .infinity)
            .background(Theme.sheetFooterBackground)
            .overlay(alignment: .top) {
                Rectangle().fill(Theme.borderStrongWarm).frame(height: Theme.hairline)
            }
        }
        .frame(width: Theme.confirmWidth)
        .background(Theme.sheetBackground)
        .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSheet, style: .continuous))
        .onAppear { focused = true }
    }

    // MARK: State

    private var name: String { model.groupPrompt?.name ?? "" }

    private var nameBinding: Binding<String> {
        Binding(
            get: { model.groupPrompt?.name ?? "" },
            set: { model.groupPrompt?.name = $0 }
        )
    }

    private var problem: String? { model.groupNameProblem(name) }

    private var subtitle: String {
        guard let profileID = model.groupPrompt?.profileID,
              let profile = model.store.profile(id: profileID) else {
            return "Groups organize the connection list. You can move connections in and out at any time."
        }
        return "“\(profile.name)” moves into the new group."
    }
}
