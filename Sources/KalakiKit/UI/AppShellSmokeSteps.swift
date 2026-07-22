import AppKit
import Foundation

/// Smoke coverage for the booted app shell (`KALAKI_SMOKE=1 swift run Kalaki`).
///
/// Register with `+ AppShellSmokeSteps.cases` in `Support/Registry.swift`.
enum AppShellSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "shell/welcome-window-visible") {
                try await waitUntil("the welcome window is on screen") {
                    NSApp.windows.contains { window in
                        window.isVisible
                            && window.identifier?.rawValue.hasPrefix(KalakiWindow.welcome.rawValue) == true
                    }
                }
            },

            SmokeStep(name: "shell/only-welcome-survives-launch") {
                // Launch cleanup runs one turn after didFinishLaunching; give it a beat.
                try await waitUntil("no non-welcome Kalaki window is left open") {
                    !NSApp.windows.contains { window in
                        window.isVisible
                            && LaunchWindowPolicy.shouldCloseAtLaunch(
                                identifier: window.identifier?.rawValue
                            )
                    }
                }
            },

            SmokeStep(name: "shell/dock-icon-installed") {
                try expect(
                    NSApp.activationPolicy() == .regular,
                    "activation policy is \(NSApp.activationPolicy().rawValue), expected .regular"
                )
                let icon = try expectUnwrap(NSApp.applicationIconImage, "application icon")
                try expect(icon.size.width >= 128, "icon is only \(icon.size.width) pt wide")
            },

            SmokeStep(name: "shell/menu-bar-is-installed") {
                let menu = try expectUnwrap(NSApp.mainMenu, "main menu")
                let titles = menu.items.map(\.title)
                for expected in ["File", "Edit", "View", "Go", "Collection", "Window", "Help"] {
                    try expect(titles.contains(expected), "menu '\(expected)' missing from \(titles)")
                }
                try expectEqual(Set(titles).count, titles.count, "duplicate top-level menus: \(titles)")
            },

            SmokeStep(name: "shell/menu-shortcuts-do-not-collide") {
                let menu = try expectUnwrap(NSApp.mainMenu, "main menu")
                let bindings = MenuAudit.keyEquivalents(in: menu)
                let duplicates = MenuAudit.duplicates(in: bindings)
                try expect(
                    duplicates.isEmpty,
                    "menu items share key equivalents: "
                        + duplicates.map { "\($0.key) → \($0.value.joined(separator: " / "))" }.sorted()
                            .joined(separator: ", ")
                )
            },

            SmokeStep(name: "shell/menu-registers-every-key-table-binding") {
                let menu = try expectUnwrap(NSApp.mainMenu, "main menu")
                let bindings = Set(MenuAudit.keyEquivalents(in: menu).map(\.binding))
                for shortcut in Shortcuts.all where shortcut.menuBound {
                    let key = MenuAudit.bindingKey(
                        character: String(shortcut.character),
                        modifiers: shortcut.appKitModifiers
                    )
                    try expect(
                        bindings.contains(key),
                        "\(shortcut.command.rawValue) (\(shortcut.display)) is not bound in the menu bar; "
                            + "menu holds \(bindings.sorted().joined(separator: " "))"
                    )
                }
            },

            SmokeStep(name: "shell/toast-host-is-live") {
                ToastCenter.shared.dismissAll()
                ToastCenter.shared.success("Smoke check")
                try expectEqual(ToastCenter.shared.toasts.count, 1, "queued toasts")
                ToastCenter.shared.dismissAll()
                try expectEqual(ToastCenter.shared.toasts.count, 0, "toasts after dismissAll")
            },
        ]
    }

    /// Polls `condition` until it holds or the deadline passes.
    @MainActor
    private static func waitUntil(
        _ what: String,
        timeout: TimeInterval = 10,
        _ condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { throw SelfTestFailure("timed out waiting until \(what)") }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }
}

/// Menu-bar inspection helpers, factored out so the unit tests can drive them on a synthetic
/// `NSMenu` without booting the app.
enum MenuAudit {

    struct Binding {
        let title: String
        let binding: String
    }

    /// Canonical key for "this modifier combination plus this character".
    ///
    /// AppKit lets an uppercase key equivalent stand in for an explicit Shift, so both spellings
    /// normalise to the same string before comparison.
    static func bindingKey(character: String, modifiers: NSEvent.ModifierFlags) -> String {
        var flags = modifiers.intersection([.command, .shift, .option, .control])
        if let first = character.first, first.isUppercase {
            flags.insert(.shift)
        }
        return "\(flags.rawValue)-\(character.lowercased())"
    }

    /// Every key-equivalent-carrying item in the menu tree, depth first.
    static func keyEquivalents(in menu: NSMenu) -> [Binding] {
        var found: [Binding] = []
        for item in menu.items {
            if !item.keyEquivalent.isEmpty {
                found.append(
                    Binding(
                        title: item.title,
                        binding: bindingKey(
                            character: item.keyEquivalent,
                            modifiers: item.keyEquivalentModifierMask
                        )
                    )
                )
            }
            if let submenu = item.submenu {
                found.append(contentsOf: keyEquivalents(in: submenu))
            }
        }
        return found
    }

    /// Bindings claimed by more than one menu item, mapped to the item titles that claim them.
    static func duplicates(in bindings: [Binding]) -> [String: [String]] {
        var buckets: [String: [String]] = [:]
        for binding in bindings {
            buckets[binding.binding, default: []].append(binding.title)
        }
        return buckets.filter { $0.value.count > 1 }
    }
}
