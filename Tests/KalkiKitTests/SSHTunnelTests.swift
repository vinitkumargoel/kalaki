import Darwin
import Foundation
import XCTest

@testable import KalkiKit

// MARK: - Argument construction

/// The `argv` handed to `/usr/bin/ssh` is the one place a secret could leak to every user on the
/// machine (`ps` shows arguments to anyone), so it gets asserted character by character.
final class SSHTunnelArgumentTests: XCTestCase {

    private func forward(local: Int, remoteHost: String, remotePort: Int) -> SSHTunnelHandle.Forward {
        SSHTunnelHandle.Forward(
            remote: SSHEndpoint(host: remoteHost, port: remotePort),
            local: SSHEndpoint(host: "127.0.0.1", port: local)
        )
    }

    func testAgentAuthenticationBuildsTheExpectedCommandLine() {
        let config = SSHTunnelConfig(
            host: "bastion.example.com",
            port: 22,
            user: "kalki",
            authentication: .agent,
            remotes: [SSHEndpoint(host: "mongo1.internal", port: 27_017)],
            connectTimeoutSeconds: 12
        )
        let arguments = ProcessTunnel.arguments(
            for: config,
            forwards: [forward(local: 51_234, remoteHost: "mongo1.internal", remotePort: 27_017)]
        )

        XCTAssertEqual(
            arguments,
            [
                "-N",
                "-o", "ExitOnForwardFailure=yes",
                "-o", "ServerAliveInterval=15",
                "-o", "ServerAliveCountMax=3",
                "-o", "ConnectTimeout=12",
                "-o", "BatchMode=yes",
                "-L", "127.0.0.1:51234:mongo1.internal:27017",
                "kalki@bastion.example.com",
            ]
        )
    }

    func testNonDefaultSSHPortIsPassedWithDashP() {
        let config = SSHTunnelConfig(
            host: "bastion",
            port: 2_222,
            user: "ops",
            authentication: .agent,
            remotes: [SSHEndpoint(host: "db", port: 27_017)]
        )
        let arguments = ProcessTunnel.arguments(
            for: config,
            forwards: [forward(local: 40_000, remoteHost: "db", remotePort: 27_017)]
        )
        let portIndex = try? XCTUnwrap(arguments.firstIndex(of: "-p"))
        XCTAssertNotNil(portIndex)
        if let portIndex { XCTAssertEqual(arguments[portIndex + 1], "2222") }
    }

    func testEveryReplicaSetSeedGetsItsOwnLocalForward() {
        let remotes = [
            SSHEndpoint(host: "rs1.internal", port: 27_018),
            SSHEndpoint(host: "rs2.internal", port: 27_019),
            SSHEndpoint(host: "rs3.internal", port: 27_020),
        ]
        let forwards = [
            forward(local: 50_001, remoteHost: "rs1.internal", remotePort: 27_018),
            forward(local: 50_002, remoteHost: "rs2.internal", remotePort: 27_019),
            forward(local: 50_003, remoteHost: "rs3.internal", remotePort: 27_020),
        ]
        let config = SSHTunnelConfig(
            host: "bastion",
            user: "kalki",
            authentication: .agent,
            remotes: remotes
        )
        let arguments = ProcessTunnel.arguments(for: config, forwards: forwards)
        let locals = zip(arguments, arguments.dropFirst())
            .filter { $0.0 == "-L" }
            .map(\.1)

        XCTAssertEqual(
            locals,
            [
                "127.0.0.1:50001:rs1.internal:27018",
                "127.0.0.1:50002:rs2.internal:27019",
                "127.0.0.1:50003:rs3.internal:27020",
            ]
        )
    }

    /// An unbracketed IPv6 literal in a `-L` spec is a "Bad local forwarding specification" ssh
    /// rejects outright: its parser splits on `:` and needs the brackets to tell a literal
    /// address apart from the field separators. `arguments(for:forwards:)` used to interpolate
    /// `forward.remote.host`/`.port` raw instead of going through `SSHEndpoint.description`,
    /// which is exactly what puts the brackets on.
    func testIPv6RemoteHostIsBracketedInTheForwardSpec() {
        let config = SSHTunnelConfig(
            host: "bastion",
            user: "kalki",
            authentication: .agent,
            remotes: [SSHEndpoint(host: "fd00::1", port: 27_017)]
        )
        let arguments = ProcessTunnel.arguments(
            for: config,
            forwards: [forward(local: 51_234, remoteHost: "fd00::1", remotePort: 27_017)]
        )
        let localIndex = try? XCTUnwrap(arguments.firstIndex(of: "-L"))
        XCTAssertNotNil(localIndex)
        if let localIndex {
            XCTAssertEqual(arguments[localIndex + 1], "127.0.0.1:51234:[fd00::1]:27017")
        }
    }

    func testPasswordNeverAppearsInTheArgumentList() {
        let password = "hunter2-do-not-leak"
        let config = SSHTunnelConfig(
            host: "bastion",
            user: "kalki",
            authentication: .password(password),
            remotes: [SSHEndpoint(host: "db", port: 27_017)]
        )
        let arguments = ProcessTunnel.arguments(
            for: config,
            forwards: [forward(local: 40_100, remoteHost: "db", remotePort: 27_017)]
        )
        XCTAssertFalse(arguments.joined(separator: " ").contains(password))
        // Password auth must turn BatchMode off, or ssh refuses to run the askpass helper.
        XCTAssertTrue(arguments.contains("BatchMode=no"))
        XCTAssertTrue(arguments.contains("PreferredAuthentications=password,keyboard-interactive"))
        XCTAssertTrue(arguments.contains("NumberOfPasswordPrompts=1"))
    }

    func testKeyPassphraseNeverAppearsInTheArgumentList() {
        let passphrase = "correct-horse-battery-staple"
        let config = SSHTunnelConfig(
            host: "bastion",
            user: "kalki",
            authentication: .privateKey(path: "/Users/x/.ssh/id_ed25519", passphrase: passphrase),
            remotes: [SSHEndpoint(host: "db", port: 27_017)]
        )
        let arguments = ProcessTunnel.arguments(
            for: config,
            forwards: [forward(local: 40_200, remoteHost: "db", remotePort: 27_017)]
        )
        XCTAssertFalse(arguments.joined(separator: " ").contains(passphrase))
        XCTAssertTrue(arguments.contains("-i"))
        XCTAssertTrue(arguments.contains("/Users/x/.ssh/id_ed25519"))
        XCTAssertTrue(arguments.contains("BatchMode=no"))
        XCTAssertTrue(arguments.contains("IdentitiesOnly=yes"))
    }

