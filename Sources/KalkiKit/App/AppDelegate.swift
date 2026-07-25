import AppKit
import SwiftUI

/// AppKit half of the app shell.
///
/// A SwiftPM executable has no bundle, so nothing gives us a Dock icon, an activation policy or
/// a menu bar for free — this does. It also performs two small pieces of NSMenu/NSWindow surgery
/// SwiftUI cannot express on macOS 14:
///
/// 1. Only the welcome window survives launch (`LaunchWindowPolicy`); SwiftUI otherwise opens a
///    window for every `Window` scene.
/// 2. AppKit's automatic File ▸ Close is removed, because Kalki binds ⌘W to "close tab, or the
///    window when there is no tab" (PRD KEY) and two items may not share one key equivalent.
final class AppDelegate: NSObject, NSApplicationDelegate {

    /// Guards the one-shot launch cleanup.
    private var didPerformLaunchCleanup = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        AppIcon.install()
        NSApp.activate(ignoringOtherApps: true)

        // SET-2 lives in `SettingsStore` (UI-free) and is read through `Theme`; mirror it now
        // and on every later change, so appearance preferences apply with no restart.
        MainActor.assumeIsolated {
            // Idempotent — `KalkiApp.init` already ran it; this covers any host that builds the
            // delegate without going through the SwiftUI app (AppKit-only smoke, tests).
            KalkiModules.installAll()
            AppearanceBridge.start()
            HistoryStore.shared.applyRetention()
        }

        // The scenes have not been materialised yet when this fires; do the cleanup on the next
        // turn of the run loop, once SwiftUI has created its windows and menus.
        DispatchQueue.main.async { [weak self] in
            self?.performLaunchCleanup()
        }
    }

    /// Closes every live connection before the process goes away.
    ///
    /// This matters more than it looks. A session may own an SSH tunnel child process and one or
    /// more change-stream cursors; without a deliberate teardown the tunnel is only reaped by an
    /// `atexit` hook and the server-side cursors linger until their own timeout. `closeAll()` is
    /// async and main-actor isolated, so blocking here would deadlock — `.terminateLater` is the
    /// AppKit-sanctioned way to keep the run loop turning until the work finishes.
    ///
    /// The timeout is the honest part: quitting must never hang on an unreachable bastion, so a
    /// teardown that has not finished within ``terminationGrace`` loses its veto and the process
    /// exits anyway.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !didBeginTermination else { return .terminateNow }
        didBeginTermination = true

        Task { @MainActor in
            // `withTaskGroup` cannot bound this: it implicitly awaits every remaining child
            // before the closure returns, `cancelAll()` or not, and nothing in `closeAll()`'s own
            // teardown chain (a serial loop, `Task.detached` kill-cursor tasks, MongoKitten's
            // `disconnect()`) ever checks for cancellation. `withDeadline` — the same
            // race-a-continuation primitive `MongoSession` uses to bound a stuck server call — is
            // what actually lets the timeout child win: the loser keeps running as a best-effort
            // reap, but the reply fires the moment the deadline does.
            try? await withDeadline(milliseconds: Int(AppDelegate.terminationGrace * 1_000)) {
                await SessionHub.shared.closeAll()
            }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// How long a quit waits for connections to close before giving up on a clean teardown.
    static let terminationGrace: Double = 3

    /// Guards the one-shot teardown: AppKit can ask twice.
    private var didBeginTermination = false

    /// Re-opening from the Dock with no windows brings the welcome window back (CONN-2).
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows {
            AppDelegate.showWelcomeWindow()
        }
        return true
    }

    // MARK: - Launch cleanup

    private func performLaunchCleanup() {
        guard !didPerformLaunchCleanup else { return }
        didPerformLaunchCleanup = true

        AppDelegate.closeNonLaunchWindows(NSApp.windows)
        if let menu = NSApp.mainMenu {
            AppDelegate.removeDuplicateCloseItem(from: menu)
        }
    }

    /// Closes every window the launch policy does not allow on screen. Static and window-array
    /// driven so it is unit-testable.
    @discardableResult
    static func closeNonLaunchWindows(_ windows: [NSWindow]) -> [String] {
        var closed: [String] = []
        for window in windows
        where LaunchWindowPolicy.shouldCloseAtLaunch(identifier: window.identifier?.rawValue) {
            closed.append(window.identifier?.rawValue ?? "")
            window.close()
        }
        return closed
    }

    /// Removes AppKit's own File ▸ Close (`performClose:` on ⌘W) so Kalki's Close Tab owns the
    /// binding. Returns `true` when an item was removed.
    @discardableResult
    static func removeDuplicateCloseItem(from mainMenu: NSMenu) -> Bool {
        for item in mainMenu.items {
            guard let submenu = item.submenu else { continue }
            guard let index = submenu.items.firstIndex(where: isAppKitCloseItem) else { continue }
            // Only strip it where Kalki supplies a replacement.
            guard submenu.items.contains(where: { $0.title == AppCommand.closeTab.title }) else {
                continue
            }
            submenu.removeItem(at: index)
            return true
        }
        return false
    }

    /// AppKit's stock Close item: `performClose:` bound to ⌘W with no other modifiers.
    static func isAppKitCloseItem(_ item: NSMenuItem) -> Bool {
        item.action == #selector(NSWindow.performClose(_:))
            && item.keyEquivalent == "w"
            && item.keyEquivalentModifierMask == [.command]
    }

    // MARK: - Window helpers

    /// Brings the welcome window forward, creating it if AppKit already released it.
    @MainActor
    static func showWelcomeWindow() {
        let identifier = KalkiWindow.welcome.rawValue
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix(identifier) == true }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            AppActions.shared.perform(.openWelcome)
        }
    }
}
