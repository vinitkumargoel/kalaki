import Foundation
import SwiftUI

/// Every state the ⌘K overlay can be in, as a PNG.
///
///     swift run Kalaki --snapshot .artifacts/snapshots
///
/// Registration: the integrator adds `+ PaletteSnapshots.cases` to `Registry.snapshots`.
///
/// Snapshot cases pose the model through its harness seams rather than through a server: a render
/// pass must not depend on network timing. The rows themselves are built by the same
/// `PaletteNamespaceIndex.collectionEntry` / `connectionEntry` factories the live index uses, so
/// what is drawn here is structurally identical to what a live palette draws.
enum PaletteSnapshots {

    /// The workspace window the overlay covers (design 1c is a 1240 × 760 card).
    static let windowSize = CGSize(width: Theme.workspaceWidth, height: Theme.workspaceHeight)

    // MARK: - Fixtures

    @MainActor
    private static func mru(_ name: String) -> PaletteMRUStore {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("kalaki-snapshot-palette-\(name)", isDirectory: true)
        try? FileManager.default.removeItem(at: directory)
        return PaletteMRUStore(directory: directory, fileName: "palette-mru.json")
    }

    @MainActor
    private static func model(_ name: String) -> PaletteModel {
        PaletteModel(namespaceIndex: PaletteNamespaceIndex(), mru: mru(name))
    }

    private static let connectionID = UUID(uuidString: "1C0FFEE0-0000-4000-8000-000000000001") ?? UUID()
    private static let prodConnectionID = UUID(uuidString: "1C0FFEE0-0000-4000-8000-000000000002") ?? UUID()

    @MainActor
    private static func collection(
        _ database: String,
        _ name: String,
        docs: Int64,
        kind: CollectionInfo.Kind = .collection
    ) -> PaletteEntry {
        PaletteNamespaceIndex.collectionEntry(
            connectionID: connectionID,
            connectionName: "local-dev",
            info: CollectionInfo(
                name: name,
                database: database,
                kind: kind,
                stats: kind == .view ? nil : CollectionStats(
                    documentCount: docs,
                    averageObjectSize: 1_600,
                    dataSize: 812_000_000,
                    storageSize: 402_000_000,
                    indexCount: 6,
                    totalIndexSize: 148_000_000
                )
            ),
            showsConnectionName: false
        )
    }

    @MainActor
    private static var namespaceRows: [PaletteEntry] {
        [
            collection("shop", "orders", docs: 1_248_003),
            collection("shop", "order_events", docs: 3_400_000),
            collection("analytics", "orders_daily", docs: 0, kind: .view),
            collection("shop", "customers", docs: 88_204),
            collection("shop", "carts", docs: 12_412),
            PaletteNamespaceIndex.databaseEntry(
                connectionID: connectionID,
                connectionName: "local-dev",
                database: "shop",
                collectionCount: 7,
                showsConnectionName: false
            ),
        ]
    }

    @MainActor
    private static func connectionRow(
        name: String,
        environment: ConnectionEnvironment,
        readOnly: Bool = false,
        connected: Bool
    ) -> PaletteEntry {
        var profile = ConnectionProfile(
            id: environment == .prod ? prodConnectionID : connectionID,
            name: name,
            environment: environment,
            uriString: "mongodb://127.0.0.1:27017"
        )
        profile.isReadOnly = readOnly
        return PaletteNamespaceIndex.connectionEntry(
            profile: profile,
            state: connected ? .connected : .disconnected
        )
    }

    @MainActor
    private static func commandRow(
        id: String,
        title: String,
        symbol: String,
        hint: String? = nil,
        priority: Int = 0
    ) -> PaletteEntry {
        PaletteEntry(
            id: "cmd:" + id,
            section: .commands,
            title: title,
            symbol: symbol,
            shortcutHint: hint,
            accessibilityLabel: "Command, " + title,
            bias: priority,
            payload: .command(
                PaletteCommand(id: id, title: title, symbol: symbol, priority: priority, run: { _ in })
            )
        )
    }

    @MainActor
    private static var commandRows: [PaletteEntry] {
        [
            commandRow(
                id: "palette.openInNewTab",
                title: "Open orders in new tab",
                symbol: "plus.rectangle.on.rectangle",
                hint: Shortcuts.display(for: .newTab),
                priority: 30
            ),
            commandRow(id: "palette.export", title: "Export orders…", symbol: "square.and.arrow.up"),
            commandRow(
                id: "app.newConnection",
                title: AppCommand.newConnection.title,
                symbol: "plus.circle",
                hint: Shortcuts.display(for: .newConnection)
            ),
            commandRow(
                id: "app.settings",
                title: AppCommand.settings.title,
                symbol: "gearshape",
                hint: Shortcuts.display(for: .settings)
            ),
        ]
    }