    func testUnlockedKeyStaysInBatchMode() {
        let config = SSHTunnelConfig(
            host: "bastion",
            user: "kalki",
            authentication: .privateKey(path: "/tmp/key", passphrase: nil),
            remotes: [SSHEndpoint(host: "db", port: 27_017)]
        )
        let arguments = ProcessTunnel.arguments(
            for: config,
            forwards: [forward(local: 40_300, remoteHost: "db", remotePort: 27_017)]
        )
        XCTAssertTrue(arguments.contains("BatchMode=yes"))
        XCTAssertFalse(arguments.contains("NumberOfPasswordPrompts=1"))
    }

    func testRedactedDescriptionCarriesNoSecret() {
        let config = SSHTunnelConfig(
            host: "bastion",
            user: "kalki",
            authentication: .password("s3cret"),
            remotes: [SSHEndpoint(host: "db", port: 27_017)]
        )
        XCTAssertFalse(config.redactedDescription.contains("s3cret"))
        XCTAssertEqual(config.redactedDescription, "kalki@bastion:22 → db:27017")
    }
}

// MARK: - Secret-prompt gating

/// Whether the askpass helper ever gets installed at all turns entirely on these two properties:
/// `.agent` must never prompt, and a `.privateKey` only prompts when its passphrase is actually
/// non-empty. Nothing in `SSHTunnelArgumentTests` exercises them directly — they are read from
/// inside `ProcessTunnel.open`, never from a pure function a test calls itself — so a regression
/// here (e.g. a locked key reporting `needsSecretPrompt == false`) would silently skip the whole
/// askpass path with no test noticing.
final class SSHTunnelSecretPromptGatingTests: XCTestCase {

    private func config(_ authentication: SSHTunnelConfig.Authentication) -> SSHTunnelConfig {
        SSHTunnelConfig(
            host: "bastion",
            user: "kalki",
            authentication: authentication,
            remotes: [SSHEndpoint(host: "db", port: 27_017)]
        )
    }

    func testAgentAuthenticationNeverPrompts() {
        let cfg = config(.agent)
        XCTAssertFalse(cfg.needsSecretPrompt)
        XCTAssertNil(cfg.promptSecret)
    }

    func testPasswordAuthenticationAlwaysPromptsWithThatPassword() {
        let cfg = config(.password("hunter2"))
        XCTAssertTrue(cfg.needsSecretPrompt)
        XCTAssertEqual(cfg.promptSecret, "hunter2")
    }

    func testUnlockedPrivateKeyDoesNotPrompt() {
        let cfg = config(.privateKey(path: "/tmp/key", passphrase: nil))
        XCTAssertFalse(cfg.needsSecretPrompt)
        XCTAssertNil(cfg.promptSecret)

        let blank = config(.privateKey(path: "/tmp/key", passphrase: ""))
        XCTAssertFalse(blank.needsSecretPrompt, "a blank passphrase is the same as none")
        XCTAssertNil(blank.promptSecret)
    }

    func testLockedPrivateKeyPromptsWithThePassphrase() {
        let cfg = config(.privateKey(path: "/tmp/key", passphrase: "correct-horse-battery-staple"))
        XCTAssertTrue(cfg.needsSecretPrompt)
        XCTAssertEqual(cfg.promptSecret, "correct-horse-battery-staple")
    }
}

// MARK: - Askpass helper (the actual password/passphrase delivery path)

/// `SSHAskpassHelper` — the script file plus the `SSH_ASKPASS` / `KALKI_SSH_ASKPASS_SECRET`
/// environment pair `ProcessTunnel.open` wires up around it (`SSHTunnel.swift:707-726`) — is the
/// one place a password or key passphrase actually travels on its way to `ssh`. Every case in
/// `SSHTunnelArgumentTests` above only proves the secret is absent from `argv`; none of them ever
/// call `install()`, read the file it writes, run it, or prove `remove()` actually deletes it.
/// These do — against real temporary files under the system temp directory only, never touching
/// `~/.ssh` or any real SSH configuration.
final class SSHAskpassHelperTests: XCTestCase {

    private var cleanupPaths: [URL] = []

    override func tearDown() {
        for path in cleanupPaths {
            try? FileManager.default.removeItem(at: path)
        }
        cleanupPaths = []
        super.tearDown()
    }

    private func posixPermissions(of url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? Int)
    }

    func testInstallCreatesAPrivateDirectoryAndAPrivateScript() throws {
        let helper = try SSHAskpassHelper.install()
        cleanupPaths.append(helper.directory)

        XCTAssertTrue(FileManager.default.fileExists(atPath: helper.directory.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: helper.script.path))
        XCTAssertEqual(
            try posixPermissions(of: helper.directory) & 0o777, 0o700,
            "the directory sits under the shared /tmp, so it must not be group- or "
                + "world-readable"
        )
        XCTAssertEqual(
            try posixPermissions(of: helper.script) & 0o777, 0o700,
            "the script's own permissions must be tight independent of its directory's"
        )
        helper.remove()
    }

    /// The whole point of the helper: it never carries the secret itself, only a reference to the
    /// environment variable `ProcessTunnel.open` sets right before spawning `ssh`. A future
    /// "simplification" that baked a real secret into the script body — e.g.
    /// `printf '%s\n' 'hunter2'` in place of reading `$KALKI_SSH_ASKPASS_SECRET` — would leave a
    /// live credential sitting in a file on disk. This proves today's script does not do that,
    /// and that reading the variable is not just present as text but actually functions when the
    /// script is run exactly as `ProcessTunnel.open` runs it.
    func testTheScriptOnlyReferencesTheEnvironmentVariableAndActuallyEchoesIt() throws {
        let helper = try SSHAskpassHelper.install()
        cleanupPaths.append(helper.directory)
        defer { helper.remove() }

        let body = try String(contentsOf: helper.script, encoding: .utf8)
        XCTAssertTrue(
            body.contains("$" + SSHAskpassHelper.secretVariable),
            "the script must read the secret from its environment rather than carry one of its own"
        )

        let distinctiveSecret = "kalki-test-secret-\(UUID().uuidString)"
        XCTAssertFalse(body.contains(distinctiveSecret), "sanity check on the marker itself")

        // Run the real script exactly as the SSH_ASKPASS program would be run, with the secret
        // arriving only through the environment — never as an argument.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [helper.script.path]
        XCTAssertFalse(
            process.arguments?.joined().contains(distinctiveSecret) ?? true,
            "the secret must not travel as an argument to the helper either"
        )
        var environment = ProcessInfo.processInfo.environment
        environment[SSHAskpassHelper.secretVariable] = distinctiveSecret
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(output, distinctiveSecret + "\n", "the helper must echo exactly the secret, nothing more")

        // And, independent of the above, the file on disk must never come to contain the value
        // it just proved it can produce.
        let bodyAfterRunning = try String(contentsOf: helper.script, encoding: .utf8)
        XCTAssertFalse(bodyAfterRunning.contains(distinctiveSecret))
    }

    func testRemoveDeletesTheDirectoryAndEverythingInIt() throws {
        let helper = try SSHAskpassHelper.install()
        XCTAssertTrue(FileManager.default.fileExists(atPath: helper.directory.path))
        helper.remove()
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: helper.directory.path),
            "remove() must leave nothing behind — a stray 0700 directory per failed login would "
                + "otherwise accumulate under /tmp forever"
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: helper.script.path))
    }

    /// The exact contract `ProcessTunnel.open` leans on: `defer { askpass?.remove() }` runs
    /// whichever way the function leaves — success, a thrown `SSHTunnelFailure`, or (below) the
    /// owning task being cancelled mid-`await`. Reproduced directly against the helper rather
    /// than trusted by construction.
    func testRemoveRunsOnTheThrowingPath() throws {
        struct Probe: Error {}
        var installedDirectory: URL?

        func openLike() throws {
            let helper = try SSHAskpassHelper.install()
            installedDirectory = helper.directory
            defer { helper.remove() }
            throw Probe()
        }

        XCTAssertThrowsError(try openLike())
        let directory = try XCTUnwrap(installedDirectory)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: directory.path),
            "a thrown error must not leave the helper behind — the same defer shape "
                + "ProcessTunnel.open uses around the real ssh spawn"
        )
    }

    /// `Task.cancel()` firing while `open()` is suspended on an `await` does not skip its `defer`
    /// blocks — cancellation in Swift is cooperative, not a stack unwind — so the helper must
    /// still be removed. Reproduced with the same install / `defer { remove() }` / suspend /
    /// cancel shape `ProcessTunnel.open` actually has around spawning and waiting on `ssh`.
    func testRemoveRunsWhenTheOwningTaskIsCancelledMidAwait() async throws {
        actor Box {
            var directory: URL?
            func set(_ value: URL) { directory = value }
        }
        let box = Box()

        let task = Task {
            let helper = try SSHAskpassHelper.install()
            await box.set(helper.directory)
            defer { helper.remove() }
            try await Task.sleep(nanoseconds: 5_000_000_000)
        }

        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        _ = try? await task.value

        let capturedDirectory = await box.directory
        let directory = try XCTUnwrap(capturedDirectory)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: directory.path),
            "a cancelled tunnel open must not leave the askpass helper behind on disk"
        )
    }
}

