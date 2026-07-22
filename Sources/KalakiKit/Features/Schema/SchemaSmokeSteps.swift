import Foundation

/// Smoke coverage: the booted app really offers a Schema tab, and a live analysis really runs
/// from inside the GUI process.
///
/// Registration: the integrator adds `+ SchemaSmokeSteps.cases` to `Registry.smokeSteps`.
enum SchemaSmokeSteps {

    static var cases: [SmokeStep] {
        [
            SmokeStep(name: "schema/tab-content-installed") {
                try expect(
                    TabContentRegistry.isRegistered(.schema),
                    "the schema tab has no content view installed"
                )
                try expect(TabKind.schema.isOfferable, "the schema tab is not offered by the sidebar menus")
            },

            SmokeStep(name: "schema/live-analysis-finds-the-type-conflict") {
                let session = MongoSession(
                    target: MongoTarget(
                        name: "schema-smoke",
                        uri: DevServers.standalone,
                        isReadOnly: false,
                        defaultDatabase: "admin",
                        connectTimeoutMS: 8_000,
                        socketTimeoutMS: 30_000,
                        applicationName: "Kalaki smoke",
                        maximumReconnectAttempts: 0
                    )
                )
                try await session.connect()
                defer { Task { await session.disconnect() } }

                let documents = try await session.sampleDocuments(db: "playground", coll: "mixed_types", n: 100)
                let result = try SchemaAnalyzer.analyse(
                    documents: documents,
                    namespace: "playground.mixed_types",
                    requestedSampleSize: 100
                )
                let value = try expectUnwrap(result.node(displayPath: "value"), "value field")
                try expect(value.isMixedType, "the seeded type conflict on `value` was not detected")
            },
        ]
    }
}
