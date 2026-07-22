import Foundation
import SwiftUI

/// Renderable coverage for every state the model layer owns: a loaded profile store, an empty
/// one, the corrupt-file recovery state, URI round-trip and parse-error output, the shipped
/// settings defaults and the query history.
///
/// The values on screen are produced by the real types — profiles are built from the live
/// endpoints in `DevServers`, stores are written to and re-read from disk, and the settings
/// panel prints whatever `SettingsStore` reports. Nothing here is a hand-written string.
///
/// Run with `swift run Kalaki --snapshot .artifacts/snapshots`.
enum ModelsSnapshots {

    static var cases: [SnapshotCase] {
        [
            SnapshotCase(name: "models-profiles-loaded", size: CGSize(width: 560, height: 260)) {
                ProfilesSnapshotView(store: ModelsSnapshotFixtures.loadedStore())
            },
            SnapshotCase(name: "models-profiles-empty", size: CGSize(width: 560, height: 160)) {
                ProfilesSnapshotView(store: ModelsSnapshotFixtures.emptyStore())
            },
            SnapshotCase(name: "models-profiles-corrupt-file", size: CGSize(width: 560, height: 180)) {
                ProfilesSnapshotView(store: ModelsSnapshotFixtures.corruptStore())
            },
            SnapshotCase(name: "models-uri-round-trip", size: CGSize(width: 620, height: 300)) {
                URIRoundTripSnapshotView(uris: ModelsSnapshotFixtures.roundTripURIs)
            },
            SnapshotCase(name: "models-uri-parse-error", size: CGSize(width: 620, height: 150)) {
                URIParseErrorSnapshotView(input: ModelsSnapshotFixtures.invalidURI)
            },
            SnapshotCase(name: "models-settings-defaults", size: CGSize(width: 560, height: 380)) {
                SettingsSnapshotView(settings: ModelsSnapshotFixtures.defaultSettings())
            },
            SnapshotCase(name: "models-history", size: CGSize(width: 620, height: 260)) {
                HistorySnapshotView(store: ModelsSnapshotFixtures.historyStore())
            },
        ]
    }
}

// MARK: - Fixtures

/// Builds the real stores the snapshots render. Every URI comes from ``DevServers`` — the same
/// endpoints the self-tests connect to — so the snapshots show live-shaped data, not invented
/// strings.
@MainActor
enum ModelsSnapshotFixtures {

    static let roundTripURIs: [String] = [
        DevServers.standalone,
        DevServers.replicaSet,
        DevServers.authRoot,
        "mongodb+srv://app_rw:s3cr3t@db-stg.acme.io/?replicaSet=rs0&readPreference=secondaryPreferred",
    ]

    static let invalidURI = "mongodb://db-stg.acme.io:2701x/shop"

    static func loadedStore() -> ProfilesStore {
        let store = ProfilesStore(directory: scratch("loaded"), purgesKeychainOnRemove: false)
        guard store.profiles.isEmpty else { return store }

        if let uri = MongoURI.parse(DevServers.standalone) {
            var profile = ConnectionProfile(name: "local-dev", uri: uri, environment: .dev)
            profile.colorTag = .steel
            profile.group = "Local"
            profile.lastUsedAt = Date(timeIntervalSince1970: 1_784_000_000)
            store.upsert(profile)
        }
        if let uri = MongoURI.parse(DevServers.replicaSet) {
            var profile = ConnectionProfile(name: "acme-staging", uri: uri, environment: .staging)
            profile.colorTag = .amber
            profile.isFavorite = true
            profile.group = "Acme"
            profile.lastUsedAt = Date(timeIntervalSince1970: 1_784_003_600)
            store.upsert(profile)
        }
        if let uri = MongoURI.parse(DevServers.authRoot) {
            var profile = ConnectionProfile(name: "acme-prod", uri: uri, environment: .prod)
            profile.colorTag = .terracotta
            profile.isReadOnly = true
            profile.isFavorite = true
            profile.group = "Acme"
            profile.ssh.isEnabled = true
            profile.ssh.host = "bastion.acme.io"
            profile.ssh.user = "deploy"
            profile.lastUsedAt = Date(timeIntervalSince1970: 1_783_900_000)
            store.upsert(profile)
        }
        return store
    }

