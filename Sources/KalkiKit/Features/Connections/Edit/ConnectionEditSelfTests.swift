import Foundation

// MARK: - Probe

/// The one place the self-tests, snapshots and unit tests build a form and run a live test, so
/// every harness exercises exactly the code the sheet runs.
enum ConnectionEditProbe {

    /// Connection strings whose round trip through the form must be byte-exact.
    static let roundTripURIs: [String] = [
        DevServers.standalone,
        DevServers.replicaSet,
        DevServers.authRoot,
        DevServers.authReader,
        DevServers.authMissingCredentials,
        DevServers.refused,
        DevServers.timingOut,
        DevServers.badDNS,
        // The design's own string (2d), plus the shapes CONN-4 calls out by name.
        "mongodb+srv://app_rw:s3cr3t@db-stg.acme.io/?replicaSet=rs0&readPreference=secondaryPreferred",
        "mongodb://app_rw:p%40ss%3Aword%2F1@db1.acme.io:27017,db2.acme.io:27018/shop?replicaSet=rs0&tls=true&authSource=admin&appName=Kalki",
        "mongodb://127.0.0.1:27017/playground?readPreference=nearest&connectTimeoutMS=2500&socketTimeoutMS=45000&retryWrites=false&w=majority",
    ]

    /// Builds the form the sheet would hold for `uri`.
    static func form(
        uri: String,
        name: String = "probe",
        environment: ConnectionEnvironment = .none,
        connectTimeoutMS: Int? = nil,
        tls: Bool = false
    ) throws -> ConnectionForm {
        var form = ConnectionForm(name: name, environment: environment)
        try form.apply(connectionString: uri)
        if let connectTimeoutMS { form.connectTimeoutText = String(connectTimeoutMS) }
        if tls { form.tlsEnabled = true }
        return form
    }

    /// Runs the real CONN-5 probe for a form and maps it exactly as the sheet does.
    static func run(_ form: ConnectionForm) async -> (state: ConnectionTestState, result: TestResult) {
        var phases: [TestPhase] = []
        let result = await runCapturingPhases(form, phases: &phases)
        return (state(for: result, form: form), result)
    }

    /// Same as ``run(_:)`` but also reports the phases the runner announced while it worked.
    static func runReportingPhases(
        _ form: ConnectionForm
    ) async -> (state: ConnectionTestState, result: TestResult, phases: [TestPhase]) {
        var phases: [TestPhase] = []
        let result = await runCapturingPhases(form, phases: &phases)
        return (state(for: result, form: form), result, phases)
    }

    private static func runCapturingPhases(_ form: ConnectionForm, phases: inout [TestPhase]) async -> TestResult {
        let collector = PhaseCollector()
        let result = await ConnectionTestRunner.run(
            target: form.testTarget,
            secret: form.password.isEmpty ? nil : form.password,
            hosts: form.hostRows.compactMap(\.entry),
            isSRV: form.isSRV,
            onPhase: { collector.append($0.phase) }
        )
        phases = collector.phases
        return result
    }

    static func state(for result: TestResult, form: ConnectionForm) -> ConnectionTestState {
        ConnectionEditViewModel.state(
            for: result,
            hostsSummary: form.hostsSummary,
            username: form.username,
            mechanismLabel: form.mechanismLabel,
            connectTimeoutMS: form.testTarget.connectTimeoutMS
        )
    }

    /// Thread-safe accumulator: the phase callback fires from the runner's context.
    private final class PhaseCollector: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [TestPhase] = []

        func append(_ phase: TestPhase) {
            lock.lock()
            defer { lock.unlock() }
            if storage.last != phase { storage.append(phase) }
        }

        var phases: [TestPhase] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    // MARK: Convenience accessors used by assertions

    static func failure(_ state: ConnectionTestState) -> ConnectionTestFailure? {
        if case .failure(let failure) = state { return failure }
        return nil
    }

    static func success(_ state: ConnectionTestState) -> ConnectionTestSuccess? {
        if case .success(let success) = state { return success }
        return nil
    }
}

