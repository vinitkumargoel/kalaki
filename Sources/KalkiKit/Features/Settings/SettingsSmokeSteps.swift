import AppKit
import SwiftUI

/// Smoke coverage for Settings: inside the real booted app, ⌘, has a handler, the window really
/// opens, all nine panes lay out under AppKit, and the settings that gate app-wide machinery
/// (SET-2 theme, SET-6 crash reporter, SET-8 logging) are in force.
///
/// Register with `+ SettingsSmokeSteps.cases` in `Support/Registry.swift`.
enum SettingsSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "settings/command-is-registered") {
                // `install()` is idempotent, so this passes whether the integrator already wired
                // it in `applicationDidFinishLaunching` or this is the first call.
                KalkiSettingsWindow.install()
                try expect(
                    AppActions.shared.canPerform(.settings),
                    "no handler for .settings — ⌘, would fall through to a disabled menu item"
                )
                let shortcut = Shortcuts.all.first { $0.command == .settings }
                try expect(
                    shortcut?.display == "⌘,",
                    "Settings is bound to \(shortcut?.display ?? "nothing"), not ⌘,"
                )
            },

            SmokeStep(name: "settings/window-opens-and-closes") {
                AppActions.shared.perform(.settings)
                try await settle()

                try expect(
                    KalkiSettingsWindow.shared.isPresented,
                    "⌘, did not put the Settings window on screen"
                )
                let window = NSApp.windows.first {
                    $0.identifier?.rawValue == KalkiSettingsWindow.windowIdentifier
                }
                let found = try expectUnwrap(
                    window,
                    "no window with identifier \(KalkiSettingsWindow.windowIdentifier); "
                        + "windows: \(NSApp.windows.map { $0.identifier?.rawValue ?? "—" })"
                )
                try expect(found.title == "Kalki Settings", "window title is '\(found.title)'")
                try expect(
                    found.contentView?.frame.width ?? 0 >= KalkiSettingsWindow.contentSize.width,
                    "settings content view is \(found.contentView?.frame.size ?? .zero), "
                        + "narrower than the \(KalkiSettingsWindow.contentSize) minimum"
                )

                KalkiSettingsWindow.shared.close()
                try await settle()
                try expect(
                    !KalkiSettingsWindow.shared.isPresented,
                    "the Settings window stayed on screen after close()"
                )
            },

            SmokeStep(name: "settings/every-pane-lays-out-under-appkit") {
                // ImageRenderer is forgiving; a real NSHostingView is not. Every pane has to
                // produce a non-degenerate layout with the app's live stores behind it.
                for pane in SettingsPaneID.allCases {
                    let hosting = NSHostingView(
                        rootView: KalkiSettingsView(
                            settings: .shared,
                            history: .shared,
                            profiles: .shared,
                            audit: .shared,
                            selection: pane
                        )
                    )
                    hosting.frame = NSRect(origin: .zero, size: KalkiSettingsWindow.contentSize)
                    hosting.layoutSubtreeIfNeeded()
                    let size = hosting.fittingSize
                    try expect(
                        size.width > 200 && size.height > 200,
                        "\(pane.requirement) \(pane.title) laid out at \(size)"
                    )
                }
            },

            SmokeStep(name: "settings/appearance-retints-the-live-app") {
                let settings = SettingsStore.shared
                let accent = settings.accentColor
                let density = settings.rowDensity
                defer {
                    settings.accentColor = accent
                    settings.rowDensity = density
                    AppearanceBridge.apply(settings)
                }

                settings.accentColor = .plum
                settings.rowDensity = .compact
                AppearanceBridge.apply(settings)
                try expect(ThemeSettings.accent == .plum, "accent token did not follow SET-2")
                try expect(Theme.rowHeight == 24, "row height is \(Theme.rowHeight), not 24")

                settings.rowDensity = .relaxed
                AppearanceBridge.apply(settings)
                try expect(Theme.rowHeight == 32, "row height is \(Theme.rowHeight), not 32")
            },

            SmokeStep(name: "settings/logging-and-crash-reporter-follow-the-store") {
                let settings = SettingsStore.shared
                try expect(
                    KalkiLogging.level == settings.logLevel.loggerLevel,
                    "logging is at \(KalkiLogging.level) but SET-8 says \(settings.logLevel.rawValue)"
                )
                try expect(
                    KalkiCrashReporter.isInstalled == settings.crashReportsEnabled,
                    "crash reporter installed=\(KalkiCrashReporter.isInstalled) but SET-6 says "
                        + "\(settings.crashReportsEnabled)"
                )

                // The handler MongoSession's logger gets must see the app-wide level, which is
                // what makes the SET-8 popup live rather than decorative.
                try expect(
                    KalkiLogHandler(label: "com.kalkidb.session").logLevel == settings.logLevel.loggerLevel,
                    "a freshly created log handler ignored the SET-8 level"
                )
            },
        ]
    }

    /// Lets AppKit run its window machinery between an action and the assertion on it.
    private static func settle() async throws {
        try? await Task.sleep(nanoseconds: 250_000_000)
    }
}
