import SwiftUI

/// Seams the workspace shell exposes to feature modules that land later.
///
/// Each hook is `nil` until its owning module installs itself. The shell always has a working
/// behaviour for a `nil` hook (a real fallback, never a dead control) or disables the control
/// with a tooltip naming the missing module — so an unfinished build never lies about what it
/// can do.
///
/// ```swift
/// // Sources/KalakiKit/Features/ImportExport/ImportExportModule.swift  (T24)
/// WorkspaceIntegration.exportCollection = { target in ExportSheet.present(for: target) }
/// ```
@MainActor
enum WorkspaceIntegration {

    /// Opens the connection edit sheet for a saved profile (T12).
    /// Fallback: the connection manager window, where the same profile can be edited.
    static var editConnection: ((ConnectionProfile) -> Void)?

    /// Opens the "new connection" sheet (T12).
    /// Fallback: the connection manager window.
    static var newConnection: (() -> Void)?

    /// Export a whole collection from the sidebar (T24, CTX-3 "Export…").
    static var exportCollection: ((TabTarget) -> Void)?

    /// Import into a collection from the sidebar (T24, CTX-3 "Import…").
    static var importCollection: ((TabTarget) -> Void)?

    /// Test isolation.
    static func reset() {
        editConnection = nil
        newConnection = nil
        exportCollection = nil
        importCollection = nil
    }

    // MARK: - Invocation with fallbacks

    static func requestEditConnection(_ profile: ConnectionProfile) {
        if let editConnection {
            editConnection(profile)
        } else {
            AppActions.shared.perform(.connectionManager)
        }
    }

    static func requestNewConnection() {
        if let newConnection {
            newConnection()
        } else if AppActions.shared.canPerform(.newConnection) {
            AppActions.shared.perform(.newConnection)
        } else {
            AppActions.shared.perform(.connectionManager)
        }
    }

    /// Tooltip for the Edit Connection item, which always does something.
    static var editConnectionHelp: String {
        editConnection == nil
            ? "Opens the connection manager, where this connection can be edited"
            : "Edit this connection's settings"
    }
}
