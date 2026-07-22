import Foundation
import MongoKitten
import XCTest

@testable import KalkiKit

// MARK: - MongoURI

final class MongoURIRoundTripTests: XCTestCase {

    /// The four live endpoints from ORCHESTRATION §5 plus their failure-case siblings.
    private let liveURIs = ModelsSelfTests.liveURIs

    /// Shapes named in the PRD and the approved design.
    private let designURIs = ModelsSelfTests.designURIs

    func testLiveURIsRoundTripExactly() throws {
        for text in liveURIs {
            let uri = try MongoURI(parsing: text)
            XCTAssertEqual(uri.string, text, "round trip changed \(text)")
        }
    }

    func testDesignURIsRoundTripExactly() throws {
        for text in designURIs {
            let uri = try MongoURI(parsing: text)
            XCTAssertEqual(uri.string, text, "round trip changed \(text)")
        }
    }

    func testMultiHostParsing() throws {
        let uri = try MongoURI(parsing: DevServers.replicaSet)
        XCTAssertEqual(uri.hosts.count, 3)
        XCTAssertEqual(uri.hosts.map(\.host), ["127.0.0.1", "127.0.0.1", "127.0.0.1"])
        XCTAssertEqual(uri.hosts.compactMap(\.port), [27018, 27019, 27020])
        XCTAssertEqual(uri.options["replicaSet"], "rs0")
        XCTAssertNil(uri.defaultDatabase)
        XCTAssertTrue(uri.includesPathSeparator)
        XCTAssertFalse(uri.isSRV)
    }

    func testHostWithoutPortKeepsNilPortAndResolvesToDefault() throws {
        let uri = try MongoURI(parsing: "mongodb://db.example.com/shop")
        XCTAssertNil(uri.hosts[0].port)
        XCTAssertEqual(uri.resolvedPort(forHostAt: 0), 27_017)
        XCTAssertEqual(uri.string, "mongodb://db.example.com/shop")
    }

    func testSRVParsing() throws {
        let uri = try MongoURI(parsing: "mongodb+srv://app_rw@cluster0.hx2f1.mongodb.net/shop?w=majority")
        XCTAssertTrue(uri.isSRV)
        XCTAssertEqual(uri.scheme, "mongodb+srv")
        XCTAssertEqual(uri.username, "app_rw")
        XCTAssertEqual(uri.hosts.count, 1)
        XCTAssertNil(uri.hosts[0].port)
        XCTAssertEqual(uri.defaultDatabase, "shop")
        XCTAssertEqual(uri.options["w"], "majority")
    }

    func testSRVRejectsPortAndMultipleHosts() {
        XCTAssertThrowsError(try MongoURI(parsing: "mongodb+srv://db.acme.io:27017")) { error in
            XCTAssertEqual((error as? MongoURIError)?.kind, .srvPortNotAllowed)
        }
        XCTAssertThrowsError(try MongoURI(parsing: "mongodb+srv://a.acme.io,b.acme.io")) { error in
            XCTAssertEqual((error as? MongoURIError)?.kind, .srvRequiresSingleHost(2))
        }
    }

    func testOptionOrderIsPreservedAcrossEdits() throws {
        var uri = try MongoURI(
            parsing: "mongodb://h:27017/db?replicaSet=rs0&readPreference=nearest&appName=Kalki"
        )
        XCTAssertEqual(uri.options.keys, ["replicaSet", "readPreference", "appName"])

        // Editing an existing option keeps its slot; a new one is appended.
        uri.options["readPreference"] = "secondary"
        uri.options["w"] = "majority"
        XCTAssertEqual(uri.options.keys, ["replicaSet", "readPreference", "appName", "w"])
        XCTAssertEqual(
            uri.string,
            "mongodb://h:27017/db?replicaSet=rs0&readPreference=secondary&appName=Kalki&w=majority"
        )
    }

    func testDuplicateOptionKeysSurviveRoundTrip() throws {
        let text = "mongodb://h:27017/?tag=a&tag=b"
        let uri = try MongoURI(parsing: text)
        XCTAssertEqual(uri.options.count, 2)
        XCTAssertEqual(uri.string, text)
    }

    func testPercentEncodedCredentialsRoundTrip() throws {
        let text = "mongodb://us%3Aer:p%40ss%2Fw%C3%B6rd@127.0.0.1:27017/shop?authSource=admin"
        let uri = try MongoURI(parsing: text)
        XCTAssertEqual(uri.username, "us:er")
        XCTAssertEqual(uri.password, "p@ss/wörd")
        XCTAssertEqual(uri.string, text)
    }

    func testRedactionMasksOnlyThePassword() throws {
        let uri = try MongoURI(parsing: "mongodb://app_rw:s3cr3t@db.acme.io:27017/shop?replicaSet=rs0")
        XCTAssertFalse(uri.redactedString.contains("s3cr3t"))
        XCTAssertTrue(uri.redactedString.contains("app_rw"))
        XCTAssertTrue(uri.redactedString.contains(MongoURI.passwordMask))
        XCTAssertEqual(uri.description, uri.redactedString, "logging a URI must redact it")
        XCTAssertFalse(uri.secretStripped.string.contains("s3cr3t"))
        XCTAssertEqual(uri.secretStripped.string, "mongodb://app_rw@db.acme.io:27017/shop?replicaSet=rs0")
    }

    func testRedactHelperHandlesUnparseableInput() {
        let redacted = MongoURI.redact("mongodb://user:hunter2@bad host:27017")
        XCTAssertFalse(redacted.contains("hunter2"))
    }

    func testIPv6HostRoundTrips() throws {
        let uri = try MongoURI(parsing: "mongodb://[::1]:27017/admin")
        XCTAssertEqual(uri.hosts[0].host, "::1")
        XCTAssertEqual(uri.hosts[0].port, 27_017)
        XCTAssertEqual(uri.string, "mongodb://[::1]:27017/admin")
    }

