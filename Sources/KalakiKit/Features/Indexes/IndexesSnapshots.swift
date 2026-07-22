import MongoKitten
import SwiftUI

/// Snapshot coverage for every state the Indexes tab owns (IDX-1/2/3, STATE-1/2/3/4).
///
///     swift run Kalaki --snapshot .artifacts/snapshots
///
/// Registration: the integrator adds `+ IndexesSnapshots.cases` to `Registry.snapshots`.
///
/// The index rows here are fixture data installed through ``IndexesModel/installFixture``:
/// `ImageRenderer` is synchronous and cannot await a server. The *app* never uses that seam —
/// the live behaviour of every one of these states is covered by `--selftest indexes`.
enum IndexesSnapshots {

    static var cases: [SnapshotCase] {
        tableCases + sheetCases + dialogCases
    }

    // MARK: - Fixtures

    private static let size = CGSize(width: 1_000, height: 560)

    private static func profile(readOnly: Bool = false, environment: ConnectionEnvironment = .staging)
    -> ConnectionProfile {
        var profile = ConnectionProfile(
            name: "acme-staging",
            environment: environment,
            uriString: "mongodb://acme-staging.internal:27017"
        )
        profile.isReadOnly = readOnly
        return profile
    }

    private static func index(
        _ name: String,
        key: BSONDocument,
        unique: Bool = false,
        sparse: Bool = false,
        hidden: Bool = false,
        ttl: Int? = nil,
        partial: BSONDocument? = nil,
        collation: BSONDocument? = nil,
        usage: Int64?,
        size bytes: Int64
    ) -> IndexInfo {
        IndexInfo(
            name: name,
            key: key,
            isUnique: unique,
            isSparse: sparse,
            isHidden: hidden,
            expireAfterSeconds: ttl,
            partialFilterExpression: partial,
            collation: collation,
            usageCount: usage,
            usageSince: Date(timeIntervalSinceNow: -86_400 * 3),
            sizeBytes: bytes
        )
    }

    /// One of every shape and property the table can draw.
    private static var fullSet: [IndexInfo] {
        [
            index("_id_", key: ["_id": 1], usage: 481_204, size: 26_214_400),
            index("customer.email_1", key: ["customer.email": 1], usage: 12_840, size: 18_874_368),
            index(
                "expires_1",
                key: ["expires": 1],
                ttl: 3_600,
                usage: 96,
                size: 1_048_576
            ),
            index("orderNumber_1", key: ["orderNumber": 1], unique: true, usage: 220_180, size: 31_457_280),
            index(
                "notes_text",
                key: ["notes": "text"],
                sparse: true,
                usage: 12,
                size: 8_388_608
            ),
            index(
                "shippedFrom_2dsphere",
                key: ["shippedFrom": "2dsphere"],
                hidden: true,
                usage: 0,
                size: 4_194_304
            ),
            index(
                "status_1_placedAt_-1",
                key: ["status": 1, "placedAt": -1],
                partial: ["status": "paid"],
                collation: ["locale": "en", "strength": 2],
                usage: 1_284_002,
                size: 62_914_560
            ),
            index(
                "unused_shipping_coupon",
                key: ["shipping.method": 1, "coupon": 1],
                usage: 0,
                size: 15_728_640
            ),
        ]
    }

    @MainActor
    private static func model(
        indexes: [IndexInfo],
        phase: IndexesModel.Phase,
        readOnly: Bool = false,
        environment: ConnectionEnvironment = .staging,
        mutationError: String? = nil,
        buildStatus: String? = nil,
        busyIndexName: String? = nil
    ) -> IndexesModel {
        let profile = profile(readOnly: readOnly, environment: environment)
        let model = IndexesModel(
            session: MongoSession(profile: profile, secret: nil),
            profile: profile,
            database: "shop",
            collection: "orders",
            toasts: ToastCenter(),
            confirms: ConfirmCenter()
        )
        model.installFixture(
            indexes: indexes,
            phase: phase,
            mutationError: mutationError,
            buildStatus: buildStatus,
            busyIndexName: busyIndexName
        )
        return model
    }

    @MainActor
    private static func page(_ model: IndexesModel) -> some View {
        IndexesView(model: model, staticRendering: true)
            .frame(width: size.width, height: size.height)
            .background(Theme.contentBackground)
    }

    @MainActor
    private static func sheetPage<Content: View>(
        @ViewBuilder _ content: @MainActor () -> Content
    ) -> some View {
        content()
            .padding(Theme.spacing20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.sheetScrim)
    }

