import Foundation
import MongoKitten

/// End-to-end proof that the model layer works against the real servers and the real Keychain:
/// every URI Kalaki stores is rebuilt from its parsed components and then *actually used to
/// connect*, secrets really travel through `SecItem`, and the stores really survive a reload.
///
/// Run with `swift run Kalaki --selftest models`.
enum ModelsSelfTests {

    static let area = "models"

    /// Every live endpoint from ORCHESTRATION §5 — the round-trip corpus.
    static let liveURIs: [String] = [
        DevServers.standalone,
        DevServers.standalone(database: DevServers.Seeded.shop),
        DevServers.replicaSet,
        DevServers.authRoot,
        DevServers.authReader,
        DevServers.authMissingCredentials,
        DevServers.refused,
        DevServers.timingOut,
        DevServers.badDNS,
    ]

    /// Extra shapes from the PRD / design that must survive a round trip.
    static let designURIs: [String] = [
        "mongodb+srv://db-stg.acme.io/?replicaSet=rs0&readPreference=secondaryPreferred",
        "mongodb+srv://app_rw@db-stg.acme.io/?replicaSet=rs0&readPreference=secondaryPreferred",
        "mongodb+srv://db.acme.io",
        "mongodb://db-dev.acme.io:27017",
        "mongodb://localhost:27017",
        "mongodb+srv://analytics-stg.acme.io",
        "mongodb+srv://cluster0.hx2f1.mongodb.net",
        "mongodb://user:p%40ss%2Fword@127.0.0.1:27017/shop?authSource=admin&appName=Kalaki",
        "mongodb://a.example.com:27017,b.example.com:27018,c.example.com/db?replicaSet=rs0",
        "mongodb://[::1]:27017/admin",
    ]

    static var cases: [SelfTestCase] {
        [
            uriRoundTripsCase,
            uriMatchesDriverCase,
            rebuiltURIConnectsCase,
            profileResolvesURIAndConnectsCase,
            keychainSecretAuthenticatesCase,
            profilesStorePersistsCase,
            exportContainsNoSecretsCase,
            settingsDefaultsCase,
            historyRecordsLiveQueryCase,
        ]
    }

    // MARK: - URI

    private static var uriRoundTripsCase: SelfTestCase {
        SelfTestCase(area: area, name: "uri-round-trips-every-live-and-design-shape") {
            for text in liveURIs + designURIs {
                let uri = try MongoURI(parsing: text)
                try expectEqual(uri.string, text, "round trip of \(text)")
                let reparsed = try MongoURI(parsing: uri.string)
                try expect(reparsed == uri, "second-generation parse differs for \(text)")
            }

            // Options keep their order, and redaction masks only the password.
            let secretive = try MongoURI(parsing:
                "mongodb://app_rw:s3cr3t@db.example.com:27017/shop?replicaSet=rs0&readPreference=nearest&appName=Kalaki")
            try expectEqual(
                secretive.options.keys, ["replicaSet", "readPreference", "appName"], "option order"
            )
            try expect(
                !secretive.redactedString.contains("s3cr3t"),
                "redactedString leaked the password: \(secretive.redactedString)"
            )
            try expect(
                secretive.redactedString.contains(MongoURI.passwordMask),
                "redactedString has no mask: \(secretive.redactedString)"
            )
            try expect(
                !secretive.secretStripped.string.contains("s3cr3t"),
                "secretStripped leaked the password"
            )

            // Parse errors carry a usable caret position.
            do {
                _ = try MongoURI(parsing: "mongodb://host:notaport/db")
                throw SelfTestFailure("expected a parse error for a non-numeric port")
            } catch let error as MongoURIError {
                try expect(error.position != nil, "parse error has no position")
            }
        }
    }

