import Foundation
import XCTest

@testable import KalakiKit

// MARK: - String ⇄ form (CONN-4)

final class ConnectionFormSyncTests: XCTestCase {

    func testEveryProbeURIRoundTripsByteExactly() throws {
        for text in ConnectionEditProbe.roundTripURIs {
            let form = try ConnectionEditProbe.form(uri: text)
            XCTAssertEqual(form.resolvedConnectionString, text, "round trip changed \(text)")
        }
    }

    func testMultiHostURIBecomesHostRows() throws {
        let form = try ConnectionEditProbe.form(uri: DevServers.replicaSet)
        XCTAssertEqual(form.hostRows.count, 3)
        XCTAssertEqual(form.hostRows.map(\.host), ["127.0.0.1", "127.0.0.1", "127.0.0.1"])
        XCTAssertEqual(form.hostRows.map(\.port), ["27018", "27019", "27020"])
        XCTAssertEqual(form.replicaSet, "rs0")
        XCTAssertFalse(form.isSRV)
        XCTAssertEqual(form.hostsSummary, "127.0.0.1:27018, 127.0.0.1:27019, 127.0.0.1:27020")
    }

    func testSRVURIKeepsASingleHostAndNoPort() throws {
        let form = try ConnectionEditProbe.form(
            uri: "mongodb+srv://app_rw:s3cr3t@db-stg.acme.io/?replicaSet=rs0&readPreference=secondaryPreferred"
        )
        XCTAssertTrue(form.isSRV)
        XCTAssertEqual(form.hostRows.count, 1)
        XCTAssertEqual(form.hostRows[0].port, "")
        XCTAssertEqual(form.username, "app_rw")
        XCTAssertEqual(form.password, "s3cr3t")
        XCTAssertEqual(form.readPreference, .secondaryPreferred)
    }

    func testPercentEncodedPasswordSurvivesTheRoundTrip() throws {
        let text = "mongodb://app_rw:p%40ss%3Aword%2F1@db1.acme.io:27017/shop?authSource=admin"
        let form = try ConnectionEditProbe.form(uri: text)
        XCTAssertEqual(form.password, "p@ss:word/1", "password was not decoded")
        XCTAssertEqual(form.resolvedConnectionString, text, "password was not re-encoded identically")
        XCTAssertFalse(form.storedConnectionString.contains("p%40ss"), "stored URI leaked the password")
    }

    func testOptionOrderAndUnknownKeysArePreserved() throws {
        let text = "mongodb://127.0.0.1:27017/?zeta=1&replicaSet=rs0&alpha=2&retryWrites=false"
        var form = try ConnectionEditProbe.form(uri: text)
        XCTAssertEqual(form.resolvedConnectionString, text)
        XCTAssertEqual(form.extraOptionsDraft, "zeta=1\nalpha=2\nretryWrites=false")

        // Editing a modelled field must not reorder anything.
        form.replicaSet = "rs1"
        XCTAssertEqual(
            form.resolvedConnectionString,
            "mongodb://127.0.0.1:27017/?zeta=1&replicaSet=rs1&alpha=2&retryWrites=false"
        )
    }

    func testCaseInsensitiveOptionKeysAreRecognised() throws {
        let form = try ConnectionEditProbe.form(uri: "mongodb://h:27017/?REPLICASET=rs0&TLS=true")
        XCTAssertEqual(form.replicaSet, "rs0")
        XCTAssertTrue(form.tlsEnabled)
        XCTAssertEqual(form.extraOptionsDraft, "", "modelled keys must not leak into the raw editor")
    }

    func testDisplayStringMasksThePasswordAndReapplyingItKeepsTheSecret() throws {
        var form = try ConnectionEditProbe.form(uri: DevServers.authRoot)
        XCTAssertEqual(form.password, "kalaki-pw")
        XCTAssertTrue(form.displayConnectionString.contains(MongoURI.passwordMask))
        XCTAssertFalse(form.displayConnectionString.contains("kalaki-pw"))

        try form.apply(connectionString: form.displayConnectionString)
        XCTAssertEqual(form.password, "kalaki-pw", "the mask overwrote the real password")
    }

