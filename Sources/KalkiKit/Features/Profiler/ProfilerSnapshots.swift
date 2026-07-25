import MongoKitten
import SwiftUI

/// Snapshot coverage for every state the Profiler tab owns (STATE-1/2/3/4, CONN-8).
///
///     swift run Kalki --snapshot .artifacts/snapshots
///
/// Registration: the integrator adds `+ ProfilerSnapshots.cases` to `Registry.snapshots`.
///
/// The entries below are `system.profile` documents captured verbatim from the dev standalone —
/// a COLLSCAN find over 3 000 documents, the same find after an index existed, and an IDHACK
/// update — decoded through the real ``ProfilerEntry`` initialiser and installed with
/// ``ProfilerModel/installFixture(status:entries:phase:loadedAt:indexes:failureDetail:originalLevel:)``,
/// because `ImageRenderer` is synchronous and cannot await a server. The live behaviour is covered
/// by `--selftest profiler`.
enum ProfilerSnapshots {

    static var cases: [SnapshotCase] { tableCases + stateCases + dialogCases }

    private static let size = CGSize(width: 1_180, height: 700)
    private static let dialogSize = CGSize(width: 520, height: 260)

    // MARK: - Profiles

    private static func profile(
        environment: ConnectionEnvironment = .staging,
        readOnly: Bool = false
    ) -> ConnectionProfile {
        var profile = ConnectionProfile(
            name: environment == .prod ? "acme-prod" : "acme-staging",
            environment: environment,
            uriString: "mongodb://acme.internal:27017"
        )
        profile.isReadOnly = readOnly
        return profile
    }

    // MARK: - Captured entries

    private static let now = Date(timeIntervalSince1970: 1_784_000_000)

    /// `db.orders.find({ tier: "gold", n: { $gt: 10 } }).sort({ placedAt: -1 }).limit(5)` with no
    /// index on `tier` — 3 000 examined, 5 returned.
    private static func scanEntry(secondsAgo: Double, millis: Int) -> BSONDocument {
        [
            "op": "query",
            "ns": "shop.orders",
            "command": [
                "find": "orders",
                "filter": [
                    "tier": "gold",
                    "n": ["$gt": 10] as BSONDocument,
                ] as BSONDocument,
                "sort": ["placedAt": -1] as BSONDocument,
                "limit": 5,
                "$db": "shop",
            ] as BSONDocument,
            "keysExamined": 0,
            "docsExamined": 3_000,
            "nreturned": 5,
            "numYield": 2,
            "planSummary": "COLLSCAN",
            "millis": millis,
            "ts": now.addingTimeInterval(-secondsAgo),
            "client": "127.0.0.1",
            "appName": "mongosh 2.9.2",
        ]
    }

    /// The same collection, filtered on an indexed field: 24 keys, 24 documents, 24 returned.
    private static let indexedEntry: BSONDocument = [
        "op": "query",
        "ns": "shop.orders",
        "command": [
            "find": "orders",
            "filter": ["status": "pending"] as BSONDocument,
            "sort": ["placedAt": -1] as BSONDocument,
            "limit": 50,
            "$db": "shop",
        ] as BSONDocument,
        "keysExamined": 24,
        "docsExamined": 24,
        "nreturned": 24,
        "planSummary": "IXSCAN { status: 1, placedAt: -1 }",
        "millis": 3,
        "ts": now.addingTimeInterval(-46),
        "client": "127.0.0.1",
    ]

    /// An aggregation that groups after an unindexed `$match` — an index would help the `$match`,
    /// and the ratio proves it.
    private static let aggregateEntry: BSONDocument = [
        "op": "command",
        "ns": "shop.orders",
        "command": [
            "aggregate": "orders",
            "pipeline": Document.array([
                ["$match": ["customer.tier": "gold"] as BSONDocument] as Document,
                ["$group": ["_id": "$status", "n": ["$sum": 1] as BSONDocument] as BSONDocument] as Document,
            ]),
            "$db": "shop",
        ] as BSONDocument,
        "keysExamined": 0,
        "docsExamined": 60_000,
        "nreturned": 4,
        "planSummary": "COLLSCAN",
        "millis": 412,
        "ts": now.addingTimeInterval(-120),
        "client": "127.0.0.1",
    ]

    /// A single-document update by `_id`: the profiler's counters exist and are perfect.
    private static let updateEntry: BSONDocument = [
        "op": "update",
        "ns": "shop.orders",
        "command": [
            "q": ["_id": "68a1f0c2b9e4d1a3b9e4d1a3"] as BSONDocument,
            "u": ["$set": ["status": "shipped"] as BSONDocument] as BSONDocument,
            "multi": false,
            "upsert": false,
        ] as BSONDocument,
        "keysExamined": 1,
        "docsExamined": 1,
        "nMatched": 1,
        "planSummary": "IDHACK",
        "millis": 0,
        "ts": now.addingTimeInterval(-8),
        "client": "127.0.0.1",
    ]

    private static var populatedEntries: [ProfilerEntry] {
        let documents: [BSONDocument] = [
            updateEntry,
            scanEntry(secondsAgo: 14, millis: 612),
            scanEntry(secondsAgo: 27, millis: 588),
            scanEntry(secondsAgo: 39, millis: 601),
            indexedEntry,
            aggregateEntry,
        ]
        return documents.compactMap(ProfilerEntry.init(document:))
    }

    /// `shop.orders` really does carry these two indexes in the seeded dataset; the fixture uses
    /// them so the "index exists but was not used" path can be told from "no index at all".
    private static let ordersIndexes: [IndexKeyPath] = [
        IndexKeyPath(path: "_id", indexName: "_id_", position: 0, isUnique: true, isHidden: false),
        IndexKeyPath(path: "status", indexName: "status_1_placedAt_-1", position: 0, isUnique: false, isHidden: false),
        IndexKeyPath(path: "placedAt", indexName: "status_1_placedAt_-1", position: 1, isUnique: false, isHidden: false),
    ]