    func testTrailingSlashWithoutDatabaseIsPreserved() throws {
        XCTAssertEqual(try MongoURI(parsing: "mongodb://h:27017/").string, "mongodb://h:27017/")
        XCTAssertEqual(try MongoURI(parsing: "mongodb://h:27017").string, "mongodb://h:27017")
    }

    func testParseErrorsCarryPositions() {
        func position(_ text: String) -> Int? {
            do {
                _ = try MongoURI(parsing: text)
                return nil
            } catch let error as MongoURIError {
                return error.position
            } catch {
                return nil
            }
        }

        XCTAssertEqual(position(""), 0)
        XCTAssertEqual(position("http://localhost:27017"), 0)
        XCTAssertNotNil(position("mongodb://host:notaport/db"))
        XCTAssertNotNil(position("mongodb://host:99999/db"))
        XCTAssertNotNil(position("mongodb://a,,b/db"))
        XCTAssertNotNil(position("mongodb://h/db?justakey"))
        XCTAssertNotNil(position("mongodb://h/db?=value"))
        XCTAssertNotNil(position("mongodb://us%ZZer@h/db"))
        XCTAssertNotNil(position("mongodb://:pw@h/db"))
    }

    func testFormEditsRebuildTheString() throws {
        var uri = try MongoURI(parsing: "mongodb://localhost:27017")
        uri.username = "app_rw"
        uri.password = "s3cr3t"
        uri.hosts = [(host: "db-a.acme.io", port: 27_017), (host: "db-b.acme.io", port: nil)]
        uri.defaultDatabase = "shop"
        uri.options["replicaSet"] = "rs0"
        XCTAssertEqual(
            uri.string,
            "mongodb://app_rw:s3cr3t@db-a.acme.io:27017,db-b.acme.io/shop?replicaSet=rs0"
        )
        uri.isSRV = true
        uri.hosts = [(host: "db.acme.io", port: nil)]
        XCTAssertEqual(uri.string, "mongodb+srv://app_rw:s3cr3t@db.acme.io/shop?replicaSet=rs0")
    }

    /// The parser must agree with the driver that will actually dial these endpoints.
    func testAgreesWithDriverConnectionSettings() throws {
        for text in liveURIs {
            let mine = try MongoURI(parsing: text)
            let driver = try ConnectionSettings(text)
            XCTAssertEqual(mine.hosts.count, driver.hosts.count, text)
            for (index, host) in mine.hosts.enumerated() {
                XCTAssertEqual(host.host, driver.hosts[index].hostname, text)
                XCTAssertEqual(host.port ?? MongoURI.defaultPort, driver.hosts[index].port, text)
            }
            XCTAssertEqual(mine.isSRV, driver.isSRV, text)
            XCTAssertEqual(mine.defaultDatabase ?? "", driver.targetDatabase ?? "", text)
        }
    }

    /// Everything Kalki rebuilds must still be dialable — proven against the live server.
    func testRebuiltURIConnectsToLiveServer() async throws {
        var uri = try MongoURI(parsing: DevServers.standalone)
        uri.defaultDatabase = DevServers.Seeded.shop
        uri.options["appName"] = "Kalki-tests"

        let database = try await MongoDatabase.connect(to: uri.string)
        do {
            let count = try await database[DevServers.Seeded.ordersCollection].count()
            await HarnessProbe.disconnect(database)
            XCTAssertGreaterThan(count, DevServers.Seeded.ordersMinimumCount)
        } catch {
            await HarnessProbe.disconnect(database)
            throw error
        }
    }
}

// MARK: - ConnectionProfile

final class ConnectionProfileTests: XCTestCase {

    func testProfileDerivesFieldsFromURI() throws {
        let uri = try MongoURI(
            parsing: "mongodb://kalki:kalki-pw@127.0.0.1:27021/admin?authSource=admin&replicaSet=rs0"
        )
        let profile = ConnectionProfile(name: "Auth", uri: uri, environment: .prod)

        XCTAssertEqual(profile.username, "kalki")
        XCTAssertEqual(profile.authDatabase, "admin")
        XCTAssertEqual(profile.authMethod, .scramUserPass)
        XCTAssertEqual(profile.advanced.replicaSet, "rs0")
        XCTAssertEqual(profile.advanced.defaultDatabase, "admin")
        XCTAssertEqual(profile.environment, .prod)
        XCTAssertFalse(profile.uriString.contains("kalki-pw"), "the stored URI must be secret-free")
    }

    func testResolvedURIReinjectsSecretAndFormFields() throws {
        let uri = try MongoURI(parsing: DevServers.standalone)
        var profile = ConnectionProfile(name: "Local", uri: uri)
        profile.username = "kalki"
        profile.authDatabase = "admin"
        profile.authMethod = .scramUserPass
        profile.authMechanism = .scramSHA256
        profile.advanced.defaultDatabase = "shop"
        profile.advanced.readPreference = .secondaryPreferred

        let resolved = profile.resolvedURIString(password: "kalki-pw")
        let parsed = try MongoURI(parsing: resolved)
        XCTAssertEqual(parsed.username, "kalki")
        XCTAssertEqual(parsed.password, "kalki-pw")
        XCTAssertEqual(parsed.defaultDatabase, "shop")
        XCTAssertEqual(parsed.options["authSource"], "admin")
        XCTAssertEqual(parsed.options["authMechanism"], "SCRAM-SHA-256")
        XCTAssertEqual(parsed.options["readPreference"], "secondaryPreferred")
        XCTAssertFalse(profile.uriString.contains("kalki-pw"))
    }

    func testX509MethodPinsItsMechanism() throws {
        let uri = try MongoURI(parsing: "mongodb://db.acme.io:27017/?authMechanism=MONGODB-X509")
        let profile = ConnectionProfile(name: "X509", uri: uri)
        XCTAssertEqual(profile.authMethod, .x509)
        XCTAssertEqual(profile.authMethod.shortLabel, "X.509")
    }

