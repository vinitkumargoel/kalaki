import AppKit
import SwiftUI

// MARK: - Command identity

/// Every command the app can perform from a menu, a palette entry, a toolbar button or a
/// keyboard shortcut.
///
/// This is the single vocabulary shared by `MenuCommands` (SHELL-5), `Shortcuts` (KEY),
/// `AppActions` (the handler registry feature agents plug into) and the command palette (PAL-1).
/// Adding a command here and giving it a title is all a feature needs to appear everywhere.
enum AppCommand: String, CaseIterable, Identifiable, Sendable {

    // Application
    case about
    case settings
    case componentGallery
    case shortcutReference

    // File / windows
    case newConnection
    case newWindow
    case openWelcome
    case connectionManager
    case importConnections
    case exportConnections
    case save
    case closeTab
    case closeWindow

    // Edit
    case findInResults
    case filterSidebar
    case copyDocument
    case copyValue
    case copyFieldPath
    case copyDocumentID
    case copyCanonicalJSON

    // View
    case viewTable
    case viewJSON
    case viewTree
    case toggleSidebar

    // Go
    case commandPalette
    case newTab
    case nextTab
    case previousTab
    case queryHistory

    // Collection / documents
    case runQuery
    case insertDocument
    case editSelection
    case deleteSelection
    case newCollection
    case importData
    case exportData
    case exportCode
    case refresh

    // Global cancel (Esc) — handled by the focused surface, listed for SET-7 completeness.
    case cancel

    var id: String { rawValue }

    /// Menu-bar / palette title. Sentence case, no trailing shortcut text (the menu draws that).
    var title: String {
        switch self {
        case .about: return "About Kalki"
        case .settings: return "Settings…"
        case .componentGallery: return "Component Gallery"
        case .shortcutReference: return "Keyboard Shortcuts"
        case .newConnection: return "New Connection…"
        case .newWindow: return "New Window"
        case .openWelcome: return "Welcome to Kalki"
        case .connectionManager: return "All Connections…"
        case .importConnections: return "Import Connections…"
        case .exportConnections: return "Export Connections…"
        case .save: return "Save"
        case .closeTab: return "Close Tab"
        case .closeWindow: return "Close Window"
        case .findInResults: return "Find…"
        case .filterSidebar: return "Filter Databases"
        case .copyDocument: return "Copy Document"
        case .copyValue: return "Copy Value"
        case .copyFieldPath: return "Copy Field Path"
        case .copyDocumentID: return "Copy _id"
        case .copyCanonicalJSON: return "Copy as Canonical Extended JSON"
        case .viewTable: return "Table"
        case .viewJSON: return "JSON"
        case .viewTree: return "Tree"
        case .toggleSidebar: return "Toggle Sidebar"
        case .commandPalette: return "Command Palette…"
        case .newTab: return "New Tab"
        case .nextTab: return "Next Tab"
        case .previousTab: return "Previous Tab"
        case .queryHistory: return "Query History"
        case .runQuery: return "Run Query"
        case .insertDocument: return "Insert Document…"
        case .editSelection: return "Edit Document…"
        case .deleteSelection: return "Delete Selection…"
        case .newCollection: return "New Collection…"
        case .importData: return "Import…"
        case .exportData: return "Export…"
        case .exportCode: return "Export to Language…"
        case .refresh: return "Refresh"
        case .cancel: return "Cancel / close / clear"
        }
    }

    /// The shortcut bound to this command, if any.
    var shortcut: Shortcut? { Shortcuts.shortcut(for: self) }

    /// Rendered key hint (`⌘⇧O`) or `nil` when the command has no binding.
    var keyHint: String? { shortcut?.display }
}

// MARK: - Shortcut groups (SET-7 renders these in order)

enum ShortcutGroup: String, CaseIterable, Identifiable, Sendable {
    case application = "Application"
    case connections = "Connections"
    case windowsAndTabs = "Windows & tabs"
    case navigation = "Navigation"
    case query = "Query"
    case views = "Views"
    case documents = "Documents"
    case editing = "Editing"

    var id: String { rawValue }
}

// MARK: - Shortcut

/// One keyboard binding. Hashable and enumerable so SET-7 can render the whole table from the
/// same values the menu bar binds — a hint can never disagree with reality.
struct Shortcut: Identifiable, Hashable, Sendable {

    let command: AppCommand
    let group: ShortcutGroup
    /// The literal key character; `\r`, `\u{7F}` and `\u{1B}` mean return, delete and escape.
    let character: Character
    let modifiers: EventModifiers
    /// `false` for bindings a focused surface handles itself (Esc), which must not become a
    /// menu key equivalent.
    let menuBound: Bool

    var id: AppCommand { command }

    init(
        _ command: AppCommand,
        group: ShortcutGroup,
        key character: Character,
        modifiers: EventModifiers = .command,
        menuBound: Bool = true
    ) {
        self.command = command
        self.group = group
        self.character = character
        self.modifiers = modifiers
        self.menuBound = menuBound
    }

    var keyEquivalent: KeyEquivalent { KeyEquivalent(character) }

    /// The hint string rendered by `KeyHint` and by SET-7, e.g. `⌘⇧O`, `⌘⌥C`, `⌘↩`, `⌫`.
    ///
    /// Command leads, matching how PRD §KEY and the design markup spell every combination
    /// (`⌘⇧O`, `⌘⌥C`, `⌘⇧]`) — the hint on screen has to read exactly like the spec.
    var display: String {
        var text = ""
        if modifiers.contains(.command) { text += "⌘" }
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        return text + Shortcut.keyLabel(character)
    }