// MARK: - Local port allocation

final class SSHTunnelPortTests: XCTestCase {

    func testReserveReturnsAUsableEphemeralPort() throws {
        let port = try LoopbackPort.reserve()
        XCTAssertTrue((1_024...65_535).contains(port), "got \(port)")
    }

    /// The reason for bind-to-zero rather than a scanning loop: many reservations in a row must
    /// never collide, which a "try 30000, then 30001…" loop cannot guarantee.
    func testManyReservationsDoNotCollide() throws {
        var seen = Set<Int>()
        for _ in 0 ..< 40 {
            let port = try LoopbackPort.reserve()
            XCTAssertFalse(seen.contains(port), "port \(port) was handed out twice")
            seen.insert(port)
        }
    }

    func testNothingAcceptsOnAFreshlyReservedPort() throws {
        let port = try LoopbackPort.reserve()
        XCTAssertFalse(LoopbackPort.accepts(port: port, timeoutMS: 150))
    }

    func testAcceptsSeesALiveListener() throws {
        // A real listener, so the readiness probe is proven against something that answers.
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listener, 0)
        defer { close(listener) }

        var reuse: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                Darwin.bind(listener, raw, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        XCTAssertEqual(listen(listener, 4), 0)

        var assigned = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &assigned) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                getsockname(listener, raw, &length)
            }
        }
        let port = Int(UInt16(bigEndian: assigned.sin_port))
        XCTAssertTrue(LoopbackPort.accepts(port: port, timeoutMS: 500))
    }
}

// MARK: - Error classification

/// Every string below was captured from OpenSSH 10.3 on this machine (or is the verbatim
/// long-standing OpenSSH banner), not invented — a classifier tested against made-up text is a
/// classifier that fails on the first real bastion.
final class SSHTunnelDiagnosticsTests: XCTestCase {

    private let bastion = SSHEndpoint(host: "bastion.example.com", port: 22)

    private func classify(_ stderr: String, exit: Int32? = 255, wasReady: Bool = false) -> SSHTunnelFailure {
        SSHTunnelDiagnostics.classify(
            stderr: stderr,
            exitStatus: exit,
            bastion: bastion,
            wasReady: wasReady
        )
    }

    func testPermissionDeniedIsAnAuthenticationFailure() {
        let failure = classify(
            "nobodyuser@127.0.0.1: Permission denied (publickey,password,keyboard-interactive)."
        )
        XCTAssertEqual(failure.kind, .authenticationFailed)
        XCTAssertEqual(failure.kalkiError, .auth(failure.detail))
        XCTAssertTrue(failure.detail.hasPrefix("SSH tunnel:"), failure.detail)
    }

    func testConnectionRefusedIsAHostReachabilityFailure() {
        let failure = classify("ssh: connect to host 127.0.0.1 port 2222: Connection refused")
        XCTAssertEqual(failure.kind, .hostUnreachable)
        XCTAssertTrue(failure.detail.contains("SSH tunnel:"), failure.detail)
    }

    func testUnresolvableHostIsAHostReachabilityFailure() {
        let failure = classify(
            "ssh: Could not resolve hostname nope.invalid: nodename nor servname provided, or not known"
        )
        XCTAssertEqual(failure.kind, .hostUnreachable)
        XCTAssertTrue(failure.detail.contains("could not be resolved"), failure.detail)
    }

    func testTimeoutIsAHostReachabilityFailure() {
        let failure = classify("ssh: connect to host 10.255.255.1 port 22: Operation timed out")
        XCTAssertEqual(failure.kind, .hostUnreachable)
    }

    /// The banner also contains "Permission denied" further down; misreading a possible
    /// man-in-the-middle as bad credentials would be the worst outcome here.
    func testChangedHostKeyWinsOverTheAuthenticationTextInTheSameBanner() {
        let banner = """
            @@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
            @    WARNING: REMOTE HOST IDENTIFICATION HAS CHANGED!     @
            @@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@@
            IT IS POSSIBLE THAT SOMEONE IS DOING SOMETHING NASTY!
            Someone could be eavesdropping on you right now (man-in-the-middle attack)!
            Host key verification failed.
            Permission denied (publickey).
            """
        let failure = classify(banner)
        XCTAssertEqual(failure.kind, .hostKeyRejected)
        XCTAssertTrue(failure.detail.contains("does not match"), failure.detail)
    }

