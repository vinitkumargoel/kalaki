import SwiftUI

/// The command set Kalki ships with (PAL-1's "Open in new tab, Export, New Connection,
/// Settings, view switches…").
///
/// Nothing here is special-cased by the palette: every entry goes through
/// ``PaletteCommandRegistry`` exactly like a command a later feature registers from its own
/// module. Availability is read from the live app — `AppActions` enablement, `TabContentRegistry`
/// registration, the profile's read-only flag and the session state — so a command that could not
/// run does not appear at all.
enum PaletteDefaultCommands {

    /// Registers the shipped commands. Idempotent (the registry replaces by id).
    @MainActor
    static func install() {
        PaletteCommandRegistry.register(navigationCommands)
        PaletteCommandRegistry.register(tabKindCommands)
        PaletteCommandRegistry.register(connectionCommands)
        PaletteCommandRegistry.register(appCommands)
        PaletteCommandRegistry.register(destructiveCommands)
        // Declared in `CodeExportCommands.swift` because both rows read the *active tab's* live
        // state rather than anything the palette knows — the extension point `PaletteCommand`
        // documents. Installing them from here keeps `KalkiModules` untouched.
        CodeExportPaletteCommands.install()
    }

    // MARK: - Namespace navigation

    @MainActor
    private static var navigationCommands: [PaletteCommand] {
        [
            PaletteCommand(
                id: "palette.openInNewTab",
                title: { context in "Open \(context.collection ?? context.database ?? "") in new tab" },
                icon: .plus,
                shortcutHint: Shortcuts.display(for: .newTab),
                supportsNewTab: true,
                // Design 1c puts "Open <coll> in new tab" at the head of COMMANDS: it is the
                // primary action on the current namespace.
                priority: 30,
                isAvailable: { context in
                    context.workspace != nil && context.collection != nil && context.database != nil
                },
                run: { context in
                    guard let workspace = context.workspace, let target = context.target else { return }
                    workspace.openTab(kind: .documents, target: target, inNewTab: true)
                }
            ),

            PaletteCommand(
                id: "palette.openOverview",
                title: { context in "Open overview for \(context.database ?? "database")" },
                icon: TabKind.overview.icon,
                isAvailable: { context in
                    context.workspace != nil && context.database != nil && TabKind.overview.isOfferable
                },
                run: { context in
                    guard let workspace = context.workspace, let target = context.target else { return }
                    workspace.openTab(
                        kind: .overview,
                        target: TabTarget(connectionID: target.connectionID, database: target.database),
                        inNewTab: false
                    )
                }
            ),
        ]
    }

    /// One command per registered tab kind: Aggregation, Schema, Indexes, Validation, Explain,
    /// Monitoring. A kind whose module is not installed is not offerable, so it never appears —
    /// this is the seam that lets T20–T25 light up without touching palette code.
    @MainActor
    private static var tabKindCommands: [PaletteCommand] {
        let kinds: [TabKind] = [.aggregation, .schema, .indexes, .validation, .explain, .monitoring]
        return kinds.map { kind in
            PaletteCommand(
                id: "palette.open." + kind.rawValue,
                title: { context in
                    let suffix = kind.scope == .connection
                        ? (context.profile?.name ?? "connection")
                        : (context.namespace ?? "current namespace")
                    return "\(kind.menuTitle.replacingOccurrences(of: "New Tab: ", with: "Open ")) for \(suffix)"
                },
                icon: kind.icon,
                supportsNewTab: true,
                isAvailable: { context in
                    guard context.workspace != nil, kind.isOfferable else { return false }
                    guard let target = context.target else { return false }
                    return target.isComplete(for: kind)
                },
                run: { context in
                    guard let workspace = context.workspace, let target = context.target else { return }
                    workspace.openTab(kind: kind, target: target, inNewTab: false)
                }
            )
        }
    }

    // MARK: - Connection lifecycle

