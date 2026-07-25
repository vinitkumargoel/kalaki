import Foundation
import SwiftUI

// MARK: - Live fixtures

/// Runs the real CONN-5 probe against the dev servers and caches the outcome so a snapshot run
/// pays for each server once.
///
/// `SnapshotCase.view` is a synchronous main-actor closure, so the async probe is driven on a
/// detached task and waited on with a semaphore. Nothing inside ``ConnectionTestRunner`` hops to
/// the main actor (the runner is nonisolated and ``MongoSession`` is its own actor), so the wait
/// cannot deadlock. Every pixel in the failure and success snapshots therefore comes from a real
/// server round trip, not from a hand-written fixture.
enum ConnectionEditLiveFixtures {

    /// One server we snapshot against.
    struct Scenario {
        var key: String
        var uri: String
        var connectTimeoutMS: Int?
        var tls: Bool
        /// Overrides the password parsed out of `uri` — used to force an auth failure.
        var password: String?

        init(
            key: String,
            uri: String,
            connectTimeoutMS: Int? = nil,
            tls: Bool = false,
            password: String? = nil
        ) {
            self.key = key
            self.uri = uri
            self.connectTimeoutMS = connectTimeoutMS
            self.tls = tls
            self.password = password
        }
    }

    static let standalone = Scenario(key: "standalone", uri: DevServers.standalone, connectTimeoutMS: 4_000)
    static let replicaSet = Scenario(key: "replica-set", uri: DevServers.replicaSet, connectTimeoutMS: 4_000)
    static let auth = Scenario(key: "auth", uri: DevServers.authRoot, connectTimeoutMS: 4_000)
    static let badPassword = Scenario(
        key: "bad-password",
        uri: DevServers.authRoot,
        connectTimeoutMS: 4_000,
        password: "definitely-not-the-password"
    )
    static let refused = Scenario(key: "refused", uri: DevServers.refused, connectTimeoutMS: 2_000)
    static let badDNS = Scenario(key: "bad-dns", uri: DevServers.badDNS, connectTimeoutMS: 2_000)
    static let timingOut = Scenario(key: "timing-out", uri: DevServers.timingOut, connectTimeoutMS: 1_500)
    static let tlsMismatch = Scenario(
        key: "tls-mismatch",
        uri: DevServers.standalone,
        connectTimeoutMS: 4_000,
        tls: true
    )

    // MARK: Form

    /// The form the sheet would hold for a scenario. Falls back to the default form if the URI
    /// somehow will not parse, so a snapshot run never traps.
    static func form(_ scenario: Scenario) -> ConnectionForm {
        var form = ConnectionForm(name: "acme-staging", environment: .staging)
        if (try? form.apply(connectionString: scenario.uri)) == nil {
            form = ConnectionForm(name: "acme-staging", environment: .staging)
        }
        if let timeout = scenario.connectTimeoutMS { form.connectTimeoutText = String(timeout) }
        if scenario.tls { form.tlsEnabled = true }
        if let password = scenario.password { form.password = password }
        return form
    }

    // MARK: Cached probe

    private static let lock = NSLock()
    private static var cache: [String: TestResult] = [:]

    /// The real probe result for a scenario, hitting the live server on first use.
    static func result(_ scenario: Scenario) -> TestResult {
        lock.lock()
        if let cached = cache[scenario.key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let result = blockingRun(form(scenario))

        lock.lock()
        cache[scenario.key] = result
        lock.unlock()
        return result
    }

    /// The rendered state for a scenario, mapped by exactly the code the sheet uses.
    static func state(_ scenario: Scenario) -> ConnectionTestState {
        let form = form(scenario)
        return ConnectionEditViewModel.state(
            for: result(scenario),
            hostsSummary: form.hostsSummary,
            username: form.username,
            mechanismLabel: form.mechanismLabel,
            connectTimeoutMS: form.testTarget.connectTimeoutMS
        )
    }

    /// Box for the value handed back across the semaphore.
    private final class ResultBox: @unchecked Sendable {
        var value: TestResult?
    }

    private static func blockingRun(_ form: ConnectionForm) -> TestResult {
        let box = ResultBox()
        let semaphore = DispatchSemaphore(value: 0)
        let target = form.testTarget
        let secret = form.password.isEmpty ? nil : form.password
        let hosts = form.hostRows.compactMap(\.entry)
        let isSRV = form.isSRV

        Task.detached(priority: .userInitiated) {
            box.value = await ConnectionTestRunner.run(
                target: target,
                secret: secret,
                hosts: hosts,
                isSRV: isSRV,
                onPhase: { _ in }
            )
            semaphore.signal()
        }
        semaphore.wait()

        return box.value ?? TestResult(
            succeeded: false,
            phaseReached: .connecting,
            elapsedMS: 0,
            error: .server(code: nil, message: "The probe finished without a result.")
        )
    }
}

// MARK: - Snapshot scaffolding

/// Shared chrome so every case is rendered exactly the way the sheet appears on screen.
private struct SnapshotFrame<Content: View>: View {

