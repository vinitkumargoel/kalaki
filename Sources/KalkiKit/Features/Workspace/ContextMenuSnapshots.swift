import Foundation
import SwiftUI

/// T30 · CTX-1…CTX-4 rendered from the descriptors that build the live menus.
///
/// A native `NSMenu` cannot be rasterised, so these draw ``SidebarMenuItem`` lists — the exact
/// values `.contextMenu` renders, including each item's enabled state and the tooltip a disabled
/// item carries. Before this, no sidebar or tab-strip menu had a snapshot at all.
enum ContextMenuSnapshots {

    private static let size = CGSize(width: 460, height: 560)
    private static let tabSize = CGSize(width: 460, height: 260)

    static var cases: [SnapshotCase] {
        [
            SnapshotCase(name: "ctx-connection-menu", size: size) {
                let fixture = Fixture(readOnly: false)
                menuSheet(
                    "CONNECTION",
                    note: "— CTX-1",
                    items: SidebarMenus.connection(
                        model: fixture.model,
                        sidebar: fixture.model.sidebar,
                        profile: fixture.profile
                    )
                )
            },

            SnapshotCase(name: "ctx-connection-menu-read-only", size: size) {
                let fixture = Fixture(readOnly: true)
                menuSheet(
                    "CONNECTION · READ-ONLY",
                    note: "— CTX-1 / CONN-8",
                    items: SidebarMenus.connection(
                        model: fixture.model,
                        sidebar: fixture.model.sidebar,
                        profile: fixture.profile
                    )
                )
            },

            SnapshotCase(name: "ctx-database-menu", size: size) {
                let fixture = Fixture(readOnly: false)
                menuSheet(
                    "DATABASE",
                    note: "— CTX-2",
                    items: SidebarMenus.database(
                        model: fixture.model,
                        sidebar: fixture.model.sidebar,
                        profile: fixture.profile,
                        key: fixture.key
                    )
                )
            },

            SnapshotCase(name: "ctx-database-menu-read-only", size: size) {
                let fixture = Fixture(readOnly: true)
                menuSheet(
                    "DATABASE · READ-ONLY",
                    note: "— CTX-2 / CONN-8",
                    items: SidebarMenus.database(
                        model: fixture.model,
                        sidebar: fixture.model.sidebar,
                        profile: fixture.profile,
                        key: fixture.key
                    )
                )
            },

            SnapshotCase(name: "ctx-collection-menu", size: size) {
                let fixture = Fixture(readOnly: false)
                menuSheet(
                    "COLLECTION",
                    note: "— CTX-3",
                    items: SidebarMenus.collection(
                        model: fixture.model,
                        profile: fixture.profile,
                        key: fixture.key,
                        info: fixture.collection
                    )
                )
            },

            SnapshotCase(name: "ctx-collection-menu-read-only", size: size) {
                let fixture = Fixture(readOnly: true)
                menuSheet(
                    "COLLECTION · READ-ONLY",
                    note: "— CTX-3 / CONN-8",
                    items: SidebarMenus.collection(
                        model: fixture.model,
                        profile: fixture.profile,
                        key: fixture.key,
                        info: fixture.collection
                    )
                )
            },

            SnapshotCase(name: "ctx-view-menu", size: size) {
                let fixture = Fixture(readOnly: false)
                menuSheet(
                    "VIEW",
                    note: "— CTX-3 (view variant)",
                    items: SidebarMenus.collection(
                        model: fixture.model,
                        profile: fixture.profile,
                        key: fixture.key,
                        info: fixture.view
                    )
                )
            },

            SnapshotCase(name: "ctx-tab-menu", size: tabSize) {
                let fixture = Fixture(readOnly: false)
                menuSheet(
                    "TAB STRIP · ONLY TAB",
                    note: "— CTX-4",
                    items: SidebarMenus.tab(model: fixture.model, tab: fixture.tab),
                    height: tabSize.height
                )
            },
        ]
    }

    // MARK: - Fixture

    /// A workspace bound to a private store, so nothing here touches the user's connections.
    /// The menus are pure functions of profile + target, so no session is needed to render them.
    @MainActor
    private struct Fixture {
        let model: WorkspaceModel
        let profile: ConnectionProfile
        let key: DatabaseKey
        let collection: CollectionInfo
        let view: CollectionInfo
        let tab: WorkspaceTab

        init(readOnly: Bool) {
            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("kalki-ctx-snap-\(UUID().uuidString)", isDirectory: true)
            let store = ProfilesStore(
                directory: directory,
                fileName: "connections.json",
                purgesKeychainOnRemove: false
            )
            var profile = ConnectionProfile(
                name: readOnly ? "Reader" : "Local dev",
                environment: readOnly ? .prod : .dev,
                uriString: DevServers.standalone
            )
            profile.isReadOnly = readOnly
            store.upsert(profile)

            self.profile = profile
            self.model = WorkspaceModel(
                hub: SessionHub(),
                profiles: store,
                toasts: ToastCenter(),
                confirms: ConfirmCenter(),
                layoutStore: WorkspaceStateStore(
                    fileURL: directory.appendingPathComponent(WorkspaceStateStore.fileName)
                )
            )
            self.key = DatabaseKey(connectionID: profile.id, database: "shop")
            self.collection = CollectionInfo(name: "orders", database: "shop", kind: .collection)
            self.view = CollectionInfo(name: "daily_revenue", database: "shop", kind: .view)
            self.tab = WorkspaceTab(
                kind: .documents,
                target: TabTarget(connectionID: profile.id, database: "shop", collection: "orders")
            )
        }
    }

    // MARK: - Rendering

    @MainActor
    private static func menuSheet(
        _ title: String,
        note: String,
        items: [SidebarMenuItem],
        height: CGFloat? = nil
    ) -> some View {
        VStack(alignment: .leading, spacing: Theme.gapInline) {
            SectionLabel(title, trailingNote: note)
            menuBody(items)
            Spacer(minLength: 0)
        }
        .padding(Theme.padCard)
        .frame(width: size.width, height: height ?? size.height, alignment: .topLeading)
        .background(Theme.contentBackground)
    }

    @MainActor
    private static func menuBody(_ items: [SidebarMenuItem]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(items) { item in
                if item.kind == .separator {
                    Rectangle()
                        .fill(Theme.borderMid)
                        .frame(height: Theme.hairline)
                        .padding(.vertical, Theme.gapLabel)
                } else {
                    HStack(spacing: Theme.gapLabel) {
                        Text(item.title)
                            .font(Theme.body)
                            .foregroundColor(color(for: item))
                        Spacer(minLength: Theme.gapInline)
                        if !item.isEnabled {
                            Text(item.help)
                                .font(Theme.caption)
                                .foregroundColor(Theme.textTertiary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: 210, alignment: .trailing)
                        }
                    }
                    .padding(.horizontal, Theme.gutterTight)
                    .frame(height: 24)
                }
            }
        }
        .padding(.vertical, Theme.gapLabel)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .fill(Theme.contentBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusButton, style: .continuous)
                .strokeBorder(Theme.inputBorder, lineWidth: Theme.hairline)
        )
    }

    private static func color(for item: SidebarMenuItem) -> Color {
        if !item.isEnabled { return Theme.textQuaternary }
        return item.kind == .destructive ? Theme.destructive : Theme.textPrimary
    }
}
