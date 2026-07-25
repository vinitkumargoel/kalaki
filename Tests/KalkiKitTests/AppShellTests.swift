import AppKit
import SwiftUI
import XCTest

@testable import KalkiKit

/// Unit + integration coverage for T01 (app shell and design system).
/// Run with `swift test --filter AppShell`.
final class AppShellTests: XCTestCase {

    // MARK: - Theme tokens (PRD §3.1)

    func testHexBridgeProducesExactChannels() throws {
        let color = Color(kalkiHex: 0x0E6B4E)
        let ns = NSColor(color).usingColorSpace(.sRGB)
        let resolved = try XCTUnwrap(ns)
        XCTAssertEqual(Double(resolved.redComponent), 0x0E / 255.0, accuracy: 0.002)
        XCTAssertEqual(Double(resolved.greenComponent), 0x6B / 255.0, accuracy: 0.002)
        XCTAssertEqual(Double(resolved.blueComponent), 0x4E / 255.0, accuracy: 0.002)
    }

    @MainActor
    func testAccentDefaultsToEvergreenAndFollowsSettings() {
        ThemeSettings.resetToDefaults()
        XCTAssertEqual(NSColor(Theme.accent), NSColor(Theme.evergreen))
        XCTAssertEqual(NSColor(Theme.accentDark), NSColor(Theme.evergreenDark))

        ThemeSettings.accent = .indigo
        XCTAssertEqual(NSColor(Theme.accent), NSColor(AccentOption.indigo.base))
        XCTAssertNotEqual(NSColor(Theme.accent), NSColor(Theme.evergreen))

        ThemeSettings.resetToDefaults()
        XCTAssertEqual(NSColor(Theme.accent), NSColor(Theme.evergreen))
    }

    @MainActor
    func testRowDensityDrivesRowHeight() {
        ThemeSettings.resetToDefaults()
        XCTAssertEqual(Theme.rowHeight, 28)
        ThemeSettings.rowDensity = .compact
        XCTAssertEqual(Theme.rowHeight, 24)
        ThemeSettings.rowDensity = .relaxed
        XCTAssertEqual(Theme.rowHeight, 32)
        ThemeSettings.resetToDefaults()
    }

    func testDestructiveRedIsDistinctFromTheErrorTone() {
        // PRD §3.1: burnt orange for errors, red exclusively for destructive intent.
        XCTAssertNotEqual(NSColor(Theme.destructive), NSColor(Theme.errorText))
        XCTAssertNotEqual(NSColor(Theme.destructive), NSColor(Theme.errorBackground))
    }

    func testEveryBSONTokenHasADistinctColour() {
        let colors = BSONColorToken.allCases.map { NSColor(Theme.color(for: $0)).description }
        // The six PRD §3.1 buckets plus the neutral document/array grey — all distinguishable.
        XCTAssertEqual(Set(colors).count, BSONColorToken.allCases.count)
        XCTAssertTrue(BSONColorToken.null.isItalic)
        XCTAssertFalse(BSONColorToken.string.isItalic)
    }

    func testMessageTonesNeverUseDestructiveRed() {
        for tone in MessageTone.allCases {
            XCTAssertNotEqual(NSColor(tone.foreground), NSColor(Theme.destructive), "\(tone)")
            XCTAssertNotEqual(NSColor(tone.background), NSColor(Theme.destructive), "\(tone)")
        }
    }

    // MARK: - Shortcut registry (KEY)

    func testShortcutsDoNotCollide() {
        XCTAssertTrue(Shortcuts.collisions.isEmpty, "\(Shortcuts.collisions)")
    }

    func testShortcutDisplayStrings() {
        XCTAssertEqual(Shortcuts.display(for: .newConnection), "⌘N")
        XCTAssertEqual(Shortcuts.display(for: .connectionManager), "⌘⇧O")
        XCTAssertEqual(Shortcuts.display(for: .copyDocument), "⌘⌥C")
        XCTAssertEqual(Shortcuts.display(for: .runQuery), "⌘↩")
        XCTAssertEqual(Shortcuts.display(for: .deleteSelection), "⌫")
        XCTAssertEqual(Shortcuts.display(for: .cancel), "Esc")
        XCTAssertEqual(Shortcuts.display(for: .settings), "⌘,")
        XCTAssertNil(Shortcuts.display(for: .exportData))
    }

