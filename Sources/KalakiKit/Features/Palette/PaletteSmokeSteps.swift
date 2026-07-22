import AppKit
import Foundation

/// Smoke coverage for the palette inside the *booted* app (`KALAKI_SMOKE=1 swift run Kalaki`):
/// the module installs, ⌘K has a real handler, and the overlay really opens over the key window.
///
/// Register with `+ PaletteSmokeSteps.cases` in `Support/Registry.swift`.
enum PaletteSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "palette/module-installed") {
                KalakiModules.installAll()
                PaletteModule.install()

                try expect(
                    AppSceneContent.workspace != nil,
                    "the workspace scene root is missing — PaletteModule.install() never ran"
                )
                try expect(
                    AppActions.shared.canPerform(.commandPalette),
                    "⌘K has no handler; the Go ▸ Command Palette menu item would be dead"
                )
                try expect(
                    PaletteCommandRegistry.contains(id: "app.settings"),
                    "the shipped command set is not registered"
                )
            },

            SmokeStep(name: "palette/opens-over-the-key-window") {
                KalakiModules.installAll()
                PaletteModule.install()

                let presenter = PalettePresenter.shared
                try await waitForHost(presenter)

                try expect(!presenter.isOpen, "the palette starts closed")
                AppActions.shared.perform(.commandPalette)
                try expect(presenter.isOpen, "⌘K did not open the palette")

                let hostID = try expectUnwrap(presenter.activeHost, "active host")
                let model = try expectUnwrap(presenter.model(for: hostID), "host model")
                try expect(
                    model.lastOpenMS < 100,
                    "opening took \(String(format: "%.2f", model.lastOpenMS)) ms; the budget is 100 ms"
                )
                try expect(
                    !model.groups.isEmpty,
                    "the palette opened with nothing in it — commands should always be listed"
                )

                // Esc closes.
                model.handleKey(keyCode: 53, modifiers: 0)
                try expect(!presenter.isOpen, "Esc did not dismiss the palette")
            },
        ]
    }

    /// The host registers during the first layout pass of a window, which the shell's own smoke
    /// steps have already triggered — but not necessarily flushed.
    @MainActor
    private static func waitForHost(_ presenter: PalettePresenter, seconds: Double = 20) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if presenter.hasHost { return }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        throw SelfTestFailure("no window registered a palette host within \(Int(seconds)) s")
    }
}
