import SwiftUI

/// One menu item. Title, enablement and key equivalent all come from the shared registries, so
/// SHELL-5 and the KEY table can never drift apart.
///
/// An item with no registered handler renders **disabled, not missing** — and because a disabled
/// AppKit menu item does not swallow its key equivalent, bindings like a bare `⌫` stay safe
/// inside text fields.
struct CommandItem: View {

    @ObservedObject private var actions = AppActions.shared

    let command: AppCommand
    var title: String?

    init(_ command: AppCommand, title: String? = nil) {
        self.command = command
        self.title = title
    }

    var body: some View {
        let button = Button(title ?? command.title) {
            actions.perform(command)
        }
        .disabled(!actions.canPerform(command))

        if let shortcut = Shortcuts.shortcut(for: command), shortcut.menuBound {
            button.keyboardShortcut(shortcut.keyEquivalent, modifiers: shortcut.modifiers)
        } else {
            button
        }
    }
}

/// The full macOS menu bar (SHELL-5).
///
/// Structure is declared once, here. Feature agents never touch this file: they attach handlers
/// with `.appAction(_:perform:)` and the matching items light up.
struct MenuCommands: Commands {

    var body: some Commands {

        // MARK: Kalki
        CommandGroup(replacing: .appInfo) {
            CommandItem(.about)
        }

        CommandGroup(replacing: .appSettings) {
            CommandItem(.settings)
        }

        // MARK: File
        //
        // Everything lives in the `.newItem` group on purpose. `.saveItem` is a document-app
        // placement: in an app with no `DocumentGroup` scene it never materialises, and items
        // put there — Save, Close Tab, Close Window — silently vanish from the menu bar along
        // with their key equivalents. The `shell/menu-registers-every-key-table-binding` smoke
        // step is what catches that.
        CommandGroup(replacing: .newItem) {
            CommandItem(.newConnection)
            CommandItem(.newWindow)
            Divider()
            CommandItem(.connectionManager)
            CommandItem(.openWelcome)
            Divider()
            CommandItem(.importConnections)
            CommandItem(.exportConnections)
            Divider()
            CommandItem(.save)
            Divider()
            CommandItem(.closeTab)
            CommandItem(.closeWindow)
        }

        // MARK: Edit — standard Undo/Cut/Copy/Paste stay; Kalki's copies are appended.
        CommandGroup(after: .pasteboard) {
            Divider()
            CommandItem(.copyDocument)
            CommandItem(.copyValue)
            CommandItem(.copyFieldPath)
            CommandItem(.copyDocumentID)
            CommandItem(.copyCanonicalJSON)
            Divider()
            CommandItem(.findInResults)
            CommandItem(.filterSidebar)
        }

        // MARK: View
        CommandGroup(replacing: .sidebar) {
            CommandItem(.viewTable)
            CommandItem(.viewJSON)
            CommandItem(.viewTree)
            Divider()
            CommandItem(.toggleSidebar)
        }

        // MARK: Go
        CommandMenu("Go") {
            CommandItem(.commandPalette)
            Divider()
            CommandItem(.newTab)
            CommandItem(.nextTab)
            CommandItem(.previousTab)
            Divider()
            CommandItem(.queryHistory)
        }

        // MARK: Collection
        CommandMenu("Collection") {
            CommandItem(.runQuery)
            Divider()
            CommandItem(.insertDocument)
            CommandItem(.editSelection)
            CommandItem(.deleteSelection)
            Divider()
            CommandItem(.newCollection)
            CommandItem(.importData)
            CommandItem(.exportData)
            CommandItem(.exportCode)
            Divider()
            CommandItem(.refresh)
        }

        // MARK: Help
        CommandGroup(replacing: .help) {
            CommandItem(.shortcutReference)
            CommandItem(.componentGallery)
        }
    }
}