    func testTypingANewPasswordIntoTheStringReplacesTheSecret() throws {
        var form = try ConnectionEditProbe.form(uri: DevServers.authRoot)
        try form.apply(connectionString: "mongodb://kalaki:brand-new@127.0.0.1:27021/?authSource=admin")
        XCTAssertEqual(form.password, "brand-new")
    }

    func testRemovingTheUserInfoClearsTheSecret() throws {
        var form = try ConnectionEditProbe.form(uri: DevServers.authRoot)
        try form.apply(connectionString: "mongodb://127.0.0.1:27021/?authSource=admin")
        XCTAssertEqual(form.password, "")
        XCTAssertEqual(form.username, "")
        XCTAssertEqual(form.authMethod, .none)
    }

    func testAuthMethodWritesTheMechanismOption() throws {
        var form = try ConnectionEditProbe.form(uri: "mongodb://user@127.0.0.1:27017/")
        XCTAssertEqual(form.authMethod, .scramUserPass)

        form.authMechanism = .scramSHA256
        XCTAssertTrue(form.resolvedConnectionString.contains("authMechanism=SCRAM-SHA-256"))

        form.authMethod = .x509
        XCTAssertTrue(form.resolvedConnectionString.contains("authMechanism=MONGODB-X509"))
        XCTAssertEqual(form.username, "", "X.509 takes its identity from the certificate")

        form.authMethod = .none
        XCTAssertFalse(form.resolvedConnectionString.contains("authMechanism"))
    }

    func testTLSToggleClearsItsDependentOptions() throws {
        var form = try ConnectionEditProbe.form(
            uri: "mongodb://h:27017/?tls=true&tlsAllowInvalidCertificates=true&tlsCAFile=/tmp/ca.pem"
        )
        XCTAssertTrue(form.tlsEnabled)
        XCTAssertTrue(form.tlsAllowInvalidCertificates)
        XCTAssertEqual(form.tlsCAPath, "/tmp/ca.pem")

        form.tlsEnabled = false
        XCTAssertEqual(form.resolvedConnectionString, "mongodb://h:27017/")
    }

    func testExtraParameterEditorRejectsMalformedLines() {
        let parsed = ConnectionForm.parse(extraOptions: "a=1\nnonsense\n=2\nb = 3 ")
        XCTAssertEqual(parsed.pairs.map(\.key), ["a", "b"])
        XCTAssertEqual(parsed.pairs.map(\.value), ["1", "3"])
        XCTAssertEqual(parsed.invalid, ["nonsense", "=2"])
    }

    func testValidationCoversNameHostsAndSSH() throws {
        var form = ConnectionForm()
        XCTAssertEqual(form.validationError, "Give the connection a name.")

        form.name = "local"
        XCTAssertNil(form.validationError)

        form.hostRows = [ConnectionHostRow(host: "h", port: "99999")]
        XCTAssertEqual(form.validationError, "Port 99999 is out of range — use 1 to 65535.")

        form.hostRows = [ConnectionHostRow(host: "h", port: "27017")]
        form.ssh.isEnabled = true
        XCTAssertEqual(form.validationError, "Enter the SSH tunnel host.")
        form.ssh.host = "bastion"
        XCTAssertEqual(form.validationError, "Enter the SSH tunnel user.")
        form.ssh.user = "deploy"
        XCTAssertNil(form.validationError)
    }

