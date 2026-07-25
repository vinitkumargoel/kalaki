import Darwin
import Foundation

// MARK: - Endpoints

/// One `host:port` pair, either end of a forward.
public struct SSHEndpoint: Sendable, Hashable, CustomStringConvertible {
    public var host: String
    public var port: Int

    public init(host: String, port: Int) {
        self.host = host
        self.port = port
    }

    /// `bastion.example.com:22`, or `[::1]:27017` for a literal IPv6 address — the bracket form
    /// is what both `ssh -L` and a MongoDB URI expect, so rendering it here keeps the two in step.
    public var description: String {
        host.contains(":") ? "[\(host)]:\(port)" : "\(host):\(port)"
    }
}

// MARK: - Configuration

/// Everything a tunnel provider needs to open one SSH connection and its port forwards.
///
/// Deliberately **not** `Hashable` or `Codable`: it can carry a password or a key passphrase and
/// must never end up in a hash-consed cache, a log line, or `connections.json`. Use
/// ``redactedDescription`` anywhere a human or a file has to see it.
public struct SSHTunnelConfig: Sendable {

    /// How the bastion authenticates us. The password/passphrase live here and nowhere else.
    public enum Authentication: Sendable {
        /// Whatever `~/.ssh/config` and the running `ssh-agent` provide — the case that covers
        /// hardware keys, jump hosts and 2FA prompts for free.
        case agent
        /// An explicit identity file. `passphrase` is `nil` for an unencrypted key.
        case privateKey(path: String, passphrase: String?)
        /// Interactive password authentication, answered through `SSH_ASKPASS`.
        case password(String)
    }

    /// The bastion.
    public var host: String
    public var port: Int
    public var user: String
    public var authentication: Authentication

    /// Every MongoDB host that must become reachable. One `-L` is emitted per entry so a replica
    /// set's whole seed list survives the rewrite (see ``MongoURIRewriter/tunnelPlan(for:)``).
    public var remotes: [SSHEndpoint]

    /// Passed to ssh as `ConnectTimeout`; bounds the TCP connect to the bastion only.
    public var connectTimeoutSeconds: Int

    /// How long ``SSHTunnelProviding/open(_:)`` waits for the local listener to start accepting
    /// before it gives up. Covers auth, which on a 2FA bastion can be slow.
    public var readinessTimeoutSeconds: Double

    public init(
        host: String,
        port: Int = 22,
        user: String,
        authentication: Authentication = .agent,
        remotes: [SSHEndpoint],
        connectTimeoutSeconds: Int = 15,
        readinessTimeoutSeconds: Double = 30
    ) {
        self.host = host
        self.port = port
        self.user = user
        self.authentication = authentication
        self.remotes = remotes
        self.connectTimeoutSeconds = connectTimeoutSeconds
        self.readinessTimeoutSeconds = readinessTimeoutSeconds
    }

    /// `kalki@bastion.example.com:22 → 10.0.0.5:27017` — safe for logs and error copy.
    public var redactedDescription: String {
        let forwards = remotes.map(\.description).joined(separator: ", ")
        return "\(user)@\(host):\(port) → \(forwards)"
    }

    /// True when ssh will have to ask for a secret, which decides whether the `SSH_ASKPASS`
    /// helper is installed and whether `BatchMode` can stay on.
    var needsSecretPrompt: Bool {
        switch authentication {
        case .agent: return false
        case .password: return true
        case .privateKey(_, let passphrase): return !(passphrase ?? "").isEmpty
        }
    }

    /// The secret ssh will be prompted for, if any. Never rendered, never logged.
    var promptSecret: String? {
        switch authentication {
        case .agent: return nil
        case .password(let password): return password
        case .privateKey(_, let passphrase):
            guard let passphrase, !passphrase.isEmpty else { return nil }
            return passphrase
        }
    }
}

// MARK: - Handle

/// A live tunnel: which local ports stand in for which remote hosts, how to hear about its death,
/// and how to shut it down.
public final class SSHTunnelHandle: Sendable {

