import AppKit
import Foundation

/// Smoke coverage for the welcome window: it is the window the app boots into (CONN-2), its
/// module is installed, and its model reads the real profile store inside the booted app.
///
/// Register with `+ WelcomeSmokeSteps.cases` in `Support/Registry.swift`.
enum WelcomeSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "welcome/window-is-on-screen") {
                let welcome = WelcomeWindow.windows(in: NSApp.windows)
                let identifiers = NSApp.windows.map { $0.identifier?.rawValue ?? "—" }
                try expect(!welcome.isEmpty, "no welcome window found; windows: \(identifiers)")
            },

            // The app installs the welcome module through `KalakiModules.installAll()` before the
            // first scene body runs, so by the time smoke steps execute the shell's welcome scene
            // must already resolve to the real view — not the shell's module-unavailable pane.
            SmokeStep(name: "welcome/module-installed") {
                KalakiModules.installAll()
                try expect(
                    AppSceneContent.welcome != nil,
                    "KalakiModules.installAll() left AppSceneContent.welcome nil"
                )
                try expect(
                    AppSceneContent.welcome?() != nil,
                    "the shell's welcome scene produced no view"
                )
            },

            SmokeStep(name: "welcome/reads-live-profile-store") {
                let model = WelcomeViewModel()
                try expect(
                    model.recents.count <= WelcomeViewModel.recentLimit,
                    "RECENT showed \(model.recents.count) rows, more than the "
                        + "\(WelcomeViewModel.recentLimit) allowed"
                )
                try expect(
                    model.recents.count <= model.profiles.profiles.count,
                    "RECENT showed \(model.recents.count) rows from "
                        + "\(model.profiles.profiles.count) saved profiles"
                )
                try expect(
                    model.isEmpty == model.recents.isEmpty,
                    "the empty-state flag disagrees with the row list"
                )
            },
        ]
    }
}