    func testSummaryMatchesTheDesignedRow() throws {
        let uri = try MongoURI(parsing: "mongodb+srv://app_rw@db-stg.acme.io/?replicaSet=rs0")
        var profile = ConnectionProfile(name: "acme-staging", uri: uri, environment: .staging)
        profile.authMethod = .scramUserPass
        XCTAssertEqual(profile.summary, "mongodb+srv://db-stg.acme.io · rs0 · SCRAM")
    }

    func testCodableIsStableAndTolerant() throws {
        let uri = try MongoURI(parsing: DevServers.replicaSet)
        var profile = ConnectionProfile(name: "rs0", uri: uri, environment: .dev)
        profile.colorTag = .lilac
        profile.group = "Acme"
        profile.isFavorite = true
        profile.isReadOnly = true
        profile.tls.isEnabled = true
        profile.ssh.isEnabled = true
        profile.ssh.host = "bastion"
        profile.advanced.extraOptions = ["retryWrites": "true"]

        let data = try KalkiStorage.makeEncoder().encode(profile)
        var decoded = try KalkiStorage.makeDecoder().decode(ConnectionProfile.self, from: data)
        // Dates are stored to the millisecond; everything else must survive byte-for-byte.
        XCTAssertEqual(
            decoded.createdAt.timeIntervalSince1970,
            profile.createdAt.timeIntervalSince1970,
            accuracy: 0.001
        )
        decoded.createdAt = profile.createdAt
        XCTAssertEqual(decoded, profile)

        // A file written by an older build (only the fields it knew) still loads.
        let minimal = Data(#"{"id":"\#(UUID().uuidString)","name":"Legacy"}"#.utf8)
        let legacy = try KalkiStorage.makeDecoder().decode(ConnectionProfile.self, from: minimal)
        XCTAssertEqual(legacy.name, "Legacy")
        XCTAssertEqual(legacy.environment, .none)
        XCTAssertEqual(legacy.colorTag, .neutral)
        XCTAssertFalse(legacy.isReadOnly)
    }

    func testValidation() throws {
        let uri = try MongoURI(parsing: DevServers.standalone)
        var profile = ConnectionProfile(name: "Local", uri: uri)
        XCTAssertNil(profile.validationError)
        profile.name = "  "
        XCTAssertNotNil(profile.validationError)
        profile.name = "Local"
        profile.uriString = "not a uri"
        XCTAssertNotNil(profile.validationError)
    }

    func testDuplicateProducesANewIdentity() throws {
        let uri = try MongoURI(parsing: DevServers.standalone)
        var profile = ConnectionProfile(name: "Local", uri: uri)
        profile.isFavorite = true
        profile.lastUsedAt = Date()
        let copy = profile.duplicated()
        XCTAssertNotEqual(copy.id, profile.id)
        XCTAssertEqual(copy.name, "Local copy")
        XCTAssertFalse(copy.isFavorite)
        XCTAssertNil(copy.lastUsedAt)
    }

    func testColorTagsAreTheSixDesignedRowBarColours() {
        XCTAssertEqual(ConnectionColorTag.allCases.count, 6)
        XCTAssertEqual(
            ConnectionColorTag.allCases.map(\.hex),
            ["#C9C7C3", "#E0B13D", "#C0603A", "#8FB573", "#9B8BC4", "#7A9BBF"]
        )
        XCTAssertEqual(ConnectionColorTag.nearest(toHex: "#E1B240"), .amber)
        XCTAssertEqual(ConnectionColorTag.nearest(toHex: "nonsense"), .neutral)
    }
}

// MARK: - KeychainVault

final class KeychainVaultTests: XCTestCase {

    private var previousService = KeychainVault.serviceName

    override func setUp() {
        super.setUp()
        previousService = KeychainVault.serviceName
        KeychainVault.serviceName = "com.kalkidb.secrets.unittests"
    }

    override func tearDown() {
        KeychainVault.deleteAll()
        KeychainVault.serviceName = previousService
        super.tearDown()
    }

    func testSetGetDeleteHitsTheRealKeychain() throws {
        let profileID = UUID()
        let key = KeychainVault.key(profileID: profileID, field: .password)
        XCTAssertEqual(key, "\(profileID.uuidString).password")

        XCTAssertNil(KeychainVault.secret(for: key))
        try KeychainVault.setSecret("hunter2", for: key)
        XCTAssertEqual(KeychainVault.secret(for: key), "hunter2")
        XCTAssertTrue(KeychainVault.hasSecret(profileID: profileID))
        XCTAssertTrue(KeychainVault.storedKeys().contains(key))

        // Overwriting updates in place rather than duplicating the item.
        try KeychainVault.setSecret("hunter3", for: key)
        XCTAssertEqual(KeychainVault.secret(for: key), "hunter3")
        XCTAssertEqual(KeychainVault.storedKeys().filter { $0 == key }.count, 1)

        try KeychainVault.deleteSecret(for: key)
        XCTAssertNil(KeychainVault.secret(for: key))
        XCTAssertNoThrow(try KeychainVault.deleteSecret(for: key), "deleting twice must be safe")
    }

    func testEmptySecretDeletesTheItem() throws {
        let key = KeychainVault.key(profileID: UUID(), field: .keyPassphrase)
        try KeychainVault.setSecret("temporary", for: key)
        try KeychainVault.setSecret("", for: key)
        XCTAssertNil(KeychainVault.secret(for: key))
    }

    func testDeleteSecretsRemovesEveryFieldOfAProfile() throws {
        let profileID = UUID()
        for field in KeychainVault.Field.allCases {
            try KeychainVault.setSecret("value-\(field.rawValue)", for: KeychainVault.key(profileID: profileID, field: field))
        }
        XCTAssertEqual(KeychainVault.storedKeys().count, KeychainVault.Field.allCases.count)
        KeychainVault.deleteSecrets(profileID: profileID)
        XCTAssertTrue(KeychainVault.storedKeys().isEmpty)
    }

