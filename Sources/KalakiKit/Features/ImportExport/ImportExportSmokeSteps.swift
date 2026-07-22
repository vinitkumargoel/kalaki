import AppKit
import Foundation
import SwiftUI

/// Smoke coverage for import / export inside the *booted* app (`KALAKI_SMOKE=1 swift run Kalaki`).
///
/// The self-tests prove the streaming behaviour; these steps prove the two things only a running
/// process can confirm: that ``ImportExportModule/install()`` really claimed the sidebar hooks,
/// the toolbar commands and the palette rows **in this process**, and that both sheets render
/// real pixels with AppKit up.
///
/// Registration: the integrator adds `+ ImportExportSmokeSteps.cases` to `Registry.smokeSteps`.
///
/// Nothing here writes to a server, and nothing puts a modal sheet on screen — a smoke run is
/// unattended, so a real `beginSheet` would wedge it.
enum ImportExportSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "import-export/module-claims-its-entry-points") {
                // Idempotent, and the same call the integrator wires into `KalakiModules`.
                ImportExportModule.install()

                try expect(
                    WorkspaceIntegration.exportCollection != nil,
                    "the sidebar's Export… hook is nil, so CTX-3 would be a dead menu item"
                )
                try expect(
                    WorkspaceIntegration.importCollection != nil,
                    "the sidebar's Import… hook is nil, so CTX-3 would be a dead menu item"
                )
                try expect(
                    TabContentRegistry.isRegistered(.documents),
                    "the Documents tab kind has no content view in this process"
                )
                for id in ["importexport.export", "importexport.import"] {
                    try expect(PaletteCommandRegistry.contains(id: id), "palette command \(id) is missing")
                }

                // The KEY table (`Shortcuts.all`) does not bind Export/Import today, so both rows
                // must show no key hint. If the table ever gains one, the hint has to be that key
                // and not a string this feature invented.
                let hints: [(String, AppCommand)] = [
                    ("importexport.export", .exportData),
                    ("importexport.import", .importData),
                ]
                for (id, command) in hints {
                    let row = try expectUnwrap(
                        PaletteCommandRegistry.all.first { $0.id == id },
                        "palette command \(id)"
                    )
                    try expectEqual(
                        row.shortcutHint,
                        Shortcuts.display(for: command),
                        "\(id) advertises a key the KEY table does not define"
                    )
                }
            },

            SmokeStep(name: "import-export/launch-explains-an-unusable-target") {
                // Isolated stores, so a smoke run never touches the user's saved connections.
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("kalaki-t24-smoke-\(UUID().uuidString)", isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: directory) }

                let profiles = ProfilesStore(
                    directory: directory,
                    fileName: "connections.json",
                    purgesKeychainOnRemove: false
                )
                let hub = SessionHub()
                let toasts = ToastCenter()
                toasts.autoDismissSeconds = 3_600

                let unknown = TabTarget(connectionID: UUID(), database: "shop", collection: "orders")
                try expect(
                    ImportExportLaunch.resolve(unknown, hub: hub, profiles: profiles, toasts: toasts) == nil,
                    "a target whose profile no longer exists must not resolve"
                )
                try expect(
                    toasts.toasts.last?.tone == .error,
                    "the user must be told why nothing opened, saw \(toasts.toasts.map(\.message))"
                )
            },

            SmokeStep(name: "import-export/both-sheets-draw-real-pixels") {
                // A booted app has AppKit up, which is what the sheets' text and controls need.
                let checks: [(String, AnyView)] = [
                    ("export", AnyView(ExportSheet(model: ImportExportFixtures.exportConfiguringCSV()) {})),
                    ("import", AnyView(ImportWizardSheet(model: ImportExportFixtures.importSummaryWithErrors()) {})),
                ]

                for (name, view) in checks {
                    let snapshot = SnapshotCase(name: "smoke-import-export-\(name)", size: CGSize(width: 700, height: 520)) {
                        view
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Theme.sheetScrim)
                            .environment(\.documentsStaticRendering, true)
                    }
                    let data = try SnapshotRunner.renderPNG(snapshot)
                    let pixels = try SnapshotRunner.inspect(imageData: data)
                    try expect(!pixels.isBlank, "the \(name) sheet rendered blank in the booted app")
                }
            },

            SmokeStep(name: "import-export/presenter-starts-idle") {
                try expect(
                    !ImportExportPresenter.shared.isPresenting,
                    "no sheet should be up before anything asked for one"
                )
                // Dismissing when nothing is up is a no-op, not a crash.
                ImportExportPresenter.shared.dismiss()
                try expect(
                    !ImportExportPresenter.shared.isPresenting,
                    "dismiss() must leave the presenter idle"
                )
            },
        ]
    }
}
