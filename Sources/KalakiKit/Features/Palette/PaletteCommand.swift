import SwiftUI

// MARK: - Context

/// Everything a command needs to decide whether it applies and to do its work.
///
/// Built fresh each time the palette opens, from the window that opened it. A palette raised over
/// the welcome or connection-manager window has no ``workspace``; commands that need one simply
/// declare themselves unavailable, which is why those windows show a shorter — never a broken —
/// command list.
@MainActor
struct PaletteContext {

    /// The workspace window the palette was raised over, when there is one.
    weak var workspace: WorkspaceModel?

    /// Current connection / namespace, taken from the active tab, else the sidebar selection.
    var connectionID: UUID?
    var database: String?
    var collection: String?
    /// `true` when the current collection is a MongoDB view (mutations do not apply).
    var collectionIsView: Bool = false

    var profiles: ProfilesStore = .shared
    var hub: SessionHub = .shared
    var actions: AppActions = .shared
    var toasts: ToastCenter = .shared

    var profile: ConnectionProfile? {
        guard let connectionID else { return nil }
        return profiles.profile(id: connectionID)
    }

    var isReadOnly: Bool { profile?.isReadOnly ?? false }

    var isConnected: Bool {
        guard let connectionID else { return false }
        return hub.state(id: connectionID).isConnected
    }

    /// `shop.orders`, `shop`, or `nil` when the palette has no namespace context.
    var namespace: String? {
        switch (database, collection) {
        case let (db?, coll?): return db + "." + coll
        case let (db?, nil): return db
        default: return nil
        }
    }

    var databaseKey: DatabaseKey? {
        guard let connectionID, let database else { return nil }
        return DatabaseKey(connectionID: connectionID, database: database)
    }

    /// The tab target for the current namespace, or `nil` when there is none.
    var target: TabTarget? {
        guard let connectionID else { return nil }
        return TabTarget(connectionID: connectionID, database: database, collection: collection)
    }

    /// Reads the live context out of a workspace window.
    ///
    /// The stores are parameters rather than being read back off `WorkspaceModel` (which keeps
    /// them private): the app always passes the shared ones, and a self-test passes its own
    /// isolated hub/profile store so availability predicates see the same world the window does.
    static func from(
        workspace model: WorkspaceModel?,
        profiles: ProfilesStore? = nil,
        hub: SessionHub? = nil,
        toasts: ToastCenter? = nil,
        actions: AppActions? = nil
    ) -> PaletteContext {
        var context = PaletteContext()
        if let profiles { context.profiles = profiles }
        if let hub { context.hub = hub }
        if let toasts { context.toasts = toasts }
        if let actions { context.actions = actions }
        context.workspace = model
        guard let model else { return context }

        let target = model.activeTab?.target ?? model.sidebar.selection.map(WorkspaceModel.target(for:))
        context.connectionID = target?.connectionID ?? model.contextConnectionID
        context.database = target?.database
        context.collection = target?.collection
        if let key = context.databaseKey, let name = context.collection {
            context.collectionIsView = model.sidebar.collection(key, name)?.isView ?? false
        }
        return context
    }
}

// MARK: - Command

/// A palette-invocable action (PAL-1 "commands").
///
/// # Extension point
///
/// A feature registers its own commands from its own module file — no palette code changes:
///
/// ```swift
/// // Sources/KalakiKit/Features/ImportExport/ImportExportModule.swift  (T24)
/// PaletteCommandRegistry.register(
///     PaletteCommand(
///         id: "importexport.export",
///         title: { context in "Export \(context.collection ?? "collection")…" },
///         symbol: "square.and.arrow.up",
///         isAvailable: { $0.collection != nil },
///         run: { context in ExportSheet.present(for: context.target) }
///     )
/// )
/// ```
///
/// `isAvailable` is evaluated every time the palette opens, so a command can never appear in a
/// state where running it would fail — which is what keeps the list free of dead rows.
struct PaletteCommand: Identifiable {

    /// Stable identity, also the MRU key. Namespace it with your feature (`indexes.create`).
    let id: String

    /// Title for the current context, e.g. `Open orders in new tab`.
    let title: @MainActor (PaletteContext) -> String

    /// SF Symbol drawn at the leading edge. Design 1c uses a plain `›` chevron for commands.
    let symbol: String

