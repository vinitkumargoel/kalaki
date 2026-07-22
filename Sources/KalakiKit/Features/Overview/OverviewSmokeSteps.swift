import Foundation

/// Boot-time checks for the database-overview module.
///
///     KALAKI_SMOKE=1 swift run Kalaki
///
/// Registration: the integrator adds `+ OverviewSmokeSteps.cases` to `Registry.smokeSteps`.
enum OverviewSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "overview-tab-content-registered") {
                OverviewModule.install()
                try expect(
                    TabContentRegistry.isRegistered(.overview),
                    "the overview module must fill TabKind.overview, or a database click opens nothing"
                )
                try expect(
                    TabKind.overview.isOfferable,
                    "CTX-2 “Open Overview” must be offerable once the module is installed"
                )
            },

            SmokeStep(name: "overview-new-collection-shortcut-is-real") {
                let shortcut = try expectUnwrap(
                    Shortcuts.display(for: .newCollection),
                    "⌘⇧N must be a registered shortcut, or the header hint would be a lie"
                )
                try expectEqual(shortcut, "⌘⇧N", "DBOV-1 New Collection shortcut")
            },
        ]
    }
}