    func testUnknownHostKeyAsksTheUserToAcceptItInTerminal() {
        let failure = classify("Host key verification failed.")
        XCTAssertEqual(failure.kind, .hostKeyRejected)
        XCTAssertTrue(failure.detail.contains("Terminal"), failure.detail)
    }

    func testChannelOpenFailureIsAForwardFailure() {
        let failure = classify(
            "channel 2: open failed: connect failed: Connection refused",
            exit: nil
        )
        XCTAssertEqual(failure.kind, .forwardFailed)
        XCTAssertTrue(failure.detail.contains("could not reach the MongoDB host"), failure.detail)
    }

    func testAdministrativelyProhibitedIsAForwardFailure() {
        let failure = classify("channel 1: open failed: administratively prohibited: open failed", exit: nil)
        XCTAssertEqual(failure.kind, .forwardFailed)
    }

    /// The readiness gate's own post-connect check used to grep only for "open failed" and
    /// "administratively prohibited" — a strict subset of what `classify` (and now `match`, which
    /// the gate routes through) recognise as a forward failure. A local bind conflict on the
    /// loopback port — the signature a squatter that grabbed a freed port during the TOCTOU
    /// window leaves behind — prints exactly this pair of lines and must classify the same way.
    func testLocalBindConflictIsAForwardFailure() {
        let transcript = """
            channel_setup_fwd_listener_tcpip: cannot listen to port: 51234
            bind [127.0.0.1]:51234: Address already in use
            """
        let failure = classify(transcript, exit: 255)
        XCTAssertEqual(failure.kind, .forwardFailed)
        XCTAssertTrue(failure.detail.contains("could not reach the MongoDB host"), failure.detail)
    }

    /// `match` is what the readiness gate now calls with only a transcript in hand, no exit
    /// status yet — it must not manufacture a failure out of ssh's ordinary silence, or a
    /// perfectly healthy tunnel would start failing to open.
    func testMatchFindsNothingInABenignOrEmptyTranscript() {
        XCTAssertNil(SSHTunnelDiagnostics.match(stderr: "", bastion: bastion))
        XCTAssertNil(
            SSHTunnelDiagnostics.match(
                stderr: "debug1: Authenticated to bastion.example.com ([127.0.0.1]:22).",
                bastion: bastion
            )
        )
    }

    /// `classify` must keep agreeing with `match` now that it delegates to it — the "died after
    /// connect" and generic fallbacks are only reached once `match` has already come back empty.
    func testClassifyAndMatchAgreeOnAForwardFailure() {
        let transcript = "channel 2: open failed: connect failed: Connection refused"
        let matched = try? XCTUnwrap(SSHTunnelDiagnostics.match(stderr: transcript, bastion: bastion))
        let classified = classify(transcript, exit: nil)
        XCTAssertEqual(matched?.kind, classified.kind)
        XCTAssertEqual(matched?.detail, classified.detail)
    }

    func testSilentExitAfterReadinessIsADeathNotAConnectFailure() {
        let failure = classify("", exit: 255, wasReady: true)
        XCTAssertEqual(failure.kind, .diedAfterConnect)
        XCTAssertTrue(failure.detail.contains("closed unexpectedly"), failure.detail)
    }

    func testEveryClassifiedMessageNamesTheTunnel() {
        let samples = [
            "Permission denied (publickey).",
            "ssh: connect to host x port 22: Connection refused",
            "Host key verification failed.",
            "channel 1: open failed: connect failed: Connection refused",
            "",
        ]
        for sample in samples {
            let failure = classify(sample)
            XCTAssertTrue(
                failure.detail.hasPrefix("SSH tunnel:"),
                "\(sample) → \(failure.detail)"
            )
        }
    }

    func testKalkiErrorMappingKeepsRetryAdviceHonest() {
        XCTAssertFalse(classify("Permission denied (publickey).").kalkiError.isRetryable)
        XCTAssertTrue(classify("ssh: connect to host x port 22: Connection refused").kalkiError.isRetryable)
    }
}

// MARK: - URI rebinding

final class SSHTunnelURIRewriteTests: XCTestCase {

    func testSingleHostIsReboundOntoTheLoopbackPort() throws {
        let rewritten = try MongoURIRewriter.rebindingHosts(
            "mongodb://mongo.internal:27017/shop",
            to: [SSHEndpoint(host: "127.0.0.1", port: 51_000)]
        )
        XCTAssertEqual(rewritten, "mongodb://127.0.0.1:51000/shop")
    }

    func testUserInfoAndOptionsSurviveTheRewrite() throws {
        let rewritten = try MongoURIRewriter.rebindingHosts(
            "mongodb://reader@mongo.internal:27017/shop?authSource=admin&appName=Kalki",
            to: [SSHEndpoint(host: "127.0.0.1", port: 51_001)]
        )
        XCTAssertEqual(
            rewritten,
            "mongodb://reader@127.0.0.1:51001/shop?authSource=admin&appName=Kalki"
        )
    }

    func testMultipleHostsAreReboundPositionally() throws {
        let rewritten = try MongoURIRewriter.rebindingHosts(
            "mongodb://a.internal:27018,b.internal:27019,c.internal:27020/?readPreference=primary",
            to: [
                SSHEndpoint(host: "127.0.0.1", port: 60_001),
                SSHEndpoint(host: "127.0.0.1", port: 60_002),
                SSHEndpoint(host: "127.0.0.1", port: 60_003),
            ]
        )
        XCTAssertEqual(
            rewritten,
            "mongodb://127.0.0.1:60001,127.0.0.1:60002,127.0.0.1:60003/?readPreference=primary"
        )
    }

    func testPinningKeepsOneHostAndSwapsReplicaSetForDirectConnection() throws {
        let rewritten = try MongoURIRewriter.rebindingHosts(
            "mongodb://a.internal:27018,b.internal:27019/?replicaSet=rs0",
            to: [
                SSHEndpoint(host: "127.0.0.1", port: 60_010),
                SSHEndpoint(host: "127.0.0.1", port: 60_011),
            ],
            pinToOneNode: true
        )
        XCTAssertEqual(rewritten, "mongodb://127.0.0.1:60010/?directConnection=true")
    }

    /// The URI options spec forbids `directConnection=true` alongside several seeds, so pinning
    /// has to drop the extra hosts as well as the `replicaSet` name.
    func testPinnedRewriteNeverLeavesSeveralSeeds() throws {
        let rewritten = try MongoURIRewriter.rebindingHosts(
            "mongodb://a:27017,b:27017,c:27017/",
            to: (0 ..< 3).map { SSHEndpoint(host: "127.0.0.1", port: 61_000 + $0) },
            pinToOneNode: true
        )
        XCTAssertEqual(rewritten.components(separatedBy: ",").count, 1, rewritten)
    }

