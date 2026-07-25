import AppKit
import Foundation
import SwiftUI

/// Accessibility, copy and design-fidelity self-tests (NFR-2, NFR-5, PRD §3.1) — the T30 audit
/// dimension that no single feature area owns.
///
///     swift run Kalki --selftest a11y
///
/// Registration: `+ AccessibilitySelfTests.cases` in `Registry.selfTests`.
///
/// The keyboard cases drive the real view models against the live dev server: a keyboard-only
/// session has to reach every row the mouse can, and that is proved here on live data rather
/// than on a fixture.
enum AccessibilitySelfTests {

    static let area = "a11y"

    static var cases: [SelfTestCase] {
        keyboardCases + copyCases + tokenCases
    }

    // MARK: - Harness

    private static func target() -> MongoTarget {
        MongoTarget(
            name: "a11y-selftest",
            uri: DevServers.standalone,
            isReadOnly: false,
            defaultDatabase: "admin",
            connectTimeoutMS: 8_000,
            socketTimeoutMS: 30_000,
            applicationName: "Kalki selftest",
            maximumReconnectAttempts: 0
        )
    }

    /// Polls a main-actor condition until it holds or the budget expires.
    @MainActor
    private static func wait(
        _ label: String,
        seconds: Double = 60,
        until condition: @MainActor () -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if condition() { return }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        throw SelfTestFailure("timed out after \(Int(seconds)) s waiting for \(label)")
    }

    // MARK: - Keyboard reachability (NFR-2)

    private static var keyboardCases: [SelfTestCase] {
        [
            overviewKeyboardCase,
            schemaKeyboardCase,
            sidebarTreeKeyboardCase,
            shortcutHintsAreRealCase,
        ]
    }

