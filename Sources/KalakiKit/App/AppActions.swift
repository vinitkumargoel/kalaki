import AppKit
import SwiftUI

/// The registry every menu item, shortcut and palette entry dispatches through.
///
/// The menu bar is declared once, in `MenuCommands`, and never has to change again: a feature
/// attaches a handler with `.appAction(.insertDocument) { … }` on the view that owns the
/// context, and the matching menu item lights up. When nothing is registered the item renders
/// **disabled rather than missing** (task wire-up checklist) and its key equivalent falls
/// through to the responder chain — which is what keeps a bare `⌫` binding safe inside text
/// fields.
///
/// ## Ownership
///
/// Several live views can claim the same command at once: every materialised workspace tab stays
/// in the view hierarchy (background tabs render at opacity 0), and the connection manager window
/// claims `⌘F` while a JSON results view claims it too. Handlers are therefore kept as a **stack
/// keyed by owner**, not a single slot:
///
/// * `perform` runs the most recently registered handler;
/// * a view leaving the hierarchy removes only *its own* entry, so it can never silently
///   deregister a sibling's still-live binding.
///
/// Combined with ``EnvironmentValues/appActionScopeActive`` — which the tab host sets to `false`
/// for every inactive tab — this is what makes `⌘↩`, `⌘E` and `⌫` act on the tab the user is
/// actually looking at.
@MainActor
final class AppActions: ObservableObject {

    static let shared = AppActions()

    /// Identifies one claimant of a command. Views use a per-instance token; the shell uses
    /// ``AppActions/shellOwner``.
    typealias Owner = UUID

    /// The app shell's own registrations (About, window opening, the ⌘W fallback).
    ///
    /// `nonisolated` because it is a default argument of the registration methods, and default
    /// arguments are evaluated in the *caller's* isolation.
    nonisolated static let shellOwner = Owner()

    /// Registered commands, newest registration wins. Published so menus re-evaluate their
    /// enabled state the instant focus changes.
    @Published private(set) var enabledCommands: Set<AppCommand> = []

    private struct Claim {
        let owner: Owner
        let run: () -> Void
    }

    /// Per command, oldest claimant first. The last element is the one that runs.
    private var claims: [AppCommand: [Claim]] = [:]

    init() {}

    // MARK: - Registration

    /// Registers (or replaces) `owner`'s handler for `command` and puts it on top of the stack.
    func register(_ command: AppCommand, owner: Owner = AppActions.shellOwner, _ run: @escaping () -> Void) {
        var stack = claims[command] ?? []
        stack.removeAll { $0.owner == owner }
        stack.append(Claim(owner: owner, run: run))
        claims[command] = stack
        enabledCommands.insert(command)
    }

    /// Removes `owner`'s claim on `command`. The item only goes back to disabled once no other
    /// live view still claims it.
    func unregister(_ command: AppCommand, owner: Owner = AppActions.shellOwner) {
        guard var stack = claims[command] else { return }
        stack.removeAll { $0.owner == owner }
        if stack.isEmpty {
            claims[command] = nil
            enabledCommands.remove(command)
        } else {
            claims[command] = stack
        }
    }

    /// Registers when `enabled`, unregisters when not — the shape view modifiers need.
    func set(
        _ command: AppCommand,
        enabled: Bool,
        owner: Owner = AppActions.shellOwner,
        run: @escaping () -> Void
    ) {
        if enabled { register(command, owner: owner, run) } else { unregister(command, owner: owner) }
    }

    // MARK: - Dispatch

    func canPerform(_ command: AppCommand) -> Bool { claims[command]?.isEmpty == false }

    /// Runs the topmost handler if there is one. Silent no-op otherwise — the control that would
    /// have invoked it is disabled, so this can only be reached by a stale key event.
    ///
    /// One exception, and it is a safety one (STATE-4): `⌫ Delete Selection…` is bound without a
    /// command modifier, and AppKit matches a menu item's key equivalent before the first
    /// responder sees the key. Without this guard, pressing Backspace while editing the query
    /// filter — with rows still selected in the results table — raises a *delete documents*
    /// confirmation instead of erasing a character. Whenever the key window is editing text, the
    /// keystroke is handed back to that text instead.
    func perform(_ command: AppCommand) {
        if Self.deferrableToTextEditing(command), Self.giveKeystrokeBackToTextEditing() { return }
        claims[command]?.last?.run()
    }

    /// A command whose key equivalent carries no command modifier, so it collides with typing.
    static func deferrableToTextEditing(_ command: AppCommand) -> Bool {
        guard let shortcut = Shortcuts.shortcut(for: command), shortcut.menuBound else { return false }
        return !shortcut.modifiers.contains(.command)
    }