    /// One `-L` forward: `local` on the loopback stands in for `remote` on the far side.
    public struct Forward: Sendable, Hashable {
        public let remote: SSHEndpoint
        public let local: SSHEndpoint

        public init(remote: SSHEndpoint, local: SSHEndpoint) {
            self.remote = remote
            self.local = local
        }
    }

    /// The bastion this tunnel runs through, for error copy.
    public let bastion: SSHEndpoint

    /// Forwards in the same order as ``SSHTunnelConfig/remotes``, so a caller can zip the two.
    public let forwards: [Forward]

    /// Fires exactly once if the tunnel dies on its own, then finishes. A deliberate ``close()``
    /// finishes the stream without emitting, so a caller can tell "I closed it" from "it died".
    public let events: AsyncStream<SSHTunnelEvent>

    private let closer: @Sendable () async -> Void

    init(
        bastion: SSHEndpoint,
        forwards: [Forward],
        events: AsyncStream<SSHTunnelEvent>,
        closer: @escaping @Sendable () async -> Void
    ) {
        self.bastion = bastion
        self.forwards = forwards
        self.events = events
        self.closer = closer
    }

    /// The loopback endpoints, in seed order — what the rewritten URI dials.
    public var localEndpoints: [SSHEndpoint] { forwards.map(\.local) }

    public func localEndpoint(for remote: SSHEndpoint) -> SSHEndpoint? {
        forwards.first { $0.remote == remote }?.local
    }

    /// Terminates the tunnel. Idempotent, and guaranteed to leave no child process behind.
    public func close() async { await closer() }
}

/// What a tunnel tells its owner. Only one thing so far, but the stream shape means a future
/// NIOSSH implementation can report re-keying or channel-level events without a source break.
public enum SSHTunnelEvent: Sendable, Equatable {
    /// The tunnel went away without anyone asking it to.
    case died(KalkiError)
}

// MARK: - Provider protocol

/// The seam between "we shell out to `/usr/bin/ssh`" and "we speak SSH ourselves".
///
/// ``ProcessTunnel`` is the shipping implementation. A `NIOSSHTunnel` built on `swift-nio-ssh`
/// (direct-tcpip channels, no external binary, structured errors) is the intended second
/// implementation and is why this protocol exists at all: everything above this line — the URI
/// rewrite, the session lifetime, the reconnect loop, the error copy — is written against the
/// protocol and the handle, so swapping the transport is a one-line change in
/// ``MongoSession``. That dependency cannot be added to `Package.swift` today, which is the only
/// reason the process implementation is the one that ships.
public protocol SSHTunnelProviding: Sendable {
    /// Opens the tunnel and returns only once every forward's local port is accepting, or throws
    /// an already-classified ``SSHTunnelFailure``.
    func open(_ config: SSHTunnelConfig) async throws -> SSHTunnelHandle
}

// MARK: - Failures

/// Why a tunnel could not be opened, or why it stopped.
///
/// The `kind` exists so tests and callers can branch precisely; ``kalkiError`` is what a user
/// ever reads. Every message starts with "SSH tunnel:" because the single worst failure mode of
/// this feature is a tunnel problem that reads like a MongoDB problem and sends the user off to
/// check credentials that were never the issue.
public struct SSHTunnelFailure: Error, Equatable, LocalizedError {

    public enum Kind: String, Sendable, Equatable {
        /// `/usr/bin/ssh` is absent or not executable.
        case binaryMissing
        /// The bastion refused the connection, could not be resolved, or never answered.
        case hostUnreachable
        /// publickey/password/keyboard-interactive all denied.
        case authenticationFailed
        /// Unknown host key, or a key that no longer matches `~/.ssh/known_hosts`.
        case hostKeyRejected
        /// The bastion is fine but could not reach the MongoDB host behind it.
        case forwardFailed
        /// The tunnel was up and serving, then the ssh process exited.
        case diedAfterConnect
        /// The local listener never started accepting inside the readiness budget.
        case timedOut
        /// The loopback port could not be reserved — the machine is out of ephemeral ports.
        case localPortUnavailable
        /// The combination asked for cannot be tunnelled safely (TLS, SRV, empty host list).
        case unsupportedCombination
        /// Kalki itself was not given enough to open a tunnel with — no bastion host/user, no
        /// MongoDB host to forward to, or the local askpass helper could not be written to disk.
        /// Distinct from ``unsupportedCombination`` on purpose: none of these are a TLS problem,
        /// and ``kalkiError`` used to fold them into the same bucket that genuine TLS-plus-tunnel
        /// refusals use, which is exactly the misattribution this file exists to prevent.
        case invalidConfiguration
        /// The caller cancelled while the tunnel was opening.
        case cancelled
    }

