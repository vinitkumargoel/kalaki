import AppKit
import UniformTypeIdentifiers

/// The two AppKit panels the Import / Export menu drives (IMPEX-4).
///
/// Kept behind this tiny façade so the model stays testable: unit tests and self-tests call
/// `ProfilesStore.export(ids:to:)` / `importSummary(from:)` with a temporary URL and never open a
/// modal panel; the app calls these.
@MainActor
enum ConnectionFilePanels {

    /// File types Kalaki can read: its own export, a `connections.json`, or a Compass favourites
    /// export — all JSON.
    static var readableTypes: [UTType] { [.json] }

    /// Open panel for Import…. Returns `nil` when the user cancels.
    static func chooseImportFile() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Import Connections"
        panel.message = "Choose a Kalaki export, a connections.json, or a Compass favorites file."
        panel.prompt = "Import"
        panel.allowedContentTypes = readableTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Save panel for the three export commands. Returns `nil` when the user cancels.
    static func chooseExportDestination(suggestedName: String, message: String) -> URL? {
        let panel = NSSavePanel()
        panel.title = "Export Connections"
        panel.message = message
        panel.prompt = "Export"
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}