    func testProfileRoundTripsThroughTheForm() throws {
        var profile = ConnectionProfile(
            name: "acme-staging",
            uri: try MongoURI(parsing: DevServers.replicaSet),
            environment: .staging
        )
        profile.colorTag = .amber
        profile.group = "Acme"
        profile.isFavorite = true
        profile.isReadOnly = true
        profile.ssh = SSHConfiguration(isEnabled: true, host: "bastion.acme.io", port: 2222, user: "deploy")
        profile.tls.keyPath = "/tmp/client.key"

        let form = ConnectionForm(profile: profile)
        let rebuilt = form.makeProfile()

        XCTAssertEqual(rebuilt.id, profile.id)
        XCTAssertEqual(rebuilt.name, profile.name)
        XCTAssertEqual(rebuilt.environment, profile.environment)
        XCTAssertEqual(rebuilt.colorTag, profile.colorTag)
        XCTAssertEqual(rebuilt.group, profile.group)
        XCTAssertEqual(rebuilt.isFavorite, profile.isFavorite)
        XCTAssertEqual(rebuilt.isReadOnly, profile.isReadOnly)
        XCTAssertEqual(rebuilt.uriString, profile.uriString)
        XCTAssertEqual(rebuilt.advanced.replicaSet, "rs0")
        XCTAssertEqual(rebuilt.ssh, profile.ssh)
        XCTAssertEqual(rebuilt.tls.keyPath, "/tmp/client.key")
    }
}

// MARK: - Syntax colouring

final class ConnectionStringSyntaxTests: XCTestCase {

    func testSegmentsAlwaysReproduceTheInput() {
        for text in ConnectionEditProbe.roundTripURIs + ["", "not a uri", "mongodb://"] {
            let joined = ConnectionStringSyntax.segments(text).map(\.text).joined()
            XCTAssertEqual(joined, text, "segmentation lost characters in \(text)")
        }
    }

    func testDesignStringIsTintedLikeTheMockup() {
        let text = "mongodb+srv://app_rw:••••••••@db-stg.acme.io/?replicaSet=rs0&readPreference=secondaryPreferred"
        let segments = ConnectionStringSyntax.segments(text)
        XCTAssertEqual(segments.first { $0.token == .username }?.text, "app_rw")
        XCTAssertEqual(segments.first { $0.token == .password }?.text, "••••••••")
        XCTAssertEqual(
            segments.filter { $0.token == .optionValue }.map(\.text),
            ["rs0", "secondaryPreferred"]
        )
    }

    func testUnparseableTextComesBackPlain() {
        let segments = ConnectionStringSyntax.segments("mongodb:/broken")
        XCTAssertEqual(segments.count, 1)
        XCTAssertEqual(segments[0].token, .plain)
    }
}

// MARK: - Failure copy (CONN-5)

final class ConnectionTestCopyTests: XCTestCase {

    private func failure(_ error: KalakiError, username: String = "app_rw") -> ConnectionTestFailure {
        ConnectionTestFailure.make(
            error: error,
            phase: .authenticating,
            elapsedMS: 38,
            hostsSummary: "db-stg.acme.io:27017",
            username: username,
            mechanismLabel: "SCRAM-SHA-256",
            connectTimeoutMS: 10_000
        )
    }

    func testEachCauseGetsItsOwnCopy() {
        let auth = failure(.auth("bad creds"))
        XCTAssertEqual(auth.headline, "Authentication failed")
        XCTAssertTrue(auth.continuation.contains("app_rw"))
        XCTAssertTrue(auth.continuation.contains("SCRAM-SHA-256"))
        XCTAssertEqual(auth.cause, "Server reached in 38 ms — credentials or auth database are wrong.")

        let network = failure(.network("Connection refused — nothing is listening on that host and port."))
        XCTAssertEqual(network.headline, "Network unreachable")
        XCTAssertTrue(network.cause.contains("refused"))

        let timeout = failure(.timeout)
        XCTAssertEqual(timeout.headline, "Timed out")
        XCTAssertTrue(timeout.continuation.contains("10000 ms"))

        let tls = failure(.tls("handshake failed"))
        XCTAssertEqual(tls.headline, "TLS error")
        XCTAssertTrue(tls.cause.contains("handshake"))

        let headlines = Set([auth, network, timeout, tls].map(\.headline))
        XCTAssertEqual(headlines.count, 4, "CONN-5 requires four distinct headlines")
    }

