import SwiftUI

/// Snapshot coverage for every state the database-overview tab owns (design 2f).
///
///     swift run Kalaki --snapshot .artifacts/snapshots
///
/// Registration: the integrator adds `+ OverviewSnapshots.cases` to `Registry.snapshots`.
///
/// The rows here are harness fixture data installed through
/// ``DatabaseOverviewModel/installFixture(collections:phase:refreshedAt:operation:selected:sort:)``.
/// `ImageRenderer` is synchronous, so a snapshot cannot await a server; the live behaviour of the
/// same states is covered by `--selftest overview`.
enum OverviewSnapshots {

    static var cases: [SnapshotCase] {
        tableCases + sheetCases + dialogCases
    }

    /// The 2f content column: the 1240 pt card minus the 232 pt sidebar.
    private static let contentSize = CGSize(width: 1008, height: 640)
    private static let sheetSize = CGSize(width: 540, height: 380)
    private static let tallSheetSize = CGSize(width: 540, height: 700)
    private static let dialogSize = CGSize(width: 520, height: 380)

    // MARK: - Fixtures

    private static let connectionID = UUID(uuidString: "18000000-0000-0000-0000-0000000000AA") ?? UUID()

    private static func profile(readOnly: Bool = false, production: Bool = false) -> ConnectionProfile {
        var profile = ConnectionProfile(
            id: connectionID,
            name: production ? "acme-prod" : "acme-staging",
            environment: production ? .prod : .staging,
            uriString: "mongodb://acme-staging.internal:27017"
        )
        profile.isReadOnly = readOnly
        return profile
    }

    private static func stats(
        _ documents: Int64,
        indexes: Int,
        data: Int64,
        storage: Int64? = nil
    ) -> CollectionStats {
        CollectionStats(
            documentCount: documents,
            averageObjectSize: documents == 0 ? 0 : data / max(documents, 1),
            dataSize: data,
            storageSize: storage ?? Int64(Double(data) * 0.35),
            indexCount: indexes,
            totalIndexSize: data / 6
        )
    }

    /// The seeded `shop` shape the design shows: six collections plus one view.
    private static func shopCollections(statsFailure: Bool = false) -> [CollectionInfo] {
        [
            CollectionInfo(name: "carts", database: "shop", kind: .collection,
                           stats: stats(12_400, indexes: 3, data: 24_117_248)),
            CollectionInfo(name: "customers", database: "shop", kind: .collection,
                           stats: stats(88_200, indexes: 4, data: 132_120_576)),
            CollectionInfo(name: "inventory", database: "shop", kind: .collection,
                           stats: stats(4_100, indexes: 2, data: 8_388_608)),
            CollectionInfo(name: "orders", database: "shop", kind: .collection,
                           stats: stats(1_248_003, indexes: 6, data: 851_443_712)),
            CollectionInfo(name: "products", database: "shop", kind: .collection,
                           stats: statsFailure ? nil : stats(9_300, indexes: 3, data: 18_874_368),
                           statsError: statsFailure
                               ? "not authorized on shop to execute command { aggregate: \"products\" }"
                               : nil),
            CollectionInfo(name: "reviews", database: "shop", kind: .collection,
                           stats: stats(210_000, indexes: 3, data: 209_715_200)),
            CollectionInfo(name: "daily_revenue", database: "shop", kind: .view,
                           options: ["viewOn": "orders"]),
        ]
    }

    @MainActor
    private static func model(
        database: String = "shop",
        collections: [CollectionInfo],
        phase: DatabaseOverviewModel.Phase = .loaded,
        readOnly: Bool = false,
        operation: OverviewOperation? = nil,
        selected: String? = nil,
        sort: OverviewSort = .default,
        refreshedAt: Date? = Date(timeIntervalSinceNow: -240)
    ) -> DatabaseOverviewModel {
        let model = DatabaseOverviewModel(
            database: database,
            session: MongoSession(
                target: MongoTarget(
                    id: connectionID,
                    name: "acme-staging",
                    uri: "mongodb://acme-staging.internal:27017",
                    isReadOnly: readOnly
                )
            ),
            profile: profile(readOnly: readOnly),
            toasts: ToastCenter(),
            confirms: ConfirmCenter()
        )
        model.installFixture(
            collections: collections,
            phase: phase,
            refreshedAt: refreshedAt,
            operation: operation,
            selected: selected,
            sort: sort
        )
        return model
    }