    func testDeleteAllClearsTheService() throws {
        try KeychainVault.setSecret("a", for: KeychainVault.key(profileID: UUID(), field: .password))
        try KeychainVault.setSecret("b", for: KeychainVault.key(profileID: UUID(), field: .sshPassword))
        XCTAssertEqual(KeychainVault.storedKeys().count, 2)
        XCTAssertTrue(KeychainVault.deleteAll())
        XCTAssertTrue(KeychainVault.storedKeys().isEmpty)
    }
}

// MARK: - SecretsStore

/// A backend that refuses everything, standing in for the user clicking Deny on the Keychain
/// prompt.
private struct DenyingSecretsBackend: SecretsBackend {
    struct Denied: LocalizedError {
        var errorDescription: String? { "The user denied access to the Keychain." }
    }

    func set(_ secret: String, for key: String) throws { throw Denied() }
    func secret(for key: String) throws -> String? { throw Denied() }
    func delete(for key: String) throws { throw Denied() }
    @discardableResult func deleteAll() -> Bool { false }
    func keys() -> [String] { [] }
}

@MainActor
final class SecretsStoreTests: XCTestCase {

    private var previousService = KeychainVault.serviceName

    override func setUp() {
        super.setUp()
        previousService = KeychainVault.serviceName
        KeychainVault.serviceName = "com.kalkidb.secrets.unittests.secretsstore"
    }

    override func tearDown() {
        KeychainVault.deleteAll()
        KeychainVault.serviceName = previousService
        super.tearDown()
    }

    func testKeychainPathStoresPersistently() {
        let store = SecretsStore()
        let profileID = UUID()
        XCTAssertEqual(store.set("s3cr3t", profileID: profileID), .keychain)
        XCTAssertEqual(store.secret(profileID: profileID), "s3cr3t")
        XCTAssertFalse(store.isSessionOnly(profileID: profileID))
        XCTAssertNil(store.lastWarning)
        XCTAssertEqual(
            KeychainVault.secret(for: KeychainVault.key(profileID: profileID, field: .password)),
            "s3cr3t"
        )

        store.forgetAll(profileID: profileID)
        XCTAssertNil(store.secret(profileID: profileID))
    }

    func testDeniedKeychainDegradesToSessionOnlyWithAWarning() {
        let store = SecretsStore(backend: DenyingSecretsBackend())
        let profileID = UUID()

        let location = store.set("s3cr3t", profileID: profileID)
        guard case .sessionOnly(let reason) = location else {
            return XCTFail("expected a session-only fallback, got \(location)")
        }
        XCTAssertFalse(reason.isEmpty)
        XCTAssertTrue(store.isSessionOnly(profileID: profileID))
        XCTAssertEqual(store.secret(profileID: profileID), "s3cr3t", "the session must still connect")
        let warning = try? XCTUnwrap(store.lastWarning)
        XCTAssertTrue((warning ?? "").contains("session only"))

        store.clearWarning()
        XCTAssertNil(store.lastWarning)
    }

    func testForgetEverythingClearsBothStores() {
        let store = SecretsStore()
        let first = UUID()
        let second = UUID()
        store.set("a", profileID: first)
        store.set("b", profileID: second, field: .sshPassword)
        XCTAssertEqual(store.forgetEverything(), 2)
        XCTAssertNil(store.secret(profileID: first))
        XCTAssertNil(store.secret(profileID: second, field: .sshPassword))
        XCTAssertTrue(KeychainVault.storedKeys().isEmpty)
    }
}

// MARK: - ProfilesStore

@MainActor
final class ProfilesStoreTests: XCTestCase {

    private func makeProfile(_ name: String, uri: String = DevServers.standalone) throws -> ConnectionProfile {
        ConnectionProfile(name: name, uri: try MongoURI(parsing: uri))
    }

    func testPersistsAcrossRelaunch() throws {
        try TestEnv.withTemporaryDirectory { directory in
            let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            var profile = try makeProfile("Local dev")
            profile.group = "Local"
            profile.colorTag = .steel
            store.upsert(profile)
            store.touch(id: profile.id)

            XCTAssertTrue(FileManager.default.fileExists(atPath: store.fileURL.path))

            let reloaded = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            XCTAssertEqual(reloaded.profiles.count, 1)
            XCTAssertEqual(reloaded.profiles[0].name, "Local dev")
            XCTAssertEqual(reloaded.profiles[0].colorTag, .steel)
            XCTAssertNotNil(reloaded.profiles[0].lastUsedAt)
            XCTAssertEqual(reloaded.allGroups, ["Local"])
        }
    }

    func testUpsertReplacesInPlace() throws {
        try TestEnv.withTemporaryDirectory { directory in
            let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            var first = try makeProfile("A")
            let second = try makeProfile("B")
            store.upsert(first)
            store.upsert(second)
            first.name = "A renamed"
            store.upsert(first)
            XCTAssertEqual(store.profiles.map(\.name), ["A renamed", "B"])
        }
    }

    func testRemovePurgesKeychainSecrets() throws {
        let previousService = KeychainVault.serviceName
        KeychainVault.serviceName = "com.kalkidb.secrets.unittests.profiles"
        defer {
            KeychainVault.deleteAll()
            KeychainVault.serviceName = previousService
        }

        try TestEnv.withTemporaryDirectory { directory in
            let store = ProfilesStore(directory: directory)
            let profile = try makeProfile("Secret holder")
            store.upsert(profile)
            let key = KeychainVault.key(profileID: profile.id, field: .password)
            try KeychainVault.setSecret("s3cr3t", for: key)

            store.remove(id: profile.id)
            XCTAssertTrue(store.profiles.isEmpty)
            XCTAssertNil(KeychainVault.secret(for: key), "CONN-6: removing a profile must purge its secrets")
        }
    }