    func testSRVIsDowngradedToTheStandardSchemeWhenRebound() throws {
        let rewritten = try MongoURIRewriter.rebindingHosts(
            "mongodb+srv://cluster.example.com/shop?tls=false",
            to: [SSHEndpoint(host: "127.0.0.1", port: 62_000)],
            pinToOneNode: true
        )
        XCTAssertTrue(rewritten.hasPrefix("mongodb://"), rewritten)
        XCTAssertTrue(rewritten.contains("127.0.0.1:62000"), rewritten)
        XCTAssertTrue(rewritten.contains("directConnection=true"), rewritten)
    }

    func testMismatchedForwardCountIsRefused() {
        XCTAssertThrowsError(
            try MongoURIRewriter.rebindingHosts(
                "mongodb://a:27017,b:27017/",
                to: [SSHEndpoint(host: "127.0.0.1", port: 63_000)]
            )
        ) { error in
            guard let failure = error as? SSHTunnelFailure else {
                return XCTFail("expected SSHTunnelFailure, got \(error)")
            }
            XCTAssertEqual(failure.kind, .unsupportedCombination)
        }
    }

    func testEmptyEndpointListIsRefused() {
        XCTAssertThrowsError(
            try MongoURIRewriter.rebindingHosts("mongodb://a:27017/", to: [])
        )
    }
}

// MARK: - Planning

final class SSHTunnelPlanTests: XCTestCase {

    func testStandaloneNeedsNoPinning() throws {
        let plan = try MongoURIRewriter.tunnelPlan(for: "mongodb://mongo.internal:27017/shop")
        XCTAssertEqual(plan.remotes, [SSHEndpoint(host: "mongo.internal", port: 27_017)])
        XCTAssertFalse(plan.pinsToOneNode)
        XCTAssertTrue(plan.notes.isEmpty)
    }

    func testMissingPortFallsBackToTheMongoDBDefault() throws {
        let plan = try MongoURIRewriter.tunnelPlan(for: "mongodb://mongo.internal/shop")
        XCTAssertEqual(plan.remotes, [SSHEndpoint(host: "mongo.internal", port: 27_017)])
    }

    func testEverySeedIsForwardedAndTheUserIsWarnedAboutPinning() throws {
        let plan = try MongoURIRewriter.tunnelPlan(
            for: "mongodb://a:27018,b:27019,c:27020/?replicaSet=rs0"
        )
        XCTAssertEqual(plan.remotes.count, 3)
        XCTAssertTrue(plan.pinsToOneNode)
        XCTAssertEqual(plan.notes.count, 1)
        XCTAssertTrue(plan.notes[0].contains("pinned to one member"), plan.notes[0])
        XCTAssertTrue(plan.notes[0].contains("rs0"), plan.notes[0])
    }

    func testASeedListWithoutAReplicaSetNameStillPins() throws {
        let plan = try MongoURIRewriter.tunnelPlan(for: "mongodb://a:27018,b:27019/")
        XCTAssertTrue(plan.pinsToOneNode)
        XCTAssertFalse(plan.notes.isEmpty)
    }

    /// The trap this whole file exists for: MongoKitten verifies the certificate against the
    /// address it dials, so a rebound URI would either fail the handshake or silently skip the
    /// check. Refusing loudly is the only safe answer until the driver is forked.
    func testTLSAndTunnelIsRefused() {
        for uri in [
            "mongodb://mongo.internal:27017/?tls=true",
            "mongodb://mongo.internal:27017/?ssl=true",
        ] {
            XCTAssertThrowsError(try MongoURIRewriter.tunnelPlan(for: uri)) { error in
                guard let failure = error as? SSHTunnelFailure else {
                    return XCTFail("expected SSHTunnelFailure for \(uri), got \(error)")
                }
                XCTAssertEqual(failure.kind, .unsupportedCombination)
                XCTAssertTrue(failure.detail.contains("SSH tunnel:"), failure.detail)
                XCTAssertEqual(failure.kalkiError, .tls(failure.detail))
            }
        }
    }

    func testExplicitlyDisabledTLSIsAllowed() throws {
        let plan = try MongoURIRewriter.tunnelPlan(for: "mongodb://mongo.internal:27017/?tls=false")
        XCTAssertEqual(plan.remotes.count, 1)
    }

    func testSRVIsRefusedBecauseThereIsNothingFixedToForward() {
        XCTAssertThrowsError(
            try MongoURIRewriter.tunnelPlan(for: "mongodb+srv://cluster.example.com/shop")
        ) { error in
            guard let failure = error as? SSHTunnelFailure else {
                return XCTFail("expected SSHTunnelFailure, got \(error)")
            }
            XCTAssertEqual(failure.kind, .unsupportedCombination)
            XCTAssertTrue(failure.detail.contains("SRV"), failure.detail)
        }
    }

    func testTLSDetectionFollowsTheDriversRules() throws {
        XCTAssertTrue(MongoURIRewriter.usesTLS(try MongoURI(parsing: "mongodb+srv://c.example.com")))
        XCTAssertFalse(
            MongoURIRewriter.usesTLS(try MongoURI(parsing: "mongodb+srv://c.example.com/?tls=false"))
        )
        XCTAssertFalse(MongoURIRewriter.usesTLS(try MongoURI(parsing: "mongodb://a:27017")))
        XCTAssertTrue(MongoURIRewriter.usesTLS(try MongoURI(parsing: "mongodb://a:27017/?ssl=true")))
    }

    func testAParseFailureIsReportedAsAParseErrorNotATunnelError() {
        XCTAssertThrowsError(try MongoURIRewriter.tunnelPlan(for: "not-a-uri")) { error in
            guard case .parse(let message, _)? = error as? KalkiError else {
                return XCTFail("expected KalkiError.parse, got \(error)")
            }
            XCTAssertTrue(message.contains("SSH tunnel:"), message)
        }
    }
}

// MARK: - Profile bridge

final class SSHTunnelProfileBridgeTests: XCTestCase {

    func testDisabledTunnelProducesNoOptions() {
        var profile = ConnectionProfile(name: "Direct")
        profile.ssh = SSHConfiguration(isEnabled: false, host: "bastion", user: "kalki")
        XCTAssertNil(profile.mongoTarget.ssh)
    }

    func testEnabledTunnelReachesTheTarget() {
        var profile = ConnectionProfile(name: "Bastion")
        profile.ssh = SSHConfiguration(
            isEnabled: true,
            host: "bastion.example.com",
            port: 2_222,
            user: "kalki",
            authKind: .privateKey,
            privateKeyPath: "~/.ssh/id_ed25519"
        )
        let options = profile.mongoTarget.ssh
        XCTAssertEqual(options?.host, "bastion.example.com")
        XCTAssertEqual(options?.port, 2_222)
        XCTAssertEqual(options?.user, "kalki")
        XCTAssertEqual(options?.authKind, .privateKey)
        XCTAssertEqual(options?.summary, "kalki@bastion.example.com:2222")
    }

