import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// The side-effecting half of the Settings window: the destructive confirmations, the file
/// panels and the folder reveals.
///
/// Kept apart from the views so every one can be driven head-first by the self-tests without a
/// window on screen — `run…` variants take their inputs explicitly, the `…Flow` variants add the
/// `ConfirmCenter` prompt and the `ToastCenter` result (STATE-3/4/5).
@MainActor
enum SettingsActions {

    // MARK: - SET-3 Clear query history

    /// Wipes query history after a destructive confirmation, reporting the real number removed.
    static func clearHistoryFlow(
        history injectedHistory: HistoryStore? = nil,
        confirm injectedConfirm: ConfirmCenter? = nil,
        toasts injectedToasts: ToastCenter? = nil
    ) async {
        let history = injectedHistory ?? .shared
        let confirm = injectedConfirm ?? .shared
        let toasts = injectedToasts ?? .shared
        let count = history.entries.count
        guard count > 0 else {
            toasts.info("Query history is already empty.")
            return
        }
        let confirmed = await confirm.destructive(
            title: "Clear query history?",
            message: "Every recorded query is removed from this Mac. Saved queries are kept.",
            confirmLabel: "Clear History",
            countText: "\(formatted(count)) \(count == 1 ? "entry" : "entries") will be removed"
        )
        guard confirmed else { return }

        history.clearAllHistory()
        toasts.success("Cleared \(formatted(count)) query history \(count == 1 ? "entry" : "entries").")
    }

    // MARK: - SET-5 Forget Keychain secrets

    /// Removes every secret Kalki owns in the Keychain (CONN-6). Reports what really happened —
    /// including the case where the Keychain refused.
    static func forgetSecretsFlow(
        confirm injectedConfirm: ConfirmCenter? = nil,
        toasts injectedToasts: ToastCenter? = nil
    ) async {
        let confirm = injectedConfirm ?? .shared
        let toasts = injectedToasts ?? .shared
        let stored = KeychainVault.storedKeys()
        guard !stored.isEmpty else {
            toasts.info("Kalki has no secrets stored in the Keychain.")
            return
        }
        let confirmed = await confirm.destructive(
            title: "Forget all Keychain secrets?",
            message: "Kalki deletes every password, SSH password and key passphrase it stored. "
                + "Connections keep working, but you will be asked for the password the next "
                + "time you connect.",
            confirmLabel: "Forget Secrets",
            countText: "\(stored.count) stored \(stored.count == 1 ? "secret" : "secrets")",
            typeToConfirm: "forget"
        )
        guard confirmed else { return }

        let emptied = KeychainVault.deleteAll()
        if emptied {
            toasts.success("Forgot \(stored.count) Keychain \(stored.count == 1 ? "secret" : "secrets").")
        } else {
            let left = KeychainVault.storedKeys().count
            toasts.error(
                "The Keychain kept \(left) \(left == 1 ? "item" : "items") — macOS refused the "
                + "delete. Unlock your login keychain and try again."
            )
        }
    }

    // MARK: - SET-5 Import / export connections