    public let kind: Kind

    /// Sentence the user reads, already carrying the "SSH tunnel:" prefix.
    public let detail: String

    /// The raw ssh stderr, kept for the log and for tests. Never contains a secret: the password
    /// travels in the environment, not in argv, and ssh does not echo it.
    public let transcript: String

    public init(_ kind: Kind, _ detail: String, transcript: String = "") {
        self.kind = kind
        self.detail = detail
        self.transcript = transcript
    }

    public var errorDescription: String? { detail }

    /// The classified error the rest of the app deals in.
    ///
    /// No new ``KalkiError`` case is introduced on purpose — every surface in the app switches
    /// exhaustively over that enum, so adding a case would be a cross-cutting edit for a
    /// distinction the user does not need. The `kind` above carries the precision; the prefix
    /// carries the attribution.
    public var kalkiError: KalkiError {
        switch kind {
        case .authenticationFailed, .hostKeyRejected:
            return .auth(detail)
        case .cancelled:
            return .cancelled
        case .unsupportedCombination:
            return .tls(detail)
        case .invalidConfiguration, .binaryMissing, .hostUnreachable, .forwardFailed,
             .diedAfterConnect, .timedOut, .localPortUnavailable:
            return .network(detail)
        }
    }
}

// MARK: - stderr classification

/// Turns what `/usr/bin/ssh` printed into a ``SSHTunnelFailure``.
///
/// The strings matched here were captured from OpenSSH 10.3 on macOS 26. They are matched
/// case-insensitively and by substring, because OpenSSH's wording drifts between releases while
/// the distinctive fragments ("Permission denied", "REMOTE HOST IDENTIFICATION HAS CHANGED")
/// have been stable for two decades.
enum SSHTunnelDiagnostics {

    static func classify(
        stderr: String,
        exitStatus: Int32?,
        bastion: SSHEndpoint,
        wasReady: Bool = false
    ) -> SSHTunnelFailure {
        if let matched = match(stderr: stderr, bastion: bastion) {
            return matched
        }

        let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let tail = lastMeaningfulLine(text)

        if wasReady {
            return SSHTunnelFailure(
                .diedAfterConnect,
                "SSH tunnel: the tunnel through \(bastion.host) closed unexpectedly."
                    + (tail.isEmpty ? "" : " \(tail)"),
                transcript: text
            )
        }

        let status = exitStatus.map { " (ssh exited with status \($0))" } ?? ""
        return SSHTunnelFailure(
            .hostUnreachable,
            "SSH tunnel: could not be opened through \(bastion.host)\(status)."
                + (tail.isEmpty ? "" : " \(tail)"),
            transcript: text
        )
    }

