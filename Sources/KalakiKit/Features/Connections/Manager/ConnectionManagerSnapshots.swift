import Foundation
import SwiftUI

/// Renderable coverage for every state the connection manager owns (design 2c).
///
/// Run: `swift run Kalaki --snapshot .artifacts/snapshots`
enum ConnectionManagerSnapshots {

    private static let windowSize = CGSize(
        width: Theme.connectionsWidth,
        height: Theme.connectionsHeight
    )

    static var cases: [SnapshotCase] {
        [
            // The approved screen: six connections, two groups, two favourites, one live session.
            SnapshotCase(name: "connection-manager-loaded", size: windowSize) {
                ConnectionManagerSnapshotFixtures.window(.loaded)
            },

            // STATE-1: nothing saved yet.
            SnapshotCase(name: "connection-manager-empty", size: windowSize) {
                ConnectionManagerSnapshotFixtures.window(.empty)
            },

            // Live search with hits.
            SnapshotCase(name: "connection-manager-search-active", size: windowSize) {
                ConnectionManagerSnapshotFixtures.window(.searchActive)
            },

            // Live search with no hits (STATE-1).
            SnapshotCase(name: "connection-manager-search-no-matches", size: windowSize) {
                ConnectionManagerSnapshotFixtures.window(.searchNoMatches)
            },

            // ★ Favorites rail scope.
            SnapshotCase(name: "connection-manager-favorites", size: windowSize) {
                ConnectionManagerSnapshotFixtures.window(.favorites)
            },

            // An empty group scope.
            SnapshotCase(name: "connection-manager-empty-group", size: windowSize) {
                ConnectionManagerSnapshotFixtures.window(.emptyGroup)
            },

            // A connect in flight, with its Cancel.
            SnapshotCase(name: "connection-manager-connecting", size: windowSize) {
                ConnectionManagerSnapshotFixtures.window(.connecting)
            },

            // A classified connect failure (CONN-5) on the row.
            SnapshotCase(name: "connection-manager-connect-error", size: windowSize) {
                ConnectionManagerSnapshotFixtures.window(.connectError)
            },

            // No editor module installed: New / Edit disabled with a truthful tooltip.
            SnapshotCase(name: "connection-manager-editor-unavailable", size: windowSize) {
                ConnectionManagerSnapshotFixtures.window(.editorUnavailable)
            },

            // Every row treatment side by side.
            SnapshotCase(name: "connection-manager-row-states", size: CGSize(width: 700, height: 440)) {
                ConnectionManagerSnapshotFixtures.rowStates()
            },

            // CTX-8, rendered from the descriptor that builds the real NSMenu.
            SnapshotCase(name: "connection-manager-context-menu", size: CGSize(width: 460, height: 470)) {
                ConnectionManagerSnapshotFixtures.contextMenu()
            },

            // STATE-4 removal confirmation, and its PROD-weighted variant.
            SnapshotCase(name: "connection-manager-remove-confirm", size: CGSize(width: 470, height: 250)) {
                ConnectionManagerSnapshotFixtures.removeConfirm(production: false)
            },
            SnapshotCase(name: "connection-manager-remove-confirm-prod", size: CGSize(width: 470, height: 290)) {
                ConnectionManagerSnapshotFixtures.removeConfirm(production: true)
            },

            // The New Group… prompt from Move to Group ▸.
            SnapshotCase(name: "connection-manager-new-group-prompt", size: CGSize(width: 470, height: 230)) {
                ConnectionManagerSnapshotFixtures.groupPrompt()
            },
        ]
    }
}

// MARK: - Fixtures

/// Builds the real objects the snapshots render: a `ProfilesStore` written to (and re-read from)
/// disk, seeded with ``ConnectionManagerFixtures/designSixProfiles(now:)``.
@MainActor
enum ConnectionManagerSnapshotFixtures {

    enum Scenario: String {
        case loaded
        case empty
        case searchActive
        case searchNoMatches
        case favorites
        case emptyGroup
        case connecting
        case connectError
        case editorUnavailable
    }