    var padding: CGFloat = ConnectionEditSnapshots.framePadding
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .connectionEditorStaticRendering(true)
            .padding(padding)
            // The canvas is sized for the tallest tab, so a shorter one leaves slack. Filling
            // first and painting second keeps that slack scrim-coloured rather than transparent —
            // an unpainted band reads as a clipped render when the PNG is reviewed.
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.sheetScrim)
    }
}

/// A labelled test row, matching design 2e's `IDLE / TESTING / SUCCESS / FAILURE` gutter.
private struct LabelledTestRow: View {

    let label: String
    let state: ConnectionTestState
    var detailsExpanded: Bool = false

    var body: some View {
        HStack(alignment: .top, spacing: Theme.gapRow) {
            Text(label)
                .font(Theme.badge)
                .foregroundColor(Theme.textTertiary)
                .frame(width: 52, alignment: .leading)
                .padding(.top, 5)

            ConnectionTestRow(
                state: state,
                run: {},
                cancel: {},
                detailsExpanded: detailsExpanded
            )
        }
    }
}

// MARK: - Cases

/// Snapshot coverage for design 2d (the sheet) and 2e (the four test states).
///
/// Register with `+ ConnectionEditSnapshots.cases` in `Support/Registry.swift`.
enum ConnectionEditSnapshots {

    /// The sheet is 640 pt wide plus the frame's 26 pt scrim on each side. Taller than before
    /// because the tabs are now sectioned: the static renderer takes the sheet's ideal height, so
    /// the canvas has to be tall enough for the longest tab (General, three sections) to be shown
    /// whole rather than cropped.
    private static let sheetSize = CGSize(
        width: ConnectionEditMetrics.sheetWidth + 2 * framePadding,
        height: 940
    )
    private static let rowSize = CGSize(width: ConnectionEditMetrics.sheetWidth + 2 * framePadding, height: 132)

    /// Scrim margin around a snapshotted sheet — the same inset the live presentation uses.
    static let framePadding: CGFloat = ConnectionEditMetrics.scrimInset

    static var cases: [SnapshotCase] {
        sheetCases + testStateCases
    }

    // MARK: Sheet (2d)