    /// Human label for a key character.
    static func keyLabel(_ character: Character) -> String {
        switch character {
        case "\r": return "↩"
        case "\u{7F}": return "⌫"
        case "\u{1B}": return "Esc"
        case "\t": return "⇥"
        case " ": return "Space"
        default: return String(character).uppercased()
        }
    }

    // Hashable by value; `EventModifiers` is an OptionSet without synthesised Hashable.
    static func == (lhs: Shortcut, rhs: Shortcut) -> Bool {
        lhs.command == rhs.command
            && lhs.character == rhs.character
            && lhs.modifiers.rawValue == rhs.modifiers.rawValue
            && lhs.menuBound == rhs.menuBound
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(command)
        hasher.combine(character)
        hasher.combine(modifiers.rawValue)
        hasher.combine(menuBound)
    }

    /// Key identity used for collision detection: same character + same modifiers.
    var bindingKey: String { "\(modifiers.rawValue)-\(character)" }

    /// The AppKit modifier mask SwiftUI will put on the generated `NSMenuItem`.
    var appKitModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.shift) { flags.insert(.shift) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.control) { flags.insert(.control) }
        return flags
    }
}

// MARK: - Registry

/// The single source of truth for PRD §KEY.
///
/// `MenuCommands` binds from here, `KeyHint` renders from here and SET-7 (Settings ▸ Shortcuts)
/// lists `Shortcuts.grouped` verbatim. Nothing else may hard-code a key equivalent.
enum Shortcuts {

    /// Every binding, in KEY-table order.
    static let all: [Shortcut] = [
        // Application
        Shortcut(.settings, group: .application, key: ","),
        Shortcut(.commandPalette, group: .application, key: "k"),
        Shortcut(.cancel, group: .application, key: "\u{1B}", modifiers: [], menuBound: false),

        // Connections
        Shortcut(.newConnection, group: .connections, key: "n"),
        Shortcut(.connectionManager, group: .connections, key: "o", modifiers: [.command, .shift]),

        // Windows & tabs
        Shortcut(.newTab, group: .windowsAndTabs, key: "t"),
        Shortcut(.closeTab, group: .windowsAndTabs, key: "w"),
        Shortcut(.closeWindow, group: .windowsAndTabs, key: "w", modifiers: [.command, .shift]),
        Shortcut(.nextTab, group: .windowsAndTabs, key: "]", modifiers: [.command, .shift]),
        Shortcut(.previousTab, group: .windowsAndTabs, key: "[", modifiers: [.command, .shift]),

        // Navigation
        Shortcut(.findInResults, group: .navigation, key: "f"),
        Shortcut(.filterSidebar, group: .navigation, key: "f", modifiers: [.command, .shift]),
        Shortcut(.toggleSidebar, group: .navigation, key: "0"),
        Shortcut(.refresh, group: .navigation, key: "r"),

        // Query
        Shortcut(.runQuery, group: .query, key: "\r"),
        Shortcut(.queryHistory, group: .query, key: "y"),
        Shortcut(.exportCode, group: .query, key: "e", modifiers: [.command, .shift]),

        // Views
        Shortcut(.viewTable, group: .views, key: "1"),
        Shortcut(.viewJSON, group: .views, key: "2"),
        Shortcut(.viewTree, group: .views, key: "3"),

        // Documents
        Shortcut(.insertDocument, group: .documents, key: "i"),
        Shortcut(.editSelection, group: .documents, key: "e"),
        // Not menu-bound. AppKit matches a modifier-free menu key equivalent in
        // `NSMenu.performKeyEquivalent(with:)`, which runs *before* the key event reaches the
        // first responder — so a menu-bound bare ⌫ deletes documents while the caret is in the
        // filter editor, a connection name field or the JSON editor. The results views bind it
        // themselves through the responder chain instead (`.onKeyPress(.delete)`), so it only
        // fires when the grid, the JSON list or the tree actually holds focus.
        Shortcut(.deleteSelection, group: .documents, key: "\u{7F}", modifiers: [], menuBound: false),
        Shortcut(.newCollection, group: .documents, key: "n", modifiers: [.command, .shift]),

        // Editing
        Shortcut(.copyDocument, group: .editing, key: "c", modifiers: [.command, .option]),
        Shortcut(.save, group: .editing, key: "s"),
    ]

    private static let index: [AppCommand: Shortcut] = {
        var map: [AppCommand: Shortcut] = [:]
        for shortcut in all { map[shortcut.command] = shortcut }
        return map
    }()

    static func shortcut(for command: AppCommand) -> Shortcut? { index[command] }

    /// Rendered hint for a command, e.g. `⌘⇧O`.
    static func display(for command: AppCommand) -> String? { index[command]?.display }

    /// The KEY table, grouped in `ShortcutGroup` declaration order — exactly what SET-7 renders.
    static var grouped: [(group: ShortcutGroup, shortcuts: [Shortcut])] {
        ShortcutGroup.allCases.compactMap { group in
            let items = all.filter { $0.group == group }
            return items.isEmpty ? nil : (group, items)
        }
    }

    /// Bindings that clash (same character + modifiers). Must always be empty — asserted by the
    /// unit tests and by the `shell/shortcuts-are-unique` self-test.
    static var collisions: [String: [AppCommand]] {
        var buckets: [String: [AppCommand]] = [:]
        for shortcut in all {
            buckets[shortcut.bindingKey, default: []].append(shortcut.command)
        }
        return buckets.filter { $0.value.count > 1 }
    }
}