    private static var uriMatchesDriverCase: SelfTestCase {
        SelfTestCase(area: area, name: "uri-agrees-with-driver-connection-settings") {
            for text in liveURIs {
                let mine = try MongoURI(parsing: text)
                let driver = try ConnectionSettings(text)
                try expectEqual(mine.hosts.count, driver.hosts.count, "host count for \(text)")
                for (index, host) in mine.hosts.enumerated() {
                    try expectEqual(host.host, driver.hosts[index].hostname, "host \(index) of \(text)")
                    try expectEqual(
                        host.port ?? MongoURI.defaultPort,
                        driver.hosts[index].port,
                        "port \(index) of \(text)"
                    )
                }
                try expectEqual(mine.isSRV, driver.isSRV, "srv flag for \(text)")
                try expectEqual(
                    mine.defaultDatabase ?? "",
                    driver.targetDatabase ?? "",
                    "target database for \(text)"
                )
                if let authSource = mine.options["authSource"] {
                    try expectEqual(
                        authSource, driver.authenticationSource ?? "", "authSource for \(text)"
                    )
                }
            }
        }
    }

    private static var rebuiltURIConnectsCase: SelfTestCase {
        SelfTestCase(area: area, name: "rebuilt-uri-connects-to-seeded-server") {
            var uri = try MongoURI(parsing: DevServers.standalone)
            uri.defaultDatabase = DevServers.Seeded.shop
            uri.options["appName"] = "Kalaki-selftest-models"

            let count = try await ModelsTestSupport.withDatabase(uri.string) { database in
                try await database[DevServers.Seeded.ordersCollection].count()
            }
            try expect(
                count > DevServers.Seeded.ordersMinimumCount,
                "shop.orders returned \(count) documents through the rebuilt URI"
            )
        }
    }

    // MARK: - Profile

    private static var profileResolvesURIAndConnectsCase: SelfTestCase {
        SelfTestCase(area: area, name: "profile-resolved-uri-connects-to-replica-set") {
            let uri = try MongoURI(parsing: DevServers.replicaSet)
            var profile = ConnectionProfile(name: "rs0 self-test", uri: uri, environment: .dev)
            profile.advanced.defaultDatabase = DevServers.Seeded.shop
            profile.advanced.appName = "Kalaki-selftest-models"

            try expectEqual(profile.advanced.replicaSet, "rs0", "replicaSet lifted from the URI")
            try expect(!profile.uriString.contains("•"), "stored URI must not contain a mask")

            let resolved = profile.resolvedURIString(password: nil)
            try expect(
                resolved.contains("replicaSet=rs0"),
                "the resolved URI lost the replica set: \(resolved)"
            )

            let (setName, names) = try await ModelsTestSupport.withDatabase(resolved) { database in
                let connection = try await database.pool.next(for: .basic)
                let reply = try await connection.execute(
                    ["hello": 1],
                    namespace: .administrativeCommand,
                    sessionId: connection.implicitSessionId
                )
                let hello = try reply.getDocument()
                let names = try await database.pool.listDatabases().map(\.name)
                return (hello["setName"] as? String, names)
            }
            try expectEqual(setName ?? "", "rs0", "replica set name reported by hello")
            try expect(names.contains("admin"), "replica set listed no admin database, got \(names)")
        }
    }

    // MARK: - Keychain

    private static var keychainSecretAuthenticatesCase: SelfTestCase {
        SelfTestCase(area: area, name: "keychain-secret-authenticates-against-auth-server") {
            let profileID = UUID()
            let key = KeychainVault.key(profileID: profileID, field: .password)
            defer { KeychainVault.deleteSecrets(profileID: profileID) }

            // Real Keychain write/read/delete, real service.
            try KeychainVault.setSecret("kalaki-pw", for: key)
            let stored = try expectUnwrap(KeychainVault.secret(for: key), "secret read back")
            try expectEqual(stored, "kalaki-pw", "stored secret")
            try expect(KeychainVault.storedKeys().contains(key), "item missing from the keychain listing")

            // The profile persists no password; the secret is injected only at connect time.
            var uri = try MongoURI(parsing: DevServers.authRoot)
            uri.password = nil
            var profile = ConnectionProfile(name: "auth self-test", uri: uri, environment: .staging)
            profile.username = "kalaki"
            profile.authDatabase = "admin"
            profile.authMethod = .scramUserPass
            profile.advanced.defaultDatabase = "admin"
            try expect(!profile.uriString.contains("kalaki-pw"), "profile stored a password")

            let names = try await ModelsTestSupport.withDatabase(
                profile.resolvedURIString(password: stored)
            ) { database in
                try await database.pool.listDatabases().map(\.name)
            }
            try expect(!names.isEmpty, "authenticated connection listed no databases")

            try KeychainVault.deleteSecret(for: key)
            try expect(KeychainVault.secret(for: key) == nil, "secret survived deletion")
        }
    }