    /// The workspace sidebar tree is the primary connect → database → collection path. It was the
    /// one list in the app that a mouse could walk and a keyboard could not, so ↑/↓/←/→ are
    /// driven here against a live server through the real ``WorkspaceSidebarModel``.
    private static var sidebarTreeKeyboardCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "sidebar-tree-is-keyboard-navigable") {
            var profile = ConnectionProfile(
                name: "a11y-tree",
                environment: .dev,
                uriString: DevServers.standalone
            )
            profile.isReadOnly = true

            let directory = FileManager.default.temporaryDirectory
                .appendingPathComponent("kalki-a11y-tree-\(UUID().uuidString)", isDirectory: true)
            let profiles = ProfilesStore(
                directory: directory,
                fileName: "connections.json",
                purgesKeychainOnRemove: false
            )
            defer { try? FileManager.default.removeItem(at: directory) }
            profiles.upsert(profile)
            let sidebar = WorkspaceSidebarModel(hub: SessionHub(), profiles: profiles, settings: .shared)
            defer { sidebar.cancelAll() }
            let list = [profile]

            // Nothing selected: the first arrow lands on the only connection row.
            try expect(sidebar.move(.down, profiles: list), "↓ on a fresh tree did nothing")
            try expectEqual(sidebar.selection, .connection(profile.id), "↓ from no selection")

            // → opens the connection and loads its databases from the live server.
            try expect(sidebar.move(.right, profiles: list), "→ did not expand the connection")
            try await wait("databases of \(DevServers.standalone)", seconds: 45) {
                !sidebar.visibleDatabases(for: profile.id).isEmpty
                    || sidebar.node(profile.id).phase.failure != nil
            }
            if let failure = sidebar.node(profile.id).phase.failure {
                throw SelfTestFailure("listing databases failed: \(failure.message)")
            }

            let databases = sidebar.visibleDatabases(for: profile.id)
            try expect(databases.contains { $0.name == "shop" }, "dev server should expose shop, got \(databases.map(\.name))")

            // → again steps onto the first database row; ↓/↑ walk the siblings.
            try expect(sidebar.move(.right, profiles: list), "→ did not descend into the databases")
            try expectEqual(sidebar.selection, .database(DatabaseKey(connectionID: profile.id, database: databases[0].name)), "first database row")
            try expect(sidebar.move(.down, profiles: list), "↓ between databases")
            try expectEqual(sidebar.selection, .database(DatabaseKey(connectionID: profile.id, database: databases[1].name)), "second database row")
            try expect(sidebar.move(.up, profiles: list), "↑ between databases")
            try expectEqual(sidebar.selection, .database(DatabaseKey(connectionID: profile.id, database: databases[0].name)), "back to the first database")

            // Open shop and walk into its collections.
            let shopKey = DatabaseKey(connectionID: profile.id, database: "shop")
            sidebar.selection = .database(shopKey)
            try expect(sidebar.move(.right, profiles: list), "→ did not expand shop")
            try await wait("collections of shop", seconds: 45) {
                !sidebar.visibleCollections(for: shopKey).isEmpty
                    || sidebar.database(shopKey)?.phase.failure != nil
            }
            if let failure = sidebar.database(shopKey)?.phase.failure {
                throw SelfTestFailure("listing collections failed: \(failure.message)")
            }
            let collections = sidebar.visibleCollections(for: shopKey).map(\.name)
            try expect(collections.contains("orders"), "shop should hold orders, got \(collections)")

            try expect(sidebar.move(.right, profiles: list), "→ did not descend into the collections")
            try expectEqual(sidebar.selection, .collection(shopKey, collections[0]), "first collection row")

            // A collection is a leaf: → stops there rather than silently doing something else.
            try expect(!sidebar.move(.right, profiles: list), "→ on a leaf collection should be ignored")

            // ← walks back out: collection → database → connection, closing as it goes.
            try expect(sidebar.move(.left, profiles: list), "← from a collection")
            try expectEqual(sidebar.selection, .database(shopKey), "← lands on the parent database")
            try expect(sidebar.move(.left, profiles: list), "← closes the database")
            try expect(!sidebar.isEffectivelyExpanded(database: shopKey), "← left shop open")
            try expect(sidebar.move(.left, profiles: list), "← from a closed database")
            try expectEqual(sidebar.selection, .connection(profile.id), "← lands on the connection")
            try expect(sidebar.move(.left, profiles: list), "← closes the connection")
            try expect(!sidebar.isExpanded(connection: profile.id), "← left the connection open")

            // The flattened row list is what the view draws — one row, collapsed.
            try expectEqual(sidebar.visibleRows(profiles: list).count, 1, "collapsed tree row count")

            // ↑ at the very top clamps instead of wrapping or crashing.
            try expect(!sidebar.move(.up, profiles: list), "↑ at the top should be ignored")
            try expectEqual(sidebar.selection, .connection(profile.id), "↑ at the top moved the selection")
        }
    }

    /// The database-overview table was mouse-only: click to select, double-click to open. ↑/↓
    /// must walk it and ↩ must open the selection, or a keyboard-only session cannot get from a
    /// database to a collection at all.
    private static var overviewKeyboardCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "overview-table-is-keyboard-navigable") {
            let session = MongoSession(target: target())
            defer { Task { await session.disconnect() } }
            try await session.connect()

            var profile = ConnectionProfile(
                name: "a11y-dev",
                environment: .dev,
                uriString: DevServers.standalone
            )
            profile.isReadOnly = false
            let model = DatabaseOverviewModel(
                database: "shop",
                session: session,
                profile: profile,
                toasts: ToastCenter(),
                confirms: ConfirmCenter()
            )
            defer { model.stop() }

            model.start()
            try await wait("shop collection list", seconds: 30) {
                model.phase == .loaded || model.errorMessage != nil
            }
            if let error = model.errorMessage {
                throw SelfTestFailure("loading shop failed: \(error)")
            }

            let names = model.collections.map(\.name)
            try expect(names.count > 2, "shop should hold several collections, got \(names)")

            model.selectedCollection = nil
            model.moveSelection(by: 1)
            try expectEqual(model.selectedCollection, names.first, "↓ from no selection")

            model.moveSelection(by: 1)
            try expectEqual(model.selectedCollection, names[1], "↓ again")

            model.moveSelection(by: -1)
            try expectEqual(model.selectedCollection, names[0], "↑ back")

            // Clamps rather than wraps, so holding ↑ cannot fall off the top.
            model.moveSelection(by: -1)
            try expectEqual(model.selectedCollection, names[0], "↑ at the top clamps")

            model.selectedCollection = nil
            model.moveSelection(by: -1)
            try expectEqual(model.selectedCollection, names.last, "↑ from no selection")

            // ↩ with nothing selected has to be a no-op, not a crash.
            model.selectedCollection = nil
            model.openSelected()
            try expect(model.selectedCollection == nil, "↩ on an empty selection changed state")
        }
    }

    /// The schema outline's field-detail panel, "use as filter" and copy actions all hang off the
    /// selected row, so ↑/↓ and ←/→ have to reach every visible node.
    private static var schemaKeyboardCase: SelfTestCase {
        SelfTestCase.mainActor(area: area, name: "schema-outline-is-keyboard-navigable") {
            let session = MongoSession(target: target())
            defer { Task { await session.disconnect() } }
            try await session.connect()

            let model = SchemaAnalysisModel(
                connectionID: UUID(),
                database: "shop",
                collection: "orders",
                source: session,
                cache: SchemaCache()
            )
            model.sampleSizeText = "200"
            model.analyze()
            try await wait("schema analysis of shop.orders", seconds: 90) {
                model.result != nil || model.errorText != nil
            }
            if let error = model.errorText {
                throw SelfTestFailure("schema analysis failed: \(error)")
            }

            let rows = model.visibleRows
            try expect(rows.count > 2, "orders should expose several fields, got \(rows.count)")

            model.selectedPath = nil
            model.moveSelection(by: 1)
            try expectEqual(model.selectedPath, rows.first?.displayPath, "↓ from no selection")

            model.moveSelection(by: 1)
            try expectEqual(model.selectedPath, rows[1].displayPath, "↓ again")

            model.moveSelection(by: -1)
            try expectEqual(model.selectedPath, rows[0].displayPath, "↑ back")

            model.selectedPath = nil
            model.moveSelection(by: -1)
            try expectEqual(model.selectedPath, rows.last?.displayPath, "↑ from no selection")

            // → expands a folded parent; ← folds it again, so the visible row count moves.
            if let parent = model.visibleRows.first(where: { $0.hasChildren }) {
                model.selectedPath = parent.displayPath
                model.moveDisclosure(expanding: false)
                let folded = model.visibleRows.count
                model.moveDisclosure(expanding: true)
                try expect(
                    model.visibleRows.count > folded,
                    "→ did not expand \(parent.displayPath)"
                )
                model.moveDisclosure(expanding: false)
                try expectEqual(model.visibleRows.count, folded, "← did not fold it back")
            }
        }
    }

    /// Every `KeyHint` the UI draws quotes a command; the command must have a registered binding
    /// with a display string, or the hint lies to a keyboard user (PRD §3.1, KEY).
    private static var shortcutHintsAreRealCase: SelfTestCase {
        SelfTestCase(area: area, name: "every-command-hint-has-a-binding") {
            for command in AppCommand.allCases where Shortcuts.shortcut(for: command) != nil {
                let display = try expectUnwrap(
                    Shortcuts.display(for: command),
                    "\(command.rawValue) has a shortcut with no display string"
                )
                try expect(!display.isEmpty, "\(command.rawValue) renders an empty key hint")
            }
        }
    }

    // MARK: - Copy (T30 method step 8)

    private static var copyCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "no-placeholder-copy-in-shipped-vocabularies") {
                let banned = ["todo", "fixme", "coming soon", "placeholder", "lorem", "tbd"]
                var strings: [(String, String)] = []
                for command in AppCommand.allCases {
                    strings.append(("AppCommand.\(command.rawValue)", command.title))
                }
                for tone in MessageTone.allCases {
                    strings.append(("MessageTone.\(tone.rawValue)", tone.accessibilityPrefix))
                }
                for (source, text) in strings {
                    try expect(!text.isEmpty, "\(source) is empty")
                    let lower = text.lowercased()
                    for word in banned {
                        try expect(!lower.contains(word), "\(source) says “\(text)”")
                    }
                    try expect(
                        text.trimmingCharacters(in: .whitespacesAndNewlines) == text,
                        "\(source) has stray whitespace: “\(text)”"
                    )
                    // "…" not "..." — three periods read as three characters to VoiceOver and
                    // are a macOS HIG violation.
                    try expect(
                        !text.contains("..."),
                        "\(source) uses three periods instead of an ellipsis"
                    )
                }
            },
        ]
    }

    // MARK: - Design tokens (PRD §3.1, NFR-5)

    private static var tokenCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "tokens-match-the-prd-table") {
                let expected: [(String, Color, UInt32)] = [
                    ("accent evergreen", Theme.evergreen, 0x0E6B4E),
                    ("accent evergreen dark", Theme.evergreenDark, 0x0A523C),
                    ("text primary", Theme.textPrimary, 0x1D1D1F),
                    ("text primary soft", Theme.textPrimarySoft, 0x3A3A3C),
                    ("text secondary", Theme.textSecondary, 0x6E6E73),
                    ("text secondary soft", Theme.textSecondarySoft, 0x8E8E93),
                    ("text tertiary", Theme.textTertiary, 0x98989D),
                    ("shortcut hint", Theme.shortcutHint, 0xA5A5AA),
                    ("sidebar background", Theme.sidebarBackground, 0xEDECEA),
                    ("toolbar background", Theme.toolbarBackground, 0xF7F6F5),
                    ("tab strip background", Theme.tabStripBackground, 0xF1F0EE),
                    ("table header background", Theme.tableHeaderBackground, 0xFAFAF8),
                    ("border strong", Theme.borderStrong, 0xDEDCD8),
                    ("border strong warm", Theme.borderStrongWarm, 0xE0DED9),
                    ("border mid", Theme.borderMid, 0xE6E4E1),
                    ("border hairline", Theme.borderHairline, 0xF2F1EF),
                    ("input border", Theme.inputBorder, 0xD8D6D2),
                    ("PROD badge", Theme.envProdBackground, 0x9A3412),
                    ("STG badge text", Theme.envStagingText, 0x8A6116),
                    ("STG badge background", Theme.envStagingBackground, 0xFFF3D6),
                    ("STG badge border", Theme.envStagingBorder, 0xE8D5A0),
                    ("DEV badge text", Theme.envDevText, 0x55606E),
                    ("DEV badge background", Theme.envDevBackground, 0xE4E7EC),
                    ("connected dot", Theme.statusConnected, 0x28C840),
                    ("idle dot", Theme.statusIdle, 0xC9C7C3),
                    ("activity dot", Theme.statusActivity, 0xFEBC2E),
                    ("success text", Theme.successText, 0x17603F),
                    ("success background", Theme.successBackground, 0xE8F2EC),
                    ("success border", Theme.successBorder, 0xBCD8C9),
                    ("warning text", Theme.warningText, 0x8A6116),
                    ("warning background", Theme.warningBackground, 0xFFF3D6),
                    ("warning border", Theme.warningBorder, 0xE8D5A0),
                    ("error text (burnt orange)", Theme.errorText, 0x8A3D10),
                    ("error background", Theme.errorBackground, 0xFAF0E8),
                    ("error border", Theme.errorBorder, 0xECCDB2),
                    ("destructive red", Theme.destructive, 0xC92C1E),
                    ("destructive border", Theme.destructiveBorder, 0xECC8C3),
                    ("bson objectId", Theme.bsonObjectID, 0x6D4FC4),
                    ("bson string", Theme.bsonString, 0x9A4D0E),
                    ("bson number", Theme.bsonNumber, 0x1A5FB4),
                    ("bson date", Theme.bsonDate, 0x0D7377),
                    ("bson boolean", Theme.bsonBoolean, 0xB0508A),
                    ("bson null", Theme.bsonNull, 0x98989D),
                ]
                for (name, colour, hex) in expected {
                    try expectEqual(rgbHex(colour), hex, "\(name) drifted from PRD §3.1")
                }

                // PRD §3.1: red is reserved exclusively for destructive intent, so the
                // non-destructive error tone must stay burnt orange.
                try expect(
                    rgbHex(Theme.errorText) != rgbHex(Theme.destructive),
                    "the non-destructive error tone has become the destructive red"
                )
            },

            // visual.html §5: "Reduce Motion collapses every duration to zero." Every named
            // motion, not a sample of them — the rule is only worth stating if it holds for the
            // whole table, and a new `Motion.Kind` that forgot it would otherwise ship unnoticed.
            SelfTestCase.mainActor(area: area, name: "reduce-motion-collapses-animations") {
                for kind in Motion.Kind.allCases {
                    try expect(
                        Motion.animation(kind, reduceMotion: true) == nil,
                        "Motion.\(kind.rawValue) still animates under Reduce Motion"
                    )
                    try expect(
                        Motion.animation(kind, reduceMotion: false) != nil,
                        "Motion.\(kind.rawValue) has no animation with Reduce Motion off"
                    )
                }
            },
        ]
    }

    /// Resolves a SwiftUI colour back to its sRGB hex so a token can be compared with the PRD.
    @MainActor
    private static func rgbHex(_ color: Color) -> UInt32 {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? NSColor.black
        let r = UInt32((ns.redComponent * 255).rounded())
        let g = UInt32((ns.greenComponent * 255).rounded())
        let b = UInt32((ns.blueComponent * 255).rounded())
        return (r << 16) | (g << 8) | b
    }
}