    func testAnEnabledButBlankTunnelIsIgnoredRatherThanSpawningSSHWithNoDestination() {
        var profile = ConnectionProfile(name: "Half-filled")
        profile.ssh = SSHConfiguration(isEnabled: true, host: "  ", user: "")
        XCTAssertNil(profile.mongoTarget.ssh)
    }

    func testTargetCarriesNoSecret() {
        // MongoTarget is Hashable and lands in published UI rows and log lines, so the type must
        // not have anywhere to put a password in the first place.
        var profile = ConnectionProfile(name: "Bastion")
        profile.ssh = SSHConfiguration(isEnabled: true, host: "b", user: "u", authKind: .password)
        let mirror = Mirror(reflecting: profile.mongoTarget.ssh as Any)
        let labels = mirror.children.compactMap(\.label)
        XCTAssertFalse(labels.contains { $0.localizedCaseInsensitiveContains("password") })
        XCTAssertFalse(labels.contains { $0.localizedCaseInsensitiveContains("passphrase") })
    }
}

// MARK: - Live failure path

/// A real `/usr/bin/ssh` against the sshd on 127.0.0.1:22.
///
/// This machine has no key that loopback accepts (`ssh -o BatchMode=yes 127.0.0.1 true` gives
/// "Permission denied"), and creating one — or touching `authorized_keys` — is out of scope: the
/// machine's SSH configuration is not ours to change. So the covered live path is the *failure*
/// path, which is the one users hit on a misconfigured bastion anyway.
final class SSHTunnelLiveFailureTests: XCTestCase {

    func testAuthenticationFailureAgainstLoopbackSSHDIsClassifiedAndTheChildIsReaped() async throws {
        try XCTSkipUnless(
            FileManager.default.isExecutableFile(atPath: ProcessTunnel.executablePath),
            "no /usr/bin/ssh on this machine"
        )
        try XCTSkipUnless(
            LoopbackPort.accepts(port: 22, timeoutMS: 500),
            "no sshd listening on 127.0.0.1:22"
        )

        let before = SSHChildReaper.liveCount
        let config = SSHTunnelConfig(
            host: "127.0.0.1",
            port: 22,
            user: "kalki-no-such-user-\(UUID().uuidString.prefix(8))",
            authentication: .agent,
            remotes: [SSHEndpoint(host: "127.0.0.1", port: 27_017)],
            connectTimeoutSeconds: 5,
            readinessTimeoutSeconds: 20
        )

        let started = Date()
        do {
            let handle = try await ProcessTunnel.shared.open(config)
            await handle.close()
            XCTFail("a tunnel opened with credentials this machine should not accept")
        } catch let failure as SSHTunnelFailure {
            XCTAssertEqual(failure.kind, .authenticationFailed, failure.transcript)
            XCTAssertTrue(failure.detail.hasPrefix("SSH tunnel:"), failure.detail)
            guard case .auth = failure.kalkiError else {
                return XCTFail("expected KalkiError.auth, got \(failure.kalkiError)")
            }
        }

        // "Promptly": the readiness budget is 20 s, so anything near that means the failure was
        // detected by the deadline rather than by watching the process exit.
        XCTAssertLessThan(Date().timeIntervalSince(started), 15)

        // Give the termination handler a beat, then assert no child is left registered.
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(SSHChildReaper.liveCount, before, "an ssh child was left behind")
    }

    func testOpeningWithNoRemoteIsRefusedBeforeAnythingIsSpawned() async {
        let config = SSHTunnelConfig(host: "127.0.0.1", user: "nobody", remotes: [])
        do {
            let handle = try await ProcessTunnel.shared.open(config)
            await handle.close()
            XCTFail("opened a tunnel with nothing to forward")
        } catch let failure as SSHTunnelFailure {
            // `.invalidConfiguration`, not `.unsupportedCombination`: nothing to forward is a
            // Kalki-side setup problem, not a TLS/SRV-shaped refusal, and must not surface to the
            // user as a TLS error the way `.unsupportedCombination` does.
            XCTAssertEqual(failure.kind, .invalidConfiguration)
            guard case .network = failure.kalkiError else {
                return XCTFail("expected .network, got \(failure.kalkiError)")
            }
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    /// The one call site the previous mapping got badly wrong: neither a missing SSH host/user
    /// nor a broken askpass helper has anything to do with TLS, so they must not share
    /// `.unsupportedCombination`'s `.tls` mapping the way they used to.
    func testMissingHostOrUserIsInvalidConfigurationNotUnsupportedCombination() async {
        let config = SSHTunnelConfig(
            host: "",
            user: "",
            remotes: [SSHEndpoint(host: "db", port: 27_017)]
        )
        do {
            let handle = try await ProcessTunnel.shared.open(config)
            await handle.close()
            XCTFail("opened a tunnel with no host or user")
        } catch let failure as SSHTunnelFailure {
            XCTAssertEqual(failure.kind, .invalidConfiguration)
            guard case .network = failure.kalkiError else {
                return XCTFail("expected .network, got \(failure.kalkiError)")
            }
        } catch {
            XCTFail("unexpected error \(error)")
        }
    }

    /// The teardown contract: `close()` must leave no process behind. Proven here with a tunnel
    /// that is still authenticating — the same code path a cancelled connect takes.
    func testTerminationLeavesNoRegisteredChild() async throws {
        try XCTSkipUnless(
            FileManager.default.isExecutableFile(atPath: ProcessTunnel.executablePath),
            "no /usr/bin/ssh on this machine"
        )
        let before = SSHChildReaper.liveCount
        let config = SSHTunnelConfig(
            host: "10.255.255.1",  // black-holed: the connect will hang until ConnectTimeout
            port: 22,
            user: "kalki",
            authentication: .agent,
            remotes: [SSHEndpoint(host: "127.0.0.1", port: 27_017)],
            connectTimeoutSeconds: 30,
            readinessTimeoutSeconds: 2
        )
        do {
            let handle = try await ProcessTunnel.shared.open(config)
            await handle.close()
            XCTFail("a tunnel to a black-holed address opened")
        } catch is SSHTunnelFailure {
            // Expected: the readiness deadline fires first.
        }
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(SSHChildReaper.liveCount, before, "an ssh child survived the failed open")
    }
}

// MARK: - Session integration

/// A tunnel provider that forwards to the real dev server through an in-process relay, so the
/// session-level plumbing (rebind, notes, teardown, death handling) can be exercised end to end
/// without an SSH login this machine cannot perform.
///
/// This is transport substitution, not mocked data: every document and number the session reads
/// afterwards still comes from the live mongod on 127.0.0.1:27017.
final class LoopbackRelayTunnel: SSHTunnelProviding {

    private let relay: TCPRelay

    init(relay: TCPRelay) { self.relay = relay }

    func open(_ config: SSHTunnelConfig) async throws -> SSHTunnelHandle {
        guard let remote = config.remotes.first else {
            throw SSHTunnelFailure(.unsupportedCombination, "SSH tunnel: nothing to forward.")
        }
        let port = try relay.start(forwardingTo: remote)
        let (events, continuation) = AsyncStream<SSHTunnelEvent>.makeStream()
        let relay = self.relay
        return SSHTunnelHandle(
            bastion: SSHEndpoint(host: config.host, port: config.port),
            forwards: [
                SSHTunnelHandle.Forward(
                    remote: remote,
                    local: SSHEndpoint(host: "127.0.0.1", port: port)
                )
            ],
            events: events,
            closer: {
                relay.stop()
                continuation.finish()
            }
        )
    }
}

/// A tunnel that "opens" instantly without spawning any process, counting `open`/`close` so a
/// test can assert on tunnel lifecycle without a real bastion — the loopback port it hands back
/// (1, never a mongod) is what makes the Mongo-level half of the connection fail on its own.
final class CountingFakeTunnel: SSHTunnelProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var _openCount = 0
    private var _closeCount = 0

    var openCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _openCount
    }