    /// Draws the overlay over a plain window-sized surface, exactly as it sits over a workspace.
    @MainActor
    private static func overlay(_ model: PaletteModel) -> some View {
        ZStack {
            Theme.contentBackground
            PaletteOverlayView(model: model, onClose: {}, staticRendering: true)
        }
        .frame(width: windowSize.width, height: windowSize.height)
    }

    // MARK: - Cases

    static var cases: [SnapshotCase] {
        [
            queryCase,
            emptyQueryCase,
            noMatchesCase,
            commandsOnlyCase,
            connectingCase,
            errorCase,
            readOnlyCase,
            noConnectionCase,
        ]
    }

    /// Design 1c itself: query `ord`, COLLECTIONS above COMMANDS, first row selected.
    private static var queryCase: SnapshotCase {
        SnapshotCase(name: "palette-query-ord", size: windowSize) {
            let model = model("query")
            model.installIndexForTesting(namespaceRows + commandRows)
            model.query = "ord"
            return overlay(model)
        }
    }

    /// Just opened, nothing typed: everything indexed, capped at six rows per section.
    private static var emptyQueryCase: SnapshotCase {
        SnapshotCase(name: "palette-empty-query", size: windowSize) {
            let model = model("empty")
            model.installIndexForTesting(
                namespaceRows
                    + [connectionRow(name: "local-dev", environment: .dev, connected: true)]
                    + commandRows
            )
            return overlay(model)
        }
    }

    private static var noMatchesCase: SnapshotCase {
        SnapshotCase(name: "palette-no-matches", size: windowSize) {
            let model = model("nomatch")
            model.installIndexForTesting(namespaceRows + commandRows)
            model.query = "zzzqqq"
            return overlay(model)
        }
    }

    /// Raised over a window with no workspace: commands and connections only.
    private static var commandsOnlyCase: SnapshotCase {
        SnapshotCase(name: "palette-commands-only", size: windowSize) {
            let model = model("commands")
            model.installIndexForTesting(
                commandRows + [
                    connectionRow(name: "local-dev", environment: .dev, connected: true),
                    connectionRow(name: "prod-atlas", environment: .prod, readOnly: true, connected: false),
                ]
            )
            model.query = "conn"
            return overlay(model)
        }
    }

    /// A disconnected connection was chosen: the row shows inline progress (T27).
    private static var connectingCase: SnapshotCase {
        SnapshotCase(name: "palette-connecting", size: windowSize) {
            let model = model("connecting")
            let rows = [
                connectionRow(name: "prod-atlas", environment: .prod, readOnly: true, connected: false),
                connectionRow(name: "local-dev", environment: .dev, connected: true),
            ]
            model.installIndexForTesting(rows)
            model.query = "a"
            if let first = model.flatResults.first {
                model.select(first.id)
                model.installStateForTesting(busyEntryID: first.id)
            }
            return overlay(model)
        }
    }

    /// STATE-3: the connect failed and the palette says so in place.
    private static var errorCase: SnapshotCase {
        SnapshotCase(name: "palette-error", size: windowSize) {
            let model = model("error")
            model.installIndexForTesting(
                [connectionRow(name: "staging-eu", environment: .staging, connected: false)] + commandRows
            )
            model.query = "stag"
            model.installStateForTesting(
                inlineError: "Could not connect to staging-eu — Connection refused (127.0.0.1:27099)."
            )
            return overlay(model)
        }
    }

    /// Read-only profile: destructive commands are absent, the connection row carries RO.
    private static var readOnlyCase: SnapshotCase {
        SnapshotCase(name: "palette-read-only", size: windowSize) {
            let model = model("readonly")
            model.installIndexForTesting(
                namespaceRows
                    + [connectionRow(name: "prod-atlas", environment: .prod, readOnly: true, connected: true)]
                    + commandRows.filter { !$0.title.hasPrefix("Drop") }
            )
            model.query = "o"
            return overlay(model)
        }
    }

    /// Nothing connected yet — the honest empty state, not a blank card.
    private static var noConnectionCase: SnapshotCase {
        SnapshotCase(name: "palette-no-connection", size: windowSize) {
            let model = model("noconnection")
            model.installIndexForTesting([])
            return overlay(model)
        }
    }
}
