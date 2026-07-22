import AppKit
import Foundation
import SwiftUI

/// End-to-end self-tests for the app shell and design system (T01).
///
/// Run with `swift run Kalaki --selftest shell`. Register with `+ AppShellSelfTests.cases` in
/// `Support/Registry.swift`.
enum AppShellSelfTests {

    static let area = "shell"

    static var cases: [SelfTestCase] {
        registryCases + feedbackCases + renderCases + liveCases
    }

    // MARK: - Shortcut / command registries (KEY, SHELL-5)

    private static var registryCases: [SelfTestCase] {
        [
            SelfTestCase(area: area, name: "shortcuts-are-unique") {
                let collisions = Shortcuts.collisions
                try expect(
                    collisions.isEmpty,
                    "colliding key equivalents: \(collisions.map { "\($0.key) → \($0.value)" }.sorted())"
                )
            },

            SelfTestCase(area: area, name: "key-table-is-complete") {
                // Every shortcut named in PRD §KEY must exist with exactly that binding.
                let expected: [(AppCommand, String)] = [
                    (.newConnection, "⌘N"),
                    (.connectionManager, "⌘⇧O"),
                    (.findInResults, "⌘F"),
                    (.filterSidebar, "⌘⇧F"),
                    (.commandPalette, "⌘K"),
                    (.settings, "⌘,"),
                    (.runQuery, "⌘↩"),
                    (.viewTable, "⌘1"),
                    (.viewJSON, "⌘2"),
                    (.viewTree, "⌘3"),
                    (.insertDocument, "⌘I"),
                    (.editSelection, "⌘E"),
                    (.copyDocument, "⌘⌥C"),
                    (.queryHistory, "⌘Y"),
                    (.newTab, "⌘T"),
                    (.closeTab, "⌘W"),
                    (.nextTab, "⌘⇧]"),
                    (.previousTab, "⌘⇧["),
                    (.save, "⌘S"),
                    (.newCollection, "⌘⇧N"),
                    (.refresh, "⌘R"),
                    (.deleteSelection, "⌫"),
                    (.cancel, "Esc"),
                    (.toggleSidebar, "⌘0"),
                ]
                for (command, display) in expected {
                    let actual = try expectUnwrap(
                        Shortcuts.display(for: command),
                        "\(command.rawValue) has no registered shortcut"
                    )
                    try expectEqual(actual, display, "shortcut for \(command.rawValue)")
                }
            },

            SelfTestCase(area: area, name: "every-command-has-a-real-title") {
                let banned = ["todo", "fixme", "coming soon", "placeholder", "lorem", "tbd"]
                for command in AppCommand.allCases {
                    let title = command.title
                    try expect(!title.isEmpty, "\(command.rawValue) has an empty title")
                    let lower = title.lowercased()
                    for word in banned {
                        try expect(
                            !lower.contains(word),
                            "\(command.rawValue) title contains '\(word)': \(title)"
                        )
                    }
                }
            },

            SelfTestCase(area: area, name: "shortcut-groups-cover-every-binding") {
                let grouped = Shortcuts.grouped.flatMap(\.shortcuts)
                try expectEqual(grouped.count, Shortcuts.all.count, "grouped shortcut count")
                // Esc is listed for SET-7 but must never become a menu key equivalent.
                let esc = try expectUnwrap(Shortcuts.shortcut(for: .cancel), "Esc binding")
                try expect(!esc.menuBound, "Esc must not be bound as a menu key equivalent")
            },

            SelfTestCase.mainActor(area: area, name: "app-actions-register-and-dispatch") {
                let actions = AppActions()
                try expect(!actions.canPerform(.insertDocument), "handler present before registration")

                var fired = 0
                actions.register(.insertDocument) { fired += 1 }
                try expect(actions.canPerform(.insertDocument), "handler missing after registration")
                actions.perform(.insertDocument)
                try expectEqual(fired, 1, "handler invocations")

                actions.unregister(.insertDocument)
                try expect(!actions.canPerform(.insertDocument), "handler survived unregistration")
                actions.perform(.insertDocument)
                try expectEqual(fired, 1, "handler fired after unregistration")
            },

            SelfTestCase(area: area, name: "launch-shows-only-the-welcome-window") {
                try expect(
                    !LaunchWindowPolicy.shouldCloseAtLaunch(identifier: KalakiWindow.welcome.rawValue),
                    "welcome window would be closed at launch"
                )
                for window in KalakiWindow.allCases where window != .welcome {
                    try expect(
                        LaunchWindowPolicy.shouldCloseAtLaunch(identifier: window.rawValue),
                        "\(window.rawValue) would survive launch"
                    )
                }
                try expect(
                    !LaunchWindowPolicy.shouldCloseAtLaunch(identifier: nil),
                    "unidentified windows must be left alone"
                )
            },
        ]
    }

