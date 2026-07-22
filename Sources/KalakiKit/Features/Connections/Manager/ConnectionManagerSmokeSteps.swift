import AppKit
import Foundation

/// Smoke coverage: the connection manager is installed in the booted app, the model it builds
/// reads the app's real profile store, and the window really rasterises.
///
/// Run: `KALAKI_SMOKE=1 swift run Kalaki`
enum ConnectionManagerSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "connection-manager/module-installed") {
                // Idempotent; this is the app's own installation hook, so the step checks the
                // wiring the running app uses rather than a private shortcut.
                KalakiModules.installAll()
                try expect(
                    AppSceneContent.connections != nil,
                    "the connections window has no registered content"
                )
            },

            SmokeStep(name: "connection-manager/reads-the-live-profile-store") {
                let model = ConnectionManagerModel()
                let rails = model.railItems.map(\.title)
                try expect(
                    rails.starts(with: ["All", "Favorites"]),
                    "rail is missing its fixed scopes: \(rails)"
                )
                try expectEqual(
                    model.visibleProfiles.count, model.store.profiles.count,
                    "the All scope must show every profile"
                )
                try expectEqual(
                    model.count(for: .all), model.store.profiles.count,
                    "All count must match the store"
                )
            },

            SmokeStep(name: "connection-manager/window-renders") {
                let data = try SnapshotRunner.renderPNG(smokeRenderCase)
                let pixels = try SnapshotRunner.inspect(imageData: data)
                try expect(!pixels.isBlank, "the manager window rendered blank")
                try expect(
                    pixels.distinctColors > 16,
                    "the manager window rendered only \(pixels.distinctColors) colours"
                )
            },
        ]
    }

    /// A single render of the loaded window, used by the smoke step above.
    private static let smokeRenderCase = SnapshotCase(
        name: "connection-manager-smoke",
        size: CGSize(width: Theme.connectionsWidth, height: Theme.connectionsHeight)
    ) {
        ConnectionManagerSnapshotFixtures.window(.loaded)
    }
}