    func testMissingCredentialsReadDifferentlyFromWrongOnes() {
        XCTAssertTrue(failure(.auth("x"), username: "").continuation.contains("no credentials"))
        XCTAssertTrue(failure(.auth("x")).continuation.contains("app_rw"))
    }

    func testCancelledResultsRenderAsIdleRatherThanAFailure() {
        let state = ConnectionEditViewModel.state(
            for: TestResult(succeeded: false, phaseReached: .connecting, elapsedMS: 5, error: .cancelled),
            hostsSummary: "h",
            username: "",
            mechanismLabel: "no auth",
            connectTimeoutMS: 10_000
        )
        XCTAssertEqual(state, .idle)
    }

    func testSuccessPillMatchesTheDesignFormat() {
        let info = ServerInfo(
            version: "8.0.4",
            topology: .replicaSet,
            setName: "rs0",
            hosts: ["a", "b", "c"],
            members: [
                ServerInfo.Member(host: "a", state: "PRIMARY"),
                ServerInfo.Member(host: "b", state: "SECONDARY"),
                ServerInfo.Member(host: "c", state: "SECONDARY"),
            ]
        )
        let success = ConnectionTestSuccess(info: info, elapsedMS: 42)
        XCTAssertEqual(success.pillText, "MongoDB 8.0.4 · rs0 (3 members) · 42 ms")
    }
}

// MARK: - Live connection tests (CONN-5, ORCHESTRATION §5)

final class ConnectionEditLiveTests: XCTestCase {

    func testStandaloneServerReportsItsVersion() async throws {
        let form = try ConnectionEditProbe.form(uri: DevServers.standalone)
        let (state, _) = await ConnectionEditProbe.run(form)
        let success = try XCTUnwrap(ConnectionEditProbe.success(state), "got \(state)")
        XCTAssertEqual(success.topology, .standalone)
        XCTAssertFalse(success.version.isEmpty)
    }

    func testReplicaSetReportsRS0WithThreeMembers() async throws {
        let form = try ConnectionEditProbe.form(uri: DevServers.replicaSet)
        let (state, _) = await ConnectionEditProbe.run(form)
        let success = try XCTUnwrap(ConnectionEditProbe.success(state), "got \(state)")
        XCTAssertEqual(success.setName, "rs0")
        XCTAssertEqual(success.memberCount, 3)
        XCTAssertTrue(success.pillText.contains("rs0 (3 members)"), success.pillText)
    }

    func testWrongPasswordIsAnAuthFailure() async throws {
        var form = try ConnectionEditProbe.form(uri: DevServers.authRoot)
        form.password = "definitely-not-the-password"
        let (state, _) = await ConnectionEditProbe.run(form)
        let failure = try XCTUnwrap(ConnectionEditProbe.failure(state), "got \(state)")
        XCTAssertEqual(failure.headline, "Authentication failed")
    }

    func testRefusedPortIsANetworkFailure() async throws {
        let form = try ConnectionEditProbe.form(uri: DevServers.refused)
        let (state, _) = await ConnectionEditProbe.run(form)
        let failure = try XCTUnwrap(ConnectionEditProbe.failure(state), "got \(state)")
        XCTAssertEqual(failure.headline, "Network unreachable")
    }

    func testUnresolvableHostIsANetworkFailure() async throws {
        let form = try ConnectionEditProbe.form(uri: DevServers.badDNS)
        let (state, _) = await ConnectionEditProbe.run(form)
        let failure = try XCTUnwrap(ConnectionEditProbe.failure(state), "got \(state)")
        XCTAssertEqual(failure.headline, "Network unreachable")
        XCTAssertTrue(failure.cause.localizedCaseInsensitiveContains("resolve"), failure.cause)
    }

    func testBlackHoledRouteTimesOut() async throws {
        let form = try ConnectionEditProbe.form(uri: DevServers.timingOut, connectTimeoutMS: 1500)
        let (state, result) = await ConnectionEditProbe.run(form)
        let failure = try XCTUnwrap(ConnectionEditProbe.failure(state), "got \(state)")
        XCTAssertEqual(failure.headline, "Timed out")
        XCTAssertGreaterThan(result.elapsedMS, 1000)
    }