    /// Secrets held for this process only: snapshots must never touch the user's Keychain.
    private final class EphemeralSecretsBackend: SecretsBackend, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: String] = [:]

        func set(_ secret: String, for key: String) throws {
            lock.lock(); defer { lock.unlock() }
            storage[key] = secret
        }

        func secret(for key: String) throws -> String? {
            lock.lock(); defer { lock.unlock() }
            return storage[key]
        }

        func delete(for key: String) throws {
            lock.lock(); defer { lock.unlock() }
            storage[key] = nil
        }

        @discardableResult func deleteAll() -> Bool {
            lock.lock(); defer { lock.unlock() }
            storage.removeAll()
            return true
        }

        func keys() -> [String] {
            lock.lock(); defer { lock.unlock() }
            return Array(storage.keys)
        }
    }

    @MainActor
    private static func sandboxStores() -> (ProfilesStore, SecretsStore) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalki-snapshots-connection-edit", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (
            ProfilesStore(directory: directory, purgesKeychainOnRemove: false),
            SecretsStore(backend: EphemeralSecretsBackend())
        )
    }

    @MainActor
    private static func model(
        _ form: ConnectionForm,
        tab: ConnectionEditTab,
        scenario: ConnectionEditLiveFixtures.Scenario? = nil
    ) -> ConnectionEditViewModel {
        var profile = form.makeProfile()
        profile.name = form.name
        let (profiles, secrets) = sandboxStores()
        // The profile never carries a password (CONN-6), so seed the sandbox vault the way a
        // previous save would have — that is where the sheet reads it back from.
        if !form.password.isEmpty {
            secrets.set(form.password, profileID: profile.id, field: .password)
        }
        if !form.keyPassphrase.isEmpty {
            secrets.set(form.keyPassphrase, profileID: profile.id, field: .keyPassphrase)
        }
        let model = ConnectionEditViewModel(
            request: ConnectionEditRequest(profile: profile),
            profiles: profiles,
            secrets: secrets,
            tab: tab
        )
        if let scenario {
            model.apply(
                result: ConnectionEditLiveFixtures.result(scenario),
                hostsSummary: form.hostsSummary,
                username: form.username,
                mechanismLabel: form.mechanismLabel,
                connectTimeoutMS: form.testTarget.connectTimeoutMS
            )
        }
        return model
    }

    private static var sheetCases: [SnapshotCase] {
        [
            // The flagship 2d frame: the auth-enforced server, so the Authentication tab shows a
            // real user, a Keychain-backed password and a live success pill.
            SnapshotCase(name: "connection-edit-sheet-auth", size: sheetSize) {
                SnapshotFrame {
                    ConnectionEditSheet(
                        model: model(
                            ConnectionEditLiveFixtures.form(ConnectionEditLiveFixtures.auth),
                            tab: .authentication,
                            scenario: ConnectionEditLiveFixtures.auth
                        ),
                        dismiss: {}
                    )
                }
            },

            // A real replica-set probe, so the pill reads rs0 (3 members).
            SnapshotCase(name: "connection-edit-sheet-success", size: sheetSize) {
                SnapshotFrame {
                    ConnectionEditSheet(
                        model: model(
                            ConnectionEditLiveFixtures.form(ConnectionEditLiveFixtures.replicaSet),
                            tab: .general,
                            scenario: ConnectionEditLiveFixtures.replicaSet
                        ),
                        dismiss: {}
                    )
                }
            },

            SnapshotCase(name: "connection-edit-sheet-general", size: sheetSize) {
                SnapshotFrame {
                    ConnectionEditSheet(
                        model: model(
                            ConnectionEditLiveFixtures.form(ConnectionEditLiveFixtures.replicaSet),
                            tab: .general
                        ),
                        dismiss: {}
                    )
                }
            },

            SnapshotCase(name: "connection-edit-sheet-tls", size: sheetSize) {
                SnapshotFrame {
                    ConnectionEditSheet(
                        model: model(
                            ConnectionEditLiveFixtures.form(ConnectionEditLiveFixtures.tlsMismatch),
                            tab: .tls,
                            scenario: ConnectionEditLiveFixtures.tlsMismatch
                        ),
                        dismiss: {}
                    )
                }
            },

            SnapshotCase(name: "connection-edit-sheet-ssh", size: sheetSize) {
                SnapshotFrame {
                    ConnectionEditSheet(model: sshModel(), dismiss: {})
                }
            },

            SnapshotCase(name: "connection-edit-sheet-advanced", size: sheetSize) {
                SnapshotFrame {
                    ConnectionEditSheet(
                        model: model(
                            ConnectionEditLiveFixtures.form(ConnectionEditLiveFixtures.standalone),
                            tab: .advanced,
                            scenario: ConnectionEditLiveFixtures.standalone
                        ),
                        dismiss: {}
                    )
                }
            },

            // New connection: empty form, Save unavailable, no test yet.
            SnapshotCase(name: "connection-edit-sheet-new", size: sheetSize) {
                SnapshotFrame {
                    ConnectionEditSheet(model: newModel(), dismiss: {})
                }
            },

            // A saved X.509 profile: the method is still selected and still saveable, the banner
            // says it cannot connect, and Test Connection has already refused (GAPS.md §1.2).
            SnapshotCase(name: "connection-edit-auth-unsupported-x509", size: sheetSize) {
                SnapshotFrame {
                    ConnectionEditSheet(model: unsupportedAuthModel(), dismiss: {})
                }
            },

            // TLS with every control the driver ignores switched on: client cert, key, passphrase
            // and allow-invalid all disabled; the CA file — which does work — left alone.
            SnapshotCase(name: "connection-edit-tls-unsupported", size: sheetSize) {
                SnapshotFrame {
                    ConnectionEditSheet(model: gatedTLSModel(), dismiss: {})
                }
            },

            // A malformed string: burnt-orange field, caret marker and the parser's own message.
            SnapshotCase(name: "connection-edit-sheet-invalid-string", size: sheetSize) {
                SnapshotFrame {
                    ConnectionEditSheet(model: invalidStringModel(), dismiss: {})
                }
            },

            // The two markings that change how the sheet reads rather than what it contains: the
            // PROD chip beside the title and the checked Read-only box in SAFETY. Rendered so the
            // pair can be confirmed by eye — the section grouping is only worth anything if the one
            // switch that blocks every write is visibly in the section named for it.
            SnapshotCase(name: "connection-edit-sheet-readonly-prod", size: sheetSize) {
                SnapshotFrame {
                    ConnectionEditSheet(model: readOnlyProductionModel(), dismiss: {})
                }
            },

            // The whole sheet carrying a real DNS failure, details open.
            SnapshotCase(name: "connection-edit-sheet-failure", size: sheetSize) {
                SnapshotFrame {
                    ConnectionEditSheet(
                        model: model(
                            ConnectionEditLiveFixtures.form(ConnectionEditLiveFixtures.badDNS),
                            tab: .general,
                            scenario: ConnectionEditLiveFixtures.badDNS
                        ),
                        dismiss: {},
                        detailsExpanded: true
                    )
                }
            },
        ]
    }

    @MainActor
    private static func sshModel() -> ConnectionEditViewModel {
        var form = ConnectionEditLiveFixtures.form(ConnectionEditLiveFixtures.replicaSet)
        form.ssh = SSHConfiguration(
            isEnabled: true,
            host: "bastion.acme.io",
            port: 22,
            user: "deploy",
            authKind: .privateKey,
            privateKeyPath: "~/.ssh/acme_staging_ed25519"
        )
        return model(form, tab: .ssh)
    }

    /// An X.509 profile pointed at the real standalone server. The test row is filled in by
    /// ``ConnectionEditViewModel/runTest()`` itself, which returns synchronously for a mechanism
    /// the driver cannot perform — no fixture, and no server is contacted.
    @MainActor
    private static func unsupportedAuthModel() -> ConnectionEditViewModel {
        var form = ConnectionEditLiveFixtures.form(ConnectionEditLiveFixtures.standalone)
        form.name = "acme-mtls"
        form.authMethod = .x509
        form.tlsEnabled = true
        form.tlsCAPath = "/etc/ssl/acme-ca.pem"
        let model = model(form, tab: .authentication)
        model.runTest()
        return model
    }

    /// A mutual-TLS profile: every setting the bundled driver drops is switched on, so the tab
    /// renders its banner, its disabled pickers and the enabled CA-file row side by side.
    @MainActor
    private static func gatedTLSModel() -> ConnectionEditViewModel {
        var form = ConnectionEditLiveFixtures.form(ConnectionEditLiveFixtures.standalone)
        form.name = "acme-mtls"
        form.tlsEnabled = true
        form.tlsCAPath = "/etc/ssl/acme-ca.pem"
        form.tlsCertificatePath = "/etc/ssl/acme-client.pem"
        form.tlsKeyPath = "/etc/ssl/acme-client.key"
        form.keyPassphrase = "key-passphrase"
        form.tlsAllowInvalidCertificates = true
        return model(form, tab: .tls)
    }

    /// A production, read-only profile on the real auth server: PROD chip in the header, both
    /// SAFETY boxes ticked, everything else the ordinary General tab.
    @MainActor
    private static func readOnlyProductionModel() -> ConnectionEditViewModel {
        var form = ConnectionEditLiveFixtures.form(ConnectionEditLiveFixtures.auth)
        form.name = "acme-prod"
        form.environment = .prod
        form.isReadOnly = true
        form.isFavorite = true
        return model(form, tab: .general)
    }

    @MainActor
    private static func newModel() -> ConnectionEditViewModel {
        let stores = sandboxStores()
        return ConnectionEditViewModel(
            request: ConnectionEditRequest(profile: nil),
            profiles: stores.0,
            secrets: stores.1,
            tab: .general
        )
    }

    @MainActor
    private static func invalidStringModel() -> ConnectionEditViewModel {
        let model = newModel()
        model.applyConnectionString("mongodb://app_rw@:27017,/shop")
        return model
    }

    // MARK: Test states (2e)

    private static var testStateCases: [SnapshotCase] {
        [
            // The 2e board itself: all four states stacked with their gutter labels.
            SnapshotCase(name: "connection-edit-test-states", size: CGSize(width: rowSize.width, height: 330)) {
                SnapshotFrame {
                    VStack(alignment: .leading, spacing: Theme.gapRow) {
                        LabelledTestRow(label: "IDLE", state: .idle)
                        LabelledTestRow(label: "TESTING", state: .testing(testingProgress))
                        LabelledTestRow(
                            label: "SUCCESS",
                            state: ConnectionEditLiveFixtures.state(ConnectionEditLiveFixtures.replicaSet)
                        )
                        LabelledTestRow(
                            label: "FAILURE",
                            state: ConnectionEditLiveFixtures.state(ConnectionEditLiveFixtures.badPassword)
                        )
                    }
                    .padding(Theme.gutter)
                    .background(Theme.sheetBackground)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSheet, style: .continuous))
                }
            },

            row("connection-edit-test-idle", .idle),
            row("connection-edit-test-testing", .testing(testingProgress)),
            row(
                "connection-edit-test-success",
                ConnectionEditLiveFixtures.state(ConnectionEditLiveFixtures.standalone)
            ),
            row(
                "connection-edit-test-success-replicaset",
                ConnectionEditLiveFixtures.state(ConnectionEditLiveFixtures.replicaSet)
            ),
            row(
                "connection-edit-test-failure-auth",
                ConnectionEditLiveFixtures.state(ConnectionEditLiveFixtures.badPassword),
                height: 156
            ),
            row(
                "connection-edit-test-failure-auth-details",
                ConnectionEditLiveFixtures.state(ConnectionEditLiveFixtures.badPassword),
                height: 220,
                detailsExpanded: true
            ),
            row(
                "connection-edit-test-failure-timeout",
                ConnectionEditLiveFixtures.state(ConnectionEditLiveFixtures.timingOut),
                height: 156
            ),
            row(
                "connection-edit-test-failure-dns",
                ConnectionEditLiveFixtures.state(ConnectionEditLiveFixtures.badDNS),
                height: 156
            ),
            row(
                "connection-edit-test-failure-refused",
                ConnectionEditLiveFixtures.state(ConnectionEditLiveFixtures.refused),
                height: 156
            ),
            row(
                "connection-edit-test-failure-tls",
                ConnectionEditLiveFixtures.state(ConnectionEditLiveFixtures.tlsMismatch),
                height: 156
            ),

            // Test blocked because the form is not yet valid (STATE-3).
            SnapshotCase(name: "connection-edit-test-disabled", size: rowSize) {
                SnapshotFrame {
                    ConnectionTestRow(
                        state: .idle,
                        isEnabled: false,
                        disabledReason: "Add at least one host before testing.",
                        run: {},
                        cancel: {}
                    )
                    .padding(Theme.gutter)
                    .background(Theme.sheetBackground)
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSheet, style: .continuous))
                }
            },
        ]
    }

    private static var testingProgress: ConnectionTestProgress {
        ConnectionTestProgress(phase: .connecting, target: "127.0.0.1:27018", isSRV: false)
    }

    private static func row(
        _ name: String,
        _ state: ConnectionTestState,
        height: CGFloat = 132,
        detailsExpanded: Bool = false
    ) -> SnapshotCase {
        SnapshotCase(name: name, size: CGSize(width: rowSize.width, height: height)) {
            SnapshotFrame {
                ConnectionTestRow(
                    state: state,
                    run: {},
                    cancel: {},
                    detailsExpanded: detailsExpanded
                )
                .padding(Theme.gutter)
                .background(Theme.sheetBackground)
                .clipShape(RoundedRectangle(cornerRadius: Theme.radiusSheet, style: .continuous))
            }
        }
    }
}