    @MainActor
    private static var connectionCommands: [PaletteCommand] {
        [
            PaletteCommand(
                id: "palette.connect",
                title: { context in "Connect to \(context.profile?.name ?? "connection")" },
                icon: .connection,
                isAvailable: { context in
                    context.workspace != nil && context.profile != nil && !context.isConnected
                },
                run: { context in
                    guard let workspace = context.workspace, let profile = context.profile else { return }
                    workspace.connect(profile)
                }
            ),

            PaletteCommand(
                id: "palette.disconnect",
                title: { context in "Disconnect from \(context.profile?.name ?? "connection")" },
                icon: .connection,
                isAvailable: { context in
                    context.workspace != nil && context.profile != nil && context.isConnected
                },
                run: { context in
                    guard let workspace = context.workspace, let profile = context.profile else { return }
                    workspace.disconnect(profile)
                }
            ),

            PaletteCommand(
                id: "palette.copyURI",
                title: { context in "Copy connection string for \(context.profile?.name ?? "connection")" },
                icon: .copy,
                isAvailable: { context in context.workspace != nil && context.profile != nil },
                run: { context in
                    guard let workspace = context.workspace, let profile = context.profile else { return }
                    workspace.copyRedactedURI(profile)
                }
            ),

            PaletteCommand(
                id: "palette.editConnection",
                title: { context in "Edit \(context.profile?.name ?? "connection")…" },
                icon: .sliders,
                isAvailable: { context in context.profile != nil },
                run: { context in
                    guard let profile = context.profile else { return }
                    WorkspaceIntegration.requestEditConnection(profile)
                }
            ),
        ]
    }

    // MARK: - App-wide commands

    /// Menu-bar commands, wrapped so title, shortcut hint and enablement all come from the one
    /// `Shortcuts`/`AppActions` source of truth (SHELL-5 / KEY).
    @MainActor
    private static var appCommands: [PaletteCommand] {
        [
            PaletteCommand(command: .newConnection, icon: .plus),
            PaletteCommand(command: .connectionManager, icon: .columns),
            PaletteCommand(command: .newWindow, icon: .plus),
            PaletteCommand(command: .newTab, icon: .plus),
            PaletteCommand(command: .refresh, icon: .refresh),
            PaletteCommand(command: .viewTable, icon: .collection, title: "Switch view: Table"),
            PaletteCommand(command: .viewJSON, icon: .code, title: "Switch view: JSON"),
            PaletteCommand(command: .viewTree, icon: .columns, title: "Switch view: Tree"),
            PaletteCommand(
                command: .insertDocument,
                icon: .edit,
                isAvailable: { !$0.isReadOnly }
            ),
            PaletteCommand(command: .exportData, icon: .export),
            PaletteCommand(
                command: .importData,
                icon: .importDocs,
                isAvailable: { !$0.isReadOnly }
            ),
            PaletteCommand(
                command: .newCollection,
                icon: .plus,
                isAvailable: { !$0.isReadOnly }
            ),
            PaletteCommand(command: .findInResults, icon: .search),
            PaletteCommand(command: .filterSidebar, icon: .filter),
            PaletteCommand(command: .toggleSidebar, icon: .sidebar),
            PaletteCommand(command: .queryHistory, icon: .history),
            PaletteCommand(command: .settings, icon: .sliders),
            PaletteCommand(command: .shortcutReference, icon: .keyboard),
        ]
    }

    // MARK: - Destructive commands (hidden on read-only profiles)

    /// All three still route through `ConfirmCenter` after selection (STATE-4) — the palette only
    /// chooses the action, it never performs a destructive write on its own.
    @MainActor
    private static var destructiveCommands: [PaletteCommand] {
        [
            PaletteCommand(
                id: "palette.deleteAllDocuments",
                title: { context in "Delete all documents in \(context.namespace ?? "collection")…" },
                icon: .trash,
                isDestructive: true,
                isAvailable: { context in
                    context.workspace != nil
                        && context.collection != nil
                        && !context.collectionIsView
                        && context.isConnected
                },
                run: { context in
                    guard let workspace = context.workspace,
                          let key = context.databaseKey,
                          let collection = context.collection else { return }
                    workspace.deleteAllDocuments(key: key, collection: collection)
                }
            ),

            PaletteCommand(
                id: "palette.dropCollection",
                title: { context in "Drop \(context.namespace ?? "collection")…" },
                icon: .trash,
                isDestructive: true,
                isAvailable: { context in
                    context.workspace != nil && context.collection != nil && context.isConnected
                },
                run: { context in
                    guard let workspace = context.workspace,
                          let key = context.databaseKey,
                          let collection = context.collection else { return }
                    workspace.dropCollection(
                        key: key,
                        collection: collection,
                        isView: context.collectionIsView
                    )
                }
            ),

            PaletteCommand(
                id: "palette.dropDatabase",
                title: { context in "Drop database \(context.database ?? "")…" },
                icon: .trash,
                isDestructive: true,
                isAvailable: { context in
                    context.workspace != nil && context.database != nil && context.isConnected
                },
                run: { context in
                    guard let workspace = context.workspace, let key = context.databaseKey else { return }
                    workspace.dropDatabase(key: key)
                }
            ),
        ]
    }
}