    // MARK: - Table states

    private static var tableCases: [SnapshotCase] {
        [
            SnapshotCase(name: "indexes-loading", size: size) {
                page(model(indexes: [], phase: .loading, mutationError: nil))
            },

            SnapshotCase(name: "indexes-loaded", size: size) {
                page(model(indexes: fullSet, phase: .loaded))
            },

            SnapshotCase(name: "indexes-only-default", size: size) {
                page(
                    model(
                        indexes: [index("_id_", key: ["_id": 1], usage: 12, size: 20_480)],
                        phase: .onlyDefaultIndex
                    )
                )
            },

            SnapshotCase(name: "indexes-error", size: size) {
                page(
                    model(
                        indexes: [],
                        phase: .failed(
                            "Server unreachable. Connection refused by 127.0.0.1:27099 after 4 ms."
                        )
                    )
                )
            },

            SnapshotCase(name: "indexes-mutation-error", size: size) {
                page(
                    model(
                        indexes: fullSet,
                        phase: .loaded,
                        mutationError: "Could not drop unused_shipping_coupon. Server error 13: "
                            + "not authorized on shop to execute command { dropIndexes: \"orders\" }"
                    )
                )
            },

            SnapshotCase(name: "indexes-building", size: size) {
                page(
                    model(
                        indexes: fullSet,
                        phase: .loaded,
                        buildStatus: "Server is building the index — 12 s elapsed"
                    )
                )
            },

            SnapshotCase(name: "indexes-read-only", size: size) {
                page(model(indexes: fullSet, phase: .loaded, readOnly: true))
            },

            SnapshotCase(name: "indexes-prod", size: size) {
                page(model(indexes: fullSet, phase: .loaded, environment: .prod))
            },

            SnapshotCase(name: "indexes-row-busy", size: size) {
                page(
                    model(
                        indexes: fullSet,
                        phase: .loaded,
                        busyIndexName: "unused_shipping_coupon"
                    )
                )
            },

            SnapshotCase(name: "indexes-row-menu", size: CGSize(width: 420, height: 220)) {
                sheetPage {
                    menuCard(
                        model: model(indexes: fullSet, phase: .loaded),
                        index: fullSet[7]
                    )
                }
            },

            SnapshotCase(name: "indexes-row-menu-protected", size: CGSize(width: 420, height: 220)) {
                sheetPage {
                    menuCard(
                        model: model(indexes: fullSet, phase: .loaded),
                        index: fullSet[0]
                    )
                }
            },
        ]
    }

    /// The row context menu drawn as a card. SwiftUI cannot rasterise a live `Menu`, so this
    /// shows the same items, in the same order, with the same enabled/disabled reasoning.
    @MainActor
    private static func menuCard(model: IndexesModel, index: IndexInfo) -> some View {
        VStack(alignment: .leading, spacing: Theme.spacing8) {
            MonoText(index.name, color: Theme.textPrimary, weight: .semibold)
            Divider().overlay(Theme.borderHairlineWarm)
            menuItem("Copy Key Spec", enabled: true)
            menuItem(index.isHidden ? "Unhide Index…" : "Hide Index…", enabled: model.mutationBlockedReason(for: index) == nil)
            menuItem("Drop Index…", enabled: model.mutationBlockedReason(for: index) == nil)
            if let reason = model.mutationBlockedReason(for: index) {
                Text(reason)
                    .font(Theme.caption)
                    .foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Theme.spacing12)
        .frame(width: 340, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .fill(Theme.contentBackground)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.radiusCard, style: .continuous)
                .strokeBorder(Theme.borderStrong, lineWidth: Theme.hairline)
        )
    }

    @MainActor
    private static func menuItem(_ title: String, enabled: Bool) -> some View {
        Text(title)
            .font(Theme.body)
            .foregroundColor(enabled ? Theme.textPrimarySoft : Theme.textQuaternary)
    }

    // MARK: - Create sheet (IDX-2)