    func testGroupsCreateRenameRemove() throws {
        try TestEnv.withTemporaryDirectory { directory in
            let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            var profile = try makeProfile("Grouped")
            profile.group = "Acme"
            store.upsert(profile)
            store.createGroup("Personal")
            XCTAssertEqual(store.allGroups, ["Acme", "Personal"])

            store.renameGroup(from: "Acme", to: "Acme Inc")
            XCTAssertEqual(store.profiles[0].group, "Acme Inc")
            XCTAssertEqual(store.allGroups, ["Acme Inc", "Personal"])

            store.removeGroup("Acme Inc")
            XCTAssertNil(store.profiles[0].group)
            XCTAssertEqual(store.allGroups, ["Personal"])

            // The empty group survives a relaunch.
            let reloaded = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            XCTAssertEqual(reloaded.allGroups, ["Personal"])
        }
    }

    func testRecentsFavoritesAndSearch() throws {
        try TestEnv.withTemporaryDirectory { directory in
            let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            var old = try makeProfile("older")
            old.lastUsedAt = Date(timeIntervalSince1970: 1_000)
            var recent = try makeProfile("newer", uri: DevServers.replicaSet)
            recent.lastUsedAt = Date(timeIntervalSince1970: 2_000)
            recent.isFavorite = true
            let never = try makeProfile("never used")
            store.upsert(old)
            store.upsert(recent)
            store.upsert(never)

            // "never used" has no lastUsedAt, so it ranks on createdAt — which is now, and so
            // newer than either of the 1970-epoch stamps above. A connection you just added is
            // the most recent thing you did; it must not be filtered out of RECENT.
            XCTAssertEqual(store.recents(limit: 5).map(\.name), ["never used", "newer", "older"])
            XCTAssertEqual(store.favorites.map(\.name), ["newer"])
            XCTAssertEqual(store.search("new").map(\.name), ["newer"])
            XCTAssertEqual(store.search("27018").map(\.name), ["newer"])
            XCTAssertEqual(store.search("").count, 3)
        }
    }

    // MARK: - Duplicate detection (CONN-1)

    func testUniqueNameSuffixesOnlyOnCollision() throws {
        try TestEnv.withTemporaryDirectory { directory in
            let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            let first = try makeProfile("News DB")
            store.upsert(first)

            XCTAssertEqual(store.uniqueName("Analytics"), "Analytics")
            XCTAssertEqual(store.uniqueName("News DB"), "News DB 2")
            // Case and surrounding whitespace must not sneak a duplicate past the check.
            XCTAssertEqual(store.uniqueName("  news db  "), "news db 2")
            // Re-saving the profile that owns the name keeps it.
            XCTAssertEqual(store.uniqueName("News DB", excluding: first.id), "News DB")

            store.upsert(try makeProfile("News DB 2"))
            XCTAssertEqual(store.uniqueName("News DB"), "News DB 3")
        }
    }

    func testSameServerIsDetectedAcrossCosmeticURIDifferences() throws {
        try TestEnv.withTemporaryDirectory { directory in
            let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            let saved = ConnectionProfile(
                name: "News DB",
                uriString: "mongodb://admin@10.0.0.5:27017/news?authSource=admin"
            )
            store.upsert(saved)

            // Same host, database and user — only the option order differs.
            let sameServer = ConnectionProfile(
                name: "news-db",
                uriString: "mongodb://admin@10.0.0.5:27017/news?authSource=admin&appName=x"
            )
            XCTAssertEqual(store.profileWithSameEndpoint(as: sameServer)?.name, "News DB")

            // A different default database is a genuinely different connection.
            let otherDatabase = ConnectionProfile(
                name: "other",
                uriString: "mongodb://admin@10.0.0.5:27017/reporting?authSource=admin"
            )
            XCTAssertNil(store.profileWithSameEndpoint(as: otherDatabase))

            // So is the same server reached as a different user.
            let otherUser = ConnectionProfile(
                name: "reader",
                uriString: "mongodb://reader@10.0.0.5:27017/news?authSource=admin"
            )
            XCTAssertNil(store.profileWithSameEndpoint(as: otherUser))

            // Editing a saved profile must never flag the profile against itself.
            XCTAssertNil(store.profileWithSameEndpoint(as: saved))
        }
    }

    func testDuplicateInsertsAfterTheOriginal() throws {
        try TestEnv.withTemporaryDirectory { directory in
            let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            let first = try makeProfile("A")
            store.upsert(first)
            store.upsert(try makeProfile("B"))
            let copy = store.duplicate(id: first.id)
            XCTAssertEqual(store.profiles.map(\.name), ["A", "A copy", "B"])
            XCTAssertNotNil(copy)
        }
    }

    func testCorruptFileIsQuarantinedAndReported() throws {
        try TestEnv.withTemporaryDirectory { directory in
            let file = directory.appendingPathComponent(KalkiStorage.connectionsFileName)
            try Data("{ not json at all".utf8).write(to: file)

            let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            XCTAssertTrue(store.profiles.isEmpty, "a corrupt file must not crash the store")
            XCTAssertNotNil(store.lastError)
            let backup = try XCTUnwrap(store.quarantinedFileURL)
            XCTAssertTrue(FileManager.default.fileExists(atPath: backup.path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))

            // The store is usable afterwards.
            store.upsert(try makeProfile("Fresh"))
            XCTAssertEqual(ProfilesStore(directory: directory, purgesKeychainOnRemove: false).profiles.count, 1)
        }
    }

    // MARK: Import / export