    /// Import connections (IMPEX-4), same flow the connection manager uses.
    static func importConnectionsFlow(
        profiles injectedProfiles: ProfilesStore? = nil,
        toasts injectedToasts: ToastCenter? = nil
    ) {
        let profiles = injectedProfiles ?? .shared
        let toasts = injectedToasts ?? .shared
        let panel = NSOpenPanel()
        panel.title = "Import connections"
        panel.prompt = "Import"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let summary = try profiles.importSummary(from: url)
            var message = "Imported \(summary.imported) "
                + "\(summary.imported == 1 ? "connection" : "connections") from a \(summary.format.title)."
            if summary.skipped > 0 { message += " \(summary.skipped) skipped." }
            if summary.reidentified > 0 { message += " \(summary.reidentified) re-identified." }
            if summary.imported == 0 {
                toasts.warning(message)
            } else {
                toasts.success(message)
            }
        } catch {
            toasts.error("Import failed: \(error.localizedDescription)")
        }
    }

    /// Export every saved connection, secrets stripped (IMPEX-5).
    static func exportConnectionsFlow(
        profiles injectedProfiles: ProfilesStore? = nil,
        toasts injectedToasts: ToastCenter? = nil
    ) {
        let profiles = injectedProfiles ?? .shared
        let toasts = injectedToasts ?? .shared
        let count = profiles.profiles.count
        guard count > 0 else {
            toasts.info("There are no saved connections to export.")
            return
        }
        let panel = NSSavePanel()
        panel.title = "Export connections"
        panel.prompt = "Export"
        panel.nameFieldStringValue = "kalki-connections.json"
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            try profiles.export(ids: [], to: url)
            toasts.success(
                "Exported \(count) \(count == 1 ? "connection" : "connections") without secrets.",
                action: (label: "Reveal", run: { reveal(url) })
            )
        } catch {
            toasts.error("Export failed: \(error.localizedDescription)")
        }
    }

    // MARK: - SET-8 Logs folder / reset

    /// Opens `~/Library/Logs/Kalki`, creating it first so the button is never a dead end.
    @discardableResult
    static func openLogsFolder(toasts injectedToasts: ToastCenter? = nil) -> Bool {
        let toasts = injectedToasts ?? .shared
        let url = KalkiStorage.logsDirectory
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            toasts.error("Could not open the logs folder: \(error.localizedDescription)")
            return false
        }
        NSWorkspace.shared.open(url)
        return true
    }

    /// Reveals the newest crash report, or the folder when there is none yet.
    static func revealCrashReports(toasts injectedToasts: ToastCenter? = nil) {
        let toasts = injectedToasts ?? .shared
        let reports = KalkiCrashReporter.existingReports()
        if let newest = reports.first {
            reveal(newest)
        } else {
            _ = openLogsFolder(toasts: toasts)
        }
    }

    // MARK: - SET-10 Write audit log

    /// Selects the write audit in the Finder, or opens the folder it will appear in.
    ///
    /// The folder is created first, so the button is never a dead end on a fresh install where
    /// no write has happened yet.
    @discardableResult
    static func revealWriteAuditLog(
        _ injectedAudit: WriteAuditLog? = nil,
        toasts injectedToasts: ToastCenter? = nil
    ) -> Bool {
        let audit = injectedAudit ?? .shared
        let toasts = injectedToasts ?? .shared
        let url = audit.fileURL
        if FileManager.default.fileExists(atPath: url.path) {
            reveal(url)
            return true
        }
        let folder = url.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            toasts.error("Could not open the audit folder: \(error.localizedDescription)")
            return false
        }
        NSWorkspace.shared.open(folder)
        toasts.info("No write has been audited yet — Kalki opened the folder the log will appear in.")
        return false
    }

    /// SET-8 "Reset All Settings": destructive confirm, then the store returns to the PRD
    /// defaults and every live consumer is re-synced.
    static func resetAllFlow(
        settings injectedSettings: SettingsStore? = nil,
        history injectedHistory: HistoryStore? = nil,
        confirm injectedConfirm: ConfirmCenter? = nil,
        toasts injectedToasts: ToastCenter? = nil
    ) async {
        let settings = injectedSettings ?? .shared
        let history = injectedHistory ?? .shared
        let confirm = injectedConfirm ?? .shared
        let toasts = injectedToasts ?? .shared
        let confirmed = await confirm.destructive(
            title: "Reset all settings?",
            message: "Every preference returns to the value Kalki ships with. Connections, "
                + "Keychain secrets and query history are not touched.",
            confirmLabel: "Reset Settings",
            typeToConfirm: "reset"
        )
        guard confirmed else { return }

        applyReset(settings: settings, history: history)
        toasts.success("All settings reset to their defaults.")
    }

    /// The reset itself, minus the dialog — self-tests call this directly.
    static func applyReset(
        settings injectedSettings: SettingsStore? = nil,
        history injectedHistory: HistoryStore? = nil
    ) {
        let settings = injectedSettings ?? .shared
        let history = injectedHistory ?? .shared
        settings.resetAll()
        applyLiveConsumers(settings: settings, history: history)
    }

    /// Pushes the current settings into every live consumer: the theme tokens (SET-2), the
    /// logging system (SET-8), the crash reporter (SET-6) and history retention (SET-3).
    static func applyLiveConsumers(
        settings injectedSettings: SettingsStore? = nil,
        history injectedHistory: HistoryStore? = nil
    ) {
        let settings = injectedSettings ?? .shared
        let history = injectedHistory ?? .shared
        AppearanceBridge.apply(settings)
        KalkiLogging.apply(settings)
        KalkiCrashReporter.apply(settings)
        history.applyRetention()
    }

    // MARK: - Helpers

    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    /// Thousands-separated count, matching the mono counts used everywhere else.
    static func formatted(_ value: Int) -> String {
        countFormatter.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    private static let countFormatter: NumberFormatter = {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter
    }()
}