    private static var sheetCases: [SnapshotCase] {
        [
            SnapshotCase(name: "indexes-create-sheet", size: CGSize(width: 640, height: 900)) {
                sheetPage {
                    createSheet { sheet in
                        sheet.rows = [
                            CreateIndexModel.FieldRow(name: "status"),
                            CreateIndexModel.FieldRow(name: "placedAt", descending: true),
                        ]
                    }
                }
            },

            SnapshotCase(name: "indexes-create-sheet-options", size: CGSize(width: 640, height: 900)) {
                sheetPage {
                    createSheet { sheet in
                        sheet.rows = [CreateIndexModel.FieldRow(name: "expiresAt")]
                        sheet.unique = true
                        sheet.sparse = true
                        sheet.partialEnabled = true
                        sheet.partialText = "{ \"status\": \"active\" }"
                        sheet.caseInsensitive = true
                        sheet.showsFullCollation = true
                        sheet.nameOverride = "expiry_ttl"
                    }
                }
            },

            SnapshotCase(name: "indexes-create-sheet-special", size: CGSize(width: 640, height: 900)) {
                sheetPage {
                    createSheet { sheet in
                        sheet.mode = .special
                        sheet.specialType = .geo2dsphere
                        sheet.specialField = "shippedFrom"
                    }
                }
            },

            SnapshotCase(name: "indexes-create-sheet-server-error", size: CGSize(width: 640, height: 900)) {
                sheetPage {
                    createSheet { sheet in
                        sheet.rows = [CreateIndexModel.FieldRow(name: "orderNumber")]
                        sheet.unique = true
                        sheet.installFixtureError(
                            "Server error 11000: E11000 duplicate key error collection: shop.orders "
                            + "index: orderNumber_1 dup key: { orderNumber: 100000 }"
                        )
                    }
                }
            },
        ]
    }

    @MainActor
    private static func createSheet(_ configure: (CreateIndexModel) -> Void) -> some View {
        let profile = profile()
        let model = CreateIndexModel(
            session: MongoSession(profile: profile, secret: nil),
            database: "shop",
            collection: "orders",
            existingNames: ["_id_", "status_1_placedAt_-1"]
        )
        configure(model)
        return CreateIndexSheet(
            model: model,
            collection: "orders",
            create: { _, _ in },
            dismiss: {},
            staticRendering: true
        )
    }

    // MARK: - Confirmations (IDX-3, STATE-4)

    /// The same line ``IndexesModel/requestDrop(_:)`` puts in the dialog, so the snapshot cannot
    /// drift away from what the app actually says.
    private static func dropCountText(_ index: IndexInfo) -> String {
        "\(IndexPresentation.keySpec(index)) · \(IndexPresentation.usageCount(index))"
    }

    private static var dialogCases: [SnapshotCase] {
        [
            SnapshotCase(name: "indexes-hide-confirm", size: CGSize(width: 520, height: 320)) {
                sheetPage {
                    IndexHideConfirmSheet(
                        request: IndexesModel.HideRequest(index: fullSet[7], hidden: true),
                        confirm: {},
                        cancel: {}
                    )
                }
            },

            SnapshotCase(name: "indexes-unhide-confirm", size: CGSize(width: 520, height: 320)) {
                sheetPage {
                    IndexHideConfirmSheet(
                        request: IndexesModel.HideRequest(index: fullSet[5], hidden: false),
                        confirm: {},
                        cancel: {}
                    )
                }
            },

            SnapshotCase(name: "indexes-drop-confirm", size: CGSize(width: 520, height: 340)) {
                sheetPage {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .destructive,
                            title: "Drop index unused_shipping_coupon?",
                            message: "Queries that rely on this index will fall back to a collection scan "
                                + "until it is rebuilt, and rebuilding it on shop.orders re-reads every "
                                + "document.",
                            confirmLabel: "Drop “unused_shipping_coupon”",
                            countText: dropCountText(fullSet[7])
                        ) { _ in },
                        resolve: { _ in }
                    )
                }
            },

            SnapshotCase(name: "indexes-drop-confirm-prod", size: CGSize(width: 520, height: 400)) {
                sheetPage {
                    ConfirmDialogView(
                        request: ConfirmRequest(
                            style: .destructive,
                            title: "Drop index status_1_placedAt_-1?",
                            message: "Queries that rely on this index will fall back to a collection scan "
                                + "until it is rebuilt, and rebuilding it on shop.orders re-reads every "
                                + "document.",
                            confirmLabel: "Drop “status_1_placedAt_-1”",
                            countText: dropCountText(fullSet[6]),
                            typeToConfirm: "status_1_placedAt_-1",
                            prodWeight: true
                        ) { _ in },
                        resolve: { _ in },
                        prodUnlocked: false
                    )
                }
            },
        ]
    }
}
