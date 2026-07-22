import Foundation

/// Single source of truth for the live MongoDB endpoints this build verifies against.
///
/// These servers are managed outside the app (`Scripts/mongo-up.sh`) and are already
/// running. Nothing in KalakiKit may start, stop or wipe them. Tests and self-tests must
/// reference these constants rather than hard-coding URIs, so a port change is a one-line fix.
enum DevServers {

    // MARK: - Endpoints

    /// Seeded standalone dev server: `shop`, `analytics`, `logs`, `playground`.
    static let standalone = "mongodb://127.0.0.1:27017"

    /// Three-member replica set `rs0` — topology / hello / member-state coverage.
    static let replicaSet = "mongodb://127.0.0.1:27018,127.0.0.1:27019,127.0.0.1:27020/?replicaSet=rs0"

    /// Auth-enforcing server, root credentials.
    static let authRoot = "mongodb://kalaki:kalaki-pw@127.0.0.1:27021/?authSource=admin"

    /// Auth-enforcing server, read-only user scoped to `shop`.
    static let authReader = "mongodb://reader:reader-pw@127.0.0.1:27021/?authSource=admin"

    /// Auth-enforcing server with no credentials — must classify as an auth failure.
    static let authMissingCredentials = "mongodb://127.0.0.1:27021/?authSource=admin"

    // MARK: - Deliberate failure endpoints (CONN-5 classification)

    /// Nothing listening — connection refused.
    static let refused = "mongodb://127.0.0.1:27099"

    /// Black-hole address — connect timeout.
    static let timingOut = "mongodb://10.255.255.1:27017"

    /// Unresolvable host — DNS failure.
    static let badDNS = "mongodb://nope.invalid:27017"

    // MARK: - Seeded fixtures

    /// Databases seeded on ``standalone``. Never mutate these structurally.
    enum Seeded {
        static let shop = "shop"
        static let analytics = "analytics"
        static let logs = "logs"
        static let playground = "playground"

        /// `shop.orders` is seeded with well over a million documents; used as a
        /// cheap "is the seeded server really there" probe.
        static let ordersCollection = "orders"
        static let ordersMinimumCount = 1_000_000
    }

    // MARK: - Helpers

    /// `standalone` with an explicit target database, which MongoKitten requires.
    static func standalone(database: String) -> String {
        standalone + "/" + database
    }

    /// Scratch database name for a task's own mutation tests. Always dropped afterwards.
    static func scratchDatabase(forTask task: String) -> String {
        "kalaki_test_" + task
    }
}