    /// Matches `stderr` against every known-fatal ssh signature, independent of exit status or
    /// process state. `nil` means the transcript has nothing recognisable in it — which is the
    /// ordinary, healthy case (ssh prints nothing on stderr while a tunnel is working), so a
    /// caller with only a transcript in hand and no exit status yet (the readiness gate, after
    /// its post-connect grace sleep) must not treat that as evidence of a failure. ``classify``
    /// itself calls this first and only falls back to "died" / "generic" once it has come back
    /// empty, so the two functions can never disagree about what counts as a match.
    static func match(stderr: String, bastion: SSHEndpoint) -> SSHTunnelFailure? {
        let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = text.lowercased()
        let tail = lastMeaningfulLine(text)

        // Host-key problems come first: an identification-changed banner also mentions
        // "Permission denied" further down, and misreading it as an auth failure would send the
        // user to rotate credentials over what is a possible man-in-the-middle.
        if lower.contains("remote host identification has changed")
            || lower.contains("host key verification failed")
            || lower.contains("key_from_blob")
            || lower.contains("differs from the key for the ip address") {
            let changed = lower.contains("remote host identification has changed")
            return SSHTunnelFailure(
                .hostKeyRejected,
                changed
                    ? "SSH tunnel: \(bastion.host) presented a host key that does not match the one "
                        + "in ~/.ssh/known_hosts. Kalki will not connect until you have checked why."
                    : "SSH tunnel: the host key for \(bastion.host) is not trusted yet. Connect once "
                        + "with `ssh \(bastion.host)` in Terminal to review and accept it.",
                transcript: text
            )
        }

        if lower.contains("permission denied")
            || lower.contains("too many authentication failures")
            || lower.contains("no supported authentication methods")
            || lower.contains("authentication failed") {
            return SSHTunnelFailure(
                .authenticationFailed,
                "SSH tunnel: \(bastion.host) rejected the credentials. \(tail)",
                transcript: text
            )
        }

        if lower.contains("could not resolve hostname") {
            return SSHTunnelFailure(
                .hostUnreachable,
                "SSH tunnel: \(bastion.host) could not be resolved.",
                transcript: text
            )
        }

        if lower.contains("connection refused") && !lower.contains("channel") {
            return SSHTunnelFailure(
                .hostUnreachable,
                "SSH tunnel: nothing is listening on \(bastion).",
                transcript: text
            )
        }

        if lower.contains("operation timed out") || lower.contains("connection timed out")
            || lower.contains("timed out") {
            return SSHTunnelFailure(
                .hostUnreachable,
                "SSH tunnel: \(bastion) did not answer in time.",
                transcript: text
            )
        }

        if lower.contains("no route to host") || lower.contains("network is unreachable")
            || lower.contains("host is down") {
            return SSHTunnelFailure(
                .hostUnreachable,
                "SSH tunnel: \(bastion.host) is unreachable from this Mac.",
                transcript: text
            )
        }

        // "channel 2: open failed: connect failed: Connection refused" — the bastion is fine, the
        // database host behind it is not. Also covers a server that forbids forwarding outright,
        // and a local bind conflict on the loopback port ssh was handed (`cannot listen to port` /
        // `bind: address already in use`) — the exact signature a squatter on the freed port
        // leaves behind.
        if lower.contains("open failed")
            || lower.contains("administratively prohibited")
            || lower.contains("cannot listen to port")
            || lower.contains("bind: address already in use") {
            return SSHTunnelFailure(
                .forwardFailed,
                "SSH tunnel: \(bastion.host) accepted the login but could not reach the MongoDB "
                    + "host through the forward. \(tail)",
                transcript: text
            )
        }

        return nil
    }

    /// The last non-empty line, minus OpenSSH's noisy banner lines — that is nearly always the
    /// sentence worth showing a user.
    private static func lastMeaningfulLine(_ text: String) -> String {
        let noise = ["@@@@", "IT IS POSSIBLE", "someone is doing something nasty", "The fingerprint"]
        let lines = text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { line in
                !line.isEmpty && !noise.contains { line.localizedCaseInsensitiveContains($0) }
            }
        return lines.last ?? ""
    }
}

// MARK: - Loopback port reservation

/// Reserves an ephemeral loopback port by letting the kernel pick one.
///
/// The obvious alternative — scan upwards until a `bind` succeeds — races every other process on
/// the machine and, worse, races *itself* when a replica set needs three ports at once. Binding
/// to port 0 and reading back what the kernel assigned is the only allocation that is correct
/// under concurrency. A window still exists between our `close` and ssh's `bind`, but it is a few
/// milliseconds wide and the kernel will not hand the same port out again in that time (it walks
/// the ephemeral range), whereas a scanning loop hands out collisions reliably.
enum LoopbackPort {

