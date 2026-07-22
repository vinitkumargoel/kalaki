import Foundation

/// Recent-first ranking for the palette (PAL-1 "recent-first ranking"), persisted so the order
/// survives a relaunch.
///
/// Stored next to the other Kalaki state as `palette-mru.json`:
/// ```json
/// { "version": 1, "entries": [ { "id": "ns:…:shop.orders", "usedAt": "2026-07-21T…" } ] }
/// ```
/// Ids are namespace/command keys, never values from a document — nothing here is sensitive.
@MainActor
final class PaletteMRUStore {

    /// The app-wide store. Self-tests and unit tests build their own on a temporary directory.
    static let shared = PaletteMRUStore()

    /// How many recents are kept. Enough to outlive a working session, small enough that the
    /// file stays a couple of kilobytes.
    nonisolated static let capacity = 120

    /// Biggest bonus a first-place recent entry gets, and how fast it decays per rank.
    nonisolated static let topBonus = 320
    nonisolated static let bonusDecay = 26

    nonisolated static let fileName = "palette-mru.json"

    // MARK: Storage

    private struct Entry: Codable {
        var id: String
        var usedAt: Date
    }

    private struct File: Codable {
        static let currentVersion = 1
        var version: Int
        var entries: [Entry]

        init(version: Int = File.currentVersion, entries: [Entry]) {
            self.version = version
            self.entries = entries
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decodeIfPresent(Int.self, forKey: .version) ?? File.currentVersion
            entries = try container.decodeIfPresent([Entry].self, forKey: .entries) ?? []
        }
    }

    let fileURL: URL

    /// Most-recent-first ids.
    private(set) var recents: [String] = [] {
        didSet { rebuildRanks() }
    }
    private var usedAt: [String: Date] = [:]

    /// `id → position in ``recents```. The palette asks for a bonus once per indexed row per
    /// keystroke, so this has to be a hash lookup rather than a linear scan of `recents`.
    private var ranks: [String: Int] = [:]

    private func rebuildRanks() {
        ranks.removeAll(keepingCapacity: true)
        ranks.reserveCapacity(recents.count)
        for (rank, id) in recents.enumerated() { ranks[id] = rank }
    }

    /// Last write failure, so a caller can surface it instead of swallowing it. The palette
    /// tolerates a failed MRU write (ranking degrades to score-only), so this is informational.
    private(set) var lastError: String?

    init(directory: URL? = nil, fileName: String = PaletteMRUStore.fileName) {
        self.fileURL = (directory ?? KalakiStorage.defaultDirectory).appendingPathComponent(fileName)
        reload()
    }

    // MARK: - Reading

    /// Ranking bonus for `id`: 320 for the most recent, decaying by 26 per position, 0 once the
    /// entry falls out of the recent window.
    func bonus(for id: String) -> Int {
        guard let rank = ranks[id] else { return 0 }
        return max(0, Self.topBonus - rank * Self.bonusDecay)
    }

    /// `true` when nothing has ever been recorded — lets the palette skip the MRU lookup entirely
    /// on a first run.
    var hasRecents: Bool { !ranks.isEmpty }

    func lastUsed(_ id: String) -> Date? { usedAt[id] }

    var isEmpty: Bool { recents.isEmpty }

    // MARK: - Writing

    /// Records a use and persists immediately, so the order is right even if the app is killed.
    func record(_ id: String, at date: Date = Date()) {
        recents.removeAll { $0 == id }
        recents.insert(id, at: 0)
        usedAt[id] = date
        if recents.count > Self.capacity {
            for dropped in recents[Self.capacity...] { usedAt[dropped] = nil }
            recents.removeSubrange(Self.capacity...)
        }
        save()
    }

    /// Forgets everything (Settings ▸ Advanced "Reset", and test isolation).
    func clear() {
        recents.removeAll()
        usedAt.removeAll()
        save()
    }

    // MARK: - Persistence

    func reload() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            recents = []
            usedAt = [:]
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let file = try KalakiStorage.makeDecoder().decode(File.self, from: data)
            let sorted = file.entries.sorted { $0.usedAt > $1.usedAt }
            recents = sorted.map(\.id)
            usedAt = Dictionary(sorted.map { ($0.id, $0.usedAt) }, uniquingKeysWith: { first, _ in first })
            lastError = nil
        } catch {
            // A hand-edited or truncated file must never stop the palette from opening: start
            // empty and remember why, rather than crashing or silently pretending it read.
            recents = []
            usedAt = [:]
            lastError = "Palette history could not be read: \(error.localizedDescription)"
        }
    }

    private func save() {
        let entries = recents.map { Entry(id: $0, usedAt: usedAt[$0] ?? Date()) }
        do {
            let data = try KalakiStorage.makeEncoder().encode(File(entries: entries))
            try KalakiStorage.writeAtomically(data, to: fileURL)
            lastError = nil
        } catch {
            lastError = "Palette history could not be saved: \(error.localizedDescription)"
        }
    }
}