    // MARK: - Toasts & confirmations (STATE-4, STATE-5, STATE-9)

    private static var feedbackCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "toasts-auto-dismiss-except-errors") {
                let center = ToastCenter()
                center.autoDismissSeconds = 0.15

                center.success("saved")
                center.warning("stale")
                center.error("failed")
                try expectEqual(center.toasts.count, 3, "queued toasts")

                try await Task.sleep(nanoseconds: 500_000_000)
                try expectEqual(center.toasts.count, 1, "toasts left after auto-dismiss")
                let survivor = try expectUnwrap(center.toasts.first, "sticky toast")
                try expectEqual(survivor.tone, .error, "surviving tone")
                try expect(survivor.isSticky, "error toast must be sticky")

                center.dismiss(survivor.id)
                try expectEqual(center.toasts.count, 0, "toasts after manual dismiss")
            },

            SelfTestCase.mainActor(area: area, name: "toast-stack-collapses-past-three") {
                let center = ToastCenter()
                center.autoDismissSeconds = 3600
                for index in 1...5 { center.success("message \(index)") }

                try expectEqual(center.visible.count, 3, "visible toasts")
                try expectEqual(center.hiddenCount, 2, "collapsed counter")
                try expectEqual(center.visible.last?.message, "message 5", "newest toast is visible")

                center.dismissAll()
                try expectEqual(center.toasts.count, 0, "toasts after dismissAll")
            },

            SelfTestCase.mainActor(area: area, name: "toast-action-runs-once") {
                let center = ToastCenter()
                center.autoDismissSeconds = 3600
                var ran = 0
                center.success("Exported 12 documents", action: (label: "Reveal", run: { ran += 1 }))
                let toast = try expectUnwrap(center.toasts.first, "queued toast")
                let action = try expectUnwrap(toast.action, "toast action")
                try expectEqual(action.label, "Reveal", "action label")
                action.run()
                try expectEqual(ran, 1, "action invocations")
            },

            SelfTestCase.mainActor(area: area, name: "destructive-confirm-resolves-both-ways") {
                let center = ConfirmCenter()

                async let confirmed = center.destructive(
                    title: "Drop index?",
                    message: "The index will be removed.",
                    confirmLabel: "Drop Index"
                )
                try await waitForDialog(center)
                center.resolve(.confirm)
                try expect(await confirmed, "confirm did not return true")

                async let cancelled = center.destructive(
                    title: "Drop index?",
                    message: "The index will be removed.",
                    confirmLabel: "Drop Index"
                )
                try await waitForDialog(center)
                center.cancelCurrent()
                try expect(await cancelled == false, "cancel did not return false")
                try expect(center.current == nil, "dialog still on screen after resolution")
            },

            SelfTestCase.mainActor(area: area, name: "type-to-confirm-gates-the-button") {
                let center = ConfirmCenter()
                async let result = center.destructive(
                    title: "Drop database shop?",
                    message: "This permanently deletes shop.",
                    confirmLabel: "Drop Database",
                    typeToConfirm: "shop"
                )
                try await waitForDialog(center)
                let request = try expectUnwrap(center.current, "dialog request")

                try expect(
                    !request.confirmEnabled(typed: "", prodUnlocked: true),
                    "confirm enabled with an empty type-to-confirm field"
                )
                try expect(
                    !request.confirmEnabled(typed: "sho", prodUnlocked: true),
                    "confirm enabled on a partial match"
                )
                try expect(
                    request.confirmEnabled(typed: "shop", prodUnlocked: true),
                    "confirm still disabled on an exact match"
                )

                center.resolve(.confirm)
                try expect(await result, "confirm did not return true")
            },

            SelfTestCase.mainActor(area: area, name: "prod-weight-delays-the-button") {
                let center = ConfirmCenter()
                try expectEqual(
                    center.prodDelaySeconds,
                    1.5,
                    "PROD enable delay (STATE-4)"
                )

                async let result = center.destructive(
                    title: "Delete all documents?",
                    message: "Every document will be removed.",
                    confirmLabel: "Delete All Documents",
                    prodWeight: true
                )
                try await waitForDialog(center)
                let request = try expectUnwrap(center.current, "dialog request")
                try expect(request.prodWeight, "request lost its prodWeight flag")
                try expect(
                    !request.confirmEnabled(typed: "", prodUnlocked: false),
                    "PROD confirm enabled before the 1.5 s beat"
                )
                try expect(
                    request.confirmEnabled(typed: "", prodUnlocked: true),
                    "PROD confirm still disabled after the beat"
                )
                center.cancelCurrent()
                try expect(await result == false, "cancel did not return false")
            },

            SelfTestCase.mainActor(area: area, name: "unsaved-changes-returns-all-three-choices") {
                let center = ConfirmCenter()

                for (outcome, expected) in [
                    (ConfirmOutcome.save, UnsavedChoice.save),
                    (.discard, .discard),
                    (.cancel, .cancel),
                ] {
                    async let choice = center.unsavedChanges(itemName: "orders filter")
                    try await waitForDialog(center)
                    center.resolve(outcome)
                    try expectEqual(await choice, expected, "unsavedChanges(\(outcome.rawValue))")
                }
            },

            SelfTestCase.mainActor(area: area, name: "confirmations-queue-rather-than-drop") {
                let center = ConfirmCenter()
                async let first = center.destructive(title: "One", message: "m", confirmLabel: "Go")
                try await waitForDialog(center)
                async let second = center.destructive(title: "Two", message: "m", confirmLabel: "Go")
                try await waitForQueue(center, count: 1)

                try expectEqual(center.current?.title, "One", "first dialog on screen")
                center.resolve(.confirm)
                try expectEqual(center.current?.title, "Two", "queued dialog did not advance")
                center.resolve(.cancel)
                while center.current != nil { center.cancelCurrent() }

                try expect(await first, "first confirmation")
                try expect(await second == false, "second confirmation")
            },
        ]
    }

    // MARK: - Rendering

    private static var renderCases: [SelfTestCase] {
        [
            SelfTestCase.mainActor(area: area, name: "app-icon-renders-pixels") {
                let image = AppIcon.image(side: 128)
                let cgImage = try expectUnwrap(
                    image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                    "icon CGImage"
                )
                let pixels = try SnapshotRunner.inspect(image: cgImage)
                try expect(!pixels.isBlank, "app icon rendered blank")
                try expect(
                    pixels.distinctColors > 4,
                    "app icon has only \(pixels.distinctColors) distinct colours"
                )
            },

            SelfTestCase.mainActor(area: area, name: "every-shell-snapshot-renders") {
                let cases = AppShellSnapshots.cases
                try expect(cases.count >= 25, "expected the full design-system sheet, got \(cases.count)")
                for snapshot in cases {
                    let data = try SnapshotRunner.renderPNG(snapshot, scale: 1)
                    let pixels = try SnapshotRunner.inspect(imageData: data)
                    try expect(!pixels.isBlank, "snapshot '\(snapshot.name)' rendered blank")
                }
            },
        ]
    }

    // MARK: - Live server

    private static var liveCases: [SelfTestCase] {
        [
            // The design system has no server of its own, so this proves the surface every
            // feature reports through carries real numbers from the live dev server.
            SelfTestCase(area: area, name: "live-count-reaches-a-toast") {
                let count = try await HarnessProbe.countShopOrders()
                try expect(count > 0, "live shop.orders count was \(count)")

                let formatter = NumberFormatter()
                formatter.numberStyle = .decimal
                let rendered = formatter.string(from: NSNumber(value: count)) ?? "\(count)"

                try await MainActor.run {
                    let center = ToastCenter()
                    center.autoDismissSeconds = 3600
                    center.success("shop.orders holds \(rendered) documents")

                    let toast = try expectUnwrap(center.toasts.first, "toast queued from the live count")
                    try expect(
                        toast.message.contains(rendered),
                        "toast lost the live count: \(toast.message)"
                    )
                    try expectEqual(toast.tone, .success, "toast tone")
                    center.dismissAll()
                }
            },
        ]
    }

    // MARK: - Helpers

    /// Waits until `center` has put a dialog on screen — the confirmation API suspends inside a
    /// continuation, so the request lands a turn after the call.
    @MainActor
    private static func waitForDialog(_ center: ConfirmCenter, timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while center.current == nil {
            if Date() > deadline { throw SelfTestFailure("no confirmation dialog appeared") }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    /// Waits until `count` requests are queued behind the visible dialog — an `async let` only
    /// enqueues once its child task has actually started.
    @MainActor
    private static func waitForQueue(
        _ center: ConfirmCenter,
        count: Int,
        timeout: TimeInterval = 5
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while center.queuedCount < count {
            if Date() > deadline {
                throw SelfTestFailure("only \(center.queuedCount) of \(count) dialogs queued")
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }
}
