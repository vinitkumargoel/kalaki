import Foundation
import MongoKitten

/// Wires the documents tab into query assistance (QRY-5).
///
/// Lives with the feature rather than in ``DocumentsModel`` so the whole of assistance can be read
/// — and removed — in one place.
@MainActor
extension DocumentsModel {

    /// Documents to sample when the panel's "Sample for all fields" button is pressed.
    ///
    /// Small on purpose. This is a convenience read the user asked for with one click, not the
    /// Schema tab's real analysis, and it should feel instant on any collection.
    static let assistSampleSize = 100

    /// Everything the completion engine may draw on for this collection, right now.
    ///
    /// Assembled from the cheapest sources first and only what is genuinely known:
    ///
    /// 1. the documents on screen — free, already in memory;
    /// 2. index key paths — metadata the Indexes tab has usually already fetched;
    /// 3. a real schema sample, when one has been run.
    ///
    /// Nothing here triggers a query. The panel offers to sample; it never does it uninvited.
    func assistSources(dialect: QueryDialect) -> CompletionSources {
        let documents = page?.docs ?? []
        let schemaEntry = SchemaCache.shared.entry(connectionID: profile.id, namespace: namespaceText)
        let indexKeys = IndexHintCache.shared.keyPaths(connectionID: profile.id, namespace: namespaceText)

        return CompletionSources(
            dialect: dialect,
            fields: CompletionSources.merge(
                schema: schemaEntry?.fields ?? [],
                indexes: indexKeys,
                pageFrequencies: FieldHarvest.frequencies(in: documents),
                pageOrder: FieldHarvest.paths(in: documents),
                pageDocumentCount: documents.count
            ),
            hasSchemaSample: schemaEntry != nil,
            namespace: namespaceText
        )
    }

    /// The context handed to the filter editor.
    func assistContext(dialect: QueryDialect) -> AssistContext {
        AssistContext(
            dialect: dialect,
            sources: assistSources(dialect: dialect),
            isEnabled: SettingsStore.shared.autocompleteEnabled,
            sample: { [weak self] in self?.sampleFieldsForAssist() }
        )
    }

    /// Reads a small sample so every field path becomes completable.
    ///
    /// A read, never a write, and it runs through the same ``SchemaAnalyzer`` the Schema tab uses
    /// — so the percentages the panel shows are the ones that tab would show, and opening Schema
    /// afterwards does not contradict what the panel just said.
    func sampleFieldsForAssist() {
        let session = self.session
        let database = self.database
        let collection = self.collection
        let namespace = self.namespaceText
        let connectionID = profile.id
        let size = Self.assistSampleSize

        Task {
            do {
                let documents = try await session.sampleDocuments(db: database, coll: collection, n: size)
                guard !documents.isEmpty else { return }
                let result = try SchemaAnalyzer.analyse(
                    documents: documents,
                    namespace: namespace,
                    requestedSampleSize: size,
                    effectiveSampleSize: documents.count
                )
                SchemaCache.shared.store(result, connectionID: connectionID)
            } catch is CancellationError {
                return
            } catch {
                // The field list simply stays as good as it was — but a read that failed is not
                // something to swallow, so the reason reaches the user.
                let kalki = MongoErrorClassifier.classify(error)
                ToastCenter.shared.warning(
                    "Could not sample \(namespace) for field names: \(kalki.localizedDescription)"
                )
            }
        }
    }

    /// The filter's scan warning, or `nil` when there is nothing worth saying (QRY-5).
    ///
    /// Computed rather than cached: it depends on three things that arrive at different times —
    /// the draft, the index catalogue and the collection stats — and a cache would have to be
    /// invalidated by all three. The work is parsing one line of BSON and walking its keys, which
    /// the draft already does on every keystroke for ``DocumentsModel/issues``.
    ///
    /// No server call of its own. Both feeds are already on screen: the stats line in the status
    /// bar, and the index hints the completion badges use.
    var filterScanWarning: QueryPlanHint.ScanWarning? {
        // A filter that does not parse has a parse error to show instead, and guessing at the
        // plan of something unparseable would be guessing twice.
        guard issues[.filter] == nil else { return nil }
        guard let filter = try? BSONBridge.parseRelaxed(draft.filterText) else { return nil }

        return QueryPlanHint.warning(
            filter: filter,
            indexes: IndexHintCache.shared.keyPaths(connectionID: profile.id, namespace: namespaceText),
            documentCount: collectionStats?.documentCount
        )
    }

    /// Also refreshes the index hints, which is what makes the `idx` badges appear.
    func loadIndexHintsForAssist() {
        IndexHintCache.shared.loadIfNeeded(
            connectionID: profile.id,
            namespace: namespaceText,
            session: session,
            database: database,
            collection: collection
        )
    }
}