    /// A port on 127.0.0.1 that was free a moment ago.
    static func reserve() throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else {
            throw SSHTunnelFailure(
                .localPortUnavailable,
                "SSH tunnel: this Mac would not give Kalki a socket to reserve a local port."
            )
        }
        defer { Darwin.close(descriptor) }

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)

        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                bind(descriptor, raw, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            throw SSHTunnelFailure(
                .localPortUnavailable,
                "SSH tunnel: no free port is available on 127.0.0.1 (\(String(cString: strerror(errno))))."
            )
        }

        var assigned = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let read = withUnsafeMutablePointer(to: &assigned) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                getsockname(descriptor, raw, &length)
            }
        }
        guard read == 0, assigned.sin_port != 0 else {
            throw SSHTunnelFailure(
                .localPortUnavailable,
                "SSH tunnel: the kernel did not report which local port it assigned."
            )
        }
        return Int(UInt16(bigEndian: assigned.sin_port))
    }

    /// True when something accepts a TCP connection on 127.0.0.1:`port` right now.
    ///
    /// This is the readiness probe. Sleeping for a fixed interval and hoping ssh got there is the
    /// classic way to ship a tunnel that works on the developer's laptop and fails on a bastion
    /// with 2FA; actually connecting is the only proof.
    static func accepts(port: Int, timeoutMS: Int = 250) -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { Darwin.close(descriptor) }

        var timeout = timeval(
            tv_sec: __darwin_time_t(timeoutMS / 1000),
            tv_usec: __darwin_suseconds_t((timeoutMS % 1000) * 1000)
        )
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)

        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { raw in
                Darwin.connect(descriptor, raw, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }
}

// MARK: - Orphan protection

/// Every ssh child Kalki has spawned, so none of them can outlive the app.
///
/// `Process` does not kill its child when the parent exits — on macOS the child is re-parented to
/// launchd and keeps holding the forward open, which for a bastion session means an authenticated
/// connection to production surviving a quit. The normal path closes tunnels through
/// ``SessionHub/closeAll()``; this registry plus the `atexit` hook is the belt for a crash-free
/// but unclean exit.
enum SSHChildReaper {

    private static let lock = NSLock()
    private static var pids: Set<pid_t> = []
    private static var hookInstalled = false

    static func register(_ pid: pid_t) {
        lock.lock()
        defer { lock.unlock() }
        pids.insert(pid)
        guard !hookInstalled else { return }
        hookInstalled = true
        // A capture-free closure, so it is a plain C function pointer.
        atexit { SSHChildReaper.terminateAll() }
    }

    static func forget(_ pid: pid_t) {
        lock.lock()
        defer { lock.unlock() }
        pids.remove(pid)
    }

    /// Signals every still-registered child. Synchronous and allocation-light, because it also
    /// runs from `atexit`.
    static func terminateAll() {
        lock.lock()
        let doomed = pids
        pids.removeAll()
        lock.unlock()
        for pid in doomed where pid > 0 {
            kill(pid, SIGTERM)
        }
    }

    /// Test hook: how many children Kalki still believes it owns.
    static var liveCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pids.count
    }
}

// MARK: - Askpass helper

/// The `SSH_ASKPASS` program used to answer a password or key-passphrase prompt.
///
/// `/usr/bin/ssh` will not read a password from stdin without a controlling tty, so the only way
/// to answer non-interactively is the askpass hook. Two rules shape this:
///
/// * The secret is **never** an argument. `argv` is world-readable through `ps`, so a password on
///   the command line is a credential leak to every user on the machine.
/// * The secret is passed in the environment and only echoed by the helper. A process
///   environment is readable by the same user (`ps -E`) but not by others, and unlike a file it
///   leaves nothing on disk. The helper script itself is written 0700 into a 0700 private
///   directory and deleted as soon as authentication has finished.
struct SSHAskpassHelper {

    /// The environment variable the helper echoes. Named so it is obvious in a `ps -E` dump what
    /// it is and which app put it there.
    static let secretVariable = "KALKI_SSH_ASKPASS_SECRET"

    let directory: URL
    let script: URL