    func testTLSAgainstAPlaintextServerIsATLSFailure() async throws {
        let form = try ConnectionEditProbe.form(
            uri: DevServers.standalone,
            connectTimeoutMS: 4000,
            tls: true
        )
        let (state, _) = await ConnectionEditProbe.run(form)
        let failure = try XCTUnwrap(ConnectionEditProbe.failure(state), "got \(state)")
        XCTAssertEqual(failure.headline, "TLS error")
    }
}

// MARK: - Self-test suite

/// Runs every registered `connection-edit` self-test through the real runner, so the same
/// evidence `swift run Kalaki --selftest connection-edit` prints is produced under `swift test`
/// while `Support/Registry.swift` (integrator-owned) has not yet been wired up.
final class ConnectionEditSelfTestSuite: XCTestCase {

    func testAllConnectionEditSelfTestsPass() async {
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            ConnectionEditSelfTests.cases,
            area: ConnectionEditSelfTests.area,
            emit: { line in
                lines.append(line)
                print(line)
            }
        )
        XCTAssertGreaterThan(report.total, 0, "no self-test cases were selected")
        XCTAssertTrue(
            report.allPassed,
            "self-test failures:\n" + report.failures.map { "\($0.id): \($0.failureText ?? "")" }
                .joined(separator: "\n")
        )
    }
}

// MARK: - Snapshots

/// Renders every `connection-edit` snapshot case to `.artifacts/snapshots` and checks real
/// pixels, so the coverage exists before `Support/Registry.swift` (integrator-owned) is wired.
@MainActor
final class ConnectionEditSnapshotTests: XCTestCase {

    private var directory: URL {
        KalakiVersions.sourceRoot.appendingPathComponent(".artifacts/snapshots", isDirectory: true)
    }

    func testEveryCaseRendersSomethingReal() throws {
        let cases = ConnectionEditSnapshots.cases
        XCTAssertGreaterThanOrEqual(cases.count, 18, "CONN-5 needs a snapshot per outcome state")

        var names: Set<String> = []
        for snapshot in cases {
            XCTAssertTrue(names.insert(snapshot.name).inserted, "duplicate snapshot name \(snapshot.name)")

            let url = try SnapshotRunner.write(snapshot, to: directory)
            let pixels = try SnapshotRunner.inspect(imageData: Data(contentsOf: url))
            XCTAssertFalse(pixels.isBlank, "\(snapshot.name) rendered blank")
            XCTAssertGreaterThan(pixels.distinctColors, 20, "\(snapshot.name) rendered almost nothing")
            print("SNAPSHOT \(snapshot.name) \(pixels.width)x\(pixels.height) colors=\(pixels.distinctColors)")
        }
    }

    func testTheLiveFixturesBehindTheSnapshotsAreTheRealOutcomes() {
        XCTAssertNotNil(
            ConnectionEditProbe.success(
                ConnectionEditLiveFixtures.state(ConnectionEditLiveFixtures.replicaSet)
            )?.setName
        )
        let expectations: [(ConnectionEditLiveFixtures.Scenario, String)] = [
            (ConnectionEditLiveFixtures.badPassword, "Authentication failed"),
            (ConnectionEditLiveFixtures.refused, "Network unreachable"),
            (ConnectionEditLiveFixtures.badDNS, "Network unreachable"),
            (ConnectionEditLiveFixtures.timingOut, "Timed out"),
            (ConnectionEditLiveFixtures.tlsMismatch, "TLS error"),
        ]
        for (scenario, headline) in expectations {
            let state = ConnectionEditLiveFixtures.state(scenario)
            XCTAssertEqual(
                ConnectionEditProbe.failure(state)?.headline,
                headline,
                "\(scenario.key) rendered \(state)"
            )
        }
    }
}
