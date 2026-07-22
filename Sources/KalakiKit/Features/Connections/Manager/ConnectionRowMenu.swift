import SwiftUI

// MARK: - Descriptor

/// The seven CTX-8 commands, in the PRD's order:
/// `Open · Edit… · Duplicate · Favorite toggle · Move to Group ▸ · Export This Connection… · Remove…`
enum ConnectionRowCommand: String, CaseIterable, Identifiable, Sendable {
    case open
    case edit
    case duplicate
    case favorite
    case moveToGroup
    case exportOne
    case remove

    var id: String { rawValue }
}

/// One rendered menu entry. Built by the model so the self-tests can assert the menu is complete
/// and correctly enabled without driving AppKit — a native `NSMenu` cannot be snapshotted, but
/// this descriptor is exactly what builds it.
struct ConnectionRowMenuItem: Identifiable, Equatable {
    let command: ConnectionRowCommand
    let title: String
    var isEnabled: Bool = true
    var isDestructive: Bool = false
    /// Entries of the `Move to Group ▸` submenu, empty for every other command.
    var submenu: [ConnectionGroupMenuItem] = []
    /// Tooltip. Required whenever `isEnabled` is false, so a disabled item always explains itself.
    var help: String

    var id: String { command.rawValue }
}

/// One entry in `Move to Group ▸`.
struct ConnectionGroupMenuItem: Identifiable, Equatable {
    enum Kind: Equatable {
        case ungrouped
        case existing(String)
        case newGroup
    }

    let kind: Kind
    let title: String
    /// The group the profile is in right now renders with a checkmark.
    var isCurrent: Bool = false

    var id: String {
        switch kind {
        case .ungrouped: return "group.none"
        case .existing(let name): return "group.\(name)"
        case .newGroup: return "group.new"
        }
    }
}

// MARK: - Menu construction

extension ConnectionManagerModel {

    /// The CTX-8 menu for one row. Every item is functional; the two that need the editor module
    /// are disabled with a truthful tooltip when it is absent (never hidden, never dead).
    func menuItems(for profile: ConnectionProfile) -> [ConnectionRowMenuItem] {
        let isConnected = status(for: profile.id).isConnected
        let editorInstalled = canEditConnection

        return [
            ConnectionRowMenuItem(
                command: .open,
                title: isConnected ? "Open Workspace" : "Open",
                help: isConnected
                    ? "Bring up the workspace for this open connection"
                    : "Connect and open the workspace for \(profile.name)"
            ),
            ConnectionRowMenuItem(
                command: .edit,
                title: "Edit…",
                isEnabled: editorInstalled,
                help: editorInstalled
                    ? "Edit this connection's settings"
                    : editorUnavailableHelp
            ),
            ConnectionRowMenuItem(
                command: .duplicate,
                title: "Duplicate",
                help: "Create a copy named “\(profile.name) copy”"
            ),
            ConnectionRowMenuItem(
                command: .favorite,
                title: profile.isFavorite ? "Remove from Favorites" : "Add to Favorites",
                help: profile.isFavorite
                    ? "Stop showing this connection under ★ Favorites"
                    : "Show this connection under ★ Favorites"
            ),
            ConnectionRowMenuItem(
                command: .moveToGroup,
                title: "Move to Group",
                submenu: groupMenuItems(for: profile),
                help: "Move this connection into a group"
            ),
            ConnectionRowMenuItem(
                command: .exportOne,
                title: "Export This Connection…",
                help: "Write this connection to a Kalaki JSON file — without its password"
            ),
            ConnectionRowMenuItem(
                command: .remove,
                title: "Remove…",
                isDestructive: true,
                help: "Delete this connection and its Keychain secrets from this Mac"
            ),
        ]
    }

    /// `Move to Group ▸`: ungrouped, every existing group, then New Group….
    func groupMenuItems(for profile: ConnectionProfile) -> [ConnectionGroupMenuItem] {
        var items: [ConnectionGroupMenuItem] = [
            ConnectionGroupMenuItem(
                kind: .ungrouped,
                title: "No Group",
                isCurrent: profile.group == nil || profile.group?.isEmpty == true
            )
        ]
        for group in store.allGroups {
            items.append(
                ConnectionGroupMenuItem(kind: .existing(group), title: group, isCurrent: profile.group == group)
            )
        }
        items.append(ConnectionGroupMenuItem(kind: .newGroup, title: "New Group…"))
        return items
    }

    /// Runs a CTX-8 command. The one place the menu, the row buttons and the keyboard all meet.
    func perform(_ command: ConnectionRowCommand, on profile: ConnectionProfile) {
        switch command {
        case .open: open(profile)
        case .edit: edit(profile)
        case .duplicate: duplicate(profile)
        case .favorite: toggleFavorite(profile)
        case .moveToGroup: break // handled by the submenu items
        case .exportOne: exportSingle(profile)
        case .remove: Task { await remove(profile) }
        }
    }

    /// Runs a `Move to Group ▸` entry.
    func perform(_ item: ConnectionGroupMenuItem, on profile: ConnectionProfile) {
        switch item.kind {
        case .ungrouped: move(profile, toGroup: nil)
        case .existing(let name): move(profile, toGroup: name)
        case .newGroup: beginNewGroup(for: profile)
        }
    }
}

// MARK: - Menu view

/// The live CTX-8 menu, built from ``ConnectionManagerModel/menuItems(for:)``.
struct ConnectionRowContextMenu: View {

    @ObservedObject var model: ConnectionManagerModel
    let profile: ConnectionProfile

    var body: some View {
        ForEach(model.menuItems(for: profile)) { item in
            switch item.command {
            case .moveToGroup:
                Menu(item.title) {
                    ForEach(item.submenu) { entry in
                        Button {
                            model.perform(entry, on: profile)
                        } label: {
                            Text(entry.isCurrent ? "✓ \(entry.title)" : entry.title)
                        }
                    }
                }
                .help(item.help)

            case .remove:
                Divider()
                Button(role: .destructive) {
                    model.perform(item.command, on: profile)
                } label: {
                    Text(item.title)
                }
                .help(item.help)

            default:
                Button(item.title) {
                    model.perform(item.command, on: profile)
                }
                .disabled(!item.isEnabled)
                .help(item.help)
            }
        }
    }
}