    /// Inline hint. Prefer ``PaletteCommand/init(command:…)``, which reads the real binding out
    /// of `Shortcuts` so a hint can never claim a key nothing binds.
    let shortcutHint: String?

    /// `true` when ⌘↩ means something different from ↩ for this command.
    let supportsNewTab: Bool

    /// Small ranking nudge inside COMMANDS, for the one or two commands a feature considers its
    /// primary action. Kept deliberately small (tens of points against match scores in the
    /// hundreds) so it settles near-ties without ever beating a better textual match.
    let priority: Int

    /// Red-intent commands (drop, delete). Hidden entirely on read-only profiles, and still
    /// routed through `ConfirmCenter` after selection.
    let isDestructive: Bool

    /// Whether the command applies right now.
    let isAvailable: @MainActor (PaletteContext) -> Bool

    /// The work. Runs on the main actor after the palette has closed.
    let run: @MainActor (PaletteContext) -> Void

    init(
        id: String,
        title: @escaping @MainActor (PaletteContext) -> String,
        symbol: String = "chevron.right",
        shortcutHint: String? = nil,
        supportsNewTab: Bool = false,
        isDestructive: Bool = false,
        priority: Int = 0,
        isAvailable: @escaping @MainActor (PaletteContext) -> Bool = { _ in true },
        run: @escaping @MainActor (PaletteContext) -> Void
    ) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.shortcutHint = shortcutHint
        self.supportsNewTab = supportsNewTab
        self.isDestructive = isDestructive
        self.priority = priority
        self.isAvailable = isAvailable
        self.run = run
    }

    /// Fixed-title convenience.
    init(
        id: String,
        title: String,
        symbol: String = "chevron.right",
        shortcutHint: String? = nil,
        supportsNewTab: Bool = false,
        isDestructive: Bool = false,
        priority: Int = 0,
        isAvailable: @escaping @MainActor (PaletteContext) -> Bool = { _ in true },
        run: @escaping @MainActor (PaletteContext) -> Void
    ) {
        self.init(
            id: id,
            title: { _ in title },
            symbol: symbol,
            shortcutHint: shortcutHint,
            supportsNewTab: supportsNewTab,
            isDestructive: isDestructive,
            priority: priority,
            isAvailable: isAvailable,
            run: run
        )
    }

    /// Wraps an ``AppCommand``: the menu title, the registered shortcut and the registry's own
    /// enablement, so the palette entry and the menu item can never disagree.
    init(
        command: AppCommand,
        symbol: String,
        title: String? = nil,
        isAvailable: (@MainActor (PaletteContext) -> Bool)? = nil
    ) {
        self.init(
            id: "app." + command.rawValue,
            title: title ?? command.title,
            symbol: symbol,
            shortcutHint: Shortcuts.display(for: command),
            isAvailable: { context in
                guard context.actions.canPerform(command) else { return false }
                return isAvailable?(context) ?? true
            },
            run: { context in context.actions.perform(command) }
        )
    }
}

// MARK: - Registry

/// Where palette commands live.
///
/// Registrations replace by `id`, so a module can be installed twice (the app, a self-test and a
/// snapshot run all call `install()`) without duplicating rows. Declaration order is preserved,
/// which only matters as a tie-break — ranking is by match score and MRU.
@MainActor
enum PaletteCommandRegistry {

    private static var order: [String] = []
    private static var commands: [String: PaletteCommand] = [:]

    /// Adds (or replaces) one command.
    static func register(_ command: PaletteCommand) {
        if commands[command.id] == nil { order.append(command.id) }
        commands[command.id] = command
    }

    static func register(_ newCommands: [PaletteCommand]) {
        for command in newCommands { register(command) }
    }

    /// Every registered command, in registration order.
    static var all: [PaletteCommand] { order.compactMap { commands[$0] } }

    /// The commands that apply to `context`, with destructive ones dropped on read-only profiles.
    static func available(in context: PaletteContext) -> [PaletteCommand] {
        all.filter { command in
            if command.isDestructive && context.isReadOnly { return false }
            return command.isAvailable(context)
        }
    }

    static func contains(id: String) -> Bool { commands[id] != nil }

    /// Test / self-test isolation.
    static func reset() {
        order.removeAll()
        commands.removeAll()
    }
}