// MARK: - Self-tests

/// End-to-end proof of the edit sheet against the live servers in ORCHESTRATION §5.
///
/// Run with `swift run Kalki --selftest connection-edit`.
/// Register with `+ ConnectionEditSelfTests.cases` in `Support/Registry.swift`.
enum ConnectionEditSelfTests {

    static let area = "connection-edit"

    static var cases: [SelfTestCase] {
        syncCases + testConnectionCases + capabilityCases + persistenceCases
    }

    // MARK: Driver capability gating (GAPS.md §1.2 / §1.3)

    private static var capabilityCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "capability-table-matches-the-bundled-driver") {
                for method in AuthMethod.allCases {
                    let expected = (method == .none || method == .scramUserPass)
                    try expectEqual(
                        DriverCapabilities.supports(method),
                        expected,
                        "\(method.rawValue) capability"
                    )
                    try expectEqual(
                        DriverCapabilities.unavailabilityNote(for: method) == nil,
                        expected,
                        "\(method.rawValue) tooltip presence"
                    )
                    try expectEqual(
                        DriverCapabilities.connectionFailure(for: method) == nil,
                        expected,
                        "\(method.rawValue) pre-flight failure presence"
                    )
                }

                for feature in DriverCapabilities.TLSFeature.allCases {
                    let expected = (feature == .certificateAuthorityFile)
                    try expectEqual(
                        DriverCapabilities.supports(feature),
                        expected,
                        "\(feature.rawValue) capability"
                    )
                }
            },

            // The gate has to fire *before* the network, and the same form has to still work
            // once the mechanism is one the driver can perform — proven against the live server.
            SelfTestCase.mainActor(area: area, name: "unsupported-mechanism-fails-before-the-server") {
                let model = ConnectionEditViewModel(
                    request: ConnectionEditRequest(profile: nil, prefilledURI: DevServers.standalone)
                )
                model.binding(\.name).wrappedValue = "x509-probe"
                model.binding(\.authMethod).wrappedValue = .x509

                let warning = try expectUnwrap(model.authCapabilityWarning, "no capability banner")
                try expect(warning.contains("X.509"), "banner: \(warning)")
                try expect(
                    warning.contains(DriverCapabilities.fallbackMethod.title),
                    "the banner must name a method that works, got: \(warning)"
                )

                let started = Date()
                model.runTest()
                let elapsed = Date().timeIntervalSince(started) * 1000
                let failure = try expectUnwrap(
                    ConnectionEditProbe.failure(model.test),
                    "expected an immediate failure, got \(model.test)"
                )
                try expect(failure.headline.contains("X.509"), "headline: \(failure.headline)")
                try expect(
                    failure.details.contains("MONGODB-X509"),
                    "the raw details must name the mechanism, got: \(failure.details)"
                )
                try expect(!failure.isRetryable, "retrying an unimplemented mechanism cannot help")
                try expect(elapsed < 250, "the gate took \(Int(elapsed)) ms — it hit the network")

                // Same host, a mechanism the driver has: still a real, successful connection.
                model.binding(\.authMethod).wrappedValue = .none
                try expect(model.authCapabilityWarning == nil, "banner survived the fix")
                let (state, _) = await ConnectionEditProbe.run(model.form)
                try expect(
                    ConnectionEditProbe.success(state) != nil,
                    "the same form should connect once the mechanism is supported, got \(state)"
                )
            },

            SelfTestCase(area: area, name: "tls-gating-spares-the-ca-file") {
                var form = try ConnectionEditProbe.form(uri: DevServers.standalone, tls: true)
                try expect(
                    DriverCapabilities.ignoredTLSSettings(in: form).isEmpty,
                    "an untouched TLS tab must not be nagged about"
                )

                form.tlsCAPath = "/etc/ssl/ca.pem"
                try expect(
                    DriverCapabilities.ignoredTLSSettings(in: form).isEmpty,
                    "the CA file is honoured (Connection.swift:206) and must not be flagged"
                )

                form.tlsCertificatePath = "/etc/ssl/client.pem"
                form.tlsKeyPath = "/etc/ssl/client.key"
                form.keyPassphrase = "secret"
                form.tlsAllowInvalidCertificates = true
                try expectEqual(
                    DriverCapabilities.ignoredTLSSettings(in: form),
                    [.clientCertificate, .clientKey, .clientKeyPassphrase, .allowInvalidCertificates],
                    "ignored TLS settings"
                )

                let warning = try expectUnwrap(
                    DriverCapabilities.warning(forIgnored: DriverCapabilities.ignoredTLSSettings(in: form)),
                    "no TLS banner"
                )
                try expect(warning.contains("CA file"), "the banner must say what still works: \(warning)")

                // Turning TLS off leaves nothing to be misled about.
                form.tlsEnabled = false
                try expect(
                    DriverCapabilities.ignoredTLSSettings(in: form).isEmpty,
                    "TLS off should raise no TLS warning"
                )
            },
        ]
    }

    // MARK: String ⇄ form

    private static var syncCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "string-form-round-trip-is-lossless") {
                for text in ConnectionEditProbe.roundTripURIs {
                    let form = try ConnectionEditProbe.form(uri: text)
                    try expectEqual(form.resolvedConnectionString, text, "round trip of \(text)")
                }
            },

            SelfTestCase(area: area, name: "string-edit-repopulates-every-form-field") {
                let text = "mongodb+srv://app_rw:s3cr3t@db-stg.acme.io/shop"
                    + "?replicaSet=rs0&readPreference=secondaryPreferred&authSource=admin"
                    + "&authMechanism=SCRAM-SHA-256&tls=true&connectTimeoutMS=2500&retryWrites=false"
                let form = try ConnectionEditProbe.form(uri: text)

                try expect(form.isSRV, "srv flag not derived")
                try expectEqual(form.hostRows.count, 1, "host count")
                try expectEqual(form.hostRows[0].host, "db-stg.acme.io", "host")
                try expectEqual(form.username, "app_rw", "username")
                try expectEqual(form.password, "s3cr3t", "password lifted out of the string")
                try expectEqual(form.defaultDatabase, "shop", "default database")
                try expectEqual(form.replicaSet, "rs0", "replica set")
                try expectEqual(form.readPreference, .secondaryPreferred, "read preference")
                try expectEqual(form.authDatabase, "admin", "auth database")
                try expectEqual(form.authMethod, .scramUserPass, "auth method")
                try expectEqual(form.authMechanism, .scramSHA256, "auth mechanism")
                try expect(form.tlsEnabled, "tls flag")
                try expectEqual(form.connectTimeoutText, "2500", "connect timeout")
                try expectEqual(form.extraOptionsDraft, "retryWrites=false", "unmodelled option kept")
            },

            SelfTestCase(area: area, name: "form-edit-rebuilds-the-string") {
                var form = try ConnectionEditProbe.form(uri: DevServers.standalone)
                form.name = "acme-staging"
                form.username = "app_rw"
                form.password = "s3cr3t"
                form.authMechanism = .scramSHA256
                form.authDatabase = "admin"
                form.replicaSet = "rs0"
                form.readPreference = .secondaryPreferred
                form.defaultDatabase = "shop"

                try expectEqual(
                    form.resolvedConnectionString,
                    "mongodb://app_rw:s3cr3t@127.0.0.1:27017/shop"
                        + "?authMechanism=SCRAM-SHA-256&authSource=admin&replicaSet=rs0"
                        + "&readPreference=secondaryPreferred",
                    "rebuilt string"
                )
                try expectEqual(
                    form.storedConnectionString,
                    "mongodb://app_rw@127.0.0.1:27017/shop"
                        + "?authMechanism=SCRAM-SHA-256&authSource=admin&replicaSet=rs0"
                        + "&readPreference=secondaryPreferred",
                    "stored string must carry no password (CONN-6)"
                )
                try expect(
                    form.displayConnectionString.contains(MongoURI.passwordMask),
                    "display string does not mask the password: \(form.displayConnectionString)"
                )
            },

            SelfTestCase(area: area, name: "editing-the-masked-string-keeps-the-secret") {
                var form = try ConnectionEditProbe.form(uri: DevServers.authRoot)
                try expectEqual(form.password, "kalki-pw", "password lifted from the URI")

                // The user edits something else in the field; the password is still the mask.
                let edited = form.displayConnectionString.replacingOccurrences(
                    of: "authSource=admin",
                    with: "authSource=admin&appName=Kalki"
                )
                try form.apply(connectionString: edited)
                try expectEqual(form.password, "kalki-pw", "secret survived a masked edit")
                try expectEqual(form.appName, "Kalki", "appName picked up from the edit")
            },

            SelfTestCase.mainActor(area: area, name: "parse-error-keeps-the-last-good-form") {
                let model = ConnectionEditViewModel(
                    request: ConnectionEditRequest(profile: nil, prefilledURI: DevServers.replicaSet)
                )
                try expectEqual(model.form.hostRows.count, 3, "seeded host count")
                try expectEqual(model.form.replicaSet, "rs0", "seeded replica set")

                model.applyConnectionString("mongodb://127.0.0.1:2701x/shop")
                let error = try expectUnwrap(model.connectionStringError, "parse error")
                try expect(error.message.contains("port"), "unexpected message: \(error.message)")
                try expectEqual(model.form.hostRows.count, 3, "form was destroyed by a bad string")
                try expectEqual(model.form.replicaSet, "rs0", "form lost its replica set")
                try expect(!model.canSave, "Save stayed enabled with an unparseable string")

                model.applyConnectionString(DevServers.standalone)
                try expect(model.connectionStringError == nil, "error not cleared after a good string")
                try expectEqual(model.form.hostRows.count, 1, "form did not follow the good string")
            },

            SelfTestCase.mainActor(area: area, name: "extra-parameters-round-trip-through-the-editor") {
                let model = ConnectionEditViewModel(request: ConnectionEditRequest(profile: nil))
                model.applyConnectionString(
                    "mongodb://127.0.0.1:27017/?replicaSet=rs0&retryWrites=false&w=majority"
                )
                try expectEqual(model.form.extraOptionsDraft, "retryWrites=false\nw=majority", "draft")

                model.extraOptionsBinding.wrappedValue = "retryWrites=false\nw=1\njournal=true"
                try expectEqual(
                    model.form.resolvedConnectionString,
                    "mongodb://127.0.0.1:27017/?replicaSet=rs0&retryWrites=false&w=1&journal=true",
                    "edited parameters did not reach the string"
                )
                try expect(model.form.extraOptionsError == nil, "unexpected parameter error")

                model.extraOptionsBinding.wrappedValue = "retryWrites=false\nnonsense"
                try expect(model.form.extraOptionsError != nil, "malformed parameter line not reported")
                try expect(!model.canSave, "Save enabled with a malformed parameter line")
            },
        ]
    }

    // MARK: Live connection tests (CONN-5)

    private static var testConnectionCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "test-succeeds-against-the-standalone-server") {
                let form = try ConnectionEditProbe.form(uri: DevServers.standalone, name: "local-dev")
                let (state, result, phases) = await ConnectionEditProbe.runReportingPhases(form)
                let success = try expectUnwrap(
                    ConnectionEditProbe.success(state),
                    "expected success, got \(state)"
                )
                try expectEqual(result.phaseReached, .finished, "phase reached")
                try expectEqual(success.topology, .standalone, "topology")
                try expect(!success.version.isEmpty, "server version was empty")
                try expect(success.elapsedMS > 0, "elapsed time was not measured")
                try expect(
                    success.pillText.hasPrefix("MongoDB \(success.version)"),
                    "pill text: \(success.pillText)"
                )
                try expect(
                    phases == [.resolving, .connecting, .authenticating],
                    "phases reported: \(phases.map(\.rawValue))"
                )
            },

            SelfTestCase(area: area, name: "test-reports-rs0-with-three-members") {
                let form = try ConnectionEditProbe.form(uri: DevServers.replicaSet, name: "rs0")
                let (state, _) = await ConnectionEditProbe.run(form)
                let success = try expectUnwrap(
                    ConnectionEditProbe.success(state),
                    "expected success, got \(state)"
                )
                try expectEqual(success.topology, .replicaSet, "topology")
                try expectEqual(success.setName, "rs0", "replica set name")
                try expectEqual(success.memberCount, 3, "member count")
                try expect(
                    success.pillText.contains("rs0 (3 members)"),
                    "pill text: \(success.pillText)"
                )
            },

            SelfTestCase(area: area, name: "test-succeeds-with-correct-credentials") {
                let form = try ConnectionEditProbe.form(uri: DevServers.authRoot, name: "auth-root")
                let (state, _) = await ConnectionEditProbe.run(form)
                let success = try expectUnwrap(
                    ConnectionEditProbe.success(state),
                    "expected success, got \(state)"
                )
                try expect(!success.version.isEmpty, "server version was empty")
            },

            SelfTestCase(area: area, name: "test-classifies-a-wrong-password-as-auth") {
                var form = try ConnectionEditProbe.form(uri: DevServers.authRoot, name: "auth-wrong")
                form.password = "definitely-not-the-password"
                form.authMechanism = .scramSHA256
                let (state, result) = await ConnectionEditProbe.run(form)
                let failure = try expectUnwrap(
                    ConnectionEditProbe.failure(state),
                    "expected failure, got \(state)"
                )
                try expectEqual(failure.headline, "Authentication failed", "headline")
                try expect(
                    failure.continuation.contains("kalki") && failure.continuation.contains("SCRAM-SHA-256"),
                    "continuation: \(failure.continuation)"
                )
                try expect(
                    failure.cause.contains("Server reached in"),
                    "cause: \(failure.cause)"
                )
                try expect(!failure.details.isEmpty, "raw details missing")
                try expectEqual(result.phaseReached, .authenticating, "phase reached")
            },

            SelfTestCase(area: area, name: "test-classifies-missing-credentials-as-auth") {
                let form = try ConnectionEditProbe.form(
                    uri: DevServers.authMissingCredentials,
                    name: "auth-none"
                )
                let (state, _) = await ConnectionEditProbe.run(form)
                let failure = try expectUnwrap(
                    ConnectionEditProbe.failure(state),
                    "expected failure, got \(state)"
                )
                try expectEqual(failure.headline, "Authentication failed", "headline")
                try expect(
                    failure.continuation.contains("no credentials"),
                    "continuation: \(failure.continuation)"
                )
            },

            SelfTestCase(area: area, name: "test-classifies-a-refused-port-as-network") {
                let form = try ConnectionEditProbe.form(uri: DevServers.refused, name: "refused")
                let (state, result) = await ConnectionEditProbe.run(form)
                let failure = try expectUnwrap(
                    ConnectionEditProbe.failure(state),
                    "expected failure, got \(state)"
                )
                try expectEqual(failure.headline, "Network unreachable", "headline")
                try expect(
                    failure.cause.localizedCaseInsensitiveContains("refused"),
                    "cause: \(failure.cause)"
                )
                try expectEqual(result.phaseReached, .connecting, "phase reached")
            },

            SelfTestCase(area: area, name: "test-classifies-an-unresolvable-host-as-network") {
                let form = try ConnectionEditProbe.form(uri: DevServers.badDNS, name: "bad-dns")
                let (state, _) = await ConnectionEditProbe.run(form)
                let failure = try expectUnwrap(
                    ConnectionEditProbe.failure(state),
                    "expected failure, got \(state)"
                )
                try expectEqual(failure.headline, "Network unreachable", "headline")
                try expect(
                    failure.cause.localizedCaseInsensitiveContains("resolve"),
                    "DNS failures must say so, got: \(failure.cause)"
                )
                try expect(
                    failure.continuation.contains("nope.invalid"),
                    "continuation: \(failure.continuation)"
                )
            },

            SelfTestCase(area: area, name: "test-classifies-a-black-holed-route-as-timeout") {
                let form = try ConnectionEditProbe.form(
                    uri: DevServers.timingOut,
                    name: "timeout",
                    connectTimeoutMS: 2000
                )
                let (state, result) = await ConnectionEditProbe.run(form)
                let failure = try expectUnwrap(
                    ConnectionEditProbe.failure(state),
                    "expected failure, got \(state)"
                )
                try expectEqual(failure.headline, "Timed out", "headline")
                try expect(
                    failure.continuation.contains("2000 ms"),
                    "the timeout copy must quote the budget, got: \(failure.continuation)"
                )
                try expect(result.elapsedMS >= 1500, "returned too fast to be a real timeout: \(result.elapsedMS) ms")
            },

            SelfTestCase(area: area, name: "test-classifies-tls-against-a-plaintext-server") {
                let form = try ConnectionEditProbe.form(
                    uri: DevServers.standalone,
                    name: "tls-mismatch",
                    connectTimeoutMS: 4000,
                    tls: true
                )
                try expect(
                    form.resolvedConnectionString.contains("tls=true"),
                    "tls flag missing from \(form.resolvedConnectionString)"
                )
                let (state, _) = await ConnectionEditProbe.run(form)
                let failure = try expectUnwrap(
                    ConnectionEditProbe.failure(state),
                    "expected failure, got \(state)"
                )
                try expectEqual(failure.headline, "TLS error", "headline")
                try expect(!failure.details.isEmpty, "raw TLS error missing")
            },

            SelfTestCase.mainActor(area: area, name: "test-can-be-cancelled-back-to-idle") {
                let model = ConnectionEditViewModel(
                    request: ConnectionEditRequest(profile: nil, prefilledURI: DevServers.timingOut)
                )
                model.binding(\.connectTimeoutText).wrappedValue = "8000"
                model.runTest()
                try expect(model.test.isRunning, "test did not start")
                model.cancelTest()
                try expectEqual(model.test, .idle, "cancel did not return the row to idle")
            },

            SelfTestCase.mainActor(area: area, name: "changing-the-form-clears-a-stale-result") {
                let model = ConnectionEditViewModel(
                    request: ConnectionEditRequest(profile: nil, prefilledURI: DevServers.standalone)
                )
                let (_, result) = await ConnectionEditProbe.run(model.form)
                model.apply(
                    result: result,
                    hostsSummary: model.form.hostsSummary,
                    username: model.form.username,
                    mechanismLabel: model.form.mechanismLabel,
                    connectTimeoutMS: 10_000
                )
                try expect(!model.test.isRunning, "test should have finished")
                try expect(model.test != .idle, "a finished test should leave a result on screen")

                model.binding(\.name).wrappedValue = "renamed"
                try expectEqual(model.test, .idle, "a form edit must invalidate the last result")
            },
        ]
    }

    // MARK: Save (CONN-6)

    private static var persistenceCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "save-writes-the-profile-without-the-password") {
                let previousService = KeychainVault.serviceName
                KeychainVault.serviceName = "com.kalkidb.secrets.connection-edit-selftest"
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("kalki-selftest-connection-edit-\(UUID().uuidString)")
                defer {
                    KeychainVault.deleteAll()
                    KeychainVault.serviceName = previousService
                    try? FileManager.default.removeItem(at: directory)
                }

                let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
                let secrets = SecretsStore()
                let model = ConnectionEditViewModel(
                    request: ConnectionEditRequest(profile: nil, prefilledURI: DevServers.authRoot),
                    profiles: store,
                    secrets: secrets,
                    toasts: ToastCenter(),
                    confirms: ConfirmCenter()
                )
                model.binding(\.name).wrappedValue = "auth-root"
                model.binding(\.environment).wrappedValue = .staging

                try expect(model.isDirty, "form should be dirty after edits")
                try expect(model.canSave, "Save blocked: \(model.saveBlockedReason ?? "-")")
                try expect(model.save(), "save returned false")

                let saved = try expectUnwrap(store.profiles.first, "profile not stored")
                try expectEqual(saved.name, "auth-root", "name")
                try expectEqual(saved.environment, .staging, "environment")
                try expectEqual(saved.username, "kalki", "username")
                try expect(
                    !saved.uriString.contains("kalki-pw"),
                    "the stored URI leaked the password: \(saved.uriString)"
                )

                let fileText = String(decoding: try Data(contentsOf: store.fileURL), as: UTF8.self)
                try expect(
                    !fileText.contains("kalki-pw"),
                    "connections.json contains the password"
                )
                try expectEqual(
                    secrets.secret(profileID: saved.id, field: .password),
                    "kalki-pw",
                    "password missing from the Keychain"
                )
                try expect(!model.isDirty, "form still dirty after a save")

                // And the saved profile really connects.
                let session = MongoSession(profile: saved, secret: secrets.secret(profileID: saved.id))
                let result = await session.test()
                await session.disconnect()
                try expect(result.succeeded, "the saved profile did not connect: \(String(describing: result.error))")
            },

            // Gating the UI must not gate the *data*. A profile carrying a mechanism and TLS
            // material the driver cannot use has to survive save → reload → save byte for byte,
            // or the honest warning turns into silent data loss (GAPS.md §1.2).
            SelfTestCase.mainActor(area: area, name: "an-unsupported-profile-round-trips-unchanged") {
                let previousService = KeychainVault.serviceName
                KeychainVault.serviceName = "com.kalkidb.secrets.connection-edit-selftest-x509"
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("kalki-selftest-connection-edit-\(UUID().uuidString)")
                defer {
                    KeychainVault.deleteAll()
                    KeychainVault.serviceName = previousService
                    try? FileManager.default.removeItem(at: directory)
                }

                let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
                let secrets = SecretsStore()
                let model = ConnectionEditViewModel(
                    request: ConnectionEditRequest(profile: nil, prefilledURI: DevServers.standalone),
                    profiles: store,
                    secrets: secrets,
                    toasts: ToastCenter(),
                    confirms: ConfirmCenter()
                )
                model.binding(\.name).wrappedValue = "acme-mtls"
                model.binding(\.authMethod).wrappedValue = .x509
                model.binding(\.tlsEnabled).wrappedValue = true
                model.binding(\.tlsCAPath).wrappedValue = "/etc/ssl/acme-ca.pem"
                model.binding(\.tlsCertificatePath).wrappedValue = "/etc/ssl/acme-client.pem"
                model.binding(\.tlsKeyPath).wrappedValue = "/etc/ssl/acme-client.key"
                model.binding(\.tlsAllowInvalidCertificates).wrappedValue = true

                try expect(
                    model.canSave,
                    "an unsupported mechanism must not block Save: \(model.saveBlockedReason ?? "-")"
                )
                try expect(model.save(), "save returned false")

                let saved = try expectUnwrap(store.profiles.first, "profile not stored")
                try expectEqual(saved.authMethod, .x509, "stored auth method")
                try expectEqual(saved.tls.certificatePath, "/etc/ssl/acme-client.pem", "stored client cert")
                try expectEqual(saved.tls.keyPath, "/etc/ssl/acme-client.key", "stored client key")
                try expect(saved.tls.allowInvalidCertificates, "stored allow-invalid flag")

                // Reopen it the way the manager does, and save again without touching anything.
                let reopened = ConnectionEditViewModel(
                    request: ConnectionEditRequest(profile: saved),
                    profiles: store,
                    secrets: secrets,
                    toasts: ToastCenter(),
                    confirms: ConfirmCenter()
                )
                try expectEqual(reopened.form.authMethod, .x509, "reloaded auth method")
                try expect(!reopened.isDirty, "reloading an X.509 profile reported a change")
                try expect(reopened.authCapabilityWarning != nil, "reloaded profile lost its warning")

                let rebuilt = reopened.form.makeProfile()
                try expectEqual(rebuilt.uriString, saved.uriString, "URI round trip")
                try expectEqual(rebuilt.authMethod, saved.authMethod, "auth method round trip")
                try expectEqual(rebuilt.tls, saved.tls, "TLS configuration round trip")
            },

            SelfTestCase.mainActor(area: area, name: "closing-a-dirty-sheet-asks-before-discarding") {
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("kalki-selftest-connection-edit-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: directory) }

                let confirms = ConfirmCenter()
                let model = ConnectionEditViewModel(
                    request: ConnectionEditRequest(profile: nil, prefilledURI: DevServers.standalone),
                    profiles: ProfilesStore(directory: directory, purgesKeychainOnRemove: false),
                    secrets: SecretsStore(),
                    toasts: ToastCenter(),
                    confirms: confirms
                )

                // Clean sheet: closes straight away.
                let cleanClose = await model.requestClose()
                try expect(cleanClose, "a clean sheet must close without asking")
                try expect(confirms.current == nil, "a clean sheet raised a dialog")

                model.binding(\.name).wrappedValue = "dirty"
                let pending = Task { await model.requestClose() }
                try await Task.sleep(nanoseconds: 60_000_000)

                let request = try expectUnwrap(confirms.current, "no unsaved-changes dialog appeared")
                try expectEqual(request.style, .unsavedChanges, "dialog style")
                try expect(request.title.contains("dirty"), "dialog title: \(request.title)")
                confirms.resolve(.discard)

                let mayClose = await pending.value
                try expect(mayClose, "discard should allow the sheet to close")
            },

            SelfTestCase.mainActor(area: area, name: "editing-a-saved-profile-loads-every-field") {
                let previousService = KeychainVault.serviceName
                KeychainVault.serviceName = "com.kalkidb.secrets.connection-edit-selftest-load"
                defer {
                    KeychainVault.deleteAll()
                    KeychainVault.serviceName = previousService
                }

                let secrets = SecretsStore()
                var profile = ConnectionProfile(
                    name: "acme-staging",
                    uri: try MongoURI(parsing: DevServers.replicaSet),
                    environment: .staging
                )
                profile.colorTag = .amber
                profile.isFavorite = true
                profile.isReadOnly = true
                profile.group = "Acme"
                profile.ssh.isEnabled = true
                profile.ssh.host = "bastion.acme.io"
                profile.ssh.user = "deploy"
                secrets.set("keychain-secret", profileID: profile.id, field: .password)

                let model = ConnectionEditViewModel(
                    request: ConnectionEditRequest(profile: profile),
                    secrets: secrets,
                    toasts: ToastCenter(),
                    confirms: ConfirmCenter()
                )
                try expectEqual(model.form.name, "acme-staging", "name")
                try expectEqual(model.form.environment, .staging, "environment")
                try expectEqual(model.form.colorTag, .amber, "colour tag")
                try expectEqual(model.form.group, "Acme", "group")
                try expect(model.form.isFavorite, "favourite flag")
                try expect(model.form.isReadOnly, "read-only flag")
                try expectEqual(model.form.replicaSet, "rs0", "replica set")
                try expectEqual(model.form.hostRows.count, 3, "host rows")
                try expectEqual(model.form.ssh.host, "bastion.acme.io", "ssh host")
                try expectEqual(model.form.password, "keychain-secret", "password read from the Keychain")
                try expect(!model.isDirty, "a freshly loaded profile must not be dirty")
                try expect(!model.canSave, "Save enabled on an untouched sheet")

                // Round-trips back out unchanged.
                let rebuilt = model.form.makeProfile()
                try expectEqual(rebuilt.id, profile.id, "profile identity")
                try expectEqual(rebuilt.uriString, profile.uriString, "URI round trip through the form")
            },
        ]
    }
}