    private static func status(
        level: ProfilingStatus.Level,
        slowMS: Int = 100,
        sampleRate: Double = 1
    ) -> ProfilingStatus {
        ProfilingStatus(database: "shop", level: level, slowMS: slowMS, sampleRate: sampleRate)
    }

    // MARK: - Model factory

    @MainActor
    private static func model(
        status fixtureStatus: ProfilingStatus?,
        entries: [ProfilerEntry],
        phase: ProfilerModel.Phase,
        environment: ConnectionEnvironment = .staging,
        readOnly: Bool = false,
        selected: String? = nil,
        sort: ProfilerSort = .waste,
        indexes: [String: [IndexKeyPath]] = [:],
        failureDetail: String? = nil,
        originalLevel: ProfilingStatus.Level? = nil
    ) -> ProfilerModel {
        let profile = profile(environment: environment, readOnly: readOnly)
        let model = ProfilerModel(
            session: MongoSession(profile: profile, secret: nil),
            profile: profile,
            target: TabTarget(connectionID: profile.id, database: "shop"),
            database: "shop",
            toasts: ToastCenter(),
            confirms: ConfirmCenter(),
            indexHints: IndexHintCache()
        )
        model.installFixture(
            status: fixtureStatus,
            entries: entries,
            phase: phase,
            loadedAt: Date(timeIntervalSinceNow: -18),
            indexes: indexes,
            failureDetail: failureDetail,
            originalLevel: originalLevel
        )
        model.sort = sort
        model.selectedGroupID = selected
        return model
    }

    /// The shape id of the flagged scan, so a snapshot can open its detail card without guessing.
    @MainActor
    private static func scanGroupID(in model: ProfilerModel) -> String? {
        model.groups.first { $0.planSummaryText.contains("COLLSCAN") && $0.shape.command == "find" }?.id
    }

    // MARK: - Cases

    private static var tableCases: [SnapshotCase] {
        [
            SnapshotCase(name: "profiler-populated", size: size) {
                ProfilerView(
                    model: model(
                        status: status(level: .slow),
                        entries: populatedEntries,
                        phase: .loaded,
                        indexes: ["orders": ordersIndexes]
                    ),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },

            SnapshotCase(name: "profiler-flagged-operation", size: size) {
                let built = model(
                    status: status(level: .slow),
                    entries: populatedEntries,
                    phase: .loaded,
                    indexes: [:]
                )
                built.selectedGroupID = scanGroupID(in: built)
                return ProfilerView(model: built, staticRendering: true)
                    .frame(width: size.width, height: size.height)
            },

            SnapshotCase(name: "profiler-recording-everything", size: size) {
                ProfilerView(
                    model: model(
                        status: status(level: .all),
                        entries: populatedEntries,
                        phase: .loaded,
                        sort: .duration,
                        originalLevel: .off
                    ),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },

            SnapshotCase(name: "profiler-read-only", size: size) {
                ProfilerView(
                    model: model(
                        status: status(level: .slow),
                        entries: populatedEntries,
                        phase: .loaded,
                        readOnly: true
                    ),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },
        ]
    }

    private static var stateCases: [SnapshotCase] {
        [
            SnapshotCase(name: "profiler-off-empty", size: size) {
                ProfilerView(
                    model: model(status: status(level: .off), entries: [], phase: .loaded),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },

            SnapshotCase(name: "profiler-loading", size: size) {
                ProfilerView(
                    model: model(status: nil, entries: [], phase: .loading),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },

            SnapshotCase(name: "profiler-failed", size: size) {
                ProfilerView(
                    model: model(
                        status: nil,
                        entries: [],
                        phase: .failed(
                            "Permission denied. not authorized on shop to execute command "
                                + "{ profile: -1 }"
                        ),
                        failureDetail: "code 13: not authorized on shop to execute command { profile: -1 }"
                    ),
                    staticRendering: true
                )
                .frame(width: size.width, height: size.height)
            },
        ]
    }

    /// STATE-4: the dialog that stands between a production server and a level-2 profiler. Built
    /// from the model's own copy, so the pixels cannot drift from what the app actually asks.
    private static var dialogCases: [SnapshotCase] {
        [
            SnapshotCase(name: "profiler-enable-on-prod-confirm", size: dialogSize) {
                let profile = profile(environment: .prod)
                let copy = ProfilerModel.confirmCopy(
                    for: .all,
                    database: "shop",
                    profile: profile,
                    current: status(level: .off)
                )
                return ZStack {
                    Theme.sheetScrim
                    if let copy {
                        ConfirmDialogView(
                            request: ConfirmRequest(
                                style: .destructive,
                                title: copy.title,
                                message: copy.message,
                                confirmLabel: copy.confirmLabel,
                                countText: copy.countText,
                                prodWeight: true
                            ) { _ in },
                            resolve: { _ in }
                        )
                    }
                }
                .frame(width: dialogSize.width, height: dialogSize.height)
            },
        ]
    }
}

#if DEBUG
#Preview("Profiler — flagged scan") {
    ProfilerView(model: ProfilerSnapshots.previewModel())
        .frame(width: 1_180, height: 700)
}

extension ProfilerSnapshots {
    @MainActor
    static func previewModel() -> ProfilerModel {
        let built = model(status: status(level: .slow), entries: populatedEntries, phase: .loaded)
        built.selectedGroupID = scanGroupID(in: built)
        return built
    }
}
#endif