    func testEveryGroupedShortcutIsInTheFlatTable() {
        let grouped = Shortcuts.grouped.flatMap(\.shortcuts)
        XCTAssertEqual(Set(grouped), Set(Shortcuts.all))
        XCTAssertEqual(grouped.count, Shortcuts.all.count)
    }

    func testEscapeIsNotMenuBound() throws {
        let escape = try XCTUnwrap(Shortcuts.shortcut(for: .cancel))
        XCTAssertFalse(escape.menuBound)
        XCTAssertTrue(Shortcuts.all.filter(\.menuBound).allSatisfy { $0.character != "\u{1B}" })
    }

    func testAppKitModifierBridging() throws {
        let shortcut = try XCTUnwrap(Shortcuts.shortcut(for: .connectionManager))
        XCTAssertEqual(shortcut.appKitModifiers, [.command, .shift])
        let plain = try XCTUnwrap(Shortcuts.shortcut(for: .deleteSelection))
        XCTAssertEqual(plain.appKitModifiers, [])
    }

    func testKeyHintSpokenForm() {
        XCTAssertEqual(KeyHint.spoken("⌘⇧O"), "Command Shift O")
        XCTAssertEqual(KeyHint.spoken("⌘↩"), "Command Return")
        XCTAssertEqual(KeyHint.spoken("⌫"), "Delete")
    }

    func testEveryCommandTitleIsShippable() {
        let banned = ["todo", "fixme", "coming soon", "placeholder", "lorem", "tbd"]
        for command in AppCommand.allCases {
            XCTAssertFalse(command.title.isEmpty, command.rawValue)
            for word in banned {
                XCTAssertFalse(
                    command.title.lowercased().contains(word),
                    "\(command.rawValue): \(command.title)"
                )
            }
        }
    }

    // MARK: - AppActions

    @MainActor
    func testAppActionsRegistrationLifecycle() {
        let actions = AppActions()
        var count = 0

        XCTAssertFalse(actions.canPerform(.refresh))
        actions.perform(.refresh)
        XCTAssertEqual(count, 0)

        actions.register(.refresh) { count += 1 }
        XCTAssertTrue(actions.canPerform(.refresh))
        XCTAssertTrue(actions.enabledCommands.contains(.refresh))
        actions.perform(.refresh)
        XCTAssertEqual(count, 1)

        actions.set(.refresh, enabled: false) { count += 1 }
        XCTAssertFalse(actions.canPerform(.refresh))
        XCTAssertFalse(actions.enabledCommands.contains(.refresh))
        actions.perform(.refresh)
        XCTAssertEqual(count, 1)
    }

    // MARK: - Window policy

    func testLaunchWindowPolicy() {
        XCTAssertFalse(LaunchWindowPolicy.shouldCloseAtLaunch(identifier: KalkiWindow.welcome.rawValue))
        XCTAssertTrue(LaunchWindowPolicy.shouldCloseAtLaunch(identifier: KalkiWindow.connections.rawValue))
        XCTAssertTrue(LaunchWindowPolicy.shouldCloseAtLaunch(identifier: KalkiWindow.workspace.rawValue))
        XCTAssertTrue(LaunchWindowPolicy.shouldCloseAtLaunch(identifier: KalkiWindow.componentGallery.rawValue))
        // SwiftUI suffixes restored windows; prefixes must still match.
        XCTAssertTrue(LaunchWindowPolicy.shouldCloseAtLaunch(identifier: KalkiWindow.workspace.rawValue + "-1"))
        XCTAssertFalse(LaunchWindowPolicy.shouldCloseAtLaunch(identifier: nil))
        XCTAssertFalse(LaunchWindowPolicy.shouldCloseAtLaunch(identifier: "com.apple.SomePanel"))
    }

    // MARK: - Menu surgery

