import Foundation

/// Persisted workspace layout (SET-1 "restore open tabs and sidebar expansion at launch").
///
/// Deliberately small and tolerant: an unreadable or older file restores nothing rather than
/// blocking the window, and a profile that no longer exists is dropped on load.
struct WorkspaceLayout: Codable, Equatable, Sendable {

    static let currentVersion = 1

    var version: Int = WorkspaceLayout.currentVersion
    var tabs: [WorkspaceTab] = []
    var activeTabID: UUID?
    var expandedConnections: [UUID] = []
    var expandedDatabases: [DatabaseKey] = []
    /// Width the user dragged the sidebar to, and whether it is collapsed (⌘0).
    var sidebarHidden: Bool = false

    static let empty = WorkspaceLayout()

    enum CodingKeys: String, CodingKey {
        case version, tabs, activeTabID, expandedConnections, expandedDatabases, sidebarHidden
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decodeIfPresent(Int.self, forKey: .version) ?? 0
        tabs = try container.decodeIfPresent([WorkspaceTab].self, forKey: .tabs) ?? []
        activeTabID = try container.decodeIfPresent(UUID.self, forKey: .activeTabID)
        expandedConnections = try container.decodeIfPresent([UUID].self, forKey: .expandedConnections) ?? []
        expandedDatabases = try container.decodeIfPresent([DatabaseKey].self, forKey: .expandedDatabases) ?? []
        sidebarHidden = try container.decodeIfPresent(Bool.self, forKey: .sidebarHidden) ?? false
    }

    /// Drops tabs and expansion entries whose profile has been deleted.
    func pruned(toKnownProfiles ids: Set<UUID>) -> WorkspaceLayout {
        var copy = self
        copy.tabs = tabs.filter { ids.contains($0.target.connectionID) }
        copy.expandedConnections = expandedConnections.filter { ids.contains($0) }
        copy.expandedDatabases = expandedDatabases.filter { ids.contains($0.connectionID) }
        if let active = copy.activeTabID, !copy.tabs.contains(where: { $0.id == active }) {
            copy.activeTabID = copy.tabs.last?.id
        }
        return copy
    }
}

/// Reads and writes ``WorkspaceLayout`` next to the other Kalaki stores.
@MainActor
final class WorkspaceStateStore {

    static let shared = WorkspaceStateStore()

    static let fileName = "workspace.json"

    let fileURL: URL

    /// Coalesces the many small layout changes a session produces into one write.
    private var saveTask: Task<Void, Never>?
    private var pending: WorkspaceLayout?

    init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? KalakiStorage.defaultDirectory.appendingPathComponent(Self.fileName)
    }

    /// The stored layout, or the empty one when nothing is saved or the file is unreadable.
    func load() -> WorkspaceLayout {
        guard let data = try? Data(contentsOf: fileURL) else { return .empty }
        guard let layout = try? KalakiStorage.makeDecoder().decode(WorkspaceLayout.self, from: data) else {
            // Move the unreadable file aside so the next save starts clean and the user can
            // still recover it by hand (same policy as ProfilesStore).
            _ = try? KalakiStorage.quarantineCorruptFile(at: fileURL)
            return .empty
        }
        return layout
    }

    /// Writes immediately. Errors are surfaced by the caller, never swallowed silently.
    func saveNow(_ layout: WorkspaceLayout) throws {
        let data = try KalakiStorage.makeEncoder().encode(layout)
        try KalakiStorage.writeAtomically(data, to: fileURL)
    }

    /// Debounced save used by the window as the user works.
    func save(_ layout: WorkspaceLayout) {
        pending = layout
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled, let self, let layout = self.pending else { return }
            self.pending = nil
            do {
                try self.saveNow(layout)
            } catch {
                ToastCenter.shared.error("Could not save the window layout: \(error.localizedDescription)")
            }
        }
    }

    /// Forgets the stored layout (SET-8 reset, and test isolation).
    func clear() {
        saveTask?.cancel()
        pending = nil
        try? FileManager.default.removeItem(at: fileURL)
    }
}