    func testExportContainsNoSecretMaterial() throws {
        try TestEnv.withTemporaryDirectory { directory in
            let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            // Even a profile whose URI somehow still carries a password exports clean.
            var profile = try makeProfile("Auth", uri: DevServers.authRoot)
            profile.uriString = DevServers.authRoot
            store.upsert(profile)

            let url = directory.appendingPathComponent("export.json")
            try store.export(ids: [], to: url)
            let text = try String(contentsOf: url, encoding: .utf8)

            XCTAssertFalse(text.contains("kalki-pw"), "IMPEX-5: export leaked a password")
            XCTAssertFalse(text.contains("\"password\" :"), "export carries a password field")
            XCTAssertFalse(text.contains("secret"), "export carries a secret field")
            XCTAssertFalse(text.contains("passphrase"), "export carries a passphrase field")
            XCTAssertTrue(text.contains("\"containsSecrets\" : false"))
        }
    }

    func testExportImportRoundTrip() throws {
        try TestEnv.withTemporaryDirectory { directory in
            let source = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            var profile = try makeProfile("acme-prod", uri: DevServers.replicaSet)
            profile.environment = .prod
            profile.isReadOnly = true
            profile.colorTag = .terracotta
            profile.group = "Acme"
            source.upsert(profile)

            let url = directory.appendingPathComponent("export.json")
            try source.export(ids: [profile.id], to: url)

            try TestEnv.withTemporaryDirectory { otherDirectory in
                let target = ProfilesStore(directory: otherDirectory, purgesKeychainOnRemove: false)
                XCTAssertEqual(try target.importProfiles(from: url), 1)
                XCTAssertEqual(target.profiles[0].name, "acme-prod")
                XCTAssertEqual(target.profiles[0].environment, .prod)
                XCTAssertTrue(target.profiles[0].isReadOnly)
                XCTAssertEqual(target.profiles[0].colorTag, .terracotta)
                XCTAssertEqual(target.allGroups, ["Acme"])
            }

            // Importing into the same store re-issues the colliding id instead of overwriting.
            let summary = try source.importSummary(from: url)
            XCTAssertEqual(summary.imported, 1)
            XCTAssertEqual(summary.reidentified, 1)
            XCTAssertEqual(source.profiles.count, 2)
            XCTAssertNotEqual(source.profiles[0].id, source.profiles[1].id)
        }
    }

    func testCompassFavoritesImport() throws {
        try TestEnv.withTemporaryDirectory { directory in
            let compass = """
            {
              "type": "Compass Connections",
              "version": 1,
              "connections": [
                {
                  "id": "8b0f4a2e-1a1e-4d0e-9c1a-000000000001",
                  "connectionOptions": { "connectionString": "mongodb://127.0.0.1:27017/?readPreference=primary" },
                  "favorite": { "name": "Local", "color": "#8fb573" }
                },
                {
                  "id": "8b0f4a2e-1a1e-4d0e-9c1a-000000000002",
                  "connectionOptions": { "connectionString": "mongodb+srv://user@cluster0.hx2f1.mongodb.net" },
                  "favorite": { "name": "Atlas", "color": "color5" }
                },
                {
                  "id": "8b0f4a2e-1a1e-4d0e-9c1a-000000000003",
                  "connectionOptions": { "connectionString": "not-a-mongodb-uri" },
                  "favorite": { "name": "Broken" }
                }
              ]
            }
            """
            let url = directory.appendingPathComponent("compass.json")
            try Data(compass.utf8).write(to: url)

            let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            let summary = try store.importSummary(from: url)
            XCTAssertEqual(summary.format, .compass)
            XCTAssertEqual(summary.imported, 2)
            XCTAssertEqual(summary.skipped, 1, "the unparseable entry must be counted, not crash the import")
            XCTAssertEqual(store.profiles.map(\.name), ["Local", "Atlas"])
            XCTAssertEqual(store.profiles[0].colorTag, .sage)
            XCTAssertEqual(store.profiles[1].colorTag, .steel)
            XCTAssertTrue(store.profiles[1].isSRV)
            XCTAssertTrue(store.profiles.allSatisfy(\.isFavorite))
        }
    }

    func testImportRejectsUnrelatedJSON() throws {
        try TestEnv.withTemporaryDirectory { directory in
            let url = directory.appendingPathComponent("other.json")
            try Data(#"{"hello":"world"}"#.utf8).write(to: url)
            let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
            XCTAssertThrowsError(try store.importProfiles(from: url))
        }
    }
}

// MARK: - SettingsStore

@MainActor
final class SettingsStoreTests: XCTestCase {

    /// In-memory rather than a named suite: a `UserDefaults(suiteName:)` per test run leaves a
    /// plist behind in `~/Library/Preferences` even after `removePersistentDomain`.
    private var defaults = UserDefaults.standard

    override func setUp() {
        super.setUp()
        defaults = InMemoryDefaults()
    }

    func testDefaultsMatchThePRD() {
        let settings = SettingsStore(defaults: defaults)

        // SET-1
        XCTAssertEqual(settings.defaultQueryLimit, 50)
        XCTAssertEqual(settings.defaultSort, .none)
        XCTAssertTrue(settings.restoresWindowsAtLaunch)
        XCTAssertEqual(settings.rowDoubleClickAction, .openEditor)
        XCTAssertTrue(settings.confirmsQuitWithActiveConnections)
        XCTAssertEqual(SettingsStore.queryLimitChoices, [25, 50, 100, 200])

        // SET-2
        XCTAssertEqual(settings.accentColor, .evergreen)
        XCTAssertEqual(settings.accentColor.hex, "#0E6B4E")
        XCTAssertEqual(settings.uiTextSize, .medium)
        XCTAssertEqual(settings.dataFont, .sfMono)
        XCTAssertEqual(settings.dataFontSize, 12)
        XCTAssertTrue(SettingsStore.dataFontSizeRange.contains(settings.dataFontSize))
        XCTAssertEqual(settings.rowDensity, .standard)
        XCTAssertEqual(settings.rowDensity.rowHeight, 28)

        // SET-3
        XCTAssertEqual(settings.defaultMaxTimeMS, 30_000)
        XCTAssertTrue(settings.autocompleteEnabled)
        XCTAssertEqual(settings.historyRetention, .fiveHundred)
        XCTAssertEqual(settings.historyRetention.limit, 500)
        XCTAssertEqual(settings.countStrategy, .exactThenEstimate)
        XCTAssertEqual(settings.exactCountBudgetMS, 5_000)

        // SET-4
        XCTAssertEqual(settings.dateDisplay, .iso8601UTC)
        XCTAssertEqual(settings.numberPrecision, 6)
        XCTAssertEqual(settings.objectIDDisplay, .middleTruncated)
        XCTAssertEqual(settings.extendedJSONFlavor, .relaxed)
        XCTAssertEqual(settings.binaryDisplay, .base64)
        XCTAssertEqual(settings.maxCellPreviewCharacters, 120)
        XCTAssertEqual(settings.maxAutoExpandedTreeDepth, 2)

        // SET-5
        XCTAssertEqual(settings.defaultConnectTimeoutMS, 10_000)
        XCTAssertEqual(settings.defaultSocketTimeoutMS, 30_000)
        XCTAssertEqual(settings.defaultReadPreference, .primary)
        XCTAssertTrue(settings.autoReconnectEnabled)
        XCTAssertEqual(settings.maxReconnectAttempts, 5)

        // SET-6 / SET-8
        XCTAssertFalse(settings.crashReportsEnabled)
        XCTAssertEqual(settings.logLevel, .info)

        XCTAssertTrue(settings.isAtDefaults)
    }

