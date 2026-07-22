import AppKit
import XCTest
@testable import KalakiKit

/// T30 · KEY sweep. Proves the bare `⌫` binding cannot be reached from a menu key equivalent
/// while the user is typing, and that every rendered hint matches a registered binding.
final class ShortcutAuditTests: XCTestCase {

    // MARK: - Bare ⌫ safety

    /// A `keyDown` for the Delete key, as AppKit delivers it to `NSMenu.performKeyEquivalent`.
    private func deleteKeyEvent() throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "\u{7F}",
                charactersIgnoringModifiers: "\u{7F}",
                isARepeat: false,
                keyCode: 51
            )
        )
    }

    @MainActor
    func testBareDeleteMenuEquivalentSwallowsTheKeyBeforeAnyTextField() throws {
        let menu = NSMenu()
        let item = NSMenuItem(title: "Delete Selection…", action: #selector(NSMenu.cancelTracking), keyEquivalent: "\u{7F}")
        item.keyEquivalentModifierMask = []
        item.target = menu
        menu.addItem(item)

        // This is exactly the call `NSApplication.sendEvent(_:)` makes on the main menu *before*
        // the key event reaches the first responder. `true` means a text field never sees it.
        XCTAssertTrue(
            menu.performKeyEquivalent(with: try deleteKeyEvent()),
            "a bare ⌫ menu key equivalent must be assumed to pre-empt text editing"
        )
    }

    /// The fix: `.deleteSelection` is not menu-bound, so the Collection menu draws the hint but
    /// installs no key equivalent — the binding lives on the results views, which only see the
    /// key when they, not a text field, are first responder.
    func testDeleteSelectionIsNotMenuBound() throws {
        let delete = try XCTUnwrap(Shortcuts.shortcut(for: .deleteSelection))
        XCTAssertEqual(delete.display, "⌫")
        XCTAssertFalse(
            delete.menuBound,
            "a bare ⌫ menu key equivalent fires while the caret is in a text field"
        )
    }

    /// No menu-bound binding may be modifier-free: AppKit matches those ahead of the responder
    /// chain, so they would hijack ordinary typing.
    func testNoMenuBoundShortcutIsModifierFree() {
        for shortcut in Shortcuts.all where shortcut.menuBound {
            XCTAssertFalse(
                shortcut.modifiers.isEmpty,
                "\(shortcut.command.rawValue) is menu-bound with no modifier — it would swallow typing"
            )
        }
    }

    // MARK: - KEY table coverage

    /// Every binding PRD §KEY lists, spelled the way the PRD spells it.
    private static let keyTable: [(AppCommand, String)] = [
        (.newConnection, "⌘N"),
        (.connectionManager, "⌘⇧O"),
        (.findInResults, "⌘F"),
        (.filterSidebar, "⌘⇧F"),
        (.commandPalette, "⌘K"),
        (.settings, "⌘,"),
        (.runQuery, "⌘↩"),
        (.viewTable, "⌘1"),
        (.viewJSON, "⌘2"),
        (.viewTree, "⌘3"),
        (.insertDocument, "⌘I"),
        (.editSelection, "⌘E"),
        (.copyDocument, "⌘⌥C"),
        (.queryHistory, "⌘Y"),
        (.newTab, "⌘T"),
        (.closeTab, "⌘W"),
        (.nextTab, "⌘⇧]"),
        (.previousTab, "⌘⇧["),
        (.save, "⌘S"),
        (.newCollection, "⌘⇧N"),
        (.refresh, "⌘R"),
        (.deleteSelection, "⌫"),
        (.cancel, "Esc"),
        (.toggleSidebar, "⌘0"),
    ]

    func testKeyTableIsRegisteredExactly() {
        for (command, hint) in Self.keyTable {
            XCTAssertEqual(Shortcuts.display(for: command), hint, command.rawValue)
        }
        XCTAssertTrue(Shortcuts.collisions.isEmpty, "\(Shortcuts.collisions)")
    }

    /// Every command a context menu offers a shortcut hint for must actually have one registered,
    /// or the hint would be a lie.
    func testMenuHintCommandsAllResolve() {
        for command in [AppCommand.editSelection, .deleteSelection, .copyDocument, .queryHistory, .save] {
            XCTAssertNotNil(Shortcuts.display(for: command), command.rawValue)
        }
    }
}
