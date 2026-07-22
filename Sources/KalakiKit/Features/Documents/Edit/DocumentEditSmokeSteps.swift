import AppKit
import Foundation
import MongoKitten
import SwiftUI

/// Smoke coverage for document editing inside the *booted* app (`KALAKI_SMOKE=1 swift run Kalaki`).
///
/// The self-tests prove the behaviour; these steps prove the two things only a running process can
/// confirm: that ``DocumentCRUDModule/install()`` really claimed the Documents tab, the ⌘I command
/// and the palette rows **in this process**, and that a full write→verify→delete round trip works
/// through the same view models the window uses.
///
/// Registration: the integrator adds `+ DocumentEditSmokeSteps.cases` to `Registry.smokeSteps`.
///
/// Everything written here goes to `kalaki_test_t17`, which the second step drops on its way out.
enum DocumentEditSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "document-crud/module-claims-the-documents-tab") {
                // Idempotent, and the same call the integrator wires into `KalakiModules`.
                DocumentCRUDModule.install()

                try expect(
                    DocumentActionsRegistry.isInstalled,
                    "no DocumentActions provider, so every Edit/Clone/Delete menu item would be dead"
                )
                try expect(
                    TabContentRegistry.isRegistered(.documents),
                    "the Documents tab kind has no content view in this process"
                )
                try expect(
                    DocumentBulkIntegration.isAvailable,
                    "the Update Many…/Delete Many… hooks other modules call are still nil"
                )
                try expect(
                    Shortcuts.shortcut(for: .insertDocument) != nil,
                    "⌘I has no shortcut, so the insert affordance would advertise a key that does nothing"
                )
                for id in ["crud.insert", "crud.update-many", "crud.delete-many"] {
                    try expect(PaletteCommandRegistry.contains(id: id), "palette command \(id) is missing")
                }
            },

            SmokeStep(name: "document-crud/round-trips-a-document-against-the-live-server") {
                let harness = try await DocumentEditSelfTests.makeHarness(seed: [])

                // Insert through the real sheet model.
                let insert = DocumentInsertModel(mutations: harness.mutations)
                insert.draft.text = """
                {
                  sku: "MG-SMOKE",
                  qty: 2,
                  total: NumberDecimal("12.75")
                }
                """
                try expect(insert.canInsert, "the insert sheet refused a valid document: \(insert.insertHelp)")
                try expect(await insert.insert(), "the insert failed: \(harness.toastText)")

                let stored = try expectUnwrap(
                    try await harness.serverDocuments(["sku": "MG-SMOKE"]).first,
                    "the document the booted app just wrote"
                )
                try expectEqual(
                    BSONBridge.decimal128(stored["total"] ?? Null())?.description ?? "",
                    "12.75",
                    "the decimal round trip"
                )

                // Edit it, then delete it, so the smoke run leaves nothing behind.
                let edit = DocumentEditModel(document: stored, mutations: harness.mutations)
                edit.draft.text = edit.draft.text.replacingOccurrences(of: "\"MG-SMOKE\"", with: "\"MG-SMOKE-2\"")
                try expectEqual(await edit.save(), .saved, "the edit failed: \(harness.toastText)")
                try expectEqual(
                    try await harness.serverCount(["sku": "MG-SMOKE-2"]),
                    1,
                    "the edit did not land on the server"
                )

                let answering = DocumentEditSelfTests.answer(harness.confirms, with: .confirm)
                let deleted = await harness.mutations.deleteDocuments([edit.loadedDocument])
                answering.cancel()
                try expectEqual(deleted, 1, "the confirmed delete did not remove the document")
                try expectEqual(try await harness.serverCount(), 0, "the collection is empty again")

                await harness.tearDown()
                try await dropScratchDatabase()
            },
        ]
    }

    /// Removes `kalaki_test_t17` so a smoke run leaves the server exactly as it found it.
    private static func dropScratchDatabase() async throws {
        var profile = ConnectionProfile(
            name: "t17-smoke-teardown",
            environment: .dev,
            uriString: DevServers.standalone(database: DocumentEditSelfTests.scratchDatabase)
        )
        profile.advanced.connectTimeoutMS = 8_000
        let session = MongoSession(profile: profile, secret: nil)
        try await session.dropDatabase(name: DocumentEditSelfTests.scratchDatabase)
        await session.disconnect()
    }
}