    var closeCount: Int {
        lock.lock(); defer { lock.unlock() }
        return _closeCount
    }

    func open(_ config: SSHTunnelConfig) async throws -> SSHTunnelHandle {
        lock.lock()
        _openCount += 1
        lock.unlock()
        let (events, continuation) = AsyncStream<SSHTunnelEvent>.makeStream()
        return SSHTunnelHandle(
            bastion: SSHEndpoint(host: config.host, port: config.port),
            forwards: config.remotes.map {
                SSHTunnelHandle.Forward(remote: $0, local: SSHEndpoint(host: "127.0.0.1", port: 1))
            },
            events: events,
            closer: { [weak self] in
                guard let self else { return }
                self.lock.lock()
                self._closeCount += 1
                self.lock.unlock()
                continuation.finish()
            }
        )
    }
}

final class SSHTunnelSessionTests: XCTestCase {

    func testATunnelledSessionReadsTheLiveServerThroughTheRewrittenURI() async throws {
        let relay = TCPRelay()
        defer { relay.stop() }

        var target = MongoTarget(
            name: "tunnelled",
            uri: "mongodb://127.0.0.1:27017/?appName=KalkiTunnelTest",
            defaultDatabase: "admin",
            connectTimeoutMS: 8_000,
            maximumReconnectAttempts: 0,
            ssh: SSHTunnelOptions(host: "bastion.test", user: "kalki", authKind: .privateKey)
        )
        target.socketTimeoutMS = 15_000

        let session = MongoSession(target: target)
        await session.useTunnelProvider(LoopbackRelayTunnel(relay: relay))
        do {
            try await session.connect()
        } catch {
            await session.disconnect()
            throw XCTSkip("dev mongod on 127.0.0.1:27017 unavailable: \(error)")
        }

        let databases = try await session.listDatabases()
        XCTAssertTrue(databases.contains { $0.name == "shop" }, "\(databases.map(\.name))")
        let state = await session.state
        XCTAssertEqual(state, .connected)
        let tunnelled = await session.isTunnelled
        XCTAssertTrue(tunnelled)

        await session.disconnect()
        let afterwards = await session.isTunnelled
        XCTAssertFalse(afterwards, "the tunnel outlived the session")
    }

    /// Test Connection must take the same route as Connect, or the button lies.
    func testTestConnectionRunsThroughTheTunnelAndClosesItAgain() async throws {
        let relay = TCPRelay()
        defer { relay.stop() }

        let target = MongoTarget(
            name: "tested",
            uri: "mongodb://127.0.0.1:27017/",
            defaultDatabase: "admin",
            connectTimeoutMS: 8_000,
            maximumReconnectAttempts: 0,
            ssh: SSHTunnelOptions(host: "bastion.test", user: "kalki", authKind: .privateKey)
        )
        let session = MongoSession(target: target)
        await session.useTunnelProvider(LoopbackRelayTunnel(relay: relay))

        let result = await session.test()
        guard result.succeeded else {
            throw XCTSkip("dev mongod on 127.0.0.1:27017 unavailable: \(String(describing: result.error))")
        }
        XCTAssertEqual(result.phaseReached, .finished)
        XCTAssertNotNil(result.serverInfo)

        // A test on an idle session must not leave a tunnel running behind it.
        try await Task.sleep(nanoseconds: 200_000_000)
        let stillTunnelled = await session.isTunnelled
        XCTAssertFalse(stillTunnelled, "Test Connection left its tunnel open")
        await session.disconnect()
    }

    /// `connect()`'s catch block used to call `teardownCluster()` but not `teardownTunnel()` —
    /// the one failure path that left an already-opened tunnel (an authenticated ssh child and
    /// its loopback listener, in production) running behind an errored session. No real bastion
    /// needed: this tunnel opens instantly via a counting fake, and the Mongo-level failure comes
    /// from nothing listening on the rebound port at all.
    func testAFailedConnectTearsDownATunnelThatAlreadyOpened() async throws {
        let fake = CountingFakeTunnel()
        let target = MongoTarget(
            name: "good-tunnel-bad-mongo",
            uri: "mongodb://127.0.0.1:1/",
            defaultDatabase: "admin",
            connectTimeoutMS: 1_000,
            maximumReconnectAttempts: 0,
            ssh: SSHTunnelOptions(host: "bastion.test", user: "kalki", authKind: .privateKey)
        )
        let session = MongoSession(target: target)
        await session.useTunnelProvider(fake)

        do {
            try await session.connect()
            XCTFail("connected to port 1, which is never a mongod")
        } catch {
            // Expected: the tunnel opens fine, but there is nothing real behind it.
        }

        XCTAssertEqual(fake.openCount, 1)
        XCTAssertEqual(
            fake.closeCount, 1,
            "a failed connect through an already-open tunnel must close it, not leave it running"
        )
        let tunnelled = await session.isTunnelled
        XCTAssertFalse(tunnelled, "the session still believes it holds a live tunnel")
        await session.disconnect()
    }