    func testWriteThroughAndReload() {
        let settings = SettingsStore(defaults: defaults)
        settings.defaultQueryLimit = 200
        settings.rowDensity = .compact
        settings.dateDisplay = .relative
        settings.maxReconnectAttempts = 9
        settings.customDataFontName = "IBM Plex Mono"
        settings.dataFont = .custom

        XCTAssertEqual(defaults.integer(forKey: SettingsStore.Key.defaultQueryLimit.rawValue), 200)

        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.defaultQueryLimit, 200)
        XCTAssertEqual(reloaded.rowDensity, .compact)
        XCTAssertEqual(reloaded.rowDensity.rowHeight, 24)
        XCTAssertEqual(reloaded.dateDisplay, .relative)
        XCTAssertEqual(reloaded.maxReconnectAttempts, 9)
        XCTAssertEqual(reloaded.resolvedDataFontName, "IBM Plex Mono")
        XCTAssertFalse(reloaded.isAtDefaults)
    }

    func testResetAllRestoresEveryDefault() {
        let settings = SettingsStore(defaults: defaults)
        settings.defaultQueryLimit = 25
        settings.accentColor = .ember
        settings.autocompleteEnabled = false
        settings.logLevel = .trace
        settings.crashReportsEnabled = true

        settings.resetAll()

        XCTAssertEqual(settings.defaultQueryLimit, SettingsStore.Defaults.defaultQueryLimit)
        XCTAssertEqual(settings.accentColor, SettingsStore.Defaults.accentColor)
        XCTAssertEqual(settings.autocompleteEnabled, SettingsStore.Defaults.autocompleteEnabled)
        XCTAssertEqual(settings.logLevel, SettingsStore.Defaults.logLevel)
        XCTAssertEqual(settings.crashReportsEnabled, SettingsStore.Defaults.crashReportsEnabled)
        XCTAssertTrue(settings.isAtDefaults)
        for key in SettingsStore.Key.allCases {
            XCTAssertNil(defaults.object(forKey: key.rawValue), "\(key.rawValue) survived resetAll")
        }
    }

    func testUnknownStoredRawValueFallsBackToTheDefault() {
        defaults.set("chartreuse", forKey: SettingsStore.Key.accentColor.rawValue)
        let settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.accentColor, .evergreen)
    }

    /// The settings enums must stay raw-value-compatible with `Theme`'s appearance options,
    /// because the UI layer bridges them by raw value.
    func testAppearanceEnumsBridgeToTheme() {
        for option in AccentColorSetting.allCases {
            XCTAssertNotNil(AccentOption(rawValue: option.rawValue), option.rawValue)
        }
        for density in RowDensitySetting.allCases {
            XCTAssertNotNil(RowDensity(rawValue: density.rawValue), density.rawValue)
        }
        for size in UITextSizeSetting.allCases {
            XCTAssertNotNil(UITextSize(rawValue: size.rawValue), size.rawValue)
        }
    }
}

// MARK: - HistoryStore

@MainActor
final class HistoryStoreTests: XCTestCase {

    private let orders = CollectionNamespace(database: "shop", collection: "orders")
    private let events = CollectionNamespace(database: "analytics", collection: "events")

    private func entry(_ filter: String, namespace: CollectionNamespace? = nil) -> QueryHistoryEntry {
        QueryHistoryEntry(
            namespace: namespace ?? orders,
            filterText: filter,
            options: QueryOptionsSnapshot(limit: 50),
            durationMS: 12,
            resultCount: 50
        )
    }

    func testRecordsPersistPerCollection() {
        TestEnv.withTemporaryDirectory { directory in
            let store = HistoryStore(directory: directory, retentionLimit: { 500 })
            store.record(entry("{ }"))
            store.record(entry("{ type: 'checkout' }", namespace: events))

            XCTAssertEqual(store.entries.count, 2)
            XCTAssertEqual(store.entries(for: orders).count, 1)
            XCTAssertEqual(store.entries(for: events).count, 1)

            let reloaded = HistoryStore(directory: directory, retentionLimit: { 500 })
            XCTAssertEqual(reloaded.entries.count, 2)
            XCTAssertEqual(reloaded.entries[0].namespace, events, "newest first")
        }
    }

    func testRetentionCapsHistory() {
        TestEnv.withTemporaryDirectory { directory in
            let store = HistoryStore(directory: directory, retentionLimit: { 3 })
            for index in 0..<10 { store.record(entry("{ page: \(index) }")) }
            XCTAssertEqual(store.entries.count, 3)
            XCTAssertEqual(store.entries[0].filterText, "{ page: 9 }")
        }
    }