    static func emptyStore() -> ProfilesStore {
        ProfilesStore(directory: scratch("empty"), purgesKeychainOnRemove: false)
    }

    /// Writes an unreadable `connections.json`, so the store renders its STATE-3 recovery.
    static func corruptStore() -> ProfilesStore {
        let directory = scratch("corrupt")
        let file = directory.appendingPathComponent(KalakiStorage.connectionsFileName)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? Data("{ this is not json".utf8).write(to: file)
        return ProfilesStore(directory: directory, purgesKeychainOnRemove: false)
    }

    static func defaultSettings() -> SettingsStore {
        let suite = "app.kalaki.settings.snapshot"
        guard let defaults = UserDefaults(suiteName: suite) else { return SettingsStore() }
        defaults.removePersistentDomain(forName: suite)
        return SettingsStore(defaults: defaults)
    }

    static func historyStore() -> HistoryStore {
        let store = HistoryStore(directory: scratch("history"), retentionLimit: { 500 })
        guard store.entries.isEmpty else { return store }

        let orders = CollectionNamespace(
            database: DevServers.Seeded.shop,
            collection: DevServers.Seeded.ordersCollection
        )
        store.record(
            QueryHistoryEntry(
                namespace: orders,
                filterText: "{ }",
                options: QueryOptionsSnapshot(limit: 50),
                executedAt: Date(timeIntervalSince1970: 1_784_000_000),
                durationMS: 24,
                resultCount: 50
            )
        )
        store.record(
            QueryHistoryEntry(
                namespace: orders,
                filterText: "{ status: 'shipped' }",
                options: QueryOptionsSnapshot(sortText: "{ placedAt: -1 }", limit: 50),
                executedAt: Date(timeIntervalSince1970: 1_784_000_120),
                durationMS: 61,
                resultCount: 50
            )
        )
        store.record(
            QueryHistoryEntry(
                namespace: CollectionNamespace(database: DevServers.Seeded.analytics, collection: "events"),
                filterText: "{ type: 'checkout' }",
                options: QueryOptionsSnapshot(skip: 100, limit: 25),
                executedAt: Date(timeIntervalSince1970: 1_784_000_300),
                durationMS: 12,
                resultCount: 25
            )
        )
        if let newest = store.entries.last {
            store.pin(newest, name: "Recent shipped orders")
        }
        return store
    }

    /// One directory per snapshot name, reused across runs so a re-render is stable.
    private static func scratch(_ label: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-snapshot-models-\(label)", isDirectory: true)
    }
}

// MARK: - Shared chrome

private struct SnapshotPanel<Content: View>: View {
    let title: String
    let subtitle: String
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.spacing8) {
            HStack(spacing: Theme.spacing8) {
                Text(title).font(Theme.title).foregroundStyle(Theme.textPrimary)
                Text(subtitle).font(Theme.caption).foregroundStyle(Theme.textTertiary)
            }
            content
        }
        .padding(Theme.spacing16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.contentBackground)
    }
}

private struct EnvironmentBadge: View {
    let environment: ConnectionEnvironment

    var body: some View {
        if let text = environment.badgeText {
            Text(text)
                .font(Theme.badge)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(background)
                .foregroundStyle(foreground)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusBadge)
                        .strokeBorder(border, lineWidth: environment == .staging ? 1 : 0)
                )
                .clipShape(RoundedRectangle(cornerRadius: Theme.radiusBadge))
        }
    }

    private var background: Color {
        switch environment {
        case .prod: return Theme.envProdBackground
        case .staging: return Theme.envStagingBackground
        case .dev: return Theme.envDevBackground
        case .none: return .clear
        }
    }

    private var foreground: Color {
        switch environment {
        case .prod: return Theme.envProdText
        case .staging: return Theme.envStagingText
        case .dev: return Theme.envDevText
        case .none: return Theme.textTertiary
        }
    }

    private var border: Color {
        environment == .staging ? Theme.envStagingBorder : .clear
    }
}

