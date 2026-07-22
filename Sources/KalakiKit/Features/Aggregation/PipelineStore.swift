import Combine
import Foundation

// MARK: - Stored shapes

/// One stage as persisted: its verbatim text plus whether it was enabled (AGG-5).
struct SavedPipelineStage: Codable, Hashable, Sendable {
    var text: String
    var isEnabled: Bool

    init(text: String, isEnabled: Bool = true) {
        self.text = text
        self.isEnabled = isEnabled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
    }
}

/// A named pipeline the user saved for a namespace (AGG-5).
struct SavedPipeline: Codable, Identifiable, Hashable, Sendable {
    var id: UUID
    var name: String
    var namespace: CollectionNamespace
    var stages: [SavedPipelineStage]
    var createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        name: String,
        namespace: CollectionNamespace,
        stages: [SavedPipelineStage],
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.namespace = namespace
        self.stages = stages
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    /// `3 stages · $match → $group → $sort` for the load menu.
    var summary: String {
        let operators = stages.map { AggregationStage(text: $0.text).displayOperator }
        let count = stages.count == 1 ? "1 stage" : "\(stages.count) stages"
        guard !operators.isEmpty else { return count }
        return count + " · " + operators.joined(separator: " → ")
    }
}

// MARK: - Store

/// Named pipelines and per-namespace working drafts, persisted next to the query history
/// (`~/Library/Application Support/Kalaki/pipelines.json`).
///
/// Two responsibilities, deliberately in one file because they share a document:
/// * **Saved pipelines** (AGG-5) — explicitly named by the user, listed in the Load menu.
/// * **Working drafts** — the un-named contents of an aggregation tab, written whenever the
///   editor changes. Closing a tab therefore never destroys work: reopening the namespace
///   restores exactly what was on screen.
@MainActor
final class PipelineStore: ObservableObject {

    static let shared = PipelineStore()

    nonisolated static let fileName = "pipelines.json"

    @Published private(set) var pipelines: [SavedPipeline] = []
    /// Un-named per-namespace drafts, keyed by `database.collection`.
    @Published private(set) var drafts: [String: [SavedPipelineStage]] = [:]
    /// Last persistence failure, surfaced as a STATE-3 toast by the model.
    @Published private(set) var lastError: String?

    let fileURL: URL

    struct StoreFile: Codable {
        static let currentVersion = 1

        var version: Int
        var pipelines: [SavedPipeline]
        var drafts: [String: [SavedPipelineStage]]

        init(
            version: Int = StoreFile.currentVersion,
            pipelines: [SavedPipeline],
            drafts: [String: [SavedPipelineStage]]
        ) {
            self.version = version
            self.pipelines = pipelines
            self.drafts = drafts
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decodeIfPresent(Int.self, forKey: .version) ?? StoreFile.currentVersion
            pipelines = try container.decodeIfPresent([SavedPipeline].self, forKey: .pipelines) ?? []
            drafts = try container.decodeIfPresent([String: [SavedPipelineStage]].self, forKey: .drafts) ?? [:]
        }
    }

    init(directory: URL = KalakiStorage.defaultDirectory, fileName: String = PipelineStore.fileName) {
        self.fileURL = directory.appendingPathComponent(fileName)
        reload()
    }

    // MARK: Persistence

    func reload() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            pipelines = []
            drafts = [:]
            return
        }
        do {
            let data = try Data(contentsOf: fileURL)
            let file = try KalakiStorage.makeDecoder().decode(StoreFile.self, from: data)
            pipelines = file.pipelines
            drafts = file.drafts
            lastError = nil
        } catch {
            pipelines = []
            drafts = [:]
            if let backup = try? KalakiStorage.quarantineCorruptFile(at: fileURL) {
                lastError = "Saved pipelines could not be read and were moved to \(backup.lastPathComponent)."
            } else {
                lastError = "Saved pipelines could not be read: \(error.localizedDescription)"
            }
        }
    }

    private func save() {
        let file = StoreFile(pipelines: pipelines, drafts: drafts)
        do {
            let data = try KalakiStorage.makeEncoder().encode(file)
            try KalakiStorage.writeAtomically(data, to: fileURL)
            lastError = nil
        } catch {
            lastError = "Saved pipelines could not be written: \(error.localizedDescription)"
        }
    }

    // MARK: Saved pipelines (AGG-5)

    /// Pipelines saved against `namespace`, newest first.
    func pipelines(for namespace: CollectionNamespace) -> [SavedPipeline] {
        pipelines
            .filter { $0.namespace == namespace }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Inserts or updates by id; saving under an existing **name** for the same namespace
    /// overwrites that entry rather than growing a list of duplicates.
    @discardableResult
    func upsert(_ pipeline: SavedPipeline) -> SavedPipeline {
        var stored = pipeline
        if let index = pipelines.firstIndex(where: { $0.id == pipeline.id }) {
            stored.updatedAt = Date()
            pipelines[index] = stored
        } else if let index = pipelines.firstIndex(where: {
            $0.namespace == pipeline.namespace && $0.name == pipeline.name
        }) {
            stored.id = pipelines[index].id
            stored.createdAt = pipelines[index].createdAt
            stored.updatedAt = Date()
            pipelines[index] = stored
        } else {
            pipelines.append(stored)
        }
        save()
        return stored
    }

    func remove(id: UUID) {
        pipelines.removeAll { $0.id == id }
        save()
    }

    func removeAll(for namespace: CollectionNamespace) {
        pipelines.removeAll { $0.namespace == namespace }
        save()
    }

    // MARK: Working drafts

    func draft(for namespace: CollectionNamespace) -> [SavedPipelineStage]? {
        drafts[namespace.description]
    }

    func setDraft(_ stages: [SavedPipelineStage], for namespace: CollectionNamespace) {
        drafts[namespace.description] = stages
        save()
    }

    func clearDraft(for namespace: CollectionNamespace) {
        guard drafts.removeValue(forKey: namespace.description) != nil else { return }
        save()
    }
}