    @MainActor
    func testRemovesAppKitCloseItemOnlyWhereKalkiSuppliesOne() {
        func makeMenu(withKalkiClose: Bool) -> NSMenu {
            let main = NSMenu()
            let fileItem = NSMenuItem()
            let file = NSMenu(title: "File")
            let close = NSMenuItem(
                title: "Close",
                action: #selector(NSWindow.performClose(_:)),
                keyEquivalent: "w"
            )
            close.keyEquivalentModifierMask = [.command]
            file.addItem(close)
            if withKalkiClose {
                file.addItem(NSMenuItem(title: AppCommand.closeTab.title, action: nil, keyEquivalent: ""))
            }
            fileItem.submenu = file
            main.addItem(fileItem)
            return main
        }

        let withReplacement = makeMenu(withKalkiClose: true)
        XCTAssertTrue(AppDelegate.removeDuplicateCloseItem(from: withReplacement))
        let fileMenu = try? XCTUnwrap(withReplacement.items.first?.submenu)
        XCTAssertFalse(fileMenu?.items.contains(where: AppDelegate.isAppKitCloseItem) ?? true)

        let withoutReplacement = makeMenu(withKalkiClose: false)
        XCTAssertFalse(AppDelegate.removeDuplicateCloseItem(from: withoutReplacement))
    }

    // MARK: - Quit teardown deadline