    func testUnlimitedRetentionKeepsEverything() {
        TestEnv.withTemporaryDirectory { directory in
            let store = HistoryStore(directory: directory, retentionLimit: { HistoryRetentionSetting.unlimited.limit })
            for index in 0..<25 { store.record(entry("{ page: \(index) }")) }
            XCTAssertEqual(store.entries.count, 25)
        }
    }

    func testRepeatingAQueryMovesItToTheTop() {
        TestEnv.withTemporaryDirectory { directory in
            let store = HistoryStore(directory: directory, retentionLimit: { 500 })
            store.record(entry("{ a: 1 }"))
            store.record(entry("{ b: 2 }"))
            store.record(entry("{ a: 1 }"))
            XCTAssertEqual(store.entries.count, 2)
            XCTAssertEqual(store.entries[0].filterText, "{ a: 1 }")
        }
    }

    func testApplyRetentionAfterASettingsChange() {
        TestEnv.withTemporaryDirectory { directory in
            var limit: Int? = 500
            let store = HistoryStore(directory: directory, retentionLimit: { limit })
            for index in 0..<10 { store.record(entry("{ page: \(index) }")) }
            XCTAssertEqual(store.entries.count, 10)
            limit = 4
            store.applyRetention()
            XCTAssertEqual(store.entries.count, 4)
            XCTAssertEqual(HistoryStore(directory: directory, retentionLimit: { 4 }).entries.count, 4)
        }
    }

    func testSavedQueriesPinAndScope() {
        TestEnv.withTemporaryDirectory { directory in
            let store = HistoryStore(directory: directory, retentionLimit: { 500 })
            store.record(entry("{ status: 'shipped' }"))
            let pinned = store.pin(store.entries[0], name: "Shipped")
            XCTAssertEqual(store.savedQueries.count, 1)
            XCTAssertEqual(store.savedQueries(for: orders).map(\.name), ["Shipped"])
            XCTAssertTrue(store.savedQueries(for: events).isEmpty)

            let global = SavedQuery(name: "Everything", namespace: nil, filterText: "{ }")
            store.upsertSavedQuery(global)
            XCTAssertEqual(store.savedQueries(for: events).map(\.name), ["Everything"])

            store.removeSavedQuery(id: pinned.id)
            XCTAssertEqual(store.savedQueries.map(\.name), ["Everything"])

            let reloaded = HistoryStore(directory: directory, retentionLimit: { 500 })
            XCTAssertEqual(reloaded.savedQueries.map(\.name), ["Everything"])
        }
    }

    func testClearing() {
        TestEnv.withTemporaryDirectory { directory in
            let store = HistoryStore(directory: directory, retentionLimit: { 500 })
            store.record(entry("{ a: 1 }"))
            store.record(entry("{ b: 2 }", namespace: events))
            store.clearHistory(for: orders)
            XCTAssertEqual(store.entries.map(\.namespace), [events])
            store.clearAllHistory()
            XCTAssertTrue(store.entries.isEmpty)
            XCTAssertTrue(HistoryStore(directory: directory, retentionLimit: { 500 }).entries.isEmpty)
        }
    }

    func testOptionsSummaryReadsLikeTheQueryBar() {
        let options = QueryOptionsSnapshot(sortText: "{ placedAt: -1 }", skip: 50, limit: 50)
        XCTAssertEqual(options.summary, "sort { placedAt: -1 } · skip 50 · limit 50")
    }
}

// MARK: - Self-tests

/// Runs the `models` self-test suite through the real runner, against the live servers and the
/// real Keychain. `swift run Kalki --selftest models` executes exactly these cases once the
/// wave integrator adds `ModelsSelfTests.cases` to `Support/Registry.swift`.
final class ModelsSelfTestSuiteTests: XCTestCase {

    func testSelfTestSuitePassesAgainstLiveServers() async {
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            ModelsSelfTests.cases,
            area: ModelsSelfTests.area,
            emit: { line in
                lines.append(line)
                print(line)
            }
        )
        XCTAssertEqual(report.total, ModelsSelfTests.cases.count)
        XCTAssertTrue(
            report.allPassed,
            "self-test failures:\n" + report.failures.map { "\($0.id): \($0.failureText ?? "")" }
                .joined(separator: "\n")
        )
    }
}

// MARK: - Smoke steps

/// The model smoke steps run inside the booted app once registered; here they are executed
/// directly so their behaviour is proven now.
@MainActor
final class ModelsSmokeStepTests: XCTestCase {

    func testSmokeStepsPass() async throws {
        XCTAssertFalse(ModelsSmokeSteps.cases.isEmpty)
        for step in ModelsSmokeSteps.cases {
            do {
                try await step.run()
            } catch {
                XCTFail("smoke step \(step.name) failed: \(error)")
            }
        }
    }
}

// MARK: - Snapshots

@MainActor
final class ModelsSnapshotTests: XCTestCase {

    /// Renders every model state into `.artifacts/snapshots`, exactly as
    /// `swift run Kalki --snapshot .artifacts/snapshots` will once the integrator registers
    /// `ModelsSnapshots.cases`, and asserts the pixels are real.
    func testEveryModelStateRendersNonBlankPixels() throws {
        XCTAssertEqual(Set(ModelsSnapshots.cases.map(\.name)).count, ModelsSnapshots.cases.count)

        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".artifacts/snapshots", isDirectory: true)

        for snapshot in ModelsSnapshots.cases {
            let data = try SnapshotRunner.renderPNG(snapshot)
            let pixels = try SnapshotRunner.inspect(imageData: data)
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name) rendered blank")
            XCTAssertGreaterThan(pixels.distinctColors, 4, "\(snapshot.name) looks empty")

            let url = try SnapshotRunner.write(snapshot, to: directory)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            print("snapshot written: \(url.path)")
        }
    }
}
