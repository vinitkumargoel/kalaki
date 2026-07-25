import Foundation

// MARK: - Test states (CONN-5, design 2e)

/// Live progress of a connection test.
struct ConnectionTestProgress: Equatable, Sendable {
    var phase: TestPhase
    /// Host (or SRV name) the phase is working on — the design shows it after the phase text.
    var target: String
    /// SRV resolution is a different job from resolving a host name, and the design says so.
    var isSRV: Bool

    /// `Resolving SRV… db-stg.acme.io` / `Connecting… 127.0.0.1:27018`.
    var text: String {
        if phase == .resolving, isSRV { return "Resolving SRV… \(target)" }
        return "\(phase.rawValue) \(target)"
    }
}

/// A finished, successful test — everything the success pill needs, all from the real probe.
struct ConnectionTestSuccess: Equatable, Sendable {
    var version: String
    var topology: ServerInfo.Topology
    var setName: String?
    var memberCount: Int
    var elapsedMS: Double

    /// `✓ MongoDB 8.0.4 · rs0 (3 members) · 42 ms` (CONN-5).
    var pillText: String {
        var parts = ["MongoDB \(version)"]
        if let setName { parts.append("\(setName) (\(memberCount) members)") }
        else { parts.append(topology.rawValue) }
        return parts.joined(separator: " · ") + " · \(Int(elapsedMS.rounded())) ms"
    }

    init(info: ServerInfo, elapsedMS: Double) {
        version = info.version
        topology = info.topology
        setName = info.setName
        memberCount = max(info.members.count, info.hosts.count)
        self.elapsedMS = elapsedMS
    }
}

/// A finished, failed test, already worded for its cause (CONN-5 / STATE-3).
///
/// The classification itself is never redone here — it arrives on ``KalkiError`` from the
/// service layer; this type only chooses the sentence that goes with each case.
struct ConnectionTestFailure: Equatable, Sendable {

    /// Bold lead-in, e.g. `Authentication failed`.
    var headline: String
    /// Rest of the first line, e.g. `for user “app_rw” (SCRAM-SHA-256).`
    var continuation: String
    /// Second, softer line explaining the cause.
    var cause: String
    /// Raw error text behind `Details ⌄`.
    var details: String
    var isRetryable: Bool

    /// One line for VoiceOver, tooltips and the self-test log.
    var summary: String { "\(headline) \(continuation) \(cause)" }

    /// The panel shown when Kalki stops a test the bundled driver could never finish
    /// (``DriverCapabilities``). No server was contacted, so the copy must not imply one was —
    /// which is exactly why this is not routed through ``make(error:phase:…)``, whose auth branch
    /// says "Server reached in N ms".
    static func unsupportedMechanism(
        _ method: AuthMethod,
        error: KalkiError,
        hostsSummary: String
    ) -> ConnectionTestFailure {
        var causeLines = ["Nothing was sent to \(hostsSummary)."]
        if let remedy = DriverCapabilities.remedy(for: method) { causeLines.append(remedy) }
        return ConnectionTestFailure(
            headline: "\(method.title) is not supported",
            continuation: "— the bundled \(DriverCapabilities.driverName) driver authenticates with SCRAM only.",
            cause: causeLines.joined(separator: " "),
            details: [
                String(describing: error),
                error.errorDescription ?? "",
                "phase: not started · hosts: \(hostsSummary)",
            ].filter { !$0.isEmpty }.joined(separator: "\n"),
            isRetryable: false
        )
    }