    // MARK: - Stores

    private static var profilesStorePersistsCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "profiles-store-persists-and-purges-secrets") {
            let directory = try ModelsTestSupport.makeScratchDirectory("profiles")
            defer { ModelsTestSupport.removeDirectory(directory) }
            let previousService = KeychainVault.serviceName
            KeychainVault.serviceName = "app.kalaki.secrets.selftest"
            defer {
                KeychainVault.deleteAll()
                KeychainVault.serviceName = previousService
            }

            let store = ProfilesStore(directory: directory)
            let uri = try MongoURI(parsing: DevServers.standalone)
            var profile = ConnectionProfile(name: "Local dev", uri: uri, environment: .dev)
            profile.colorTag = .sage
            profile.group = "Local"
            store.upsert(profile)
            store.touch(id: profile.id)

            let secretKey = KeychainVault.key(profileID: profile.id, field: .password)
            try KeychainVault.setSecret("local-secret", for: secretKey)

            let reloaded = ProfilesStore(directory: directory)
            try expectEqual(reloaded.profiles.count, 1, "profiles after reload")
            try expectEqual(reloaded.profiles[0].name, "Local dev", "name after reload")
            try expectEqual(reloaded.profiles[0].group ?? "", "Local", "group after reload")
            try expect(reloaded.profiles[0].lastUsedAt != nil, "lastUsedAt did not persist")
            try expectEqual(reloaded.recents(limit: 5).count, 1, "recents")

            reloaded.remove(id: profile.id)
            try expect(
                KeychainVault.secret(for: secretKey) == nil,
                "removing a profile did not purge its keychain secret (CONN-6)"
            )
            let afterRemoval = ProfilesStore(directory: directory)
            try expectEqual(afterRemoval.profiles.count, 0, "profiles after removal")
        }
    }

    private static var exportContainsNoSecretsCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "export-file-contains-no-secret-material") {
            let directory = try ModelsTestSupport.makeScratchDirectory("export")
            defer { ModelsTestSupport.removeDirectory(directory) }

            let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            let uri = try MongoURI(parsing: DevServers.authRoot)
            let profile = ConnectionProfile(name: "Auth server", uri: uri, environment: .prod)
            store.upsert(profile)

            let exportURL = directory.appendingPathComponent("kalaki-connections.json")
            try store.export(ids: [], to: exportURL)
            let text = try String(contentsOf: exportURL, encoding: .utf8)
            try expect(!text.contains("kalaki-pw"), "export file leaked a password (IMPEX-5)")
            try expect(!text.contains("\"password\" :"), "export file carries a password field")
            try expect(!text.contains("passphrase"), "export file carries a passphrase field")
            try expect(text.contains("\"containsSecrets\" : false"), "export file must declare itself secret-free")

            let importDirectory = try ModelsTestSupport.makeScratchDirectory("import")
            defer { ModelsTestSupport.removeDirectory(importDirectory) }
            let target = ProfilesStore(directory: importDirectory, purgesKeychainOnRemove: false)
            let summary = try target.importSummary(from: exportURL)
            try expectEqual(summary.imported, 1, "imported count")
            try expectEqual(summary.format, .kalaki, "detected format")
            try expectEqual(target.profiles[0].name, "Auth server", "imported name")
            try expectEqual(target.profiles[0].environment, .prod, "imported environment")
        }
    }

    private static var settingsDefaultsCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "settings-defaults-persist-and-reset") {
            let suite = "app.kalaki.settings.selftest.\(UUID().uuidString)"
            guard let defaults = UserDefaults(suiteName: suite) else {
                throw SelfTestFailure("could not create the UserDefaults suite \(suite)")
            }
            defer { defaults.removePersistentDomain(forName: suite) }

            let settings = SettingsStore(defaults: defaults)
            try expectEqual(settings.defaultQueryLimit, 50, "default query limit")
            try expectEqual(settings.accentColor, .evergreen, "default accent")
            try expectEqual(settings.historyRetention, .fiveHundred, "default retention")
            try expectEqual(settings.crashReportsEnabled, false, "crash reports default")
            try expect(settings.isAtDefaults, "a fresh store should have written nothing")

            settings.defaultQueryLimit = 200
            settings.accentColor = .plum
            settings.crashReportsEnabled = true

            let reloaded = SettingsStore(defaults: defaults)
            try expectEqual(reloaded.defaultQueryLimit, 200, "limit after reload")
            try expectEqual(reloaded.accentColor, .plum, "accent after reload")
            try expectEqual(reloaded.crashReportsEnabled, true, "crash reports after reload")

            reloaded.resetAll()
            try expectEqual(reloaded.defaultQueryLimit, 50, "limit after reset")
            try expectEqual(reloaded.accentColor, .evergreen, "accent after reset")
            try expectEqual(reloaded.crashReportsEnabled, false, "crash reports after reset")
            try expect(reloaded.isAtDefaults, "resetAll left keys behind")
        }
    }

    private static var historyRecordsLiveQueryCase: SelfTestCase {
        SelfTestCase(area: area, name: "history-records-a-real-query-and-honours-retention") {
            let namespace = CollectionNamespace(
                database: DevServers.Seeded.shop,
                collection: DevServers.Seeded.ordersCollection
            )

            // Run a real query and time it — the entry we store is genuine.
            let database = try await MongoDatabase.connect(
                to: DevServers.standalone(database: DevServers.Seeded.shop)
            )
            let start = DispatchTime.now().uptimeNanoseconds
            let documents = try await database[DevServers.Seeded.ordersCollection]
                .find()
                .limit(5)
                .drain()
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            await HarnessProbe.disconnect(database)
            try expectEqual(documents.count, 5, "documents returned by the live query")

            try await MainActor.run {
                let directory = try ModelsTestSupport.makeScratchDirectory("history")
                defer { ModelsTestSupport.removeDirectory(directory) }

                let store = HistoryStore(directory: directory, retentionLimit: { 3 })
                store.record(
                    QueryHistoryEntry(
                        namespace: namespace,
                        filterText: "{ }",
                        options: QueryOptionsSnapshot(limit: 5),
                        durationMS: elapsed,
                        resultCount: documents.count
                    )
                )
                try expectEqual(store.entries(for: namespace).count, 1, "entries after one run")

                for index in 0..<5 {
                    store.record(
                        QueryHistoryEntry(
                            namespace: namespace,
                            filterText: "{ status: 'shipped', page: \(index) }",
                            options: QueryOptionsSnapshot(limit: 5),
                            durationMS: elapsed,
                            resultCount: documents.count
                        )
                    )
                }
                try expectEqual(store.entries.count, 3, "entries after the retention cap")

                let pinned = store.pin(store.entries[0], name: "Recent shipped orders")
                try expectEqual(store.savedQueries(for: namespace).count, 1, "saved queries")

                let reloaded = HistoryStore(directory: directory, retentionLimit: { 3 })
                try expectEqual(reloaded.entries.count, 3, "entries after reload")
                try expectEqual(reloaded.savedQueries.first?.id, pinned.id, "saved query after reload")
                try expectEqual(
                    reloaded.savedQueries.first?.name, "Recent shipped orders", "saved query name"
                )
            }
        }
    }
}

/// Scratch-directory helpers shared by the model self-tests and snapshots.
enum ModelsTestSupport {

    /// A unique directory under the system temporary folder — the model stores are never
    /// pointed at the user's real Application Support during a self-test.
    static func makeScratchDirectory(_ label: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-models-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func removeDirectory(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }

    /// Connects, runs `body`, and always releases the cluster's NIO resources.
    static func withDatabase<T>(
        _ uri: String,
        _ body: (MongoDatabase) async throws -> T
    ) async throws -> T {
        let database = try await MongoDatabase.connect(to: uri)
        do {
            let result = try await body(database)
            await HarnessProbe.disconnect(database)
            return result
        } catch {
            await HarnessProbe.disconnect(database)
            throw error
        }
    }
}