    @MainActor
    private static func screen(_ model: DatabaseOverviewModel) -> some View {
        DatabaseOverviewView(model: model, staticRendering: true)
            .frame(width: contentSize.width, height: contentSize.height)
            .background(Theme.contentBackground)
    }

    private static func sheetPage<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(Theme.spacing20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.sheetScrim)
    }

    // MARK: - Table states

    private static var tableCases: [SnapshotCase] {
        [
            // DBOV-1/2/3 — the design 2f screen itself.
            SnapshotCase(name: "overview-loaded", size: contentSize) {
                screen(model(collections: shopCollections()))
            },

            // Hover / selection reveals the row actions (design 2f "products row shown hovered").
            SnapshotCase(name: "overview-row-actions", size: contentSize) {
                screen(model(collections: shopCollections(), selected: "products"))
            },

            // DBOV-3 — sorted by documents, descending.
            SnapshotCase(name: "overview-sorted-documents-desc", size: contentSize) {
                screen(
                    model(
                        collections: shopCollections(),
                        sort: OverviewSort(column: .documents, ascending: false)
                    )
                )
            },

            // STATE-2 — first load draws the skeleton table, never a centred spinner.
            SnapshotCase(name: "overview-loading", size: contentSize) {
                screen(model(collections: [], phase: .loading, refreshedAt: nil))
            },

            // DBOV-2 — a manual refresh keeps the rows and spins the header control.
            SnapshotCase(name: "overview-refreshing", size: contentSize) {
                screen(model(collections: shopCollections(), phase: .refreshing))
            },

            // DBOV-6 / STATE-1 — empty database.
            SnapshotCase(name: "overview-empty", size: contentSize) {
                screen(model(collections: [], phase: .loaded))
            },

            // STATE-1 + CONN-8 — empty database on a read-only connection: no CTA, explained.
            SnapshotCase(name: "overview-empty-read-only", size: contentSize) {
                screen(model(collections: [], phase: .loaded, readOnly: true))
            },

            // STATE-3 — the whole listing failed.
            SnapshotCase(name: "overview-error", size: contentSize) {
                screen(
                    model(
                        collections: [],
                        phase: .failed(
                            "not authorized on shop to execute command { listCollections: 1 } (code 13)"
                        )
                    )
                )
            },

            // STATE-3 — the listing worked but one collection refused $collStats.
            SnapshotCase(name: "overview-stats-warning", size: contentSize) {
                screen(model(collections: shopCollections(statsFailure: true)))
            },

            // CONN-8 — every mutating control disabled with an explanation.
            SnapshotCase(name: "overview-read-only", size: contentSize) {
                screen(model(collections: shopCollections(), readOnly: true))
            },

            // DBOV-5 / STATE-2 — determinate clone progress with a working Cancel.
            SnapshotCase(name: "overview-clone-progress", size: contentSize) {
                screen(
                    model(
                        collections: shopCollections(),
                        operation: OverviewOperation(
                            title: "Cloning shop.orders → orders_copy",
                            completed: 412_000,
                            total: 1_248_003
                        )
                    )
                )
            },
        ]
    }

    // MARK: - Sheets (DBOV-4/5)

    private static var sheetCases: [SnapshotCase] {
        [
            SnapshotCase(name: "overview-create-collection", size: sheetSize) {
                sheetPage {
                    CreateCollectionSheet(
                        database: "shop",
                        existingNames: ["orders", "customers"],
                        create: { _, _ in },
                        cancel: {},
                        staticRendering: true
                    )
                }
            },

            SnapshotCase(name: "overview-create-collection-options", size: tallSheetSize) {
                sheetPage {
                    CreateCollectionOptionsPreview()
                }
            },

            SnapshotCase(name: "overview-rename-collection", size: sheetSize) {
                sheetPage {
                    RenameCollectionSheet(
                        namespace: "shop.orders",
                        currentName: "orders",
                        existingNames: ["orders", "customers"],
                        rename: { _ in },
                        cancel: {}
                    )
                }
            },

            SnapshotCase(name: "overview-clone-collection", size: sheetSize) {
                sheetPage {
                    CloneCollectionSheet(
                        namespace: "shop.orders",
                        sourceName: "orders",
                        existingNames: ["orders", "customers"],
                        documentCount: 1_248_003,
                        clone: { _ in },
                        cancel: {}
                    )
                }
            },
        ]
    }

    // MARK: - Destructive dialogs (STATE-4)

    private static var dialogCases: [SnapshotCase] {
        [
            // > 10 000 documents: the user must type the collection name (DBOV-5).
            SnapshotCase(name: "overview-drop-collection-typed", size: dialogSize) {
                sheetPage {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .destructive,
                            title: "Drop collection “orders”?",
                            message: "Every document and index in this collection is permanently deleted "
                                + "from acme-staging. This cannot be undone.",
                            confirmLabel: "Drop “orders”",
                            countText: "1,248,003 documents will be deleted",
                            typeToConfirm: "orders"
                        ) { _ in },
                        resolve: { _ in }
                    )
                }
            },

            // ≤ 10 000 documents: the standard destructive confirmation.
            SnapshotCase(name: "overview-drop-collection-standard", size: dialogSize) {
                sheetPage {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .destructive,
                            title: "Drop collection “inventory”?",
                            message: "Every document and index in this collection is permanently deleted "
                                + "from acme-staging. This cannot be undone.",
                            confirmLabel: "Drop “inventory”",
                            countText: "4,100 documents will be deleted"
                        ) { _ in },
                        resolve: { _ in }
                    )
                }
            },

            // A PROD profile adds the banner strip and the 1.5 s beat (STATE-4).
            SnapshotCase(name: "overview-drop-collection-prod", size: dialogSize) {
                sheetPage {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .destructive,
                            title: "Drop collection “orders”?",
                            message: "Every document and index in this collection is permanently deleted "
                                + "from acme-prod. This cannot be undone.",
                            confirmLabel: "Drop “orders”",
                            countText: "1,248,003 documents will be deleted",
                            typeToConfirm: "orders",
                            prodWeight: true
                        ) { _ in },
                        resolve: { _ in }
                    )
                }
            },

            SnapshotCase(name: "overview-delete-all-documents", size: dialogSize) {
                sheetPage {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .destructive,
                            title: "Delete every document in “carts”?",
                            message: "The collection and its indexes stay; every document in it is "
                                + "permanently deleted from acme-staging.",
                            confirmLabel: "Delete 12,400 Documents",
                            countText: "12,400 documents will be deleted"
                        ) { _ in },
                        resolve: { _ in }
                    )
                }
            },

            SnapshotCase(name: "overview-drop-view", size: dialogSize) {
                sheetPage {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .destructive,
                            title: "Drop view “daily_revenue”?",
                            message: "The view definition is deleted from acme-staging. The underlying "
                                + "collection is untouched.",
                            confirmLabel: "Drop “daily_revenue”"
                        ) { _ in },
                        resolve: { _ in }
                    )
                }
            },
        ]
    }
}

/// The Create Collection sheet with its options disclosure open — a separate view because
/// `DisclosureGroup` expansion is `@State` the snapshot has to seed.
private struct CreateCollectionOptionsPreview: View {
    var body: some View {
        CreateCollectionSheet(
            database: "shop",
            existingNames: ["orders", "customers"],
            create: { _, _ in },
            cancel: {},
            initialDraft: {
                var draft = CreateCollectionDraft()
                draft.name = "sensor_readings"
                draft.timeSeries = true
                draft.timeField = "ts"
                draft.metaField = "sensor"
                draft.granularity = .minutes
                return draft
            }(),
            startsExpanded: true,
            staticRendering: true
        )
    }
}