    static func make(
        error: KalkiError,
        phase: TestPhase,
        elapsedMS: Double,
        hostsSummary: String,
        username: String,
        mechanismLabel: String,
        connectTimeoutMS: Int
    ) -> ConnectionTestFailure {

        let milliseconds = Int(elapsedMS.rounded())
        // `String(describing:)` already embeds the associated message for most cases, so the
        // localised description is only worth a second line when it says something new.
        let dump = String(describing: error)
        let described = error.errorDescription ?? ""
        var rawLines = [dump]
        if !described.isEmpty, !dump.contains(described) { rawLines.append(described) }
        rawLines.append("phase: \(phase.rawValue) · elapsed: \(milliseconds) ms · hosts: \(hostsSummary)")
        let raw = rawLines.joined(separator: "\n")

        switch error {
        case .auth:
            let who = username.isEmpty
                ? "— no credentials were sent (\(mechanismLabel))."
                : "for user “\(username)” (\(mechanismLabel))."
            return ConnectionTestFailure(
                headline: "Authentication failed",
                continuation: who,
                cause: "Server reached in \(milliseconds) ms — credentials or auth database are wrong.",
                details: raw,
                isRetryable: false
            )

        case .network(let message):
            return ConnectionTestFailure(
                headline: "Network unreachable",
                continuation: "— \(hostsSummary) did not accept a connection.",
                cause: message,
                details: raw,
                isRetryable: true
            )

        case .timeout:
            return ConnectionTestFailure(
                headline: "Timed out",
                continuation: "— no reply from \(hostsSummary) within \(connectTimeoutMS) ms.",
                cause: "The address may be wrong, or a VPN or firewall is dropping the connection.",
                details: raw,
                isRetryable: true
            )

        case .tls(let message):
            return ConnectionTestFailure(
                headline: "TLS error",
                continuation: "— the TLS handshake with \(hostsSummary) failed.",
                cause: message,
                details: raw,
                isRetryable: false
            )

        case .permissionDenied(let message):
            return ConnectionTestFailure(
                headline: "Permission denied",
                continuation: username.isEmpty ? "for this connection." : "for user “\(username)”.",
                cause: message,
                details: raw,
                isRetryable: false
            )

        case .parse(let message, _):
            return ConnectionTestFailure(
                headline: "Connection string rejected",
                continuation: "— the driver could not use it.",
                cause: message,
                details: raw,
                isRetryable: false
            )

        case .server(let code, let message):
            return ConnectionTestFailure(
                headline: "Server error",
                continuation: code.map { "— the server replied with code \($0)." }
                    ?? "— the server rejected the handshake.",
                cause: message,
                details: raw,
                isRetryable: true
            )

        case .readOnlyProfile:
            return ConnectionTestFailure(
                headline: "Read-only connection",
                continuation: "— Kalki blocked a write before it reached the server.",
                cause: error.errorDescription ?? "",
                details: raw,
                isRetryable: false
            )

        case .cancelled:
            return ConnectionTestFailure(
                headline: "Cancelled",
                continuation: "— the test was stopped after \(milliseconds) ms.",
                cause: "Nothing was changed.",
                details: raw,
                isRetryable: true
            )
        }
    }
}

/// The four states of the test row, exactly as designed in 2e.
enum ConnectionTestState: Equatable, Sendable {
    case idle
    case testing(ConnectionTestProgress)
    case success(ConnectionTestSuccess)
    case failure(ConnectionTestFailure)

    var isRunning: Bool {
        if case .testing = self { return true }
        return false
    }

    /// A failure is the one outcome that is a paragraph rather than a badge, so the footer gives
    /// it its own line instead of the sliver beside the button.
    var isFailure: Bool {
        if case .failure = self { return true }
        return false
    }
}

// MARK: - Runner

/// Runs the CONN-5 probe with live phase reporting.
///
/// `MongoSession.test()` is the authoritative probe and produces every result that involves the
/// server, but it reports only the phase it *reached*, at the end. To show the phase while it is
/// happening the runner performs the two phases that precede the handshake itself — the same two
/// `MongoSession.test()` performs, using the same ``MongoReachabilityProbe`` and the same
/// classifier — and hands over to `session.test()` as soon as a host has answered.
///
/// That means the expensive failures (DNS, refused, black-holed route) short-circuit here with
/// exactly the error `MongoSession.test()` would have produced, and everything that reaches a
/// live server is decided by `MongoSession.test()` itself after one cheap extra TCP connect.
enum ConnectionTestRunner {