    /// The whole 2c window in one state.
    static func window(_ scenario: Scenario) -> some View {
        let model = makeModel(scenario)
        return ConnectionManagerView(model: model, staticRendering: true)
            .frame(width: Theme.connectionsWidth, height: Theme.connectionsHeight)
            .background(Theme.contentBackground)
    }

    /// Every row treatment stacked, so a reviewer can compare them at a glance.
    static func rowStates() -> some View {
        let model = makeModel(.loaded)
        let profiles = model.store.profiles

        return VStack(alignment: .leading, spacing: Theme.spacing8) {
            SectionLabel("ROW STATES")
            VStack(spacing: Theme.spacing2) {
                labelled("selected · connected", profiles.first) { profile in
                    ConnectionRowView(
                        model: model, profile: profile, status: .connected, isSelected: true
                    )
                }
                labelled("read-only · production", profiles.dropFirst().first) { profile in
                    ConnectionRowView(model: model, profile: profile, status: .idle, isSelected: false)
                }
                labelled("hover actions", profiles.dropFirst(2).first) { profile in
                    ConnectionRowView(
                        model: model, profile: profile, status: .idle, isSelected: false, forceActions: true
                    )
                }
                labelled("connecting", profiles.dropFirst(3).first) { profile in
                    ConnectionRowView(model: model, profile: profile, status: .connecting, isSelected: false)
                }
                labelled("reconnecting", profiles.dropFirst(4).first) { profile in
                    ConnectionRowView(
                        model: model, profile: profile, status: .reconnecting(attempt: 2), isSelected: false
                    )
                }
                labelled("failed", profiles.dropFirst(5).first) { profile in
                    ConnectionRowView(
                        model: model,
                        profile: profile,
                        status: .failed(
                            headline: "Network unreachable",
                            detail: "Connection refused by 127.0.0.1:27099."
                        ),
                        isSelected: false
                    )
                }
            }
        }
        .padding(Theme.spacing16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.contentBackground)
    }

