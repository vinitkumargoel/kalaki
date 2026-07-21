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
@MainActor
final class AppActions: ObservableObject {

    static let shared = AppActions()

    /// Registered handlers, newest registration wins. Published so menus re-evaluate their
    /// enabled state the instant focus changes.
    @Published private(set) var enabledCommands: Set<AppCommand> = []

    private var handlers: [AppCommand: () -> Void] = [:]

    init() {}

    // MARK: - Registration

    /// Registers (or replaces) the handler for `command`.
    func register(_ command: AppCommand, _ run: @escaping () -> Void) {
        handlers[command] = run
        enabledCommands.insert(command)
    }

    /// Removes the handler for `command`; the menu item goes back to disabled.
    func unregister(_ command: AppCommand) {
        handlers[command] = nil
        enabledCommands.remove(command)
    }

    /// Registers when `enabled`, unregisters when not — the shape view modifiers need.
    func set(_ command: AppCommand, enabled: Bool, run: @escaping () -> Void) {
        if enabled { register(command, run) } else { unregister(command) }
    }

    // MARK: - Dispatch

    func canPerform(_ command: AppCommand) -> Bool { handlers[command] != nil }

    /// Runs the handler if there is one. Silent no-op otherwise — the control that would have
    /// invoked it is disabled, so this can only be reached by a stale key event.
    func perform(_ command: AppCommand) {
        handlers[command]?()
    }

    // MARK: - Shell defaults

    /// Handlers the app shell itself owns and can always satisfy: window opening, the About
    /// panel, the component gallery, and the ⌘W / ⌘⇧W window fallbacks.
    ///
    /// Called from every window root (`mangoWindowChrome`) because `openWindow` is only
    /// reachable from a view. Re-registration is idempotent.
    func registerShellDefaults(openWindow: OpenWindowAction) {
        register(.about) {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.orderFrontStandardAboutPanel(nil)
        }
        register(.componentGallery) { openWindow(id: MangoWindow.componentGallery.rawValue) }
        register(.shortcutReference) { openWindow(id: MangoWindow.componentGallery.rawValue) }
        register(.openWelcome) { openWindow(id: MangoWindow.welcome.rawValue) }
        register(.connectionManager) { openWindow(id: MangoWindow.connections.rawValue) }
        register(.newWindow) { openWindow(id: MangoWindow.workspace.rawValue) }
        register(.closeWindow) { NSApp.keyWindow?.performClose(nil) }

        // ⌘W closes the focused tab when a tab context is live (T13 registers `closeTab`
        // itself); with no tab context it closes the window, which is what macOS users expect.
        if !canPerform(.closeTab) {
            register(.closeTab) { NSApp.keyWindow?.performClose(nil) }
        }
    }
}

// MARK: - View attachment

/// Attaches a handler for the lifetime of the view, so menu enablement follows the UI that can
/// actually service the command.
private struct AppActionModifier: ViewModifier {
    @ObservedObject private var actions = AppActions.shared

    let command: AppCommand
    let enabled: Bool
    let run: () -> Void

    func body(content: Content) -> some View {
        content
            .onAppear { actions.set(command, enabled: enabled, run: run) }
            .onDisappear { actions.unregister(command) }
            .onChange(of: enabled) {
                actions.set(command, enabled: enabled, run: run)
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
}