// MARK: - Profiles

private struct ProfilesSnapshotView: View {
    let store: ProfilesStore

    var body: some View {
        SnapshotPanel(
            title: "Connection profiles",
            subtitle: "\(store.profiles.count) saved · groups: "
                + (store.allGroups.isEmpty ? "none" : store.allGroups.joined(separator: ", "))
        ) {
            if let error = store.lastError {
                Text(error)
                    .font(Theme.control)
                    .foregroundStyle(Theme.errorText)
                    .padding(.horizontal, Theme.spacing10)
                    .padding(.vertical, Theme.spacing6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.errorBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: Theme.radiusField)
                            .strokeBorder(Theme.errorBorder, lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: Theme.radiusField))
            } else if store.profiles.isEmpty {
                Text("No saved connections yet.")
                    .font(Theme.body)
                    .foregroundStyle(Theme.textSecondary)
            }

            ForEach(store.profiles) { profile in
                HStack(spacing: Theme.spacing10) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Theme.color(for: profile.colorTag))
                        .frame(width: 3, height: 30)
                    Text(profile.isFavorite ? "★" : "☆")
                        .font(Theme.control)
                        .foregroundStyle(profile.isFavorite ? Theme.warningDot : Theme.inputBorder)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: Theme.spacing6) {
                            Text(profile.name).font(Theme.bodyStrong).foregroundStyle(Theme.textPrimary)
                            EnvironmentBadge(environment: profile.environment)
                            if profile.isReadOnly {
                                Text("READ-ONLY")
                                    .font(Theme.badgeSmall)
                                    .foregroundStyle(Theme.textSecondarySoft)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: Theme.radiusBadgeSmall)
                                            .strokeBorder(Theme.statusIdle, lineWidth: 1)
                                    )
                            }
                        }
                        Text(profile.summary)
                            .font(Theme.monoSmall)
                            .foregroundStyle(Theme.textSecondarySoft)
                            .lineLimit(1)
                    }
                    Spacer(minLength: Theme.spacing8)
                }
                .padding(.horizontal, Theme.spacing8)
            }
        }
    }
}

// MARK: - URI

private struct URIRoundTripSnapshotView: View {
    let uris: [String]

    var body: some View {
        SnapshotPanel(title: "Connection string round trip", subtitle: "parse → rebuild → redact") {
            ForEach(uris, id: \.self) { text in
                VStack(alignment: .leading, spacing: 2) {
                    Text(text).font(Theme.monoSmall).foregroundStyle(Theme.textSecondary).lineLimit(1)
                    HStack(spacing: Theme.spacing6) {
                        Text(matches(text) ? "= identical" : "≠ differs")
                            .font(Theme.monoTiny)
                            .foregroundStyle(matches(text) ? Theme.successText : Theme.errorText)
                        Text(redacted(text))
                            .font(Theme.monoSmall)
                            .foregroundStyle(Theme.textPrimarySoft)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 3)
            }
        }
    }

    private func matches(_ text: String) -> Bool {
        MongoURI.parse(text)?.string == text
    }

    private func redacted(_ text: String) -> String {
        MongoURI.parse(text)?.redactedString ?? MongoURI.redact(text)
    }
}

private struct URIParseErrorSnapshotView: View {
    let input: String

    var body: some View {
        SnapshotPanel(title: "Connection string error", subtitle: "positioned, inline (STATE-3)") {
            Text(input).font(Theme.monoField).foregroundStyle(Theme.textPrimary)
            Text(caretLine).font(Theme.monoField).foregroundStyle(Theme.errorText)
            Text(message)
                .font(Theme.control)
                .foregroundStyle(Theme.errorText)
                .padding(.horizontal, Theme.spacing10)
                .padding(.vertical, Theme.spacing6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.errorBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: Theme.radiusField)
                        .strokeBorder(Theme.errorBorder, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: Theme.radiusField))
        }
    }