    /// Regression for the quit-teardown hang: `applicationShouldTerminate` used to race
    /// `SessionHub.shared.closeAll()` against ``AppDelegate/terminationGrace`` inside a
    /// `withTaskGroup`, which does not work — `withTaskGroup` implicitly awaits every remaining
    /// child before the closure returns, `cancelAll()` or not, and nothing in the real teardown
    /// chain (`SessionHub.closeAll()`'s serial loop, `Task.detached` kill-cursor tasks,
    /// MongoKitten's `disconnect()`) ever checks for cancellation. `withDeadline` — what
    /// `applicationShouldTerminate` now races the teardown against — is the primitive that
    /// actually bounds this: it resolves from whichever side finishes first and never awaits the
    /// loser, so a hung operation cannot block the reply.
    ///
    /// This proves the primitive itself rather than driving `NSApp.reply` end to end, which would
    /// need a real, live `.terminateLater` round trip through AppKit — the mechanism under test is
    /// exactly what closes that gap.
    func testWithDeadlineBoundsAHungOperationInsteadOfWaitingForIt() async throws {
        let grace = 150 // ms — stands in for `AppDelegate.terminationGrace`
        let started = Date()
        do {
            try await withDeadline(milliseconds: grace) {
                // Stands in for a `closeAll()` that never notices it lost the race: a serial
                // teardown with no cancellation check anywhere on its path, exactly as traced in
                // `SessionHub.closeAll()` / `MongoSession.teardownCluster()`.
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
            XCTFail("expected the grace period to win the race")
        } catch is KalkiError {
            // `.timeout` — the deadline lost the operation's race and is reported, as expected.
        }
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertLessThan(
            elapsed, 1.0,
            "withDeadline waited for the hung operation instead of returning at the grace period"
        )
    }

    @MainActor
    func testMenuAuditFindsDuplicateKeyEquivalents() {
        let main = NSMenu()
        let container = NSMenuItem()
        let submenu = NSMenu(title: "File")
        let first = NSMenuItem(title: "Close Tab", action: nil, keyEquivalent: "w")
        first.keyEquivalentModifierMask = [.command]
        let second = NSMenuItem(title: "Close", action: nil, keyEquivalent: "w")
        second.keyEquivalentModifierMask = [.command]
        let third = NSMenuItem(title: "Close Window", action: nil, keyEquivalent: "W")
        third.keyEquivalentModifierMask = [.command]
        submenu.addItem(first)
        submenu.addItem(second)
        submenu.addItem(third)
        container.submenu = submenu
        main.addItem(container)

        let bindings = MenuAudit.keyEquivalents(in: main)
        XCTAssertEqual(bindings.count, 3)
        let duplicates = MenuAudit.duplicates(in: bindings)
        XCTAssertEqual(duplicates.count, 1, "\(duplicates)")
        XCTAssertEqual(duplicates.values.first.map(Set.init), Set(["Close Tab", "Close"]))
    }

    @MainActor
    func testUppercaseKeyEquivalentNormalisesToShift() {
        let explicit = MenuAudit.bindingKey(character: "o", modifiers: [.command, .shift])
        let implied = MenuAudit.bindingKey(character: "O", modifiers: [.command])
        XCTAssertEqual(explicit, implied)
    }

    // MARK: - Env badge parsing

    func testEnvironmentToneParsing() {
        XCTAssertEqual(EnvBadge.Tone.parse("prod"), .prod)
        XCTAssertEqual(EnvBadge.Tone.parse("Production"), .prod)
        XCTAssertEqual(EnvBadge.Tone.parse("staging"), .staging)
        XCTAssertEqual(EnvBadge.Tone.parse(" STG "), .staging)
        XCTAssertEqual(EnvBadge.Tone.parse("development"), .dev)
        XCTAssertNil(EnvBadge.Tone.parse(nil))
        XCTAssertNil(EnvBadge.Tone.parse(""))
        XCTAssertNil(EnvBadge.Tone.parse("none"))
        XCTAssertEqual(EnvBadge.Tone.prod.label, "PROD")
        XCTAssertEqual(EnvBadge.Tone.staging.label, "STG")
        XCTAssertEqual(EnvBadge.Tone.dev.label, "DEV")
        XCTAssertNil(EnvBadge.Tone.prod.border)
        XCTAssertNotNil(EnvBadge.Tone.staging.border)
    }

    // MARK: - Middle truncation (PRD §3.1)

    func testMiddleTruncation() {
        let objectID = "68a1f0c2b4e9d7a1f03b9e4d1a"
        XCTAssertEqual(MonoText.truncated(objectID, limit: 100), objectID)
        let short = MonoText.truncated(objectID, limit: 17)
        XCTAssertEqual(short.count, 17)
        XCTAssertTrue(short.contains("…"))
        // PRD §3.1 spells the shape out: 68a1f0c2…3b9e4d1a — head and tail split evenly.
        XCTAssertEqual(short, "68a1f0c2…3b9e4d1a")
        XCTAssertEqual(MonoText.truncated("abc", limit: 3), "abc")
        XCTAssertEqual(MonoText.truncated("", limit: 4), "")
    }

    // MARK: - Toasts (STATE-5)

    @MainActor
    func testToastAutoDismissAndStickyErrors() async throws {
        let center = ToastCenter()
        center.autoDismissSeconds = 0.1
        center.success("saved")
        center.warning("stale")
        center.error("failed")
        XCTAssertEqual(center.toasts.count, 3)

        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(center.toasts.count, 1)
        XCTAssertEqual(center.toasts.first?.tone, .error)
        XCTAssertTrue(try XCTUnwrap(center.toasts.first).isSticky)
    }

    @MainActor
    func testToastStackCollapsesAfterThree() {
        let center = ToastCenter()
        center.autoDismissSeconds = 3600
        for index in 1...5 { center.success("m\(index)") }
        XCTAssertEqual(center.visible.count, 3)
        XCTAssertEqual(center.hiddenCount, 2)
        XCTAssertEqual(center.visible.map(\.message), ["m3", "m4", "m5"])
        center.dismissAll()
        XCTAssertTrue(center.toasts.isEmpty)
        XCTAssertEqual(center.hiddenCount, 0)
    }

    // MARK: - Confirmations (STATE-4, STATE-9)

    @MainActor
    func testDestructiveConfirmResolves() async throws {
        let center = ConfirmCenter()
        async let confirmed = center.destructive(
            title: "Drop collection?",
            message: "This cannot be undone.",
            confirmLabel: "Drop Collection"
        )
        try await waitForDialog(center)
        center.resolve(.confirm)
        let result = await confirmed
        XCTAssertTrue(result)
        XCTAssertNil(center.current)
    }

    @MainActor
    func testDestructiveConfirmCancelsOnSheetDismissal() async throws {
        let center = ConfirmCenter()
        async let confirmed = center.destructive(
            title: "Drop collection?",
            message: "This cannot be undone.",
            confirmLabel: "Drop Collection"
        )
        try await waitForDialog(center)
        center.cancelCurrent()
        let result = await confirmed
        XCTAssertFalse(result)
    }

    @MainActor
    func testConfirmGates() {
        let typed = ConfirmRequest(
            style: .destructive,
            title: "Drop database shop?",
            message: "m",
            confirmLabel: "Drop Database",
            typeToConfirm: "shop"
        ) { _ in }
        XCTAssertFalse(typed.confirmEnabled(typed: "", prodUnlocked: true))
        XCTAssertFalse(typed.confirmEnabled(typed: "Shop", prodUnlocked: true))
        XCTAssertTrue(typed.confirmEnabled(typed: "shop", prodUnlocked: true))

        let prod = ConfirmRequest(
            style: .destructive,
            title: "Delete all documents?",
            message: "m",
            confirmLabel: "Delete",
            prodWeight: true
        ) { _ in }
        XCTAssertFalse(prod.confirmEnabled(typed: "", prodUnlocked: false))
        XCTAssertTrue(prod.confirmEnabled(typed: "", prodUnlocked: true))

        let both = ConfirmRequest(
            style: .destructive,
            title: "Drop database shop?",
            message: "m",
            confirmLabel: "Drop Database",
            typeToConfirm: "shop",
            prodWeight: true
        ) { _ in }
        XCTAssertFalse(both.confirmEnabled(typed: "shop", prodUnlocked: false))
        XCTAssertFalse(both.confirmEnabled(typed: "", prodUnlocked: true))
        XCTAssertTrue(both.confirmEnabled(typed: "shop", prodUnlocked: true))
    }

    @MainActor
    func testProdDelayMatchesTheSpec() {
        XCTAssertEqual(ConfirmCenter().prodDelaySeconds, 1.5, accuracy: 0.0001)
        XCTAssertEqual(Theme.prodConfirmDelaySeconds, 1.5, accuracy: 0.0001)
    }

    @MainActor
    func testUnsavedChangesTriad() async throws {
        for (outcome, expected) in [
            (ConfirmOutcome.save, UnsavedChoice.save),
            (.discard, .discard),
            (.cancel, .cancel),
        ] {
            let center = ConfirmCenter()
            async let choice = center.unsavedChanges(itemName: "orders filter")
            try await waitForDialog(center)
            center.resolve(outcome)
            let result = await choice
            XCTAssertEqual(result, expected)
        }
    }

    @MainActor
    func testConfirmRequestsQueue() async throws {
        let center = ConfirmCenter()
        async let first = center.destructive(title: "One", message: "m", confirmLabel: "Go")
        try await waitForDialog(center)
        async let second = center.destructive(title: "Two", message: "m", confirmLabel: "Go")
        try await waitForQueue(center, count: 1)

        XCTAssertEqual(center.current?.title, "One")
        center.resolve(.confirm)
        XCTAssertEqual(center.current?.title, "Two")
        center.resolve(.cancel)
        // Belt and braces: never leave a continuation unresolved, or the awaits below hang.
        while center.current != nil { center.cancelCurrent() }

        let firstResult = await first
        let secondResult = await second
        XCTAssertTrue(firstResult)
        XCTAssertFalse(secondResult)
    }

    @MainActor
    func testResolvingTwiceIsHarmless() {
        var resolutions = 0
        let request = ConfirmRequest(
            style: .destructive,
            title: "t",
            message: "m",
            confirmLabel: "Go"
        ) { _ in resolutions += 1 }
        request.finish(.confirm)
        request.finish(.cancel)
        XCTAssertEqual(resolutions, 1)
        XCTAssertTrue(request.isResolved)
    }

    // MARK: - Rendering

    @MainActor
    func testAppIconRendersPixels() throws {
        let image = AppIcon.image(side: 128)
        let cgImage = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let pixels = try SnapshotRunner.inspect(image: cgImage)
        XCTAssertFalse(pixels.isBlank)
        XCTAssertGreaterThan(pixels.distinctColors, 4)
    }

    @MainActor
    func testShellSnapshotNamesAreUniqueAndPrefixed() {
        let names = AppShellSnapshots.cases.map(\.name)
        XCTAssertGreaterThanOrEqual(names.count, 25)
        XCTAssertEqual(Set(names).count, names.count)
        XCTAssertTrue(names.allSatisfy { $0.hasPrefix("shell-") }, "\(names)")
    }

    @MainActor
    func testRepresentativeSnapshotsRenderNonBlank() throws {
        let wanted = [
            "shell-badges",
            "shell-buttons",
            "shell-banner-error",
            "shell-toast-error",
            "shell-confirm-prod-locked",
            "shell-welcome",
        ]
        for name in wanted {
            let snapshot = try XCTUnwrap(AppShellSnapshots.cases.first { $0.name == name })
            let data = try SnapshotRunner.renderPNG(snapshot, scale: 1)
            let pixels = try SnapshotRunner.inspect(imageData: data)
            XCTAssertFalse(pixels.isBlank, name)
            XCTAssertGreaterThan(pixels.distinctColors, 2, name)
        }
    }

    @MainActor
    func testSelfTestCaseIdsAreUnique() {
        let ids = AppShellSelfTests.cases.map(\.id)
        XCTAssertEqual(Set(ids).count, ids.count)
        XCTAssertTrue(ids.allSatisfy { $0.hasPrefix("shell/") })
        let smokeNames = AppShellSmokeSteps.cases.map(\.name)
        XCTAssertEqual(Set(smokeNames).count, smokeNames.count)
        XCTAssertTrue(smokeNames.allSatisfy { $0.hasPrefix("shell/") })
    }

    // MARK: - Live server

    /// The shell has no server of its own, so this proves a live count reaches the surface every
    /// feature reports through.
    @MainActor
    func testLiveCountReachesAToast() async throws {
        let count = try await HarnessProbe.countShopOrders()
        XCTAssertGreaterThan(count, 0)

        let center = ToastCenter()
        center.autoDismissSeconds = 3600
        center.success("shop.orders holds \(count) documents")
        let toast = try XCTUnwrap(center.toasts.first)
        XCTAssertTrue(toast.message.contains("\(count)"))
        XCTAssertEqual(toast.tone, .success)
        center.dismissAll()
    }

    // MARK: - Harness drivers
    //
    // `Support/Registry.swift` is integrator-owned, so until `+ AppShellSelfTests.cases` and
    // `+ AppShellSnapshots.cases` are wired in there, these two tests run the very same
    // harnesses the CLI runs — same runner, same cases, same live server.

    @MainActor
    func testSelfTestSuitePassesEndToEnd() async {
        var lines: [String] = []
        let report = await SelfTestRunner.run(
            AppShellSelfTests.cases,
            area: AppShellSelfTests.area,
            emit: { line in lines.append(line); print(line) }
        )
        XCTAssertGreaterThan(report.total, 0)
        XCTAssertTrue(
            report.allPassed,
            report.failures.map { "\($0.id): \($0.failureText ?? "?")" }.joined(separator: "\n")
        )
    }

    @MainActor
    func testWritesEveryShellSnapshot() throws {
        let directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent(".artifacts/snapshots", isDirectory: true)
        let result = SnapshotRunner.writeAll(AppShellSnapshots.cases, to: directory)
        XCTAssertTrue(
            result.failures.isEmpty,
            result.failures.map { "\($0.name): \($0.reason)" }.joined(separator: "\n")
        )
        XCTAssertEqual(result.written.count, AppShellSnapshots.cases.count)
        for url in result.written {
            let data = try Data(contentsOf: url)
            let pixels = try SnapshotRunner.inspect(imageData: data)
            XCTAssertFalse(pixels.isBlank, url.lastPathComponent)
        }
    }

    // MARK: - Helpers

    @MainActor
    private func waitForDialog(_ center: ConfirmCenter, timeout: TimeInterval = 5) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while center.current == nil {
            if Date() > deadline { XCTFail("no confirmation dialog appeared"); return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    @MainActor
    private func waitForQueue(
        _ center: ConfirmCenter,
        count: Int,
        timeout: TimeInterval = 5
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while center.queuedCount < count {
            if Date() > deadline {
                XCTFail("only \(center.queuedCount) of \(count) dialogs queued")
                return
            }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }
}