    /// CTX-8 drawn from `menuItems(for:)` — the same descriptor that builds the live menu.
    static func contextMenu() -> some View {
        let model = makeModel(.loaded)
        let profile = model.store.profiles.first
        let items = profile.map { model.menuItems(for: $0) } ?? []
        let groups = profile.map { model.groupMenuItems(for: $0) } ?? []

        return VStack(alignment: .leading, spacing: Theme.spacing8) {
            SectionLabel("CONNECTION ROW MENU", trailingNote: "— CTX-8")

            VStack(alignment: .leading, spacing: 0) {
                ForEach(items) { item in
                    if item.command == .remove {
                        Rectangle()
                            .fill(Theme.borderMid)
                            .frame(height: Theme.hairline)
                            .padding(.vertical, Theme.spacing4)
                    }
                    HStack(spacing: Theme.spacing6) {
                        Text(item.title)
                            .font(Theme.body)
                            .foregroundColor(menuColor(item))
                        if item.command == .moveToGroup {
                            Text("▸")
                                .font(Theme.caption)
                                .foregroundColor(Theme.textTertiary)
                        }
                        Spacer()
                        if !item.isEnabled {
                            Text("disabled")
                                .font(Theme.caption)
                                .foregroundColor(Theme.textTertiary)
                        }
                    }
                    .padding(.horizontal, Theme.spacing10)
                    .frame(height: 24)
                }
            }
            .padding(.vertical, Theme.spacing4)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                    .fill(Theme.contentBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                    .strokeBorder(Theme.inputBorder, lineWidth: Theme.hairline)
            )

            SectionLabel("MOVE TO GROUP ▸")
                .padding(.top, Theme.spacing8)

            VStack(alignment: .leading, spacing: 0) {
                ForEach(groups) { entry in
                    HStack(spacing: Theme.spacing6) {
                        Text(entry.isCurrent ? "✓" : " ")
                            .font(Theme.caption)
                            .foregroundColor(Theme.accent)
                            .frame(width: 10, alignment: .leading)
                        Text(entry.title)
                            .font(Theme.body)
                            .foregroundColor(Theme.textPrimarySoft)
                        Spacer()
                    }
                    .padding(.horizontal, Theme.spacing10)
                    .frame(height: 24)
                }
            }
            .padding(.vertical, Theme.spacing4)
            .background(
                RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                    .fill(Theme.contentBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                    .strokeBorder(Theme.inputBorder, lineWidth: Theme.hairline)
            )

            Spacer(minLength: 0)
        }
        .padding(Theme.spacing16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.railBackground)
    }

    /// The STATE-4 confirmation the Remove… command raises, with the real copy.
    static func removeConfirm(production: Bool) -> some View {
        let model = makeModel(.loaded)
        let profile = model.store.profiles.first {
            production ? $0.environment == .prod : $0.environment != .prod
        }
        let name = profile?.name ?? "connection"

        return ConfirmDialogView(
            request: ConfirmRequest(
                style: .destructive,
                title: "Remove “\(name)”?",
                message: profile.map { model.removalMessage(for: $0) } ?? "",
                confirmLabel: "Remove “\(ConfirmRequest.truncatedObjectName(name))”",
                countText: profile.map { model.summary(for: $0) },
                prodWeight: production
            ) { _ in },
            resolve: { _ in }
        )
        .padding(Theme.spacing20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.sheetScrim)
    }

    /// The New Group… prompt, mid-typing.
    static func groupPrompt() -> some View {
        let model = makeModel(.loaded)
        if let profile = model.store.profiles.first {
            model.beginNewGroup(for: profile)
            model.groupPrompt?.name = "Labs"
        }
        return ConnectionGroupPromptSheet(model: model, staticRendering: true)
            .padding(Theme.spacing20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.sheetScrim)
    }

    // MARK: Model construction

    static func makeModel(_ scenario: Scenario) -> ConnectionManagerModel {
        let directory = scratch(scenario.rawValue)
        try? FileManager.default.removeItem(at: directory)
        let store = ProfilesStore(directory: directory, purgesKeychainOnRemove: false)

        // The fixture ages are offsets from "now", and the rows render against the same instant,
        // so the "last used" column reads identically on every run without pinning a wall clock
        // that would put every profile in the renderer's future.
        let now = Date()
        if scenario != .empty {
            for profile in ConnectionManagerFixtures.designSixProfiles(now: now) {
                store.upsert(profile)
            }
            store.createGroup("Archive")
        }

        let model = ConnectionManagerModel(
            store: store,
            hub: SessionHub(),
            secrets: SecretsStore(backend: InMemorySecretsBackend()),
            toasts: ToastCenter(),
            confirms: ConfirmCenter()
        )
        model.selectedID = store.profiles.first?.id

        model.renderedEditorAvailability = (scenario != .editorUnavailable)

        switch scenario {
        case .loaded, .editorUnavailable:
            if let id = store.profiles.first?.id { model.renderedStatusOverrides[id] = .connected }
        case .empty:
            break
        case .searchActive:
            model.searchText = "acme"
        case .searchNoMatches:
            model.searchText = "atlas"
        case .favorites:
            model.rail = .favorites
            model.reconcileSelection()
        case .emptyGroup:
            model.rail = .group("Archive")
            model.reconcileSelection()
        case .connecting:
            if let id = store.profiles.first?.id { model.renderedStatusOverrides[id] = .connecting }
        case .connectError:
            if let id = store.profiles.first?.id {
                model.renderedStatusOverrides[id] = .failed(
                    headline: "Network unreachable",
                    detail: "Connection refused by 127.0.0.1:27099. Nothing is listening on that port."
                )
            }
        }
        return model
    }

    // MARK: Helpers

    private static func menuColor(_ item: ConnectionRowMenuItem) -> Color {
        if !item.isEnabled { return Theme.textTertiary }
        return item.isDestructive ? Theme.destructive : Theme.textPrimary
    }

    @ViewBuilder
    private static func labelled(
        _ caption: String,
        _ profile: ConnectionProfile?,
        @ViewBuilder row: (ConnectionProfile) -> some View
    ) -> some View {
        if let profile {
            VStack(alignment: .leading, spacing: 1) {
                Text(caption)
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                row(profile)
            }
        }
    }

    private static func scratch(_ label: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-snapshot-manager-\(label)", isDirectory: true)
    }
}
