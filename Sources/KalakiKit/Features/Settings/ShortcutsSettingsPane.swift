import SwiftUI

/// SET-7 Shortcuts — the read-only KEY reference.
///
/// Generated entirely from `Shortcuts.grouped`, the same registry `MenuCommands` binds and
/// `KeyHint` renders. Nothing here is a hand-copied string, so a shortcut cannot appear in this
/// list without also being live in the menu bar.
struct ShortcutsSettingsPane: View {

    /// The grouped KEY table. A stored property so the list is enumerated once per window.
    private let groups = Shortcuts.grouped

    var body: some View {
        SettingsPage(
            title: "Shortcuts",
            subtitle: "Every keyboard shortcut Kalaki registers, read from the same table the menu "
                + "bar binds. \(Shortcuts.all.count) bindings in \(groups.count) groups."
        ) {
            ForEach(groups, id: \.group.id) { entry in
                SettingsGroup(
                    title: entry.group.rawValue,
                    note: entry.shortcuts.count == 1 ? "1 shortcut" : "\(entry.shortcuts.count) shortcuts"
                ) {
                    ForEach(Array(entry.shortcuts.enumerated()), id: \.element.command) { index, shortcut in
                        row(shortcut, first: index == 0)
                    }
                }
            }
        }
    }

    private func row(_ shortcut: Shortcut, first: Bool) -> some View {
        SettingsBlock(separated: !first) {
            HStack(alignment: .firstTextBaseline, spacing: Theme.spacing12) {
                Text(shortcut.command.title)
                    .font(Theme.body)
                    .foregroundColor(Theme.textPrimarySoft)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: Theme.spacing12)

                if !shortcut.menuBound {
                    Text("handled by the focused view")
                        .font(Theme.caption)
                        .foregroundColor(Theme.textQuaternary)
                }

                KeyHint(shortcut.display)
                    .frame(minWidth: 46, alignment: .trailing)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(
                "\(shortcut.command.title), \(KeyHint.spoken(shortcut.display))"
            )
        }
    }
}

#Preview("Shortcuts") {
    ShortcutsSettingsPane()
        .frame(width: 640, height: 700)
}