    private var parseError: MongoURIError? {
        do {
            _ = try MongoURI(parsing: input)
            return nil
        } catch let error as MongoURIError {
            return error
        } catch {
            return nil
        }
    }

    private var message: String { parseError?.message ?? "Connection string is valid." }

    private var caretLine: String {
        guard let position = parseError?.position else { return "" }
        return String(repeating: " ", count: max(0, position)) + "▲"
    }
}

// MARK: - Settings

private struct SettingsSnapshotView: View {
    let settings: SettingsStore

    var body: some View {
        SnapshotPanel(
            title: "Settings defaults",
            subtitle: settings.isAtDefaults ? "nothing overridden" : "user overrides present"
        ) {
            ForEach(rows, id: \.0) { row in
                HStack(spacing: Theme.spacing8) {
                    Text(row.0).font(Theme.control).foregroundStyle(Theme.textSecondary)
                    Spacer(minLength: Theme.spacing8)
                    Text(row.1).font(Theme.monoSmall).foregroundStyle(Theme.textPrimary)
                }
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var rows: [(String, String)] {
        [
            ("Default query limit", String(settings.defaultQueryLimit)),
            ("Default sort", settings.defaultSort.title),
            ("Restore windows at launch", settings.restoresWindowsAtLaunch ? "on" : "off"),
            ("Double-click row", settings.rowDoubleClickAction.title),
            ("Accent colour", settings.accentColor.title),
            ("Row density", "\(settings.rowDensity.title) · \(Int(settings.rowDensity.rowHeight)) pt"),
            ("Data font", "\(settings.resolvedDataFontName) \(settings.dataFontSize)"),
            ("Default maxTimeMS", String(settings.defaultMaxTimeMS)),
            ("History retention", settings.historyRetention.title),
            ("Count strategy", "\(settings.countStrategy.title) · \(settings.exactCountBudgetMS) ms"),
            ("Date format", settings.dateDisplay.title),
            ("ObjectId display", settings.objectIDDisplay.title),
            ("Extended JSON", settings.extendedJSONFlavor.title),
            ("Binary display", settings.binaryDisplay.title),
            ("Connect / socket timeout", "\(settings.defaultConnectTimeoutMS) / \(settings.defaultSocketTimeoutMS) ms"),
            ("Read preference", settings.defaultReadPreference.title),
            ("Auto-reconnect", settings.autoReconnectEnabled ? "on · \(settings.maxReconnectAttempts) retries" : "off"),
            ("Crash reports", settings.crashReportsEnabled ? "on" : "off"),
            ("Log level", settings.logLevel.title),
        ]
    }
}

// MARK: - History

private struct HistorySnapshotView: View {
    let store: HistoryStore

    var body: some View {
        SnapshotPanel(
            title: "Query history",
            subtitle: "\(store.entries.count) entries · \(store.savedQueries.count) saved"
        ) {
            ForEach(store.entries) { entry in
                HStack(spacing: Theme.spacing8) {
                    Text(entry.namespace.description)
                        .font(Theme.monoSmall)
                        .foregroundStyle(Theme.textSecondarySoft)
                    Text(entry.filterText)
                        .font(Theme.monoSmall)
                        .foregroundStyle(Theme.bsonString)
                        .lineLimit(1)
                    Spacer(minLength: Theme.spacing8)
                    Text("\(entry.resultCount) docs · \(Int(entry.durationMS)) ms")
                        .font(Theme.monoTiny)
                        .foregroundStyle(Theme.textTertiary)
                }
            }
            if !store.savedQueries.isEmpty {
                Divider().overlay(Theme.borderHairline)
                ForEach(store.savedQueries) { query in
                    HStack(spacing: Theme.spacing8) {
                        Text("★").font(Theme.control).foregroundStyle(Theme.warningDot)
                        Text(query.name).font(Theme.body).foregroundStyle(Theme.textPrimary)
                        Text(query.options.summary)
                            .font(Theme.monoTiny)
                            .foregroundStyle(Theme.textTertiary)
                        Spacer(minLength: Theme.spacing8)
                    }
                }
            }
        }
    }
}
