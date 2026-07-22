import Foundation

/// T30 states audit — the STATE-6 connection-loss cycle, driven against a server this test owns
/// and physically kills.
///
///     swift run Kalaki --selftest states
///
/// Registration: `+ StateAuditSelfTests.cases` in `Registry.selfTests`.
///
/// The shared dev servers on 27017–27021 must stay up for the other suites, so this case forks
/// its own `mongod` on a scratch port under a temporary `--dbpath`, connects to it through the
/// real ``SessionHub`` / ``WorkspaceModel``, kills the process, and watches the banner and toast
/// the UI reads. Nothing else in the app exercises the lost → reconnecting → reconnected path
/// against a real socket; before this, all three states existed only as snapshots.
enum StateAuditSelfTests {

    static let area = "states"

    // MARK: - Scratch server

    /// A `mongod` this test started and is responsible for killing.
    final class ScratchServer {
        let port: Int
        let directory: URL
        private let executable: URL
        private var process: Process?

        init(executable: URL, port: Int) throws {
            self.executable = executable
            self.port = port
            directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("kalaki-t30-mongod-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }

        var uri: String { "mongodb://127.0.0.1:\(port)/kalaki_test_t30" }

        func start() throws {
            let process = Process()
            process.executableURL = executable
            process.arguments = [
                "--dbpath", directory.path,
                "--port", String(port),
                "--bind_ip", "127.0.0.1",
                "--logpath", directory.appendingPathComponent("mongod.log").path,
            ]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
            self.process = process
        }

        /// SIGKILL, so the server dies the way a crashed or unplugged one does — no clean
        /// shutdown handshake for the driver to notice politely.
        func kill() {
            guard let process, process.isRunning else { return }
            Foundation.kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
            self.process = nil
        }

        func tearDown() {
            kill()
            try? FileManager.default.removeItem(at: directory)
        }

        /// Waits until the port answers a TCP connect, so the test never races the fork.
        func waitUntilListening(seconds: Double = 30) async throws {
            let deadline = Date().addingTimeInterval(seconds)
            while Date() < deadline {
                if Self.isListening(port: port) { return }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            throw SelfTestFailure("mongod on port \(port) never started listening")
        }

        static func isListening(port: Int) -> Bool {
            let socketDescriptor = socket(AF_INET, SOCK_STREAM, 0)
            guard socketDescriptor >= 0 else { return false }
            defer { close(socketDescriptor) }
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = UInt16(port).bigEndian
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let result = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    Darwin.connect(socketDescriptor, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            return result == 0
        }

        /// `nil` when this machine has no `mongod`, which is the one honest reason to skip.
        static func locateExecutable() -> URL? {
            let candidates = ["/opt/homebrew/bin/mongod", "/usr/local/bin/mongod", "/usr/bin/mongod"]
            for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
                return URL(fileURLWithPath: path)
            }
            return nil
        }

        /// A free port in the ephemeral range, away from the shared 27017–27021 servers.
        static func freePort() -> Int {
            var port = Int.random(in: 27_200 ... 27_800)
            while isListening(port: port) { port = Int.random(in: 27_200 ... 27_800) }
            return port
        }
    }

    // MARK: - Cases

    static var cases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "connection-loss-raises-the-banner-and-reconnects") {
                guard let executable = ScratchServer.locateExecutable() else {
                    throw SelfTestFailure("no mongod on this machine — cannot stage a real server loss")
                }
                let server = try ScratchServer(executable: executable, port: ScratchServer.freePort())
                defer { server.tearDown() }
                try server.start()
                try await server.waitUntilListening()

                var profile = WorkspaceSelfTests.profile(name: "t30-scratch", uri: server.uri)
                profile.advanced.connectTimeoutMS = 3_000
                profile.advanced.socketTimeoutMS = 3_000
                let harness = WorkspaceSelfTests.makeHarness(profiles: [profile])
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                // The banner follows the *context* connection, so select it the way clicking the
                // sidebar row does — otherwise the shell has nothing to draw the banner for.
                model.sidebar.selection = .connection(profile.id)
                model.connect(profile)
                try await WorkspaceSelfTests.wait("the first connection") {
                    model.state(of: profile.id).isConnected
                }
                try expect(model.reconnecting == nil, "a healthy connection shows no STATE-6 banner")

                // Physically pull the server out from under the app.
                server.kill()
                let session = try expectUnwrap(harness.hub.session(id: profile.id), "live session")
                _ = try? await session.listDatabases()

                try await WorkspaceSelfTests.wait("the connection-loss banner", seconds: 20) {
                    model.reconnecting != nil
                }
                let banner = try expectUnwrap(model.reconnecting, "STATE-6 banner")
                try expectEqual(banner.name, profile.name, "the banner names the connection that dropped")
                try expect(banner.attempt >= 1, "the banner counts attempts, got \(banner.attempt)")
                try expect(
                    harness.toasts.toasts.isEmpty,
                    "STATE-6: the loss is the banner's job — it must not also toast"
                )

                // Bring it back and watch the banner clear itself.
                try server.start()
                try await server.waitUntilListening()
                try await WorkspaceSelfTests.wait("the reconnect to succeed", seconds: 60) {
                    model.state(of: profile.id).isConnected
                }
                try expect(model.reconnecting == nil, "the banner clears once the server answers again")

                let reconnected = harness.toasts.toasts.filter {
                    $0.message.contains("Reconnected to \(profile.name)")
                }
                try expectEqual(reconnected.count, 1, "exactly one Reconnected toast, got \(reconnected.count)")
                try expectEqual(reconnected[0].tone, .success, "the reconnect toast is a success toast")

                // The session really works again — a banner that lies is worse than no banner.
                let names = try await session.listDatabases()
                try expect(!names.isEmpty, "the recovered session can talk to the server")
            },

            /// The Settings › Connections auto-reconnect toggle and stepper used to write to
            /// disk and change nothing: `mongoTarget` hard-coded five attempts. This proves the
            /// preference now reaches the target the driver is handed.
            SelfTestCase.mainActor(area: area, name: "auto-reconnect-setting-reaches-the-driver") {
                let suiteName = "kalaki.t30.\(UUID().uuidString)"
                let defaults = try expectUnwrap(UserDefaults(suiteName: suiteName), "isolated defaults")
                defer { UserDefaults.standard.removeSuite(named: suiteName) }
                let settings = SettingsStore(defaults: defaults)
                let profile = WorkspaceSelfTests.profile(name: "t30-settings")

                try expectEqual(
                    profile.mongoTarget(applying: settings).maximumReconnectAttempts,
                    settings.maxReconnectAttempts,
                    "the default target follows the stored attempt count"
                )

                settings.maxReconnectAttempts = 2
                try expectEqual(
                    profile.mongoTarget(applying: settings).maximumReconnectAttempts,
                    2,
                    "changing the stepper changes what the driver is told"
                )

                settings.autoReconnectEnabled = false
                try expectEqual(
                    profile.mongoTarget(applying: settings).maximumReconnectAttempts,
                    0,
                    "turning reconnection off must stop the loop from ever starting"
                )
            },

            /// STATE-8: "long ops (>10 s) get a cancel affordance". The status bar spun forever
            /// with no way out before this; the threshold is lowered here so the case does not
            /// have to sleep ten seconds to see it.
            SelfTestCase.mainActor(area: area, name: "long-running-work-offers-a-cancel") {
                let profile = WorkspaceSelfTests.profile(name: "t30-activity")
                let harness = WorkspaceSelfTests.makeHarness(profiles: [profile])
                defer { Task { await harness.tearDown() } }
                let model = harness.model
                model.longRunningThresholdSeconds = 0.4

                let started = Date()
                let task = model.run("Cloning shop.orders") {
                    try await Task.sleep(nanoseconds: 30_000_000_000)
                }
                try expect(model.isBusy, "the status bar reports the work immediately")
                try expect(
                    model.longRunningActivity == nil,
                    "a young operation must not offer Cancel yet"
                )

                try await WorkspaceSelfTests.wait("the cancel affordance", seconds: 10) {
                    model.longRunningActivity != nil
                }
                try expectEqual(
                    model.longRunningActivity,
                    "Cloning shop.orders",
                    "the affordance names the operation it would stop"
                )

                model.cancelLongRunningActivity()
                _ = await task.value
                try expect(task.isCancelled, "Cancel actually cancels the task")
                try await WorkspaceSelfTests.wait("the activity to clear") { !model.isBusy }
                try expect(model.longRunningActivity == nil, "the affordance goes away with the work")
                try expect(
                    Date().timeIntervalSince(started) < 25,
                    "cancelling must not wait for the operation's own timeout"
                )
                try expect(
                    harness.toasts.toasts.allSatisfy { $0.tone != .error },
                    "a user-requested cancel is not an error to report"
                )
            },

            SelfTestCase.mainActor(area: area, name: "reconnect-gives-up-into-an-error-state") {
                guard let executable = ScratchServer.locateExecutable() else {
                    throw SelfTestFailure("no mongod on this machine — cannot stage a real server loss")
                }
                let server = try ScratchServer(executable: executable, port: ScratchServer.freePort())
                defer { server.tearDown() }
                try server.start()
                try await server.waitUntilListening()

                var profile = WorkspaceSelfTests.profile(name: "t30-gives-up", uri: server.uri)
                profile.advanced.connectTimeoutMS = 1_500
                profile.advanced.socketTimeoutMS = 1_500
                let harness = WorkspaceSelfTests.makeHarness(profiles: [profile])
                defer { Task { await harness.tearDown() } }
                let model = harness.model

                model.sidebar.selection = .connection(profile.id)
                model.connect(profile)
                try await WorkspaceSelfTests.wait("the first connection") {
                    model.state(of: profile.id).isConnected
                }

                server.kill()
                let session = try expectUnwrap(harness.hub.session(id: profile.id), "live session")
                _ = try? await session.listDatabases()

                // Never comes back: the loop must land on a designed error state, not spin forever.
                try await WorkspaceSelfTests.wait("the give-up error state", seconds: 60) {
                    if case .error = model.state(of: profile.id) { return true }
                    return false
                }
                guard case .error(let error) = model.state(of: profile.id) else {
                    throw SelfTestFailure("expected an error state")
                }
                try expect(
                    error.localizedDescription.contains("Reconnection gave up"),
                    "the copy explains that reconnection stopped: \(error.localizedDescription)"
                )
                try expect(model.reconnecting == nil, "the reconnecting banner stops once the loop gives up")
                let failure = try expectUnwrap(model.connectionError, "STATE-3 connection banner")
                try expect(
                    failure.retryable,
                    "giving up must leave a retryable banner, not a dead end"
                )
            },
        ]
    }
}