    static func install() throws -> SSHAskpassHelper {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("kalki-ssh-\(UUID().uuidString)", isDirectory: true)
        let script = directory.appendingPathComponent("askpass.sh")
        let body = """
            #!/bin/sh
            printf '%s\\n' "$\(secretVariable)"

            """
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try Data(body.utf8).write(to: script, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        } catch {
            throw SSHTunnelFailure(
                .invalidConfiguration,
                "SSH tunnel: Kalki could not prepare the password helper "
                    + "(\(error.localizedDescription)). Use a key-based login instead."
            )
        }
        return SSHAskpassHelper(directory: directory, script: script)
    }

    /// Removes the helper. Called from a `defer`, so it must never throw.
    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }
}

// MARK: - Process tunnel

/// Opens tunnels by running `/usr/bin/ssh -N -L …`.
///
/// Shelling out buys the whole of the user's SSH configuration for nothing: `~/.ssh/config`,
/// `ProxyJump` bastion chains, `ssh-agent`, hardware keys and 2FA prompts all work because the
/// system binary is doing the work. The cost is that failures arrive as English on stderr, which
/// is why ``SSHTunnelDiagnostics`` exists.
public actor ProcessTunnel: SSHTunnelProviding {

    /// The system ssh. Not configurable: an ssh binary from a user's `PATH` is an arbitrary
    /// program running with the user's keys.
    public static let executablePath = "/usr/bin/ssh"

    /// Shared instance — one is enough, it holds no per-tunnel state.
    public static let shared = ProcessTunnel()

    public init() {}

    // MARK: Argument construction

    /// The exact `argv` for a config. Static and pure so the test can assert on it without
    /// spawning anything — this is the function that must never be allowed to grow a secret.
    static func arguments(for config: SSHTunnelConfig, forwards: [SSHTunnelHandle.Forward]) -> [String] {
        var arguments: [String] = ["-N"]

        // Fail loudly instead of silently connecting without a forward: without this, ssh happily
        // stays up when the local bind fails and Kalki would dial a port nothing is listening on.
        arguments += ["-o", "ExitOnForwardFailure=yes"]
        // A tunnel whose peer has silently gone (sleeping laptop, NAT timeout) must die rather
        // than hang, so the session can report "SSH tunnel lost" and reconnect.
        arguments += ["-o", "ServerAliveInterval=15"]
        arguments += ["-o", "ServerAliveCountMax=3"]
        arguments += ["-o", "ConnectTimeout=\(config.connectTimeoutSeconds)"]

        switch config.authentication {
        case .agent:
            // Nothing may prompt: with no tty and no askpass, a prompt would hang until the
            // readiness deadline instead of failing with a usable message.
            arguments += ["-o", "BatchMode=yes"]
        case .privateKey(let path, let passphrase):
            let locked = !(passphrase ?? "").isEmpty
            arguments += ["-o", "BatchMode=\(locked ? "no" : "yes")"]
            arguments += ["-o", "PreferredAuthentications=publickey"]
            arguments += ["-o", "IdentitiesOnly=yes"]
            if locked { arguments += ["-o", "NumberOfPasswordPrompts=1"] }
            arguments += ["-i", path]
        case .password:
            // BatchMode would disable the askpass hook, so it has to be off here.
            arguments += ["-o", "BatchMode=no"]
            arguments += ["-o", "PreferredAuthentications=password,keyboard-interactive"]
            arguments += ["-o", "NumberOfPasswordPrompts=1"]
        }

        if config.port != 22 { arguments += ["-p", String(config.port)] }

        // One -L per remote: a replica set's seed list has to arrive intact or the driver will
        // dial a host that has no tunnel. `forward.remote.description` (not `.host`/`.port` raw)
        // is what puts brackets around an IPv6 literal — without them ssh's `-L` parser sees five
        // colon-separated fields instead of the four it expects and rejects the spec outright.
        for forward in forwards {
            arguments += [
                "-L",
                "127.0.0.1:\(forward.local.port):\(forward.remote.description)",
            ]
        }

        arguments.append("\(config.user)@\(config.host)")
        return arguments
    }

    // MARK: Opening

    public func open(_ config: SSHTunnelConfig) async throws -> SSHTunnelHandle {
        let bastion = SSHEndpoint(host: config.host, port: config.port)

        guard !config.remotes.isEmpty else {
            throw SSHTunnelFailure(
                .invalidConfiguration,
                "SSH tunnel: there is no MongoDB host to forward to."
            )
        }
        guard !config.host.isEmpty, !config.user.isEmpty else {
            throw SSHTunnelFailure(
                .invalidConfiguration,
                "SSH tunnel: the SSH host and user are both required."
            )
        }
        guard FileManager.default.isExecutableFile(atPath: Self.executablePath) else {
            throw SSHTunnelFailure(
                .binaryMissing,
                "SSH tunnel: \(Self.executablePath) is missing, so Kalki cannot open a tunnel."
            )
        }

        let forwards = try config.remotes.map {
            SSHTunnelHandle.Forward(
                remote: $0,
                local: SSHEndpoint(host: "127.0.0.1", port: try LoopbackPort.reserve())
            )
        }

        let askpass = config.needsSecretPrompt ? try SSHAskpassHelper.install() : nil
        // Authentication is finished by the time `open` returns, so the helper only has to live
        // for the body of this function.
        defer { askpass?.remove() }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: Self.executablePath)
        process.arguments = Self.arguments(for: config, forwards: forwards)

        var environment = ProcessInfo.processInfo.environment
        if let askpass, let secret = config.promptSecret {
            environment["SSH_ASKPASS"] = askpass.script.path
            // Without `force`, OpenSSH only uses askpass when there is no tty *and* DISPLAY is
            // set. `force` makes it unconditional, which is exactly what a GUI app wants.
            environment["SSH_ASKPASS_REQUIRE"] = "force"
            environment[SSHAskpassHelper.secretVariable] = secret
        } else {
            environment.removeValue(forKey: "SSH_ASKPASS")
            environment.removeValue(forKey: "SSH_ASKPASS_REQUIRE")
        }
        process.environment = environment

        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let transcript = TunnelTranscript()
        errorPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
            } else {
                transcript.append(data)
            }
        }

        let status = TunnelStatus()
        let (events, continuation) = AsyncStream<SSHTunnelEvent>.makeStream()

        process.terminationHandler = { finished in
            SSHChildReaper.forget(finished.processIdentifier)
            let ready = status.markExited(status: finished.terminationStatus)
            // A close() we asked for finishes the stream silently; anything else is news.
            if ready.wasReady, !ready.wasClosing {
                let failure = SSHTunnelDiagnostics.classify(
                    stderr: transcript.text,
                    exitStatus: finished.terminationStatus,
                    bastion: bastion,
                    wasReady: true
                )
                continuation.yield(.died(failure.kalkiError))
            }
            continuation.finish()
        }

        do {
            try process.run()
        } catch {
            continuation.finish()
            throw SSHTunnelFailure(
                .binaryMissing,
                "SSH tunnel: \(Self.executablePath) could not be started "
                    + "(\(error.localizedDescription))."
            )
        }
        SSHChildReaper.register(process.processIdentifier)

        // From here on every exit path must kill the child, or a failed open leaks a process.
        func abandon() {
            status.markClosing()
            if process.isRunning { process.terminate() }
            SSHChildReaper.forget(process.processIdentifier)
            errorPipe.fileHandleForReading.readabilityHandler = nil
        }

        do {
            try await waitForReadiness(
                process: process,
                status: status,
                transcript: transcript,
                forwards: forwards,
                bastion: bastion,
                deadline: Date().addingTimeInterval(config.readinessTimeoutSeconds)
            )
        } catch {
            abandon()
            throw error
        }

        status.markReady()

        return SSHTunnelHandle(
            bastion: bastion,
            forwards: forwards,
            events: events,
            closer: { [weak self] in
                await self?.terminate(process: process, status: status, pipe: errorPipe)
            }
        )
    }

    /// Polls the local listener and the child's liveness together, and lets whichever resolves
    /// first decide. Either the forward starts accepting, or ssh exits and its stderr explains
    /// why — waiting on only one of the two is how a tunnel ends up reported as a timeout when
    /// the real answer was "Permission denied" a hundred milliseconds in.
    private func waitForReadiness(
        process: Process,
        status: TunnelStatus,
        transcript: TunnelTranscript,
        forwards: [SSHTunnelHandle.Forward],
        bastion: SSHEndpoint,
        deadline: Date
    ) async throws {
        while true {
            if Task.isCancelled {
                throw SSHTunnelFailure(.cancelled, "SSH tunnel: opening was cancelled.")
            }
            if let exit = status.exitStatusIfExited {
                throw SSHTunnelDiagnostics.classify(
                    stderr: transcript.text,
                    exitStatus: exit,
                    bastion: bastion
                )
            }
            if forwards.allSatisfy({ LoopbackPort.accepts(port: $0.local.port) }) {
                // The probe connections above each opened a direct-tcpip channel. If the bastion
                // cannot reach the database host, ssh stays up but logs the refusal — this is the
                // only moment a forward failure is observable before the driver hits it.
                //
                // `accepts` only proves *something* answers on the loopback port — a squatter that
                // grabbed the port in the window between `LoopbackPort.reserve()` freeing it and
                // ssh binding it looks identical from here. Re-checking the exit status after
                // giving ssh a moment to either bind or give up, and running the full transcript
                // through the same classifier the rest of this file uses (not a narrower ad hoc
                // substring pair), is what tells a squatter's echo apart from a live tunnel.
                try? await Task.sleep(nanoseconds: 120_000_000)
                if let exit = status.exitStatusIfExited {
                    throw SSHTunnelDiagnostics.classify(
                        stderr: transcript.text,
                        exitStatus: exit,
                        bastion: bastion
                    )
                }
                if let failure = SSHTunnelDiagnostics.match(stderr: transcript.text, bastion: bastion) {
                    throw failure
                }
                return
            }
            if Date() >= deadline {
                let text = transcript.text
                if !text.isEmpty {
                    throw SSHTunnelDiagnostics.classify(stderr: text, exitStatus: nil, bastion: bastion)
                }
                throw SSHTunnelFailure(
                    .timedOut,
                    "SSH tunnel: \(bastion.host) did not open the forward in time.",
                    transcript: text
                )
            }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
    }

    /// SIGTERM, then SIGKILL if ssh is still there. Returns only once the child is gone, so a
    /// caller that closes and immediately reopens cannot collide with its own leftovers.
    private func terminate(process: Process, status: TunnelStatus, pipe: Pipe) async {
        status.markClosing()
        pipe.fileHandleForReading.readabilityHandler = nil
        guard process.isRunning else {
            SSHChildReaper.forget(process.processIdentifier)
            return
        }
        process.terminate()
        for _ in 0 ..< 20 where process.isRunning {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        SSHChildReaper.forget(process.processIdentifier)
    }
}

// MARK: - Shared mutable boxes

/// Accumulates ssh's stderr from the pipe's reader thread.
final class TunnelTranscript: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()

    func append(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        // A misbehaving ssh could print forever; the interesting lines are all at the start.
        guard buffer.count < 64 * 1024 else { return }
        buffer.append(data)
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return String(decoding: buffer, as: UTF8.self)
    }
}

/// The three facts about a tunnel that the readiness loop, the termination handler and `close()`
/// all need to agree on, behind one lock.
final class TunnelStatus: @unchecked Sendable {
    private let lock = NSLock()
    private var ready = false
    private var closing = false
    private var exitStatus: Int32?

    func markReady() {
        lock.lock()
        defer { lock.unlock() }
        ready = true
    }

    func markClosing() {
        lock.lock()
        defer { lock.unlock() }
        closing = true
    }

    /// Records the exit and reports what the tunnel's state was at that moment, so the
    /// termination handler can tell a requested shutdown from a death.
    func markExited(status: Int32) -> (wasReady: Bool, wasClosing: Bool) {
        lock.lock()
        defer { lock.unlock() }
        exitStatus = status
        return (ready, closing)
    }

    var exitStatusIfExited: Int32? {
        lock.lock()
        defer { lock.unlock() }
        return exitStatus
    }
}