    /// Sends the pending delete back to the text being edited. Returns `true` when the key window
    /// was editing text, meaning the command must not run.
    private static func giveKeystrokeBackToTextEditing() -> Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        guard let text = responder as? NSText, text.isEditable else { return false }
        text.deleteBackward(nil)
        return true
    }

    /// Test/self-test introspection: how many live views currently claim `command`.
    func claimCount(_ command: AppCommand) -> Int { claims[command]?.count ?? 0 }

    /// Drops every registration. Test isolation only.
    func reset() {
        claims.removeAll()
        enabledCommands.removeAll()
    }

    // MARK: - Shell defaults

    /// Handlers the app shell itself owns and can always satisfy: window opening, the About
    /// panel, the component gallery, and the ⌘W / ⌘⇧W window fallbacks.
    ///
    /// Called from every window root (`kalakiWindowChrome`) because `openWindow` is only
    /// reachable from a view. Re-registration is idempotent.
    func registerShellDefaults(openWindow: OpenWindowAction) {
        register(.about) {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.orderFrontStandardAboutPanel(nil)
        }
        register(.componentGallery) { openWindow(id: KalakiWindow.componentGallery.rawValue) }
        // Help ▸ Keyboard Shortcuts must show the KEY table (SET-7), not the component gallery.
        // The settings module claims it at install time with the real pane; this fallback only
        // runs in a shell that was built without Settings, and it still lands somewhere the
        // shortcut list is rendered rather than pretending to be the reference.
        if !canPerform(.shortcutReference) {
            register(.shortcutReference) { openWindow(id: KalakiWindow.componentGallery.rawValue) }
        }
        register(.openWelcome) { openWindow(id: KalakiWindow.welcome.rawValue) }
        register(.connectionManager) { openWindow(id: KalakiWindow.connections.rawValue) }
        register(.newWindow) { openWindow(id: KalakiWindow.workspace.rawValue) }
        register(.closeWindow) { NSApp.keyWindow?.performClose(nil) }

        // ⌘W closes the focused tab when a tab context is live (the workspace window registers
        // `closeTab` under its own owner, which sits above this one on the stack); with no tab
        // context it closes the window, which is what macOS users expect.
        register(.closeTab) { NSApp.keyWindow?.performClose(nil) }
    }
}

// MARK: - Scope

private struct AppActionScopeActiveKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// `false` inside a subtree that is on screen but not the user's current context — a
    /// background workspace tab, which stays materialised so its state survives.
    ///
    /// `.appAction(_:)` handlers in an inactive scope deregister themselves, so a menu item or a
    /// key equivalent can never fire against a tab the user cannot see.
    var appActionScopeActive: Bool {
        get { self[AppActionScopeActiveKey.self] }
        set { self[AppActionScopeActiveKey.self] = newValue }
    }
}

// MARK: - View attachment

/// Attaches a handler for the lifetime of the view, so menu enablement follows the UI that can
/// actually service the command.
private struct AppActionModifier: ViewModifier {
    @ObservedObject private var actions = AppActions.shared
    @Environment(\.appActionScopeActive) private var scopeActive

    /// `.inactive` in every window that is not the key window (and in all of them while the app
    /// itself is in the background).
    ///
    /// Claims are app-wide, so without this a second workspace window — or the connection
    /// manager sitting open behind the workspace — keeps its claim on ⌘F, ⌘↩ or ⌘E and steals
    /// the key from the window the user is actually looking at (SHELL-4).
    @Environment(\.controlActiveState) private var windowActive

    /// Stable per-view-instance identity, so this view's claim can be lifted without disturbing
    /// another view's claim on the same command.
    @State private var owner = AppActions.Owner()

    let command: AppCommand
    let enabled: Bool
    let run: () -> Void

    private var effective: Bool { enabled && scopeActive && windowActive != .inactive }

    func body(content: Content) -> some View {
        content
            .onAppear { actions.set(command, enabled: effective, owner: owner, run: run) }
            .onDisappear { actions.unregister(command, owner: owner) }
            .onChange(of: effective) {
                actions.set(command, enabled: effective, owner: owner, run: run)
            }
    }
}

extension View {
    /// Registers `perform` as the app-wide handler for `command` while this view exists.
    ///
    /// ```swift
    /// documentsTable
    ///     .appAction(.insertDocument) { viewModel.beginInsert() }
    ///     .appAction(.deleteSelection, enabled: !selection.isEmpty) { viewModel.confirmDelete() }
    /// ```
    func appAction(
        _ command: AppCommand,
        enabled: Bool = true,
        perform: @escaping () -> Void
    ) -> some View {
        modifier(AppActionModifier(command: command, enabled: enabled, run: perform))
    }

    /// Binds the key equivalent the ``Shortcuts`` registry holds for `command` to this control.
    ///
    /// For controls that live in a sheet or a popover, where the menu bar's copy of the binding
    /// would dispatch to whatever surface is behind them. Reading the registry rather than
    /// hard-coding `"s"` is what keeps the rendered `KeyHint` and the live binding identical.
    @ViewBuilder
    func registeredShortcut(_ command: AppCommand) -> some View {
        if let shortcut = Shortcuts.shortcut(for: command), shortcut.menuBound {
            self.keyboardShortcut(shortcut.keyEquivalent, modifiers: shortcut.modifiers)
        } else {
            self
        }
    }
}