    /// A raw ``SSHTunnelFailure`` reaching the generic classifier must keep its copy rather than
    /// being reduced to a struct dump.
    func testTunnelFailureSurvivesTheGenericClassifier() {
        let failure = SSHTunnelFailure(.authenticationFailed, "SSH tunnel: bastion said no.")
        XCTAssertEqual(MongoErrorClassifier.classify(failure), .auth("SSH tunnel: bastion said no."))

        let refused = SSHTunnelFailure(.forwardFailed, "SSH tunnel: nothing behind the bastion.")
        XCTAssertEqual(
            MongoErrorClassifier.classify(refused),
            .network("SSH tunnel: nothing behind the bastion.")
        )
    }

    func testTLSAndTunnelIsRefusedBeforeAnySSHProcessIsSpawned() async {
        let target = MongoTarget(
            name: "tls+tunnel",
            uri: "mongodb://mongo.internal:27017/?tls=true",
            defaultDatabase: "admin",
            connectTimeoutMS: 3_000,
            maximumReconnectAttempts: 0,
            ssh: SSHTunnelOptions(host: "bastion.test", user: "kalki", authKind: .privateKey)
        )
        let session = MongoSession(target: target)
        do {
            try await session.connect()
            XCTFail("TLS over a tunnel connected")
        } catch let error as KalkiError {
            guard case .tls(let message) = error else {
                return XCTFail("expected .tls, got \(error)")
            }
            XCTAssertTrue(message.contains("SSH tunnel:"), message)
        } catch {
            XCTFail("unexpected error \(error)")
        }
        await session.disconnect()
    }

    func testAPasswordProfileWithNoStoredSecretFailsWithActionableCopy() async {
        let target = MongoTarget(
            name: "no-secret",
            uri: "mongodb://mongo.internal:27017/",
            defaultDatabase: "admin",
            connectTimeoutMS: 3_000,
            maximumReconnectAttempts: 0,
            ssh: SSHTunnelOptions(host: "bastion.test", user: "kalki", authKind: .password)
        )
        // An id that cannot have a Keychain entry, so the lookup is guaranteed to miss.
        let session = MongoSession(target: target, secret: nil, sshSecret: "")
        do {
            try await session.connect()
            XCTFail("connected without the SSH password")
        } catch let error as KalkiError {
            guard case .auth(let message) = error else {
                return XCTFail("expected .auth, got \(error)")
            }
            XCTAssertTrue(message.contains("SSH tunnel:"), message)
            XCTAssertTrue(message.contains("Keychain"), message)
        } catch {
            XCTFail("unexpected error \(error)")
        }
        await session.disconnect()
    }

    func testTheHubPublishesTheTunnelNoteAndTearsTheTunnelDown() async throws {
        let relay = TCPRelay()
        defer { relay.stop() }

        let target = MongoTarget(
            name: "tunnelled-rs",
            uri: "mongodb://127.0.0.1:27017/?replicaSet=rs0",
            defaultDatabase: "admin",
            connectTimeoutMS: 8_000,
            maximumReconnectAttempts: 0,
            ssh: SSHTunnelOptions(host: "bastion.test", user: "kalki", authKind: .privateKey)
        )
        let hub = await SessionHub()
        let session = await hub.open(target)
        await session.useTunnelProvider(LoopbackRelayTunnel(relay: relay))
        do {
            try await session.connect()
        } catch {
            await hub.closeAll()
            throw XCTSkip("dev mongod on 127.0.0.1:27017 unavailable: \(error)")
        }

        let notes = await session.notes
        XCTAssertEqual(notes.count, 1)
        XCTAssertTrue(notes[0].contains("pinned to one member"), notes[0])

        await hub.close(id: target.id)
        let stillTunnelled = await session.isTunnelled
        XCTAssertFalse(stillTunnelled, "closing the hub connection left the tunnel open")
    }
}

// MARK: - Test relay

/// A minimal TCP forwarder used only by ``LoopbackRelayTunnel``.
///
/// It stands in for the ssh child process so the session-level contract can be tested; it is not
/// a mock of any data, only of the transport hop.
final class TCPRelay: @unchecked Sendable {

    private let lock = NSLock()
    private var listener: Int32 = -1
    private var running = false
    private var thread: Thread?

    func start(forwardingTo remote: SSHEndpoint) throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw SSHTunnelFailure(.localPortUnavailable, "relay: no socket")
        }
        var reuse: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                Darwin.bind(descriptor, raw, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(descriptor, 16) == 0 else {
            close(descriptor)
            throw SSHTunnelFailure(.localPortUnavailable, "relay: bind failed")
        }

        var assigned = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &assigned) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                getsockname(descriptor, raw, &length)
            }
        }
        let port = Int(UInt16(bigEndian: assigned.sin_port))

        lock.lock()
        listener = descriptor
        running = true
        lock.unlock()

        let thread = Thread { [weak self] in self?.acceptLoop(remote: remote) }
        thread.stackSize = 512 * 1024
        thread.start()
        self.thread = thread
        return port
    }

    func stop() {
        lock.lock()
        let descriptor = listener
        listener = -1
        running = false
        lock.unlock()
        if descriptor >= 0 { close(descriptor) }
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    private var listenerDescriptor: Int32 {
        lock.lock()
        defer { lock.unlock() }
        return listener
    }

    private func acceptLoop(remote: SSHEndpoint) {
        while isRunning {
            let descriptor = listenerDescriptor
            guard descriptor >= 0 else { return }
            let client = accept(descriptor, nil, nil)
            guard client >= 0 else {
                if isRunning { continue } else { return }
            }
            let upstream = Self.connect(to: remote)
            guard upstream >= 0 else {
                close(client)
                continue
            }
            Self.pump(client, upstream)
        }
    }

    private static func connect(to remote: SSHEndpoint) -> Int32 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return -1 }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(remote.port).bigEndian
        address.sin_addr.s_addr = inet_addr(remote.host)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                Darwin.connect(descriptor, raw, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if result != 0 {
            close(descriptor)
            return -1
        }
        return descriptor
    }

    /// Copies both directions on two detached threads, closing both ends when either side stops.
    private static func pump(_ a: Int32, _ b: Int32) {
        let done = DispatchGroup()
        for (from, to) in [(a, b), (b, a)] {
            done.enter()
            Thread.detachNewThread {
                var buffer = [UInt8](repeating: 0, count: 32 * 1024)
                while true {
                    let read = buffer.withUnsafeMutableBytes { recv(from, $0.baseAddress, $0.count, 0) }
                    guard read > 0 else { break }
                    var written = 0
                    var failed = false
                    while written < read {
                        let sent = buffer.withUnsafeBytes {
                            send(to, $0.baseAddress?.advanced(by: written), read - written, 0)
                        }
                        guard sent > 0 else { failed = true; break }
                        written += sent
                    }
                    if failed { break }
                }
                shutdown(to, SHUT_WR)
                done.leave()
            }
        }
        Thread.detachNewThread {
            done.wait()
            close(a)
            close(b)
        }
    }
}