    /// Runs a full test. Never throws; cancellation returns a `.cancelled` result.
    ///
    /// - Parameters:
    ///   - hosts: hosts to probe, in URI order. Empty (or `isSRV`, or an SSH-tunnelled target)
    ///     skips the TCP pre-probe.
    ///   - sshSecret: the SSH password or key passphrase currently on screen, unsaved. Passed
    ///     through so a tunnel can open using it without a round trip through the Keychain, for a
    ///     profile that has never been saved (or whose secret just changed).
    ///   - onPhase: called on every phase transition, before the work of that phase starts.
    static func run(
        target: MongoTarget,
        secret: String?,
        sshSecret: String? = nil,
        hosts: [(host: String, port: Int?)],
        isSRV: Bool,
        onPhase: @Sendable @escaping (ConnectionTestProgress) -> Void
    ) async -> TestResult {

        let clock = ContinuousClock()
        let start = clock.now
        func elapsed() -> Double {
            let duration = clock.now - start
            return Double(duration.components.seconds) * 1000
                + Double(duration.components.attoseconds) / 1e15
        }
        func label(_ index: Int) -> String {
            guard hosts.indices.contains(index) else { return target.uri }
            let entry = hosts[index]
            guard let port = entry.port else { return entry.host }
            return "\(entry.host):\(port)"
        }

        onPhase(ConnectionTestProgress(phase: .resolving, target: label(0), isSRV: isSRV))

        guard !hosts.isEmpty else {
            return TestResult(
                succeeded: false,
                phaseReached: .resolving,
                elapsedMS: elapsed(),
                error: .network("The connection string lists no hosts.")
            )
        }
        if Task.isCancelled {
            return TestResult(succeeded: false, phaseReached: .resolving, elapsedMS: elapsed(), error: .cancelled)
        }

        // Phase 2 — DNS + TCP. Skipped for SRV, whose real hosts only the driver knows, and for
        // an SSH-tunnelled target: the reachable endpoint there is the bastion, not the hosts in
        // the URI, and only `session.test()` (via its own tunnel-aware reachability probe) knows
        // how to reach it. Pre-probing the real hosts directly would report the bastion-only host
        // as unreachable even though the tunnel would have gotten there fine (the exact class of
        // lie CONN-4 exists to fix).
        if !isSRV, target.ssh == nil {
            var lastFailure = KalkiError.network("No host could be reached.")
            var reachable = false
            for index in hosts.indices {
                onPhase(ConnectionTestProgress(phase: .connecting, target: label(index), isSRV: false))
                if Task.isCancelled {
                    return TestResult(
                        succeeded: false, phaseReached: .connecting,
                        elapsedMS: elapsed(), error: .cancelled
                    )
                }
                let outcome = await MongoReachabilityProbe.probe(
                    host: hosts[index].host,
                    port: hosts[index].port ?? MongoURI.defaultPort,
                    timeoutMS: target.connectTimeoutMS
                )
                if case .reachable = outcome {
                    reachable = true
                    break
                }
                if case .failed(let error) = outcome { lastFailure = error }
            }
            guard reachable else {
                return TestResult(
                    succeeded: false,
                    phaseReached: .connecting,
                    elapsedMS: elapsed(),
                    error: lastFailure
                )
            }
        } else {
            onPhase(ConnectionTestProgress(phase: .connecting, target: label(0), isSRV: isSRV))
        }

        if Task.isCancelled {
            return TestResult(succeeded: false, phaseReached: .connecting, elapsedMS: elapsed(), error: .cancelled)
        }

        // Phase 3 — the real thing.
        onPhase(ConnectionTestProgress(phase: .authenticating, target: label(0), isSRV: isSRV))
        let session = MongoSession(target: target, secret: secret, sshSecret: sshSecret)
        let result = await session.test()
        await session.disconnect()
        return refiningTLSFailure(result, tcpProbed: !isSRV, target: target)
    }

    // MARK: TLS refinement

    /// Re-labels a driver-level "cannot connect" as a TLS failure when the socket demonstrably
    /// opened a moment earlier.
    ///
    /// MongoKitten reports an unreachable host and a rejected TLS handshake with the same generic
    /// message, so `MongoErrorClassifier` can only call both `.network`. Phase 2 of this runner
    /// already proved a plain TCP connection succeeds, so with `tls=true` in the URI the only
    /// thing left between that socket and a working session is the TLS handshake — which is
    /// exactly the distinction CONN-5 asks the sheet to draw.
    private static func refiningTLSFailure(
        _ result: TestResult,
        tcpProbed: Bool,
        target: MongoTarget
    ) -> TestResult {
        guard tcpProbed, !result.succeeded, case .network? = result.error, tlsRequested(in: target.uri)
        else { return result }

        var refined = result
        refined.error = .tls(
            "TLS handshake failed — the host accepted a plain TCP connection but not a TLS session. "
                + "Either the server is not listening for TLS, or its certificate was rejected."
        )
        return refined
    }

    /// `true` when the connection string asks for TLS (`tls=true` or the legacy `ssl=true`).
    private static func tlsRequested(in uri: String) -> Bool {
        guard let parsed = MongoURI.parse(uri) else { return false }
        for key in ["tls", "ssl"] where parsed.options[key]?.lowercased() == "true" { return true }
        return false
    }
}
